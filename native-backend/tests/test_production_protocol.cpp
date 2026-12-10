#include <openssl/evp.h>
#include <zlib.h>

#include <algorithm>
#include <filesystem>
#include <future>
#include <iostream>
#include <mutex>
#include <thread>

#include "http2/connection.h"
#include "net/listener.h"
#include "net/stream.h"
#include "runtime/json_helpers.h"
#include "runtime/native_backend.h"
#include "storage/atomic_file.h"
#include "streams/ws.h"

using namespace aquascope;
namespace {
int failures = 0;
void Check(bool value, const char* name) {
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
                                          bool h2 = false) {
  std::string error;
  auto stream = net::Stream::Connect("127.0.0.1", proxy, &error);
  if (!stream) throw std::runtime_error(error);
  stream->Write("CONNECT 127.0.0.1:" + std::to_string(origin) +
                " HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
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
