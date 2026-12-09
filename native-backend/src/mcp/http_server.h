#ifndef AQUASCOPE_MCP_HTTP_SERVER_H
#define AQUASCOPE_MCP_HTTP_SERVER_H

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>

#include "dispatcher.h"
#include "surface.h"

namespace aquascope::mcp {

class McpHttpServer {
 public:
  McpHttpServer();
  ~McpHttpServer();

  bool Start(const std::string& host, uint16_t port, const AuthConfig& config,
             McpContext* context, std::string* error);
  void Stop();
  bool Reconfigure(const std::string& host, uint16_t port,
                   std::string* error);

  bool running() const { return running_.load(); }
  uint16_t port() const { return port_; }
  ServerState state() const { return state_; }
  AuthLimiter& limiter() { return limiter_; }

 private:
  void Loop();
  void HandleConnection(intptr_t client);
  intptr_t CreateListener(const std::string& host, uint16_t port,
                          std::string* error);

  std::atomic<bool> running_{false};
  intptr_t listener_ = -1;
  uint16_t port_ = 0;
  std::string host_;
  std::thread thread_;
  AuthConfig config_;
  AuthLimiter limiter_;
  McpContext* context_ = nullptr;
  ServerState state_ = ServerState::kStopped;
};

}  // namespace aquascope::mcp

#endif