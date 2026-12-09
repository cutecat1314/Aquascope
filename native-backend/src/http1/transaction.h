#ifndef AQUASCOPE_HTTP1_TRANSACTION_H
#define AQUASCOPE_HTTP1_TRANSACTION_H

#include <cstdint>
#include <functional>
#include <string>

#include "../interceptors/chain.h"
#include "parser.h"
#include "relay.h"

namespace aquascope::http1 {

using UpstreamConnector = std::function<SocketHandle(
    const std::string& host, uint16_t port, uint32_t timeout_ms)>;

struct TransactionResult {
  bool ok = false;
  bool blocked = false;
  bool synthetic = false;
  bool idle_timeout = false;
  int status = 0;
  int upstream_connections = 0;
  uint64_t request_body_bytes = 0;
  uint64_t response_body_bytes = 0;
  std::string error;
  std::vector<std::string> trace;
};

TransactionResult RunTransaction(
    SocketHandle client, const UpstreamConnector& connect,
    const interceptors::InterceptorChain& chain,
    const std::string& scheme, interceptors::Exchange* exchange,
    uint32_t idle_timeout_ms = 5000);

}  // namespace aquascope::http1

#endif