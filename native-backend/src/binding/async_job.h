#ifndef AQUASCOPE_BINDING_ASYNC_JOB_H
#define AQUASCOPE_BINDING_ASYNC_JOB_H

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>

namespace aquascope::binding {

enum class JobState : int32_t {
  kPending = 0,
  kRunning = 1,
  kDone = 2,
  kCancelled = 3,
  kFailed = 4,
  kTimedOut = 5,
};

struct JobSnapshot {
  uint64_t id = 0;
  JobState state = JobState::kPending;
  int32_t code = 0;
};

class JobControl {
 public:
  void Cancel() { cancelled_.store(true, std::memory_order_release); }
  bool cancelled() const { return cancelled_.load(std::memory_order_acquire); }

 private:
  std::atomic<bool> cancelled_{false};
};

class JobRunner {
 public:
  using Work = std::function<int32_t(const std::string& input,
                                     const JobControl& control)>;

  JobRunner();
  ~JobRunner();

  JobRunner(const JobRunner&) = delete;
  JobRunner& operator=(const JobRunner&) = delete;

  uint64_t Submit(std::string input, Work work, uint64_t deadline_ms);
  bool Cancel(uint64_t id);
  JobSnapshot Status(uint64_t id) const;
  std::size_t CancelAll();
  void Join();

 private:
  struct Job {
    uint64_t id = 0;
    std::string input;
    Work work;
    uint64_t deadline_ms = 0;
    std::shared_ptr<JobControl> control;
  };

  void Loop();

  mutable std::mutex mu_;
  std::condition_variable cv_;
  std::deque<Job> queue_;
  std::unordered_map<uint64_t, JobSnapshot> states_;
  std::unordered_map<uint64_t, std::shared_ptr<JobControl>> controls_;
  std::thread worker_;
  bool stopping_ = false;
  uint64_t next_id_ = 1;
};

}  // namespace aquascope::binding

#endif