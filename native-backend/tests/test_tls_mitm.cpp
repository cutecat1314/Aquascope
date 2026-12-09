#include "cert_authority.h"
#include "mitm.h"
#include "atomic_file.h"

#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

#include <atomic>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <thread>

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

void TestCaLifecycle() {
  CertificateAuthority ca;
  std::string error;
  Check(ca.Generate(&error), "ca generated");
  Check(ca.Valid(), "ca valid after generate");
  Check(!ca.CaSha256().empty(), "ca fingerprint present");

  const std::string cert_path = g_root + "/ca.crt";
  const std::string key_path = g_root + "/ca.key";
  Check(ca.GenerateToFiles(cert_path, key_path, &error),
        "ca generated to files");
  Check(std::filesystem::exists(cert_path) && std::filesystem::exists(key_path),
        "ca files written");

  CertificateAuthority loaded;
  Check(loaded.LoadFromFiles(cert_path, key_path, &error), "ca reloads");
  std::string legacy_cert,legacy_key;
  aquascope::storage::ReadFileBytes(cert_path,&legacy_cert);aquascope::storage::ReadFileBytes(key_path,&legacy_key);
  for(const auto& label:{std::string("PRIVATE KEY"),std::string("EC PRIVATE KEY"),std::string("RSA PRIVATE KEY")}){
    auto at=legacy_key.find("BEGIN "+label);if(at!=std::string::npos)legacy_key.replace(at+6,label.size(),"CERTIFICATE");
    at=legacy_key.find("END "+label);if(at!=std::string::npos)legacy_key.replace(at+4,label.size(),"CERTIFICATE");
  }
  CertificateAuthority legacy;
  Check(legacy.Load(legacy_cert,legacy_key,&error)&&legacy.CaSha256()==ca.CaSha256(),"legacy mislabeled PEM retains the original CA identity");

  Check(loaded.CaSha256() == ca.CaSha256(), "reloaded ca fingerprint matches");

  CertificateAuthority broken;
  Check(!broken.Load("not a pem", "not a key", &error),
        "broken ca rejected");
  Check(error == "pem_parse_failed", "broken ca error");

  std::string cert_pem;
  std::string key_pem;
  aquascope::storage::ReadFileBytes(cert_path, &cert_pem);
  aquascope::storage::ReadFileBytes(key_path, &key_pem);
  CertificateAuthority mismatch;
  Check(!mismatch.Load(cert_pem,
                       "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n",
                       &error),
        "mismatched key rejected");
}

void TestSiteCertificates() {
  CertificateAuthority ca;
  std::string error;
  ca.Generate(&error);

  CertificateMaterial site;
  Check(ca.Issue("example.test", false, &site, &error) == TlsStatus::kOk,
        "site certificate issued");
  Check(!site.cert_pem.empty() && !site.key_pem.empty(), "site pem present");
  Check(site.not_after_ms > 0, "site not-after recorded");
  Check(site.sha256.size() == 64, "site fingerprint is sha256");

  X509* cert = ParseCert(site.cert_pem);
  Check(cert != nullptr, "site certificate parses");
  Check(cert != nullptr && X509_check_host(cert, "example.test", 0, 0, nullptr) == 1,
        "site certificate SAN matches host");
  Check(cert != nullptr && X509_check_host(cert, "wrong.test", 0, 0, nullptr) == 0,
        "site certificate rejects wrong host");
  Check(cert != nullptr && X509_cmp_current_time(X509_get0_notAfter(cert)) > 0,
        "site certificate currently valid");
  X509_free(cert);

  CertificateMaterial ip_site;
  Check(ca.Issue("127.0.0.1", true, &ip_site, &error) == TlsStatus::kOk,
        "ip site certificate issued");
  X509* ip_cert = ParseCert(ip_site.cert_pem);
  Check(ip_cert != nullptr, "ip site certificate parses");
  Check(ip_cert != nullptr && X509_check_ip_asc(ip_cert, "127.0.0.1", 0) == 1,
        "ip SAN matches");
  X509_free(ip_cert);

  CertificateMaterial cached_one;
  CertificateMaterial cached_two;
  Check(ca.IssueCached("cached.test", false, &cached_one, &error) ==
            TlsStatus::kOk,
        "cached issue first");
  Check(ca.IssueCached("cached.test", false, &cached_two, &error) ==
            TlsStatus::kOk,
        "cached issue second");
  Check(cached_one.sha256 == cached_two.sha256, "site certificate cache reuses");
  ca.Rotate();
  CertificateMaterial rotated;
  Check(ca.IssueCached("cached.test", false, &rotated, &error) == TlsStatus::kOk,
        "cached issue after rotate");
  Check(rotated.sha256 != cached_one.sha256, "rotate invalidates cache");

  CertificateAuthority invalid;
  CertificateMaterial none;
  Check(invalid.Issue("example.test", false, &none, &error) ==
            TlsStatus::kInvalidCa,
        "issue without ca reports invalid ca");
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

SSL_CTX* ClientContext(const std::string& ca_pem) {
  SSL_CTX* context = SSL_CTX_new(TLS_client_method());
  X509* ca = ParseCert(ca_pem);
  if (ca != nullptr) {
    X509_STORE_add_cert(SSL_CTX_get_cert_store(context), ca);
    X509_free(ca);
  }
  return context;
}

void TestHandshakeMatrix() {
  CertificateAuthority ca;
  std::string error;
  const std::string ca_cert_path = g_root + "/handshake-ca.crt";
  const std::string ca_key_path = g_root + "/handshake-ca.key";
  Check(ca.GenerateToFiles(ca_cert_path, ca_key_path, &error),
        "handshake ca generated");

  CertificateMaterial site;
  ca.Issue("example.test", false, &site, &error);

  SSL_CTX* server = SSL_CTX_new(TLS_server_method());
  X509* site_cert = ParseCert(site.cert_pem);
  BIO* key_bio =
      BIO_new_mem_buf(site.key_pem.data(), static_cast<int>(site.key_pem.size()));
  EVP_PKEY* site_key =
      PEM_read_bio_PrivateKey(key_bio, nullptr, nullptr, nullptr);
  BIO_free(key_bio);
  Check(SSL_CTX_use_certificate(server, site_cert) == 1,
        "server context loads site certificate");
  Check(SSL_CTX_use_PrivateKey(server, site_key) == 1,
        "server context loads site key");
  X509_free(site_cert);
  EVP_PKEY_free(site_key);

  const int listen_port = 0;
  int bound_port = 0;
  const int listener = CreateListener(&bound_port);
  (void)listen_port;

  SSL_CTX* client = SSL_CTX_new(TLS_client_method());
  Check(SSL_CTX_load_verify_locations(client, ca_cert_path.c_str(), nullptr) == 1,
        "client loads ca file");

  auto run_case = [&](int min_version, int max_version) {
    SSL_CTX_set_min_proto_version(server, min_version);
    SSL_CTX_set_max_proto_version(server, max_version);
    SSL_CTX_set_min_proto_version(client, min_version);
    SSL_CTX_set_max_proto_version(client, max_version);
    std::atomic<bool> server_ok{false};
    std::thread thread([&] {
      const RawSocket accepted = accept(listener, nullptr, nullptr);
      if (accepted == kInvalidSocket) {
        return;
      }
      SetRecvTimeout(accepted, 2000);
      SSL* ssl = SSL_new(server);
      SSL_set_fd(ssl, static_cast<int>(accepted));
      const int accept_rc = SSL_accept(ssl);
      server_ok = accept_rc == 1;
      if (!server_ok) {
        std::fprintf(stderr, "server accept failed rc=%d err=%d\n", accept_rc,
                     SSL_get_error(ssl, accept_rc));
        ERR_print_errors_fp(stderr);
      }
      if (server_ok) {
        char marker = 0;
        SSL_read(ssl, &marker, 1);
        SSL_shutdown(ssl);
      }
      SSL_free(ssl);
      CloseRaw(accepted);
    });
    const RawSocket socket_handle = ConnectTo(bound_port);
    SetRecvTimeout(socket_handle, 2000);
    SSL* ssl = SSL_new(client);
    SSL_set_tlsext_host_name(ssl, "example.test");
    SSL_set1_host(ssl, "example.test");
    SSL_set_fd(ssl, static_cast<int>(socket_handle));
    const int connect_rc = SSL_connect(ssl);
    const bool client_ok = connect_rc == 1;
    if (!client_ok) {
      std::fprintf(stderr, "client connect failed rc=%d err=%d\n", connect_rc,
                   SSL_get_error(ssl, connect_rc));
      ERR_print_errors_fp(stderr);
    }
    if (client_ok) {
      SSL_write(ssl, "x", 1);
      SSL_shutdown(ssl);
      SSL_shutdown(ssl);
    }
    SSL_free(ssl);
    CloseRaw(socket_handle);
    thread.join();
    return client_ok && server_ok.load();
  };

  Check(run_case(TLS1_2_VERSION, TLS1_2_VERSION), "tls1.2 handshake with issued cert");
  Check(run_case(TLS1_3_VERSION, TLS1_3_VERSION), "tls1.3 handshake with issued cert");

  CloseRaw(listener);
  SSL_CTX_free(server);
  SSL_CTX_free(client);
}

struct TlsEchoServer {
  int port = 0;
  int listener = -1;
  std::thread thread;
};

TlsEchoServer* StartTlsEcho(const std::string& cert_pem,
                            const std::string& key_pem) {
  auto* server = new TlsEchoServer();
  server->listener = CreateListener(&server->port);
  if (server->listener < 0) {
    delete server;
    return nullptr;
  }
  server->thread = std::thread([server, cert_pem, key_pem] {
    SSL_CTX* context = SSL_CTX_new(TLS_server_method());
    X509* cert = ParseCert(cert_pem);
    BIO* bio = BIO_new_mem_buf(key_pem.data(), static_cast<int>(key_pem.size()));
    EVP_PKEY* key = PEM_read_bio_PrivateKey(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    SSL_CTX_use_certificate(context, cert);
    SSL_CTX_use_PrivateKey(context, key);
    X509_free(cert);
    EVP_PKEY_free(key);
    const RawSocket client = accept(server->listener, nullptr, nullptr);
    if (client != kInvalidSocket) {
      SetRecvTimeout(client, 5000);
      SSL* ssl = SSL_new(context);
      SSL_set_fd(ssl, static_cast<int>(client));
      if (SSL_accept(ssl) == 1) {
        char buffer[4096];
        while (true) {
          const int read = SSL_read(ssl, buffer, sizeof(buffer));
          if (read <= 0) {
            break;
          }
          int written = 0;
          while (written < read) {
            const int chunk = SSL_write(ssl, buffer + written, read - written);
            if (chunk <= 0) {
              break;
            }
            written += chunk;
          }
        }
      }
      SSL_shutdown(ssl);
      SSL_free(ssl);
      CloseRaw(client);
    }
    SSL_CTX_free(context);
  });
  return server;
}

void StopTlsEcho(TlsEchoServer* server) {
  if (server == nullptr) {
    return;
  }
  CloseRaw(static_cast<RawSocket>(server->listener));
  if (server->thread.joinable()) {
    server->thread.join();
  }
  delete server;
}

struct PlainEchoServer {
  int port = 0;
  int listener = -1;
  std::thread thread;
};

PlainEchoServer* StartPlainEcho() {
  auto* server = new PlainEchoServer();
  server->listener = CreateListener(&server->port);
  if (server->listener < 0) {
    delete server;
    return nullptr;
  }
  server->thread = std::thread([server] {
    const RawSocket client = accept(server->listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      return;
    }
    SetRecvTimeout(client, 5000);
    char buffer[4096];
    while (true) {
      const int read = recv(client, buffer, sizeof(buffer), 0);
      if (read <= 0) {
        break;
      }
      send(client, buffer, read, 0);
    }
    CloseRaw(client);
  });
  return server;
}

void StopPlainEcho(PlainEchoServer* server) {
  if (server == nullptr) {
    return;
  }
  CloseRaw(static_cast<RawSocket>(server->listener));
  if (server->thread.joinable()) {
    server->thread.join();
  }
  delete server;
}

struct MitmRun {
  aquascope::tls::MitmServer* mitm = nullptr;
  int proxy_port = 0;
  int proxy_listener = -1;
  int upstream_port = 0;
  std::string host;
  aquascope::tls::MitmResult result;
  std::thread handler;
};

bool StartMitmRun(MitmRun* run, aquascope::tls::MitmServer* mitm,
                  int upstream_port, const std::string& host) {
  run->mitm = mitm;
  run->upstream_port = upstream_port;
  run->host = host;
  run->proxy_listener = CreateListener(&run->proxy_port);
  if (run->proxy_listener < 0) {
    return false;
  }
  run->handler = std::thread([run] {
    const RawSocket accepted = accept(run->proxy_listener, nullptr, nullptr);
    if (accepted == kInvalidSocket) {
      return;
    }
    SetRecvTimeout(accepted, 5000);
    run->result = run->mitm->Handle(accepted, run->host, run->upstream_port, "");
    CloseRaw(accepted);
  });
  return true;
}

void CloseMitmRun(MitmRun* run) {
  if (run->handler.joinable()) {
    run->handler.join();
  }
  if (run->proxy_listener >= 0) {
    CloseRaw(static_cast<RawSocket>(run->proxy_listener));
  }
}

void TestMitmDecrypt() {
  CertificateAuthority ca;
  std::string error;
  const std::string ca_cert = g_root + "/mitm-ca.crt";
  const std::string ca_key = g_root + "/mitm-ca.key";
  Check(ca.GenerateToFiles(ca_cert, ca_key, &error), "mitm ca generated");
  CertificateMaterial site;
  Check(ca.Issue("upstream.test", false, &site, &error) == TlsStatus::kOk,
        "mitm upstream cert issued");
  TlsEchoServer* upstream = StartTlsEcho(site.cert_pem, site.key_pem);
  Check(upstream != nullptr, "mitm tls upstream starts");
  if (upstream == nullptr) {
    return;
  }
  std::string ca_pem;
  aquascope::storage::ReadFileBytes(ca_cert, &ca_pem);
  aquascope::tls::MitmOptions options;
  options.connect_upstream=[](const std::string&,int port){return static_cast<intptr_t>(ConnectTo(port));};
  options.verify_upstream = true;
  options.upstream_ca_pem = ca_pem;
  options.alpn_protocols = {"h2", "http/1.1"};
  aquascope::tls::MitmServer mitm(&ca, options);
  Check(mitm.decrypt_available(), "mitm decrypt available with valid ca");

  MitmRun run;
  Check(StartMitmRun(&run, &mitm, upstream->port, "upstream.test"),
        "mitm proxy starts");
  const RawSocket client_socket = ConnectTo(run.proxy_port);
  SetRecvTimeout(client_socket, 5000);
  SSL_CTX* client_context = SSL_CTX_new(TLS_client_method());
  static const unsigned char kAlpn[] = "\x02h2\x08http/1.1";
  SSL_CTX_set_alpn_protos(client_context, kAlpn, sizeof(kAlpn) - 1);
  X509* ca_x509 = ParseCert(ca_pem);
  X509_STORE_add_cert(SSL_CTX_get_cert_store(client_context), ca_x509);
  X509_free(ca_x509);
  SSL* client_ssl = SSL_new(client_context);
  SSL_set_tlsext_host_name(client_ssl, "upstream.test");
  SSL_set1_host(client_ssl, "upstream.test");
  SSL_set_fd(client_ssl, static_cast<int>(client_socket));
  Check(SSL_connect(client_ssl) == 1, "mitm client handshake");
  const unsigned char* selected_alpn = nullptr;
  unsigned int selected_alpn_length = 0;
  SSL_get0_alpn_selected(client_ssl, &selected_alpn, &selected_alpn_length);
  Check(selected_alpn != nullptr &&
            std::string(reinterpret_cast<const char*>(selected_alpn),
                        selected_alpn_length) == "h2",
        "mitm negotiates h2 alpn");
  Check(SSL_write(client_ssl, "hello", 5) == 5, "mitm client writes");
  char buffer[16] = {0};
  int total = 0;
  while (total < 5) {
    const int read = SSL_read(client_ssl, buffer + total,
                              static_cast<int>(sizeof(buffer)) - total);
    if (read <= 0) {
      break;
    }
    total += read;
  }
  Check(total == 5 && std::string(buffer, 5) == "hello",
        "mitm forwards upstream echo");
  SSL_shutdown(client_ssl);
  SSL_shutdown(client_ssl);
  SSL_free(client_ssl);
  SSL_CTX_free(client_context);
  CloseRaw(client_socket);
  CloseMitmRun(&run);
  Check(run.result.status == TlsStatus::kOk, "mitm handle ok");
  Check(run.result.alpn == "h2", "mitm result reports negotiated alpn");
  Check(run.result.client_to_upstream >= 5 &&
            run.result.upstream_to_client >= 5,
        "mitm byte counters");
  StopTlsEcho(upstream);
}

void TestMitmFailureIsolation() {
  CertificateAuthority ca;
  std::string error;
  ca.GenerateToFiles(g_root + "/isolation-ca.crt", g_root + "/isolation-ca.key",
                     &error);
  aquascope::tls::MitmOptions options;
  options.connect_upstream=[](const std::string&,int port){return static_cast<intptr_t>(ConnectTo(port));};
  aquascope::tls::MitmServer mitm(&ca, options);
  MitmRun failure_run;
  Check(StartMitmRun(&failure_run, &mitm, 1, "broken.test"),
        "failure run starts");
  const RawSocket garbage = ConnectTo(failure_run.proxy_port);
  send(garbage, "not-tls", 7, 0);
  CloseRaw(garbage);
  CloseMitmRun(&failure_run);
  Check(failure_run.result.status == TlsStatus::kHandshakeFailed,
        "garbage client reports handshake failure");
  Check(mitm.decrypt_available(), "mitm stays available after client failure");
}

void TestMitmRelayOnly() {
  CertificateAuthority invalid;
  aquascope::tls::MitmOptions options;
  options.connect_upstream=[](const std::string&,int port){return static_cast<intptr_t>(ConnectTo(port));};
  aquascope::tls::MitmServer relay(&invalid, options);
  Check(!relay.decrypt_available(), "relay mode without ca");

  PlainEchoServer* echo = StartPlainEcho();
  Check(echo != nullptr, "plain upstream starts");
  if (echo == nullptr) {
    return;
  }
  MitmRun run;
  Check(StartMitmRun(&run, &relay, echo->port, "plain.test"),
        "relay proxy starts");
  const RawSocket client = ConnectTo(run.proxy_port);
  SetRecvTimeout(client, 5000);
  Check(send(client, "plain", 5, 0) == 5, "relay client writes");
  char buffer[16] = {0};
  const int read = recv(client, buffer, sizeof(buffer), 0);
  Check(read == 5 && std::string(buffer, 5) == "plain",
        "relay forwards plain bytes");
  CloseRaw(client);
  CloseMitmRun(&run);
  Check(run.result.status == TlsStatus::kRelayOnly && run.result.relayed,
        "relay-only result reported");
  StopPlainEcho(echo);
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_tls_probe").string();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);
#ifdef _WIN32
  WSADATA winsock{};
  WSAStartup(MAKEWORD(2, 2), &winsock);
#endif
  OPENSSL_init_ssl(0, nullptr);

  TestCaLifecycle();
  TestSiteCertificates();
  TestHandshakeMatrix();
  TestMitmDecrypt();
  TestMitmFailureIsolation();
  TestMitmRelayOnly();

  std::error_code cleanup_error;
  std::filesystem::remove_all(g_root, cleanup_error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d tls check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("TLS CA checks passed (%s)\n", OpenSSL_version(OPENSSL_VERSION));
  return 0;
}
