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
  int WriteRaw(const char* data, std::size_t count);
  bool Write(const std::string& data);
  bool Exact(std::size_t count, std::string* output);
  bool Head(std::string* output, std::size_t limit = 256u * 1024u);
  bool Line(std::string* output);
  void PutBack(std::string bytes);
  std::string Protocol() const;
  bool Ready(uint32_t timeout_ms) const;
  SocketHandle socket() const { return socket_; }

 private:
  SocketHandle socket_;
  bool owned_;
  ssl_st* ssl_ = nullptr;
  ssl_ctx_st* context_ = nullptr;
  tls::CertificateAuthority* authority_ = nullptr;
  std::string input_;
  std::string application_input_;
};
}  // namespace aquascope::net
#endif
