#include <openssl/evp.h>
#include <zlib.h>

#include <algorithm>
#include <cstdlib>
#include <filesystem>
#include <future>
#include <iostream>
#include <map>
#include <mutex>
#include <set>
#include <thread>

#ifdef _WIN32
#include <winsock2.h>
#else
#include <sys/socket.h>
#endif

#include "http2/connection.h"
#include "net/listener.h"
#include "net/stream.h"
#include "runtime/json_helpers.h"
#include "runtime/native_backend.h"
#include "storage/atomic_file.h"
#include "streams/ws.h"

using namespace aquascope;
namespace aquascope::runtime {
// Debug-only test hook defined in protocol.cpp; absent from Release/OHOS.
extern std::size_t g_test_buffered_body_limit;
}  // namespace aquascope::runtime
namespace {
int failures = 0;
void Check(bool value, const std::string& name) {
  if (!value) {
    ++failures;
    std::cerr << "FAIL: " << name << '\n';
  }
}
// Upstream request lines, so the tests can prove what the proxy actually wrote
// on the origin leg instead of only looking at the client facing bytes.
std::mutex lines_mutex;
std::vector<std::string> request_lines;
void RecordRequestLine(const std::string& head) {
  const auto end = head.find("\r\n");
  std::lock_guard<std::mutex> lock(lines_mutex);
  request_lines.push_back(head.substr(0, end));
}
bool SawRequestLine(const std::string& line) {
  std::lock_guard<std::mutex> lock(lines_mutex);
  return std::find(request_lines.begin(), request_lines.end(), line) !=
         request_lines.end();
}
struct Origin {
  net::Listener listener;
  std::atomic<bool> running{true};
  std::thread acceptor;
  std::vector<std::thread> workers;
  using Handler = std::function<void(net::Stream&)>;
  explicit Origin(Handler handler) {
    std::string error;
    if (!listener.Start(0, &error)) throw std::runtime_error(error);
    acceptor = std::thread([this, handler] {
      while (running.load()) {
        net::SocketHandle fd = -1;
        if (!listener.Accept(50, &fd)) continue;
        workers.emplace_back([this, fd, handler] {
          net::Stream stream(fd);
          handler(stream);
          listener.CloseConnection(fd);
        });
      }
    });
  }
  ~Origin() {
    running.store(false);
    listener.Stop(100);
    acceptor.join();
    for (auto& worker : workers) worker.join();
  }
  uint16_t port() const { return static_cast<uint16_t>(listener.port()); }
};
std::unique_ptr<net::Stream> ConnectProxy(uint16_t proxy, uint16_t origin,
                                          const std::string& ca,
                                          bool h2 = false,
                                          const std::string& transport = "") {
  std::string error;
  auto stream = net::Stream::Connect("127.0.0.1", proxy, &error);
  if (!stream) throw std::runtime_error(error);
  const std::string authority = "127.0.0.1:" + std::to_string(origin);
  // `transport` marks a CONNECT that carries cleartext HTTP. Without it the
  // proxy cannot tell the tunnel apart from TLS and takes the raw Tunnel()
  // path, which never runs the HTTP/1.1 exchange under test.
  stream->Write("CONNECT " + authority + " HTTP/1.1\r\nHost: 127.0.0.1\r\n" +
                (transport.empty() ? std::string()
                                   : "X-Aquascope-Transport: " + transport +
                                         "\r\n") +
                "\r\n");
  std::string head;
  if (!stream->Head(&head) || head.find("200") == std::string::npos)
    throw std::runtime_error("CONNECT failed");
  if (!ca.empty() && !stream->StartClientTls("127.0.0.1", ca, &error, h2))
    throw std::runtime_error("client TLS failed: " + error);
  return stream;
}
std::string Response(net::Stream& stream) {
  std::string head, error;
  if (!stream.Head(&head)) return "";
  http1::ResponseHead parsed;
  std::size_t used;
  if (http1::ParseResponseHead(head, &used, &parsed, &error) !=
      http1::ParseStatus::kOk)
    return "";
  auto lengths = http1::HeaderValues(parsed.headers, "Content-Length");
  std::string body;
  if (!lengths.empty() && !stream.Exact(std::stoull(lengths.front()), &body))
    return "";
  return std::to_string(parsed.status) + ":" + body;
}

std::string ResponseHeadOnly(net::Stream& stream) {
  std::string head;
  return stream.Head(&head) ? head : std::string();
}

// Same as Response(), but keeps the head so a test can also assert the
// advertised framing (Content-Length and headers) next to the status and body.
std::string ResponseWithHead(net::Stream& stream, std::string* head_out) {
  std::string error;
  if (!stream.Head(head_out)) return "";
  http1::ResponseHead parsed;
  std::size_t used;
  if (http1::ParseResponseHead(*head_out, &used, &parsed, &error) !=
      http1::ParseStatus::kOk)
    return "";
  auto lengths = http1::HeaderValues(parsed.headers, "Content-Length");
  std::string body;
  if (!lengths.empty() && !stream.Exact(std::stoull(lengths.front()), &body))
    return "";
  return std::to_string(parsed.status) + ":" + body;
}
// Issues one GET on an already negotiated h2 client connection and returns the
// response body, or an empty string when the exchange did not complete.
std::string H2Fetch(net::Stream& client, http2::H2Connection& connection,
                    uint32_t id, const std::string& authority) {
  client.Write(connection.SendHeaders(
      id, {{":method", "GET"},
           {":scheme", "https"},
           {":authority", authority},
           {":path", "/" + std::to_string(id)}},
      true));
  std::string body;
  while (true) {
    if (!client.Ready(5000)) {
      return std::string();
    }
    char bytes[16384];
    const int n = client.Read(bytes, sizeof(bytes));
    if (n <= 0) {
      return std::string();
    }
    std::vector<http2::H2Event> events;
    std::string error;
    if (!connection.Receive(std::string(bytes, n), &events, &error)) {
      return std::string();
    }
    bool done = false;
    for (const auto& event : events) {
      if (event.kind == http2::H2EventKind::kSettings && !event.ack)
        client.Write(connection.SendSettingsAck());
      if (event.kind == http2::H2EventKind::kHeaders && event.stream_id == id) {
        for (const auto& header : event.headers)
          if (header.name == ":status" && header.value != "200") {
            return std::string();
          }
        done = event.end_stream;
      }
      if (event.kind == http2::H2EventKind::kData && event.stream_id == id) {
        body += event.data;
        if (!event.data.empty())
          client.Write(connection.SendWindowUpdate(0, event.flow_control_bytes));
        if (event.end_stream) done = true;
      }
    }
    if (done) return body;
  }
}
// Issues several GET streams on one client h2 connection at once and reads
// until every stream ends. Unlike calling H2Fetch from multiple threads, the
// client-side H2Connection and socket stay owned by this one thread.
std::map<uint32_t, std::string> H2FetchMany(net::Stream& client,
                                            const std::string& authority,
                                            int count) {
  std::map<uint32_t, std::string> bodies;
  std::map<uint32_t, bool> ended;
  http2::H2Connection connection(false);
  client.Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
               http2::SerializeSettings({}, false));
  for (int i = 0; i < count; ++i) {
    const uint32_t id = static_cast<uint32_t>(2 * i + 1);
    bodies[id] = "";
    ended[id] = false;
    client.Write(connection.SendHeaders(
        id, {{":method", "GET"},
             {":scheme", "https"},
             {":authority", authority},
             {":path", "/" + std::to_string(id)}},
        true));
  }
  int remaining = count;
  while (remaining > 0) {
    if (!client.Ready(10000)) return bodies;
    char bytes[16384];
    const int n = client.Read(bytes, sizeof(bytes));
    if (n <= 0) return bodies;
    std::vector<http2::H2Event> events;
    std::string error;
    if (!connection.Receive(std::string(bytes, n), &events, &error))
      return bodies;
    for (const auto& event : events) {
      if (event.kind == http2::H2EventKind::kSettings && !event.ack)
        client.Write(connection.SendSettingsAck());
      if (event.kind == http2::H2EventKind::kData && event.stream_id != 0) {
        auto found = bodies.find(event.stream_id);
        if (found != bodies.end()) found->second += event.data;
        if (!event.data.empty())
          client.Write(
              connection.SendWindowUpdate(0, event.flow_control_bytes));
      }
      if ((event.kind == http2::H2EventKind::kHeaders ||
           event.kind == http2::H2EventKind::kData) &&
          event.end_stream && ended.count(event.stream_id) &&
          !ended[event.stream_id]) {
        ended[event.stream_id] = true;
        --remaining;
      }
    }
  }
  return bodies;
}
// Windows turns "close with unread inbound bytes" into RST, which can discard
// the last response DATA before the peer reads it. Origins that finish after a
// fixed number of requests drain briefly before closing, like real servers
// that half-close after their responses.
void DrainBeforeClose(net::Stream& stream, int milliseconds = 300) {
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
  while (std::chrono::steady_clock::now() < deadline) {
    if (!stream.Ready(20)) continue;
    char bytes[16384];
    if (stream.Read(bytes, sizeof(bytes)) <= 0) return;
  }
}
}  // namespace
int main() {
  auto root = (std::filesystem::temp_directory_path() /
               ("aquascope-protocol-" + std::to_string(runtime::NowMs())))
                  .string();
  std::filesystem::create_directories(root + "/.aquascope");
  tls::CertificateAuthority ca;
  std::string error, pem;
  Check(ca.GenerateToFiles(root + "/ca.crt", root + "/ca_key.pem", &error),
        "test CA generated");
  storage::ReadFileBytes(root + "/ca.crt", &pem);
  auto preferences = json::Value::Object();
  preferences.Set("nativeUpstreamCaPem", json::Value::String(pem));
  storage::AtomicWriteFile(root + "/ui_config.json",
                           json::Serialize(preferences), false);
  storage::AtomicWriteFile(
      root + "/.aquascope/config.cnf",
      "{\"port\":0,\"enableSsl\":true,\"enabledHttp2\":true}", false);
  tls::CertificateMaterial client_certificate;
  Check(ca.IssueClient("native-client", &client_certificate, &error) ==
            tls::TlsStatus::kOk,
        "client certificate issued");
  std::filesystem::create_directories(root + "/client_certificates");
  storage::AtomicWriteFile(root + "/client_certificates/native.crt",
                           client_certificate.cert_pem, false);
  storage::AtomicWriteFile(root + "/client_certificates/native.key",
                           client_certificate.key_pem, false);
  storage::AtomicWriteFile(
      root + "/client_certificates.json",
      R"({"enabled":true,"list":[{"id":"native","domains":["127.0.0.1"]}]})",
      false);
  try {
    Origin https([&](net::Stream& stream) {
      std::string why, head;
      if (!stream.StartServerTls(&ca, "127.0.0.1", false, &why) ||
          !stream.Head(&head))
        return;
      RecordRequestLine(head);
      std::string body = head.find("/large") != std::string::npos
                             ? std::string(100000, 'x')
                             : "verified-upstream";
      stream.Write(
          "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
          std::to_string(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
    });
    runtime::NativeBackend app(root);
    Check(app.SetCapture(true), "production protocol listener starts");
    {
      Check(app.Handle("setConfig", R"({"id":"https","enabled":false})").ok,
            "HTTPS disabled for plaintext tunnel regression");
      Origin plain([](net::Stream& stream) {
        std::string head;
        if (stream.Head(&head))
          stream.Write(
              "HTTP/1.1 200 OK\r\nContent-Length: 17\r\nConnection: "
              "close\r\n\r\ninner-native-http");
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      const auto authority = "127.0.0.1:" + std::to_string(plain.port());
      client->Write("CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority +
                    "\r\nX-Aquascope-Transport: http\r\n\r\n");
      std::string head;
      Check(client->Head(&head), "VPN plaintext CONNECT accepted");
      client->Write("GET /connect-http HTTP/1.1\r\nHost: " + authority +
                    "\r\nConnection: close\r\n\r\n");
      Check(Response(*client) == "200:inner-native-http",
            "VPN CONNECT plaintext uses real HTTP transaction path");
      query::QueryPage page;
      app.index().Query(0, 200, &page);
      bool captured = false;
      for (const auto& row : page.items)
        captured =
            captured || (row.method == "GET" &&
                         row.url == "http://" + authority + "/connect-http");
      Check(captured,
            "VPN plaintext URL and custom port appear in capture index with "
            "HTTPS disabled");
      Check(app.Handle("setConfig", R"({"id":"https","enabled":true})").ok,
            "HTTPS restored after plaintext tunnel regression");
    }

    {
      // Header phase: a Surge request script without requires-body answers the
      // upload from the head alone. The client advertises a 1 MB body and sends
      // none, so a body-buffering implementation would block until the test
      // timeout instead of producing this response.
      Check(app.CallMcp("create_plugin",
                        R"({"name":"early","module":"[Script]\nhttp-request ^https?://early\\.test/ script-path=early.js\n","files":{"early.js":"$done({response:{status:418, headers:{'Content-Type':'text/plain'}, body:'early-local'}});"}})")
                .ok,
            "early-response plugin is committed");
      // A freshly created category is disabled by design (EmptyRules writes
      // `enabled:false`); the category switch is setConfig, not the per-rule
      // set_rules_enabled tool.
      Check(app.Handle("setConfig", R"({"id":"plugin","enabled":true})").ok,
            "plugin category is enabled");
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!client) {
        Check(false, "early-response client connects");
      } else {
        client->Write(
            "POST http://early.test/upload HTTP/1.1\r\nHost: early.test\r\n"
            "Content-Length: 1000000\r\nConnection: close\r\n\r\n");
        Check(client->Ready(3000),
              "header-phase script answers before the request body arrives");
        Check(Response(*client) == "418:early-local",
              "header-phase script returns a local response without the body");
      }
      Check(app.CallMcp("create_surge_rule",
                        R"({"type":"DOMAIN","value":"early-reject.test","policy":"REJECT"})")
                .ok,
            "early-reject surge rule is committed");
      Check(app.Handle("setConfig", R"({"id":"surge","enabled":true})").ok,
            "surge category is enabled");
      auto rejected = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!rejected) {
        Check(false, "early-reject client connects");
      } else {
        rejected->Write(
            "POST http://early-reject.test/upload HTTP/1.1\r\nHost: "
            "early-reject.test\r\nContent-Length: 1000000\r\nConnection: "
            "close\r\n\r\n");
        Check(rejected->Ready(3000),
              "surge rejection answers before the request body arrives");
        Check(ResponseHeadOnly(*rejected).find(" 403 ") != std::string::npos,
              "surge REJECT blocks an upload from the header phase");
      }

      // The origin echoes the request body it actually received, so the test
      // can prove the replacement reached the wire and Content-Length followed.
      Check(app.CallMcp("create_plugin",
                        R"({"name":"rewritebody","module":"[Script]\nhttp-request ^https?://127\\.0\\.0\\.1:[0-9]+/rewrite-body script-path=rw.js\n","files":{"rw.js":"$done({body:'replaced-by-header'});"}})")
                .ok,
            "body-replacement plugin is committed");
      Check(app.Handle("setConfig", R"({"id":"plugin","enabled":true})").ok,
            "plugin category is enabled for body replacement");
      Origin echo_body([&](net::Stream& stream) {
        std::string head;
        if (!stream.Head(&head)) return;
        auto lengths = aquascope::http1::HeaderValues(
            [&head] {
              aquascope::http1::RequestHead parsed;
              std::size_t used;
              std::string why;
              aquascope::http1::ParseRequestHead(head, &used, &parsed, &why);
              return parsed.headers;
            }(),
            "Content-Length");
        std::string body;
        if (!lengths.empty() && !stream.Exact(std::stoull(lengths.front()), &body))
          return;
        stream.Write("HTTP/1.1 200 OK\r\nContent-Length: " +
                     std::to_string(body.size()) +
                     "\r\nConnection: close\r\n\r\n" + body);
      });
      auto rewrite = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!rewrite) {
        Check(false, "body-replacement client connects");
      } else {
        const std::string authority =
            "127.0.0.1:" + std::to_string(echo_body.port());
        rewrite->Write("POST http://" + authority +
                       "/rewrite-body HTTP/1.1\r\nHost: " +
                       authority +
                       "\r\nContent-Length: 5\r\nConnection: close\r\n\r\n"
                       "xxxxx");
        const std::string replaced = Response(*rewrite);
        Check(replaced == "200:replaced-by-header",
              "header-phase body replacement replaces the client body and its "
              "Content-Length");
      }
    }

    {
      // A 1xx, 204, 205 or 304 response cannot carry a payload (RFC 9110
      // 6.4.1). An upstream body for such a status must not reach the client
      // or the capture, and a requires-body response script must still run
      // because no body could ever follow. Both protocol stacks must also end
      // the response without a DATA frame.
      Check(app.CallMcp(
                "create_plugin",
                R"({"name":"nobody","module":"[Script]\nhttp-request ^https?://127\\.0\\.0\\.1:[0-9]+/reset205-h2 script-path=early205.js\nhttp-request ^https?://127\\.0\\.0\\.1:[0-9]+/reset1xx-h2 script-path=early1xx.js\nhttp-response ^https?://127\\.0\\.0\\.1:[0-9]+/reset205-script script-path=reset205.js, requires-body=true\n","files":{"early205.js":"$done({response:{status:205, headers:{'X-Reset':'h2'}, body:'h2-must-not-be-sent'}});","early1xx.js":"$done({response:{status:103, headers:{'X-Reset':'h2'}, body:'early-hints-must-not-be-sent'}});","reset205.js":"$done({response:{status:205, headers:{'X-Script-Ran':'yes'}, body:'must-not-be-sent'}});"}})")
                .ok,
            "reset-205 plugin is committed");
      Origin upstream205([&](net::Stream& stream) {
        std::string head;
        if (!stream.Head(&head)) return;
        stream.Write("HTTP/1.1 205 Reset Content\r\nContent-Length: 5\r\n"
                     "Connection: close\r\n\r\nabcde");
      });
      auto plain = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!plain) {
        Check(false, "reset-205 client connects");
      } else {
        const std::string authority =
            "127.0.0.1:" + std::to_string(upstream205.port());
        plain->Write("GET http://" + authority +
                     "/reset205-upstream HTTP/1.1\r\nHost: " + authority +
                     "\r\nConnection: close\r\n\r\n");
        std::string head;
        Check(ResponseWithHead(*plain, &head) == "205:",
              "a 205 drops its upstream payload before the client body");
        Check(head.find("Content-Length: 0") != std::string::npos,
              "a 205 advertises Content-Length: 0");
        Check(head.find("abcde") == std::string::npos,
              "the upstream 205 payload never reaches the client");
        query::QueryPage page;
        app.index().Query(0, 200, &page);
        bool captured_without_body = false;
        for (const auto& row : page.items) {
          if (row.url == "http://" + authority + "/reset205-upstream") {
            captured_without_body = row.response_bytes == 0;
          }
        }
        Check(captured_without_body,
              "a 205 records no response body bytes in the capture index");
      }
      auto scripted = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!scripted) {
        Check(false, "reset-205 script client connects");
      } else {
        const std::string authority =
            "127.0.0.1:" + std::to_string(upstream205.port());
        scripted->Write("GET http://" + authority +
                        "/reset205-script HTTP/1.1\r\nHost: " + authority +
                        "\r\nConnection: close\r\n\r\n");
        std::string head;
        Check(ResponseWithHead(*scripted, &head) == "205:",
              "a response script may still answer 205 without a body");
        Check(head.find("X-Script-Ran: yes") != std::string::npos,
              "a requires-body response script runs when the status forbids "
              "a body");
        Check(head.find("must-not-be-sent") == std::string::npos,
              "a 205 written by a response script reaches the client without "
              "its body");
      }
      // The same statuses on HTTP/2 must end the stream on the response
      // HEADERS frame and never emit a DATA frame.
      auto h2_client = ConnectProxy(app.port(), https.port(), pem, true);
      if (!h2_client || h2_client->Protocol() != "h2") {
        Check(false, "reset-205 h2 connection negotiates h2");
      } else {
        http2::H2Connection connection(false);
        const std::string authority =
            "127.0.0.1:" + std::to_string(https.port());
        h2_client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                         http2::SerializeSettings({}, false));
        struct Frames {
          int status = 0;
          bool data = false;
          bool ended = false;
        };
        std::map<uint32_t, Frames> frames;
        auto send = [&](uint32_t id, const std::string& path) {
          h2_client->Write(connection.SendHeaders(
              id,
              {{":method", "GET"},
               {":scheme", "https"},
               {":authority", authority},
               {":path", path}},
              true));
        };
        auto pump = [&](std::size_t want) {
          const auto deadline =
              std::chrono::steady_clock::now() + std::chrono::seconds(10);
          while (frames.size() < want &&
                 std::chrono::steady_clock::now() < deadline) {
            if (!h2_client->Ready(100)) continue;
            char bytes[16384];
            const int received = h2_client->Read(bytes, sizeof(bytes));
            if (received <= 0) return;
            std::vector<http2::H2Event> events;
            if (!connection.Receive(std::string(bytes, received), &events,
                                    &error))
              return;
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack) {
                h2_client->Write(connection.SendSettingsAck());
                continue;
              }
              if (event.kind != http2::H2EventKind::kHeaders &&
                  event.kind != http2::H2EventKind::kData)
                continue;
              auto& record = frames[event.stream_id];
              if (event.kind == http2::H2EventKind::kHeaders) {
                for (const auto& header : event.headers) {
                  if (header.name == ":status")
                    record.status = std::stoi(header.value);
                }
                record.ended = record.ended || event.end_stream;
              } else {
                record.data = true;
              }
            }
          }
        };
        send(1, "/reset205-h2");
        send(3, "/reset1xx-h2");
        pump(2);
        Check(frames[1].status == 205, "h2 synthetic 205 keeps its status");
        Check(frames[1].ended && !frames[1].data,
              "h2 synthetic 205 ends on response HEADERS with no DATA frame");
        Check(frames[3].status == 103,
              "h2 synthetic 1xx keeps its status");
        Check(frames[3].ended && !frames[3].data,
              "h2 synthetic 1xx ends on response HEADERS with no DATA frame");
        h2_client.reset();
      }
    }

    {
      // HTTP/1.1 keep-alive after a header-phase body replacement. The origin
      // keeps the connection open and reports what it received, so the test
      // proves both halves: the rewritten body crossed the wire with its own
      // Content-Length, and the next request on the same client connection is
      // parsed instead of being mistaken for leftover body bytes.
      Origin keep_alive([&](net::Stream& stream) {
        for (int index = 0; index < 2; ++index) {
          std::string head;
          if (!stream.Head(&head)) return;
          aquascope::http1::RequestHead parsed;
          std::size_t used;
          std::string why;
          if (aquascope::http1::ParseRequestHead(head, &used, &parsed, &why) !=
              aquascope::http1::ParseStatus::kOk)
            return;
          std::string body;
          auto lengths =
              aquascope::http1::HeaderValues(parsed.headers, "Content-Length");
          if (!lengths.empty() &&
              !stream.Exact(std::stoull(lengths.front()), &body))
            return;
          const std::string payload =
              parsed.target + "|" + std::to_string(body.size());
          stream.Write("HTTP/1.1 200 OK\r\nContent-Length: " +
                       std::to_string(payload.size()) + "\r\n\r\n" + payload);
        }
      });
      auto kept_alive = net::Stream::Connect("127.0.0.1", app.port(), &error);
      if (!kept_alive) {
        Check(false, "keep-alive client connects");
      } else {
        const std::string authority =
            "127.0.0.1:" + std::to_string(keep_alive.port());
        kept_alive->Write("POST http://" + authority +
                          "/rewrite-body HTTP/1.1\r\nHost: " + authority +
                          "\r\nContent-Length: 5\r\n\r\nxxxxx");
        Check(Response(*kept_alive) == "200:/rewrite-body|18",
              "the rewritten body reaches the origin with its replaced length");
        kept_alive->Write("GET http://" + authority +
                          "/second HTTP/1.1\r\nHost: " + authority + "\r\n\r\n");
        Check(Response(*kept_alive) == "200:/second|0",
              "the next request on the kept-alive connection is parsed");
      }
    }

    {
      // Cleartext HTTP/2 prior knowledge inside a plaintext CONNECT. The
      // tunnel marker only says "not TLS", so the proxy must not hand the
      // preface to the HTTP/1.1 parser; the bytes have to reach the origin
      // unchanged and come back the same way.
      const std::string preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
      const std::string settings("\x00\x00\x00\x04\x00\x00\x00\x00\x00", 9);
      const std::string marker = "h2c-tunnel-relayed";
      Origin h2c([&](net::Stream& stream) {
        std::string received, frames;
        if (!stream.Exact(preface.size(), &received) || received != preface)
          return;
        if (!stream.Exact(settings.size(), &frames) || frames != settings)
          return;
        stream.Write(marker);
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      const auto authority = "127.0.0.1:" + std::to_string(h2c.port());
      client->Write("CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority +
                    "\r\nX-Aquascope-Transport: http\r\n\r\n");
      std::string head;
      Check(client->Head(&head), "VPN h2c CONNECT accepted");
      client->Write(preface + settings);
      std::string relayed;
      Check(client->Exact(marker.size(), &relayed) && relayed == marker,
            "VPN CONNECT relays h2c prior knowledge byte for byte instead of "
            "parsing the preface as HTTP/1.1");
      query::QueryPage page;
      app.index().Query(0, 200, &page);
      bool opaque = false;
      for (const auto& row : page.items)
        opaque = opaque || (row.method == "CONNECT" && row.protocol == "TCP tunnel" &&
                            row.url == "tcp://" + authority);
      Check(opaque,
            "h2c CONNECT is labelled as an opaque tunnel, not HTTP/1.1");
    }

    {
      Origin mtls([&](net::Stream& stream) {
        std::string why, head;
        if (!stream.StartServerTls(&ca, "127.0.0.1", false, &why, pem) ||
            !stream.Head(&head))
          return;
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: "
            "close\r\n\r\nmtls");
      });
      auto client = ConnectProxy(app.port(), mtls.port(), pem);
      client->Write("GET /mutual HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(mtls.port()) +
                    "\r\nConnection: close\r\n\r\n");
      Check(Response(*client) == "200:mtls",
            "production TLS supplies only domain-matched client certificate to "
            "required mTLS origin");
    }
    {
      const std::string plain = "native-gzip-body";
      z_stream compressor{};
      deflateInit2(&compressor, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 31, 8,
                   Z_DEFAULT_STRATEGY);
      std::string gzip(256, '\0');
      compressor.next_in =
          reinterpret_cast<Bytef*>(const_cast<char*>(plain.data()));
      compressor.avail_in = plain.size();
      compressor.next_out = reinterpret_cast<Bytef*>(&gzip[0]);
      compressor.avail_out = gzip.size();
      deflate(&compressor, Z_FINISH);
      gzip.resize(compressor.total_out);
      deflateEnd(&compressor);
      Origin origin([&](net::Stream& stream) {
        std::string head;
        stream.Head(&head);
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Type: "
            "text/plain\r\nContent-Length: " +
            std::to_string(gzip.size()) + "\r\nConnection: close\r\n\r\n" +
            gzip);
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      const auto url =
          "http://127.0.0.1:" + std::to_string(origin.port()) + "/gzip";
      client->Write(
          "GET " + url +
          " HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
      Check(Response(*client) == "200:" + gzip,
            "proxy preserves original compressed wire bytes");
      query::QueryPage page;
      app.index().Query(0, 200, &page);
      for (const auto& row : page.items)
        if (row.url == url) {
          auto args = json::Value::Object();
          args.Set("id", json::Value::String(std::to_string(row.record_id)));
          args.Set("side", json::Value::String("response"));
          args.Set("mode", json::Value::String("auto"));
          auto result = app.Handle("getBody", json::Serialize(args));
          Check(result.ok && runtime::Text(runtime::Parse(result.output),
                                           "text") == plain,
                "native body inspector decodes gzip without changing stored or "
                "forwarded bytes");
        }
    }
    {
      auto client = ConnectProxy(app.port(), https.port(), pem);
      client->Write("GET /tls HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(https.port()) +
                    "\r\nConnection: close\r\n\r\n");
      Check(Response(*client) == "200:verified-upstream",
            "real CONNECT TLS decrypts, verifies and forwards HTTP");
    }
    {
      // Reuse the same host to ensure rotation invalidates the issued-leaf cache.
      app.Editor(R"({"feature":"certificates","action":"generate_ca"})");
      std::string rotated;
      storage::ReadFileBytes(root + "/ca.crt", &rotated);
      Check(rotated != pem, "production CA rotation persisted");
      auto verify = [&](const std::string& trusted_ca) {
        auto client = ConnectProxy(app.port(), https.port(), trusted_ca);
        client->Write("GET /rotated-ca HTTP/1.1\r\nHost: 127.0.0.1:" +
                      std::to_string(https.port()) + "\r\nConnection: close\r\n\r\n");
        Check(Response(*client) == "200:verified-upstream", "live capture uses active CA and verifies upstream after CA change");
      };
      verify(rotated);
      app.Editor(R"({"feature":"certificates","action":"restore_ca"})");
      verify(pem);
    }
    {
      auto client = ConnectProxy(app.port(), https.port(), pem, true);
      Check(client->Protocol() == "h2", "production TLS negotiates h2");
      http2::H2Connection connection(false);
      std::vector<http2::HpackHeader> headers = {
          {":method", "GET"},
          {":scheme", "https"},
          {":authority", "127.0.0.1:" + std::to_string(https.port())},
          {":path", "/large"}};
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false) +
                    connection.SendHeaders(1, headers, true));
      headers.back().value = "/small";
      client->Write(connection.SendHeaders(3, headers, true));
      std::map<uint32_t, std::string> bodies;
      std::set<uint32_t> done;
      auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(10);
      while (done.size() < 2 && std::chrono::steady_clock::now() < deadline) {
        if (!client->Ready(100)) continue;
        char bytes[16384];
        int n = client->Read(bytes, sizeof(bytes));
        if (n <= 0) break;
        std::vector<http2::H2Event> events;
        if (!connection.Receive(std::string(bytes, n), &events, &error)) break;
        for (const auto& event : events) {
          if (event.kind == http2::H2EventKind::kSettings && !event.ack)
            client->Write(connection.SendSettingsAck());
          if (event.kind == http2::H2EventKind::kData) {
            bodies[event.stream_id] += event.data;
            if (!event.data.empty()) {
              client->Write(connection.SendWindowUpdate(0, event.data.size()));
              client->Write(connection.SendWindowUpdate(event.stream_id,
                                                        event.data.size()));
            }
          }
          if (event.end_stream) done.insert(event.stream_id);
        }
      }
      Check(done.size() == 2 && bodies[1] == std::string(100000, 'x') &&
                bodies[3] == "verified-upstream",
            "multiplexed h2 reaches verified TLS upstream and crosses "
            "flow-control boundary");
      // The origin leg is HTTP/1.1: a client version leaked into the request
      // line makes real origins reject the exchange with 400.
      Check(SawRequestLine("GET /large HTTP/1.1") &&
                SawRequestLine("GET /small HTTP/1.1"),
            "h2 client streams are forwarded with an HTTP/1.1 request line");
      Check(!SawRequestLine("GET /large HTTP/2"),
            "client HTTP/2 version does not leak into the upstream request line");
    }

    {
      // Origin that only accepts HTTP/2. Before origin-leg negotiation the
      // proxy wrote an HTTP/1.1 request line here and such origins answered
      // 400; the request must now be framed as h2 after ALPN selects h2.
      const std::string preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
      Origin h2_only([&](net::Stream& stream) {
        std::string why, received;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(preface.size(), &received) || received != preface)
          return;
        http2::H2Connection server(true);
        std::string settings;
        if (!stream.Exact(9, &settings)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        bool request_done = false;
        while (!request_done) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.stream_id == 1 && event.end_stream)
              request_done = true;
          }
        }
        stream.Write(server.SendHeaders(1,
                                        {{":status", "200"},
                                         {"content-type", "text/plain"},
                                         {"content-length", "70000"}},
                                        false));
        std::string body(70000, 'h');
        std::size_t sent = 0;
        while (sent < body.size()) {
          if (server.SendWindow(1) == 0) {
            if (!stream.Ready(5000)) return;
            char bytes[16384];
            const int n = stream.Read(bytes, sizeof(bytes));
            if (n <= 0) return;
            std::vector<http2::H2Event> events;
            if (!server.Receive(std::string(bytes, n), &events, &why)) return;
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack)
                stream.Write(server.SendSettingsAck());
            }
            continue;
          }
          const auto count = std::min<std::size_t>(server.SendWindow(1),
                                                   body.size() - sent);
          if (!stream.Write(server.SendData(1, body.substr(sent, count),
                                            sent + count == body.size())))
            return;
          sent += count;
        }
        for (int i = 0; i < 20; ++i) {
          if (!stream.Ready(50)) break;
          char drain[16384];
          if (stream.Read(drain, sizeof(drain)) <= 0) break;
        }
      });
      auto client = ConnectProxy(app.port(), h2_only.port(), pem);
      client->Write("GET /h2-only HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(h2_only.port()) +
                    "\r\nConnection: close\r\n\r\n");
      const std::string result = Response(*client);
      Check(result == "200:" + std::string(70000, 'h'),
            "origin leg negotiates ALPN h2 and crosses upstream flow control");
    }

    {
      // h2 origin SSE must forward HEAD/DATA before END_STREAM. The origin
      // waits for the test to observe the first event before finishing.
      const std::string preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
      std::promise<void> release_sse;
      auto sse_released = release_sse.get_future().share();
      std::atomic<bool> origin_finished{false};
      Origin h2_sse([&](net::Stream& stream) {
        std::string why, received;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(preface.size(), &received) || received != preface)
          return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &received)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        bool request_done = false;
        while (!request_done) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.stream_id == 1 && event.end_stream)
              request_done = true;
          }
        }
        stream.Write(server.SendHeaders(
            1, {{":status", "200"}, {"content-type", "text/event-stream"}},
            false));
        stream.Write(server.SendData(1, "data: first\n\n", false));
        sse_released.wait_for(std::chrono::seconds(5));
        stream.Write(server.SendData(1, "data: second\n\n", true));
        origin_finished.store(true);
        for (int i = 0; i < 20; ++i) {
          if (!stream.Ready(50)) break;
          char drain[16384];
          if (stream.Read(drain, sizeof(drain)) <= 0) break;
        }
      });
      auto client = ConnectProxy(app.port(), h2_sse.port(), pem);
      client->Write("GET /h2-events HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(h2_sse.port()) +
                    "\r\nAccept: text/event-stream\r\nConnection: close\r\n\r\n");
      std::string head;
      auto pending_head = std::async(std::launch::async, [&] {
        return client->Head(&head);
      });
      const bool early_head =
          pending_head.wait_for(std::chrono::milliseconds(1500)) ==
          std::future_status::ready;
      if (!early_head) release_sse.set_value();
      const bool head_ok = pending_head.get();
      Check(early_head && head_ok &&
                head.find("200") != std::string::npos &&
                head.find("text/event-stream") != std::string::npos,
            "h2 origin SSE response head arrives before upstream completes");
      std::string event_body;
      if (early_head && head_ok) {
        std::string size_line, chunk, crlf;
        const bool first_chunk =
            client->Line(&size_line) &&
            client->Exact(std::stoul(size_line, nullptr, 16), &chunk) &&
            client->Exact(2, &crlf);
        event_body = chunk;
        Check(first_chunk && chunk == "data: first\n\n" &&
                  !origin_finished.load(),
              "h2 origin SSE first DATA is forwarded before END_STREAM");
        release_sse.set_value();
        // Consume the second event and the terminal zero chunk. The response
        // head promised chunked HTTP/1.1 framing to this client.
        for (int chunks = 0; chunks < 4; ++chunks) {
          if (!client->Line(&size_line)) break;
          const auto size = std::stoul(size_line, nullptr, 16);
          if (size == 0) break;
          if (!client->Exact(size, &chunk) || !client->Exact(2, &crlf)) break;
          event_body += chunk;
        }
        Check(event_body == "data: first\n\ndata: second\n\n",
              "h2 origin SSE preserves event bytes and terminates chunking");
      }
    }

    {
      // A posted body must cross the h2 origin leg as DATA frames and the h2
      // response must still be buffered like any other Exchange.
      const std::string preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
      Origin h2_echo([&](net::Stream& stream) {
        std::string why, received;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(preface.size(), &received) || received != preface)
          return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &received)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        std::string echoed;
        bool request_done = false;
        while (!request_done) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.stream_id != 1) continue;
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.end_stream)
              request_done = true;
            if (event.kind == http2::H2EventKind::kData) {
              echoed += event.data;
              if (!event.end_stream)
                stream.Write(server.SendWindowUpdate(0,
                                                     event.flow_control_bytes));
              request_done = event.end_stream;
            }
          }
        }
        stream.Write(server.SendHeaders(
            1, {{":status", "200"}, {"content-length",
                                      std::to_string(echoed.size())}},
            false));
        stream.Write(server.SendData(1, echoed, true));
        for (int i = 0; i < 20; ++i) {
          if (!stream.Ready(50)) break;
          char drain[16384];
          if (stream.Read(drain, sizeof(drain)) <= 0) break;
        }
      });
      auto client = ConnectProxy(app.port(), h2_echo.port(), pem);
      const std::string posted(20000, 'p');
      client->Write("POST /echo HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(h2_echo.port()) +
                    "\r\nContent-Length: " + std::to_string(posted.size()) +
                    "\r\nConnection: close\r\n\r\n" + posted);
      Check(Response(*client) == "200:" + posted,
            "posted body crosses the negotiated h2 origin leg byte for byte");
    }

    {
      // Two requests over one client connection must reuse the negotiated
      // origin leg: the origin has to see exactly one TCP/TLS accept, and the
      // second request has to arrive as a new stream on that connection.
      std::atomic<int> accepts{0};
      std::atomic<int> served{0};
      Origin h2_reuse([&](net::Stream& stream) {
        ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface) || preface != "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
          return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        while (served.load() < 2) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            const std::string body =
                "origin-reuse-" + std::to_string(event.stream_id);
            ++served;
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(body.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, body, true));
          }
        }
      });
      auto client = ConnectProxy(app.port(), h2_reuse.port(), pem, true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_reuse.port());
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      Check(H2Fetch(*client, connection, 1, authority) == "origin-reuse-1",
            "first h2 request reaches the origin as stream 1");
      Check(H2Fetch(*client, connection, 3, authority) == "origin-reuse-3",
            "second h2 request reaches the origin as stream 3");
      Check(accepts.load() == 1,
            "sequential h2 requests reuse one negotiated origin connection");
    }

    {
      // HTTP/2 header phase: the client sends only HEADERS (declaring a 1 MB
      // body) and never any DATA. A body-buffering implementation would wait
      // for END_STREAM forever; the header phase must answer immediately.
      Check(app.CallMcp("create_plugin",
                        R"({"name":"earlyh2","module":"[Script]\nhttp-request ^https?://earlyh2\\.test/ script-path=h2.js\n","files":{"h2.js":"$done({response:{status:418, headers:{'Content-Type':'text/plain'}, body:'h2-early'}});"}})")
                .ok,
            "h2 early-response plugin is committed");
      Check(app.Handle("setConfig", R"({"id":"plugin","enabled":true})").ok,
            "plugin category stays enabled for the h2 case");
      // The header phase answers locally, so the tunnel target is never
      // contacted; it only has to accept a CONNECT and MITM handshake.
      Origin h2_unused([](net::Stream&) {});
      auto client = ConnectProxy(app.port(), h2_unused.port(), pem, true);
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      // HEADERS without END_STREAM: the body is announced but never sent.
      client->Write(connection.SendHeaders(
          1, {{":method", "POST"},
              {":scheme", "https"},
              {":authority", "earlyh2.test"},
              {":path", "/upload"},
              {"content-length", "1000000"}},
          false));
      std::string body;
      std::string error_h2;
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(5);
      while (std::chrono::steady_clock::now() < deadline) {
        if (!client->Ready(200)) continue;
        char bytes[16384];
        const int n = client->Read(bytes, sizeof(bytes));
        if (n <= 0) break;
        std::vector<http2::H2Event> events;
        if (!connection.Receive(std::string(bytes, n), &events, &error_h2))
          break;
        bool finished = false;
        for (const auto& event : events) {
          if (event.kind == http2::H2EventKind::kSettings && !event.ack)
            client->Write(connection.SendSettingsAck());
          if (event.kind == http2::H2EventKind::kData && event.stream_id == 1) {
            body += event.data;
            if (!event.data.empty())
              client->Write(
                  connection.SendWindowUpdate(0, event.flow_control_bytes));
          }
          if (event.kind == http2::H2EventKind::kHeaders &&
              event.stream_id == 1) {
            for (const auto& header : event.headers)
              if (header.name == ":status") Check(header.value == "418",
                                                  "h2 header phase returns 418");
          }
          if (event.end_stream && event.stream_id == 1) finished = true;
        }
        if (finished) break;
      }
      Check(body == "h2-early",
            "h2 header phase answers before the announced body arrives");
    }

    {
      // HTTP/2 after an early answer: once the answered stream is gone, the
      // client keeps uploading into it. Those DATA bytes still spend
      // connection-level flow-control credit, so the proxy has to return it
      // (RFC 9113 §6.9) even though the stream itself is reset. The wait below
      // lets the proxy flush the local answer and drop the stream so the test
      // deterministically hits the closed-stream path. The second request on
      // the same connection proves the connection is still usable.
      Origin h2_after([&ca](net::Stream& stream) {
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface) ||
            preface != "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
          return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        while (true) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            const std::string payload = "after-early";
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(payload.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, payload, true));
          }
        }
      });
      auto multiplexed = ConnectProxy(app.port(), h2_after.port(), pem, true);
      http2::H2Connection connection(false);
      multiplexed->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                         http2::SerializeSettings({}, false));
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_after.port());
      // Stream 1 is answered from its headers by the earlyh2 plugin, so the
      // origin below only ever sees stream 3.
      multiplexed->Write(connection.SendHeaders(
          1, {{":method", "POST"},
              {":scheme", "https"},
              {":authority", "earlyh2.test"},
              {":path", "/upload"},
              {"content-length", "1000000"}},
          false));
      std::string early_body;
      std::string why_h2;
      bool early_finished = false;
      const auto early_deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(5);
      while (!early_finished &&
             std::chrono::steady_clock::now() < early_deadline) {
        if (!multiplexed->Ready(200)) continue;
        char bytes[16384];
        const int n = multiplexed->Read(bytes, sizeof(bytes));
        if (n <= 0) break;
        std::vector<http2::H2Event> events;
        if (!connection.Receive(std::string(bytes, n), &events, &why_h2))
          break;
        for (const auto& event : events) {
          if (event.kind == http2::H2EventKind::kSettings && !event.ack)
            multiplexed->Write(connection.SendSettingsAck());
          if (event.kind == http2::H2EventKind::kData && event.stream_id == 1)
            early_body += event.data;
          if (event.end_stream && event.stream_id == 1) early_finished = true;
        }
      }
      Check(early_finished && early_body == "h2-early",
            "the early-answered h2 stream settles before its DATA arrives");
      std::this_thread::sleep_for(std::chrono::milliseconds(300));
      multiplexed->Write(connection.SendData(1, std::string(32768, 'x'), false));
      bool credit_returned = false;
      const auto credit_deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(3);
      while (!credit_returned &&
             std::chrono::steady_clock::now() < credit_deadline) {
        if (!multiplexed->Ready(200)) continue;
        char bytes[16384];
        const int n = multiplexed->Read(bytes, sizeof(bytes));
        if (n <= 0) break;
        std::vector<http2::H2Event> events;
        if (!connection.Receive(std::string(bytes, n), &events, &why_h2))
          break;
        for (const auto& event : events) {
          if (event.kind == http2::H2EventKind::kSettings && !event.ack)
            multiplexed->Write(connection.SendSettingsAck());
          if (event.kind == http2::H2EventKind::kWindowUpdate &&
              event.stream_id == 0)
            credit_returned = true;
        }
      }
      Check(credit_returned,
            "DATA on a closed h2 stream returns connection-level credit");
      Check(H2Fetch(*multiplexed, connection, 3, authority) == "after-early",
            "another stream on the same h2 connection still completes");
    }

    {
      // An origin that closes right after its response must not surface as a
      // 502 on the next request: the stale pooled leg is dropped and the
      // request is retried on a fresh connection.
      std::atomic<int> accepts{0};
      Origin h2_closing([&](net::Stream& stream) {
        const int index = ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        const std::string body = "served-" + std::to_string(index);
        while (true) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(body.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, body, true));
            // Let the proxy read the response before this handler closes the
            // socket, then close it immediately: the pooled leg becomes stale
            // for the next request.
            for (int drain = 0; drain < 20; ++drain) {
              if (!stream.Ready(50)) break;
              char pending[16384];
              if (stream.Read(pending, sizeof(pending)) <= 0) break;
            }
            return;
          }
        }
      });
      auto client = ConnectProxy(app.port(), h2_closing.port(), pem, true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_closing.port());
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      Check(H2Fetch(*client, connection, 1, authority) == "served-1",
            "first request to a closing origin succeeds");
      Check(H2Fetch(*client, connection, 3, authority) == "served-2",
            "a closed idle origin leg is replaced instead of failing the request");
      Check(accepts.load() == 2,
            "the replacement uses a brand new origin connection");
    }

    {
      // A cleartext origin that accepts and closes without answering must not
      // surface as a 502 for an idempotent request: the upstream leg has
      // produced no response bytes yet, so the request is replayed once on a
      // fresh connection.
      std::atomic<int> accepts{0};
      Origin closing_before_head([&](net::Stream& stream) {
        const int index = ++accepts;
        std::string head;
        if (!stream.Head(&head)) return;
        if (index == 1) {
          // Half close before the socket is released: closing a socket that
          // still has unread inbound bytes makes the stack answer with RST,
          // which the proxy's read sees as ECONNRESET. A FIN models the real
          // failure under test, an origin that closes before answering.
          shutdown(static_cast<int>(stream.socket()), 0);
          return;
        }
        const std::string body = "replayed-" + std::to_string(index);
        stream.Write("HTTP/1.1 200 OK\r\nContent-Length: " +
                     std::to_string(body.size()) + "\r\n\r\n" + body);
      });
      // This case exercises the HTTP/1.1 upstream retry inside Exchange, so the
      // client must land on the transaction path rather than a raw tunnel. The
      // tunnel marker is the documented way to say "this CONNECT carries
      // cleartext HTTP"; without it the proxy falls back to Tunnel() because
      // SSL is enabled and there is no TLS record to decrypt.
      {
        const std::string authority =
            "127.0.0.1:" + std::to_string(closing_before_head.port());
        auto raw = ConnectProxy(app.port(), closing_before_head.port(), "",
                                false, "http");
        raw->Write("GET /replay HTTP/1.1\r\nHost: " + authority +
                   "\r\nConnection: close\r\n\r\n");
        const std::string replayed = Response(*raw);
        Check(replayed == "200:replayed-2",
              "an origin that closes before any response head is retried once");
        Check(accepts.load() == 2,
              "the retry opens a new origin connection instead of reusing the "
              "dead one");
      }
    }

    {
      // The same origin failure must stay a 502 for a non-idempotent method:
      // the origin may already have applied the request, so replaying it would
      // duplicate the side effect.
      std::atomic<int> accepts{0};
      Origin closing_post([&](net::Stream& stream) {
        ++accepts;
        std::string head;
        if (!stream.Head(&head)) return;
        // Same half close as the idempotent case: model an origin that drops
        // the connection before producing any response byte.
        shutdown(static_cast<int>(stream.socket()), 0);
      });
      const std::string authority =
          "127.0.0.1:" + std::to_string(closing_post.port());
      auto client =
          ConnectProxy(app.port(), closing_post.port(), "", false, "http");
      client->Write("POST /charge HTTP/1.1\r\nHost: " + authority +
                    "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
      const std::string response = Response(*client);
      Check(response.rfind("502:", 0) == 0,
            "a closed origin still yields 502 for a non-idempotent request");
      Check(accepts.load() == 1,
            "a non-idempotent request is never replayed");
    }

    {
      // Concurrent client streams should share one origin connection. The
      // origin holds a batch until all six request streams are visible (or a
      // short batch window expires), and records the largest simultaneous
      // in-flight set. A sequential pool would show max_inflight == 1.
      constexpr int kConcurrent = 6;
      std::atomic<int> accepts{0};
      std::atomic<int> max_inflight{0};
      std::atomic<int> total_served{0};
      Origin h2_concurrent([&](net::Stream& stream) {
        ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) {
          return;
        }
        if (!stream.Exact(24, &preface)) {
          return;
        }
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        std::set<uint32_t> pending;
        std::chrono::steady_clock::time_point first_pending;
        int served = 0;
        while (served < kConcurrent &&
               total_served.load() < kConcurrent) {
          if (stream.Ready(20)) {
            char bytes[16384];
            const int n = stream.Read(bytes, sizeof(bytes));
            if (n <= 0) {
              return;
            }
            std::vector<http2::H2Event> events;
            if (!server.Receive(std::string(bytes, n), &events, &why)) {
              return;
            }
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack)
                stream.Write(server.SendSettingsAck());
              if (event.kind != http2::H2EventKind::kHeaders ||
                  event.stream_id == 0 || !event.end_stream)
                continue;
              if (pending.empty()) first_pending = std::chrono::steady_clock::now();
              pending.insert(event.stream_id);
              max_inflight.store(std::max(max_inflight.load(),
                                          static_cast<int>(pending.size())));
            }
          }
          if (!pending.empty() &&
              (pending.size() >= kConcurrent ||
               std::chrono::steady_clock::now() - first_pending >=
                   std::chrono::milliseconds(600))) {
            for (uint32_t id : pending) {
              const std::string body = "concurrent-" + std::to_string(id);
              stream.Write(server.SendHeaders(
                  id,
                  {{":status", "200"},
                   {"content-length", std::to_string(body.size())}},
                  false));
              stream.Write(server.SendData(id, body, true));
              ++served;
              ++total_served;
            }
            pending.clear();
          }
        }
      });
      std::vector<std::thread> callers;
      std::mutex results_mutex;
      std::map<int, std::string> results;
      for (int i = 0; i < kConcurrent; ++i) {
        callers.emplace_back([&, i] {
          auto one = ConnectProxy(app.port(), h2_concurrent.port(), pem, true);
          http2::H2Connection per_client(false);
          one->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                     http2::SerializeSettings({}, false));
          const std::string body =
              H2Fetch(*one, per_client, 1,
                      "127.0.0.1:" + std::to_string(h2_concurrent.port()));
          std::lock_guard<std::mutex> lock(results_mutex);
          results[i] = body;
        });
      }
      for (auto& thread : callers) thread.join();
      Check(results.size() == static_cast<std::size_t>(kConcurrent),
            "concurrent h2 requests all complete");
      for (const auto& item : results) {
        Check(!item.second.empty() &&
                  item.second.rfind("concurrent-", 0) == 0,
              "concurrent h2 response body matches its stream");
      }
      Check(max_inflight.load() >= 2,
            "multiple origin streams are in flight at the same time");
      Check(accepts.load() == 1,
            "six simultaneous requests share one origin h2 connection (accepts=" +
                std::to_string(accepts.load()) + ")");
    }

    {
      // RST_STREAM is scoped to one origin stream: the rejected exchange fails
      // while its neighbour on the same connection completes.
      std::atomic<int> accepts{0};
      Origin h2_reset([&](net::Stream& stream) {
        ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        int handled = 0;
        while (handled < 2) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            ++handled;
            if (event.stream_id == 1) {
              stream.Write(server.SendRst(event.stream_id, 0x8));
              continue;
            }
            const std::string body = "neighbour-ok";
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(body.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, body, true));
          }
        }
        DrainBeforeClose(stream);
      });
      auto client = ConnectProxy(app.port(), h2_reset.port(), pem, true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_reset.port());
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      std::string first;
      std::thread rejected([&] {
        auto one = ConnectProxy(app.port(), h2_reset.port(), pem, true);
        http2::H2Connection per_client(false);
        one->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                   http2::SerializeSettings({}, false));
        first = H2Fetch(*one, per_client, 1, authority);
      });
      std::this_thread::sleep_for(std::chrono::milliseconds(150));
      const std::string second = H2Fetch(*client, connection, 1, authority);
      rejected.join();
      Check(first.empty(), "a reset origin stream fails only its own request");
      Check(second == "neighbour-ok",
            "the neighbouring stream completes after RST_STREAM");
      Check(accepts.load() == 1,
            "RST_STREAM isolation keeps the shared origin connection");
    }

    {
      // GOAWAY fails in-flight streams but the next request opens a fresh
      // connection; no request is reported as a valid response.
      std::atomic<int> accepts{0};
      Origin h2_goaway([&](net::Stream& stream) {
        const int index = ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        if (!stream.Write(http2::SerializeSettings({}, false))) return;
        if (index == 1) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n > 0) {
            std::vector<http2::H2Event> events;
            server.Receive(std::string(bytes, n), &events, &why);
          }
          stream.Write(server.SendGoAway(0, 0));
          std::this_thread::sleep_for(std::chrono::milliseconds(100));
          return;
        }
        while (true) {
          if (!stream.Ready(5000)) {
            return;
          }
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) {
            return;
          }
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) {
            return;
          }
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            const std::string body = "after-goaway";
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(body.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, body, true));
            DrainBeforeClose(stream);
            return;
          }
        }
      });
      auto client = ConnectProxy(app.port(), h2_goaway.port(), pem, true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_goaway.port());
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      const std::string first = H2Fetch(*client, connection, 1, authority);
      const std::string second = H2Fetch(*client, connection, 3, authority);
      Check(first != "after-goaway",
            "a request cut by GOAWAY is not reported as a valid response");
      Check(second == "after-goaway",
            "a request after GOAWAY succeeds on a fresh origin connection");
      Check(accepts.load() >= 2,
            "GOAWAY retires the old origin leg");
    }

    {
      Origin h2_trailers([&](net::Stream& stream) {
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        stream.Write(http2::SerializeSettings({}, false));
        bool request_done = false;
        while (!request_done) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.stream_id == 1 && event.end_stream)
              request_done = true;
          }
        }
        stream.Write(server.SendHeaders(
            1, {{":status", "200"}, {"content-type", "application/grpc"}},
            false));
        stream.Write(server.SendData(1, "response-data", false));
        // Trailer HEADERS carry no :status and END_STREAM. The proxy must
        // consume the HPACK block and finish normally without forwarding the
        // trailer fields as if they were the final response head.
        stream.Write(server.SendHeaders(
            1, {{"grpc-status", "0"}, {"grpc-message", "ok"}}, true));
        DrainBeforeClose(stream);
      });
      auto client = ConnectProxy(app.port(), h2_trailers.port(), pem);
      client->Write("GET /grpc HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(h2_trailers.port()) +
                    "\r\nConnection: close\r\n\r\n");
      const std::string raw_head = ResponseHeadOnly(*client);
      std::string body;
      Check(raw_head.find("200") != std::string::npos &&
                raw_head.find("X-Aquascope-H2-Trailers-Dropped") ==
                    std::string::npos &&
                raw_head.find("grpc-status") == std::string::npos,
            "internal trailer marker and trailer fields stay off the wire");
      Check(client->Exact(13, &body) && body == "response-data",
            "h2 response DATA followed by trailers completes normally");
      query::QueryPage page;
      app.index().Query(0, 200, &page);
      bool recorded = false;
      for (const auto& row : page.items) {
        for (const auto& header : row.response_headers) {
          if (header.name == "X-Aquascope-H2-Trailers-Dropped" &&
              header.value == "1") {
            recorded = true;
          }
        }
      }
      Check(recorded,
            "dropped h2 trailers remain visible as capture response metadata");
    }

    {
      // Response HEADERS with END_STREAM and no DATA, plus a zero-length DATA
      // frame before END_STREAM, must both finish as valid empty bodies.
      for (int variant = 0; variant < 2; ++variant) {
        Origin empty_h2([&](net::Stream& stream) {
          std::string why, preface;
          if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
          if (!stream.Exact(24, &preface)) return;
          http2::H2Connection server(true);
          if (!stream.Exact(9, &preface)) return;
          stream.Write(http2::SerializeSettings({}, false));
          bool request_done = false;
          while (!request_done) {
            if (!stream.Ready(5000)) return;
            char bytes[16384];
            const int n = stream.Read(bytes, sizeof(bytes));
            if (n <= 0) return;
            std::vector<http2::H2Event> events;
            if (!server.Receive(std::string(bytes, n), &events, &why)) return;
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack)
                stream.Write(server.SendSettingsAck());
              if (event.kind == http2::H2EventKind::kHeaders &&
                  event.stream_id == 1 && event.end_stream)
                request_done = true;
            }
          }
          if (variant == 0) {
            stream.Write(server.SendHeaders(
                1, {{":status", "204"}}, true));
          } else {
            stream.Write(server.SendHeaders(
                1, {{":status", "200"}, {"content-length", "0"}}, false));
            stream.Write(server.SendData(1, "", false));
            stream.Write(server.SendData(1, "", true));
          }
          DrainBeforeClose(stream);
        });
        auto client = ConnectProxy(app.port(), empty_h2.port(), pem);
        client->Write("GET /empty HTTP/1.1\r\nHost: 127.0.0.1:" +
                      std::to_string(empty_h2.port()) +
                      "\r\nConnection: close\r\n\r\n");
        const std::string result = Response(*client);
        Check(result == (variant == 0 ? "204:" : "200:"),
              variant == 0 ? "h2 HEADERS END_STREAM completes empty response"
                           : "zero-length h2 DATA before END_STREAM completes");
      }
    }

    {
      Origin rst_h2([&](net::Stream& stream) {
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        stream.Write(http2::SerializeSettings({}, false));
        bool request_done = false;
        while (!request_done) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.stream_id == 1 && event.end_stream)
              request_done = true;
          }
        }
        stream.Write(server.SendHeaders(
            1, {{":status", "200"}, {"content-type", "text/event-stream"}},
            false));
        stream.Write(server.SendData(1, "data: partial\n\n", false));
        stream.Write(server.SendRst(1, 0x8));
        DrainBeforeClose(stream);
      });
      auto client = ConnectProxy(app.port(), rst_h2.port(), pem);
      client->Write("GET /rst-events HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(rst_h2.port()) +
                    "\r\nConnection: close\r\n\r\n");
      std::string raw;
      char chunk[4096];
      while (true) {
        const int n = client->Read(chunk, sizeof(chunk));
        if (n <= 0) break;
        raw.append(chunk, static_cast<std::size_t>(n));
      }
      Check(raw.find("data: partial") != std::string::npos &&
                raw.find("0\r\n\r\n") == std::string::npos,
            "RST-interrupted SSE is not terminated as a clean chunked EOF");
    }

    {
      std::promise<void> client_gone;
      auto client_gone_future = client_gone.get_future().share();
      std::atomic<bool> origin_saw_eof{false};
      Origin sse_disconnect([&](net::Stream& stream) {
        std::string why, head;
        if (!stream.StartServerTls(&ca, "127.0.0.1", false, &why) ||
            !stream.Head(&head))
          return;
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
            "Transfer-Encoding: chunked\r\n\r\nd\r\ndata: first\n\n\r\n");
        client_gone_future.wait_for(std::chrono::seconds(5));
        // Trigger one downstream write after the client is gone, then wait
        // for the proxy to close its upstream leg instead of retaining it.
        stream.Write("2\r\n:)\r\n\r\n0\r\n\r\n");
        char bytes[1024];
        const auto deadline =
            std::chrono::steady_clock::now() + std::chrono::seconds(5);
        while (std::chrono::steady_clock::now() < deadline) {
          if (!stream.Ready(100)) continue;
          if (stream.Read(bytes, sizeof(bytes)) <= 0) {
            origin_saw_eof.store(true);
            break;
          }
        }
      });
      auto client = ConnectProxy(app.port(), sse_disconnect.port(), pem);
      client->Write("GET /disconnect-events HTTP/1.1\r\nHost: 127.0.0.1:" +
                    std::to_string(sse_disconnect.port()) +
                    "\r\nAccept: text/event-stream\r\n\r\n");
      std::string head;
      Check(client->Head(&head) && head.find("200") != std::string::npos,
            "early-disconnect SSE response head arrives");
      char chunk[1024];
      const int first = client->Read(chunk, sizeof(chunk));
      Check(first > 0 && std::string(chunk, static_cast<std::size_t>(first))
                                 .find("data: first") != std::string::npos,
            "early-disconnect SSE first event arrives");
      client.reset();
      client_gone.set_value();
      std::this_thread::sleep_for(std::chrono::milliseconds(500));
      Check(origin_saw_eof.load(),
            "client disconnect during SSE closes the upstream exchange");
    }

    {
      // Opt-in 60 s idle boundary: RUN_SSE_IDLE_60S=1. Kept out of the default
      // gate so ordinary runs stay fast; this is a real wall-clock idle test,
      // not a simulated timeout or a device-power measurement.
      if (std::getenv("RUN_SSE_IDLE_60S") != nullptr) {
        std::promise<void> finish_idle;
        auto idle_finish = finish_idle.get_future().share();
        Origin sse_idle([&](net::Stream& stream) {
          std::string why, received;
          if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
          if (!stream.Exact(24, &received)) return;
          http2::H2Connection server(true);
          if (!stream.Exact(9, &received)) return;
          stream.Write(http2::SerializeSettings({}, false));
          bool request_done = false;
          while (!request_done) {
            if (!stream.Ready(5000)) return;
            char bytes[16384];
            const int n = stream.Read(bytes, sizeof(bytes));
            if (n <= 0) return;
            std::vector<http2::H2Event> events;
            if (!server.Receive(std::string(bytes, n), &events, &why)) return;
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack)
                stream.Write(server.SendSettingsAck());
              if (event.kind == http2::H2EventKind::kHeaders &&
                  event.stream_id == 1 && event.end_stream)
                request_done = true;
            }
          }
          stream.Write(server.SendHeaders(
              1, {{":status", "200"}, {"content-type", "text/event-stream"}},
              false));
          stream.Write(server.SendData(1, "data: start\n\n", false));
          idle_finish.wait_for(std::chrono::seconds(75));
          stream.Write(server.SendData(1, "data: end\n\n", true));
          DrainBeforeClose(stream);
        });
        auto client = ConnectProxy(app.port(), sse_idle.port(), pem);
        client->Write("GET /idle-events HTTP/1.1\r\nHost: 127.0.0.1:" +
                      std::to_string(sse_idle.port()) +
                      "\r\nAccept: text/event-stream\r\nConnection: close\r\n\r\n");
        std::string raw;
        const auto started = std::chrono::steady_clock::now();
        auto first_at = started;
        bool saw_start = false;
        bool saw_timeout_close = false;
        while (std::chrono::steady_clock::now() - started <
               std::chrono::seconds(70)) {
          if (!client->Ready(250)) continue;
          char bytes[8192];
          const int n = client->Read(bytes, sizeof(bytes));
          if (n <= 0) {
            saw_timeout_close = true;
            break;
          }
          raw.append(bytes, static_cast<std::size_t>(n));
          if (!saw_start && raw.find("data: start") != std::string::npos) {
            saw_start = true;
            first_at = std::chrono::steady_clock::now();
          }
        }
        const double idle_ms =
            std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - first_at)
                .count();
        std::cerr << "SSE_H2_IDLE_MS=" << idle_ms << '\n';
        Check(saw_start, "60s SSE idle: initial h2 event was forwarded");
        Check(saw_timeout_close && idle_ms >= 50000 && idle_ms <= 70000,
              "60s SSE idle: h2 stream closes at its idle boundary");
        finish_idle.set_value();
      }
    }

    {
      // GOAWAY last-stream-id=1: stream 1 was processed and must not be
      // replayed; a new request on a fresh connection still succeeds.
      std::atomic<int> accepts{0};
      std::atomic<int> first_requests{0};
      Origin h2_goaway_processed([&](net::Stream& stream) {
        const int index = ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        stream.Write(http2::SerializeSettings({}, false));
        if (index == 1) {
          int seen = 0;
          while (seen < 2) {
            if (!stream.Ready(5000)) return;
            char bytes[16384];
            const int n = stream.Read(bytes, sizeof(bytes));
            if (n <= 0) return;
            std::vector<http2::H2Event> events;
            if (!server.Receive(std::string(bytes, n), &events, &why)) return;
            for (const auto& event : events) {
              if (event.kind == http2::H2EventKind::kSettings && !event.ack)
                stream.Write(server.SendSettingsAck());
              if (event.kind != http2::H2EventKind::kHeaders ||
                  event.stream_id == 0 || !event.end_stream)
                continue;
              ++seen;
              if (seen == 1) {
                const std::string body = "warm";
                stream.Write(server.SendHeaders(
                    event.stream_id,
                    {{":status", "200"},
                     {"content-length", std::to_string(body.size())}},
                    false));
                stream.Write(server.SendData(event.stream_id, body, true));
              } else {
                ++first_requests;
                stream.Write(server.SendGoAway(event.stream_id, 0));
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
                return;
              }
            }
          }
          return;
        }
        while (true) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind == http2::H2EventKind::kHeaders &&
                event.stream_id != 0 && event.end_stream) {
              const std::string body = "fresh-connection";
              stream.Write(server.SendHeaders(
                  event.stream_id,
                  {{":status", "200"},
                   {"content-length", std::to_string(body.size())}},
                  false));
              stream.Write(server.SendData(event.stream_id, body, true));
              DrainBeforeClose(stream);
              return;
            }
          }
        }
      });
      auto client = ConnectProxy(app.port(), h2_goaway_processed.port(), pem,
                                 true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_goaway_processed.port());
      http2::H2Connection connection(false);
      client->Write("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
                    http2::SerializeSettings({}, false));
      const std::string warm = H2Fetch(*client, connection, 1, authority);
      const std::string first = H2Fetch(*client, connection, 3, authority);
      const std::string second = H2Fetch(*client, connection, 5, authority);
      Check(warm == "warm", "GOAWAY test warms the pooled h2 connection");
      Check(first != "fresh-connection",
            "GOAWAY at/below last-stream-id is not replayed");
      Check(first_requests.load() == 1,
            "processed stream is not retried after GOAWAY");
      Check(second == "fresh-connection",
            "new stream after GOAWAY uses a fresh origin connection");
    }

    {
      std::promise<void> release;
      auto released = release.get_future().share();
      std::atomic<bool> finished{false};
      Origin sse_tls([&](net::Stream& stream) {
        std::string why, head;
        if (!stream.StartServerTls(&ca, "127.0.0.1", false, &why) ||
            !stream.Head(&head))
          return;
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Type: "
            "text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\nd\r\ndata: "
            "first\n\n\r\n");
        released.wait_for(std::chrono::seconds(3));
        finished.store(true);
        stream.Write("0\r\n\r\n");
      });
      auto client = ConnectProxy(app.port(), sse_tls.port(), pem, true);
      http2::H2Connection connection(false);
      client->Write(
          "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" +
          http2::SerializeSettings({}, false) +
          connection.SendHeaders(
              1,
              {{":method", "GET"},
               {":scheme", "https"},
               {":authority", "127.0.0.1:" + std::to_string(sse_tls.port())},
               {":path", "/events"}},
              true));
      bool first = false;
      auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(2);
      while (!first && std::chrono::steady_clock::now() < deadline) {
        if (!client->Ready(50)) continue;
        char bytes[16384];
        int n = client->Read(bytes, sizeof(bytes));
        if (n <= 0) break;
        std::vector<http2::H2Event> events;
        if (!connection.Receive(std::string(bytes, n), &events, &error)) break;
        for (const auto& event : events) {
          if (event.kind == http2::H2EventKind::kSettings && !event.ack)
            client->Write(connection.SendSettingsAck());
          if (event.kind == http2::H2EventKind::kData &&
              event.data == "data: first\n\n")
            first = true;
        }
      }
      Check(first && !finished.load(),
            "HTTP/2 SSE emits the first event while upstream remains open");
      release.set_value();
    }
    {
      Origin sse([](net::Stream& stream) {
        std::string head;
        stream.Head(&head);
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Type: "
            "text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: "
            "close\r\n\r\n");
        for (auto text : {"data: first\n\n", "data: second\n\n"}) {
          std::string bytes = text;
          std::ostringstream size;
          size << std::hex << bytes.size();
          stream.Write(size.str() + "\r\n" + bytes + "\r\n");
          std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
        stream.Write("0\r\n\r\n");
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      client->Write(
          "GET http://127.0.0.1:" + std::to_string(sse.port()) +
          "/events HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n");
      std::string head;
      Check(client->Head(&head) &&
                head.find("text/event-stream") != std::string::npos,
            "SSE response head is forwarded before stream completion");
      std::string all, line;
      while (client->Line(&line)) {
        auto length = std::stoull(line, nullptr, 16);
        if (!length) break;
        std::string chunk, crlf;
        client->Exact(length, &chunk);
        client->Exact(2, &crlf);
        all += chunk;
      }
      Check(all == "data: first\n\ndata: second\n\n",
            "SSE chunk boundaries preserve event bytes");
    }
    {
      Origin ws([](net::Stream& stream) {
        std::string head, error;
        stream.Head(&head);
        http1::RequestHead request;
        std::size_t used;
        http1::ParseRequestHead(head, &used, &request, &error);
        auto handshake = streams::WsHandshake(request.headers);
        stream.Write(streams::WsHandshakeResponse(handshake.accept_key));
        std::string raw;
        stream.Exact(8, &raw);
        streams::WsParser parser;
        std::vector<streams::WsFrame> frames;
        parser.Feed(raw, &frames, &error);
        if (!frames.empty())
          stream.Write(std::string("\x81\x02", 2) + frames.front().payload);
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      client->Write(
          "GET http://127.0.0.1:" + std::to_string(ws.port()) +
          "/ws HTTP/1.1\r\nHost: localhost\r\nUpgrade: "
          "websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "
          "dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n");
      std::string head;
      Check(client->Head(&head) && head.find("101") != std::string::npos,
            "WebSocket upgrades through production HTTP path");
      std::string frame("\x81\x82\x01\x02\x03\x04", 6);
      frame += static_cast<char>('h' ^ 1);
      frame += static_cast<char>('i' ^ 2);
      client->Write(frame);
      std::string echo;
      Check(client->Exact(4, &echo) && echo == std::string("\x81\x02hi", 4),
            "WebSocket frames relay bidirectionally after upgrade");
    }

    {
      Origin wss([&](net::Stream& stream) {
        std::string why, head;
        if (!stream.StartServerTls(&ca, "127.0.0.1", false, &why) ||
            !stream.Head(&head))
          return;
        http1::RequestHead request;
        std::size_t used;
        http1::ParseRequestHead(head, &used, &request, &why);
        stream.Write(streams::WsHandshakeResponse(
            streams::WsHandshake(request.headers).accept_key));
        streams::WsParser parser;
        while (true) {
          char bytes[512];
          int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<streams::WsFrame> frames;
          parser.Feed(std::string(bytes, n), &frames, &why);
          if (!frames.empty()) {
            Check(frames.front().masked,
                  "wss editor sends masked client frames");
            stream.Write(std::string("\x81", 1) +
                         static_cast<char>(frames.front().payload.size()) +
                         frames.front().payload);
            return;
          }
        }
      });
      auto query = json::Value::Object();
      query.Set("feature", json::Value::String("websocket"));
      query.Set("action", json::Value::String("run"));
      auto fields = json::Value::Array();
      for (const auto& pair : std::vector<std::pair<std::string, std::string>>{
               {"url",
                "wss://127.0.0.1:" + std::to_string(wss.port()) + "/echo"},
               {"messages", "[\"native-wss\"]"}}) {
        auto field = json::Value::Object();
        field.Set("id", json::Value::String(pair.first));
        field.Set("value", json::Value::String(pair.second));
        fields.Push(field);
      }
      query.Set("fields", fields);
      auto response = runtime::Parse(app.Editor(json::Serialize(query)));
      Check(runtime::Text(response, "output").find("native-wss") !=
                std::string::npos,
            "native websocket editor verifies TLS upstream and receives echo");
    }
    {
      Origin mqtt([](net::Stream& stream) {
        std::string bytes;
        if (stream.Exact(8, &bytes)) stream.Write(std::string("\xd0\x00", 2));
      });
      auto client = ConnectProxy(app.port(), mqtt.port(), "");
      client->Write(std::string("\x30\x06\x00\x01t123", 8));
      std::string pong;
      Check(client->Exact(2, &pong) && pong == std::string("\xd0\x00", 2),
            "MQTT packets relay through CONNECT tunnel");
    }
    {
      // Bounded buffering: lower the Debug-only ceiling so a tiny deterministic
      // response proves overflow is rejected before unbounded accumulation.
      // Release/OHOS always uses 64 MiB and does not export this symbol.
      struct RestoreLimit {
        std::size_t saved = aquascope::runtime::g_test_buffered_body_limit;
        ~RestoreLimit() {
          aquascope::runtime::g_test_buffered_body_limit = saved;
        }
      } restore;
      aquascope::runtime::g_test_buffered_body_limit = 4096;
      Origin oversized([](net::Stream& stream) {
        std::string head;
        if (!stream.Head(&head)) return;
        const std::string body(8192, 'x');
        stream.Write(
            "HTTP/1.1 200 OK\r\nContent-Length: " +
            std::to_string(body.size()) +
            "\r\nConnection: close\r\n\r\n" + body);
        DrainBeforeClose(stream);
      });
      auto client = net::Stream::Connect("127.0.0.1", app.port(), &error);
      client->Write(
          "GET http://127.0.0.1:" + std::to_string(oversized.port()) +
          "/oversized HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");
      std::string response;
      char chunk[4096];
      while (true) {
        const int received = client->Read(chunk, sizeof(chunk));
        if (received <= 0) break;
        response.append(chunk, static_cast<std::size_t>(received));
      }
      Check(response.find("200 OK") == std::string::npos,
            "buffered response over ceiling is not forwarded as success");
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    query::QueryPage page;
    app.index().Query(0, 200, &page);
    std::size_t frames = 0;
    for (const auto& row : page.items) {
      uint32_t count = 0;
      app.index().FrameCount(row.record_id, &count);
      frames += count;
    }
    Check(page.total >= 6 && frames >= 5,
          "HTTP/TLS/H2 and stream frames share the production index");
    {
      // SETTINGS_MAX_CONCURRENT_STREAMS=1 forces one stream per origin
      // connection. Eight concurrent client streams must all succeed; the
      // pool retains at most four legs for the origin and serves overflow
      // connections untracked.
      constexpr int kBurst = 8;
      std::atomic<int> accepts{0};
      std::atomic<int> served{0};
      Origin h2_capped([&](net::Stream& stream) {
        ++accepts;
        std::string why, preface;
        if (!stream.StartServerTls(&ca, "127.0.0.1", true, &why)) return;
        if (!stream.Exact(24, &preface)) return;
        http2::H2Connection server(true);
        if (!stream.Exact(9, &preface)) return;
        http2::Frame settings;
        settings.header.type = http2::FrameType::kSettings;
        const http2::Setting only_one{3, 1};
        settings.payload.push_back(0);
        settings.payload.push_back(only_one.id);
        settings.payload.push_back(0);
        settings.payload.push_back(0);
        settings.payload.push_back(0);
        settings.payload.push_back(only_one.value);
        if (!stream.Write(http2::SerializeFrame(settings))) return;
        int handled = 0;
        while (handled < 8 && served.load() < kBurst) {
          if (!stream.Ready(5000)) return;
          char bytes[16384];
          const int n = stream.Read(bytes, sizeof(bytes));
          if (n <= 0) return;
          std::vector<http2::H2Event> events;
          if (!server.Receive(std::string(bytes, n), &events, &why)) return;
          for (const auto& event : events) {
            if (event.kind == http2::H2EventKind::kSettings && !event.ack)
              stream.Write(server.SendSettingsAck());
            if (event.kind != http2::H2EventKind::kHeaders ||
                event.stream_id == 0 || !event.end_stream)
              continue;
            ++handled;
            ++served;
            const std::string body = "capped-ok";
            stream.Write(server.SendHeaders(
                event.stream_id,
                {{":status", "200"},
                 {"content-length", std::to_string(body.size())}},
                false));
            stream.Write(server.SendData(event.stream_id, body, true));
          }
        }
        DrainBeforeClose(stream);
      });
      auto client = ConnectProxy(app.port(), h2_capped.port(), pem, true);
      const std::string authority =
          "127.0.0.1:" + std::to_string(h2_capped.port());
      const auto bodies = H2FetchMany(*client, authority, kBurst);
      int ok = 0;
      for (const auto& item : bodies) ok += item.second == "capped-ok" ? 1 : 0;
      Check(ok == kBurst,
            "all requests complete with max_concurrent_streams=1");
      const std::size_t retained = runtime::UpstreamH2PoolRetainedForOrigin(
          app.h2_pool_for_test().get(), authority);
      Check(retained <= 4,
            "per-origin pool retains at most four connections");
    }

    app.Stop();
    capture::HistoryCoordinator histories(root, root + "/history");
    capture::HistoryIndex saved;
    Check(
        histories.LoadIndex(&saved, &error) && !saved.entries.empty(),
        "real production traffic automatically materializes a history archive");
    bool full_body = false;
    for (const auto& archive : saved.entries) {
      auto read = capture::HistoryCoordinator::ReadArchive(archive.path);
      Check(read.ok() && read.skipped == 0,
            "persisted production HAR entries remain valid JSON");
      for (const auto& line : read.lines) {
        auto entry = runtime::Parse(line);
        auto* response = entry.Find("response");
        auto* content = response ? response->Find("content") : nullptr;
        if (content && runtime::Number(*content, "size") == 100000) {
          auto encoded = runtime::Text(*content, "text");
          std::string raw(encoded.size(), '\0');
          int count = EVP_DecodeBlock(
              reinterpret_cast<unsigned char*>(&raw[0]),
              reinterpret_cast<const unsigned char*>(encoded.data()),
              encoded.size());
          while (!encoded.empty() && encoded.back() == '=') {
            --count;
            encoded.pop_back();
          }
          if (count >= 0) {
            raw.resize(count);
            full_body = raw == std::string(100000, 'x');
          }
        }
      }
    }
    Check(full_body,
          "history retains full 100000-byte response across base64 chunk "
          "boundaries");
  } catch (const std::exception& exception) {
    ++failures;
    std::cerr << "EXCEPTION: " << exception.what() << '\n';
  }
  std::cout << "Production protocol failures: " << failures << '\n';
  return failures ? 1 : 0;
}
