#include "block.h"
#include "chain.h"
#include "environment.h"
#include "hosts.h"
#include "map.h"
#include "parser.h"
#include "rewrite.h"
#include "transaction.h"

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
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

bool SendAll(RawSocket socket, const std::string& data) {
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

std::string RecvUntil(RawSocket socket, const std::string& terminator,
                      std::string buffer = {}) {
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

std::string RecvAll(RawSocket socket) {
  std::string buffer;
  char chunk[4096];
  while (true) {
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      break;
    }
    buffer.append(chunk, static_cast<std::size_t>(received));
  }
  return buffer;
}

RawSocket CreateListener(int* port) {
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  if (listener == kInvalidSocket) {
    return kInvalidSocket;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  if (bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0 ||
      listen(listener, 4) != 0) {
    CloseRaw(listener);
    return kInvalidSocket;
  }
  sockaddr_in bound{};
  int length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  *port = ntohs(bound.sin_port);
  return listener;
}

RawSocket Accept(RawSocket listener) {
  return accept(listener, nullptr, nullptr);
}

RawSocket Connect(int port) {
  const RawSocket handle = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(handle, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
    CloseRaw(handle);
    return kInvalidSocket;
  }
  return handle;
}

struct UpstreamServer {
  RawSocket listener = kInvalidSocket;
  int port = 0;
  std::thread thread;
  std::string request;
  std::atomic<int> connections{0};

  bool Start(const std::string& response) {
    listener = CreateListener(&port);
    if (listener == kInvalidSocket) {
      return false;
    }
    thread = std::thread([this, response] {
      const RawSocket client = Accept(listener);
      if (client == kInvalidSocket) {
        return;
      }
      ++connections;
      request = RecvUntil(client, "\r\n\r\n");
      const std::string::size_type head_end = request.find("\r\n\r\n");
      if (head_end != std::string::npos) {
        aquascope::http1::RequestHead head;
        std::size_t consumed = 0;
        std::string error;
        if (aquascope::http1::ParseRequestHead(request.substr(0, head_end + 4),
                                              &consumed, &head, &error) ==
            aquascope::http1::ParseStatus::kOk) {
          const auto framing =
              aquascope::http1::FramingFromHeaders(head.headers, false);
          const std::size_t length = static_cast<std::size_t>(framing.length);
          while (request.size() < head_end + 4 + length) {
            char chunk[4096];
            const int received = recv(client, chunk, sizeof(chunk), 0);
            if (received <= 0) {
              break;
            }
            request.append(chunk, static_cast<std::size_t>(received));
          }
        }
      }
      SendAll(client, response);
      CloseRaw(client);
    });
    return true;
  }

  void Stop() {
    if (thread.joinable()) {
      thread.join();
    }
    if (listener != kInvalidSocket) {
      CloseRaw(listener);
      listener = kInvalidSocket;
    }
  }
};

aquascope::http1::SocketHandle ConnectTo(const std::string&, uint16_t port,
                                       uint32_t) {
  return static_cast<aquascope::http1::SocketHandle>(Connect(port));
}

std::string HeaderValue(const std::vector<aquascope::http1::Header>& headers,
                        const std::string& name) {
  const auto values = aquascope::http1::HeaderValues(headers, name);
  return values.empty() ? std::string() : values.front();
}

int CountTrace(const std::vector<std::string>& trace, const std::string& entry) {
  int count = 0;
  for (const auto& item : trace) {
    if (item == entry) {
      ++count;
    }
  }
  return count;
}

void TestForwardWithRewrite() {
  UpstreamServer server;
  const std::string response =
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 8\r\n"
      "Connection: close\r\n\r\nupstream";
  Check(server.Start(response), "upstream server starts");

  aquascope::interceptors::HostsTable hosts;
  hosts.Add({"hosts", "", "upstream.test", "127.0.0.1", true, false});

  aquascope::interceptors::RewriteTable rewrite_table;
  aquascope::interceptors::RewriteRule rule;
  rule.name = "combo-update";
  rule.url = "*upstream.test*";
  rule.kind = aquascope::interceptors::RewriteRuleKind::kRequestUpdate;
  aquascope::interceptors::RewriteItem add_header;
  add_header.kind = aquascope::interceptors::RewriteItemKind::kAddHeader;
  add_header.key = "X-Combo";
  add_header.value = "yes";
  rule.items.push_back(add_header);
  aquascope::interceptors::RewriteItem update_body;
  update_body.kind = aquascope::interceptors::RewriteItemKind::kUpdateBody;
  update_body.key = "client";
  update_body.value = "rewritten";
  update_body.use_regex = false;
  rule.items.push_back(update_body);
  rewrite_table.AddRule(rule);

  aquascope::interceptors::MapTable map;
  aquascope::interceptors::BlockTable block;

  aquascope::interceptors::InterceptorChain chain;
  chain.Apply(
      {std::make_shared<aquascope::interceptors::HostsInterceptor>(hosts),
       std::make_shared<aquascope::interceptors::MapInterceptor>(map),
       std::make_shared<aquascope::interceptors::RewriteInterceptor>(
           rewrite_table),
       std::make_shared<aquascope::interceptors::BlockInterceptor>(block)},
      7);

  int ignored = 0;
  const RawSocket client_listener = CreateListener(&ignored);
  Check(client_listener != kInvalidSocket, "client listener starts");
  const RawSocket client_side = Connect(ignored);
  Check(client_side != kInvalidSocket, "client connects");
  const RawSocket proxy_side = Accept(client_listener);
  Check(proxy_side != kInvalidSocket, "proxy accepts");

  const std::string request =
      "PUT /hello HTTP/1.1\r\nHost: upstream.test:" +
      std::to_string(server.port) +
      "\r\nContent-Type: text/plain\r\nContent-Length: 19\r\n\r\n"
      "{\"message\":\"client\"}";
  Check(SendAll(client_side, request), "client sends request");

  aquascope::interceptors::Exchange exchange;
  const aquascope::http1::TransactionResult result =
      aquascope::http1::RunTransaction(proxy_side, ConnectTo, chain, "http",
                                      &exchange, 2000);
  Check(result.ok, "transaction forwards");
  Check(!result.blocked, "transaction not blocked");
  Check(!result.synthetic, "transaction not synthetic");
  Check(result.upstream_connections == 1, "transaction opens one upstream");
  Check(result.status == 200, "transaction response status");
  Check(exchange.method == "PUT", "request method preserved");
  Check(HeaderValue(exchange.request_headers, "X-Combo") == "yes",
        "rewrite added request header");
  Check(exchange.request_body.find("rewritten") != std::string::npos,
        "rewrite updated request body");
  Check(CountTrace(exchange.trace, "preConnect:hosts") == 1,
        "real chain order starts with hosts");
  Check(CountTrace(exchange.trace, "onRequest:map") == 1,
        "map runs on request");
  Check(CountTrace(exchange.trace, "onRequest:rewrite") == 1,
        "rewrite runs on request");
  Check(CountTrace(exchange.trace, "onRequest:block") == 1,
        "block runs on request");
  Check(exchange.applied_version == 7, "transaction uses applied version");

  server.Stop();
  CloseRaw(proxy_side);
  CloseRaw(client_side);
  CloseRaw(client_listener);
  Check(server.request.find("X-Combo: yes") != std::string::npos,
        "upstream observed rewritten header");
  Check(server.request.find("rewritten") != std::string::npos,
        "upstream observed rewritten body");
  Check(server.request.find("Host: 127.0.0.1") != std::string::npos ||
            server.request.find("Host: upstream.test") != std::string::npos,
        "upstream observed mapped host");
}

void TestMapShortCircuit() {
  aquascope::interceptors::HostsTable hosts;
  aquascope::interceptors::MapTable map;
  aquascope::interceptors::MapRule rule;
  rule.name = "local";
  rule.url = "http://map.test/*";
  rule.type = "local";
  rule.item.status_code = 202;
  rule.item.headers.push_back({"Content-Type", "application/json"});
  rule.item.body = "{\"mapped\":true}";
  map.AddRule(rule);
  aquascope::interceptors::RewriteTable rewrite;
  aquascope::interceptors::BlockTable block;

  aquascope::interceptors::InterceptorChain chain;
  chain.Apply(
      {std::make_shared<aquascope::interceptors::HostsInterceptor>(hosts),
       std::make_shared<aquascope::interceptors::MapInterceptor>(map),
       std::make_shared<aquascope::interceptors::RewriteInterceptor>(rewrite),
       std::make_shared<aquascope::interceptors::BlockInterceptor>(block)},
      1);

  int ignored = 0;
  const RawSocket listener = CreateListener(&ignored);
  const RawSocket client_side = Connect(ignored);
  const RawSocket proxy_side = Accept(listener);
  Check(SendAll(client_side,
                "GET /anything HTTP/1.1\r\nHost: map.test\r\n\r\n"),
        "map client sends");

  int connects = 0;
  const auto connector = [&connects](const std::string&, uint16_t, uint32_t) {
    ++connects;
    return static_cast<aquascope::http1::SocketHandle>(kInvalidSocket);
  };
  aquascope::interceptors::Exchange exchange;
  const aquascope::http1::TransactionResult result =
      aquascope::http1::RunTransaction(proxy_side, connector, chain, "http",
                                      &exchange, 2000);
  Check(result.ok && result.synthetic, "map transaction synthetic");
  Check(result.upstream_connections == 0, "map avoids upstream");
  Check(connects == 0, "map connector not invoked");
  Check(result.status == 202, "map status applied");
  const std::string response = RecvUntil(client_side, "{\"mapped\":true}");
  CloseRaw(proxy_side);
  Check(response.find("HTTP/1.1 202") != std::string::npos,
        "client receives map status");
  Check(response.find("{\"mapped\":true}") != std::string::npos,
        "client receives map body");
  CloseRaw(client_side);
  CloseRaw(listener);
}

void TestBlockShortCircuit() {
  aquascope::interceptors::HostsTable hosts;
  aquascope::interceptors::MapTable map;
  aquascope::interceptors::RewriteTable rewrite;
  aquascope::interceptors::BlockTable block;
  block.Add({"http://blocked.test/*",
             aquascope::interceptors::BlockTarget::kRequest, true});

  aquascope::interceptors::InterceptorChain chain;
  chain.Apply(
      {std::make_shared<aquascope::interceptors::HostsInterceptor>(hosts),
       std::make_shared<aquascope::interceptors::MapInterceptor>(map),
       std::make_shared<aquascope::interceptors::RewriteInterceptor>(rewrite),
       std::make_shared<aquascope::interceptors::BlockInterceptor>(block)},
      1);

  int ignored = 0;
  const RawSocket listener = CreateListener(&ignored);
  const RawSocket client_side = Connect(ignored);
  const RawSocket proxy_side = Accept(listener);
  Check(SendAll(client_side,
                "GET /anything HTTP/1.1\r\nHost: blocked.test\r\n\r\n"),
        "block client sends");

  int connects = 0;
  const auto connector = [&connects](const std::string&, uint16_t, uint32_t) {
    ++connects;
    return static_cast<aquascope::http1::SocketHandle>(kInvalidSocket);
  };
  aquascope::interceptors::Exchange exchange;
  const aquascope::http1::TransactionResult result =
      aquascope::http1::RunTransaction(proxy_side, connector, chain, "http",
                                      &exchange, 2000);
  Check(result.ok && result.blocked, "block transaction blocked");
  Check(result.upstream_connections == 0, "block avoids upstream");
  Check(connects == 0, "block connector not invoked");
  CloseRaw(proxy_side);
  CloseRaw(client_side);
  CloseRaw(listener);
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
  TestForwardWithRewrite();
  TestMapShortCircuit();
  TestBlockShortCircuit();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d combo real check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Combo real checks passed\n");
  return 0;
}