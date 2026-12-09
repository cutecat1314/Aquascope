#include "runtime_state.h"

#include <mutex>
#include <string>
#include <utility>

namespace aquascope::runtime {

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

const char* VpnStateName(VpnState state) {
  switch (state) {
    case VpnState::kStopped:
      return "stopped";
    case VpnState::kStarting:
      return "starting";
    case VpnState::kRunning:
      return "running";
    case VpnState::kStopping:
      return "stopping";
    case VpnState::kFailed:
      return "failed";
    default:
      return "unknown";
  }
}

void RuntimeState::SetListener(ListenerState state, int port,
                               std::string error) {
  std::lock_guard<std::mutex> guard(mutex_);
  listener_ = state;
  port_ = port;
  error_ = std::move(error);
}

void RuntimeState::SetVpn(VpnState state) {
  std::lock_guard<std::mutex> guard(mutex_);
  vpn_ = state;
}

RuntimeSnapshot RuntimeState::Snapshot() const {
  std::lock_guard<std::mutex> guard(mutex_);
  RuntimeSnapshot snapshot;
  snapshot.listener = listener_;
  snapshot.vpn = vpn_;
  snapshot.port = port_;
  snapshot.error = error_;
  snapshot.busy = listener_ == ListenerState::kBinding ||
                  listener_ == ListenerState::kDraining ||
                  vpn_ == VpnState::kStarting || vpn_ == VpnState::kStopping;
  snapshot.running = listener_ == ListenerState::kListening &&
                     vpn_ == VpnState::kRunning;
  return snapshot;
}

}  // namespace aquascope::runtime