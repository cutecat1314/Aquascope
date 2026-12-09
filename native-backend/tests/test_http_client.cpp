#include "http_client.h"
#include "../src/streams/ws.h"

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
  const auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(!outcome.ok, "http failure reported");
  Check(!outcome.error.empty(), "http failure has error");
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
      "ws://127.0.0.1:" + std::to_string(port) + "/echo", {"hello-ws"}, 2000);
  server.join();
  CloseRaw(listener);
  Check(outcome.ok, "ws execute succeeds");
  Check(outcome.status == 101, "ws upgrade status");
  Check(outcome.messages.size() == 1 && outcome.messages[0] == "hello-ws",
        "ws echo payload");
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