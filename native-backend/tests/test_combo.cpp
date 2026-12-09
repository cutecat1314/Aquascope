#include "breakpoint.h"
#include "chain.h"
#include "network_condition.h"
#include "report.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::interceptors::BreakpointQueue;
using aquascope::interceptors::ChainResult;
using aquascope::interceptors::Decision;
using aquascope::interceptors::DecisionKind;
using aquascope::interceptors::Exchange;
using aquascope::interceptors::Hook;
using aquascope::interceptors::Interceptor;
using aquascope::interceptors::InterceptorChain;
using aquascope::interceptors::NetworkCondition;
using aquascope::interceptors::NetworkConditionConfig;
using aquascope::interceptors::PauseEntry;
using aquascope::interceptors::PauseKey;
using aquascope::interceptors::PausePhase;
using aquascope::interceptors::PauseStatus;
using aquascope::interceptors::ReportQueue;

class ComboInterceptor : public Interceptor {
 public:
  ComboInterceptor(std::string name, int priority, std::vector<std::string>* calls,
                   bool synthetic = false, bool throws = false)
      : name_(std::move(name)),
        priority_(priority),
        calls_(calls),
        synthetic_(synthetic),
        throws_(throws) {}

  std::string name() const override { return name_; }
  int priority() const override { return priority_; }

  bool Run(Hook hook, Exchange* exchange, std::string* error) override {
    (void)exchange;
    (void)error;
    calls_->push_back(name_ + "@" + aquascope::interceptors::HookName(hook));
    if (throws_) {
      throw std::runtime_error("script_timeout");
    }
    return synthetic_ && hook == Hook::kExecute;
  }

 private:
  std::string name_;
  int priority_ = 0;
  std::vector<std::string>* calls_ = nullptr;
  bool synthetic_ = false;
  bool throws_ = false;
};

class SlowInterceptor : public Interceptor {
 public:
  std::string name() const override { return "slow"; }
  int priority() const override { return 1; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override {
    (void)exchange;
    (void)error;
    if (hook == Hook::kOnRequest) {
      std::this_thread::sleep_for(std::chrono::milliseconds(40));
    }
    return false;
  }
};

void TestCombinedChain() {
  std::vector<std::string> calls;
  InterceptorChain chain;
  chain.Apply(
      {std::make_shared<ComboInterceptor>("hosts", -1000, &calls),
       std::make_shared<ComboInterceptor>("map", 0, &calls),
       std::make_shared<ComboInterceptor>("rewrite", 0, &calls),
       std::make_shared<ComboInterceptor>("breakpoint", 0, &calls),
       std::make_shared<ComboInterceptor>("script", 10, &calls),
       std::make_shared<ComboInterceptor>("block", 1000, &calls),
       std::make_shared<ComboInterceptor>("report", 1000, &calls),
       std::make_shared<ComboInterceptor>("network", 1100, &calls),
       std::make_shared<ComboInterceptor>("synthetic", 2000, &calls, true)},
      1);
  Exchange exchange;
  exchange.upstream_connections = 1;
  Check(chain.Run(Hook::kOnRequest, &exchange) == ChainResult::kContinue,
        "combined onRequest continues");
  const std::vector<std::string> expected = {
      "hosts@onRequest", "map@onRequest",   "rewrite@onRequest",
      "breakpoint@onRequest", "script@onRequest", "block@onRequest",
      "report@onRequest", "network@onRequest",
      "synthetic@onRequest"};
  Check(calls == expected, "legacy priority order frozen in combined chain");

  calls.clear();
  exchange.upstream_connections = 2;
  Check(chain.Run(Hook::kExecute, &exchange) == ChainResult::kShortCircuit,
        "synthetic execute short circuits");
  Check(exchange.upstream_connections == 0, "short circuit avoids upstream");
  Check(calls.back() == "synthetic@execute", "order stops at synthetic");
}

void TestExceptionIsolationInCombo() {
  std::vector<std::string> calls;
  InterceptorChain chain;
  chain.Apply({std::make_shared<ComboInterceptor>("script", 10, &calls, false, true),
               std::make_shared<ComboInterceptor>("report", 20, &calls)},
              1);
  Exchange exchange;
  Check(chain.Run(Hook::kOnRequest, &exchange) == ChainResult::kContinue,
        "script exception does not stop forwarding");
  Check(exchange.error.find("script") != std::string::npos,
        "script error isolated");
  Check(calls.size() == 2, "later interceptor still ran");
}

void TestBreakpointCombined() {
  BreakpointQueue queue;
  const PauseKey key = [] {
    PauseKey value;
    value.request_id = 42;
    value.phase = PausePhase::kRequest;
    value.epoch = 2;
    value.pause_id = 3;
    return value;
  }();
  PauseEntry entry;
  entry.key = key;
  entry.request_head = "GET / HTTP/1.1\r\n\r\n";
  Check(queue.Pause(entry) == PauseStatus::kOk, "combo breakpoint paused");
  Decision decision;
  decision.kind = DecisionKind::kResume;
  Check(queue.Decide(key, decision, nullptr) == PauseStatus::kOk,
        "combo breakpoint resumed");
  Decision out;
  Check(queue.Wait(key, 100, &out) == PauseStatus::kOk &&
            out.kind == DecisionKind::kResume,
        "combo resume delivered");
}

void TestVersionSwitchInFlight() {
  InterceptorChain chain;
  chain.Apply({std::make_shared<SlowInterceptor>()}, 1);
  uint64_t observed = 0;
  std::thread thread([&chain, &observed] {
    Exchange exchange;
    chain.Run(Hook::kOnRequest, &exchange);
    observed = exchange.applied_version;
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(5));
  chain.Apply({}, 2);
  thread.join();
  Check(observed == 1, "combined in-flight keeps entry version");
  Check(chain.AppliedVersion() == 2, "combined new version applied");
}

void TestWeakAndReportCombined() {
  NetworkConditionConfig config;
  config.enabled = true;
  config.rules = {{"*.slow.test", 20, 0, 0.0}};
  NetworkCondition condition;
  condition.Configure(config);
  const auto start = std::chrono::steady_clock::now();
  const auto status =
      condition.Apply("https://api.slow.test", 1000, nullptr, nullptr);
  const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - start)
                           .count();
  Check(status == aquascope::interceptors::WeakStatus::kOk && elapsed >= 15,
        "weak latency in combined path");

  std::atomic<int> sent{0};
  ReportQueue report(8, 100, [&sent](const std::string&, uint32_t) {
    sent.fetch_add(1);
    return true;
  });
  Check(report.Enqueue("combo"), "report enqueued in combined path");
  std::this_thread::sleep_for(std::chrono::milliseconds(30));
  Check(sent.load() == 1, "report delivered asynchronously");
  report.Stop();
}

}  // namespace

int main() {
  TestCombinedChain();
  TestExceptionIsolationInCombo();
  TestBreakpointCombined();
  TestVersionSwitchInFlight();
  TestWeakAndReportCombined();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d combo check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Combined chain checks passed\n");
  return 0;
}