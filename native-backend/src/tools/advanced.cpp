#include "advanced.h"

#include <openssl/evp.h>

#include <algorithm>
#include <cctype>
#include <cstring>
#include <sstream>

namespace aquascope::tools {
namespace {

std::string Trim(const std::string& input) {
  std::size_t begin = 0;
  std::size_t end = input.size();
  while (begin < end &&
         (input[begin] == ' ' || input[begin] == '\t' || input[begin] == '\r' ||
          input[begin] == '\n')) {
    ++begin;
  }
  while (end > begin && (input[end - 1] == ' ' || input[end - 1] == '\t' ||
                         input[end - 1] == '\r' || input[end - 1] == '\n')) {
    --end;
  }
  return input.substr(begin, end - begin);
}

std::string Lower(std::string value) {
  for (char& ch : value) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return value;
}

std::string Base64Decode(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  int table[256];
  std::memset(table, -1, sizeof(table));
  for (int index = 0; index < 64; ++index) {
    table[static_cast<unsigned char>(alphabet[index])] = index;
  }
  std::string output;
  int buffer = 0;
  int bits = 0;
  for (const char ch : input) {
    if (ch == '=' || ch == '\r' || ch == '\n') {
      continue;
    }
    const int value = table[static_cast<unsigned char>(ch)];
    if (value < 0) {
      return {};
    }
    buffer = (buffer << 6) | value;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      output.push_back(static_cast<char>((buffer >> bits) & 0xff));
    }
  }
  return output;
}

std::string Base64Encode(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string output;
  std::size_t position = 0;
  while (position < input.size()) {
    const unsigned char first = static_cast<unsigned char>(input[position]);
    const unsigned char second =
        position + 1 < input.size()
            ? static_cast<unsigned char>(input[position + 1])
            : 0;
    const unsigned char third =
        position + 2 < input.size()
            ? static_cast<unsigned char>(input[position + 2])
            : 0;
    output.push_back(alphabet[first >> 2]);
    output.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
    output.push_back(position + 1 < input.size()
                         ? alphabet[((second & 0x0f) << 2) | (third >> 6)]
                         : '=');
    output.push_back(position + 2 < input.size() ? alphabet[third & 0x3f] : '=');
    position += 3;
  }
  return output;
}

std::string EscapeXmlText(const std::string& text) {
  std::string output;
  for (const char ch : text) {
    switch (ch) {
      case '&':
        output.append("&amp;");
        break;
      case '<':
        output.append("&lt;");
        break;
      case '>':
        output.append("&gt;");
        break;
      default:
        output.push_back(ch);
        break;
    }
  }
  return output;
}

std::string BoundaryFromContentType(const std::string& content_type) {
  const std::string lowered = Lower(content_type);
  const std::size_t position = lowered.find("boundary=");
  if (position == std::string::npos) {
    return {};
  }
  std::string value = content_type.substr(position + 9);
  const std::size_t semicolon = value.find(';');
  if (semicolon != std::string::npos) {
    value = value.substr(0, semicolon);
  }
  value = Trim(value);
  if (value.size() >= 2 && value[0] == '"' && value.back() == '"') {
    value = value.substr(1, value.size() - 2);
  }
  return value;
}

std::string DispositionParam(const std::string& header, const std::string& name) {
  const std::string lowered = Lower(header);
  const std::string needle = name + "=";
  std::size_t position = 0;
  while ((position = lowered.find(needle, position)) != std::string::npos) {
    const bool boundary =
        position == 0 || header[position - 1] == ';' || header[position - 1] == ' ';
    if (!boundary) {
      position += needle.size();
      continue;
    }
    std::size_t begin = position + needle.size();
    if (begin < header.size() && header[begin] == '"') {
      ++begin;
      const std::size_t end = header.find('"', begin);
      return end == std::string::npos ? std::string() : header.substr(begin, end - begin);
    }
    std::size_t end = begin;
    while (end < header.size() && header[end] != ';' && header[end] != ' ' &&
           header[end] != '\r' && header[end] != '\n') {
      ++end;
    }
    return header.substr(begin, end - begin);
  }
  return {};
}

std::vector<unsigned char> KeyBytes(const std::string& value, std::size_t length) {
  std::string source = value;
  if (source.rfind("base64:", 0) == 0) {
    const std::string decoded = Base64Decode(source.substr(7));
    if (!decoded.empty()) {
      source = decoded;
    }
  }
  std::vector<unsigned char> bytes(length, 0);
  for (std::size_t index = 0; index < length && index < source.size(); ++index) {
    bytes[index] = static_cast<unsigned char>(source[index]);
  }
  return bytes;
}

const EVP_CIPHER* CipherFor(const std::string& mode, int key_length) {
  const bool cbc = mode == "CBC";
  switch (key_length) {
    case 192:
      return cbc ? EVP_aes_192_cbc() : EVP_aes_192_ecb();
    case 256:
      return cbc ? EVP_aes_256_cbc() : EVP_aes_256_ecb();
    default:
      return cbc ? EVP_aes_128_cbc() : EVP_aes_128_ecb();
  }
}

bool AesProcess(const std::string& input, const std::string& key,
                const std::string& iv, const std::string& mode,
                const std::string& padding, int key_length, bool encrypt,
                std::string* out) {
  std::string data = input;
  if (encrypt) {
    if (padding == "PKCS7") {
      const std::size_t pad = 16 - (data.size() % 16);
      data.append(pad, static_cast<char>(pad));
    } else if (padding == "ZeroPadding" && data.size() % 16 != 0) {
      data.resize((data.size() / 16 + 1) * 16, '\0');
    }
  }
  if (!encrypt) {
    if (padding != "PKCS7" && data.size() % 16 != 0) {
      return false;
    }
    if (data.empty()) {
      return false;
    }
  }
  const std::size_t key_size = key_length == 192 || key_length == 256
                                   ? static_cast<std::size_t>(key_length / 8)
                                   : 16;
  const std::vector<unsigned char> key_bytes = KeyBytes(key, key_size);
  std::vector<unsigned char> iv_bytes(16, 0);
  if (mode == "CBC") {
    const std::vector<unsigned char> provided = KeyBytes(iv, 16);
    for (std::size_t index = 0; index < 16; ++index) {
      iv_bytes[index] = index < provided.size() ? provided[index] : 0;
    }
  }
  const EVP_CIPHER* cipher = CipherFor(mode, key_length);
  EVP_CIPHER_CTX* context = EVP_CIPHER_CTX_new();
  if (context == nullptr) {
    return false;
  }
  bool ok = EVP_CipherInit_ex(context, cipher, nullptr, key_bytes.data(),
                              mode == "CBC" ? iv_bytes.data() : nullptr,
                              encrypt ? 1 : 0) == 1;
  if (ok) {
    ok = EVP_CIPHER_CTX_set_padding(context, 0) == 1;
  }
  std::string output(data.size() + 32, '\0');
  int written = 0;
  if (ok) {
    ok = EVP_CipherUpdate(context, reinterpret_cast<unsigned char*>(&output[0]),
                          &written,
                          reinterpret_cast<const unsigned char*>(data.data()),
                          static_cast<int>(data.size())) == 1;
  }
  int final_written = 0;
  if (ok) {
    ok = EVP_CipherFinal_ex(context,
                            reinterpret_cast<unsigned char*>(&output[0]) + written,
                            &final_written) == 1;
  }
  EVP_CIPHER_CTX_free(context);
  if (!ok) {
    return false;
  }
  output.resize(static_cast<std::size_t>(written + final_written));
  if (!encrypt) {
    if (padding == "PKCS7") {
      if (output.empty()) {
        return false;
      }
      const unsigned char pad = static_cast<unsigned char>(output.back());
      if (pad == 0 || pad > 16 || pad > output.size()) {
        return false;
      }
      output.resize(output.size() - pad);
    } else if (padding == "ZeroPadding") {
      while (!output.empty() && output.back() == '\0') {
        output.pop_back();
      }
    }
  }
  *out = std::move(output);
  return true;
}

void AddHeaderLine(std::string* output, const std::string& name,
                   const std::string& value) {
  output->append("  -H '").append(name).append(": ").append(value).append("' ");
}

}  // namespace

std::string XmlPretty(const std::string& xml) {
  if (xml.find('<') == std::string::npos) {
    return xml;
  }
  std::string output;
  int depth = 0;
  std::size_t position = 0;
  bool root_open = false;
  while (position < xml.size()) {
    const std::size_t open = xml.find('<', position);
    if (open == std::string::npos) {
      const std::string tail = Trim(xml.substr(position));
      if (!tail.empty()) {
        if (!output.empty() && output.back() != '\n') {
          output.push_back('\n');
        }
        output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
        output.append(EscapeXmlText(tail));
      }
      break;
    }
    if (open > position) {
      const std::string text = Trim(xml.substr(position, open - position));
      if (!text.empty()) {
        output.append(EscapeXmlText(text));
      }
    }
    const std::size_t close = xml.find('>', open);
    if (close == std::string::npos) {
      return xml;
    }
    const std::string tag = xml.substr(open, close - open + 1);
    const std::string inner = tag.substr(1, tag.size() - 2);
    const bool closing = !inner.empty() && inner[0] == '/';
    const bool self_closing = !inner.empty() && inner.back() == '/';
    if (closing) {
      depth = depth > 0 ? depth - 1 : 0;
      output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
      output.append(tag);
      output.push_back('\n');
      root_open = false;
    } else {
      if (!output.empty() && output.back() != '\n') {
        output.push_back('\n');
      }
      output.append(std::string(static_cast<std::size_t>(depth) * 2, ' '));
      output.append(tag);
      if (self_closing) {
        output.push_back('\n');
      } else {
        const std::string lowered = Lower(inner);
        const std::string name = lowered.substr(0, lowered.find(' '));
        const std::size_t close_tag = xml.find("</" + name + ">", close + 1);
        const bool has_child =
            close_tag != std::string::npos &&
            xml.find('<', close + 1) < close_tag &&
            xml.find('<', close + 1) != std::string::npos;
        if (!has_child) {
          if (close_tag != std::string::npos) {
            output.append(EscapeXmlText(xml.substr(close + 1,
                                                   close_tag - close - 1)));
            output.append("</").append(name).append(">\n");
            position = close_tag + name.size() + 3;
            continue;
          }
          output.push_back('\n');
        } else {
          output.push_back('\n');
        }
      }
      ++depth;
    }
    position = close + 1;
    root_open = true;
  }
  (void)root_open;
  while (!output.empty() && output.back() == '\n') {
    output.pop_back();
  }
  return output;
}

std::string BuildMultipart(const MultipartForm& form,
                           const std::string& boundary) {
  std::string output;
  for (const auto& part : form.parts) {
    output.append("--").append(boundary).append("\r\n");
    if (part.is_file) {
      output.append("Content-Disposition: form-data; name=\"")
          .append(part.name)
          .append("\"; filename=\"")
          .append(part.file_name)
          .append("\"\r\n");
      output.append("Content-Type: ")
          .append(part.content_type.empty() ? "application/octet-stream"
                                            : part.content_type)
          .append("\r\n\r\n");
      output.append(part.bytes);
      output.append("\r\n");
    } else {
      output.append("Content-Disposition: form-data; name=\"")
          .append(part.name)
          .append("\"\r\n\r\n");
      output.append(part.value);
      output.append("\r\n");
    }
  }
  output.append("--").append(boundary).append("--\r\n");
  return output;
}

MultipartForm ParseMultipart(const std::string& body,
                             const std::string& content_type) {
  MultipartForm form;
  const std::string boundary = BoundaryFromContentType(content_type);
  if (boundary.empty() || body.empty()) {
    return form;
  }
  const std::string delimiter = "--" + boundary;
  std::vector<std::size_t> positions;
  std::size_t search = 0;
  while (true) {
    const std::size_t index = body.find(delimiter, search);
    if (index == std::string::npos) {
      break;
    }
    positions.push_back(index);
    search = index + delimiter.size();
  }
  for (std::size_t index = 0; index < positions.size(); ++index) {
    std::size_t part_start = positions[index] + delimiter.size();
    if (part_start + 1 < body.size() && body[part_start] == '-' &&
        body[part_start + 1] == '-') {
      break;
    }
    const std::size_t part_end =
        index + 1 < positions.size() ? positions[index + 1] : body.size();
    std::string part = body.substr(part_start, part_end - part_start);
    while (part.rfind("\r\n", 0) == 0) {
      part.erase(0, 2);
    }
    while (part.size() >= 2 && part.substr(part.size() - 2) == "\r\n") {
      part.resize(part.size() - 2);
    }
    std::size_t separator = part.find("\r\n\r\n");
    std::size_t separator_length = 4;
    if (separator == std::string::npos) {
      separator = part.find("\n\n");
      separator_length = 2;
    }
    if (separator == std::string::npos) {
      continue;
    }
    const std::string header_text = part.substr(0, separator);
    const std::string content = part.substr(separator + separator_length);
    MultipartPart parsed;
    std::istringstream stream(header_text);
    std::string line;
    while (std::getline(stream, line)) {
      if (!line.empty() && line.back() == '\r') {
        line.pop_back();
      }
      const std::size_t colon = line.find(':');
      if (colon == std::string::npos) {
        continue;
      }
      const std::string name = Lower(Trim(line.substr(0, colon)));
      const std::string value = Trim(line.substr(colon + 1));
      if (name == "content-disposition") {
        parsed.name = DispositionParam(value, "name");
        parsed.file_name = DispositionParam(value, "filename");
      } else if (name == "content-type") {
        parsed.content_type = value;
      }
    }
    if (parsed.name.empty()) {
      continue;
    }
    if (!parsed.file_name.empty()) {
      parsed.is_file = true;
      parsed.bytes = content;
    } else {
      parsed.value = content;
    }
    form.parts.push_back(std::move(parsed));
  }
  return form;
}

std::string CurlExport(const CurlRequest& request) {
  std::string output = "curl -X " + request.method + " '" + request.url + "' \\\n";
  for (const auto& header : request.headers) {
    const std::string lowered = Lower(header.first);
    if (lowered == "content-length") {
      continue;
    }
    if (lowered == "accept-encoding") {
      std::string filtered;
      std::size_t position = 0;
      while (position <= header.second.size()) {
        const std::size_t comma = header.second.find(',', position);
        const std::string token = Trim(
            header.second.substr(position, comma == std::string::npos
                                              ? std::string::npos
                                              : comma - position));
        if (!token.empty() && Lower(token).rfind("br", 0) != 0) {
          if (!filtered.empty()) {
            filtered.append(", ");
          }
          filtered.append(token);
        }
        if (comma == std::string::npos) {
          break;
        }
        position = comma + 1;
      }
      if (!filtered.empty()) {
        AddHeaderLine(&output, header.first, filtered);
        output.append("\\\n");
      }
      continue;
    }
    AddHeaderLine(&output, header.first, header.second);
    output.append("\\\n");
  }
  const std::size_t last_break = output.rfind("\\\n");
  if (last_break != std::string::npos) {
    output.insert(last_break, " ");
  }
  if (!request.body.empty()) {
    output.append("   --data '").append(request.body).append("' \\\n");
  }
  output.append("  --compressed");
  return output;
}

bool CurlParse(const std::string& command, CurlRequest* out,
               std::string* error) {
  if (out == nullptr) {
    if (error != nullptr) {
      *error = "null_output";
    }
    return false;
  }
  CurlRequest request;
  request.method = "GET";
  std::vector<std::string> tokens;
  std::string current;
  bool in_single = false;
  bool in_double = false;
  bool escaped = false;
  for (const char ch : command) {
    if (escaped) {
      current.push_back(ch);
      escaped = false;
      continue;
    }
    if (ch == '\\' && !in_single) {
      escaped = true;
      continue;
    }
    if (ch == '\'' && !in_double) {
      in_single = !in_single;
      continue;
    }
    if (ch == '"' && !in_single) {
      in_double = !in_double;
      continue;
    }
    if (std::isspace(static_cast<unsigned char>(ch)) && !in_single && !in_double) {
      if (!current.empty()) {
        tokens.push_back(current);
        current.clear();
      }
      continue;
    }
    current.push_back(ch);
  }
  if (!current.empty()) {
    tokens.push_back(current);
  }
  if (!tokens.empty() && Lower(tokens.front()) == "curl") {
    tokens.erase(tokens.begin());
  }
  std::vector<std::string> data;
  bool explicit_method = false;
  for (std::size_t index = 0; index < tokens.size(); ++index) {
    const std::string& token = tokens[index];
    const auto value_of = [&tokens, &index, &token](const std::string& name,
                                            const std::string& short_name) -> std::string {
      if (token == name || (!short_name.empty() && token == short_name)) {
        return index + 1 < tokens.size() ? tokens[++index] : std::string();
      }
      if (token.rfind(name + "=", 0) == 0) {
        return token.substr(name.size() + 1);
      }
      if (!short_name.empty() && token.rfind(short_name, 0) == 0 &&
          token.size() > short_name.size()) {
        return token.substr(short_name.size());
      }
      return {};
    };
    std::string value = value_of("--request", "-X");
    if (!value.empty()) {
      request.method = value;
      explicit_method = true;
      continue;
    }
    value = value_of("--header", "-H");
    if (!value.empty()) {
      const std::size_t colon = value.find(':');
      if (colon != std::string::npos) {
        request.headers.push_back(
            {Trim(value.substr(0, colon)), Trim(value.substr(colon + 1))});
      }
      continue;
    }
    value = value_of("--data-binary", "-d");
    if (value.empty()) {
      value = value_of("--data", "");
    }
    if (value.empty()) {
      value = value_of("--data-raw", "");
    }
    if (value.empty()) {
      value = value_of("--json", "");
    }
    if (!value.empty()) {
      data.push_back(value);
      continue;
    }
    value = value_of("--url", "");
    if (!value.empty()) {
      request.url = value;
      continue;
    }
    if (token == "-I" || token == "--head") {
      request.method = "HEAD";
      explicit_method = true;
      continue;
    }
    if (token == "-G" || token == "--get") {
      continue;
    }
    if (token.rfind("--http1.0", 0) == 0) {
      continue;
    }
    if (!token.empty() && token[0] != '-' && request.url.empty()) {
      request.url = token;
    }
  }
  if (!data.empty()) {
    request.body = data.front();
    for (std::size_t index = 1; index < data.size(); ++index) {
      request.body.append("&").append(data[index]);
    }
    if (!explicit_method && request.method == "GET") {
      request.method = "POST";
    }
  }
  if (request.url.empty()) {
    if (error != nullptr) {
      *error = "curl_url_missing";
    }
    return false;
  }
  *out = std::move(request);
  return true;
}

AesResult AesEncrypt(const std::string& input, const std::string& key,
                     const std::string& iv, const std::string& mode,
                     const std::string& padding, int key_length) {
  AesResult result;
  if (!AesProcess(input, key, iv, mode, padding, key_length, true,
                  &result.bytes)) {
    result.error = "aes_encrypt_failed";
    return result;
  }
  result.ok = true;
  return result;
}

AesResult AesDecrypt(const std::string& input, const std::string& key,
                     const std::string& iv, const std::string& mode,
                     const std::string& padding, int key_length) {
  AesResult result;
  if (!AesProcess(input, key, iv, mode, padding, key_length, false,
                  &result.bytes)) {
    result.error = "aes_decrypt_failed";
    return result;
  }
  result.ok = true;
  return result;
}

}  // namespace aquascope::tools