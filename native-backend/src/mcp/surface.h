#ifndef AQUASCOPE_MCP_SURFACE_H
#define AQUASCOPE_MCP_SURFACE_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::mcp {

struct McpToolInfo {
  std::string name;
  bool destructive = false;
};

const std::vector<McpToolInfo>& Tools();
const McpToolInfo* FindTool(const std::string& name);
bool IsRuleTool(const std::string& name);
bool ToolRequiresConfirmation(const std::string& name);

struct AuthConfig {
  std::string token;
  bool required = true;
};

enum class AuthStatus {
  kAuthorized = 0,
  kUnauthorized = 1,
  kRateLimited = 2,
};

struct AuthResult {
  AuthStatus status = AuthStatus::kAuthorized;
  std::string www_authenticate;
  int retry_after_seconds = 0;
};

class AuthLimiter {
 public:
  AuthResult Authenticate(const std::string& authorization_header,
                          const AuthConfig& config, int64_t now_ms);
  void Reset();

  static constexpr int kMaxFailures = 5;
  static constexpr int64_t kLockoutMs = 60 * 1000;

 private:
  int failures_ = 0;
  int64_t lockout_until_ = 0;
};

std::string GenerateToken(uint64_t seed, int64_t now_ms);

struct Request {
  std::string method;
  std::string path;
  std::string authorization;
  std::string body;
};

struct Response {
  int status = 200;
  std::string body;
  std::string www_authenticate;
  std::string retry_after;
};

Response Handle(const Request& request, const AuthConfig& config,
                AuthLimiter* limiter, int64_t now_ms);

std::string RedactJsonPayload(const std::string& json,
                              const std::vector<std::string>& sensitive_keys);

enum class ServerState {
  kStopped = 0,
  kStarting = 1,
  kRunning = 2,
  kStopping = 3,
  kFailed = 4,
};

const char* ServerStateString(ServerState state);

class ServerStateMachine {
 public:
  bool Start();
  bool Stop();
  bool Fail(const std::string& error);
  bool Reconfigure(const std::string& endpoint);
  ServerState state() const { return state_; }
  const std::string& endpoint() const { return endpoint_; }
  const std::string& previous_endpoint() const { return previous_endpoint_; }
  const std::string& error() const { return error_; }
  bool port_released() const { return port_released_; }

 private:
  ServerState state_ = ServerState::kStopped;
  std::string endpoint_;
  std::string previous_endpoint_;
  std::string error_;
  bool port_released_ = false;
};

}  // namespace aquascope::mcp

#endif