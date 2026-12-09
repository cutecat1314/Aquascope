#ifndef AQUASCOPE_RUNTIME_STATE_H
#define AQUASCOPE_RUNTIME_STATE_H

#include <cstdint>
#include <mutex>
#include <string>

namespace aquascope::runtime {

enum class ListenerState {
  kClosed = 0,
  kBinding = 1,
  kListening = 2,
  kDraining = 3,
  kFailed = 4,
};

enum class VpnState {
  kStopped = 0,
  kStarting = 1,
  kRunning = 2,
  kStopping = 3,
  kFailed = 4,
};

struct RuntimeSnapshot {
  ListenerState listener = ListenerState::kClosed;
  VpnState vpn = VpnState::kStopped;
  bool busy = false;
  bool running = false;
  int port = 0;
  std::string error;
};

const char* ListenerStateName(ListenerState state);
const char* VpnStateName(VpnState state);

class RuntimeState {
 public:
  void SetListener(ListenerState state, int port, std::string error);
  void SetVpn(VpnState state);
  RuntimeSnapshot Snapshot() const;

 private:
  mutable std::mutex mutex_;
  ListenerState listener_ = ListenerState::kClosed;
  VpnState vpn_ = VpnState::kStopped;
  int port_ = 0;
  std::string error_;
};

}  // namespace aquascope::runtime

#endif