#include "http_client.h"
#include "../src/net/stream.h"
#include "../src/streams/ws.h"
#include "../src/tls/cert_authority.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

int CreateListener(int* port) {
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  if (listener == kInvalid) {
    return -1;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  if (bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
      listen(listener, 4) != 0) {
    CloseRaw(listener);
    return -1;
  }
  sockaddr_in bound{};
  int length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  *port = ntohs(bound.sin_port);
  return static_cast<int>(listener);
}

bool SendAll(RawSocket socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written =
        send(socket, data.data() + sent, static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

std::string RecvUntil(RawSocket socket, const std::string& terminator) {
  std::string buffer;
  while (buffer.find(terminator) == std::string::npos) {
    char chunk[4096];
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      break;
    }
    buffer.append(chunk, static_cast<std::size_t>(received));
  }
  return buffer;
}

void TestHttp() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "http test listener");
  std::string received;
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    received = RecvUntil(client, "\r\n\r\n");
    const std::size_t head_end = received.find("\r\n\r\n") + 4;
    const std::string head = received.substr(0, head_end);
    std::size_t content_length = 0;
    const std::size_t length_pos = head.find("Content-Length:");
    if (length_pos != std::string::npos) {
      content_length = static_cast<std::size_t>(
          std::atoi(head.substr(length_pos + 15).c_str()));
    }
    while (received.size() < head_end + content_length) {
      char chunk[4096];
      const int got = recv(client, chunk, sizeof(chunk), 0);
      if (got <= 0) {
        break;
      }
      received.append(chunk, static_cast<std::size_t>(got));
    }
    const std::string response =
        "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\n"
        "Content-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}";
    SendAll(client, response);
    CloseRaw(client);
  });

  aquascope::tools::HttpSpec spec;
  spec.method = "POST";
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/submit";
  spec.headers.push_back({"Content-Type", "application/json"});
  spec.body = "{\"send\":1}";
  spec.timeout_ms = 2000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const aquascope::tools::HttpOutcome outcome =
      aquascope::tools::ExecuteHttp(spec);
  server.join();
  CloseRaw(listener);
  Check(outcome.ok, "http execute succeeds");
  Check(outcome.status == 201, "http status");
  Check(outcome.body == "{\"ok\":true}", "http response body");
  Check(received.find("POST /submit HTTP/1.1") != std::string::npos,
        "http request line");
  Check(received.find("{\"send\":1}") != std::string::npos,
        "http request body sent");
  Check(outcome.elapsed_ms >= 0, "http elapsed measured");
}

void TestHttpFailure() {
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:1/closed";
  spec.timeout_ms = 200;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(!outcome.ok, "http failure reported");
  Check(!outcome.error.empty(), "http failure has error");
  Check(outcome.error != "blocked_address",
        "local scope still reaches loopback");
  aquascope::tools::HttpSpec invalid;
  invalid.url = "not-a-url";
  Check(aquascope::tools::ExecuteHttp(invalid).error == "invalid_url",
        "http invalid url");
}

void TestWebSocket() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "ws test listener");
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    const auto request_bytes = RecvUntil(client, "\r\n\r\n");
    aquascope::http1::RequestHead request;std::size_t used;std::string error;
    aquascope::http1::ParseRequestHead(request_bytes,&used,&request,&error);
    SendAll(client,aquascope::streams::WsHandshakeResponse(aquascope::streams::WsHandshake(request.headers).accept_key));
    aquascope::streams::WsParser parser;
    while(true){char bytes[512];int n=recv(client,bytes,sizeof(bytes),0);if(n<=0)break;
      std::vector<aquascope::streams::WsFrame> frames;
      parser.Feed(std::string(bytes,n),&frames,&error);
      if(!frames.empty()){Check(frames.front().masked,"client frame must be masked");const auto& payload=frames.front().payload;SendAll(client,std::string("\x81",1)+static_cast<char>(payload.size())+payload);break;}
    }
    CloseRaw(client);
  });

  const auto outcome = aquascope::tools::ExecuteWebSocket(
      "ws://127.0.0.1:" + std::to_string(port) + "/echo", {"hello-ws"}, 2000, "",
      "", aquascope::tools::OutboundScope::kLocalNetwork);
  server.join();
  CloseRaw(listener);
  Check(outcome.ok, "ws execute succeeds");
  Check(outcome.status == 101, "ws upgrade status");
  Check(outcome.messages.size() == 1 && outcome.messages[0] == "hello-ws",
        "ws echo payload");
}

void TestWebSocketBlockedBeforeConnect() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "ws block listener");
  std::atomic<bool> accepted{false};
  std::thread watch([&] {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(listener, &set);
    timeval wait{};
    wait.tv_sec = 1;
    wait.tv_usec = 0;
    if (select(static_cast<int>(listener) + 1, &set, nullptr, nullptr, &wait) >
        0) {
      accepted.store(true);
      const RawSocket client = accept(listener, nullptr, nullptr);
      if (client != kInvalid) CloseRaw(client);
    }
  });
  const auto outcome = aquascope::tools::ExecuteWebSocket(
      "ws://localhost:" + std::to_string(port) + "/private", {}, 1500, "", "",
      aquascope::tools::OutboundScope::kPublicOnly);
  watch.join();
  CloseRaw(listener);
  Check(!outcome.ok && outcome.error == "blocked_address",
        "websocket DNS answer in a private range is blocked");
  Check(!accepted.load(), "blocked websocket never opens a socket");
}

void TestTlsFailureClassification() {
  namespace tls = aquascope::tls;
  tls::CertificateAuthority server_ca;
  tls::CertificateAuthority trusted_ca;
  std::string error;
  if (!server_ca.Generate(&error) || !trusted_ca.Generate(&error)) {
    Check(false, "tls classification CA generation");
    return;
  }
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) return;
    aquascope::net::Stream stream(client, true);
    std::string why;
    stream.StartServerTls(&server_ca, "localhost", false, &why);
    CloseRaw(client);
  });
  tls::CertificateMaterial trusted;
  trusted_ca.ExportMaterial(&trusted, &error);
  aquascope::tools::HttpSpec spec;
  spec.url = "https://localhost:" + std::to_string(port) + "/";
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.timeout_ms = 3000;
  // Trust a different CA than the one that signed the presented leaf.
  spec.ca_pem = trusted.cert_pem;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  server.join();
  CloseRaw(listener);
  Check(!outcome.ok && outcome.error == "tls_untrusted_chain",
        "untrusted certificate chain maps to tls_untrusted_chain, not timeout");
}

void TestAddressClassification() {
  using aquascope::tools::ClassifyOutboundAddress;
  using aquascope::tools::OutboundScope;
  struct Case {
    const char* host;
    OutboundScope scope;
    const char* reason;
  };
  const Case cases[] = {
      {"127.0.0.1", OutboundScope::kPublicOnly, "loopback_address"},
      {"127.0.0.1", OutboundScope::kLocalNetwork, ""},
      {"10.1.2.3", OutboundScope::kPublicOnly, "private_address"},
      {"10.1.2.3", OutboundScope::kLocalNetwork, ""},
      {"192.168.1.10", OutboundScope::kPublicOnly, "private_address"},
      {"192.168.1.10", OutboundScope::kLocalNetwork, ""},
      {"172.16.5.4", OutboundScope::kPublicOnly, "private_address"},
      {"172.32.5.4", OutboundScope::kPublicOnly, ""},
      {"100.64.0.1", OutboundScope::kPublicOnly, "private_address"},
      {"169.254.1.1", OutboundScope::kLocalNetwork, "link_local_address"},
      {"169.254.169.254", OutboundScope::kLocalNetwork, "metadata_address"},
      {"100.100.100.200", OutboundScope::kLocalNetwork, "metadata_address"},
      {"224.0.0.1", OutboundScope::kLocalNetwork, "multicast_address"},
      {"255.255.255.255", OutboundScope::kPublicOnly, "reserved_address"},
      {"0.0.0.0", OutboundScope::kPublicOnly, "reserved_address"},
      {"8.8.8.8", OutboundScope::kPublicOnly, ""},
      {"::1", OutboundScope::kPublicOnly, "loopback_address"},
      {"::1", OutboundScope::kLocalNetwork, ""},
      {"::ffff:127.0.0.1", OutboundScope::kPublicOnly, "loopback_address"},
      {"::ffff:10.0.0.1", OutboundScope::kPublicOnly, "private_address"},
      {"::127.0.0.1", OutboundScope::kPublicOnly, "loopback_address"},
      {"::10.0.0.1", OutboundScope::kPublicOnly, "private_address"},
      {"2002:7f00:0001::1", OutboundScope::kPublicOnly, "loopback_address"},
      {"2002:0a00:0001::1", OutboundScope::kPublicOnly, "private_address"},
      {"2001:0000:0000:0000:0000:0000:80ff:fffe", OutboundScope::kPublicOnly, "loopback_address"},
      {"fd00::1", OutboundScope::kPublicOnly, "private_address"},
      {"fd00::1", OutboundScope::kLocalNetwork, ""},
      {"fe80::1", OutboundScope::kLocalNetwork, "link_local_address"},
      {"ff02::1", OutboundScope::kLocalNetwork, "multicast_address"},
      {"::", OutboundScope::kPublicOnly, "reserved_address"},
      {"2001:4860:4860::8888", OutboundScope::kPublicOnly, ""},
      {"example.com", OutboundScope::kPublicOnly, "unclassified_address"},
  };
  bool ok = true;
  for (const auto& item : cases) {
    const std::string reason = ClassifyOutboundAddress(item.host, item.scope);
    if (reason != item.reason) {
      std::fprintf(stderr, "FAIL: classify %s scope=%d got '%s' want '%s'\n",
                   item.host, static_cast<int>(item.scope), reason.c_str(),
                   item.reason);
      ok = false;
    }
  }
  Check(ok, "outbound address classification table");
}

void ReleaseAccept(RawSocket listener, int port) {
  const RawSocket probe = socket(AF_INET, SOCK_STREAM, 0);
  if (probe == kInvalid) {
    return;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<unsigned short>(port));
  connect(probe, reinterpret_cast<sockaddr*>(&address), sizeof(address));
  CloseRaw(probe);
}

void TestStrictScopeRejectsLoopback() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "strict scope listener");
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client != kInvalid) {
      CloseRaw(client);
    }
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/private";
  spec.timeout_ms = 800;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(!outcome.ok, "strict scope refuses loopback");
  Check(outcome.error == "blocked_address",
        "strict scope reports blocked_address");
  Check(outcome.status == 0, "blocked request returns no status");
  ReleaseAccept(listener, port);
  server.join();
  CloseRaw(listener);
}

void TestMetadataBlockedInEveryScope() {
  aquascope::tools::HttpSpec spec;
  spec.url = "http://169.254.169.254/latest/meta-data/";
  spec.timeout_ms = 300;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(!outcome.ok && outcome.error == "blocked_address",
        "metadata endpoint refused under local scope");

  aquascope::tools::HttpSpec v6;
  v6.url = "http://[fd00:ec2::254]/latest/meta-data/";
  v6.timeout_ms = 300;
  v6.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const auto v6_outcome = aquascope::tools::ExecuteHttp(v6);
  Check(!v6_outcome.ok && v6_outcome.error == "blocked_address",
        "IPv6 metadata endpoint refused under local scope");
}

void TestTotalDeadline() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "deadline listener");
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    char buffer[512];
    recv(client, buffer, sizeof(buffer), 0);
    std::this_thread::sleep_for(std::chrono::milliseconds(1200));
    CloseRaw(client);
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/drip";
  spec.timeout_ms = 400;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const auto started = std::chrono::steady_clock::now();
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  Check(!outcome.ok && outcome.error == "timeout",
        "silent server hits the wall-clock deadline");
  Check(elapsed < 1100, "deadline is not stretched by per-recv timeouts");
  server.join();
  CloseRaw(listener);
}

void TestRedirectNotFollowed() {
  int first_port = 0;
  int second_port = 0;
  const RawSocket first = CreateListener(&first_port);
  const RawSocket second = CreateListener(&second_port);
  Check(first != -1 && second != -1, "redirect listeners");
  std::atomic<bool> followed{false};
  std::thread watch([&] {
    fd_set set;
    FD_ZERO(&set);
    FD_SET(second, &set);
    timeval wait{};
    wait.tv_sec = 0;
    wait.tv_usec = 600000;
    if (select(static_cast<int>(second) + 1, &set, nullptr, nullptr, &wait) > 0) {
      const RawSocket client = accept(second, nullptr, nullptr);
      if (client != kInvalid) {
        followed.store(true);
        CloseRaw(client);
      }
    }
  });
  std::thread server([&] {
    const RawSocket client = accept(first, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    char buffer[1024];
    recv(client, buffer, sizeof(buffer), 0);
    const std::string response =
        "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:" +
        std::to_string(second_port) +
        "/next\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    SendAll(client, response);
    CloseRaw(client);
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(first_port) + "/start";
  spec.timeout_ms = 2000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  server.join();
  watch.join();
  Check(outcome.ok && outcome.status == 302, "redirect status is returned raw");
  Check(outcome.body.empty(), "redirect body is not fetched");
  Check(!followed.load(), "redirect target is never contacted");
  CloseRaw(first);
  CloseRaw(second);
}

void TestRedirectFollowOptIn() {
  int first_port = 0;
  int second_port = 0;
  const RawSocket first = CreateListener(&first_port);
  const RawSocket second = CreateListener(&second_port);
  Check(first != kInvalid && second != kInvalid, "follow redirect listeners");
  std::atomic<bool> reached{false};
  std::thread target([&] {
    const RawSocket client = accept(second, nullptr, nullptr);
    if (client == kInvalid) return;
    const auto request = RecvUntil(client, "\r\n\r\n");
    reached.store(request.find("Authorization:") == std::string::npos &&
                  request.find("Cookie:") == std::string::npos);
    const std::string body = "landed";
    const std::string response =
        "HTTP/1.1 200 OK\r\nContent-Length: " +
        std::to_string(body.size()) +
        "\r\nConnection: close\r\n\r\n" + body;
    SendAll(client, response);
    CloseRaw(client);
  });
  std::thread source([&] {
    const RawSocket client = accept(first, nullptr, nullptr);
    if (client == kInvalid) return;
    RecvUntil(client, "\r\n\r\n");
    const std::string response =
        "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:" +
        std::to_string(second_port) +
        "/next\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    SendAll(client, response);
    CloseRaw(client);
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(first_port) + "/start";
  spec.timeout_ms = 3000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.follow_redirects = true;
  spec.headers = {{"Authorization", "Bearer secret"}, {"Cookie", "a=b"}};
  auto outcome = aquascope::tools::ExecuteHttp(spec);
  source.join();
  target.join();
  Check(outcome.ok && outcome.status == 200 && outcome.body == "landed",
        "opted-in local redirect is followed within the shared budget");
  Check(reached.load(), "cross-origin redirect strips Authorization/Cookie");

  // Public/untrusted callers never follow even when the flag is set, and the
  // first hop itself is blocked before any connection is attempted.
  int unused_port = 0;
  const RawSocket listener = CreateListener(&unused_port);
  aquascope::tools::HttpSpec untrusted;
  untrusted.url = "http://127.0.0.1:" + std::to_string(unused_port) + "/start";
  untrusted.scope = aquascope::tools::OutboundScope::kPublicOnly;
  untrusted.follow_redirects = true;
  const auto blocked = aquascope::tools::ExecuteHttp(untrusted);
  Check(!blocked.ok && blocked.error == "blocked_address",
        "public scope stays blocked even with follow_redirects set");
  CloseRaw(listener);
  CloseRaw(first);
  CloseRaw(second);
}

void TestRedirectHopLimit() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != kInvalid, "redirect limit listener");
  std::thread server([&] {
    for (int i = 0; i < 3; ++i) {
      const RawSocket client = accept(listener, nullptr, nullptr);
      if (client == kInvalid) return;
      RecvUntil(client, "\r\n\r\n");
      const std::string response =
          "HTTP/1.1 302 Found\r\nLocation: /loop/" + std::to_string(i + 1) +
          "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
      SendAll(client, response);
      CloseRaw(client);
    }
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/loop/0";
  spec.timeout_ms = 5000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.follow_redirects = true;
  spec.max_redirects = 2;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  server.join();
  Check(!outcome.ok && outcome.error == "redirect_limit",
        "redirect count is bounded by max_redirects");
  CloseRaw(listener);
}

void TestBodyCap() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "body cap listener");
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    char buffer[1024];
    recv(client, buffer, sizeof(buffer), 0);
    const std::string payload(512, 'x');
    const std::string response =
        "HTTP/1.1 200 OK\r\nContent-Length: " + std::to_string(payload.size()) +
        "\r\nConnection: close\r\n\r\n" + payload;
    SendAll(client, response);
    CloseRaw(client);
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/large";
  spec.timeout_ms = 2000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.max_body_bytes = 64;
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  server.join();
  CloseRaw(listener);
  Check(!outcome.ok && outcome.error == "response_body_too_large",
        "caller body cap is enforced");
}

void TestRequestInjectionRejected() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "injection listener");
  std::atomic<bool> accepted{false};
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client != kInvalid) {
      accepted.store(true);
      CloseRaw(client);
    }
  });
  const std::string base = "http://127.0.0.1:" + std::to_string(port);
  aquascope::tools::HttpSpec control_url;
  control_url.url = base + "/a\r\nX-Injected: 1";
  control_url.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  control_url.timeout_ms = 300;
  auto outcome = aquascope::tools::ExecuteHttp(control_url);
  Check(!outcome.ok && outcome.error == "invalid_url",
        "CRLF in URL rejected before connect");

  aquascope::tools::HttpSpec bad_method;
  bad_method.url = base + "/safe";
  bad_method.method = "GET\r\nX-Injected: 1";
  bad_method.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  outcome = aquascope::tools::ExecuteHttp(bad_method);
  Check(!outcome.ok && outcome.error == "invalid_method",
        "CRLF in method rejected before connect");

  aquascope::tools::HttpSpec bad_header;
  bad_header.url = base + "/safe";
  bad_header.headers.push_back({"X-Test", "ok\r\nX-Injected: 1"});
  bad_header.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  outcome = aquascope::tools::ExecuteHttp(bad_header);
  Check(!outcome.ok && outcome.error == "invalid_header",
        "CRLF in header value rejected before connect");

  Check(!accepted.load(), "invalid request never reaches the listener");
  ReleaseAccept(listener, port);
  server.join();
  CloseRaw(listener);
}

void TestUntilCloseBodyAndCap() {
  for (bool oversized : {false, true}) {
    int port = 0;
    const RawSocket listener = CreateListener(&port);
    Check(listener != -1, "until-close listener");
    std::thread server([&] {
      const RawSocket client = accept(listener, nullptr, nullptr);
      if (client == kInvalid) return;
      char buffer[1024];
      recv(client, buffer, sizeof(buffer), 0);
      const std::string payload(128, 'u');
      const std::string response =
          "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + payload;
      SendAll(client, response);
      CloseRaw(client);
    });
    aquascope::tools::HttpSpec spec;
    spec.url = "http://127.0.0.1:" + std::to_string(port) + "/until-close";
    spec.timeout_ms = 2000;
    spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
    if (oversized) spec.max_body_bytes = 64;
    const auto outcome = aquascope::tools::ExecuteHttp(spec);
    server.join();
    CloseRaw(listener);
    if (oversized) {
      Check(!outcome.ok && outcome.error == "response_body_too_large",
            "until-close body obeys the size ceiling");
    } else {
      Check(outcome.ok && outcome.status == 200 &&
                outcome.body == std::string(128, 'u'),
            "until-close response is read through EOF");
    }
  }
}

void TestCancellationInterruptsWait() {
  int port = 0;
  const RawSocket listener = CreateListener(&port);
  Check(listener != -1, "cancel listener");
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) return;
    char buffer[1024];
    recv(client, buffer, sizeof(buffer), 0);
    std::this_thread::sleep_for(std::chrono::milliseconds(1200));
    CloseRaw(client);
  });
  aquascope::tools::HttpSpec spec;
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/wait";
  spec.timeout_ms = 5000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  std::atomic<bool> cancel{false};
  spec.cancelled = [&] { return cancel.load(); };
  std::thread canceller([&] {
    std::this_thread::sleep_for(std::chrono::milliseconds(150));
    cancel.store(true);
  });
  const auto started = std::chrono::steady_clock::now();
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  canceller.join();
  server.join();
  CloseRaw(listener);
  Check(!outcome.ok && outcome.error == "cancelled",
        "active HTTP wait reports cancellation");
  Check(elapsed < 1000, "cancellation wakes a blocking response read");
}

}  // namespace

int main() {
#ifdef _WIN32
  WSADATA data;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    std::fprintf(stderr, "WSAStartup failed\n");
    return 1;
  }
#endif
  TestHttp();
  TestHttpFailure();
  TestWebSocket();
  TestWebSocketBlockedBeforeConnect();
  TestTlsFailureClassification();
  TestAddressClassification();
  TestStrictScopeRejectsLoopback();
  TestMetadataBlockedInEveryScope();
  TestTotalDeadline();
  TestRedirectNotFollowed();
  TestRedirectFollowOptIn();
  TestRedirectHopLimit();
  TestBodyCap();
  TestRequestInjectionRejected();
  TestUntilCloseBodyAndCap();
  TestCancellationInterruptsWait();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d http client check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("HTTP client checks passed\n");
  return 0;
}