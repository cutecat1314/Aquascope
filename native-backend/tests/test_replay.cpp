#include "replay.h"

#include <cstdio>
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
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

void TestManager() {
  aquascope::tools::ReplayManager manager;
  aquascope::tools::HttpSpec spec;
  spec.method = "GET";
  spec.url = "http://127.0.0.1:1/any";
  const uint64_t first = manager.Add("first", spec);
  const uint64_t second = manager.Add("second", spec);
  Check(first != second, "replay ids unique");
  Check(manager.Size() == 2, "replay add");
  Check(manager.Rename(first, "renamed"), "replay rename");
  aquascope::tools::ReplayEntry entry;
  Check(manager.Find(first, &entry) && entry.name == "renamed",
        "replay rename applied");
  Check(manager.List().size() == 2, "replay list");
  Check(manager.Remove(second), "replay remove");
  Check(manager.Size() == 1, "replay remove applied");
  const auto missing = manager.Execute(second);
  Check(!missing.ok && missing.error == "replay_not_found",
        "replay missing id");
}

void TestExecute(bool truncated = false) {
  int port = 0;
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address));
  listen(listener, 2);
  sockaddr_in bound{};
  int length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  port = ntohs(bound.sin_port);
  std::thread server([&] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalid) {
      return;
    }
    std::string buffer;
    char chunk[4096];
    while (buffer.find("\r\n\r\n") == std::string::npos) {
      const int got = recv(client, chunk, sizeof(chunk), 0);
      if (got <= 0) {
        break;
      }
      buffer.append(chunk, static_cast<std::size_t>(got));
    }
    const std::string response =
        "HTTP/1.1 200 OK\r\nContent-Length: "+std::string(truncated?"7":"6")+"\r\nConnection: close\r\n\r\nreplay";
    std::size_t sent = 0;
    while (sent < response.size()) {
      const int written = send(client, response.data() + sent,
                               static_cast<int>(response.size() - sent), 0);
      if (written <= 0) {
        break;
      }
      sent += static_cast<std::size_t>(written);
    }
    CloseRaw(client);
  });

  aquascope::tools::ReplayManager manager;
  aquascope::tools::HttpSpec spec;
  spec.method = "GET";
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/replay";
  spec.timeout_ms = 2000;
  const uint64_t id = manager.Add("live", spec);
  const auto outcome = manager.Execute(id);
  server.join();
  CloseRaw(listener);
  if(truncated)Check(!outcome.ok&&outcome.error=="response_body_incomplete","replay rejects truncated Content-Length response");
  else {Check(outcome.ok, "replay execute succeeds");Check(outcome.body == "replay", "replay execute body");}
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
  TestManager();
  TestExecute();
  TestExecute(true);
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d replay check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Replay checks passed\n");
  return 0;
}