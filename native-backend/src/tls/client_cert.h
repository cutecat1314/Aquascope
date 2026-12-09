#ifndef AQUASCOPE_TLS_CLIENT_CERT_H
#define AQUASCOPE_TLS_CLIENT_CERT_H

#include <cstddef>
#include <string>
#include <vector>

namespace aquascope::tls {

enum class ClientCertStatus {
  kOk = 0,
  kBadPassword = 1,
  kInvalidPkcs12 = 2,
  kMissingKey = 3,
  kInvalidChain = 4,
  kInvalidArgument = 5,
};

struct ClientCertificate {
  std::string cert_pem;
  std::string key_pem;
  std::vector<std::string> chain_pem;
  std::string fingerprint;
};

struct ClientCertResult {
  ClientCertStatus status = ClientCertStatus::kOk;
  std::string error;
  ClientCertificate certificate;
  bool has_private_key = false;
};

ClientCertResult ImportPkcs12(const std::string& der,
                              const std::string& password);
ClientCertResult ImportPem(const std::string& cert_pem,
                           const std::string& key_pem,
                           const std::vector<std::string>& chain_pem = {});
std::string ExportPkcs12(const ClientCertificate& certificate,
                         const std::string& password, const std::string& alias,
                         ClientCertStatus* status);
std::string ExportPrivateKeyPem(const ClientCertificate& certificate,
                                ClientCertStatus* status);

bool HostMatchesPattern(const std::string& pattern, const std::string& host);

class ClientCertMatcher {
 public:
  void Add(std::string pattern, ClientCertificate certificate);
  bool Match(const std::string& host, ClientCertificate* out,
             std::string* pattern) const;
  std::size_t Size() const;

 private:
  std::vector<std::pair<std::string, ClientCertificate>> entries_;
};

const char* ClientCertStatusString(ClientCertStatus status);

}  // namespace aquascope::tls

#endif