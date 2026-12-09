#ifndef AQUASCOPE_NET_LISTENER_H
#define AQUASCOPE_NET_LISTENER_H

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <string>
#include <thread>

namespace aquascope::net {

using SocketHandle = intptr_t;

enum class ListenerState {
  kClosed = 0,
  kBinding = 1,
  kListening = 2,
  kDraining = 3,
  kFailed = 4,
};

struct ListenerLimits {
  std::size_t max_connections = 200;
};

struct ListenerStatus {
  ListenerState state = ListenerState::kClosed;
  int port = 0;
  int queued = 0;
  std::string error;
};

class Listener {
 public:
  explicit Listener(ListenerLimits limits = {});
  ~Listener();

  Listener(const Listener&) = delete;
  Listener& operator=(const Listener&) = delete;

  bool Start(int port, std::string* error);
  bool Stop(uint32_t drain_ms);
  ListenerStatus Status() const;
  int port() const;

  bool Accept(int timeout_ms, SocketHandle* out);
  void CloseConnection(SocketHandle handle);
  void CancelStart();

 private:
  void AcceptLoop();
  void CloseListenSocket();
  void CloseQueued();

  ListenerLimits limits_;
  mutable std::mutex mutex_;
  std::mutex lifecycle_mutex_;
  std::condition_variable ready_;
  std::deque<SocketHandle> queue_;
  SocketHandle listen_handle_ = -1;
  ListenerState state_ = ListenerState::kClosed;
  int port_ = 0;
  std::string error_;
  bool stopping_ = false;
  bool running_ = false;
  std::thread thread_;
};

const char* ListenerStateName(ListenerState state);

}  // namespace aquascope::net

#endif