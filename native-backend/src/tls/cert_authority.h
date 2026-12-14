#ifndef AQUASCOPE_TLS_CERT_AUTHORITY_H
#define AQUASCOPE_TLS_CERT_AUTHORITY_H

#include <cstdint>
#include <memory>
#include <string>

namespace aquascope::tls {

enum class TlsStatus {
  kOk = 0,
  kInvalidCa = 1,
  kIssueFailed = 2,
  kCacheMiss = 3,
  kHandshakeFailed = 4,
  kRelayOnly = 5,
};

struct CertificateMaterial {
  std::string cert_pem;
  std::string key_pem;
  int64_t not_after_ms = 0;
  std::string sha256;
};

struct AuthorityInfo {
  std::string subject, issuer, valid_from, valid_to, sha256;
  bool is_ca = false;
  bool valid_now = false;
};

class CertificateAuthority {
 public:
  CertificateAuthority();
  ~CertificateAuthority();

  CertificateAuthority(const CertificateAuthority&) = delete;
  CertificateAuthority& operator=(const CertificateAuthority&) = delete;

  bool Generate(std::string* error);
  bool GenerateToFiles(const std::string& cert_path,
                       const std::string& key_path, std::string* error);
  bool Load(const std::string& cert_pem, const std::string& key_pem,
            std::string* error);
  bool LoadFromFiles(const std::string& cert_path,
                     const std::string& key_path, std::string* error);
  bool Valid() const;

  TlsStatus Issue(const std::string& host, bool ip_san,
                  CertificateMaterial* out, std::string* error);
  TlsStatus IssueClient(const std::string& host, CertificateMaterial* out,
                        std::string* error);
  TlsStatus IssueCached(const std::string& host, bool ip_san,
                        CertificateMaterial* out, std::string* error);
  void Rotate();

  std::string CaSha256() const;
  // Public CA certificate in PEM, used to send the full chain during the
  // intercepted TLS handshake. Never contains the private key.
  std::string CaPem() const;
  AuthorityInfo Info() const;
  bool ExportMaterial(CertificateMaterial* out, std::string* error) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

const char* TlsStatusString(TlsStatus status);

}  // namespace aquascope::tls

#endif
