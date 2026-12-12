#include "http_client.h"
#include "../net/stream.h"

#include <openssl/err.h>
#include <openssl/rand.h>
#include "../streams/ws.h"
#include <openssl/ssl.h>

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstring>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#endif

namespace aquascope::tools {
namespace {

// Hard ceiling for a response head. Bodies use kMaxBodyBytes (or the caller's
// lower cap); this only bounds the header block.
constexpr std::size_t kMaxHead = 256u * 1024u;

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseSocket(RawSocket socket) { closesocket(socket); }
void SetTimeout(RawSocket socket, uint32_t timeout_ms) {
  DWORD value = timeout_ms;
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO,
             reinterpret_cast<const char*>(&value), sizeof(value));
  setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO,
             reinterpret_cast<const char*>(&value), sizeof(value));
}
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseSocket(RawSocket socket) { ::close(socket); }
void SetTimeout(RawSocket socket, uint32_t timeout_ms) {
  timeval value{};
  value.tv_sec = timeout_ms / 1000;
  value.tv_usec = (timeout_ms % 1000) * 1000;
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &value, sizeof(value));
  setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &value, sizeof(value));
}
#endif

struct UrlParts {
  std::string scheme;
  std::string host;
  std::string path;
  uint16_t port = 80;
  bool valid = false;
};

bool IsToken(const std::string& value) {
  if (value.empty()) {
    return false;
  }
  for (const unsigned char ch : value) {
    if (ch >= 0x80 || ch <= 0x20 || ch == 0x7f ||
        std::string("()<>@,;:\\\"/[]?={} \t").find(static_cast<char>(ch)) !=
            std::string::npos) {
      return false;
    }
  }
  return true;
}

// URLs and header values are serialized into an HTTP request without further
// escaping. Reject control characters up front so a caller cannot turn a
// script/MCP supplied value into additional request lines.
bool HasRequestControl(const std::string& value, bool allow_tab) {
  for (const unsigned char ch : value) {
    if (ch == '\t' && allow_tab) {
      continue;
    }
    if (ch < 0x20 || ch == 0x7f) {
      return true;
    }
  }
  return false;
}

UrlParts ParseUrl(const std::string& url) {
  UrlParts parts;
  if (url.empty() || HasRequestControl(url, false) ||
      url.find(' ') != std::string::npos) {
    return parts;
  }
  const std::size_t scheme = url.find("://");
  if (scheme == std::string::npos || scheme == 0) {
    return parts;
  }
  parts.scheme = url.substr(0, scheme);
  for (char& ch : parts.scheme) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  const bool secure = parts.scheme == "https" || parts.scheme == "wss";
  const std::size_t start = scheme + 3;
  std::size_t stop = url.find_first_of("/?#", start);
  if (stop == std::string::npos) {
    stop = url.size();
  }
  std::string authority = url.substr(start, stop - start);
  const std::size_t at = authority.find('@');
  if (at != std::string::npos) {
    authority = authority.substr(at + 1);
  }
  std::string port_text;
  if(!authority.empty()&&authority[0]=='['){auto close=authority.find(']');if(close==std::string::npos)return parts;parts.host=authority.substr(1,close-1);if(close+1<authority.size()){if(authority[close+1]!=':')return parts;port_text=authority.substr(close+2);}}
  else {auto colon=authority.rfind(':');parts.host=authority.substr(0,colon);if(colon!=std::string::npos)port_text=authority.substr(colon+1);}
  parts.port=secure?443:80;
  if(!port_text.empty()){try{std::size_t used;auto port=std::stoul(port_text,&used);if(used!=port_text.size()||port==0||port>65535)return parts;parts.port=static_cast<uint16_t>(port);}catch(...){return parts;}}
  parts.path = stop == url.size() ? "/" : url.substr(stop);
  if(!parts.path.empty()&&parts.path[0]=='?')parts.path.insert(0,"/");
  auto fragment=parts.path.find('#');if(fragment!=std::string::npos)parts.path.resize(fragment);if(parts.path.empty())parts.path="/";
  parts.valid = !parts.host.empty() && parts.port != 0;
  return parts;
}

RawSocket Connect(const UrlParts& parts, uint32_t timeout_ms,
                  OutboundScope scope, std::string* error) {
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  const std::string port = std::to_string(parts.port);
  if (getaddrinfo(parts.host.c_str(), port.c_str(), &hints, &result) != 0) {
    if (error != nullptr) {
      *error = "dns_failed";
    }
    return kInvalid;
  }
  RawSocket socket_handle = kInvalid;
  std::string blocked;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    // Classify the address we are about to connect to, not the name that
    // produced it: this is what makes decimal/octal literals and a rebinding
    // DNS answer fail the check too.
    char numeric[NI_MAXHOST] = {0};
    if (getnameinfo(candidate->ai_addr,
                    static_cast<socklen_t>(candidate->ai_addrlen), numeric,
                    sizeof(numeric), nullptr, 0, NI_NUMERICHOST) != 0) {
      // If the resolved address cannot be classified, do not connect to it.
      blocked = "unclassified_address";
      continue;
    }
    const std::string reason = ClassifyOutboundAddress(numeric, scope);
    if (!reason.empty()) {
      blocked = reason;
      continue;
    }
    socket_handle = socket(candidate->ai_family, candidate->ai_socktype,
                           candidate->ai_protocol);
    if (socket_handle == kInvalid) {
      continue;
    }
    SetTimeout(socket_handle, timeout_ms);
    if (connect(socket_handle, candidate->ai_addr,
                static_cast<int>(candidate->ai_addrlen)) == 0) {
      break;
    }
    CloseSocket(socket_handle);
    socket_handle = kInvalid;
  }
  freeaddrinfo(result);
  if (socket_handle == kInvalid && error != nullptr) {
    // A refusal is reported as one stable token. The specific range is not
    // echoed back to untrusted callers.
    *error = blocked.empty() ? "connect_failed" : "blocked_address";
  }
  return socket_handle;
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

std::string ChunkedPayload(const std::string& raw) {
  std::string payload;
  std::size_t position = 0;
  while (position < raw.size()) {
    const std::size_t line_end = raw.find("\r\n", position);
    if (line_end == std::string::npos) {
      break;
    }
    std::size_t size = 0;
    for (std::size_t index = position; index < line_end; ++index) {
      const char ch = raw[index];
      int digit = -1;
      if (ch >= '0' && ch <= '9') {
        digit = ch - '0';
      } else if (ch >= 'a' && ch <= 'f') {
        digit = ch - 'a' + 10;
      } else if (ch >= 'A' && ch <= 'F') {
        digit = ch - 'A' + 10;
      } else {
        break;
      }
      size = size * 16 + static_cast<std::size_t>(digit);
    }
    if (size == 0) {
      break;
    }
    if (line_end + 2 + size > raw.size()) {
      break;
    }
    payload.append(raw, line_end + 2, size);
    position = line_end + 2 + size + 2;
  }
  return payload;
}

std::string HeaderValue(const std::vector<aquascope::http1::Header>& headers,
                        const std::string& name) {
  const auto values = aquascope::http1::HeaderValues(headers, name);
  return values.empty() ? std::string() : values.front();
}

SSL_CTX* CreateSslContext(const HttpSpec& spec) {
  SSL_CTX* context = SSL_CTX_new(TLS_client_method());
  if (context != nullptr) {
    std::string error;
    if(!net::ConfigureClientTrust(context,spec.ca_directory,spec.ca_pem,&error)){SSL_CTX_free(context);return nullptr;}
  }
  return context;
}

}  // namespace

namespace {

void IsV4(const unsigned char* bytes, uint32_t* out) {
  *out = (static_cast<uint32_t>(bytes[0]) << 24) |
         (static_cast<uint32_t>(bytes[1]) << 16) |
         (static_cast<uint32_t>(bytes[2]) << 8) |
         static_cast<uint32_t>(bytes[3]);
}

std::string ClassifyV4(uint32_t address, OutboundScope scope) {
  // Cloud metadata endpoints are reachable from a LAN too, so they are refused
  // before the scope check.
  if (address == 0xA9FEA9FEu) return "metadata_address";  // 169.254.169.254
  if (address == 0x646464C8u) return "metadata_address";  // 100.100.100.200
  if ((address & 0xFF000000u) == 0x00000000u) return "reserved_address";
  if ((address & 0xFF000000u) == 0x7F000000u) {
    return scope == OutboundScope::kLocalNetwork ? std::string()
                                                 : "loopback_address";
  }
  if ((address & 0xFFFF0000u) == 0xA9FE0000u) return "link_local_address";
  if ((address & 0xFF000000u) == 0xE0000000u) return "multicast_address";
  if ((address & 0xF0000000u) == 0xF0000000u) return "reserved_address";
  const bool private_range =
      (address & 0xFF000000u) == 0x0A000000u ||   // 10/8
      (address & 0xFFF00000u) == 0xAC100000u ||   // 172.16/12
      (address & 0xFFFF0000u) == 0xC0A80000u ||   // 192.168/16
      (address & 0xFFC00000u) == 0x64400000u;     // 100.64/10 carrier NAT
  if (private_range) {
    return scope == OutboundScope::kLocalNetwork ? std::string()
                                                 : "private_address";
  }
  const bool documentation =
      (address & 0xFFFFFF00u) == 0xC0000200u ||   // 192.0.2/24
      (address & 0xFFFFFF00u) == 0xC6336400u ||   // 198.51.100/24
      (address & 0xFFFFFF00u) == 0xCB007100u ||   // 203.0.113/24
      (address & 0xFFFE0000u) == 0xC6120000u;     // 198.18/15 benchmark
  if (documentation) return "reserved_address";
  return {};
}

std::string ClassifyV6(const unsigned char* bytes, OutboundScope scope) {
  bool mapped = true;
  for (int index = 0; index < 10; ++index) {
    if (bytes[index] != 0) {
      mapped = false;
      break;
    }
  }
  if (mapped && bytes[10] == 0xFF && bytes[11] == 0xFF) {
    uint32_t embedded = 0;
    IsV4(bytes + 12, &embedded);
    return ClassifyV4(embedded, scope);
  }
  // IPv4-compatible addresses (::a.b.c.d), excluding :: and ::1 which are
  // handled below. They are obsolete but must not bypass the v4 policy.
  bool compatible = true;
  for (int index = 0; index < 12; ++index) {
    if (bytes[index] != 0) {
      compatible = false;
      break;
    }
  }
  if (compatible && (bytes[12] != 0 || bytes[13] != 0 || bytes[14] != 0 ||
                     bytes[15] > 1)) {
    uint32_t embedded = 0;
    IsV4(bytes + 12, &embedded);
    return ClassifyV4(embedded, scope);
  }
  // 6to4 2002::/16 embeds the IPv4 address in bits 16..47.
  if (bytes[0] == 0x20 && bytes[1] == 0x02) {
    uint32_t embedded = 0;
    IsV4(bytes + 2, &embedded);
    return ClassifyV4(embedded, scope);
  }
  // Teredo 2001:0000::/32 obfuscates the client IPv4 in the final 32 bits.
  if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x00 &&
      bytes[3] == 0x00) {
    unsigned char raw[4];
    for (int index = 0; index < 4; ++index)
      raw[index] = static_cast<unsigned char>(bytes[12 + index] ^ 0xFF);
    uint32_t embedded = 0;
    IsV4(raw, &embedded);
    return ClassifyV4(embedded, scope);
  }
  static const unsigned char kEc2Metadata[16] = {0xFD, 0x00, 0x0E, 0xC2, 0,
                                                 0,    0,    0,    0,    0,
                                                 0,    0,    0,    0,    0x02,
                                                 0x54};
  if (std::memcmp(bytes, kEc2Metadata, 16) == 0) return "metadata_address";
  bool unspecified = true;
  for (int index = 0; index < 16; ++index) {
    if (bytes[index] != 0) {
      unspecified = false;
      break;
    }
  }
  if (unspecified) return "reserved_address";
  bool loopback = true;
  for (int index = 0; index < 15; ++index) {
    if (bytes[index] != 0) {
      loopback = false;
      break;
    }
  }
  if (loopback && bytes[15] == 1) {
    return scope == OutboundScope::kLocalNetwork ? std::string()
                                                 : "loopback_address";
  }
  if ((bytes[0] & 0xFE) == 0xFC) {  // fc00::/7 unique local
    return scope == OutboundScope::kLocalNetwork ? std::string()
                                                 : "private_address";
  }
  if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) return "link_local_address";
  if (bytes[0] == 0xFF) return "multicast_address";
  // 2001:db8::/32 documentation and 64:ff9b::/96 NAT64 can reach an IPv4
  // target that the v4 classifier would have refused.
  if (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0D &&
      bytes[3] == 0xB8) {
    return "reserved_address";
  }
  if (bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xFF &&
      bytes[3] == 0x9B) {
    return "reserved_address";
  }
  return {};
}

}  // namespace

std::string ClassifyOutboundAddress(const std::string& numeric_host,
                                    OutboundScope scope) {
  std::string host = numeric_host;
  const std::size_t zone = host.find('%');
  if (zone != std::string::npos) {
    host.resize(zone);
  }
  if (host.empty()) {
    return "unclassified_address";
  }
  in_addr v4{};
  if (inet_pton(AF_INET, host.c_str(), &v4) == 1) {
    uint32_t address = 0;
    IsV4(reinterpret_cast<const unsigned char*>(&v4.s_addr), &address);
    return ClassifyV4(address, scope);
  }
  in6_addr v6{};
  if (inet_pton(AF_INET6, host.c_str(), &v6) == 1) {
    return ClassifyV6(v6.s6_addr, scope);
  }
  // Callers resolve first and pass the numeric form; anything else means the
  // check would have been skipped, so refuse instead of allowing.
  return "unclassified_address";
}

namespace {

// Resolves once and returns the first address that passes the scope check.
// The caller connects to this exact numeric address via
// net::Stream::ConnectResolved, so a DNS rebinding between check and connect
// can no longer redirect the socket to a private address.
bool ResolveAllowedAddress(const std::string& host, uint16_t port,
                           OutboundScope scope, std::string* numeric_out,
                           std::string* error) {
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  const std::string text_port = std::to_string(port);
  if (getaddrinfo(host.c_str(), text_port.c_str(), &hints, &result) != 0) {
    *error = "dns_failed";
    return false;
  }
  bool allowed = false;
  std::string blocked;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    char numeric[NI_MAXHOST] = {0};
    if (getnameinfo(candidate->ai_addr,
                    static_cast<socklen_t>(candidate->ai_addrlen), numeric,
                    sizeof(numeric), nullptr, 0, NI_NUMERICHOST) != 0) {
      blocked = "unclassified_address";
      continue;
    }
    const std::string reason = ClassifyOutboundAddress(numeric, scope);
    if (reason.empty()) {
      *numeric_out = numeric;
      allowed = true;
      break;
    }
    blocked = reason;
  }
  freeaddrinfo(result);
  if (!allowed) {
    *error = blocked.empty() ? "dns_failed" : "blocked_address";
  }
  return allowed;
}

}  // namespace

static HttpOutcome ExecuteHttpOnce(const HttpSpec& spec) {
  HttpOutcome outcome;
  const auto started = std::chrono::steady_clock::now();
  const UrlParts parts = ParseUrl(spec.url);
  if (!parts.valid || (parts.scheme!="http"&&parts.scheme!="https")) {
    outcome.error = "invalid_url";
    return outcome;
  }
  if (!IsToken(spec.method)) {
    outcome.error = "invalid_method";
    return outcome;
  }
  for (const auto& header : spec.headers) {
    if (!IsToken(header.name) || HasRequestControl(header.value, true)) {
      outcome.error = "invalid_header";
      return outcome;
    }
  }
  const bool secure = parts.scheme == "https";
  // timeout_ms bounds the whole exchange, not each recv.
  const auto deadline = started + std::chrono::milliseconds(spec.timeout_ms);
  const auto remaining_ms = [&]() -> long long {
    if (spec.cancelled && spec.cancelled()) return 0;
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               deadline - std::chrono::steady_clock::now())
        .count();
  };
  const std::size_t body_limit =
      spec.max_body_bytes == 0
          ? kMaxBodyBytes
          : std::min<std::size_t>(spec.max_body_bytes, kMaxBodyBytes);
  std::string error;
  if (spec.cancelled && spec.cancelled()) {
    outcome.error = "cancelled";
    return outcome;
  }
  const RawSocket socket_handle =
      Connect(parts, spec.timeout_ms, spec.scope, &error);
  if (socket_handle == kInvalid) {
    outcome.error = error;
    return outcome;
  }
  SSL_CTX* ssl_context = nullptr;
  SSL* ssl = nullptr;
  if (secure) {
    ssl_context = CreateSslContext(spec);
    if (ssl_context == nullptr) {
      CloseSocket(socket_handle);
      outcome.error = "tls_init_failed";
      return outcome;
    }
    ssl = SSL_new(ssl_context);
    SSL_set_tlsext_host_name(ssl, parts.host.c_str());
    if(net::IsIpLiteral(parts.host))X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl),parts.host.c_str());else SSL_set1_host(ssl,parts.host.c_str());
    SSL_set_fd(ssl, static_cast<int>(socket_handle));
    if (SSL_connect(ssl) != 1) {
      const int ssl_error = SSL_get_error(ssl, -1);
      const long verify_result = SSL_get_verify_result(ssl);
      (void)ssl_error;
      if (verify_result != X509_V_OK) {
        switch (verify_result) {
          case X509_V_ERR_CERT_HAS_EXPIRED:
          case X509_V_ERR_CERT_NOT_YET_VALID:
            outcome.error = "tls_certificate_expired";
            break;
          case X509_V_ERR_HOSTNAME_MISMATCH:
          case X509_V_ERR_IP_ADDRESS_MISMATCH:
            outcome.error = "tls_hostname_mismatch";
            break;
          case X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY:
          case X509_V_ERR_CERT_SIGNATURE_FAILURE:
          case X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT:
          case X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN:
          case X509_V_ERR_UNABLE_TO_VERIFY_LEAF_SIGNATURE:
            outcome.error = "tls_untrusted_chain";
            break;
          default:
            outcome.error = "tls_certificate_invalid";
            break;
        }
      } else {
        outcome.error = "tls_handshake_failed";
      }
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
      CloseSocket(socket_handle);
      return outcome;
    }
  }
  const auto send_bytes = [&](const std::string& data) {
    if (ssl != nullptr) {
      std::size_t offset=0;while(offset<data.size()){int size=SSL_write(ssl,data.data()+offset,static_cast<int>(std::min<std::size_t>(data.size()-offset,16384)));if(size<=0)return false;offset+=size;}return true;
    }
    return SendAll(socket_handle, data);
  };
  bool timed_out = false;
  bool cancelled = false;
  const auto read_some = [&](char* buffer, int size) -> int {
    if (spec.cancelled && spec.cancelled()) {
      cancelled = true;
      return -2;
    }
    const long long left = remaining_ms();
    if (left <= 0) {
      timed_out = true;
      return -2;
    }
    // The socket timeout is refreshed from the remaining budget so a server
    // that trickles bytes still hits the wall-clock deadline. A cancellable
    // request uses small receive slices so an already-blocked recv can notice
    // the flag instead of waiting for the full timeout.
    const long long socket_budget =
        spec.cancelled ? std::min<long long>(left, 100) : left;
    SetTimeout(socket_handle,
               static_cast<uint32_t>(std::min<long long>(socket_budget, 600000)));
    const int received = ssl != nullptr ? SSL_read(ssl, buffer, size)
                                        : recv(socket_handle, buffer, size, 0);
    if (received <= 0 && spec.cancelled && spec.cancelled()) {
      cancelled = true;
      return -2;
    }
    // A receive timeout in a short cancellation poll is not the overall
    // deadline; loop and re-check the flag/budget.
    if (received <= 0 && spec.cancelled && remaining_ms() > 0) {
      bool poll_timeout = false;
      if (ssl != nullptr) {
        const int ssl_error = SSL_get_error(ssl, received);
        poll_timeout = ssl_error == SSL_ERROR_WANT_READ ||
                       ssl_error == SSL_ERROR_WANT_WRITE;
        if (ssl_error == SSL_ERROR_SYSCALL) {
#ifdef _WIN32
          const int socket_error = WSAGetLastError();
          poll_timeout = socket_error == WSAETIMEDOUT ||
                         socket_error == WSAEWOULDBLOCK;
#else
          poll_timeout = errno == EAGAIN || errno == EWOULDBLOCK;
#endif
        }
      } else if (received < 0) {
#ifdef _WIN32
        const int socket_error = WSAGetLastError();
        poll_timeout = socket_error == WSAETIMEDOUT ||
                       socket_error == WSAEWOULDBLOCK;
#else
        poll_timeout = errno == EAGAIN || errno == EWOULDBLOCK;
#endif
      }
      if (poll_timeout) return -1;
    }
    // The socket timeout is derived from the same budget, so a recv that
    // returns empty after the deadline is a timeout, not a closed peer.
    if (received <= 0 && remaining_ms() <= 0) {
      if (spec.cancelled && spec.cancelled())
        cancelled = true;
      else
        timed_out = true;
    }
    return received;
  };
  const auto recv_until = [&](const std::string& terminator,
                              std::string* buffer) {
    while (buffer->find(terminator) == std::string::npos) {
      if (buffer->size() > kMaxHead) {
        return false;
      }
      char chunk[8192];
      const int received = read_some(chunk, sizeof(chunk));
      if (received == -1) continue;
      if (received <= 0) {
        return false;
      }
      buffer->append(chunk, static_cast<std::size_t>(received));
    }
    return true;
  };
  const auto recv_exact = [&](std::size_t length, std::string* out) {
    out->clear();
    out->reserve(length);
    while (out->size() < length) {
      char chunk[8192];
      const std::size_t remaining = length - out->size();
      const int received =
          read_some(chunk, static_cast<int>(std::min(remaining, sizeof(chunk))));
      if (received == -1) continue;
      if (received <= 0) {
        return false;
      }
      out->append(chunk, static_cast<std::size_t>(received));
    }
    return true;
  };

  aquascope::http1::RequestHead head;
  head.method = spec.method;
  head.target = parts.path;
  head.version = "HTTP/1.1";
  head.headers = spec.headers;
  std::string host_header = parts.host;
  if ((secure && parts.port != 443) || (!secure && parts.port != 80)) {
    host_header.append(":").append(std::to_string(parts.port));
  }
  bool has_host = false;
  bool has_length = false;
  for (const auto& header : head.headers) {
    const std::string lowered = [&header] {
      std::string value = header.name;
      for (char& ch : value) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
      }
      return value;
    }();
    if (lowered == "host") {
      has_host = true;
    }
    if (lowered == "content-length") {
      has_length = true;
    }
  }
  if (!has_host) {
    head.headers.push_back({"Host", host_header});
  }
  if (!spec.body.empty() && !has_length) {
    head.headers.push_back({"Content-Length", std::to_string(spec.body.size())});
  }
  std::string wire = aquascope::http1::SerializeRequestHead(head);
  wire.append(spec.body);
  const bool sent = send_bytes(wire);
  if (!sent) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = "write_failed";
    return outcome;
  }
  std::string raw;
  if (!recv_until("\r\n\r\n", &raw)) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = cancelled ? "cancelled"
                              : timed_out ? "timeout" : "response_head_incomplete";
    return outcome;
  }
  const std::size_t head_end = raw.find("\r\n\r\n") + 4;
  aquascope::http1::ResponseHead response;
  std::size_t consumed = 0;
  std::string parse_error;
  if (aquascope::http1::ParseResponseHead(raw.substr(0, head_end), &consumed,
                                         &response, &parse_error) !=
      aquascope::http1::ParseStatus::kOk) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = parse_error.empty() ? "response_head_invalid" : parse_error;
    return outcome;
  }
  std::string body = raw.substr(head_end);
  auto framing = aquascope::http1::FramingFromHeaders(response.headers, true);
  if(spec.method=="HEAD"||response.status==204||response.status==304) {framing.kind=http1::BodyKind::kNone;body.clear();}
  if (framing.kind == aquascope::http1::BodyKind::kContentLength) {
    const std::size_t length = static_cast<std::size_t>(framing.length);
    if (length > body_limit) {
      outcome.error = "response_body_too_large";
    } else {
      std::string tail;
      if (body.size() < length) {
        if(recv_exact(length-body.size(),&tail))body.append(tail);
        else outcome.error = cancelled ? "cancelled"
                                      : timed_out ? "timeout"
                                                  : "response_body_incomplete";
      }
      body = body.substr(0, length);
    }
  } else if (framing.kind == aquascope::http1::BodyKind::kUntilClose) {
    // A response without Content-Length or chunked coding is delimited by the
    // peer closing. Read to EOF while enforcing the same body ceiling; do not
    // return just the bytes that happened to share the head packet.
    if (body.size() > body_limit) {
      outcome.error = "response_body_too_large";
    }
    while (outcome.error.empty()) {
      char chunk[8192];
      const int received = read_some(chunk, sizeof(chunk));
      if (received == -1) continue;
      if (received == 0) break;
      if (received < 0) {
        outcome.error = cancelled ? "cancelled"
                                  : timed_out ? "timeout"
                                              : "response_body_incomplete";
        break;
      }
      body.append(chunk, static_cast<std::size_t>(received));
      if (body.size() > body_limit) {
        outcome.error = "response_body_too_large";
        break;
      }
    }
  } else if (framing.kind == aquascope::http1::BodyKind::kChunked) {
    while (true) {
      const auto decoded = aquascope::http1::DecodeChunked(body);
      if (decoded.status == aquascope::http1::ParseStatus::kOk) {
        body = ChunkedPayload(decoded.raw);
        break;
      }
      if (decoded.status == aquascope::http1::ParseStatus::kInvalid) {
        outcome.error = "response_chunked_invalid";
        break;
      }
      char chunk[8192];
      const int received = read_some(chunk, sizeof(chunk));
      if (received == -1) continue;
      if (received <= 0) {
        outcome.error = cancelled ? "cancelled"
                                  : timed_out ? "timeout"
                                              : "response_chunked_incomplete";
        break;
      }
      body.append(chunk, static_cast<std::size_t>(received));
      if (body.size() > body_limit) {
        outcome.error = "response_body_too_large";
        break;
      }
    }
  }
  if (ssl != nullptr) {
    SSL_shutdown(ssl);
    SSL_free(ssl);
    SSL_CTX_free(ssl_context);
  }
  CloseSocket(socket_handle);
  if (!outcome.error.empty()) {
    return outcome;
  }
  outcome.ok = true;
  outcome.status = response.status;
  outcome.reason = response.reason;
  outcome.headers = response.headers;
  outcome.body = body;
  outcome.elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  return outcome;
}

namespace {

std::string LowerHeaderName(std::string value) {
  for (char& ch : value)
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  return value;
}

std::string ResolveRedirectUrl(const std::string& base,
                               const std::string& location) {
  const UrlParts current = ParseUrl(base);
  if (location.rfind("http://", 0) == 0 ||
      location.rfind("https://", 0) == 0)
    return location;
  if (location.rfind("//", 0) == 0) return current.scheme + ":" + location;
  const std::size_t scheme_end = base.find("://");
  const std::size_t path_start = base.find('/', scheme_end + 3);
  const std::string origin =
      path_start == std::string::npos ? base : base.substr(0, path_start);
  if (!location.empty() && location[0] == '/') return origin + location;
  const std::string base_path =
      path_start == std::string::npos ? "/" : base.substr(path_start);
  const std::size_t slash = base_path.rfind('/');
  return origin + base_path.substr(0, slash + 1) + location;
}

}  // namespace

HttpOutcome ExecuteHttp(const HttpSpec& spec) {
  if (!spec.follow_redirects) return ExecuteHttpOnce(spec);
  if (spec.scope != OutboundScope::kLocalNetwork) {
    // Untrusted callers keep the no-follow guarantee even if they set the
    // flag by mistake.
    HttpSpec strict = spec;
    strict.follow_redirects = false;
    return ExecuteHttpOnce(strict);
  }
  const auto started = std::chrono::steady_clock::now();
  const uint32_t budget = spec.timeout_ms == 0 ? 5000 : spec.timeout_ms;
  const int max_hops = std::max(
      0, std::min(spec.max_redirects, kMaxRedirectHops));
  HttpSpec current = spec;
  for (int hop = 0; hop <= max_hops; ++hop) {
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                             std::chrono::steady_clock::now() - started)
                             .count();
    if (elapsed >= budget) {
      HttpOutcome timeout;
      timeout.error = "timeout";
      return timeout;
    }
    current.timeout_ms = static_cast<uint32_t>(budget - elapsed);
    HttpOutcome outcome = ExecuteHttpOnce(current);
    if (!outcome.ok || (outcome.status != 301 && outcome.status != 302 &&
                        outcome.status != 303 && outcome.status != 307 &&
                        outcome.status != 308))
      return outcome;
    if (hop == max_hops) {
      outcome.error = "redirect_limit";
      outcome.ok = false;
      return outcome;
    }
    const std::string location = HeaderValue(outcome.headers, "Location");
    if (location.empty()) return outcome;
    const std::string next_url = ResolveRedirectUrl(current.url, location);
    const UrlParts next = ParseUrl(next_url);
    const UrlParts before = ParseUrl(current.url);
    if (!next.valid || (next.scheme != "http" && next.scheme != "https")) {
      outcome.ok = false;
      outcome.error = "redirect_scheme_rejected";
      return outcome;
    }
    if (before.scheme == "https" && next.scheme != "https") {
      outcome.ok = false;
      outcome.error = "redirect_downgrade_rejected";
      return outcome;
    }
    const std::string next_origin = next.scheme + "://" + next.host + ":" +
                                    std::to_string(next.port);
    const std::string current_origin =
        before.scheme + "://" + before.host + ":" +
        std::to_string(before.port);
    const bool cross_origin = next_origin != current_origin;
    current.url = next_url;
    if (cross_origin) {
      current.headers.erase(
          std::remove_if(current.headers.begin(), current.headers.end(),
                         [](const http1::Header& header) {
                           const auto name = LowerHeaderName(header.name);
                           return name == "authorization" ||
                                  name == "cookie" ||
                                  name == "proxy-authorization";
                         }),
          current.headers.end());
    }
    if (outcome.status == 303 ||
        ((outcome.status == 301 || outcome.status == 302) &&
         current.method != "GET" && current.method != "HEAD")) {
      current.method = "GET";
      current.body.clear();
      current.headers.erase(
          std::remove_if(current.headers.begin(), current.headers.end(),
                         [](const http1::Header& header) {
                           const auto name = LowerHeaderName(header.name);
                           return name == "content-length" ||
                                  name == "content-type";
                         }),
          current.headers.end());
    }
  }
  HttpOutcome unreachable;
  unreachable.error = "redirect_limit";
  return unreachable;
}

WsOutcome ExecuteWebSocket(const std::string& url,
                           const std::vector<std::string>& send_messages,
                           uint32_t timeout_ms, const std::string& ca_directory,
                           const std::string& ca_pem, OutboundScope scope) {
  WsOutcome outcome; const auto parts=ParseUrl(url);
  if(!parts.valid || (parts.scheme!="ws" && parts.scheme!="wss")) {outcome.error="invalid_ws_url";return outcome;}
  std::string pinned_address;
  if(!ResolveAllowedAddress(parts.host,parts.port,scope,&pinned_address,
                            &outcome.error)) return outcome;
  auto stream=net::Stream::ConnectResolved(pinned_address,parts.port,
                                           &outcome.error,timeout_ms);
  if(!stream) return outcome;
  if(parts.scheme=="wss" && !stream->StartClientTls(parts.host,ca_pem,&outcome.error,false,ca_directory)) return outcome;
  unsigned char nonce[16]; if(RAND_bytes(nonce,sizeof(nonce))!=1){outcome.error="ws_random_failed";return outcome;}
  unsigned char encoded[25]; EVP_EncodeBlock(encoded,nonce,sizeof(nonce)); const std::string key(reinterpret_cast<char*>(encoded));
  const auto expected=streams::WsHandshake({{"Upgrade","websocket"},{"Connection","Upgrade"},{"Sec-WebSocket-Key",key},{"Sec-WebSocket-Version","13"}});
  if(!stream->Write("GET "+parts.path+" HTTP/1.1\r\nHost: "+parts.host+":"+std::to_string(parts.port)+"\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "+key+"\r\nSec-WebSocket-Version: 13\r\n\r\n")){outcome.error="ws_handshake_write_failed";return outcome;}
  std::string head; http1::ResponseHead response; std::size_t used;
  if(!stream->Head(&head)||http1::ParseResponseHead(head,&used,&response,&outcome.error)!=http1::ParseStatus::kOk){outcome.error="ws_handshake_incomplete";return outcome;}
  outcome.status=response.status;
  if(response.status!=101 || HeaderValue(response.headers,"Sec-WebSocket-Accept")!=expected.accept_key){outcome.error="ws_upgrade_rejected";return outcome;}
  auto send_frame=[&](unsigned opcode,const std::string& bytes){
    if(bytes.size()>kMaxBodyBytes)return false;
    unsigned char mask[4]; if(RAND_bytes(mask,4)!=1)return false;
    std::string frame(1,static_cast<char>(0x80|opcode));
    if(bytes.size()<126)frame+=static_cast<char>(0x80|bytes.size());
    else if(bytes.size()<=65535){frame+=static_cast<char>(0xfe);frame+=static_cast<char>(bytes.size()>>8);frame+=static_cast<char>(bytes.size());}
    else{frame+=static_cast<char>(0xff);for(int shift=56;shift>=0;shift-=8)frame+=static_cast<char>(static_cast<uint64_t>(bytes.size())>>shift);}
    frame.append(reinterpret_cast<char*>(mask),4);
    for(std::size_t i=0;i<bytes.size();++i)frame+=static_cast<char>(static_cast<unsigned char>(bytes[i])^mask[i%4]);
    return stream->Write(frame);
  };
  streams::WsParser parser; parser.SetClientMode(true); streams::WsMessageAssembler assembler;
  for(const auto& message:send_messages){
    if(!send_frame(1,message)){outcome.error="ws_write_failed";return outcome;}
    bool received=false;
    while(!received){char bytes[16384];int n=stream->Read(bytes,sizeof(bytes));if(n<=0){outcome.error="ws_read_failed";return outcome;}
      std::vector<streams::WsFrame> frames;
      if(parser.Feed(std::string(bytes,n),&frames,&outcome.error)==streams::WsParseStatus::kInvalid)return outcome;
      for(const auto& frame:frames){
        if(frame.opcode==streams::WsOpcode::kPing){if(!send_frame(10,frame.payload)){outcome.error="ws_write_failed";return outcome;}continue;}
        if(frame.opcode==streams::WsOpcode::kPong)continue;
        if(frame.opcode==streams::WsOpcode::kClose){outcome.error="ws_closed";return outcome;}
        streams::WsMessage joined;
        if(assembler.Add(frame,&joined,&outcome.error)){outcome.messages.push_back(joined.payload);received=true;}
        else if(!outcome.error.empty())return outcome;
      }
    }
  }
  send_frame(8,""); outcome.ok=true;return outcome;
}

}  // namespace aquascope::tools
