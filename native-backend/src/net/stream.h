#ifndef AQUASCOPE_NET_STREAM_H
#define AQUASCOPE_NET_STREAM_H
#include <memory>
#include <string>

#include "../tls/cert_authority.h"
#include "../tls/client_cert.h"
#include "upstream.h"
struct ssl_st;
struct ssl_ctx_st;
namespace aquascope::net {
bool ConfigureClientTrust(ssl_ctx_st* context, const std::string& directory,
                          const std::string& pem, std::string* error);
// Production transport adapter shared by cleartext, TLS and HTTP/2 dispatch.
class Stream {
 public:
  explicit Stream(SocketHandle socket, bool owned = false);
  ~Stream();
  Stream(const Stream&) = delete;
  Stream& operator=(const Stream&) = delete;
  static std::unique_ptr<Stream> Connect(const std::string& host, uint16_t port,
                                         std::string* error,
                                         uint32_t timeout_ms = 10000);
  // Connects to one already-resolved numeric address without a second DNS
  // lookup, keeping SNI/Host based on `sni_host`. The address must have been
  // classified by the caller. Returns null with a stable token in `error`.
  static std::unique_ptr<Stream> ConnectResolved(const std::string& address,
                                                 uint16_t port,
                                                 std::string* error,
                                                 uint32_t timeout_ms = 10000);
  bool StartClientTls(const std::string& host, const std::string& ca_pem,
                      std::string* error, bool http2 = false,
                      const std::string& ca_directory = "",
                      const tls::ClientCertificate* certificate = nullptr);
  bool StartServerTls(tls::CertificateAuthority* authority,
                      const std::string& host, bool http2, std::string* error,
                      const std::string& client_ca_pem = "");
  bool SetCertificate(const std::string& host);
  int Read(char* data, std::size_t count);
  int ReadRaw(char* data, std::size_t count);
  // True when the last Read failure was a transient want-read/write or a
  // socket timeout/interrupt. Any other failure (reset, abort, TLS fatal
  // alert) must be treated as a dead connection instead of retried forever.
  bool LastReadRetryable() const;
  int LastReadError() const { return last_read_error_; }
  int WriteRaw(const char* data, std::size_t count);
  bool Write(const std::string& data);
  bool Exact(std::size_t count, std::string* output);
  bool Head(std::string* output, std::size_t limit = 256u * 1024u);
  bool Line(std::string* output);
  void PutBack(std::string bytes);
  std::string Protocol() const;
  bool Ready(uint32_t timeout_ms) const;
  SocketHandle socket() const { return socket_; }
  // Fail-open support for the intercepted server handshake. While capturing,
  // every byte the client sends is retained so the caller can replay the
  // ClientHello to the origin when the handshake fails before we answered.
  // Alert records we would emit are dropped instead of aborting the client, and
  // once any handshake byte reaches the client a replay is no longer possible.
  void BeginServerHandshakeCapture();
  std::string TakeServerHandshakeBytes();
  bool WroteServerHandshakeBytes() const { return wrote_server_handshake_; }
  // Drops the TLS state and keeps the socket, turning the stream back into the
  // raw byte transport used for passthrough.
  void DropTls();
  // Transport-BIO plumbing; public because the BIO callbacks are free
  // functions in stream.cpp.
  void RecordHandshakeBytes(const char* data, int length);
  bool SuppressAlertRecord(const char* data, int length);

 private:
  bool capturing_handshake_ = false;
  bool suppress_alerts_ = false;
  bool wrote_server_handshake_ = false;
  std::string handshake_bytes_;
  SocketHandle socket_;
  bool owned_;
  ssl_st* ssl_ = nullptr;
  ssl_ctx_st* context_ = nullptr;
  tls::CertificateAuthority* authority_ = nullptr;
  std::string input_;
  std::string application_input_;
  int last_read_error_ = 0;
  int last_ssl_error_ = 0;
};
}  // namespace aquascope::net
#endif
