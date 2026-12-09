#include "listener.h"

#include <cerrno>
#include <chrono>
#include <cstring>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace aquascope::net {
namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
void EnsureWinsock() {
  static const bool ready = [] {
    WSADATA data;
    return WSAStartup(MAKEWORD(2, 2), &data) == 0;
  }();
  (void)ready;
}
bool SetReuseAddress(RawSocket socket) {
  const BOOL exclusive = TRUE;
  return setsockopt(socket, SOL_SOCKET, SO_EXCLUSIVEADDRUSE,
                    reinterpret_cast<const char*>(&exclusive),
                    sizeof(exclusive)) == 0;
}
std::string SocketError(const char* prefix) {
  return std::string(prefix) + ": " + std::to_string(WSAGetLastError());
}
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
void EnsureWinsock() {}
bool SetReuseAddress(RawSocket socket) {
  const int yes = 1;
  return setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes)) == 0;
}
std::string SocketError(const char* prefix) {
  return std::string(prefix) + ": " + std::strerror(errno);
}
#endif

RawSocket FromHandle(SocketHandle handle) {
  return static_cast<RawSocket>(handle);
}

}  // namespace

const char* ListenerStateName(ListenerState state) {
  switch (state) {
    case ListenerState::kClosed:
      return "closed";
    case ListenerState::kBinding:
      return "binding";
    case ListenerState::kListening:
      return "listening";
    case ListenerState::kDraining:
      return "draining";
    case ListenerState::kFailed:
      return "failed";
    default:
      return "unknown";
  }
}

Listener::Listener(ListenerLimits limits) : limits_(limits) { EnsureWinsock(); }

Listener::~Listener() { Stop(0); }

bool Listener::Start(int port, std::string* error) {
  std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
  std::lock_guard<std::mutex> guard(mutex_);
  if (state_ == ListenerState::kListening || state_ == ListenerState::kBinding ||
      state_ == ListenerState::kDraining) {
    if (error != nullptr) {
      *error = "busy";
    }
    return false;
  }
  state_ = ListenerState::kBinding;
  port_ = port;
  error_.clear();

  const RawSocket handle = socket(AF_INET, SOCK_STREAM, 0);
  if (handle == kInvalidSocket) {
    state_ = ListenerState::kFailed;
    error_ = SocketError("socket_failed");
    if (error != nullptr) {
      *error = error_;
    }
    return false;
  }
  SetReuseAddress(handle);

  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (bind(handle, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
    CloseRaw(handle);
    state_ = ListenerState::kFailed;
    error_ = "port_in_use";
    if (error != nullptr) {
      *error = error_;
    }
    return false;
  }
  if (listen(handle, SOMAXCONN) != 0) {
    CloseRaw(handle);
    state_ = ListenerState::kFailed;
    error_ = SocketError("listen_failed");
    if (error != nullptr) {
      *error = error_;
    }
    return false;
  }

  sockaddr_in bound{};
  socklen_t length = sizeof(bound);
  if (getsockname(handle, reinterpret_cast<sockaddr*>(&bound), &length) == 0) {
    port_ = ntohs(bound.sin_port);
  }

  listen_handle_ = static_cast<SocketHandle>(handle);
  state_ = ListenerState::kListening;
  stopping_ = false;
  running_ = true;
  thread_ = std::thread([this] { AcceptLoop(); });
  return true;
}

void Listener::CancelStart() {
  std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
  std::lock_guard<std::mutex> guard(mutex_);
  if (state_ == ListenerState::kBinding) {
    stopping_ = true;
  }
}

bool Listener::Stop(uint32_t drain_ms) {
  std::lock_guard<std::mutex> lifecycle(lifecycle_mutex_);
  {
    std::lock_guard<std::mutex> guard(mutex_);
    if (state_ == ListenerState::kClosed && !thread_.joinable() &&
        !running_) {
      return true;
    }
    if (state_ == ListenerState::kListening) {
      state_ = ListenerState::kDraining;
    }
    stopping_ = true;
  }

  CloseListenSocket();

  {
    std::unique_lock<std::mutex> lock(mutex_);
    if (drain_ms > 0) {
      ready_.wait_for(lock, std::chrono::milliseconds(drain_ms),
                      [this] { return queue_.empty() || !running_; });
    }
  }

  if (thread_.joinable()) {
    thread_.join();
  }

  {
    std::lock_guard<std::mutex> guard(mutex_);
    CloseQueued();
    running_ = false;
    stopping_ = false;
    listen_handle_ = -1;
    state_ = ListenerState::kClosed;
    error_.clear();
  }
  return true;
}

void Listener::AcceptLoop() {
  while (true) {
    RawSocket handle = kInvalidSocket;
    {
      std::lock_guard<std::mutex> guard(mutex_);
      if (stopping_) {
        return;
      }
      handle = FromHandle(listen_handle_);
    }
    if (handle == kInvalidSocket) {
      return;
    }

    fd_set read_set;
    FD_ZERO(&read_set);
    FD_SET(handle, &read_set);
    timeval timeout{};
    timeout.tv_sec = 0;
    timeout.tv_usec = 100000;
    const int selected = select(static_cast<int>(handle) + 1, &read_set, nullptr,
                                nullptr, &timeout);
    if (selected <= 0) {
      continue;
    }

    sockaddr_in peer{};
    socklen_t peer_length = sizeof(peer);
    const RawSocket client =
        accept(handle, reinterpret_cast<sockaddr*>(&peer), &peer_length);
    if (client == kInvalidSocket) {
      std::lock_guard<std::mutex> guard(mutex_);
      if (stopping_) {
        return;
      }
      continue;
    }

    std::lock_guard<std::mutex> guard(mutex_);
    if (queue_.size() >= limits_.max_connections) {
      CloseRaw(client);
      continue;
    }
    queue_.push_back(static_cast<SocketHandle>(client));
    ready_.notify_all();
  }
}

void Listener::CloseListenSocket() {
  SocketHandle handle = -1;
  {
    std::lock_guard<std::mutex> guard(mutex_);
    handle = listen_handle_;
    listen_handle_ = -1;
  }
  if (handle != -1) {
    CloseRaw(FromHandle(handle));
  }
}

void Listener::CloseQueued() {
  for (const SocketHandle handle : queue_) {
    CloseRaw(FromHandle(handle));
  }
  queue_.clear();
  ready_.notify_all();
}

bool Listener::Accept(int timeout_ms, SocketHandle* out) {
  if (out == nullptr) {
    return false;
  }
  std::unique_lock<std::mutex> lock(mutex_);
  if (queue_.empty() && timeout_ms > 0) {
    ready_.wait_for(lock, std::chrono::milliseconds(timeout_ms), [this] {
      return !queue_.empty() || state_ == ListenerState::kClosed ||
             state_ == ListenerState::kFailed;
    });
  }
  if (queue_.empty()) {
    return false;
  }
  *out = queue_.front();
  queue_.pop_front();
  return true;
}

void Listener::CloseConnection(SocketHandle handle) {
  if (handle != -1) {
    CloseRaw(FromHandle(handle));
  }
}

ListenerStatus Listener::Status() const {
  std::lock_guard<std::mutex> guard(mutex_);
  ListenerStatus status;
  status.state = state_;
  status.port = port_;
  status.queued = static_cast<int>(queue_.size());
  status.error = error_;
  return status;
}

int Listener::port() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return port_;
}

}  // namespace aquascope::net