#ifndef AQUASCOPE_RUNTIME_RULE_FETCH_H
#define AQUASCOPE_RUNTIME_RULE_FETCH_H

#include <algorithm>
#include <cstdint>
#include <string>
#include <utility>

#include "script/host.h"
#include "tools/http_client.h"

namespace aquascope::runtime {

// Rule scripts are shared artifacts: the handlers built here are the only
// outbound path they get. Two layers apply to every call:
//   * script::GuardedRuleFetch/GuardedRuleRequestFetch refuse anything that is
//     not https or that carries credentials (stable tokens such as
//     `insecure_fetch_scheme`), so a refused URL never reaches the transport;
//   * the transport runs with OutboundScope::kPublicOnly, which classifies the
//     numeric address before connecting and refuses loopback, private ranges,
//     link-local addresses and cloud metadata (`blocked_address`).
// Both layers live in the production assembly (NativeBackend wires exactly
// these factories), so the gate can drive them instead of inferring the policy
// from a network failure. The body ceiling stays well below the generic client
// ceiling because a fetch body becomes a JavaScript string.
inline tools::HttpSpec RuleFetchSpec(const std::string& url,
                                     const std::string& ca_directory,
                                     const std::string& ca_pem,
                                     uint32_t remaining_ms,
                                     const script::CancelCheck& cancelled) {
  tools::HttpSpec spec;
  spec.url = url;
  spec.timeout_ms = std::min<uint32_t>(1500, remaining_ms);
  spec.cancelled = cancelled;
  spec.ca_directory = ca_directory;
  spec.ca_pem = ca_pem;
  spec.scope = tools::OutboundScope::kPublicOnly;
  spec.max_body_bytes = 8u * 1024u * 1024u;
  return spec;
}

inline script::FetchResponse RuleFetchResponse(const tools::HttpOutcome& result) {
  script::FetchResponse out;
  out.status_code = result.status;
  out.body = result.body;
  for (const auto& header : result.headers)
    out.headers[header.name] = header.value;
  return out;
}

inline script::FetchHandler MakeGuardedRuleFetch(std::string ca_directory,
                                                 std::string ca_pem) {
  return script::GuardedRuleFetch(
      [ca_directory = std::move(ca_directory), ca_pem = std::move(ca_pem)](
          const std::string& url, const script::CancelCheck& cancelled,
          uint32_t remaining_ms, std::string* fetch_error) {
        const auto result =
            tools::ExecuteHttp(RuleFetchSpec(url, ca_directory, ca_pem,
                                             remaining_ms, cancelled));
        if (!result.ok) {
          if (fetch_error != nullptr) {
            *fetch_error =
                result.error.empty() ? "fetch_failed" : result.error;
          }
          return script::FetchResponse{};
        }
        return RuleFetchResponse(result);
      });
}

inline script::RequestFetchHandler MakeGuardedRuleRequestFetch(
    std::string ca_directory, std::string ca_pem) {
  return script::GuardedRuleRequestFetch(
      [ca_directory = std::move(ca_directory), ca_pem = std::move(ca_pem)](
          const script::FetchRequest& request,
          const script::CancelCheck& cancelled, uint32_t remaining_ms,
          std::string* fetch_error) {
        auto spec = RuleFetchSpec(request.url, ca_directory, ca_pem,
                                  remaining_ms, cancelled);
        spec.method = request.method.empty() ? "GET" : request.method;
        spec.body = request.body;
        for (const auto& header : request.headers) {
          spec.headers.push_back({header.first, header.second});
        }
        const auto result = tools::ExecuteHttp(spec);
        if (!result.ok) {
          if (fetch_error != nullptr) {
            *fetch_error =
                result.error.empty() ? "fetch_failed" : result.error;
          }
          return script::FetchResponse{};
        }
        return RuleFetchResponse(result);
      });
}

}  // namespace aquascope::runtime

#endif
