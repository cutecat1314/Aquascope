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