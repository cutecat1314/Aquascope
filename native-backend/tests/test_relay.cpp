#include "listener.h"
#include "parser.h"
#include "relay.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>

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
void ShutdownWrite(RawSocket socket) { shutdown(socket, SD_SEND); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
void ShutdownWrite(RawSocket socket) { shutdown(socket, SHUT_WR); }
#endif

int CreateListener(int* port) {
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  if (listener == kInvalidSocket) {
    return -1;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  if (bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) !=
      0) {
    CloseRaw(listener);
    return -1;
  }
  if (listen(listener, 4) != 0) {
    CloseRaw(listener);
    return -1;
  }
  sockaddr_in bound{};
  socklen_t length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  *port = ntohs(bound.sin_port);
  return static_cast<int>(listener);
}

RawSocket Connect(int port) {
  const RawSocket socket_handle = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(socket_handle, reinterpret_cast<sockaddr*>(&address),
              sizeof(address)) != 0) {
    CloseRaw(socket_handle);
    return kInvalidSocket;
  }
  return socket_handle;
}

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

struct EchoServer {
  int port = 0;
  int listener = -1;
  std::thread thread;
  std::atomic<bool> finished{false};
  std::string received;
};

EchoServer* StartEchoServer() {
  auto* server = new EchoServer();
  server->listener = CreateListener(&server->port);
  if (server->listener < 0) {
    return nullptr;
  }
  server->thread = std::thread([server] {
    const RawSocket client = accept(server->listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      server->finished = true;
      return;
    }
    char chunk[4096];
    while (true) {
      const int received = recv(client, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        break;
      }
      server->received.append(chunk, static_cast<std::size_t>(received));
      SendAll(client, std::string(chunk, static_cast<std::size_t>(received)));
    }
    CloseRaw(client);
    server->finished = true;
  });
  return server;
}

void StopEchoServer(EchoServer* server) {
  if (server == nullptr) {
    return;
  }
  CloseRaw(static_cast<RawSocket>(server->listener));
  if (server->thread.joinable()) {
    server->thread.join();
  }
  delete server;
}

struct HttpServer {
  int port = 0;
  int listener = -1;
  std::thread thread;
  std::string response;
  std::string request;
};

HttpServer* StartHttpServer(const std::string& response, int hold_ms = 0) {
  auto* server = new HttpServer();
  server->response = response;
  server->listener = CreateListener(&server->port);
  if (server->listener < 0) {
    return nullptr;
  }
  server->thread = std::thread([server, hold_ms] {
    const RawSocket client = accept(server->listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      return;
    }
    server->request = RecvUntil(client, "\r\n\r\n");
    if (hold_ms > 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(hold_ms));
    } else {
      SendAll(client, server->response);
    }
    CloseRaw(client);
  });
  return server;
}

void StopHttpServer(HttpServer* server) {
  if (server == nullptr) {
    return;
  }
  CloseRaw(static_cast<RawSocket>(server->listener));
  if (server->thread.joinable()) {
    server->thread.join();
  }
  delete server;
}

struct ConnectSession {
  aquascope::net::Listener* listener = nullptr;
  int client = -1;
  int server_side = -1;
  int upstream = -1;
  std::string head;
  std::string leftover;
  aquascope::http1::RelayResult result;
  std::thread relay;
};

bool OpenConnectSession(ConnectSession* session, int upstream_port) {
  session->server_side = -1;
  std::string error;
  if (!session->listener->Start(0, &error)) {
    return false;
  }
  session->client = static_cast<int>(Connect(session->listener->port()));
  if (session->client == -1) {
    return false;
  }
  SendAll(static_cast<RawSocket>(session->client),
          "CONNECT upstream.test:443 HTTP/1.1\r\nHost: upstream.test\r\n\r\nPING");
  aquascope::net::SocketHandle handle = -1;
  if (!session->listener->Accept(1000, &handle)) {
    return false;
  }
  session->server_side = static_cast<int>(handle);
  session->head = RecvUntil(static_cast<RawSocket>(session->server_side),
                            "\r\n\r\n");
  aquascope::http1::RequestHead request;
  std::size_t consumed = 0;
  if (aquascope::http1::ParseRequestHead(session->head, &consumed, &request,
                                        &error) !=
          aquascope::http1::ParseStatus::kOk ||
      request.method != "CONNECT") {
    return false;
  }
  session->leftover = session->head.substr(consumed);
  session->upstream = static_cast<int>(Connect(upstream_port));
  if (session->upstream == -1) {
    return false;
  }
  session->relay = std::thread([session] {
    session->result = aquascope::http1::RelayBidirectional(
        session->server_side, session->upstream, session->leftover, 1000);
  });
  return true;
}

void CloseConnectSession(ConnectSession* session) {
  if (session->relay.joinable()) {
    session->relay.join();
  }
  if (session->client != -1) {
    CloseRaw(static_cast<RawSocket>(session->client));
  }
  if (session->server_side != -1) {
    CloseRaw(static_cast<RawSocket>(session->server_side));
  }
  if (session->upstream != -1) {
    CloseRaw(static_cast<RawSocket>(session->upstream));
  }
}

void TestConnectTunnel() {
  EchoServer* echo = StartEchoServer();
  Check(echo != nullptr, "echo upstream starts");
  if (echo == nullptr) {
    return;
  }
  aquascope::net::Listener listener;
  ConnectSession session;
  session.listener = &listener;
  Check(OpenConnectSession(&session, echo->port), "connect session opens");
  if (session.server_side == -1) {
    listener.Stop(1000);
    StopEchoServer(echo);
    return;
  }

  std::string first = RecvUntil(static_cast<RawSocket>(session.client), "PING");
  Check(first.find("PING") != std::string::npos,
        "tunnelled first packet echoed byte-for-byte");

  std::string payload;
  for (int index = 0; index < 1024; ++index) {
    payload.push_back(static_cast<char>(index % 256));
  }
  SendAll(static_cast<RawSocket>(session.client), payload);
  std::string echoed;
  while (echoed.size() < payload.size()) {
    char chunk[4096];
    const int received = recv(static_cast<RawSocket>(session.client), chunk,
                              sizeof(chunk), 0);
    if (received <= 0) {
      break;
    }
    echoed.append(chunk, static_cast<std::size_t>(received));
  }
  Check(echoed == payload, "tunnel preserves binary payload exactly");

  ShutdownWrite(static_cast<RawSocket>(session.client));
  session.relay.join();
  Check(session.result.ok && session.result.client_to_upstream > 0,
        "relay reports success after half-close");
  CloseConnectSession(&session);
  listener.Stop(1000);
  StopEchoServer(echo);
}

void TestHttpForward() {
  const std::string response =
      "HTTP/1.1 200 OK\r\n"
      "Content-Type: text/plain\r\n"
      "Set-Cookie: a=1\r\n"
      "Set-Cookie: b=2\r\n"
      "Content-Length: 5\r\n\r\nhello";
  HttpServer* upstream = StartHttpServer(response);
  Check(upstream != nullptr, "http upstream starts");
  if (upstream == nullptr) {
    return;
  }
  aquascope::net::Listener listener;
  std::string error;
  Check(listener.Start(0, &error), "http proxy listener starts");
  const int client = static_cast<int>(Connect(listener.port()));
  Check(client != -1, "http client connects");
  SendAll(static_cast<RawSocket>(client),
          "GET / HTTP/1.1\r\nHost: upstream.test\r\nConnection: close\r\n\r\n");
  aquascope::net::SocketHandle server_side = -1;
  Check(listener.Accept(1000, &server_side), "proxy accepts http client");
  const int upstream_socket = static_cast<int>(Connect(upstream->port));
  Check(upstream_socket != -1, "proxy connects upstream");

  const auto result = aquascope::http1::ForwardHttpOnce(
      server_side, upstream_socket, "", 2000);
  Check(result.ok, "http forward succeeds");
  Check(result.response_body_bytes == 5, "response body length recorded");
  Check(result.request_head.rfind("GET / HTTP/1.1", 0) == 0,
        "request head captured for logging");
  Check(result.response_head.find("Set-Cookie: a=1") != std::string::npos &&
            result.response_head.find("Set-Cookie: b=2") != std::string::npos,
        "multi-value response headers preserved in order");

  ShutdownWrite(static_cast<RawSocket>(server_side));
  const std::string received = RecvAll(static_cast<RawSocket>(client));
  Check(received == response, "client receives response byte-for-byte");

  listener.CloseConnection(server_side);
  CloseRaw(static_cast<RawSocket>(upstream_socket));
  CloseRaw(static_cast<RawSocket>(client));
  listener.Stop(500);
  StopHttpServer(upstream);
}

void TestChunkedAndCompressedBody() {
  const std::string chunked =
      "HTTP/1.1 200 OK\r\n"
      "Transfer-Encoding: chunked\r\n\r\n"
      "5\r\nhello\r\n0\r\nX-Trailer: v\r\n\r\n";
  HttpServer* upstream = StartHttpServer(chunked);
  Check(upstream != nullptr, "chunked upstream starts");
  if (upstream == nullptr) {
    return;
  }
  aquascope::net::Listener listener;
  std::string error;
  listener.Start(0, &error);
  const int client = static_cast<int>(Connect(listener.port()));
  SendAll(static_cast<RawSocket>(client),
          "GET /chunked HTTP/1.1\r\nHost: upstream.test\r\n\r\n");
  aquascope::net::SocketHandle server_side = -1;
  listener.Accept(1000, &server_side);
  const int upstream_socket = static_cast<int>(Connect(upstream->port));
  const auto result = aquascope::http1::ForwardHttpOnce(server_side,
                                                       upstream_socket, "", 2000);
  Check(result.ok && result.response_body_bytes == 5,
        "chunked response payload counted");
  ShutdownWrite(static_cast<RawSocket>(server_side));
  const std::string received = RecvAll(static_cast<RawSocket>(client));
  Check(received == chunked,
        "chunked response and trailer forwarded byte-for-byte");

  listener.CloseConnection(server_side);
  CloseRaw(static_cast<RawSocket>(upstream_socket));
  CloseRaw(static_cast<RawSocket>(client));
  listener.Stop(500);
  StopHttpServer(upstream);

  std::string compressed_body;
  compressed_body.push_back(static_cast<char>(0x1f));
  compressed_body.push_back(static_cast<char>(0x8b));
  compressed_body.push_back(static_cast<char>(0x00));
  compressed_body.push_back(static_cast<char>(0xff));
  const std::string compressed =
      "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 4\r\n\r\n" +
      compressed_body;
  HttpServer* compressed_upstream = StartHttpServer(compressed);
  Check(compressed_upstream != nullptr, "compressed upstream starts");
  if (compressed_upstream == nullptr) {
    return;
  }
  aquascope::net::Listener compressed_listener;
  compressed_listener.Start(0, &error);
  const int compressed_client =
      static_cast<int>(Connect(compressed_listener.port()));
  SendAll(static_cast<RawSocket>(compressed_client),
          "GET /gzip HTTP/1.1\r\nHost: upstream.test\r\n\r\n");
  aquascope::net::SocketHandle compressed_server = -1;
  compressed_listener.Accept(1000, &compressed_server);
  const int compressed_upstream_socket =
      static_cast<int>(Connect(compressed_upstream->port));
  const auto compressed_result = aquascope::http1::ForwardHttpOnce(
      compressed_server, compressed_upstream_socket, "", 2000);
  Check(compressed_result.ok, "compressed response forwarded");
  ShutdownWrite(static_cast<RawSocket>(compressed_server));
  const std::string compressed_received =
      RecvAll(static_cast<RawSocket>(compressed_client));
  Check(compressed_received == compressed,
        "compressed body forwarded without re-encoding");
  compressed_listener.CloseConnection(compressed_server);
  CloseRaw(static_cast<RawSocket>(compressed_upstream_socket));
  CloseRaw(static_cast<RawSocket>(compressed_client));
  compressed_listener.Stop(500);
  StopHttpServer(compressed_upstream);
}

void TestTimeout() {
  HttpServer* upstream = StartHttpServer("", 500);
  Check(upstream != nullptr, "silent upstream starts");
  if (upstream == nullptr) {
    return;
  }
  aquascope::net::Listener listener;
  std::string error;
  listener.Start(0, &error);
  const int client = static_cast<int>(Connect(listener.port()));
  SendAll(static_cast<RawSocket>(client),
          "GET / HTTP/1.1\r\nHost: silent.test\r\n\r\n");
  aquascope::net::SocketHandle server_side = -1;
  listener.Accept(1000, &server_side);
  const int upstream_socket = static_cast<int>(Connect(upstream->port));
  const auto result = aquascope::http1::ForwardHttpOnce(server_side,
                                                       upstream_socket, "", 50);
  Check(!result.ok && result.idle_timeout,
        "silent upstream reports idle timeout");
  listener.CloseConnection(server_side);
  CloseRaw(static_cast<RawSocket>(upstream_socket));
  CloseRaw(static_cast<RawSocket>(client));
  listener.Stop(500);
  StopHttpServer(upstream);
}

}  // namespace

int main() {
#ifdef _WIN32
  WSADATA winsock{};
  WSAStartup(MAKEWORD(2, 2), &winsock);
#endif
  TestConnectTunnel();
  TestHttpForward();
  TestChunkedAndCompressedBody();
  TestTimeout();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d relay check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("HTTP relay checks passed\n");
  return 0;
}