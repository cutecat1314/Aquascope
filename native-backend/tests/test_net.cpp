#include "listener.h"
#include "runtime_state.h"

#include <atomic>
#include <chrono>
#include <cstdio>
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

RawSocket ConnectTo(int port) {
  const RawSocket socket_handle = socket(AF_INET, SOCK_STREAM, 0);
  if (socket_handle == kInvalidSocket) {
    return kInvalidSocket;
  }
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

void TestStartAcceptStop() {
  aquascope::net::Listener listener;
  std::string error;
  Check(listener.Start(0, &error), "listener starts on ephemeral port");
  Check(listener.Status().state == aquascope::net::ListenerState::kListening,
        "listener state is listening");
  const int port = listener.port();
  Check(port > 0, "ephemeral port assigned");

  RawSocket client = ConnectTo(port);
  Check(client != kInvalidSocket, "client connects");

  aquascope::net::SocketHandle server_side = -1;
  Check(listener.Accept(1000, &server_side) && server_side != -1,
        "listener accepts connection");

  const char payload[] = "ping";
  const int sent = send(static_cast<RawSocket>(server_side), payload, 4, 0);
  Check(sent == 4, "server sends payload");
  char buffer[8] = {0};
  const int received = recv(client, buffer, sizeof(buffer), 0);
  Check(received == 4 && std::string(buffer, 4) == "ping",
        "client receives payload");

  listener.CloseConnection(server_side);
  CloseRaw(client);

  Check(listener.Stop(1000), "listener stops");
  Check(listener.Status().state == aquascope::net::ListenerState::kClosed,
        "listener state is closed");
}

void TestPortInUseAndRepeatStart() {
  aquascope::net::Listener first;
  std::string error;
  Check(first.Start(0, &error), "first listener starts");
  const int port = first.port();

  aquascope::net::Listener second;
  Check(!second.Start(port, &error), "second listener fails on used port");
  Check(error == "port_in_use", "port_in_use reported");
  Check(second.Status().state == aquascope::net::ListenerState::kFailed,
        "failed state on bind error");

  aquascope::net::Listener busy;
  Check(busy.Start(0, &error), "busy listener starts");
  Check(!busy.Start(0, &error) && error == "busy", "repeat start is busy");
  Check(busy.Stop(500), "busy listener stops");

  Check(first.Stop(500), "first listener stops");
  Check(second.Start(0, &error), "failed listener can retry after stop");
  second.Stop(500);
}

void TestDrainClosesQueuedConnections() {
  aquascope::net::Listener listener;
  std::string error;
  Check(listener.Start(0, &error), "drain listener starts");
  const int port = listener.port();
  RawSocket client = ConnectTo(port);
  Check(client != kInvalidSocket, "drain client connects");

  const int timeout_ms = 500;
  const auto deadline = std::chrono::steady_clock::now() +
                        std::chrono::milliseconds(timeout_ms);
  while (listener.Status().queued == 0 &&
         std::chrono::steady_clock::now() < deadline) {
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  Check(listener.Status().queued == 1, "queued connection visible before drain");

  Check(listener.Stop(50), "drain stop succeeds");
  Check(listener.Status().queued == 0, "queued connections released");

  char buffer[4] = {0};
  const int received = recv(client, buffer, sizeof(buffer), 0);
  Check(received <= 0, "server closed queued connection");
  CloseRaw(client);
}

void TestConcurrentStartStop() {
  aquascope::net::Listener listener;
  std::atomic<int> failures{0};
  std::vector<std::thread> threads;
  for (int index = 0; index < 4; ++index) {
    threads.emplace_back([&listener, &failures] {
      for (int round = 0; round < 5; ++round) {
        std::string error;
        if (!listener.Start(0, &error)) {
          if (error != "busy") {
            failures.fetch_add(1);
          }
        }
        listener.Stop(20);
      }
    });
  }
  for (auto& thread : threads) {
    thread.join();
  }
  Check(failures.load() == 0, "concurrent start/stop has no unexpected failure");
  Check(listener.Status().state == aquascope::net::ListenerState::kClosed,
        "listener ends closed without deadlock");
}

void TestRuntimeStateC11() {
  aquascope::runtime::RuntimeState state;
  state.SetListener(aquascope::runtime::ListenerState::kListening, 9099, "");
  state.SetVpn(aquascope::runtime::VpnState::kRunning);
  auto snapshot = state.Snapshot();
  Check(snapshot.running && !snapshot.busy, "listener+vpn means running");

  state.SetVpn(aquascope::runtime::VpnState::kStopped);
  snapshot = state.Snapshot();
  Check(!snapshot.running, "stopping vpn stops running");
  Check(snapshot.listener == aquascope::runtime::ListenerState::kListening,
        "stopping vpn keeps listener listening (C11)");

  state.SetListener(aquascope::runtime::ListenerState::kDraining, 9099, "");
  snapshot = state.Snapshot();
  Check(snapshot.busy && !snapshot.running, "draining is busy");

  state.SetListener(aquascope::runtime::ListenerState::kFailed, 0, "port_in_use");
  snapshot = state.Snapshot();
  Check(!snapshot.running && snapshot.error == "port_in_use",
        "failed state exposes real error");
  Check(std::string(aquascope::runtime::ListenerStateName(
                        aquascope::runtime::ListenerState::kListening)) ==
            "listening",
        "listener state name stable");
}

}  // namespace

int main() {
  TestStartAcceptStop();
  TestPortInUseAndRepeatStart();
  TestDrainClosesQueuedConnections();
  TestConcurrentStartStop();
  TestRuntimeStateC11();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d net check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Net listener checks passed\n");
  return 0;
}