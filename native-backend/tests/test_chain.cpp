#include "chain.h"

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

using aquascope::interceptors::ChainResult;
using aquascope::interceptors::Exchange;
using aquascope::interceptors::Hook;
using aquascope::interceptors::Interceptor;
using aquascope::interceptors::InterceptorChain;

class MarkerInterceptor : public Interceptor {
 public:
  MarkerInterceptor(std::string name, int priority, std::vector<std::string>* calls,
                    bool short_circuit = false, bool throw_error = false)
      : name_(std::move(name)),
        priority_(priority),
        calls_(calls),
        short_circuit_(short_circuit),
        throw_error_(throw_error) {}

  std::string name() const override { return name_; }
  int priority() const override { return priority_; }

  bool Run(Hook hook, Exchange* exchange, std::string* error) override {
    (void)exchange;
    (void)error;
    calls_->push_back(name_ + "@" + aquascope::interceptors::HookName(hook));
    if (throw_error_) {
      throw std::runtime_error("boom");
    }
    return short_circuit_;
  }

 private:
  std::string name_;
  int priority_ = 0;
  std::vector<std::string>* calls_ = nullptr;
  bool short_circuit_ = false;
  bool throw_error_ = false;
};

class SleepInterceptor : public Interceptor {
 public:
  std::string name() const override { return "sleep"; }
  int priority() const override { return 0; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override {
    (void)exchange;
    (void)error;
    if (hook == Hook::kOnRequest) {
      std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    return false;
  }
};

void TestExplicitOrder() {
  std::vector<std::string> calls;
  InterceptorChain chain;
  chain.Add(std::make_shared<MarkerInterceptor>("c", 10, &calls));
  chain.Add(std::make_shared<MarkerInterceptor>("a", 0, &calls));
  chain.Add(std::make_shared<MarkerInterceptor>("b", 5, &calls));
  chain.Add(std::make_shared<MarkerInterceptor>("b2", 5, &calls));
  chain.Apply({std::make_shared<MarkerInterceptor>("c", 10, &calls),
               std::make_shared<MarkerInterceptor>("a", 0, &calls),
               std::make_shared<MarkerInterceptor>("b", 5, &calls),
               std::make_shared<MarkerInterceptor>("b2", 5, &calls)},
              3);
  Exchange exchange;
  chain.Run(Hook::kOnRequest, &exchange);
  const std::vector<std::string> expected = {"a@onRequest", "b@onRequest",
                                             "b2@onRequest", "c@onRequest"};
  Check(calls == expected, "priority then registration order");
  Check(exchange.applied_version == 3, "run records applied version");
}

void TestShortCircuit() {
  std::vector<std::string> calls;
  InterceptorChain chain;
  Exchange exchange;
  chain.Apply({std::make_shared<MarkerInterceptor>("first", 0, &calls),
               std::make_shared<MarkerInterceptor>("synthetic", 1, &calls, true),
               std::make_shared<MarkerInterceptor>("after", 2, &calls)},
              1);
  exchange.upstream_connections = 3;
  const ChainResult result = chain.Run(Hook::kExecute, &exchange);
  Check(result == ChainResult::kShortCircuit, "execute short circuits");
  Check(exchange.upstream_connections == 0, "short circuit avoids upstream");
  Check(calls.size() == 2 && calls[1] == "synthetic@execute",
        "interceptors after synthetic response are skipped");
  Check(exchange.trace.size() == 2, "trace stops at short circuit");
}

void TestExceptionIsolation() {
  std::vector<std::string> calls;
  InterceptorChain chain;
  chain.Apply({std::make_shared<MarkerInterceptor>("bad", 0, &calls, false, true),
               std::make_shared<MarkerInterceptor>("good", 1, &calls)},
              1);
  Exchange exchange;
  const ChainResult result = chain.Run(Hook::kOnResponse, &exchange);
  Check(result == ChainResult::kContinue, "exception keeps chain going");
  Check(exchange.error.find("interceptor_error:bad") != std::string::npos,
        "interceptor error recorded");
  Check(calls.size() == 2 && calls[1] == "good@onResponse",
        "later interceptor still runs");
}

void TestInFlightSnapshot() {
  InterceptorChain chain;
  chain.Apply({std::make_shared<SleepInterceptor>()}, 1);
  uint64_t observed = 0;
  std::thread thread([&chain, &observed] {
    Exchange exchange;
    chain.Run(Hook::kOnRequest, &exchange);
    observed = exchange.applied_version;
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(10));
  chain.Apply({}, 2);
  thread.join();
  Check(observed == 1, "in-flight request keeps entry snapshot version");
  Check(chain.AppliedVersion() == 2, "new snapshot version applied");
}

}  // namespace

int main() {
  TestExplicitOrder();
  TestShortCircuit();
  TestExceptionIsolation();
  TestInFlightSnapshot();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d chain check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Interceptor chain checks passed\n");
  return 0;
}