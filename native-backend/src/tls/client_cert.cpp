#include "client_cert.h"

#include "../storage/sha256.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>

#include <algorithm>
#include <cctype>
#include <regex>

namespace aquascope::tls {
namespace {

std::string CertPem(X509* cert) {
  BIO* bio = BIO_new(BIO_s_mem());
  if (bio == nullptr) {
    return {};
  }
  std::string pem;
  if (PEM_write_bio_X509(bio, cert) == 1) {
    char* data = nullptr;
    const long length = BIO_get_mem_data(bio, &data);
    if (length > 0 && data != nullptr) {
      pem.assign(data, static_cast<std::size_t>(length));
    }
  }
  BIO_free(bio);
  return pem;
}

std::string KeyPem(EVP_PKEY* key) {
  BIO* bio = BIO_new(BIO_s_mem());
  if (bio == nullptr) {
    return {};
  }
  std::string pem;
  if (PEM_write_bio_PrivateKey(bio, key, nullptr, nullptr, 0, nullptr,
                               nullptr) == 1) {
    char* data = nullptr;
    const long length = BIO_get_mem_data(bio, &data);
    if (length > 0 && data != nullptr) {
      pem.assign(data, static_cast<std::size_t>(length));
    }
  }
  BIO_free(bio);
  return pem;
}

X509* PemToCert(const std::string& pem) {
  BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
  X509* cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
  BIO_free(bio);
  return cert;
}

EVP_PKEY* PemToKey(const std::string& pem) {
  BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
  EVP_PKEY* key = PEM_read_bio_PrivateKey(bio, nullptr, nullptr, nullptr);
  BIO_free(bio);
  return key;
}

std::string Fingerprint(X509* cert) {
  unsigned char* der = nullptr;
  const int length = i2d_X509(cert, &der);
  std::string hash;
  if (length > 0 && der != nullptr) {
    hash = crypto::Sha256Hex(der, static_cast<std::size_t>(length));
  }
  OPENSSL_free(der);
  return hash;
}

bool IsPasswordError() {
  const unsigned long code = ERR_peek_last_error();
  if (code == 0) {
    return false;
  }
  const char* reason = ERR_reason_error_string(code);
  if (reason == nullptr) {
    return false;
  }
  const std::string text(reason);
  return text.find("mac verify failure") != std::string::npos ||
         text.find("invalid password") != std::string::npos ||
         text.find("bad decrypt") != std::string::npos;
}

ClientCertResult Failure(ClientCertStatus status, const char* error) {
  ClientCertResult result;
  result.status = status;
  result.error = error;
  return result;
}

std::string EscapePattern(const std::string& pattern) {
  static const std::string kSpecial = R"(.^$|()[]{}+\)";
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

}  // namespace

const char* ClientCertStatusString(ClientCertStatus status) {
  switch (status) {
    case ClientCertStatus::kOk:
      return "ok";
    case ClientCertStatus::kBadPassword:
      return "bad_password";
    case ClientCertStatus::kInvalidPkcs12:
      return "invalid_pkcs12";
    case ClientCertStatus::kMissingKey:
      return "missing_key";
    case ClientCertStatus::kInvalidChain:
      return "invalid_chain";
    case ClientCertStatus::kInvalidArgument:
      return "invalid_argument";
    default:
      return "unknown";
  }
}

ClientCertResult ImportPkcs12(const std::string& der,
                              const std::string& password) {
  if (der.empty()) {
    return Failure(ClientCertStatus::kInvalidArgument, "empty_input");
  }
  BIO* bio = BIO_new_mem_buf(der.data(), static_cast<int>(der.size()));
  PKCS12* p12 = d2i_PKCS12_bio(bio, nullptr);
  BIO_free(bio);
  if (p12 == nullptr) {
    ERR_clear_error();
    return Failure(ClientCertStatus::kInvalidPkcs12, "invalid_pkcs12");
  }

  EVP_PKEY* key = nullptr;
  X509* cert = nullptr;
  STACK_OF(X509)* chain = nullptr;
  const int parsed = PKCS12_parse(p12, password.c_str(), &key, &cert, &chain);
  if (parsed != 1) {
    const bool password_error = IsPasswordError();
    ERR_clear_error();
    PKCS12_free(p12);
    EVP_PKEY_free(key);
    X509_free(cert);
    if (chain != nullptr) {
      sk_X509_pop_free(chain, X509_free);
    }
    return Failure(password_error ? ClientCertStatus::kBadPassword
                                  : ClientCertStatus::kInvalidPkcs12,
                   password_error ? "bad_password" : "invalid_pkcs12");
  }
  PKCS12_free(p12);

  if (cert == nullptr || key == nullptr) {
    EVP_PKEY_free(key);
    X509_free(cert);
    if (chain != nullptr) {
      sk_X509_pop_free(chain, X509_free);
    }
    return Failure(ClientCertStatus::kMissingKey, "missing_key");
  }
  if (X509_check_private_key(cert, key) != 1) {
    EVP_PKEY_free(key);
    X509_free(cert);
    if (chain != nullptr) {
      sk_X509_pop_free(chain, X509_free);
    }
    return Failure(ClientCertStatus::kInvalidChain, "key_mismatch");
  }

  ClientCertResult result;
  result.status = ClientCertStatus::kOk;
  result.certificate.cert_pem = CertPem(cert);
  result.certificate.key_pem = KeyPem(key);
  result.certificate.fingerprint = Fingerprint(cert);
  result.has_private_key = !result.certificate.key_pem.empty();
  if (chain != nullptr) {
    for (int index = 0; index < sk_X509_num(chain); ++index) {
      X509* item = sk_X509_value(chain, index);
      const std::string pem = CertPem(item);
      if (!pem.empty()) {
        result.certificate.chain_pem.push_back(pem);
      }
    }
    sk_X509_pop_free(chain, X509_free);
  }
  X509_free(cert);
  EVP_PKEY_free(key);
  if (result.certificate.cert_pem.empty() || result.certificate.key_pem.empty()) {
    return Failure(ClientCertStatus::kMissingKey, "missing_key");
  }
  return result;
}

ClientCertResult ImportPem(const std::string& cert_pem,
                           const std::string& key_pem,
                           const std::vector<std::string>& chain_pem) {
  if (cert_pem.empty()) {
    return Failure(ClientCertStatus::kInvalidArgument, "empty_certificate");
  }
  X509* cert = PemToCert(cert_pem);
  if (cert == nullptr) {
    ERR_clear_error();
    return Failure(ClientCertStatus::kInvalidChain, "invalid_certificate");
  }
  ClientCertResult result;
  result.certificate.cert_pem = CertPem(cert);
  result.certificate.fingerprint = Fingerprint(cert);
  for (const std::string& pem : chain_pem) {
    X509* chain_cert = PemToCert(pem);
    if (chain_cert == nullptr) {
      X509_free(cert);
      ERR_clear_error();
      return Failure(ClientCertStatus::kInvalidChain, "invalid_chain");
    }
    result.certificate.chain_pem.push_back(CertPem(chain_cert));
    X509_free(chain_cert);
  }

  if (key_pem.empty()) {
    X509_free(cert);
    result.status = ClientCertStatus::kMissingKey;
    result.error = "missing_key";
    result.has_private_key = false;
    return result;
  }
  EVP_PKEY* key = PemToKey(key_pem);
  if (key == nullptr) {
    X509_free(cert);
    ERR_clear_error();
    return Failure(ClientCertStatus::kMissingKey, "invalid_key");
  }
  if (X509_check_private_key(cert, key) != 1) {
    EVP_PKEY_free(key);
    X509_free(cert);
    return Failure(ClientCertStatus::kInvalidChain, "key_mismatch");
  }
  result.certificate.key_pem = KeyPem(key);
  result.has_private_key = !result.certificate.key_pem.empty();
  EVP_PKEY_free(key);
  X509_free(cert);
  result.status = ClientCertStatus::kOk;
  return result;
}

std::string ExportPkcs12(const ClientCertificate& certificate,
                         const std::string& password, const std::string& alias,
                         ClientCertStatus* status) {
  if (status != nullptr) {
    *status = ClientCertStatus::kInvalidArgument;
  }
  if (certificate.cert_pem.empty() || certificate.key_pem.empty()) {
    return {};
  }
  X509* cert = PemToCert(certificate.cert_pem);
  EVP_PKEY* key = PemToKey(certificate.key_pem);
  if (cert == nullptr || key == nullptr) {
    X509_free(cert);
    EVP_PKEY_free(key);
    ERR_clear_error();
    return {};
  }
  STACK_OF(X509)* chain = sk_X509_new_null();
  for (const std::string& pem : certificate.chain_pem) {
    X509* item = PemToCert(pem);
    if (item != nullptr) {
      sk_X509_push(chain, item);
    }
  }
  const char* alias_text = alias.empty() ? nullptr : alias.c_str();
  PKCS12* p12 = PKCS12_create(password.c_str(), alias_text, key, cert, chain, 0,
                              0, 0, 0, 0);
  if (p12 == nullptr) {
    ERR_clear_error();
    sk_X509_pop_free(chain, X509_free);
    X509_free(cert);
    EVP_PKEY_free(key);
    return {};
  }
  BIO* bio = BIO_new(BIO_s_mem());
  std::string der;
  if (i2d_PKCS12_bio(bio, p12) == 1) {
    char* data = nullptr;
    const long length = BIO_get_mem_data(bio, &data);
    if (length > 0 && data != nullptr) {
      der.assign(data, static_cast<std::size_t>(length));
    }
  }
  BIO_free(bio);
  PKCS12_free(p12);
  sk_X509_pop_free(chain, X509_free);
  X509_free(cert);
  EVP_PKEY_free(key);
  if (der.empty()) {
    return {};
  }
  if (status != nullptr) {
    *status = ClientCertStatus::kOk;
  }
  return der;
}

std::string ExportPrivateKeyPem(const ClientCertificate& certificate,
                                ClientCertStatus* status) {
  if (status != nullptr) {
    *status = certificate.key_pem.empty() ? ClientCertStatus::kMissingKey
                                          : ClientCertStatus::kOk;
  }
  return certificate.key_pem;
}

bool HostMatchesPattern(const std::string& pattern, const std::string& host) {
  if (pattern.empty() || host.empty()) {
    return false;
  }
  if (pattern == "*") {
    return true;
  }
  try {
    const std::regex expression(EscapePattern(pattern),
                                std::regex::ECMAScript | std::regex::icase);
    return std::regex_match(host, expression);
  } catch (const std::regex_error&) {
    return pattern == host;
  }
}

void ClientCertMatcher::Add(std::string pattern, ClientCertificate certificate) {
  entries_.emplace_back(std::move(pattern), std::move(certificate));
}

bool ClientCertMatcher::Match(const std::string& host, ClientCertificate* out,
                              std::string* pattern) const {
  for (const auto& entry : entries_) {
    if (!HostMatchesPattern(entry.first, host)) {
      continue;
    }
    if (out != nullptr) {
      *out = entry.second;
    }
    if (pattern != nullptr) {
      *pattern = entry.first;
    }
    return true;
  }
  return false;
}

std::size_t ClientCertMatcher::Size() const { return entries_.size(); }

}  // namespace aquascope::tls
