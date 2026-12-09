#include "network_condition.h"
#include "report.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::interceptors::NetworkCondition;
using aquascope::interceptors::NetworkConditionConfig;
using aquascope::interceptors::NetworkConditionRule;
using aquascope::interceptors::ReportQueue;
using aquascope::interceptors::WeakStatus;

long long ElapsedMs(std::chrono::steady_clock::time_point start) {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now() - start)
      .count();
}

void TestWeakCondition() {
  NetworkCondition condition;
  NetworkConditionConfig config;
  condition.Configure(config);
  auto start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://a.test", 1000, nullptr, nullptr) ==
            WeakStatus::kOk &&
            ElapsedMs(start) < 20,
        "disabled condition is pass-through");

  config.enabled = true;
  config.latency_ms = 30;
  condition.Configure(config);
  start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://a.test", 0, nullptr, nullptr) ==
                WeakStatus::kOk &&
            ElapsedMs(start) >= 25,
        "latency applied");

  config.latency_ms = 0;
  config.bandwidth_kbps = 80;
  condition.Configure(config);
  start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://a.test", 1000, nullptr, nullptr) ==
                WeakStatus::kOk &&
            ElapsedMs(start) >= 50,
        "bandwidth throttles transfer");

  config.bandwidth_kbps = 0;
  config.failure_rate = 1.0;
  condition.Configure(config);
  std::string error;
  Check(condition.Apply("https://a.test", 0, nullptr, &error) ==
                WeakStatus::kInjectedFailure &&
            error == "injected_failure",
        "failure injection");

  config.failure_rate = 0.0;
  config.latency_ms = 1000;
  condition.Configure(config);
  std::atomic<bool> cancel{true};
  start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://a.test", 0, &cancel, &error) ==
                WeakStatus::kCancelled &&
            ElapsedMs(start) < 100,
        "cancel interrupts delay");

  config.latency_ms = 0;
  config.rules = {{"*.slow.test", 20, 0, 0.0}};
  condition.Configure(config);
  start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://api.slow.test", 0, nullptr, nullptr) ==
                WeakStatus::kOk &&
            ElapsedMs(start) >= 15,
        "url rule applies latency");
  start = std::chrono::steady_clock::now();
  Check(condition.Apply("https://fast.test", 0, nullptr, nullptr) ==
                WeakStatus::kOk &&
            ElapsedMs(start) < 10,
        "url rule not matched is unaffected");
}

void TestReportQueue() {
  std::atomic<bool> gate{false};
  ReportQueue queue(
      1, 100, [&gate](const std::string&, uint32_t) {
        while (!gate.load()) {
          std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
        return true;
      });
  Check(queue.Enqueue("a"), "first report enqueued");
  std::this_thread::sleep_for(std::chrono::milliseconds(20));
  const auto enqueue_start = std::chrono::steady_clock::now();
  Check(queue.Enqueue("b"), "second report enqueued");
  Check(ElapsedMs(enqueue_start) < 20, "enqueue does not block on sender");
  Check(!queue.Enqueue("c"), "bounded queue drops overflow");
  gate = true;
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  const auto stats = queue.Stats();
  Check(stats.sent >= 1 && stats.dropped >= 1, "report stats counted");
  queue.Stop();
  Check(queue.Stats().queued == 0, "stop clears queue");

  ReportQueue slow(4, 20, [](const std::string&, uint32_t) {
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    return false;
  });
  slow.Enqueue("x");
  std::this_thread::sleep_for(std::chrono::milliseconds(120));
  const auto slow_stats = slow.Stats();
  Check(slow_stats.failed == 1 && slow_stats.timed_out == 1,
        "sender failure and timeout recorded");
  slow.Stop();

  Check(ReportQueue::IsSelfTarget("http://127.0.0.1:9099/mcp", 9099),
        "self target detected");
  Check(!ReportQueue::IsSelfTarget("https://report.test/x", 9099),
        "external target allowed");
}

}  // namespace

int main() {
  TestWeakCondition();
  TestReportQueue();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d weak/report check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Weak network and report checks passed\n");
  return 0;
}