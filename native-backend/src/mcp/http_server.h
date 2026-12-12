#ifndef AQUASCOPE_MCP_HTTP_SERVER_H
#define AQUASCOPE_MCP_HTTP_SERVER_H

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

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
  static constexpr std::size_t kWorkerThreads = 4;
  static constexpr std::size_t kMaxConnections = 4;

  void Loop();
  void Worker();
  void HandleConnection(intptr_t client);
  void CloseAllConnections();
  intptr_t CreateListener(const std::string& host, uint16_t port,
                          std::string* error);

  std::atomic<bool> running_{false};
  intptr_t listener_ = -1;
  uint16_t port_ = 0;
  std::string host_;
  std::thread thread_;
  std::vector<std::thread> workers_;

  std::mutex connections_mutex_;
  std::condition_variable connections_cv_;
  std::deque<intptr_t> pending_;
  std::set<intptr_t> active_;
  std::size_t connection_count_ = 0;
  bool accepting_ = true;

  std::mutex auth_mutex_;
  AuthConfig config_;
  AuthLimiter limiter_;
  McpContext* context_ = nullptr;
  ServerState state_ = ServerState::kStopped;
};

}  // namespace aquascope::mcp

#endif