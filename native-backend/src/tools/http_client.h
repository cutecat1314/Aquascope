#ifndef AQUASCOPE_TOOLS_HTTP_CLIENT_H
#define AQUASCOPE_TOOLS_HTTP_CLIENT_H

#include <cstdint>
#include <string>
#include <vector>

#include "../http1/parser.h"

namespace aquascope::tools {

struct HttpSpec {
  std::string method = "GET";
  std::string url;
  std::vector<aquascope::http1::Header> headers;
  std::string body;
  uint32_t timeout_ms = 5000;
  std::string ca_directory;
  std::string ca_pem;
};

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
                           const std::string& ca_pem = "");

}  // namespace aquascope::tools

#endif
