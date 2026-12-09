#include "environment_lifetime.h"

#include <cstring>
#include <string>
#include <utility>

namespace aquascope::binding {

Environment::Environment(BridgeLimits limits,
                         EventBridge::GapCallback gap_callback)
    : bridge_(limits, std::move(gap_callback)) {}

Environment::~Environment() { Close(); }

bool Environment::Submit(const uint8_t* ptr, std::size_t len,
                         uint64_t deadline_ms, JobRunner::Work work,
                         uint64_t* job_id) {
  if (job_id != nullptr) {
    *job_id = 0;
  }
  {
    std::lock_guard<std::mutex> guard(close_mu_);
    if (close_state_ != 0) {
      return false;
    }
  }
  if (ptr == nullptr && len != 0) {
    return false;
  }
  std::string input;
  if (len != 0) {
    input.assign(reinterpret_cast<const char*>(ptr), len);
  }
  const uint64_t id = jobs_.Submit(std::move(input), std::move(work), deadline_ms);
  if (id == 0) {
    return false;
  }
  if (job_id != nullptr) {
    *job_id = id;
  }
  return true;
}

PushStatus Environment::Publish(BridgeEvent event) {
  if (IsClosed()) {
    return PushStatus::kClosed;
  }
  return bridge_.Push(std::move(event));
}

bool Environment::IsClosed() const {
  std::lock_guard<std::mutex> guard(close_mu_);
  return close_state_ != 0;
}

CloseReport Environment::Close() {
  std::unique_lock<std::mutex> lock(close_mu_);
  if (close_state_ == 2) {
    CloseReport report = last_report_;
    report.performed = false;
    report.already_closed = true;
    return report;
  }
  if (close_state_ == 1) {
    close_cv_.wait(lock, [this] { return close_state_ == 2; });
    CloseReport report = last_report_;
    report.performed = false;
    report.already_closed = true;
    return report;
  }
  close_state_ = 1;
  lock.unlock();

  CloseReport report;
  report.performed = true;

  bridge_.StopAccepting();
  report.cancelled_jobs = jobs_.CancelAll();
  report.released_bytes = bridge_.QueuedBytes();
  report.released_events = bridge_.Stats().items;
  bridge_.ReleaseQueued();
  jobs_.Join();

  lock.lock();
  last_report_ = report;
  close_state_ = 2;
  close_cv_.notify_all();
  return report;
}

JobSnapshot Environment::Job(uint64_t id) const { return jobs_.Status(id); }

BridgeStats Environment::Stats() const { return bridge_.Stats(); }

}  // namespace aquascope::binding