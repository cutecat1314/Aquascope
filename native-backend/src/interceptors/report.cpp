#include "report.h"

#include <cctype>
#include <chrono>

namespace aquascope::interceptors {

ReportQueue::ReportQueue(std::size_t capacity, uint32_t timeout_ms,
                         Sender sender)
    : capacity_(capacity), timeout_ms_(timeout_ms), sender_(std::move(sender)) {
  worker_ = std::thread([this] { Loop(); });
}

ReportQueue::~ReportQueue() { Stop(); }

bool ReportQueue::Enqueue(std::string payload) {
  std::lock_guard<std::mutex> guard(mutex_);
  if (stopping_) {
    ++stats_.dropped;
    return false;
  }
  if (queue_.size() >= capacity_) {
    ++stats_.dropped;
    return false;
  }
  queue_.push_back(std::move(payload));
  ++stats_.enqueued;
  ready_.notify_one();
  return true;
}

void ReportQueue::Loop() {
  std::unique_lock<std::mutex> lock(mutex_);
  while (true) {
    ready_.wait(lock, [this] { return stopping_ || !queue_.empty(); });
    if (queue_.empty()) {
      if (stopping_) {
        return;
      }
      continue;
    }
    std::string payload = std::move(queue_.front());
    queue_.pop_front();
    lock.unlock();
    const auto started = std::chrono::steady_clock::now();
    bool ok = false;
    if (sender_) {
      ok = sender_(payload, timeout_ms_);
    }
    const auto elapsed = std::chrono::steady_clock::now() - started;
    lock.lock();
    if (ok) {
      ++stats_.sent;
    } else {
      ++stats_.failed;
      if (std::chrono::duration_cast<std::chrono::milliseconds>(elapsed)
              .count() >= static_cast<long long>(timeout_ms_)) {
        ++stats_.timed_out;
      }
    }
  }
}

void ReportQueue::Stop() {
  {
    std::lock_guard<std::mutex> guard(mutex_);
    if (stopping_ && !worker_.joinable()) {
      return;
    }
    stopping_ = true;
  }
  ready_.notify_all();
  if (worker_.joinable()) {
    worker_.join();
  }
  std::lock_guard<std::mutex> guard(mutex_);
  stats_.dropped += queue_.size();
  queue_.clear();
}

ReportStats ReportQueue::Stats() const {
  std::lock_guard<std::mutex> guard(mutex_);
  ReportStats stats = stats_;
  stats.queued = queue_.size();
  return stats;
}

bool ReportQueue::IsSelfTarget(const std::string& url, int self_port) {
  if (url.empty() || self_port <= 0) {
    return false;
  }
  const std::string scheme_end = "://";
  std::size_t start = url.find(scheme_end);
  start = start == std::string::npos ? 0 : start + scheme_end.size();
  const std::size_t path_start = url.find('/', start);
  std::string authority =
      url.substr(start, path_start == std::string::npos ? std::string::npos
                                                        : path_start - start);
  const std::size_t at = authority.find('@');
  if (at != std::string::npos) {
    authority = authority.substr(at + 1);
  }
  const std::size_t colon = authority.rfind(':');
  std::string host = authority;
  int port = 0;
  if (colon != std::string::npos) {
    host = authority.substr(0, colon);
    try {
      port = std::stoi(authority.substr(colon + 1));
    } catch (...) {
      return false;
    }
  }
  for (char& ch : host) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return port == self_port &&
         (host == "127.0.0.1" || host == "localhost" || host == "::1");
}

}  // namespace aquascope::interceptors