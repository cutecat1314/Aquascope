#ifndef AQUASCOPE_TOOLS_HTTP_CLIENT_H
#define AQUASCOPE_TOOLS_HTTP_CLIENT_H

#include <functional>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::tools {

// Who chose the target address decides how much of the local network is
// reachable. Untrusted input (user scripts, MCP clients) must not be able to
// probe loopback or private ranges; user-initiated actions (sending a request,
// replaying a capture, talking to a LAN device, posting to a report webhook)
// legitimately target them.
enum class OutboundScope {
  // Rejects loopback, private, link-local, multicast and metadata addresses.
  kPublicOnly,
  // Allows loopback and private ranges; still rejects link-local, multicast
  // and cloud metadata endpoints in every case.
  kLocalNetwork,
};

// Maximum response body the client will buffer. Callers may lower it, never
// raise it past kMaxBodyBytes.
constexpr std::size_t kMaxBodyBytes = 64u * 1024u * 1024u;

struct HttpSpec {
  std::string method = "GET";
  std::string url;
  std::vector<aquascope::http1::Header> headers;
  std::string body;
  // Wall-clock budget for the whole exchange, not a per-recv timeout.
  uint32_t timeout_ms = 5000;
  std::string ca_directory;
  std::string ca_pem;
  // Defaults to the strict scope so a new caller cannot silently inherit
  // local-network reach. Call sites that are user-initiated opt in explicitly.
  OutboundScope scope = OutboundScope::kPublicOnly;
  std::size_t max_body_bytes = kMaxBodyBytes;
  // Optional cancellation observed between socket operations and while
  // waiting for data. It reports true when the operation should stop. Null /
  // empty keeps the ordinary timeout-only behavior.
  std::function<bool()> cancelled;
  // Redirects are never followed by default, including for local-network
  // callers. A user-initiated caller may opt in; untrusted scopes still refuse
  // to follow and every hop is resolved and classified again.
  bool follow_redirects = false;
  int max_redirects = 3;
};

// Upper bound for explicit redirect following. The wall-clock timeout and the
// response body cap are shared by all hops and are never reset per redirect.
constexpr int kMaxRedirectHops = 5;

struct HttpOutcome {
  bool ok = false;
  int status = 0;
  std::string reason;
  std::vector<aquascope::http1::Header> headers;
  std::string body;
  int64_t elapsed_ms = 0;
  std::string error;
};

HttpOutcome ExecuteHttp(const HttpSpec& spec);

// Classifies an already-resolved numeric address ("127.0.0.1", "::1",
// "::ffff:10.0.0.1"). Returns an empty string when the address is allowed for
// the given scope, otherwise a stable reason token. Non-numeric input is
// rejected with "unclassified_address" so a caller that forgets to resolve
// cannot bypass the check.
std::string ClassifyOutboundAddress(const std::string& numeric_host,
                                    OutboundScope scope);

struct WsOutcome {
  bool ok = false;
  int status = 0;
  std::string error;
  std::vector<std::string> messages;
};

WsOutcome ExecuteWebSocket(const std::string& url,
                           const std::vector<std::string>& send_messages,
                           uint32_t timeout_ms = 5000,
                           const std::string& ca_directory = "",
                           const std::string& ca_pem = "",
                           OutboundScope scope = OutboundScope::kPublicOnly);

}  // namespace aquascope::tools

#endif
