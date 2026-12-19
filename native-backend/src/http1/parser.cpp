#include "parser.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cstdlib>

namespace aquascope::http1 {
namespace {

constexpr std::size_t kMaxHeadBytes = 64 * 1024;

bool ParseUnsigned(const std::string& text, uint64_t* out);

std::string Lower(std::string value) {
  std::transform(value.begin(), value.end(), value.begin(),
                 [](unsigned char ch) { return static_cast<char>(std::tolower(ch)); });
  return value;
}

std::string Trim(std::string_view value) {
  std::size_t begin = 0;
  std::size_t end = value.size();
  while (begin < end && (value[begin] == ' ' || value[begin] == '\t')) {
    ++begin;
  }
  while (end > begin && (value[end - 1] == ' ' || value[end - 1] == '\t')) {
    --end;
  }
  return std::string(value.substr(begin, end - begin));
}

ParseStatus ParseHead(std::string_view buffer, std::size_t* consumed,
                      std::string* first_line, std::vector<Header>* headers,
                      std::string* error) {
  const std::size_t end = buffer.find("\r\n\r\n");
  if (end == std::string_view::npos) {
    if (buffer.size() > kMaxHeadBytes) {
      *error = "head_too_large";
      return ParseStatus::kInvalid;
    }
    return ParseStatus::kNeedMore;
  }
  if (end + 4 > kMaxHeadBytes) {
    *error = "head_too_large";
    return ParseStatus::kInvalid;
  }
  const std::size_t line_end = buffer.find("\r\n");
  if (line_end == std::string_view::npos || line_end > end) {
    *error = "malformed_head";
    return ParseStatus::kInvalid;
  }
  *first_line = std::string(buffer.substr(0, line_end));

  headers->clear();
  std::size_t position = line_end + 2;
  while (position < end) {
    const std::size_t next = buffer.find("\r\n", position);
    if (next == std::string_view::npos || next > end) {
      *error = "malformed_header";
      return ParseStatus::kInvalid;
    }
    const std::string line(buffer.substr(position, next - position));
    if (line.empty()) {
      break;
    }
    const std::size_t colon = line.find(':');
    if (colon == std::string::npos || colon == 0) {
      *error = "malformed_header";
      return ParseStatus::kInvalid;
    }
    std::string name = line.substr(0, colon);
    if (name.empty() || name.find(' ') != std::string::npos ||
        name.find('\t') != std::string::npos) {
      *error = "malformed_header_name";
      return ParseStatus::kInvalid;
    }
    bool valid_name = true;
    for (const unsigned char ch : name) {
      if (ch <= 0x20 || ch >= 0x7f ||
          std::string("()<>@,;:\\\"/[]?={}").find(static_cast<char>(ch)) !=
              std::string::npos) {
        valid_name = false;
        break;
      }
    }
    if (!valid_name) {
      *error = "malformed_header_name";
      return ParseStatus::kInvalid;
    }
    for (const unsigned char ch : line.substr(colon + 1)) {
      if ((ch < 0x20 && ch != '\t') || ch == 0x7f) {
        *error = "malformed_header_value";
        return ParseStatus::kInvalid;
      }
    }
    headers->push_back({std::move(name), Trim(line.substr(colon + 1))});
    position = next + 2;
  }
  // Multiple Content-Length fields are only safe when they all describe the
  // same decimal length. Never let the last value silently win over a
  // conflicting earlier one (request smuggling / response splitting).
  std::string content_length;
  bool have_content_length = false;
  for (const auto& header : *headers) {
    if (Lower(header.name) != "content-length") continue;
    uint64_t length = 0;
    if (!ParseUnsigned(header.value, &length)) {
      *error = "invalid_content_length";
      return ParseStatus::kInvalid;
    }
    (void)length;
    if (have_content_length && header.value != content_length) {
      *error = "conflicting_content_length";
      return ParseStatus::kInvalid;
    }
    have_content_length = true;
    content_length = header.value;
  }
  *consumed = end + 4;
  return ParseStatus::kOk;
}

bool ParseUnsigned(const std::string& text, uint64_t* out) {
  if (text.empty()) {
    return false;
  }
  for (const char ch : text) {
    if (ch < '0' || ch > '9') {
      return false;
    }
  }
  errno = 0;
  const unsigned long long parsed = std::strtoull(text.c_str(), nullptr, 10);
  if (errno == ERANGE) {
    return false;
  }
  *out = parsed;
  return true;
}

bool ParseChunkSize(const std::string& text, uint64_t* out) {
  const std::size_t semicolon = text.find(';');
  const std::string hex = Trim(semicolon == std::string::npos
                                   ? std::string_view(text)
                                   : std::string_view(text).substr(0, semicolon));
  if (hex.empty()) {
    return false;
  }
  char* end = nullptr;
  errno = 0;
  const unsigned long long value = std::strtoull(hex.c_str(), &end, 16);
  if (errno == ERANGE || end == nullptr || *end != '\0') {
    return false;
  }
  *out = value;
  return true;
}

}  // namespace

ParseStatus ParseRequestHead(std::string_view buffer, std::size_t* consumed,
                             RequestHead* out, std::string* error) {
  std::string line;
  std::vector<Header> headers;
  const ParseStatus status = ParseHead(buffer, consumed, &line, &headers, error);
  if (status != ParseStatus::kOk) {
    return status;
  }
  const std::size_t first_space = line.find(' ');
  if (first_space == std::string::npos) {
    *error = "malformed_request_line";
    return ParseStatus::kInvalid;
  }
  const std::size_t second_space = line.find(' ', first_space + 1);
  if (second_space == std::string::npos) {
    *error = "malformed_request_line";
    return ParseStatus::kInvalid;
  }
  out->method = line.substr(0, first_space);
  out->target = line.substr(first_space + 1, second_space - first_space - 1);
  out->version = line.substr(second_space + 1);
  if (out->method.empty() || out->target.empty() ||
      (out->version != "HTTP/1.1" && out->version != "HTTP/1.0")) {
    *error = "malformed_request_line";
    return ParseStatus::kInvalid;
  }
  out->headers = std::move(headers);
  return ParseStatus::kOk;
}

ParseStatus ParseResponseHead(std::string_view buffer, std::size_t* consumed,
                              ResponseHead* out, std::string* error) {
  std::string line;
  std::vector<Header> headers;
  const ParseStatus status = ParseHead(buffer, consumed, &line, &headers, error);
  if (status != ParseStatus::kOk) {
    return status;
  }
  const std::size_t first_space = line.find(' ');
  if (first_space == std::string::npos || line.rfind("HTTP/", 0) != 0) {
    *error = "malformed_status_line";
    return ParseStatus::kInvalid;
  }
  const std::size_t second_space = line.find(' ', first_space + 1);
  const std::string status_text =
      second_space == std::string::npos
          ? line.substr(first_space + 1)
          : line.substr(first_space + 1, second_space - first_space - 1);
  uint64_t status_code = 0;
  if (!ParseUnsigned(status_text, &status_code) || status_code < 100 ||
      status_code > 999) {
    *error = "malformed_status_code";
    return ParseStatus::kInvalid;
  }
  out->version = line.substr(0, first_space);
  if (out->version != "HTTP/1.1" && out->version != "HTTP/1.0") {
    *error = "malformed_status_line";
    return ParseStatus::kInvalid;
  }
  out->status = static_cast<int>(status_code);
  out->reason = second_space == std::string::npos
                    ? std::string()
                    : line.substr(second_space + 1);
  out->headers = std::move(headers);
  return ParseStatus::kOk;
}

std::vector<std::string> HeaderValues(const std::vector<Header>& headers,
                                      const std::string& name) {
  const std::string target = Lower(name);
  std::vector<std::string> values;
  for (const Header& header : headers) {
    if (Lower(header.name) == target) {
      values.push_back(header.value);
    }
  }
  return values;
}

bool HasHeader(const std::vector<Header>& headers, const std::string& name) {
  return !HeaderValues(headers, name).empty();
}

std::string SerializeRequestHead(const RequestHead& head) {
  std::string out = head.method + " " + head.target + " " + head.version + "\r\n";
  for (const Header& header : head.headers) {
    out += header.name + ": " + header.value + "\r\n";
  }
  out += "\r\n";
  return out;
}

std::string SerializeResponseHead(const ResponseHead& head) {
  std::string out = head.version + " " + std::to_string(head.status);
  if (!head.reason.empty()) {
    out += " " + head.reason;
  }
  out += "\r\n";
  for (const Header& header : head.headers) {
    out += header.name + ": " + header.value + "\r\n";
  }
  out += "\r\n";
  return out;
}

BodyFraming FramingFromHeaders(const std::vector<Header>& headers,
                               bool is_response) {
  BodyFraming framing;
  const std::vector<std::string> transfer =
      HeaderValues(headers, "Transfer-Encoding");
  for (const std::string& value : transfer) {
    if (Lower(value).find("chunked") != std::string::npos) {
      framing.kind = BodyKind::kChunked;
      return framing;
    }
  }
  const std::vector<std::string> length = HeaderValues(headers, "Content-Length");
  if (!length.empty()) {
    uint64_t parsed = 0;
    if (ParseUnsigned(Trim(length.back()), &parsed)) {
      framing.kind = BodyKind::kContentLength;
      framing.length = parsed;
      return framing;
    }
  }
  framing.kind = is_response ? BodyKind::kUntilClose : BodyKind::kNone;
  return framing;
}

bool StatusForbidsBody(int status) {
  return (status >= 100 && status < 200) || status == 204 || status == 205 ||
         status == 304;
}

bool RequestKeepAlive(const RequestHead& head) {
  const std::vector<std::string> connection =
      HeaderValues(head.headers, "Connection");
  bool close = false;
  bool keep_alive = false;
  for (const std::string& value : connection) {
    const std::string lower = Lower(value);
    if (lower.find("close") != std::string::npos) {
      close = true;
    }
    if (lower.find("keep-alive") != std::string::npos) {
      keep_alive = true;
    }
  }
  if (close) {
    return false;
  }
  if (head.version == "HTTP/1.0") {
    return keep_alive;
  }
  return true;
}

bool ResponseKeepAlive(const ResponseHead& head) {
  const std::vector<std::string> connection =
      HeaderValues(head.headers, "Connection");
  bool close = false;
  bool keep_alive = false;
  for (const std::string& value : connection) {
    const std::string lower = Lower(value);
    if (lower.find("close") != std::string::npos) {
      close = true;
    }
    if (lower.find("keep-alive") != std::string::npos) {
      keep_alive = true;
    }
  }
  if (close) {
    return false;
  }
  if (head.version == "HTTP/1.0") {
    return keep_alive;
  }
  return true;
}

ChunkedResult DecodeChunked(std::string_view buffer) {
  ChunkedResult result;
  std::size_t position = 0;
  while (true) {
    const std::size_t line_end = buffer.find("\r\n", position);
    if (line_end == std::string_view::npos) {
      result.error = "chunk_size_incomplete";
      return result;
    }
    const std::string size_line(buffer.substr(position, line_end - position));
    uint64_t size = 0;
    if (!ParseChunkSize(size_line, &size)) {
      result.status = ParseStatus::kInvalid;
      result.error = "invalid_chunk_size";
      return result;
    }
    result.raw += size_line + "\r\n";
    position = line_end + 2;

    if (size == 0) {
      while (true) {
        const std::size_t trailer_end = buffer.find("\r\n", position);
        if (trailer_end == std::string_view::npos) {
          result.error = "trailer_incomplete";
          return result;
        }
        const std::string trailer_line(
            buffer.substr(position, trailer_end - position));
        result.raw += trailer_line + "\r\n";
        position = trailer_end + 2;
        if (trailer_line.empty()) {
          result.status = ParseStatus::kOk;
          result.consumed = position;
          return result;
        }
        const std::size_t colon = trailer_line.find(':');
        if (colon == std::string::npos || colon == 0) {
          result.status = ParseStatus::kInvalid;
          result.error = "invalid_trailer";
          return result;
        }
        result.trailers.push_back(
            {trailer_line.substr(0, colon), Trim(trailer_line.substr(colon + 1))});
      }
    }

    if (buffer.size() < position + size + 2) {
      result.error = "chunk_data_incomplete";
      return result;
    }
    result.raw.append(buffer.substr(position, size));
    result.raw += "\r\n";
    if (buffer.substr(position + size, 2) != "\r\n") {
      result.status = ParseStatus::kInvalid;
      result.error = "chunk_terminator_missing";
      return result;
    }
    result.payload_bytes += size;
    position += size + 2;
  }
}

}  // namespace aquascope::http1
