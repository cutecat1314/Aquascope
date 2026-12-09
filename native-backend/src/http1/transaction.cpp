#include "transaction.h"

#include <algorithm>

#ifdef _WIN32
#include <winsock2.h>
#else
#include <sys/socket.h>
#endif

namespace aquascope::http1 {
namespace {

constexpr std::size_t kMaxHead = 256u * 1024u;
constexpr std::size_t kMaxBody = 64u * 1024u * 1024u;

bool SendAll(SocketHandle socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written =
        send(socket, data.data() + sent,
             static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

bool RecvUntil(SocketHandle socket, const std::string& terminator,
               std::string* buffer, bool* idle_timeout) {
  while (buffer->find(terminator) == std::string::npos) {
    if (buffer->size() > kMaxHead) {
      return false;
    }
    char chunk[8192];
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      *idle_timeout = received == 0;
      return false;
    }
    buffer->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

bool RecvExact(SocketHandle socket, std::size_t length, std::string* out) {
  out->clear();
  out->reserve(length);
  while (out->size() < length) {
    char chunk[8192];
    const std::size_t remaining = length - out->size();
    const int received = recv(socket, chunk,
                              static_cast<int>(std::min(remaining, sizeof(chunk))),
                              0);
    if (received <= 0) {
      return false;
    }
    out->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

bool SplitUrl(const std::string& url, std::string* host, uint16_t* port,
              std::string* path) {
  std::size_t start = 0;
  const std::size_t scheme = url.find("://");
  uint16_t default_port = 80;
  if (scheme != std::string::npos) {
    const std::string scheme_name =
        url.substr(0, scheme);
    default_port = scheme_name == "https" ? 443 : 80;
    start = scheme + 3;
  }
  std::size_t stop = url.find('/', start);
  if (stop == std::string::npos) {
    stop = url.size();
  }
  std::string authority = url.substr(start, stop - start);
  const std::size_t at = authority.find('@');
  if (at != std::string::npos) {
    authority = authority.substr(at + 1);
  }
  std::size_t colon = authority.rfind(':');
  if (colon != std::string::npos && authority.find(']') == std::string::npos) {
    *host = authority.substr(0, colon);
    *port = static_cast<uint16_t>(std::atoi(authority.substr(colon + 1).c_str()));
  } else {
    *host = authority;
    *port = default_port;
  }
  *path = stop == url.size() ? "/" : url.substr(stop);
  return !host->empty() && *port != 0;
}

std::string RequestTarget(const std::string& url) {
  const std::size_t scheme = url.find("://");
  if (scheme == std::string::npos) {
    return url;
  }
  const std::size_t slash = url.find('/', scheme + 3);
  return slash == std::string::npos ? "/" : url.substr(slash);
}

bool DecodeChunkedPayload(const std::string& raw, std::string* payload,
                          std::size_t* total) {
  payload->clear();
  std::size_t position = 0;
  while (true) {
    const std::size_t line_end = raw.find("\r\n", position);
    if (line_end == std::string::npos) {
      return false;
    }
    const std::string size_text = raw.substr(position, line_end - position);
    std::size_t size = 0;
    bool any = false;
    for (const char ch : size_text) {
      int digit = -1;
      if (ch >= '0' && ch <= '9') {
        digit = ch - '0';
      } else if (ch >= 'a' && ch <= 'f') {
        digit = ch - 'a' + 10;
      } else if (ch >= 'A' && ch <= 'F') {
        digit = ch - 'A' + 10;
      } else {
        break;
      }
      any = true;
      size = size * 16 + static_cast<std::size_t>(digit);
    }
    if (!any) {
      return false;
    }
    if (size == 0) {
      *total = line_end + 2;
      return true;
    }
    if (position + line_end - position + 2 + size + 2 > raw.size()) {
      return false;
    }
    payload->append(raw, line_end + 2, size);
    position = line_end + 2 + size + 2;
  }
}


std::string HeaderValue(const std::vector<Header>& headers,
                        const std::string& name) {
  const auto values = HeaderValues(headers, name);
  return values.empty() ? std::string() : values.front();
}

void SetHeader(std::vector<Header>* headers, const std::string& name,
               const std::string& value) {
  std::vector<Header> kept;
  for (const auto& header : *headers) {
    if (header.name != name) {
      kept.push_back(header);
    }
  }
  kept.push_back({name, value});
  *headers = std::move(kept);
}

}  // namespace

TransactionResult RunTransaction(
    SocketHandle client, const UpstreamConnector& connect,
    const interceptors::InterceptorChain& chain, const std::string& scheme,
    interceptors::Exchange* exchange, uint32_t idle_timeout_ms) {
  TransactionResult result;
  if (exchange == nullptr || connect == nullptr) {
    result.error = "invalid_transaction";
    return result;
  }
  std::string buffer;
  bool idle_timeout = false;
  if (!RecvUntil(client, "\r\n\r\n", &buffer, &idle_timeout)) {
    result.error = idle_timeout ? "client_closed" : "request_head_incomplete";
    return result;
  }
  const std::size_t head_end = buffer.find("\r\n\r\n") + 4;
  RequestHead request;
  std::size_t consumed = 0;
  std::string parse_error;
  if (ParseRequestHead(buffer.substr(0, head_end), &consumed, &request,
                       &parse_error) != ParseStatus::kOk) {
    result.error = parse_error.empty() ? "request_head_invalid" : parse_error;
    return result;
  }
  std::string body = buffer.substr(head_end);
  const BodyFraming framing = FramingFromHeaders(request.headers, false);
  if (framing.kind == BodyKind::kContentLength) {
    const std::size_t length = static_cast<std::size_t>(framing.length);
    if (length > kMaxBody) {
      result.error = "request_body_too_large";
      return result;
    }
    std::string tail;
    if (body.size() < length) {
      if (!RecvExact(client, length - body.size(), &tail)) {
        result.error = "request_body_incomplete";
        return result;
      }
    }
    body = (body + tail).substr(0, length);
  } else if (framing.kind == BodyKind::kChunked) {
    std::string tail;
    while (true) {
      const ChunkedResult decoded = DecodeChunked(buffer.substr(head_end));
      if (decoded.status == ParseStatus::kOk) {
        if (!DecodeChunkedPayload(decoded.raw, &body, &consumed)) {
          result.error = "request_chunked_invalid";
          return result;
        }
        break;
      }
      if (decoded.status == ParseStatus::kInvalid) {
        result.error = "request_chunked_invalid";
        return result;
      }
      char chunk[8192];
      const int received = recv(client, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        result.error = "request_chunked_incomplete";
        return result;
      }
      buffer.append(chunk, static_cast<std::size_t>(received));
      if (buffer.size() > kMaxBody) {
        result.error = "request_body_too_large";
        return result;
      }
    }
  }

  exchange->method = request.method;
  if (request.target.rfind("http://", 0) == 0 ||
      request.target.rfind("https://", 0) == 0) {
    exchange->url = request.target;
  } else {
    std::string host = HeaderValue(request.headers, "Host");
    if (host.empty()) {
      result.error = "request_host_missing";
      return result;
    }
    exchange->url = scheme + "://" + host + request.target;
  }
  exchange->request_headers = request.headers;
  exchange->request_body = body;
  exchange->connect_url = exchange->url;
  result.request_body_bytes = body.size();

  chain.Run(interceptors::Hook::kPreConnect, exchange);

  const interceptors::ChainResult on_request =
      chain.Run(interceptors::Hook::kOnRequest, exchange);
  if (on_request == interceptors::ChainResult::kShortCircuit ||
      exchange->blocked_request) {
    result.ok = true;
    result.blocked = true;
    result.status = 0;
    result.trace = exchange->trace;
    return result;
  }

  const interceptors::ChainResult execute =
      chain.Run(interceptors::Hook::kExecute, exchange);
  if (execute == interceptors::ChainResult::kShortCircuit ||
      exchange->synthetic_response) {
    result.ok = true;
    result.synthetic = true;
    result.status = exchange->status == 0 ? 200 : exchange->status;
    if (exchange->status == 0) {
      exchange->status = result.status;
    }
    const interceptors::ChainResult on_response =
        chain.Run(interceptors::Hook::kOnResponse, exchange);
    (void)on_response;
    if (exchange->blocked_response) {
      result.blocked = true;
      result.trace = exchange->trace;
      return result;
    }
    ResponseHead response;
    response.version = "HTTP/1.1";
    response.status = result.status;
    response.reason = exchange->response_reason.empty()
                          ? "OK"
                          : exchange->response_reason;
    response.headers = exchange->response_headers;
    if (!aquascope::http1::HasHeader(response.headers, "Content-Length")) {
      response.headers.push_back(
          {"Content-Length", std::to_string(exchange->response_body.size())});
    }
    std::string wire = SerializeResponseHead(response);
    wire.append(exchange->response_body);
    if (!SendAll(client, wire)) {
      result.error = "client_write_failed";
      result.ok = false;
      return result;
    }
    result.response_body_bytes = exchange->response_body.size();
    result.trace = exchange->trace;
    return result;
  }

  std::string host;
  uint16_t port = 0;
  std::string path;
  const std::string& connect_url =
      exchange->connect_url.empty() ? exchange->url : exchange->connect_url;
  if (!SplitUrl(connect_url, &host, &port, &path)) {
    result.error = "upstream_url_invalid";
    return result;
  }
  const SocketHandle upstream =
      connect(host, port, idle_timeout_ms);
  ++result.upstream_connections;
  exchange->upstream_connections = result.upstream_connections;
  if (upstream < 0) {
    result.error = "upstream_connect_failed";
    return result;
  }

  RequestHead outgoing = request;
  outgoing.method = exchange->method;
  outgoing.target = RequestTarget(exchange->url);
  outgoing.version = "HTTP/1.1";
  outgoing.headers = exchange->request_headers;
  if (framing.kind == BodyKind::kChunked) {
    std::vector<Header> kept;
    for (const auto& header : outgoing.headers) {
      if (header.name != "Transfer-Encoding") {
        kept.push_back(header);
      }
    }
    outgoing.headers = std::move(kept);
  }
  if (!exchange->request_body.empty() ||
      framing.kind != BodyKind::kNone) {
    SetHeader(&outgoing.headers, "Content-Length",
              std::to_string(exchange->request_body.size()));
  }
  std::string wire = SerializeRequestHead(outgoing);
  wire.append(exchange->request_body);
  if (!SendAll(upstream, wire)) {
    result.error = "upstream_write_failed";
    return result;
  }

  std::string raw;
  idle_timeout = false;
  if (!RecvUntil(upstream, "\r\n\r\n", &raw, &idle_timeout)) {
    result.idle_timeout = idle_timeout;
    result.error = idle_timeout ? "upstream_idle_timeout"
                                : "response_head_incomplete";
    return result;
  }
  const std::size_t response_end = raw.find("\r\n\r\n") + 4;
  ResponseHead response;
  if (ParseResponseHead(raw.substr(0, response_end), &consumed, &response,
                        &parse_error) != ParseStatus::kOk) {
    result.error = parse_error.empty() ? "response_head_invalid" : parse_error;
    return result;
  }
  const BodyFraming response_framing =
      FramingFromHeaders(response.headers, true);
  std::string response_body = raw.substr(response_end);
  if (response_framing.kind == BodyKind::kContentLength) {
    const std::size_t length = static_cast<std::size_t>(response_framing.length);
    if (length > kMaxBody) {
      result.error = "response_body_too_large";
      return result;
    }
    std::string tail;
    if (response_body.size() < length) {
      if (!RecvExact(upstream, length - response_body.size(), &tail)) {
        result.error = "response_body_incomplete";
        return result;
      }
    }
    response_body = (response_body + tail).substr(0, length);
  } else if (response_framing.kind == BodyKind::kChunked) {
    while (true) {
      const ChunkedResult decoded = DecodeChunked(response_body);
      if (decoded.status == ParseStatus::kOk) {
        if (!DecodeChunkedPayload(decoded.raw, &response_body, &consumed)) {
          result.error = "response_chunked_invalid";
          return result;
        }
        break;
      }
      if (decoded.status == ParseStatus::kInvalid) {
        result.error = "response_chunked_invalid";
        return result;
      }
      char chunk[8192];
      const int received = recv(upstream, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        result.error = "response_chunked_incomplete";
        return result;
      }
      raw.append(chunk, static_cast<std::size_t>(received));
      response_body = raw.substr(response_end);
      if (raw.size() > kMaxBody) {
        result.error = "response_body_too_large";
        return result;
      }
    }
  }

  exchange->status = response.status;
  exchange->response_reason = response.reason;
  exchange->response_headers = response.headers;
  exchange->response_body = response_body;

  chain.Run(interceptors::Hook::kOnResponse, exchange);
  result.trace = exchange->trace;
  if (exchange->blocked_response) {
    result.ok = true;
    result.blocked = true;
    result.status = response.status;
    return result;
  }

  ResponseHead outgoing_response = response;
  outgoing_response.status = exchange->status;
  outgoing_response.reason = exchange->response_reason.empty()
                                 ? response.reason
                                 : exchange->response_reason;
  outgoing_response.headers = exchange->response_headers;
  {
    std::vector<Header> kept;
    for (const auto& header : outgoing_response.headers) {
      if (header.name != "Transfer-Encoding") {
        kept.push_back(header);
      }
    }
    outgoing_response.headers = std::move(kept);
  }
  SetHeader(&outgoing_response.headers, "Content-Length",
            std::to_string(exchange->response_body.size()));
  std::string response_wire = SerializeResponseHead(outgoing_response);
  response_wire.append(exchange->response_body);
  if (!SendAll(client, response_wire)) {
    result.error = "client_write_failed";
    return result;
  }
  result.ok = true;
  result.status = exchange->status;
  result.response_body_bytes = exchange->response_body.size();
  return result;
}

}  // namespace aquascope::http1