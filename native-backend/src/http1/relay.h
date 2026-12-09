#ifndef AQUASCOPE_HTTP1_RELAY_H
#define AQUASCOPE_HTTP1_RELAY_H

#include <cstdint>
#include <string>

namespace aquascope::http1 {

using SocketHandle = intptr_t;

struct RelayResult {
  bool ok = false;
  bool idle_timeout = false;
  uint64_t client_to_upstream = 0;
  uint64_t upstream_to_client = 0;
  std::string error;
};

RelayResult RelayBidirectional(SocketHandle client, SocketHandle upstream,
                               const std::string& initial_client_bytes,
                               uint32_t idle_timeout_ms = 5000);

struct ForwardResult {
  bool ok = false;
  bool idle_timeout = false;
  std::string request_head;
  std::string response_head;
  uint64_t request_body_bytes = 0;
  uint64_t response_body_bytes = 0;
  bool response_keep_alive = false;
  std::string error;
};

ForwardResult ForwardHttpOnce(SocketHandle client, SocketHandle upstream,
                              const std::string& buffered = {},
                              uint32_t idle_timeout_ms = 5000);

}  // namespace aquascope::http1

#endif