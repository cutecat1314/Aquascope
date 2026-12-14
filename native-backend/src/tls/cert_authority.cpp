#include "cert_authority.h"

#include "../storage/atomic_file.h"
#include "../storage/sha256.h"

#include <openssl/asn1.h>
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <chrono>
#include <cstring>
#include <ctime>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace aquascope::tls {
namespace {

int64_t NowMillis() {
  return static_cast<int64_t>(
      std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::system_clock::now().time_since_epoch())
          .count());
}

std::string LastError() {
  const unsigned long code = ERR_get_error();
  if (code == 0) {
    return "openssl_error";
  }
  char buffer[256];
  ERR_error_string_n(code, buffer, sizeof(buffer));
  return buffer;
}

EVP_PKEY* MakeKey() { return EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "P-256"); }

void AddExtension(X509* cert, int nid, const std::string& value) {
  X509_EXTENSION* extension =
      X509V3_EXT_conf_nid(nullptr, nullptr, nid, value.c_str());
  if (extension != nullptr) {
    X509_add_ext(cert, extension, -1);
    X509_EXTENSION_free(extension);
  }
}

bool AddTimeRange(X509* cert, int64_t not_after_ms, int64_t* out_ms) {
  if (X509_gmtime_adj(X509_getm_notBefore(cert), -3600) == nullptr ||
      X509_gmtime_adj(X509_getm_notAfter(cert),
                      static_cast<long>((not_after_ms - NowMillis()) / 1000)) ==
          nullptr) {
    return false;
  }
  if (out_ms != nullptr) {
    *out_ms = not_after_ms;
  }
  return true;
}

std::string CertificateSha256(X509* cert) {
  unsigned char* der = nullptr;
  const int length = i2d_X509(cert, &der);
  std::string hash;
  if (length > 0 && der != nullptr) {
    hash = crypto::Sha256Hex(der, static_cast<std::size_t>(length));
  }
  OPENSSL_free(der);
  return hash;
}

std::string CertToPem(X509* cert) {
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

std::string KeyToPem(EVP_PKEY* key) {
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
  if (bio == nullptr) {
    return nullptr;
  }
  X509* cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
  BIO_free(bio);
  return cert;
}

EVP_PKEY* PemToKey(const std::string& pem) {
  BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
  if (bio == nullptr) {
    return nullptr;
  }
  EVP_PKEY* key = PEM_read_bio_PrivateKey(bio, nullptr,
      [](char*, int, int, void*) -> int { return 0; }, nullptr);
  if(!key) {
    // Some persisted keys use CERTIFICATE as their PEM label. Decode the
    // unencrypted DER by its ASN.1 structure; Load still verifies the key pair.
    ERR_clear_error();BIO_reset(bio);
    char* name=nullptr;char* header=nullptr;unsigned char* data=nullptr;long size=0;
    if(PEM_read_bio(bio,&name,&header,&data,&size)==1) {
      const unsigned char* cursor=data;
      key=d2i_AutoPrivateKey(nullptr,&cursor,size);
      if(key&&cursor!=data+size){EVP_PKEY_free(key);key=nullptr;}
    }
    OPENSSL_free(name);OPENSSL_free(header);OPENSSL_free(data);
    if(key)ERR_clear_error();
  }
  BIO_free(bio);
  return key;
}

bool IssueCertificate(EVP_PKEY* ca_key, X509* ca_cert, const std::string& host,
                      bool ip_san, bool client_auth, CertificateMaterial* out,
                      std::string* error) {
  EVP_PKEY* key = MakeKey();
  X509* cert = X509_new();
  if (key == nullptr || cert == nullptr) {
    EVP_PKEY_free(key);
    X509_free(cert);
    *error = "key_or_cert_failed";
    return false;
  }
  X509_set_version(cert, 2);
  ASN1_INTEGER_set(X509_get_serialNumber(cert),
                   static_cast<long>(NowMillis() % 1000000000 + 1));
  const int64_t not_after = NowMillis() + 24 * 60 * 60 * 1000;
  AddTimeRange(cert, not_after, &out->not_after_ms);
  X509_set_pubkey(cert, key);
  X509_NAME* subject = X509_get_subject_name(cert);
  X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC,
                             reinterpret_cast<const unsigned char*>(host.c_str()),
                             -1, -1, 0);
  X509_set_issuer_name(cert, X509_get_subject_name(ca_cert));
  AddExtension(cert, NID_basic_constraints, "critical,CA:FALSE");
  AddExtension(cert, NID_key_usage,
               "critical,digitalSignature,keyEncipherment");
  AddExtension(cert, NID_ext_key_usage, client_auth ? "clientAuth" : "serverAuth");
  AddExtension(cert, NID_subject_alt_name,
               (ip_san ? "IP:" : "DNS:") + host);
  if (X509_sign(cert, ca_key, EVP_sha256()) <= 0) {
    EVP_PKEY_free(key);
    X509_free(cert);
    *error = LastError();
    return false;
  }
  out->cert_pem = CertToPem(cert);
  out->key_pem = KeyToPem(key);
  out->sha256 = CertificateSha256(cert);
  const bool ok = !out->cert_pem.empty() && !out->key_pem.empty();
  if (!ok) {
    *error = "pem_encode_failed";
  }
  EVP_PKEY_free(key);
  X509_free(cert);
  return ok;
}

}  // namespace

const char* TlsStatusString(TlsStatus status) {
  switch (status) {
    case TlsStatus::kOk:
      return "ok";
    case TlsStatus::kInvalidCa:
      return "invalid_ca";
    case TlsStatus::kIssueFailed:
      return "issue_failed";
    case TlsStatus::kCacheMiss:
      return "cache_miss";
    case TlsStatus::kHandshakeFailed:
      return "handshake_failed";
    case TlsStatus::kRelayOnly:
      return "relay_only";
    default:
      return "unknown";
  }
}

struct CertificateAuthority::Impl {
  std::recursive_mutex mutex;
  EVP_PKEY* ca_key = nullptr;
  X509* ca_cert = nullptr;
  std::string ca_sha256;
  std::unordered_map<std::string, CertificateMaterial> cache;
};

CertificateAuthority::CertificateAuthority() : impl_(new Impl()) {}

CertificateAuthority::~CertificateAuthority() {
  if (impl_ != nullptr) {
    EVP_PKEY_free(impl_->ca_key);
    X509_free(impl_->ca_cert);
  }
}

bool CertificateAuthority::Valid() const {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  return impl_->ca_key != nullptr && impl_->ca_cert != nullptr;
}

std::string CertificateAuthority::CaSha256() const {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  return impl_->ca_sha256;
}

std::string CertificateAuthority::CaPem() const {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  return impl_->ca_cert != nullptr ? CertToPem(impl_->ca_cert) : std::string();
}

AuthorityInfo CertificateAuthority::Info() const {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  AuthorityInfo info;
  if (!impl_->ca_cert) return info;
  auto text = [](const ASN1_TIME* value) {
    BIO* bio = BIO_new(BIO_s_mem());
    if (!bio) return std::string();
    ASN1_TIME_print(bio, value);
    char* bytes = nullptr; const auto size = BIO_get_mem_data(bio, &bytes);
    std::string result = size > 0 ? std::string(bytes, size) : "";
    BIO_free(bio); return result;
  };
  auto name = [](X509_NAME* value) {
    char* bytes = X509_NAME_oneline(value, nullptr, 0);
    std::string result = bytes ? bytes : ""; OPENSSL_free(bytes); return result;
  };
  info.subject = name(X509_get_subject_name(impl_->ca_cert));
  info.issuer = name(X509_get_issuer_name(impl_->ca_cert));
  info.valid_from = text(X509_get0_notBefore(impl_->ca_cert));
  info.valid_to = text(X509_get0_notAfter(impl_->ca_cert));
  info.sha256 = impl_->ca_sha256;
  info.is_ca = X509_check_ca(impl_->ca_cert) > 0;
  info.valid_now = X509_cmp_current_time(X509_get0_notBefore(impl_->ca_cert)) < 0 &&
                   X509_cmp_current_time(X509_get0_notAfter(impl_->ca_cert)) > 0;
  return info;
}

bool CertificateAuthority::ExportMaterial(CertificateMaterial* out, std::string* error) const {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  if (!out || !impl_->ca_cert || !impl_->ca_key) { *error = "ca_unavailable"; return false; }
  out->cert_pem = CertToPem(impl_->ca_cert);
  out->key_pem = KeyToPem(impl_->ca_key);
  out->sha256 = impl_->ca_sha256;
  if (out->cert_pem.empty() || out->key_pem.empty()) { *error = "ca_export_failed"; return false; }
  return true;
}

bool CertificateAuthority::Generate(std::string* error) {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  EVP_PKEY* key = MakeKey();
  X509* cert = X509_new();
  if (key == nullptr || cert == nullptr) {
    EVP_PKEY_free(key);
    X509_free(cert);
    *error = "key_or_cert_failed";
    return false;
  }
  X509_set_version(cert, 2);
  ASN1_INTEGER_set(X509_get_serialNumber(cert),
                   static_cast<long>(NowMillis() % 1000000000 + 1));
  AddTimeRange(cert, NowMillis() + 3650LL * 24 * 60 * 60 * 1000, nullptr);
  X509_set_pubkey(cert, key);
  X509_NAME* subject = X509_get_subject_name(cert);
  X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC,
                             reinterpret_cast<const unsigned char*>(
                                 "Aquascope Root CA"),
                             -1, -1, 0);
  X509_set_issuer_name(cert, subject);
  AddExtension(cert, NID_basic_constraints, "critical,CA:TRUE");
  AddExtension(cert, NID_key_usage, "critical,keyCertSign,cRLSign");
  if (X509_sign(cert, key, EVP_sha256()) <= 0) {
    EVP_PKEY_free(key);
    X509_free(cert);
    *error = LastError();
    return false;
  }
  EVP_PKEY_free(impl_->ca_key);
  X509_free(impl_->ca_cert);
  impl_->ca_key = key;
  impl_->ca_cert = cert;
  impl_->ca_sha256 = CertificateSha256(cert);
  impl_->cache.clear();
  return true;
}

bool CertificateAuthority::GenerateToFiles(const std::string& cert_path,
                                           const std::string& key_path,
                                           std::string* error) {
  if (!Generate(error)) {
    return false;
  }
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  const std::string cert_pem = CertToPem(impl_->ca_cert);
  const std::string key_pem = KeyToPem(impl_->ca_key);
  if (!storage::AtomicWriteFile(cert_path, cert_pem, false).ok() ||
      !storage::AtomicWriteFile(key_path, key_pem, false).ok()) {
    *error = "write_failed";
    return false;
  }
  return true;
}

bool CertificateAuthority::Load(const std::string& cert_pem,
                                const std::string& key_pem,
                                std::string* error) {
  X509* cert = PemToCert(cert_pem);
  EVP_PKEY* key = PemToKey(key_pem);
  if (cert == nullptr || key == nullptr) {
    X509_free(cert);
    EVP_PKEY_free(key);
    *error = "pem_parse_failed";
    return false;
  }
  if (X509_check_private_key(cert, key) != 1) {
    X509_free(cert);
    EVP_PKEY_free(key);
    *error = "ca_key_mismatch";
    return false;
  }
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  EVP_PKEY_free(impl_->ca_key);
  X509_free(impl_->ca_cert);
  impl_->ca_key = key;
  impl_->ca_cert = cert;
  impl_->ca_sha256 = CertificateSha256(cert);
  impl_->cache.clear();
  return true;
}

bool CertificateAuthority::LoadFromFiles(const std::string& cert_path,
                                         const std::string& key_path,
                                         std::string* error) {
  std::string cert_pem;
  std::string key_pem;
  if (!storage::ReadFileBytes(cert_path, &cert_pem) ||
      !storage::ReadFileBytes(key_path, &key_pem)) {
    *error = "read_failed";
    return false;
  }
  return Load(cert_pem, key_pem, error);
}

TlsStatus CertificateAuthority::Issue(const std::string& host, bool ip_san,
                                      CertificateMaterial* out,
                                      std::string* error) {
  if (out == nullptr) {
    return TlsStatus::kIssueFailed;
  }
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  if (impl_->ca_key == nullptr || impl_->ca_cert == nullptr) {
    *error = "ca_unavailable";
    return TlsStatus::kInvalidCa;
  }
  if (host.empty() || host.size() > 253) {
    *error = "invalid_host";
    return TlsStatus::kIssueFailed;
  }
  return IssueCertificate(impl_->ca_key, impl_->ca_cert, host, ip_san, false, out,
                          error)
             ? TlsStatus::kOk
             : TlsStatus::kIssueFailed;
}

TlsStatus CertificateAuthority::IssueClient(const std::string& host,
                                            CertificateMaterial* out,
                                            std::string* error) {
  if (out == nullptr) {
    return TlsStatus::kIssueFailed;
  }
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  if (impl_->ca_key == nullptr || impl_->ca_cert == nullptr) {
    *error = "ca_unavailable";
    return TlsStatus::kInvalidCa;
  }
  if (host.empty()) {
    *error = "invalid_host";
    return TlsStatus::kIssueFailed;
  }
  return IssueCertificate(impl_->ca_key, impl_->ca_cert, host, false, true, out,
                          error)
             ? TlsStatus::kOk
             : TlsStatus::kIssueFailed;
}

TlsStatus CertificateAuthority::IssueCached(const std::string& host,
                                             bool ip_san,
                                             CertificateMaterial* out,
                                             std::string* error) {
  if (out == nullptr) {
    return TlsStatus::kIssueFailed;
  }
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  auto it = impl_->cache.find(host);
  if (it != impl_->cache.end() &&
      it->second.not_after_ms > NowMillis() + 300000) {
    *out = it->second;
    return TlsStatus::kOk;
  }
  CertificateMaterial material;
  const TlsStatus status = Issue(host, ip_san, &material, error);
  if (status != TlsStatus::kOk) {
    return status;
  }
  impl_->cache[host] = material;
  *out = material;
  return TlsStatus::kOk;
}

void CertificateAuthority::Rotate() {
  std::lock_guard<std::recursive_mutex> guard(impl_->mutex);
  impl_->cache.clear();
}

}  // namespace aquascope::tls
