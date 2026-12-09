#ifndef AQUASCOPE_INTERCEPTORS_NETWORK_CONDITION_H
#define AQUASCOPE_INTERCEPTORS_NETWORK_CONDITION_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::interceptors {

struct NetworkConditionRule {
  std::string url_pattern;
  int latency_ms = 0;
  int bandwidth_kbps = 0;
  double failure_rate = 0.0;
};

struct NetworkConditionConfig {
  bool enabled = false;
  int latency_ms = 0;
  int bandwidth_kbps = 0;
  double failure_rate = 0.0;
  std::vector<NetworkConditionRule> rules;
};

enum class WeakStatus {
  kOk = 0,
  kCancelled = 1,
  kInjectedFailure = 2,
  kInvalid = 3,
};

class NetworkCondition {
 public:
  void Configure(NetworkConditionConfig config);
  NetworkConditionConfig Config() const;

  WeakStatus Apply(const std::string& url, std::size_t bytes,
                   const std::atomic<bool>* cancel, std::string* error) const;

 private:
  const NetworkConditionRule* MatchRule(const std::string& url) const;

  NetworkConditionConfig config_;
};

const char* WeakStatusString(WeakStatus status);

}  // namespace aquascope::interceptors

#endif