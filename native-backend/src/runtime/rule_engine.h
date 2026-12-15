#ifndef AQUASCOPE_RUNTIME_RULE_ENGINE_H
#define AQUASCOPE_RUNTIME_RULE_ENGINE_H
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#include "../interceptors/breakpoint.h"
#include "../interceptors/chain.h"
#include "../script/host.h"
#include "../storage/json_value.h"
namespace aquascope::runtime {
class RuleEngine {
 public:
  RuleEngine(std::string support_root, interceptors::InterceptorChain* chain);
  bool Apply(const json::Value& documents, uint64_t version,
             std::string* error);
  interceptors::BreakpointQueue& pauses() { return pauses_; }
  void SetFetch(script::FetchHandler fetch) { fetch_ = std::move(fetch); }
  void SetRequestFetch(script::RequestFetchHandler fetch) {
    request_fetch_ = std::move(fetch);
  }
  void SetReport(std::function<void(const std::string&)> report) {
    report_ = std::move(report);
  }
  // Union of the enabled Surge plugins' `[MITM]` hostnames for the last applied
  // snapshot. Returned by value: the rule writer can replace it while an MCP
  // reader asks for the effective list.
  std::vector<std::string> SurgeMitmHostnames() const;

 private:
  script::FetchHandler fetch_;
  script::RequestFetchHandler request_fetch_;
  std::string root_;
  interceptors::InterceptorChain* chain_;
  interceptors::BreakpointQueue pauses_{200, 64u * 1024u * 1024u, 60000};
  std::function<void(const std::string&)> report_;
  mutable std::mutex mitm_mutex_;
  std::vector<std::string> surge_mitm_hostnames_;
};
}  // namespace aquascope::runtime
#endif
