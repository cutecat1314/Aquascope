#ifndef AQUASCOPE_INTERCEPTORS_REPORT_H
#define AQUASCOPE_INTERCEPTORS_REPORT_H

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>

namespace aquascope::interceptors {

struct ReportStats {
  uint64_t enqueued = 0;
  uint64_t sent = 0;
  uint64_t failed = 0;
  uint64_t dropped = 0;
  uint64_t timed_out = 0;
  std::size_t queued = 0;
};

class ReportQueue {
 public:
  using Sender = std::function<bool(const std::string&, uint32_t)>;

  ReportQueue(std::size_t capacity, uint32_t timeout_ms, Sender sender);
  ~ReportQueue();

  bool Enqueue(std::string payload);
  void Stop();
  ReportStats Stats() const;

  static bool IsSelfTarget(const std::string& url, int self_port);

 private:
  void Loop();

  std::size_t capacity_ = 32;
  uint32_t timeout_ms_ = 2000;
  Sender sender_;
  mutable std::mutex mutex_;
  std::condition_variable ready_;
  std::deque<std::string> queue_;
  std::thread worker_;
  bool stopping_ = false;
  ReportStats stats_;
};

}  // namespace aquascope::interceptors

#endif