#include "atomic_file.h"
#include "cert_authority.h"
#include "client_cert.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>

#include <atomic>
#include <cstdio>
#include <filesystem>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

namespace {

int g_failures = 0;
std::string g_root;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::tls::CertificateAuthority;
using aquascope::tls::CertificateMaterial;
using aquascope::tls::ClientCertResult;
using aquascope::tls::ClientCertStatus;
using aquascope::tls::ClientCertificate;
using aquascope::tls::ClientCertMatcher;
using aquascope::tls::TlsStatus;

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

X509* ParseCert(const std::string& pem) {
  BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
  X509* cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
  BIO_free(bio);
  return cert;
}

EVP_PKEY* ParseKey(const std::string& pem) {
  BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
  EVP_PKEY* key = PEM_read_bio_PrivateKey(bio, nullptr, nullptr, nullptr);
  BIO_free(bio);
  return key;
}

void TestP12RoundTrip() {
  CertificateAuthority ca;
  std::string error;
  ca.GenerateToFiles(g_root + "/ca.crt", g_root + "/ca.key", &error);
  CertificateMaterial client;
  Check(ca.IssueClient("client.test", &client, &error) == TlsStatus::kOk,
        "client certificate issued");

  const ClientCertResult pem =
      aquascope::tls::ImportPem(client.cert_pem, client.key_pem);
  Check(pem.status == ClientCertStatus::kOk, "pem import succeeds");
  Check(pem.has_private_key, "pem import carries private key");
  Check(pem.certificate.fingerprint.size() == 64, "pem fingerprint");

  ClientCertStatus export_status = ClientCertStatus::kInvalidArgument;
  const std::string der = aquascope::tls::ExportPkcs12(
      pem.certificate, "pass-123", "alias", &export_status);
  Check(export_status == ClientCertStatus::kOk && !der.empty(),
        "pkcs12 export succeeds");

  const ClientCertResult imported =
      aquascope::tls::ImportPkcs12(der, "pass-123");
  Check(imported.status == ClientCertStatus::kOk, "pkcs12 import succeeds");
  Check(imported.has_private_key, "pkcs12 import has key");
  Check(imported.certificate.fingerprint == pem.certificate.fingerprint,
        "pkcs12 roundtrip fingerprint matches");
  Check(imported.certificate.key_pem.find("PRIVATE KEY") != std::string::npos,
        "pkcs12 roundtrip keeps key material");

  const ClientCertResult wrong =
      aquascope::tls::ImportPkcs12(der, "wrong-pass");
  Check(wrong.status == ClientCertStatus::kBadPassword,
        "wrong password reports bad_password");
  Check(wrong.error == "bad_password", "wrong password error code");
  Check(wrong.error.find("wrong-pass") == std::string::npos &&
            wrong.error.find("PRIVATE KEY") == std::string::npos,
        "wrong password error leaks no secret");
  Check(wrong.certificate.key_pem.empty(), "failed import returns no key");

  const ClientCertResult corrupt =
      aquascope::tls::ImportPkcs12("not-a-pkcs12", "pass-123");
  Check(corrupt.status == ClientCertStatus::kInvalidPkcs12,
        "corrupt pkcs12 rejected");

  const ClientCertResult half = aquascope::tls::ImportPem(client.cert_pem, "");
  Check(half.status == ClientCertStatus::kMissingKey && !half.has_private_key,
        "certificate without key is incomplete");
  Check(aquascope::tls::ExportPkcs12(half.certificate, "pass", "", nullptr).empty(),
        "half pair cannot be exported");
}

void TestDomainMatching() {
  Check(aquascope::tls::HostMatchesPattern("*.example.test", "api.example.test"),
        "wildcard matches subdomain");
  Check(!aquascope::tls::HostMatchesPattern("*.example.test", "example.test"),
        "wildcard requires subdomain");
  Check(aquascope::tls::HostMatchesPattern("api.test", "api.test"),
        "exact pattern matches");
  Check(aquascope::tls::HostMatchesPattern("API.TEST", "api.test"),
        "pattern matching is case-insensitive");
  Check(!aquascope::tls::HostMatchesPattern("api.test", "other.test"),
        "non-matching host rejected");

  ClientCertificate first;
  first.fingerprint = "first";
  ClientCertificate second;
  second.fingerprint = "second";
  ClientCertMatcher matcher;
  matcher.Add("*.test", first);
  matcher.Add("api.test", second);
  ClientCertificate matched;
  std::string pattern;
  Check(matcher.Match("api.test", &matched, &pattern) && pattern == "*.test" &&
            matched.fingerprint == "first",
        "matcher uses registration order");
  Check(!matcher.Match("other.example", &matched, &pattern),
        "matcher rejects unmatched host without certificate");
  Check(matcher.Size() == 2, "matcher size");
}

int CreateListener(int* port) {
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  if (bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address)) !=
          0 ||
      listen(listener, 4) != 0) {
    CloseRaw(listener);
    return -1;
  }
  sockaddr_in bound{};
  socklen_t length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  *port = ntohs(bound.sin_port);
  return static_cast<int>(listener);
}

RawSocket ConnectTo(int port) {
  const RawSocket socket_handle = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(socket_handle, reinterpret_cast<sockaddr*>(&address),
              sizeof(address)) != 0) {
    CloseRaw(socket_handle);
    return kInvalidSocket;
  }
  return socket_handle;
}

void SetRecvTimeout(RawSocket socket, int ms) {
#ifdef _WIN32
  DWORD timeout = static_cast<DWORD>(ms);
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO,
             reinterpret_cast<const char*>(&timeout), sizeof(timeout));
#else
  timeval timeout{};
  timeout.tv_sec = ms / 1000;
  timeout.tv_usec = (ms % 1000) * 1000;
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
#endif
}

bool RunMutualTls(const std::string& ca_pem, const std::string& ca_key_pem,
                  const ClientCertificate* client_cert) {
  CertificateAuthority ca;
  std::string error;
  ca.Load(ca_pem, ca_key_pem, &error);
  CertificateMaterial site;
  ca.Issue("upstream.test", false, &site, &error);

  SSL_CTX* server_context = SSL_CTX_new(TLS_server_method());
  SSL_CTX_set_min_proto_version(server_context, TLS1_2_VERSION);
  X509* site_cert = ParseCert(site.cert_pem);
  EVP_PKEY* site_key = ParseKey(site.key_pem);
  SSL_CTX_use_certificate(server_context, site_cert);
  SSL_CTX_use_PrivateKey(server_context, site_key);
  X509_free(site_cert);
  EVP_PKEY_free(site_key);
  X509* ca_cert = ParseCert(ca_pem);
  X509_STORE_add_cert(SSL_CTX_get_cert_store(server_context), ca_cert);
  X509_free(ca_cert);
  SSL_CTX_set_verify(server_context,
                     SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, nullptr);

  int port = 0;
  const int listener = CreateListener(&port);
  std::atomic<bool> server_ok{false};
  std::thread server([&] {
    const RawSocket accepted = accept(listener, nullptr, nullptr);
    if (accepted == kInvalidSocket) {
      return;
    }
    SetRecvTimeout(accepted, 2000);
    SSL* ssl = SSL_new(server_context);
    SSL_set_fd(ssl, static_cast<int>(accepted));
    server_ok = SSL_accept(ssl) == 1;
    char marker = 0;
    if (server_ok) {
      SSL_read(ssl, &marker, 1);
      SSL_shutdown(ssl);
    }
    SSL_free(ssl);
    CloseRaw(accepted);
  });

  SSL_CTX* client_context = SSL_CTX_new(TLS_client_method());
  SSL_CTX_set_min_proto_version(client_context, TLS1_2_VERSION);
  X509* client_ca = ParseCert(ca_pem);
  X509_STORE_add_cert(SSL_CTX_get_cert_store(client_context), client_ca);
  X509_free(client_ca);
  if (client_cert != nullptr) {
    X509* cert = ParseCert(client_cert->cert_pem);
    EVP_PKEY* key = ParseKey(client_cert->key_pem);
    SSL_CTX_use_certificate(client_context, cert);
    SSL_CTX_use_PrivateKey(client_context, key);
    X509_free(cert);
    EVP_PKEY_free(key);
    for (const std::string& chain : client_cert->chain_pem) {
      X509* chain_cert = ParseCert(chain);
      if (chain_cert != nullptr) {
        SSL_CTX_add_extra_chain_cert(client_context, chain_cert);
      }
    }
  }

  const RawSocket socket_handle = ConnectTo(port);
  SetRecvTimeout(socket_handle, 2000);
  SSL* ssl = SSL_new(client_context);
  SSL_set_tlsext_host_name(ssl, "upstream.test");
  SSL_set1_host(ssl, "upstream.test");
  SSL_set_fd(ssl, static_cast<int>(socket_handle));
  const bool client_ok = SSL_connect(ssl) == 1;
  if (client_ok) {
    SSL_write(ssl, "x", 1);
    SSL_shutdown(ssl);
    SSL_shutdown(ssl);
  }
  SSL_free(ssl);
  CloseRaw(socket_handle);
  server.join();
  CloseRaw(listener);
  SSL_CTX_free(client_context);
  SSL_CTX_free(server_context);
  return client_ok && server_ok.load();
}

void TestMutualTls() {
  CertificateAuthority ca;
  std::string error;
  ca.GenerateToFiles(g_root + "/mtls-ca.crt", g_root + "/mtls-ca.key", &error);
  std::string ca_pem;
  std::string ca_key_pem;
  aquascope::storage::ReadFileBytes(g_root + "/mtls-ca.crt", &ca_pem);
  aquascope::storage::ReadFileBytes(g_root + "/mtls-ca.key", &ca_key_pem);
  CertificateMaterial client_material;
  Check(ca.IssueClient("client.test", &client_material, &error) == TlsStatus::kOk,
        "mtls client certificate issued");
  const ClientCertResult imported = aquascope::tls::ImportPem(
      client_material.cert_pem, client_material.key_pem);
  Check(imported.status == ClientCertStatus::kOk, "mtls client imports");

  Check(RunMutualTls(ca_pem, ca_key_pem, &imported.certificate),
        "mtls succeeds with matching client certificate");
  Check(!RunMutualTls(ca_pem, ca_key_pem, nullptr),
        "mtls rejects client without certificate");

  CertificateAuthority other_ca;
  other_ca.Generate(&error);
  CertificateMaterial other_client;
  other_ca.IssueClient("client.test", &other_client, &error);
  const ClientCertResult other_import = aquascope::tls::ImportPem(
      other_client.cert_pem, other_client.key_pem);
  Check(!RunMutualTls(ca_pem, ca_key_pem, &other_import.certificate),
        "mtls rejects certificate from another ca");
}

void TestSecretHygiene() {
  ClientCertificate certificate;
  certificate.key_pem = "-----BEGIN PRIVATE KEY-----\nSECRET\n-----END PRIVATE KEY-----\n";
  ClientCertStatus status = ClientCertStatus::kInvalidArgument;
  const std::string key = aquascope::tls::ExportPrivateKeyPem(certificate, &status);
  Check(status == ClientCertStatus::kOk &&
            key.find("SECRET") != std::string::npos,
        "explicit key export returns key only through dedicated api");

  ClientCertificate empty;
  Check(aquascope::tls::ExportPrivateKeyPem(empty, &status).empty() &&
            status == ClientCertStatus::kMissingKey,
        "missing key export reports missing_key");
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_client_cert").string();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);
#ifdef _WIN32
  WSADATA winsock{};
  WSAStartup(MAKEWORD(2, 2), &winsock);
#endif
  OPENSSL_init_ssl(0, nullptr);

  TestP12RoundTrip();
  TestDomainMatching();
  TestMutualTls();
  TestSecretHygiene();

  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d client cert check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Client certificate checks passed\n");
  return 0;
}