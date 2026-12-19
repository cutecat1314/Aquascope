#ifndef AQUASCOPE_SCRIPT_HOST_H
#define AQUASCOPE_SCRIPT_HOST_H

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace aquascope::script {

using CancelCheck = std::function<bool()>;

// Outbound policy for a rule-script fetch (`fetch` / `$httpClient`). Rule
// scripts are shared artifacts: they may only reach https URLs that carry no
// credentials. Returns a stable error token, or nullptr when the URL passes.
// Kept here (not inline in the runtime wiring) so the gate can assert the
// refusal table directly instead of inferring it from a network failure.
inline const char* RuleFetchUrlError(const std::string& url) {
  if (url.empty() || url.size() > 2048) return "insufficient_fetch_target";
  if (url.find_first_of("\r\n") != std::string::npos) return "invalid_fetch_url";
  if (url.rfind("https://", 0) != 0) return "insecure_fetch_scheme";
  const std::size_t start = url.find("://") + 3;
  const std::size_t stop = url.find_first_of("/?#", start);
  const std::string authority =
      url.substr(start, stop == std::string::npos ? std::string::npos
                                                  : stop - start);
  if (authority.empty() || authority.find('@') != std::string::npos)
    return "invalid_fetch_url";
  return nullptr;
}


struct FetchResponse {
  int status_code = 0;
  std::map<std::string, std::string> headers;
  std::string body;
};

using FetchHandler = std::function<FetchResponse(
    const std::string& url, const CancelCheck& cancelled,
    uint32_t remaining_ms, std::string* error)>;

struct FetchRequest {
  std::string method = "GET";
  std::string url;
  std::vector<std::pair<std::string, std::string>> headers;
  std::string body;
};

using RequestFetchHandler = std::function<FetchResponse(
    const FetchRequest& request, const CancelCheck& cancelled,
    uint32_t remaining_ms, std::string* error)>;

// Composes the rule-script outbound policy with a real transport handler. The
// guarded handler is what the runtime installs, so a refused URL never reaches
// the network layer and the caller sees a stable token instead.
inline FetchHandler GuardedRuleFetch(FetchHandler inner) {
  if (!inner) return nullptr;
  return [inner = std::move(inner)](const std::string& url,
                                    const CancelCheck& cancelled,
                                    uint32_t remaining_ms,
                                    std::string* error) {
    if (const char* refusal = RuleFetchUrlError(url)) {
      if (error != nullptr) *error = refusal;
      return FetchResponse{};
    }
    return inner(url, cancelled, remaining_ms, error);
  };
}

inline RequestFetchHandler GuardedRuleRequestFetch(RequestFetchHandler inner) {
  if (!inner) return nullptr;
  return [inner = std::move(inner)](const FetchRequest& request,
                                    const CancelCheck& cancelled,
                                    uint32_t remaining_ms,
                                    std::string* error) {
    if (const char* refusal = RuleFetchUrlError(request.url)) {
      if (error != nullptr) *error = refusal;
      return FetchResponse{};
    }
    return inner(request, cancelled, remaining_ms, error);
  };
}

struct ScriptLimits {
  uint32_t timeout_ms = 2000;
  std::size_t memory_limit = 64u * 1024u * 1024u;
  std::size_t max_pending_jobs = 10000;
};

struct ScriptResult {
  bool ok = false;
  bool timed_out = false;
  bool cancelled = false;
  std::string error;
  std::string output;
  std::vector<std::string> logs;
};

class ScriptHost {
 public:
  ScriptHost(std::string sandbox_root, ScriptLimits limits = {},
             FetchHandler fetch = nullptr);

  ScriptResult Run(const std::string& source, const std::string& request_json,
                   const CancelCheck& cancelled = {});

  void SetFetchHandler(FetchHandler fetch) { fetch_ = std::move(fetch); }
  void SetRequestFetchHandler(RequestFetchHandler fetch) {
    request_fetch_ = std::move(fetch);
  }
  const std::string& sandbox_root() const { return sandbox_root_; }

 private:
  std::string sandbox_root_;
  ScriptLimits limits_;
  FetchHandler fetch_;
  RequestFetchHandler request_fetch_;
};

}  // namespace aquascope::script

#endif
