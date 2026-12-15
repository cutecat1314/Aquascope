#ifndef AQUASCOPE_INTERCEPTORS_CHAIN_H
#define AQUASCOPE_INTERCEPTORS_CHAIN_H

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::interceptors {

enum class Hook {
  kPreConnect = 0,
  kOnRequest = 1,
  kExecute = 2,
  kOnResponse = 3,
  kOnError = 4,
  // Runs after the request head is parsed but before the request body is read.
  // Only header-only mutations belong here (Surge request scripts without
  // `requires-body` and Surge rule rejection); everything else keeps using
  // kOnRequest, which sees the buffered body.
  kOnRequestHead = 5,
};

enum class ChainResult {
  kContinue = 0,
  kShortCircuit = 1,
};

struct Exchange {
  uint64_t request_id = 0;
  std::string protocol = "HTTP/1.1";
  bool response_started = false;
  std::string method;
  std::string url;
  std::string connect_url;
  std::vector<aquascope::http1::Header> request_headers;
  std::string request_body;
  // Set when a header-phase script supplied a replacement request body. The
  // client's own bytes are still consumed (the connection stays usable) but
  // only this body is forwarded, and Content-Length follows it.
  bool request_body_replaced = false;
  // Set by the transport when kOnRequestHead already ran for this exchange, so
  // header-only interceptors do not apply twice.
  bool request_head_intercepted = false;
  std::string response_head;
  std::string response_reason;
  std::vector<aquascope::http1::Header> response_headers;
  std::string response_body;
  int status = 0;
  bool blocked_request = false;
  bool blocked_response = false;
  bool synthetic_response = false;
  int upstream_connections = 0;
  uint64_t applied_version = 0;
  uint64_t epoch = 0;
  std::string error;
  std::vector<std::string> trace;
  // Runtime-only cancellation for rule scripts/fetch. Never serialized into
  // capture JSON, history, HAR or the contract catalog.
  std::function<bool()> cancelled;
};

class Interceptor {
 public:
  virtual ~Interceptor() = default;
  virtual std::string name() const = 0;
  virtual int priority() const { return 0; }
  virtual bool Run(Hook hook, Exchange* exchange, std::string* error) {
    (void)hook;
    (void)exchange;
    (void)error;
    return false;
  }
};

class InterceptorChain {
 public:
  InterceptorChain();

  void Add(std::shared_ptr<Interceptor> interceptor);
  uint64_t Apply(std::vector<std::shared_ptr<Interceptor>> interceptors,
                 uint64_t version);
  uint64_t AppliedVersion() const;
  std::size_t Size() const;
  std::shared_ptr<InterceptorChain> Freeze() const;

  ChainResult Run(Hook hook, Exchange* exchange) const;

 private:
  struct Snapshot {
    std::vector<std::shared_ptr<Interceptor>> interceptors;
    uint64_t version = 0;
  };

  std::shared_ptr<const Snapshot> Load() const;

  mutable std::mutex mutex_;
  std::shared_ptr<const Snapshot> snapshot_;
  uint64_t next_version_ = 1;
  uint64_t registration_index_ = 0;
  std::vector<std::pair<uint64_t, std::shared_ptr<Interceptor>>> pending_;
};

const char* HookName(Hook hook);

}  // namespace aquascope::interceptors

#endif
