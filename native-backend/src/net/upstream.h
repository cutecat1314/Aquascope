#ifndef AQUASCOPE_NET_UPSTREAM_H
#define AQUASCOPE_NET_UPSTREAM_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::net {

using SocketHandle = intptr_t;

enum class UpstreamStatus {
  kOk = 0,
  kInvalid = 1,
  kBypassed = 2,
  kDnsFailed = 3,
  kConnectFailed = 4,
  kTimeout = 5,
  kAuthFailed = 6,
  kProtocolError = 7,
};

struct UpstreamProxy {
  bool enabled = false;
  std::string host = "127.0.0.1";
  int port = 0;
  std::string username;
  std::string password;
};

class BypassMatcher {
 public:
  void Add(std::string pattern);
  bool ShouldBypass(const std::string& host) const;
  std::size_t Size() const { return patterns_.size(); }

 private:
  std::vector<std::string> patterns_;
};

class HostsResolver {
 public:
  void Add(std::string host_pattern, std::string address);
  bool Resolve(const std::string& host, std::string* address) const;
  std::size_t Size() const { return entries_.size(); }

 private:
  std::vector<std::pair<std::string, std::string>> entries_;
};

bool HostPatternMatches(const std::string& pattern, const std::string& host);

bool IsIpLiteral(const std::string& host);

UpstreamStatus ResolveHost(const std::string& host, std::string* address,
                           std::string* error);

UpstreamStatus ConnectHost(const std::string& host, int port, int timeout_ms,
                           const HostsResolver& hosts, SocketHandle* out,
                           std::string* error);

UpstreamStatus ConnectViaSocks5(SocketHandle socket, const std::string& host,
                                int port, const std::string& username,
                                const std::string& password, std::string* error,
                                int timeout_ms = 5000);

UpstreamStatus ConnectViaHttpProxy(SocketHandle socket,
                                   const std::string& host, int port,
                                   const std::string& username,
                                   const std::string& password,
                                   std::string* error,
                                   int timeout_ms = 5000);

bool IsSelfEndpoint(const std::string& host, int port, int self_port);

const char* UpstreamStatusString(UpstreamStatus status);

}  // namespace aquascope::net

#endif