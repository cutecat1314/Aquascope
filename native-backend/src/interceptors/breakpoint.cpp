#include "breakpoint.h"

#include <chrono>
#include <filesystem>
#include <system_error>

namespace aquascope::interceptors {
namespace {

int64_t NowMillis() {
  return static_cast<int64_t>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());
}

PauseStatus Fail(PauseStatus status, const char* error, std::string* out) {
  if (out != nullptr) {
    *out = error;
  }
  return status;
}

}  // namespace

std::string PauseKey::Serialize() const {
  return std::to_string(request_id) + ":" + std::to_string(static_cast<uint32_t>(phase)) +
         ":" + std::to_string(epoch) + ":" + std::to_string(pause_id);
}

BreakpointQueue::BreakpointQueue(std::size_t max_items, std::size_t max_bytes,
                                 uint32_t wait_budget_ms)
    : max_items_(max_items),
      max_bytes_(max_bytes),
      wait_budget_ms_(wait_budget_ms) {}

void BreakpointQueue::SetEnabled(bool enabled) {
  std::lock_guard<std::mutex> guard(mutex_);
  enabled_ = enabled;
}

bool BreakpointQueue::enabled() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return enabled_;
}

PauseStatus BreakpointQueue::Pause(PauseEntry entry) {
  std::lock_guard<std::mutex> guard(mutex_);
  if (stopped_) {
    return PauseStatus::kStopped;
  }
  if (!enabled_) {
    return PauseStatus::kDisabled;
  }
  const std::string key = entry.key.Serialize();
  if (entries_.count(key) != 0) {
    return PauseStatus::kAlreadyDecided;
  }
  const std::size_t size = entry.request_head.size() + entry.response_head.size() +
                           entry.original_body.size();
  if (entries_.size() >= max_items_ || bytes_ + size > max_bytes_) {
    return PauseStatus::kQueueFull;
  }
  if (entry.deadline_ms == 0) {
    entry.deadline_ms = NowMillis() + wait_budget_ms_;
  }
  bytes_ += size;
  Stored stored;
  stored.entry = std::move(entry);
  entries_[key] = std::move(stored);
  return PauseStatus::kOk;
}

bool ValidateDecision(const Decision& decision, PauseEntry* entry,
                      std::string* error) {
  std::string local_error;
  if (error == nullptr) {
    error = &local_error;
  }
  if (!decision.method.empty()) {
    for (const char ch : decision.method) {
      if (ch == ' ' || ch == '\r' || ch == '\n') {
        *error = "invalid_edit:method";
        return false;
      }
    }
  }
  if (decision.kind == DecisionKind::kResume) {
    if (decision.status != 0 && (decision.status < 100 || decision.status > 599)) {
      *error = "invalid_edit:status";
      return false;
    }
    for (const auto& header : decision.headers) {
      if (header.name.empty() || header.name.find(' ') != std::string::npos ||
          header.value.find('\r') != std::string::npos ||
          header.value.find('\n') != std::string::npos) {
        *error = "invalid_edit:header";
        return false;
      }
    }
    if (decision.body.kind == BodyEditKind::kFileRef) {
      std::error_code fs_error;
      if (decision.body.value.empty() ||
          !std::filesystem::exists(decision.body.value, fs_error)) {
        *error = "invalid_edit:file_ref";
        return false;
      }
    }
    if (decision.body.kind == BodyEditKind::kBase64) {
      if (decision.body.value.find_first_not_of(
              "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=") !=
          std::string::npos) {
        *error = "invalid_edit:base64";
        return false;
      }
    }
  }
  if (decision.preserve_original_body && entry != nullptr &&
      entry->content_encoding.empty()) {
    *error = "invalid_edit:no_original_encoding";
    return false;
  }
  return true;
}

PauseStatus BreakpointQueue::Decide(const PauseKey& key, Decision decision,
                                    std::string* error) {
  std::string local_error;
  if (error == nullptr) {
    error = &local_error;
  }
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = entries_.find(key.Serialize());
  if (it == entries_.end()) {
    return Fail(PauseStatus::kNotFound, "pause_not_found", error);
  }
  Stored& stored = it->second;
  if (stored.expired || NowMillis() > stored.entry.deadline_ms) {
    stored.expired = true;
    stored.decided = true;
    stored.decision.kind = DecisionKind::kTimeout;
    ready_.notify_all();
    return Fail(PauseStatus::kExpired, "pause_expired", error);
  }
  if (stored.decided) {
    return Fail(PauseStatus::kAlreadyDecided, "pause_already_decided", error);
  }
  if (!ValidateDecision(decision, &stored.entry, error)) {
    return PauseStatus::kInvalidEdit;
  }
  stored.decision = std::move(decision);
  stored.decided = true;
  ready_.notify_all();
  return PauseStatus::kOk;
}

PauseStatus BreakpointQueue::Wait(const PauseKey& key, uint32_t timeout_ms,
                                  Decision* out) {
  std::unique_lock<std::mutex> lock(mutex_);
  auto it = entries_.find(key.Serialize());
  if (it == entries_.end()) {
    return PauseStatus::kNotFound;
  }
  const auto deadline = std::chrono::steady_clock::now() +
                        std::chrono::milliseconds(timeout_ms);
  ready_.wait_until(lock, deadline, [this, &key] {
    auto current = entries_.find(key.Serialize());
    return stopped_ || current == entries_.end() || current->second.decided ||
           current->second.expired;
  });
  auto current = entries_.find(key.Serialize());
  if (current == entries_.end()) {
    return PauseStatus::kStopped;
  }
  Stored& stored = current->second;
  if (stopped_ && !stored.decided) {
    return PauseStatus::kStopped;
  }
  if (!stored.decided && !stored.expired &&
      std::chrono::steady_clock::now() >= deadline) {
    stored.expired = true;
    stored.decided = true;
    stored.decision.kind = DecisionKind::kTimeout;
    if (out != nullptr) {
      *out = stored.decision;
    }
    return PauseStatus::kExpired;
  }
  if (out != nullptr) {
    *out = stored.decision;
  }
  return PauseStatus::kOk;
}

PauseStatus BreakpointQueue::Inspect(const PauseKey& key, PauseEntry* out) const {
  std::lock_guard<std::mutex> guard(mutex_);
  auto it = entries_.find(key.Serialize());
  if (it == entries_.end()) {
    return PauseStatus::kNotFound;
  }
  if (out != nullptr) {
    *out = it->second.entry;
  }
  return PauseStatus::kOk;
}

void BreakpointQueue::StopCapture() {
  std::lock_guard<std::mutex> guard(mutex_);
  stopped_ = true;
  entries_.clear();
  bytes_ = 0;
  ready_.notify_all();
}

void BreakpointQueue::Restart() {
  std::lock_guard<std::mutex> guard(mutex_);
  stopped_ = false;
}

void BreakpointQueue::Release(const PauseKey& key) {
  std::lock_guard<std::mutex> guard(mutex_);
  auto found = entries_.find(key.Serialize());
  if (found == entries_.end()) return;
  const auto& e = found->second.entry;
  bytes_ -= e.request_head.size() + e.response_head.size() + e.original_body.size();
  entries_.erase(found);
  ready_.notify_all();
}

std::vector<PauseEntry> BreakpointQueue::Pending() const {
  std::lock_guard<std::mutex> guard(mutex_);
  std::vector<PauseEntry> out;
  for (const auto& pair : entries_) {
    if (!pair.second.decided && !pair.second.expired) out.push_back(pair.second.entry);
  }
  return out;
}

std::size_t BreakpointQueue::Count() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return entries_.size();
}

std::size_t BreakpointQueue::Bytes() const {
  std::lock_guard<std::mutex> guard(mutex_);
  return bytes_;
}

const char* PauseStatusString(PauseStatus status) {
  switch (status) {
    case PauseStatus::kOk:
      return "ok";
    case PauseStatus::kDisabled:
      return "disabled";
    case PauseStatus::kQueueFull:
      return "queue_full";
    case PauseStatus::kNotFound:
      return "pause_not_found";
    case PauseStatus::kAlreadyDecided:
      return "pause_already_decided";
    case PauseStatus::kExpired:
      return "pause_expired";
    case PauseStatus::kInvalidEdit:
      return "invalid_edit";
    case PauseStatus::kStopped:
      return "stopped";
    default:
      return "unknown";
  }
}

}  // namespace aquascope::interceptors
