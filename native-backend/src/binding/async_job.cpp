#include "async_job.h"

#include <chrono>
#include <utility>

namespace aquascope::binding {
namespace {

uint64_t NowMillis() {
  return static_cast<uint64_t>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::steady_clock::now().time_since_epoch())
          .count());
}

}  // namespace

JobRunner::JobRunner() { worker_ = std::thread([this] { Loop(); }); }

JobRunner::~JobRunner() { Join(); }

uint64_t JobRunner::Submit(std::string input, Work work, uint64_t deadline_ms) {
  uint64_t id = 0;
  {
    std::lock_guard<std::mutex> guard(mu_);
    if (stopping_) {
      return 0;
    }
    id = next_id_++;
    Job job;
    job.id = id;
    job.input = std::move(input);
    job.work = std::move(work);
    job.deadline_ms = deadline_ms;
    job.control = std::make_shared<JobControl>();
    controls_[id] = job.control;
    states_[id] = JobSnapshot{id, JobState::kPending, 0};
    queue_.push_back(std::move(job));
  }
  cv_.notify_one();
  return id;
}

bool JobRunner::Cancel(uint64_t id) {
  std::lock_guard<std::mutex> guard(mu_);
  auto state_it = states_.find(id);
  if (state_it == states_.end()) {
    return false;
  }
  auto control_it = controls_.find(id);
  if (control_it != controls_.end()) {
    control_it->second->Cancel();
  }
  for (auto& job : queue_) {
    if (job.id == id) {
      state_it->second.state = JobState::kCancelled;
      return true;
    }
  }
  if (state_it->second.state == JobState::kRunning) {
    return false;
  }
  return false;
}

JobSnapshot JobRunner::Status(uint64_t id) const {
  std::lock_guard<std::mutex> guard(mu_);
  auto it = states_.find(id);
  if (it == states_.end()) {
    return JobSnapshot{};
  }
  return it->second;
}

std::size_t JobRunner::CancelAll() {
  std::lock_guard<std::mutex> guard(mu_);
  std::size_t cancelled = 0;
  for (auto& entry : controls_) {
    auto state_it = states_.find(entry.first);
    if (state_it == states_.end()) {
      continue;
    }
    if (state_it->second.state == JobState::kPending ||
        state_it->second.state == JobState::kRunning) {
      entry.second->Cancel();
      ++cancelled;
    }
  }
  for (auto& job : queue_) {
    states_[job.id].state = JobState::kCancelled;
  }
  return cancelled;
}

void JobRunner::Join() {
  {
    std::lock_guard<std::mutex> guard(mu_);
    if (stopping_ && !worker_.joinable()) {
      return;
    }
    stopping_ = true;

  }
  cv_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
}

void JobRunner::Loop() {
  std::unique_lock<std::mutex> lock(mu_);
  while (true) {
    cv_.wait(lock, [this] { return stopping_ || !queue_.empty(); });
    if (queue_.empty()) {
      if (stopping_) {
        return;
      }
      continue;
    }
    Job job = std::move(queue_.front());
    queue_.pop_front();
    auto& state = states_[job.id];
    if (state.state == JobState::kCancelled) {
      if (job.control->cancelled()) {
        continue;
      }
    }
    state.state = JobState::kRunning;
    lock.unlock();

    const uint64_t started = NowMillis();
    int32_t code = 0;
    try {
      code = job.work(job.input, *job.control);
    } catch (...) {
      code = -1;
    }
    const uint64_t finished = NowMillis();

    lock.lock();
    const bool cancelled = job.control->cancelled();
    const bool timed_out =
        job.deadline_ms != 0 && finished - started > job.deadline_ms;
    auto& final_state = states_[job.id];
    if (cancelled) {
      final_state.state = JobState::kCancelled;
      final_state.code = 0;
    } else if (timed_out) {
      final_state.state = JobState::kTimedOut;
      final_state.code = -6;
    } else if (code != 0) {
      final_state.state = JobState::kFailed;
      final_state.code = code;
    } else {
      final_state.state = JobState::kDone;
      final_state.code = 0;
    }
  }
}

}  // namespace aquascope::binding