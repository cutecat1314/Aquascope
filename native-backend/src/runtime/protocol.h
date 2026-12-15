#ifndef AQUASCOPE_RUNTIME_PROTOCOL_H
#define AQUASCOPE_RUNTIME_PROTOCOL_H
#include <atomic>
#include <functional>
#include <memory>

#include "../interceptors/chain.h"
#include "../net/stream.h"
namespace aquascope::runtime {
// Origin legs negotiated with ALPN h2 outlive a single exchange. The pool keeps
// the TCP/TLS handshake and the HTTP/2 preface/SETTINGS round trip out of the
// per-request path. It is shared by every worker of one capture session, so it
// is owned through a shared_ptr that ProtocolOptions copies point at.
class UpstreamH2Pool;
std::shared_ptr<UpstreamH2Pool> MakeUpstreamH2Pool();
void ClearUpstreamH2Pool(UpstreamH2Pool* pool);
// Number of idle-or-active legs currently retained for one origin key. Used
// by pool-cap tests; zero for untracked overflow connections.
std::size_t UpstreamH2PoolRetained(UpstreamH2Pool* pool,
                                   const std::string& key);
// Sum of retained legs whose key is exactly `https://authority` or carries a
// policy suffix such as `|client-cert`.
std::size_t UpstreamH2PoolRetainedForOrigin(UpstreamH2Pool* pool,
                                            const std::string& authority);
struct ProtocolOptions {
  tls::CertificateAuthority* authority = nullptr;
  bool enable_ssl = true;
  bool http2 = true;
  uint32_t epoch = 1;
  std::string upstream_ca_pem;
  std::string upstream_ca_directory;
  std::function<bool(const std::string&)> decrypt_host;
  // Fail-open hooks. `tls_fallback` reports a degraded intercepted handshake
  // (host, reason) so it can be queried and never passes for decryption;
  // `tls_passthrough` remembers hosts whose certificate the client rejected, so
  // later connections to them are tunneled raw instead of retrying the MITM.
  std::function<void(const std::string&, const std::string&)> tls_fallback;
  std::function<bool(const std::string&)> tls_passthrough;
  std::shared_ptr<tls::ClientCertMatcher> client_certificates;
  std::function<std::unique_ptr<net::Stream>(const std::string&, uint16_t,
                                             std::string*)>
      connect;
  std::shared_ptr<UpstreamH2Pool> h2_pool;
};
struct ProtocolCapture {
  std::function<uint64_t()> next_id;
  std::function<void(const interceptors::Exchange&)> begin;
  std::function<void(const interceptors::Exchange&)> complete;
  std::function<void(uint64_t)> end;
  std::function<void(uint64_t, uint32_t, const std::string&)> bytes;
  std::function<void(uint64_t, uint32_t, const std::string&, uint32_t)> frame;
};
class ProtocolSession {
 public:
  ProtocolSession(interceptors::InterceptorChain* chain,
                  ProtocolOptions options, ProtocolCapture capture,
                  const std::atomic<bool>* running);
  bool Handle(net::Stream& client, std::string* error);

 private:
  bool Http(net::Stream& client, const std::string& scheme,
            const std::string& authority, std::string* error);
  bool H2(net::Stream& client, const std::string& scheme, std::string* error);
  bool Exchange(
      net::Stream* client, http1::RequestHead request, std::string body,
      const std::string& scheme, interceptors::Exchange* exchange,
      std::string* error,
      std::function<bool(const interceptors::Exchange&)> stream_head = {},
      std::function<bool(const std::string&)> stream_bytes = {},
      const std::string& url_override = std::string(),
      bool request_head_intercepted = false);
  bool Tunnel(net::Stream& client, const std::string& host, uint16_t port,
              bool tls_upstream, std::string* error,
              const std::string& prefix = std::string(),
              const std::string& degraded = std::string());
  bool Pump(net::Stream& client, net::Stream& upstream, uint64_t id,
            const std::string& kind, std::string* error);
  std::unique_ptr<net::Stream> Connect(const std::string& host, uint16_t port,
                                       std::string* error);
  interceptors::InterceptorChain* chain_;
  ProtocolOptions options_;
  ProtocolCapture capture_;
  const std::atomic<bool>* running_;
};
}  // namespace aquascope::runtime
#endif
