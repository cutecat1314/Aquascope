#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

#include <atomic>
#include <cstdio>
#include <cstring>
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

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

void PrintErrors(const char* where) {
  unsigned long code = 0;
  char buf[256];
  while ((code = ERR_get_error()) != 0) {
    ERR_error_string_n(code, buf, sizeof(buf));
    std::fprintf(stderr, "  %s: %s\n", where, buf);
  }
}

struct CertMaterial {
  X509* ca = nullptr;
  EVP_PKEY* ca_key = nullptr;
  X509* site = nullptr;
  EVP_PKEY* site_key = nullptr;
  X509* client = nullptr;
  EVP_PKEY* client_key = nullptr;
};

EVP_PKEY* MakeKey() {
  return EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "P-256");
}

void AddExtension(X509* cert, int nid, const char* value) {
  X509_EXTENSION* ext = X509V3_EXT_conf_nid(nullptr, nullptr, nid, value);
  if (ext != nullptr) {
    X509_add_ext(cert, ext, -1);
    X509_EXTENSION_free(ext);
  }
}

X509* MakeCert(const char* cn, EVP_PKEY* key, X509* issuer, EVP_PKEY* issuer_key,
               long serial, bool is_ca, bool client_auth, const char* san) {
  X509* cert = X509_new();
  X509_set_version(cert, 2);
  ASN1_INTEGER_set(X509_get_serialNumber(cert), serial);
  X509_gmtime_adj(X509_getm_notBefore(cert), -3600);
  X509_gmtime_adj(X509_getm_notAfter(cert), 86400);
  X509_set_pubkey(cert, key);

  X509_NAME* subject = X509_get_subject_name(cert);
  X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC,
                             reinterpret_cast<const unsigned char*>(cn), -1, -1,
                             0);
  if (issuer != nullptr) {
    X509_set_issuer_name(cert, X509_get_subject_name(issuer));
  } else {
    X509_set_issuer_name(cert, subject);
  }

  AddExtension(cert, NID_basic_constraints,
               is_ca ? "critical,CA:TRUE" : "critical,CA:FALSE");
  AddExtension(cert, NID_key_usage,
               is_ca ? "critical,keyCertSign,cRLSign"
                     : "critical,digitalSignature,keyEncipherment");
  if (!is_ca) {
    AddExtension(cert, NID_ext_key_usage, client_auth ? "clientAuth"
                                                      : "serverAuth");
  }
  if (san != nullptr) {
    AddExtension(cert, NID_subject_alt_name, san);
  }

  X509_sign(cert, issuer_key != nullptr ? issuer_key : key, EVP_sha256());
  return cert;
}

void FreeMaterial(CertMaterial* m) {
  X509_free(m->ca);
  EVP_PKEY_free(m->ca_key);
  X509_free(m->site);
  EVP_PKEY_free(m->site_key);
  X509_free(m->client);
  EVP_PKEY_free(m->client_key);
}

bool BuildMaterial(CertMaterial* m) {
  m->ca_key = MakeKey();
  m->site_key = MakeKey();
  m->client_key = MakeKey();
  if (m->ca_key == nullptr || m->site_key == nullptr ||
      m->client_key == nullptr) {
    return false;
  }
  m->ca = MakeCert("Aquascope Test CA", m->ca_key, nullptr, nullptr, 1001, true,
                   false, nullptr);
  m->site = MakeCert("example.test", m->site_key, m->ca, m->ca_key, 1002, false,
                     false, "DNS:example.test,IP:127.0.0.1");
  m->client = MakeCert("Aquascope Test Client", m->client_key, m->ca, m->ca_key,
                       1003, false, true, nullptr);
  return m->ca != nullptr && m->site != nullptr && m->client != nullptr;
}

#ifdef _WIN32
using socket_handle = SOCKET;
constexpr socket_handle kInvalidSocket = INVALID_SOCKET;
void CloseSocket(socket_handle s) { closesocket(s); }
#else
using socket_handle = int;
constexpr socket_handle kInvalidSocket = -1;
void CloseSocket(socket_handle s) { close(s); }
#endif

socket_handle BindLoopback(int* port) {
  socket_handle listener = socket(AF_INET, SOCK_STREAM, 0);
  if (listener == kInvalidSocket) {
    return kInvalidSocket;
  }
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = 0;
  if (bind(listener, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
    CloseSocket(listener);
    return kInvalidSocket;
  }
  if (listen(listener, 1) != 0) {
    CloseSocket(listener);
    return kInvalidSocket;
  }
  sockaddr_in bound{};
  socklen_t length = sizeof(bound);
  if (getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length) != 0) {
    CloseSocket(listener);
    return kInvalidSocket;
  }
  *port = ntohs(bound.sin_port);
  return listener;
}

socket_handle ConnectLoopback(int port) {
  socket_handle fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd == kInvalidSocket) {
    return kInvalidSocket;
  }
  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  addr.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
    CloseSocket(fd);
    return kInvalidSocket;
  }
  return fd;
}

void SetRecvTimeout(socket_handle s, int ms) {
#ifdef _WIN32
  DWORD timeout = static_cast<DWORD>(ms);
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO,
             reinterpret_cast<const char*>(&timeout), sizeof(timeout));
#else
  timeval tv{};
  tv.tv_sec = ms / 1000;
  tv.tv_usec = (ms % 1000) * 1000;
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
#endif
}

const unsigned char kAlpn[] = "\x02h2\x08http/1.1";

int VerifyClientCert(int preverify_ok, X509_STORE_CTX* ctx) {
  if (!preverify_ok) {
    std::fprintf(stderr, "client cert verify error %d: %s\n",
                 X509_STORE_CTX_get_error(ctx),
                 X509_verify_cert_error_string(X509_STORE_CTX_get_error(ctx)));
  }
  return preverify_ok;
}

int ServernameCallback(SSL* ssl, int* alert, void* arg) {
  (void)alert;
  auto* host = static_cast<std::string*>(arg);
  const char* name = SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
  if (name != nullptr) {
    *host = name;
  }
  return SSL_TLSEXT_ERR_OK;
}

int AlpnSelectCallback(SSL* ssl, const unsigned char** out, unsigned char* outlen,
                       const unsigned char* in, unsigned int inlen, void* arg) {
  (void)ssl;
  (void)arg;
  const int rc = SSL_select_next_proto(const_cast<unsigned char**>(out), outlen,
                                       kAlpn, sizeof(kAlpn) - 1, in, inlen);
  return rc == OPENSSL_NPN_NEGOTIATED ? SSL_TLSEXT_ERR_OK
                                      : SSL_TLSEXT_ERR_NOACK;
}

struct CaseOptions {
  int min_version = TLS1_2_VERSION;
  int max_version = TLS1_3_VERSION;
  bool require_client_cert = false;
  bool client_cert = false;
  const char* sni = "example.test";
};

struct CaseResult {
  bool client_ok = false;
  bool server_ok = false;
  long client_alpn_len = 0;
  std::string client_alpn;
  std::string server_sni;
  int server_version = 0;
  int client_version = 0;
};

CaseResult RunTlsCase(const CertMaterial& m, const CaseOptions& opts) {
  CaseResult result;
  SSL_CTX* sctx = SSL_CTX_new(TLS_server_method());
  SSL_CTX* cctx = SSL_CTX_new(TLS_client_method());
  if (sctx == nullptr || cctx == nullptr) {
    SSL_CTX_free(sctx);
    SSL_CTX_free(cctx);
    return result;
  }

  SSL_CTX_set_min_proto_version(sctx, opts.min_version);
  SSL_CTX_set_max_proto_version(sctx, opts.max_version);
  SSL_CTX_set_min_proto_version(cctx, opts.min_version);
  SSL_CTX_set_max_proto_version(cctx, opts.max_version);

  SSL_CTX_use_certificate(sctx, m.site);
  SSL_CTX_use_PrivateKey(sctx, m.site_key);
  X509_STORE_add_cert(SSL_CTX_get_cert_store(sctx), m.ca);
  if (opts.require_client_cert) {
    SSL_CTX_set_verify(sctx,
                       SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT,
                       VerifyClientCert);
  }
  SSL_CTX_set_tlsext_servername_callback(sctx, ServernameCallback);
  SSL_CTX_set_tlsext_servername_arg(sctx, &result.server_sni);
  SSL_CTX_set_alpn_select_cb(sctx, AlpnSelectCallback, nullptr);

  X509_STORE_add_cert(SSL_CTX_get_cert_store(cctx), m.ca);
  if (opts.client_cert) {
    SSL_CTX_use_certificate(cctx, m.client);
    SSL_CTX_use_PrivateKey(cctx, m.client_key);
    SSL_CTX_add_extra_chain_cert(cctx, X509_dup(m.ca));
  }
  SSL_CTX_set_alpn_protos(cctx, kAlpn, sizeof(kAlpn) - 1);

  int port = 0;
  socket_handle listener = BindLoopback(&port);
  if (listener == kInvalidSocket) {
    SSL_CTX_free(sctx);
    SSL_CTX_free(cctx);
    return result;
  }

  std::thread server([&] {
    socket_handle fd = accept(listener, nullptr, nullptr);
    if (fd == kInvalidSocket) {
      return;
    }
    SetRecvTimeout(fd, 3000);
    SSL* ssl = SSL_new(sctx);
    SSL_set_fd(ssl, static_cast<int>(fd));
    const int rc = SSL_accept(ssl);
    result.server_ok = rc == 1;
    if (result.server_ok) {
      result.server_version = SSL_version(ssl);
      char byte = 0;
      SSL_read(ssl, &byte, 1);
      SSL_shutdown(ssl);
    } else {
      std::fprintf(stderr, "server handshake failed rc=%d err=%d\n", rc,
                   SSL_get_error(ssl, rc));
      ERR_print_errors_fp(stderr);
    }
    SSL_free(ssl);
    CloseSocket(fd);
  });

  socket_handle fd = ConnectLoopback(port);
  if (fd != kInvalidSocket) {
    SetRecvTimeout(fd, 3000);
    SSL* ssl = SSL_new(cctx);
    SSL_set_tlsext_host_name(ssl, opts.sni);
    SSL_set1_host(ssl, opts.sni);
    SSL_set_fd(ssl, static_cast<int>(fd));
    const int rc = SSL_connect(ssl);
    result.client_ok = rc == 1;
    if (result.client_ok) {
      result.client_version = SSL_version(ssl);
      const unsigned char* proto = nullptr;
      unsigned int alpn_len = 0;
      SSL_get0_alpn_selected(ssl, &proto, &alpn_len);
      result.client_alpn_len = static_cast<long>(alpn_len);
      if (proto != nullptr) {
        result.client_alpn.assign(reinterpret_cast<const char*>(proto),
                                  alpn_len);
      }
      SSL_write(ssl, "x", 1);
      SSL_shutdown(ssl);
      SSL_shutdown(ssl);
    } else {
      std::fprintf(stderr, "client handshake failed rc=%d err=%d\n", rc,
                   SSL_get_error(ssl, rc));
      ERR_print_errors_fp(stderr);
    }
    SSL_shutdown(ssl);
    SSL_free(ssl);
    CloseSocket(fd);
  }

  server.join();
  CloseSocket(listener);
  SSL_CTX_free(sctx);
  SSL_CTX_free(cctx);
  return result;
}

void TestHandshake12(const CertMaterial& m) {
  CaseOptions opts;
  opts.min_version = TLS1_2_VERSION;
  opts.max_version = TLS1_2_VERSION;
  CaseResult result = RunTlsCase(m, opts);
  Check(result.client_ok && result.server_ok, "TLS1.2 handshake succeeds");
  Check(result.client_version == TLS1_2_VERSION, "TLS1.2 negotiated version");
  Check(result.client_alpn == "h2", "ALPN negotiates h2 on TLS1.2");
  Check(result.server_sni == "example.test", "SNI reaches server");
}

void TestHandshake13(const CertMaterial& m) {
  CaseOptions opts;
  opts.min_version = TLS1_3_VERSION;
  opts.max_version = TLS1_3_VERSION;
  CaseResult result = RunTlsCase(m, opts);
  Check(result.client_ok && result.server_ok, "TLS1.3 handshake succeeds");
  Check(result.client_version == TLS1_3_VERSION, "TLS1.3 negotiated version");
  Check(result.client_alpn == "h2", "ALPN negotiates h2 on TLS1.3");
}

void TestMutualTls(const CertMaterial& m) {
  CaseOptions with_cert;
  with_cert.min_version = TLS1_2_VERSION;
  with_cert.require_client_cert = true;
  with_cert.client_cert = true;
  CaseResult ok = RunTlsCase(m, with_cert);
  Check(ok.client_ok && ok.server_ok, "mTLS succeeds with client cert");

  CaseOptions without_cert = with_cert;
  without_cert.client_cert = false;
  CaseResult failed = RunTlsCase(m, without_cert);
  Check(!failed.client_ok || !failed.server_ok,
        "mTLS rejects client without certificate");
  ERR_clear_error();
}

void TestCertificateSemantics(const CertMaterial& m) {
  Check(X509_check_host(m.site, "example.test", 0, 0, nullptr) == 1,
        "SAN matches expected host");
  Check(X509_check_host(m.site, "wrong.test", 0, 0, nullptr) == 0,
        "SAN rejects wrong host");
  Check(X509_cmp_current_time(X509_get0_notAfter(m.site)) > 0,
        "leaf certificate is currently valid");
  Check(X509_check_issued(m.ca, m.site) == X509_V_OK,
        "leaf is issued by test CA");

  X509_STORE* store = X509_STORE_new();
  X509_STORE_add_cert(store, m.ca);
  X509_STORE_CTX* ctx = X509_STORE_CTX_new();
  X509_STORE_CTX_init(ctx, store, m.site, nullptr);
  Check(X509_verify_cert(ctx) == 1, "chain verification succeeds");
  X509_STORE_CTX_free(ctx);
  X509_STORE_free(store);
}

void TestPkcs12(const CertMaterial& m) {
  const char* password = "test-pass";
  const char* wrong = "wrong-pass";
  PKCS12* p12 = PKCS12_create(password, "aquascope-test", m.client_key, m.client,
                              nullptr, 0, 0, 0, 0, 0);
  Check(p12 != nullptr, "PKCS12 created");
  if (p12 == nullptr) {
    ERR_clear_error();
    return;
  }

  BIO* out = BIO_new(BIO_s_mem());
  Check(i2d_PKCS12_bio(out, p12) == 1, "PKCS12 encoded to DER");
  char* data = nullptr;
  const long length = BIO_get_mem_data(out, &data);
  Check(length > 0, "PKCS12 DER has bytes");

  BIO* in = BIO_new_mem_buf(data, static_cast<int>(length));
  PKCS12* parsed = d2i_PKCS12_bio(in, nullptr);
  Check(parsed != nullptr, "PKCS12 DER decodes");

  EVP_PKEY* key = nullptr;
  X509* cert = nullptr;
  STACK_OF(X509)* chain = nullptr;
  if (parsed != nullptr) {
    Check(PKCS12_parse(parsed, password, &key, &cert, &chain) == 1,
          "PKCS12 parses with correct password");
    Check(key != nullptr && cert != nullptr, "PKCS12 yields cert and key");
    if (key != nullptr && cert != nullptr) {
      Check(X509_check_private_key(cert, key) == 1,
            "imported certificate matches private key");
      Check(X509_NAME_cmp(X509_get_subject_name(cert),
                          X509_get_subject_name(m.client)) == 0,
            "imported certificate identity preserved");
    }
  }
  EVP_PKEY_free(key);
  X509_free(cert);
  if (chain != nullptr) {
    sk_X509_pop_free(chain, X509_free);
  }
  PKCS12_free(parsed);
  PKCS12_free(p12);
  BIO_free(in);
  BIO_free(out);

  PKCS12* wrong_p12 = PKCS12_create(wrong, "aquascope-test", m.client_key,
                                    m.client, nullptr, 0, 0, 0, 0, 0);
  if (wrong_p12 != nullptr) {
    EVP_PKEY* bad_key = nullptr;
    X509* bad_cert = nullptr;
    STACK_OF(X509)* bad_chain = nullptr;
    Check(PKCS12_parse(wrong_p12, password, &bad_key, &bad_cert, &bad_chain) ==
              0,
          "PKCS12 rejects wrong password");
    EVP_PKEY_free(bad_key);
    X509_free(bad_cert);
    sk_X509_pop_free(bad_chain, X509_free);
    PKCS12_free(wrong_p12);
  }
  ERR_clear_error();
}

}  // namespace

int main() {
#ifdef _WIN32
  WSADATA wsa{};
  if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
    std::fprintf(stderr, "WSAStartup failed\n");
    return 1;
  }
#endif
  OPENSSL_init_ssl(0, nullptr);

  CertMaterial material;
  Check(BuildMaterial(&material), "test CA and certificates generated");
  if (material.ca != nullptr && material.site != nullptr &&
      material.client != nullptr) {
    TestHandshake12(material);
    TestHandshake13(material);
    TestMutualTls(material);
    TestCertificateSemantics(material);
    TestPkcs12(material);
  }
  FreeMaterial(&material);

#ifdef _WIN32
  WSACleanup();
#endif

  if (g_failures != 0) {
    std::fprintf(stderr, "%d TLS probe check(s) failed\n", g_failures);
    PrintErrors("tls");
    return 1;
  }
  std::printf("TLS probe checks passed (OpenSSL %s)\n", OpenSSL_version(OPENSSL_VERSION));
  return 0;
}