#ifndef AQUASCOPE_BINDING_EVENT_BRIDGE_H
#define AQUASCOPE_BINDING_EVENT_BRIDGE_H

#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace aquascope::binding {

enum class EventKind : uint32_t {
  kSnapshot = 1,
  kCaptureState = 2,
  kPaused = 3,
  kJobProgress = 4,
  kError = 5,
  kThemeCount = 6,
};

struct BridgeEvent {
  uint64_t epoch = 0;
  uint64_t sequence = 0;
  EventKind kind = EventKind::kSnapshot;
  uint64_t applied_version = 0;
  uint64_t request_id = 0;
  std::string payload;
};

struct BridgeLimits {
  std::size_t max_items = 200;
  std::size_t max_bytes = 4u * 1024u * 1024u;
};

struct GapInfo {
  uint64_t epoch = 0;
  uint64_t first_lost = 0;
  uint64_t last_lost = 0;
};

enum class PushStatus {
  kAccepted = 0,
  kMerged = 1,
  kDropped = 2,
  kRejectedOverBudget = 3,
  kClosed = 4,
};

struct BridgeStats {
  uint64_t accepted = 0;
  uint64_t merged = 0;
  uint64_t dropped = 0;
  uint64_t rejected = 0;
  uint64_t gaps = 0;
  std::size_t items = 0;
  std::size_t bytes = 0;
};

class EventBridge {
 public:
  using GapCallback = std::function<void(const GapInfo&)>;

  EventBridge(BridgeLimits limits, GapCallback gap_callback);

  PushStatus Push(BridgeEvent event);
  bool Pop(BridgeEvent* out);
  void StopAccepting();
  void ReleaseQueued();
  BridgeStats Stats() const;
  std::size_t QueuedBytes() const;

  static bool IsMergeable(EventKind kind);

 private:
  void RecordGapLocked(uint64_t epoch, uint64_t first, uint64_t last);
  bool EvictMergeableLocked();

  mutable std::mutex mu_;
  BridgeLimits limits_;
  GapCallback gap_callback_;
  std::deque<BridgeEvent> queue_;
  std::size_t bytes_ = 0;
  uint64_t next_sequence_ = 1;
  bool accepting_ = true;
  BridgeStats stats_;
};

}  // namespace aquascope::binding

#endif