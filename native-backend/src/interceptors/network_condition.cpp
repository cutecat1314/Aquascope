#include "network_condition.h"

#include "../common/match.h"

#include <chrono>
#include <functional>
#include <mutex>
#include <thread>

#ifdef _WIN32
#include <windows.h>
#endif

namespace aquascope::interceptors {
namespace {

bool Cancelled(const std::atomic<bool>* cancel) {
  return cancel != nullptr && cancel->load();
}

void EnsureTimerPrecision() {
#ifdef _WIN32
  static std::once_flag once;
  std::call_once(once, [] {
    using TimeBeginPeriodFn = UINT(WINAPI*)(UINT);
    HMODULE module = LoadLibraryA("winmm.dll");
    if (module != nullptr) {
      auto function = reinterpret_cast<TimeBeginPeriodFn>(
          GetProcAddress(module, "timeBeginPeriod"));
      if (function != nullptr) {
        function(1);
      }
    }
  });
#endif
}

bool WaitWithCancel(int milliseconds, const std::atomic<bool>* cancel) {
  EnsureTimerPrecision();
  int remaining = milliseconds;
  while (remaining > 0) {
    if (Cancelled(cancel)) {
      return false;
    }
    const int slice = remaining > 10 ? 10 : remaining;
    std::this_thread::sleep_for(std::chrono::milliseconds(slice));
    remaining -= slice;
  }
  return !Cancelled(cancel);
}

}  // namespace

void NetworkCondition::Configure(NetworkConditionConfig config) {
  config_ = std::move(config);
}

NetworkConditionConfig NetworkCondition::Config() const { return config_; }

const NetworkConditionRule* NetworkCondition::MatchRule(
    const std::string& url) const {
  for (const NetworkConditionRule& rule : config_.rules) {
    if (common::MatchUrl(rule.url_pattern, url).matched) {
      return &rule;
    }
  }
  return nullptr;
}

WeakStatus NetworkCondition::Apply(const std::string& url, std::size_t bytes,
                                   const std::atomic<bool>* cancel,
                                   std::string* error) const {
  if (!config_.enabled) {
    return WeakStatus::kOk;
  }
  int latency = config_.latency_ms;
  int bandwidth = config_.bandwidth_kbps;
  double failure = config_.failure_rate;
  const NetworkConditionRule* rule = MatchRule(url);
  if (rule != nullptr) {
    latency = rule->latency_ms;
    bandwidth = rule->bandwidth_kbps;
    failure = rule->failure_rate;
  }
  if (failure >= 1.0) {
    if (error != nullptr) {
      *error = "injected_failure";
    }
    return WeakStatus::kInjectedFailure;
  }
  if (failure > 0.0) {
    const std::size_t hash = std::hash<std::string>{}(url);
    if (static_cast<double>(hash % 1000) < failure * 1000.0) {
      if (error != nullptr) {
        *error = "injected_failure";
      }
      return WeakStatus::kInjectedFailure;
    }
  }
  if (latency > 0 && !WaitWithCancel(latency, cancel)) {
    if (error != nullptr) {
      *error = "weak_cancelled";
    }
    return WeakStatus::kCancelled;
  }
  if (bandwidth > 0 && bytes > 0) {
    const int transfer_ms =
        static_cast<int>((bytes * 8 * 1000) / (static_cast<std::size_t>(bandwidth) * 1000));
    if (transfer_ms > 0 && !WaitWithCancel(transfer_ms, cancel)) {
      if (error != nullptr) {
        *error = "weak_cancelled";
      }
      return WeakStatus::kCancelled;
    }
  }
  return WeakStatus::kOk;
}

const char* WeakStatusString(WeakStatus status) {
  switch (status) {
    case WeakStatus::kOk:
      return "ok";
    case WeakStatus::kCancelled:
      return "cancelled";
    case WeakStatus::kInjectedFailure:
      return "injected_failure";
    case WeakStatus::kInvalid:
      return "invalid";
    default:
      return "unknown";
  }
}

}  // namespace aquascope::interceptors