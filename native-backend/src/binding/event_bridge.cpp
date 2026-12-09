#include "event_bridge.h"

#include <utility>

namespace aquascope::binding {

EventBridge::EventBridge(BridgeLimits limits, GapCallback gap_callback)
    : limits_(limits), gap_callback_(std::move(gap_callback)) {}

bool EventBridge::IsMergeable(EventKind kind) { return kind == EventKind::kSnapshot; }

PushStatus EventBridge::Push(BridgeEvent event) {
  std::lock_guard<std::mutex> guard(mu_);
  if (!accepting_) {
    ++stats_.rejected;
    return PushStatus::kClosed;
  }

  event.sequence = next_sequence_++;
  const std::size_t incoming = event.payload.size();
  bool merged = false;

  if (IsMergeable(event.kind)) {
    for (auto it = queue_.begin(); it != queue_.end(); ++it) {
      if (it->kind == event.kind && it->request_id == event.request_id) {
        bytes_ -= it->payload.size();
        queue_.erase(it);
        merged = true;
        break;
      }
    }
  }

  bool fits = queue_.size() < limits_.max_items &&
              bytes_ + incoming <= limits_.max_bytes;
  if (!fits) {
    while ((queue_.size() >= limits_.max_items ||
            bytes_ + incoming > limits_.max_bytes) &&
           EvictMergeableLocked()) {
    }
    fits = queue_.size() < limits_.max_items &&
           bytes_ + incoming <= limits_.max_bytes;
  }

  if (!fits) {
    RecordGapLocked(event.epoch, event.sequence, event.sequence);
    if (IsMergeable(event.kind)) {
      ++stats_.dropped;
      stats_.items = queue_.size();
      stats_.bytes = bytes_;
      return PushStatus::kDropped;
    }
    ++stats_.rejected;
    stats_.items = queue_.size();
    stats_.bytes = bytes_;
    return PushStatus::kRejectedOverBudget;
  }

  bytes_ += incoming;
  queue_.push_back(std::move(event));
  if (merged) {
    ++stats_.merged;
  } else {
    ++stats_.accepted;
  }
  stats_.items = queue_.size();
  stats_.bytes = bytes_;
  return merged ? PushStatus::kMerged : PushStatus::kAccepted;
}

bool EventBridge::Pop(BridgeEvent* out) {
  std::lock_guard<std::mutex> guard(mu_);
  if (queue_.empty()) {
    return false;
  }
  *out = std::move(queue_.front());
  bytes_ -= out->payload.size();
  queue_.pop_front();
  stats_.items = queue_.size();
  stats_.bytes = bytes_;
  return true;
}

void EventBridge::StopAccepting() {
  std::lock_guard<std::mutex> guard(mu_);
  accepting_ = false;
}

void EventBridge::ReleaseQueued() {
  std::lock_guard<std::mutex> guard(mu_);
  queue_.clear();
  bytes_ = 0;
  stats_.items = 0;
  stats_.bytes = 0;
}

BridgeStats EventBridge::Stats() const {
  std::lock_guard<std::mutex> guard(mu_);
  BridgeStats copy = stats_;
  copy.items = queue_.size();
  copy.bytes = bytes_;
  return copy;
}

std::size_t EventBridge::QueuedBytes() const {
  std::lock_guard<std::mutex> guard(mu_);
  return bytes_;
}

void EventBridge::RecordGapLocked(uint64_t epoch, uint64_t first, uint64_t last) {
  ++stats_.gaps;
  if (gap_callback_) {
    GapInfo gap;
    gap.epoch = epoch;
    gap.first_lost = first;
    gap.last_lost = last;
    gap_callback_(gap);
  }
}

bool EventBridge::EvictMergeableLocked() {
  for (auto it = queue_.begin(); it != queue_.end(); ++it) {
    if (!IsMergeable(it->kind)) {
      continue;
    }
    const uint64_t epoch = it->epoch;
    const uint64_t sequence = it->sequence;
    bytes_ -= it->payload.size();
    queue_.erase(it);
    RecordGapLocked(epoch, sequence, sequence);
    ++stats_.dropped;
    stats_.items = queue_.size();
    stats_.bytes = bytes_;
    return true;
  }
  return false;
}

}  // namespace aquascope::binding