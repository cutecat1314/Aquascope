#include "protocol.h"

#include <algorithm>
#include <cctype>
#include <condition_variable>
#include <deque>
#include <future>
#include <map>
#include <mutex>
#include <sstream>

#include "../http2/connection.h"
#include "../http2/translate.h"
#include "../streams/mqtt.h"
#include "../streams/sse.h"
#include "../streams/ws.h"
#include "json_helpers.h"

namespace aquascope::runtime {
namespace {
using http1::Header;
std::string Lower(std::string text) {
  std::transform(text.begin(), text.end(), text.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  return text;
}
std::string HeaderOf(const std::vector<Header>& headers,
                     const std::string& name) {
  auto values = http1::HeaderValues(headers, name);
  return values.empty() ? "" : values.front();
}
// HTTP/2 cleartext prior knowledge always opens with this fixed preface. The
// VPN tunnel only marks the payload as "not TLS", so the preface has to be
// recognised before the HTTP/1.1 parser turns "PRI * HTTP/2.0" into a request
// line and rewrites it upstream.
constexpr char kH2Preface[] = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
// Head() stops at the first empty line, i.e. the preface without its tail.
constexpr std::size_t kH2PrefaceHead = 18;
void Remove(std::vector<Header>* headers, const std::string& name) {
  headers->erase(std::remove_if(headers->begin(), headers->end(),
                                [&](const Header& h) {
                                  return Lower(h.name) == Lower(name);
                                }),
                 headers->end());
}
void Set(std::vector<Header>* headers, const std::string& name,
         const std::string& value) {
  Remove(headers, name);
  headers->push_back({name, value});
}
struct Url {
  std::string scheme, host, authority, path;
  uint16_t port = 0;
};
bool ParseUrl(const std::string& value, Url* out) {
  auto scheme = value.find("://");
  if (scheme == std::string::npos) return false;
  out->scheme = value.substr(0, scheme);
  auto end = value.find_first_of("/?#", scheme + 3);
  out->authority = value.substr(
      scheme + 3, end == std::string::npos ? end : end - scheme - 3);
  if (out->authority.find('@') != std::string::npos) return false;
  out->path = end == std::string::npos ? "/" : value.substr(end);
  if (!out->path.empty() && out->path[0] == '?') out->path.insert(0, "/");
  auto fragment = out->path.find('#');
  if (fragment != std::string::npos) out->path.resize(fragment);
  std::string port;
  if (!out->authority.empty() && out->authority[0] == '[') {
    auto close = out->authority.find(']');
    if (close == std::string::npos) return false;
    out->host = out->authority.substr(1, close - 1);
    if (close + 1 < out->authority.size()) {
      if (out->authority[close + 1] != ':') return false;
      port = out->authority.substr(close + 2);
    }
  } else {
    auto colon = out->authority.rfind(':');
    out->host = out->authority.substr(0, colon);
    if (colon != std::string::npos) port = out->authority.substr(colon + 1);
  }
  unsigned long numeric = out->scheme == "https" ? 443 : 80;
  if (!port.empty()) {
    try {
      std::size_t used;
      numeric = std::stoul(port, &used);
      if (used != port.size()) return false;
    } catch (...) {
      return false;
    }
  }
  if (out->host.empty() || numeric < 1 || numeric > 65535) return false;
  out->port = static_cast<uint16_t>(numeric);
  return true;
}
using Consumer = std::function<bool(const std::string&)>;
bool Body(net::Stream& stream, http1::BodyFraming framing,
          const Consumer& consume) {
  if (framing.kind == http1::BodyKind::kNone) return true;
  if (framing.kind == http1::BodyKind::kChunked) {
    std::string line, bytes;
    for (;;) {
      if (!stream.Line(&line)) return false;
      auto semi = line.find(';');
      auto length =
          line.substr(0, semi == std::string::npos ? line.size() - 2 : semi);
      uint64_t count;
      try {
        std::size_t used;
        count = std::stoull(length, &used, 16);
        if (used != length.size()) return false;
      } catch (...) {
        return false;
      }
      if (!count) {
        do {
          if (!stream.Line(&line)) return false;
        } while (line != "\r\n");
        return true;
      }
      while (count) {
        auto size = static_cast<std::size_t>(std::min<uint64_t>(count, 16384));
        if (!stream.Exact(size, &bytes) || !consume(bytes)) return false;
        count -= size;
      }
      if (!stream.Exact(2, &bytes) || bytes != "\r\n") return false;
    }
  }
  uint64_t left = framing.length;
  char buffer[16384];
  while (framing.kind == http1::BodyKind::kUntilClose || left) {
    auto count = framing.kind == http1::BodyKind::kUntilClose
                     ? sizeof(buffer)
                     : static_cast<std::size_t>(
                           std::min<uint64_t>(left, sizeof(buffer)));
    int n = stream.Read(buffer, count);
    if (n <= 0) return n == 0 && framing.kind == http1::BodyKind::kUntilClose;
    if (!consume(std::string(buffer, n))) return false;
    if (framing.kind != http1::BodyKind::kUntilClose) left -= n;
  }
  return true;
}
bool SendResponse(net::Stream& client, const interceptors::Exchange& e) {
  http1::ResponseHead head{"HTTP/1.1", e.status,
                           e.response_reason.empty() ? "OK" : e.response_reason,
                           e.response_headers};
  Remove(&head.headers, "Transfer-Encoding");
  Set(&head.headers, "Content-Length", std::to_string(e.response_body.size()));
  return client.Write(http1::SerializeResponseHead(head)) &&
         client.Write(e.response_body);
}

// Origin leg HTTP/2 for a single exchange. The caller has already negotiated
// ALPN h2, so the request must not fall back to an HTTP/1.1 request line on
// this connection (an h2-only origin answers that with 400). Interceptors,
// capture and export still see one ordinary Exchange; only the wire framing
// differs. Concurrency stays one stream per origin connection, matching the
// existing per-request upstream model.
bool UpstreamH2(net::Stream& upstream, const std::string& scheme,
                const std::string& authority, const std::string& path,
                const interceptors::Exchange& exchange,
                http1::ResponseHead* response, std::string* body,
                std::string* error) {
  using namespace http2;
  H2Connection connection(false);
  if (!upstream.Write(std::string(kH2Preface))) {
    *error = "upstream_h2_preface_failed";
    return false;
  }
  if (!upstream.Write(SerializeSettings({}, false))) {
    *error = "upstream_h2_settings_failed";
    return false;
  }
  http1::RequestHead request;
  request.method = exchange.method;
  request.target = path;
  request.headers = exchange.request_headers;
  Remove(&request.headers, "Proxy-Connection");
  Remove(&request.headers, "Proxy-Authorization");
  Remove(&request.headers, "Transfer-Encoding");
  Remove(&request.headers, "Expect");
  const auto headers = FromH1Request(request, scheme, authority);
  const bool request_done = exchange.request_body.empty();
  if (!upstream.Write(connection.SendHeaders(1, headers, request_done))) {
    *error = "upstream_h2_headers_failed";
    return false;
  }
  bool headers_done = false;
  bool done = false;
  std::size_t sent = 0;
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::seconds(30);
  auto flush_body = [&]() -> bool {
    while (sent < exchange.request_body.size()) {
      const uint32_t window = connection.SendWindow(1);
      if (window == 0) break;
      const auto count =
          std::min<std::size_t>(window, exchange.request_body.size() - sent);
      const std::string chunk = exchange.request_body.substr(sent, count);
      sent += count;
      if (!upstream.Write(connection.SendData(
              1, chunk, sent == exchange.request_body.size()))) {
        *error = "upstream_h2_write_failed";
        return false;
      }
    }
    return true;
  };
  if (!flush_body()) return false;
  while (!done) {
    if (std::chrono::steady_clock::now() >= deadline) {
      *error = "upstream_h2_timeout";
      return false;
    }
    if (!upstream.Ready(50)) continue;
    char data[16384];
    const int n = upstream.Read(data, sizeof(data));
    if (n == 0) {
      *error = "upstream_h2_closed";
      return false;
    }
    if (n < 0) continue;
    std::vector<H2Event> events;
    if (!connection.Receive(std::string(data, n), &events, error)) return false;
    for (const auto& event : events) {
      if (event.kind == H2EventKind::kSettings) {
        if (!event.ack && !upstream.Write(connection.SendSettingsAck())) {
          *error = "upstream_h2_ack_failed";
          return false;
        }
      } else if (event.kind == H2EventKind::kPing) {
        if (!event.ack) {
          Frame frame;
          frame.header.type = FrameType::kPing;
          frame.header.flags = kFlagAck;
          frame.payload = event.data;
          if (!upstream.Write(SerializeFrame(frame))) {
            *error = "upstream_h2_write_failed";
            return false;
          }
        }
      } else if (event.kind == H2EventKind::kHeaders && event.stream_id == 1) {
        http1::ResponseHead head;
        if (!FromH2Response(event.headers, &head, error)) return false;
        if (head.status >= 100 && head.status < 200) continue;
        *response = head;
        headers_done = true;
        if (event.end_stream) done = true;
      } else if (event.kind == H2EventKind::kData && event.stream_id == 1) {
        *body += event.data;
        // Never grant credit for the final frame: the peer may already have
        // closed after END_STREAM and an extra write would look like failure.
        if (!event.data.empty() && !event.end_stream &&
            (!upstream.Write(connection.SendWindowUpdate(
                 0, event.flow_control_bytes)) ||
             !upstream.Write(connection.SendWindowUpdate(
                 1, event.flow_control_bytes)))) {
          *error = "upstream_h2_window_failed";
          return false;
        }
        if (event.end_stream) done = true;
      } else if (event.kind == H2EventKind::kRstStream &&
                 event.stream_id == 1) {
        *error = "upstream_h2_reset";
        return false;
      } else if (event.kind == H2EventKind::kGoAway && !done) {
        *error = "upstream_h2_goaway";
        return false;
      }
    }
    if (!flush_body()) return false;
  }
  if (!headers_done) {
    *error = "upstream_h2_missing_headers";
    return false;
  }
  if (exchange.method == "HEAD" || response->status == 204 ||
      response->status == 304) {
    body->clear();
  }
  return true;
}
}  // namespace
ProtocolSession::ProtocolSession(interceptors::InterceptorChain* chain,
                                 ProtocolOptions options,
                                 ProtocolCapture capture,
                                 const std::atomic<bool>* running)
    : chain_(chain),
      options_(std::move(options)),
      capture_(std::move(capture)),
      running_(running) {}
std::unique_ptr<net::Stream> ProtocolSession::Connect(const std::string& host,
                                                      uint16_t port,
                                                      std::string* error) {
  return options_.connect ? options_.connect(host, port, error)
                          : net::Stream::Connect(host, port, error);
}
bool ProtocolSession::Handle(net::Stream& client, std::string* error) {
  std::string head;
  if (!client.Head(&head)) {
    *error = "request_head_incomplete";
    return false;
  }
  if (head == std::string(kH2Preface, kH2PrefaceHead)) {
    std::string tail;
    if (!client.Exact(6, &tail) || tail != "SM\r\n\r\n") return false;
    return H2(client, "http", error);
  }
  http1::RequestHead request;
  std::size_t used;
  if (http1::ParseRequestHead(head, &used, &request, error) !=
      http1::ParseStatus::kOk)
    return false;
  if (request.method != "CONNECT") {
    client.PutBack(head);
    return Http(client, "http", "", error);
  }
  Url target;
  if (!ParseUrl("https://" + request.target, &target)) {
    *error = "invalid_connect_target";
    return false;
  }
  if (!client.Write("HTTP/1.1 200 Connection Established\r\n\r\n"))
    return false;
  if (Lower(HeaderOf(request.headers, "X-Aquascope-Transport")) == "http") {
    // The tunnel marker only promises "not TLS". Cleartext HTTP/2 prior
    // knowledge starts with the connection preface, which must not reach the
    // HTTP/1.1 parser: it would emit a bogus PRI request upstream and the h2
    // client would abort with a protocol error.
    std::string plaintext_head;
    if (!client.Head(&plaintext_head)) {
      *error = "request_head_incomplete";
      return false;
    }
    if (plaintext_head == std::string(kH2Preface, kH2PrefaceHead)) {
      std::string tail;
      if (!client.Exact(6, &tail) || tail != "SM\r\n\r\n") return false;
      // h2c has no TLS layer to terminate and the upstream leg only speaks
      // HTTP/1.1, so the preface and all frames are relayed byte for byte.
      client.PutBack(plaintext_head + tail);
      return Tunnel(client, target.host, target.port, false, error);
    }
    client.PutBack(plaintext_head);
    return Http(client, "http", request.target, error);
  }
  bool decrypt = options_.enable_ssl && options_.authority &&
                 (!options_.decrypt_host || options_.decrypt_host(target.host));
  if (!decrypt) return Tunnel(client, target.host, target.port, false, error);
  std::string first;
  if (!client.Exact(1, &first)) return false;
  client.PutBack(first);
  if (static_cast<unsigned char>(first[0]) != 0x16)
    return Tunnel(client, target.host, target.port, false, error);
  if (!client.StartServerTls(options_.authority, target.host, options_.http2,
                             error))
    return false;
  if (client.Protocol() == "h2") {
    std::string preface;
    if (!client.Exact(sizeof(kH2Preface) - 1, &preface) ||
        preface != kH2Preface) {
      *error = "invalid_h2_preface";
      return false;
    }
    return H2(client, "https", error);
  }
  if (!client.Exact(1, &first)) return false;
  client.PutBack(first);
  if (!std::isalpha(static_cast<unsigned char>(first[0])))
    return Tunnel(client, target.host, target.port, true, error);
  return Http(client, "https", request.target, error);
}
bool ProtocolSession::Http(net::Stream& client, const std::string& scheme,
                           const std::string& authority, std::string* error) {
  while (!running_ || running_->load()) {
    std::string head, body;
    if (!client.Head(&head)) return true;
    http1::RequestHead request;
    std::size_t used;
    if (http1::ParseRequestHead(head, &used, &request, error) !=
        http1::ParseStatus::kOk)
      return false;
    if (!authority.empty() && !http1::HasHeader(request.headers, "Host"))
      request.headers.push_back({"Host", authority});
    if (Lower(HeaderOf(request.headers, "Expect")) == "100-continue" &&
        !client.Write("HTTP/1.1 100 Continue\r\n\r\n"))
      return false;
    if (!Body(client, http1::FramingFromHeaders(request.headers, false),
              [&](const std::string& bytes) {
                body += bytes;
                return true;
              })) {
      *error = "request_body_incomplete";
      return false;
    }
    interceptors::Exchange exchange;
    bool ok =
        Exchange(&client, request, std::move(body), scheme, &exchange, error);
    if (!ok) {
      if (!exchange.response_started) {
        exchange.status = 502;
        exchange.response_reason = "Bad Gateway";
        exchange.response_body = *error;
        SendResponse(client, exchange);
      }
      return false;
    }
    if (exchange.status == 101 ||
        Lower(HeaderOf(request.headers, "Connection")) == "close" ||
        Lower(HeaderOf(exchange.response_headers, "Connection")) == "close")
      return true;
  }
  return true;
}
bool ProtocolSession::Exchange(
    net::Stream* client, http1::RequestHead request, std::string body,
    const std::string& scheme, interceptors::Exchange* e, std::string* error,
    std::function<bool(const interceptors::Exchange&)> stream_head,
    std::function<bool(const std::string&)> stream_bytes) {
  auto chain = chain_->Freeze();
  e->protocol = request.version == "HTTP/2" ? "HTTP/2" : "HTTP/1.1";
  e->request_id = capture_.next_id ? capture_.next_id() : 1;
  e->epoch = options_.epoch;
  e->method = request.method;
  e->url =
      request.target.find("://") != std::string::npos
          ? request.target
          : scheme + "://" + HeaderOf(request.headers, "Host") + request.target;
  e->connect_url = e->url;
  e->request_headers = request.headers;
  e->request_body = std::move(body);
  chain->Run(interceptors::Hook::kPreConnect, e);
  if (capture_.begin) capture_.begin(*e);
  bool completed = false;
  struct CompleteOnError {
    std::function<void()> run;
    ~CompleteOnError() { run(); }
  } finalizer{[&] {
    struct End {
      std::function<void()> run;
      ~End() { run(); }
    } end{[&] {
      if (capture_.end) capture_.end(e->request_id);
    }};
    if (completed) return;
    if (e->status == 0) {
      e->status = 502;
      e->response_reason = "Bad Gateway";
      e->response_body = *error;
    }
    e->error = *error;
    chain->Run(interceptors::Hook::kOnError, e);
    if (capture_.complete) capture_.complete(*e);
  }};
  const auto original_url = e->url;
  bool blocked = chain->Run(interceptors::Hook::kOnRequest, e) ==
                     interceptors::ChainResult::kShortCircuit ||
                 e->blocked_request;
  if (running_ && !running_->load()) {
    *error = "runtime_stopped";
    return false;
  }
  if (e->connect_url == original_url) e->connect_url = e->url;
  Remove(&e->request_headers, "Transfer-Encoding");
  if (!e->request_body.empty() ||
      http1::HasHeader(e->request_headers, "Content-Length"))
    Set(&e->request_headers, "Content-Length",
        std::to_string(e->request_body.size()));
  bool synthetic = !blocked && (chain->Run(interceptors::Hook::kExecute, e) ==
                                    interceptors::ChainResult::kShortCircuit ||
                                e->synthetic_response);
  if (blocked) {
    e->status = 403;
    e->response_reason = "Blocked";
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    return !client || SendResponse(*client, *e);
  }
  if (synthetic) {
    if (!e->status) e->status = 200;
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    return !client || SendResponse(*client, *e);
  }
  Url url, endpoint;
  if (!ParseUrl(e->url, &url) ||
      !ParseUrl(e->connect_url.empty() ? e->url : e->connect_url, &endpoint)) {
    *error = "invalid_upstream_url";
    return false;
  }
  auto upstream = Connect(endpoint.host, endpoint.port, error);
  if (!upstream) return false;
  tls::ClientCertificate certificate;
  std::string client_cert_error;
  const bool matched = options_.client_certificates &&
                       options_.client_certificates->Match(
                           url.host, &certificate, &client_cert_error);
  if (url.scheme == "https" &&
      !upstream->StartClientTls(url.host, options_.upstream_ca_pem, error,
                                options_.http2, options_.upstream_ca_directory,
                                matched ? &certificate : nullptr))
    return false;
  ++e->upstream_connections;
  // ALPN decides the origin framing. An h2-only origin must never receive an
  // HTTP/1.1 request line on the negotiated connection; origins that select
  // http/1.1 keep the existing serialization below.
  if (url.scheme == "https" && upstream->Protocol() == "h2") {
    http1::ResponseHead response;
    std::string body;
    if (!UpstreamH2(*upstream, url.scheme, url.authority, url.path, *e,
                    &response, &body, error))
      return false;
    e->status = response.status;
    e->response_reason = response.reason;
    e->response_headers = response.headers;
    e->response_body = std::move(body);
    chain->Run(interceptors::Hook::kOnResponse, e);
    if (e->blocked_response) {
      e->status = 403;
      e->response_reason = "Blocked";
      e->response_body.clear();
    }
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    return !client || SendResponse(*client, *e);
  }
  request.method = e->method;
  request.target = url.path;
  // The upstream leg is always HTTP/1.1, whatever the client spoke. Keeping a
  // client "HTTP/2" version here writes an invalid request line
  // ("GET /x HTTP/2") that real origins answer with 400.
  request.version = "HTTP/1.1";
  request.headers = e->request_headers;
  Remove(&request.headers, "Proxy-Connection");
  Remove(&request.headers, "Proxy-Authorization");
  Remove(&request.headers, "Transfer-Encoding");
  Remove(&request.headers, "Expect");
  Set(&request.headers, "Host", url.authority);
  if (!e->request_body.empty() ||
      http1::HasHeader(request.headers, "Content-Length"))
    Set(&request.headers, "Content-Length",
        std::to_string(e->request_body.size()));
  if (!upstream->Write(http1::SerializeRequestHead(request)) ||
      !upstream->Write(e->request_body)) {
    *error = "upstream_write_failed";
    return false;
  }
  http1::ResponseHead response;
  std::string head;
  std::size_t used;
  do {
    if (!upstream->Head(&head) ||
        http1::ParseResponseHead(head, &used, &response, error) !=
            http1::ParseStatus::kOk) {
      *error = "response_head_incomplete";
      return false;
    }
  } while (response.status >= 100 && response.status < 200 &&
           response.status != 101);
  e->status = response.status;
  e->response_reason = response.reason;
  e->response_headers = response.headers;
  bool streaming = Lower(HeaderOf(response.headers, "Content-Type"))
                       .find("text/event-stream") != std::string::npos;
  if (response.status == 101) {
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    if (!client) {
      *error = "h2_upgrade_requires_extended_connect";
      return false;
    }
    response.headers = e->response_headers;
    e->response_started = true;
    if (!client->Write(http1::SerializeResponseHead(response))) return false;
    return Pump(*client, *upstream, e->request_id, "websocket", error);
  }
  auto framing = http1::FramingFromHeaders(response.headers, true);
  if (e->method == "HEAD" || e->status == 204 || e->status == 304)
    framing.kind = http1::BodyKind::kNone;
  if (streaming && (client || stream_bytes)) {
    chain->Run(interceptors::Hook::kOnResponse, e);
    completed = true;
    if (capture_.complete) capture_.complete(*e);
    response.status = e->status;
    response.headers = e->response_headers;
    Remove(&response.headers, "Content-Length");
    Set(&response.headers, "Transfer-Encoding", "chunked");
    e->response_started = true;
    if (client ? !client->Write(http1::SerializeResponseHead(response))
               : !stream_head(*e))
      return false;
    streams::SseParser parser;
    bool ok = Body(*upstream, framing, [&](const std::string& bytes) {
      if (capture_.bytes) capture_.bytes(e->request_id, 1, bytes);
      std::vector<streams::SseEvent> events;
      parser.Feed(bytes, &events);
      for (const auto& event : events)
        if (capture_.frame) capture_.frame(e->request_id, 1, event.data, 1);
      if (stream_bytes) return stream_bytes(bytes);
      std::ostringstream size;
      size << std::hex << bytes.size();
      return client->Write(size.str() + "\r\n" + bytes + "\r\n");
    });
    if (ok && client) client->Write("0\r\n\r\n");
    return ok;
  }
  if (!Body(*upstream, framing, [&](const std::string& bytes) {
        e->response_body += bytes;
        return true;
      })) {
    *error = "response_body_incomplete";
    return false;
  }
  chain->Run(interceptors::Hook::kOnResponse, e);
  if (e->blocked_response) {
    e->status = 403;
    e->response_reason = "Blocked";
    e->response_body.clear();
  }
  completed = true;
  if (capture_.complete) capture_.complete(*e);
  return !client || SendResponse(*client, *e);
}
bool ProtocolSession::Tunnel(net::Stream& client, const std::string& host,
                             uint16_t port, bool tls_upstream,
                             std::string* error) {
  auto upstream = Connect(host, port, error);
  if (!upstream) return false;
  if (tls_upstream &&
      !upstream->StartClientTls(host, options_.upstream_ca_pem, error, false,
                                options_.upstream_ca_directory))
    return false;
  interceptors::Exchange e;
  e.request_id = capture_.next_id ? capture_.next_id() : 1;
  e.method = "CONNECT";
  e.protocol = tls_upstream ? "TLS tunnel" : "TCP tunnel";
  e.url =
      (tls_upstream ? "tls://" : "tcp://") + host + ":" + std::to_string(port);
  e.status = 200;
  if (capture_.begin) capture_.begin(e);
  if (capture_.complete) capture_.complete(e);
  auto ok = Pump(client, *upstream, e.request_id, "mqtt", error);
  if (capture_.end) capture_.end(e.request_id);
  return ok;
}
bool ProtocolSession::Pump(net::Stream& client, net::Stream& upstream,
                           uint64_t id, const std::string& kind,
                           std::string* error) {
  streams::WsParser ws[2];
  ws[1].SetClientMode(true);
  streams::MqttParser mqtt[2];
  char data[16384];
  while (!running_ || running_->load()) {
    for (unsigned side = 0; side < 2; ++side) {
      auto& from = side ? upstream : client;
      auto& to = side ? client : upstream;
      if (!from.Ready(20)) continue;
      int n = from.Read(data, sizeof(data));
      if (n <= 0) return n == 0;
      std::string bytes(data, n);
      if (!to.Write(bytes)) {
        *error = "stream_write_failed";
        return false;
      }
      if (capture_.bytes) capture_.bytes(id, side, bytes);
      if (kind == "websocket") {
        std::vector<streams::WsFrame> frames;
        if (ws[side].Feed(bytes, &frames, error) ==
            streams::WsParseStatus::kInvalid)
          return false;
        for (const auto& frame : frames)
          if (capture_.frame)
            capture_.frame(id, side, frame.payload,
                           static_cast<uint32_t>(frame.opcode));
      } else {
        std::vector<streams::MqttPacket> packets;
        if (mqtt[side].Feed(bytes, &packets, error) ==
            streams::MqttParseStatus::kInvalid)
          continue;
        for (const auto& packet : packets)
          if (capture_.frame)
            capture_.frame(id, side, packet.payload,
                           static_cast<uint32_t>(packet.type));
      }
    }
  }
  return true;
}

bool ProtocolSession::H2(net::Stream& client, const std::string& scheme,
                         std::string* error) {
  using namespace http2;
  H2Connection connection(true);
  if (!client.Write(SerializeSettings({}, false))) return false;
  struct Pipe {
    std::mutex mutex;
    std::condition_variable changed;
    std::deque<std::string> chunks;
    std::size_t bytes = 0;
    interceptors::Exchange head;
    bool headers = false, streaming = false, done = false, cancelled = false;
  };
  struct Pending {
    http1::RequestHead request;
    std::string body;
    std::future<void> work;
    std::shared_ptr<Pipe> pipe = std::make_shared<Pipe>();
    bool started = false, headers = false;
    std::string output;
    std::size_t sent = 0;
  };
  std::map<uint32_t, Pending> pending;
  auto cancel = [](const std::shared_ptr<Pipe>& pipe) {
    {
      std::lock_guard<std::mutex> lock(pipe->mutex);
      pipe->cancelled = true;
    }
    pipe->changed.notify_all();
  };
  struct CancelAll {
    std::function<void()> run;
    ~CancelAll() { run(); }
  } cleanup{[&] {
    for (auto& item : pending) cancel(item.second.pipe);
  }};
  auto start = [&](uint32_t id) {
    auto& p = pending[id];
    if (p.started) return;
    p.started = true;
    auto request = p.request;
    auto body = std::move(p.body);
    auto pipe = p.pipe;
    const std::string exchange_scheme = scheme;
    p.work =
        std::async(std::launch::async,
                   [this, request, body = std::move(body), pipe,
                    exchange_scheme]() mutable {
                     interceptors::Exchange e;
                     std::string why;
                     auto head = [pipe](const interceptors::Exchange& e) {
                       std::lock_guard<std::mutex> lock(pipe->mutex);
                       if (pipe->cancelled) return false;
                       pipe->head = e;
                       pipe->headers = true;
                       pipe->streaming = true;
                       return true;
                     };
                     auto bytes = [pipe](const std::string& data) {
                       std::unique_lock<std::mutex> lock(pipe->mutex);
                       pipe->changed.wait(lock, [&] {
                         return pipe->cancelled || pipe->bytes < 1024u * 1024u;
                       });
                       if (pipe->cancelled) return false;
                       pipe->chunks.push_back(data);
                       pipe->bytes += data.size();
                       return true;
                     };
                     bool ok = Exchange(nullptr, request, std::move(body),
                                        exchange_scheme, &e, &why, head,
                                        bytes);
                     std::lock_guard<std::mutex> lock(pipe->mutex);
                     if (!pipe->headers) {
                       if (!ok) {
                         e.status = 502;
                         e.response_reason = "Bad Gateway";
                         e.response_body = why;
                       }
                       pipe->head = e;
                       pipe->headers = true;
                       if (!e.response_body.empty()) {
                         pipe->bytes = e.response_body.size();
                         pipe->chunks.push_back(std::move(e.response_body));
                       }
                     }
                     pipe->done = true;
                   });
  };
  while ((!running_ || running_->load()) && !connection.goaway()) {
    for (auto it = pending.begin(); it != pending.end();) {
      auto& p = it->second;
      bool erase = false;
      {
        std::lock_guard<std::mutex> lock(p.pipe->mutex);
        if (!p.headers && p.pipe->headers) {
          auto& e = p.pipe->head;
          http1::ResponseHead head{"HTTP/2", e.status, e.response_reason,
                                   e.response_headers};
          Remove(&head.headers, "Transfer-Encoding");
          if (p.pipe->streaming)
            Remove(&head.headers, "Content-Length");
          else
            Set(&head.headers, "Content-Length", std::to_string(p.pipe->bytes));
          if (!client.Write(connection.SendHeaders(
                  it->first, FromH1Response(head), false)))
            return false;
          p.headers = true;
        }
        if (p.headers && p.output.empty() && !p.pipe->chunks.empty()) {
          p.output = std::move(p.pipe->chunks.front());
          p.pipe->chunks.pop_front();
          p.pipe->bytes -= p.output.size();
          p.sent = 0;
          p.pipe->changed.notify_all();
        }
        erase = p.headers && p.pipe->done && p.pipe->chunks.empty() &&
                p.output.empty();
      }
      while (p.sent < p.output.size() && connection.SendWindow(it->first)) {
        auto count = std::min<std::size_t>({16384, p.output.size() - p.sent,
                                            connection.SendWindow(it->first)});
        auto wire = connection.SendData(it->first,
                                        p.output.substr(p.sent, count), false);
        if (wire.empty() || !client.Write(wire)) return false;
        p.sent += count;
      }
      if (p.sent == p.output.size()) p.output.clear();
      if (erase) {
        if (!client.Write(connection.SendData(it->first, "", true)))
          return false;
        it = pending.erase(it);
      } else
        ++it;
    }
    if (!client.Ready(25)) continue;
    char bytes[16384];
    int n = client.Read(bytes, sizeof(bytes));
    if (n <= 0) return n == 0;
    std::vector<H2Event> events;
    if (!connection.Receive(std::string(bytes, n), &events, error))
      return false;
    for (const auto& event : events) {
      if (event.kind == H2EventKind::kSettings && !event.ack) {
        if (!client.Write(connection.SendSettingsAck())) return false;
      } else if (event.kind == H2EventKind::kPing && !event.ack) {
        Frame frame;
        frame.header.type = FrameType::kPing;
        frame.header.flags = kFlagAck;
        frame.payload = event.data;
        if (!client.Write(SerializeFrame(frame))) return false;
      } else if (event.kind == H2EventKind::kHeaders) {
        if (pending.size() >= 200) {
          client.Write(connection.SendRst(event.stream_id, 7));
          continue;
        }
        auto& p = pending[event.stream_id];
        if (p.started) {
          *error = "duplicate_h2_headers";
          return false;
        }
        if (!FromH2Request(event.headers, &p.request, error)) return false;
        if (event.end_stream) start(event.stream_id);
      } else if (event.kind == H2EventKind::kData) {
        auto it = pending.find(event.stream_id);
        if (it == pending.end() || it->second.started) {
          client.Write(connection.SendRst(event.stream_id, 5));
          continue;
        }
        it->second.body += event.data;
        if (!event.data.empty()) {
          client.Write(
              connection.SendWindowUpdate(0, event.flow_control_bytes));
          client.Write(connection.SendWindowUpdate(event.stream_id,
                                                   event.flow_control_bytes));
        }
        if (event.end_stream) start(event.stream_id);
      } else if (event.kind == H2EventKind::kRstStream) {
        auto it = pending.find(event.stream_id);
        if (it != pending.end()) {
          cancel(it->second.pipe);
          pending.erase(it);
        }
      }
    }
  }
  return true;
}
}  // namespace aquascope::runtime
