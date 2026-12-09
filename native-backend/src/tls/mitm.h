#ifndef AQUASCOPE_TLS_MITM_H
#define AQUASCOPE_TLS_MITM_H

#include <cstdint>
#include <string>
#include <vector>
#include <functional>

#include "cert_authority.h"

namespace aquascope::tls {

struct MitmOptions {
  bool verify_upstream = true;
  std::string upstream_ca_pem;
  std::vector<std::string> alpn_protocols;
  std::function<intptr_t(const std::string&, int)> connect_upstream;
};

struct MitmResult {
  TlsStatus status = TlsStatus::kOk;
  std::string error;
  bool relayed = false;
  std::string alpn;
  uint64_t client_to_upstream = 0;
  uint64_t upstream_to_client = 0;
};

class MitmServer {
 public:
  MitmServer(CertificateAuthority* authority, MitmOptions options);

  bool decrypt_available() const;
  MitmResult Handle(intptr_t client_socket, const std::string& host,
                    int upstream_port, const std::string& initial_client_bytes);

 private:
  CertificateAuthority* authority_ = nullptr;
  MitmOptions options_;
};

}  // namespace aquascope::tls

#endif
