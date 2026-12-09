#include "upstream.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <regex>

#include "../common/match.h"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace aquascope::net {
namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

std::string EscapePattern(const std::string& pattern) {
  static const std::string kSpecial = R"(.^$|()[]{}+\?)";
  std::string escaped;
  for (const char ch : pattern) {
    if (kSpecial.find(ch) != std::string::npos) {
      escaped.push_back('\\');
    }
    if (ch == '*') {
      escaped.append(".*");
    } else {
      escaped.push_back(ch);
    }
  }
  return escaped;
}

std::string Base64(const std::string& input) {
  static const char* kAlphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  std::size_t index = 0;
  while (index + 2 < input.size()) {
    const uint32_t chunk = (static_cast<uint8_t>(input[index]) << 16) |
                           (static_cast<uint8_t>(input[index + 1]) << 8) |
                           static_cast<uint8_t>(input[index + 2]);
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 6) & 0x3f]);
    out.push_back(kAlphabet[chunk & 0x3f]);
    index += 3;
  }
  const std::size_t remaining = input.size() - index;
  if (remaining == 1) {
    const uint32_t chunk = static_cast<uint8_t>(input[index]) << 16;
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out += "==";
  } else if (remaining == 2) {
    const uint32_t chunk = (static_cast<uint8_t>(input[index]) << 16) |
                           (static_cast<uint8_t>(input[index + 1]) << 8);
    out.push_back(kAlphabet[(chunk >> 18) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 12) & 0x3f]);
    out.push_back(kAlphabet[(chunk >> 6) & 0x3f]);
    out.push_back('=');
  }
  return out;
}

bool SendAll(RawSocket socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written = send(socket, data.data() + sent,
                             static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

bool ReadExact(RawSocket socket, std::string* buffer, std::size_t length,
               int timeout_ms) {
  while (buffer->size() < length) {
    fd_set read_set;
    FD_ZERO(&read_set);
    FD_SET(socket, &read_set);
    timeval timeout{};
    timeout.tv_sec = timeout_ms / 1000;
    timeout.tv_usec = (timeout_ms % 1000) * 1000;
    const int selected = select(static_cast<int>(socket) + 1, &read_set,
                                nullptr, nullptr, &timeout);
    if (selected <= 0) {
      return false;
    }
    char chunk[4096];
    const std::size_t needed = length - buffer->size();
    const int received =
        recv(socket, chunk,
             static_cast<int>(std::min<std::size_t>(sizeof(chunk), needed)), 0);
    if (received <= 0) {
      return false;
    }
    buffer->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

}  // namespace

bool HostPatternMatches(const std::string& pattern, const std::string& host) {
  return aquascope::common::MatchHost(pattern, host).matched;
}

void BypassMatcher::Add(std::string pattern) {
  patterns_.push_back(std::move(pattern));
}

bool BypassMatcher::ShouldBypass(const std::string& host) const {
  for (const std::string& pattern : patterns_) {
    if (HostPatternMatches(pattern, host)) {
      return true;
    }
  }
  return false;
}

void HostsResolver::Add(std::string host_pattern, std::string address) {
  entries_.emplace_back(std::move(host_pattern), std::move(address));
}

bool HostsResolver::Resolve(const std::string& host,
                            std::string* address) const {
  for (const auto& entry : entries_) {
    if (HostPatternMatches(entry.first, host)) {
      *address = entry.second;
      return true;
    }
  }
  return false;
}

bool IsIpLiteral(const std::string& host) {
  if (host.empty()) {
    return false;
  }
  sockaddr_in v4{};
  sockaddr_in6 v6{};
  return inet_pton(AF_INET, host.c_str(), &v4.sin_addr) == 1 ||
         inet_pton(AF_INET6, host.c_str(), &v6.sin6_addr) == 1;
}

UpstreamStatus ResolveHost(const std::string& host, std::string* address,
                           std::string* error) {
  std::string local_error;
  if (error == nullptr) {
    error = &local_error;
  }
  if (host.empty() || address == nullptr) {
    *error = "invalid_host";
    return UpstreamStatus::kInvalid;
  }
  if (IsIpLiteral(host)) {
    *address = host;
    return UpstreamStatus::kOk;
  }
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  if (getaddrinfo(host.c_str(), nullptr, &hints, &result) != 0 ||
      result == nullptr) {
    *error = "dns_failed";
    return UpstreamStatus::kDnsFailed;
  }
  char buffer[INET6_ADDRSTRLEN] = {0};
  if (result->ai_family == AF_INET) {
    inet_ntop(AF_INET,
              &reinterpret_cast<sockaddr_in*>(result->ai_addr)->sin_addr,
              buffer, sizeof(buffer));
  } else {
    inet_ntop(AF_INET6,
              &reinterpret_cast<sockaddr_in6*>(result->ai_addr)->sin6_addr,
              buffer, sizeof(buffer));
  }
  freeaddrinfo(result);
  *address = buffer;
  return UpstreamStatus::kOk;
}

UpstreamStatus ConnectHost(const std::string& host, int port, int timeout_ms,
                           const HostsResolver& hosts, SocketHandle* out,
                           std::string* error) {
  std::string local_error;
  if (!error) error = &local_error;
  if (!out || host.empty() || port <= 0 || port > 65535 || timeout_ms <= 0) {
    *error = "invalid_endpoint";
    return UpstreamStatus::kInvalid;
  }
  *out = -1;
  std::string mapped;
  const auto target = hosts.Resolve(host, &mapped) ? mapped : host;
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* addresses = nullptr;
  if (getaddrinfo(target.c_str(), std::to_string(port).c_str(), &hints,
                  &addresses) != 0 ||
      !addresses) {
    *error = "dns_failed";
    return UpstreamStatus::kDnsFailed;
  }
  int candidates = 0;
  for (auto* item = addresses; item; item = item->ai_next) ++candidates;
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
  bool timed_out = false;
  for (auto* candidate = addresses; candidate; candidate = candidate->ai_next) {
    const auto now = std::chrono::steady_clock::now();
    if (now >= deadline) {
      timed_out = true;
      break;
    }
    RawSocket socket_handle = socket(
        candidate->ai_family, candidate->ai_socktype, candidate->ai_protocol);
    if (socket_handle == kInvalidSocket) continue;
#ifdef _WIN32
    u_long mode = 1;
    if (ioctlsocket(socket_handle, FIONBIO, &mode) != 0) {
      CloseRaw(socket_handle);
      continue;
    }
#else
    if (socket_handle >= FD_SETSIZE) {
      CloseRaw(socket_handle);
      continue;
    }
    const int flags = fcntl(socket_handle, F_GETFL, 0);
    if (flags < 0 || fcntl(socket_handle, F_SETFL, flags | O_NONBLOCK) != 0) {
      CloseRaw(socket_handle);
      continue;
    }
#endif
    const int rc = connect(socket_handle, candidate->ai_addr,
                           static_cast<int>(candidate->ai_addrlen));
    bool connected = rc == 0;
#ifdef _WIN32
    const int code = connected ? 0 : WSAGetLastError();
    bool pending =
        code == WSAEWOULDBLOCK || code == WSAEINPROGRESS || code == WSAEINTR;
#else
    const int code = connected ? 0 : errno;
    bool pending = code == EINPROGRESS || code == EWOULDBLOCK || code == EINTR;
#endif
    if (!connected && pending) {
      auto slice = std::chrono::steady_clock::now() +
                   std::chrono::milliseconds(
                       std::max(250, timeout_ms / std::max(1, candidates)));
      const auto attempt_deadline = std::min(deadline, slice);
      while (std::chrono::steady_clock::now() < attempt_deadline) {
        auto micros = std::chrono::duration_cast<std::chrono::microseconds>(
                          attempt_deadline - std::chrono::steady_clock::now())
                          .count();
        if (micros <= 0) break;
        fd_set write_set;
        FD_ZERO(&write_set);
        FD_SET(socket_handle, &write_set);
        timeval timeout{};
        timeout.tv_sec = static_cast<long>(micros / 1000000);
        timeout.tv_usec = static_cast<long>(micros % 1000000);
        int selected = select(static_cast<int>(socket_handle) + 1, nullptr,
                              &write_set, nullptr, &timeout);
        if (selected == 0) {
          timed_out = true;
          break;
        }
        if (selected < 0) {
#ifdef _WIN32
          if (WSAGetLastError() == WSAEINTR) continue;
#else
          if (errno == EINTR) continue;
#endif
          break;
        }
        int socket_error = 0;
        socklen_t length = sizeof(socket_error);
        connected =
            getsockopt(socket_handle, SOL_SOCKET, SO_ERROR,
                       reinterpret_cast<char*>(&socket_error), &length) == 0 &&
            socket_error == 0;
        break;
      }
    }
    if (connected) {
#ifdef _WIN32
      mode = 0;
      connected = ioctlsocket(socket_handle, FIONBIO, &mode) == 0;
#else
      connected = fcntl(socket_handle, F_SETFL, flags) == 0;
#endif
    }
    if (connected) {
      freeaddrinfo(addresses);
      *out = static_cast<SocketHandle>(socket_handle);
      error->clear();
      return UpstreamStatus::kOk;
    }
    CloseRaw(socket_handle);
  }
  freeaddrinfo(addresses);
  *error = timed_out ? "connect_timeout" : "connect_failed";
  return timed_out ? UpstreamStatus::kTimeout : UpstreamStatus::kConnectFailed;
}

UpstreamStatus ConnectViaSocks5(SocketHandle handle, const std::string& host,
                                int port, const std::string& username,
                                const std::string& password, std::string* error,
                                int timeout_ms) {
  std::string local_error;
  if (error == nullptr) {
    error = &local_error;
  }
  const RawSocket socket_handle = static_cast<RawSocket>(handle);
  const bool use_auth = !username.empty();
  std::string greeting;
  greeting.push_back(0x05);
  greeting.push_back(static_cast<char>(use_auth ? 2 : 1));
  greeting.push_back(0x00);
  if (use_auth) {
    greeting.push_back(0x02);
  }

  if (!SendAll(socket_handle, greeting)) {
    *error = "socks_greeting_failed";
    return UpstreamStatus::kConnectFailed;
  }
  std::string response;

  if (!ReadExact(socket_handle, &response, 2, timeout_ms)) {
    *error = "socks_greeting_timeout";
    return UpstreamStatus::kTimeout;
  }

  if (static_cast<uint8_t>(response[0]) != 0x05) {
    *error = "socks_version_mismatch";
    return UpstreamStatus::kProtocolError;
  }
  const uint8_t method = static_cast<uint8_t>(response[1]);
  if (method == 0xff) {
    *error = "socks_no_acceptable_method";
    return UpstreamStatus::kAuthFailed;
  }
  if (method == 0x02) {
    if (username.size() > 255 || password.size() > 255) {
      *error = "socks_auth_too_long";
      return UpstreamStatus::kInvalid;
    }
    std::string auth;
    auth.push_back(0x01);
    auth.push_back(static_cast<char>(username.size()));
    auth += username;
    auth.push_back(static_cast<char>(password.size()));
    auth += password;
    if (!SendAll(socket_handle, auth)) {
      *error = "socks_auth_failed";
      return UpstreamStatus::kConnectFailed;
    }

    response.clear();
    if (!ReadExact(socket_handle, &response, 2, timeout_ms) ||
        static_cast<uint8_t>(response[1]) != 0x00) {
      *error = "socks_auth_rejected";
      return UpstreamStatus::kAuthFailed;
    }
  } else if (method != 0x00) {
    *error = "socks_unsupported_method";
    return UpstreamStatus::kProtocolError;
  }

  std::string request;
  request.push_back(0x05);
  request.push_back(0x01);
  request.push_back(0x00);
  if (IsIpLiteral(host)) {
    sockaddr_in address{};
    if (inet_pton(AF_INET, host.c_str(), &address.sin_addr) == 1) {
      request.push_back(0x01);
      request.append(reinterpret_cast<const char*>(&address.sin_addr), 4);
    } else {
      sockaddr_in6 address6{};
      inet_pton(AF_INET6, host.c_str(), &address6.sin6_addr);
      request.push_back(0x04);
      request.append(reinterpret_cast<const char*>(&address6.sin6_addr), 16);
    }
  } else {
    request.push_back(0x03);
    request.push_back(static_cast<char>(host.size()));
    request += host;
  }
  request.push_back(static_cast<char>((port >> 8) & 0xff));
  request.push_back(static_cast<char>(port & 0xff));

  if (!SendAll(socket_handle, request)) {
    *error = "socks_connect_failed";
    return UpstreamStatus::kConnectFailed;
  }

  std::string reply;
  if (!ReadExact(socket_handle, &reply, 4, timeout_ms)) {
    *error = "socks_reply_timeout";
    return UpstreamStatus::kTimeout;
  }

  const uint8_t address_type = static_cast<uint8_t>(reply[3]);
  std::size_t remaining = 0;
  if (address_type == 0x01) {
    remaining = 4 + 2;
  } else if (address_type == 0x04) {
    remaining = 16 + 2;
  } else if (address_type == 0x03) {
    std::string length;
    if (!ReadExact(socket_handle, &length, 1, timeout_ms)) {
      return UpstreamStatus::kTimeout;
    }
    remaining = static_cast<std::size_t>(length[0]) + 2;
  } else {
    *error = "socks_bad_address_type";
    return UpstreamStatus::kProtocolError;
  }
  std::string tail;
  if (!ReadExact(socket_handle, &tail, remaining, timeout_ms)) {
    *error = "socks_reply_truncated";
    return UpstreamStatus::kTimeout;
  }
  return UpstreamStatus::kOk;
}

UpstreamStatus ConnectViaHttpProxy(SocketHandle handle, const std::string& host,
                                   int port, const std::string& username,
                                   const std::string& password,
                                   std::string* error, int timeout_ms) {
  std::string local_error;
  if (error == nullptr) {
    error = &local_error;
  }
  const RawSocket socket_handle = static_cast<RawSocket>(handle);
  std::string request = "CONNECT " + host + ":" + std::to_string(port) +
                        " HTTP/1.1\r\nHost: " + host + ":" +
                        std::to_string(port) + "\r\n";
  if (!username.empty()) {
    request += "Proxy-Authorization: Basic " +
               Base64(username + ":" + password) + "\r\n";
  }
  request += "\r\n";
  if (!SendAll(socket_handle, request)) {
    *error = "proxy_connect_failed";
    return UpstreamStatus::kConnectFailed;
  }
  std::string head;
  while (head.find("\r\n\r\n") == std::string::npos) {
    fd_set read_set;
    FD_ZERO(&read_set);
    FD_SET(socket_handle, &read_set);
    timeval timeout{};
    timeout.tv_sec = timeout_ms / 1000;
    timeout.tv_usec = (timeout_ms % 1000) * 1000;
    const int selected = select(static_cast<int>(socket_handle) + 1, &read_set,
                                nullptr, nullptr, &timeout);
    if (selected <= 0) {
      *error = "proxy_reply_timeout";
      return UpstreamStatus::kTimeout;
    }
    char chunk[2048];
    const int received = recv(socket_handle, chunk, 1, 0);
    if (received <= 0) {
      *error = "proxy_reply_closed";
      return UpstreamStatus::kConnectFailed;
    }
    head.append(chunk, static_cast<std::size_t>(received));
    if (head.size() > 64 * 1024) {
      *error = "proxy_reply_too_large";
      return UpstreamStatus::kProtocolError;
    }
  }
  const std::size_t first_space = head.find(' ');
  if (first_space == std::string::npos || head.size() < first_space + 4) {
    *error = "proxy_reply_malformed";
    return UpstreamStatus::kProtocolError;
  }
  const int status = std::atoi(head.substr(first_space + 1, 3).c_str());
  if (status == 407) {
    *error = "proxy_auth_required";
    return UpstreamStatus::kAuthFailed;
  }
  if (status != 200) {
    *error = "proxy_connect_rejected";
    return UpstreamStatus::kConnectFailed;
  }
  return UpstreamStatus::kOk;
}

bool IsSelfEndpoint(const std::string& host, int port, int self_port) {
  if (port != self_port || self_port <= 0) {
    return false;
  }
  return host == "127.0.0.1" || host == "localhost" || host == "::1";
}

const char* UpstreamStatusString(UpstreamStatus status) {
  switch (status) {
    case UpstreamStatus::kOk:
      return "ok";
    case UpstreamStatus::kInvalid:
      return "invalid";
    case UpstreamStatus::kBypassed:
      return "bypassed";
    case UpstreamStatus::kDnsFailed:
      return "dns_failed";
    case UpstreamStatus::kConnectFailed:
      return "connect_failed";
    case UpstreamStatus::kTimeout:
      return "timeout";
    case UpstreamStatus::kAuthFailed:
      return "auth_failed";
    case UpstreamStatus::kProtocolError:
      return "protocol_error";
    default:
      return "unknown";
  }
}

}  // namespace aquascope::net