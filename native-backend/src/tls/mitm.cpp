#include "mitm.h"

#include "../http1/relay.h"

#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <vector>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <sys/select.h>
#include <sys/socket.h>
#include <netdb.h>
#include <unistd.h>
#endif

namespace aquascope::tls {
namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

bool IsIpAddress(const std::string& host) {
  bool has_colon = false;
  int dots = 0;
  for (const char ch : host) {
    if (ch == ':') {
      has_colon = true;
    } else if (ch == '.') {
      ++dots;
    } else if (!std::isdigit(static_cast<unsigned char>(ch)) && ch != 'a' &&
               ch != 'b' && ch != 'c' && ch != 'd' && ch != 'e' && ch != 'f' &&
               ch != 'A' && ch != 'B' && ch != 'C' && ch != 'D' && ch != 'E' &&
               ch != 'F') {
      return false;
    }
  }
  return has_colon || dots == 3;
}

X509* PemToX509(const std::string& pem) {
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

int ConnectUpstream(const std::string& host,int port) {
  addrinfo hints{};hints.ai_family=AF_UNSPEC;hints.ai_socktype=SOCK_STREAM;
  addrinfo* addresses=nullptr;
  if(getaddrinfo(host.c_str(),std::to_string(port).c_str(),&hints,&addresses)!=0)return -1;
  RawSocket result=static_cast<RawSocket>(-1);
  for(auto* address=addresses;address;address=address->ai_next){
    auto fd=socket(address->ai_family,address->ai_socktype,address->ai_protocol);
    if(fd==static_cast<RawSocket>(-1))continue;
    if(connect(fd,address->ai_addr,static_cast<int>(address->ai_addrlen))==0){result=fd;break;}
    CloseRaw(fd);
  }
  freeaddrinfo(addresses);return static_cast<int>(result);
}

struct SniContext {
  MitmServer* server = nullptr;
  CertificateAuthority* authority = nullptr;
  const std::string* connect_host = nullptr;
};

std::string AlpnWire(const std::vector<std::string>& protocols) {
  std::string wire;
  for (const std::string& protocol : protocols) {
    if (protocol.empty() || protocol.size() > 255) {
      continue;
    }
    wire.push_back(static_cast<char>(protocol.size()));
    wire += protocol;
  }
  return wire;
}

int AlpnSelect(SSL* ssl, const unsigned char** out, unsigned char* outlen,
               const unsigned char* in, unsigned int inlen, void* arg) {
  (void)ssl;
  auto* options = static_cast<MitmOptions*>(arg);
  for(const auto& protocol:options->alpn_protocols) {
    unsigned int offset=0;
    while(offset<inlen){auto length=in[offset++];if(offset+length>inlen)return SSL_TLSEXT_ERR_ALERT_FATAL;
      if(length==protocol.size()&&std::memcmp(in+offset,protocol.data(),length)==0){*out=in+offset;*outlen=length;return SSL_TLSEXT_ERR_OK;}offset+=length;}
  }
  return SSL_TLSEXT_ERR_NOACK;
}

int SniCallback(SSL* ssl, int* alert, void* arg) {
  (void)alert;
  auto* context = static_cast<SniContext*>(arg);
  const char* sni = SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
  const std::string host =
      sni != nullptr && *sni != '\0' ? std::string(sni) : *context->connect_host;
  if (host.empty()) {
    return SSL_TLSEXT_ERR_ALERT_FATAL;
  }
  CertificateMaterial material;
  std::string error;
  if (context->authority->IssueCached(host, IsIpAddress(host), &material,
                                      &error) != TlsStatus::kOk) {
    return SSL_TLSEXT_ERR_ALERT_FATAL;
  }
  X509* cert = PemToX509(material.cert_pem);
  EVP_PKEY* key = PemToKey(material.key_pem);
  if (cert == nullptr || key == nullptr) {
    X509_free(cert);
    EVP_PKEY_free(key);
    return SSL_TLSEXT_ERR_ALERT_FATAL;
  }
  const bool ok = SSL_use_certificate(ssl, cert) == 1 &&
                  SSL_use_PrivateKey(ssl, key) == 1;
  X509_free(cert);
  EVP_PKEY_free(key);
  return ok ? SSL_TLSEXT_ERR_OK : SSL_TLSEXT_ERR_ALERT_FATAL;
}

bool PumpTls(SSL* client, SSL* upstream, MitmResult* result,
             uint32_t idle_timeout_ms) {
  bool client_open = true;
  bool upstream_open = true;
  const int client_fd = SSL_get_fd(client);
  const int upstream_fd = SSL_get_fd(upstream);
  while (client_open || upstream_open) {
    fd_set read_set;
    FD_ZERO(&read_set);
    if (client_open) {
      FD_SET(client_fd, &read_set);
    }
    if (upstream_open) {
      FD_SET(upstream_fd, &read_set);
    }
    timeval timeout{};
    timeout.tv_sec = static_cast<long>(idle_timeout_ms / 1000);
    timeout.tv_usec = static_cast<long>((idle_timeout_ms % 1000) * 1000);
    const int max_fd = std::max(client_fd, upstream_fd);
    const int selected =
        select(max_fd + 1, &read_set, nullptr, nullptr, &timeout);
    if (selected <= 0) {
      return true;
    }
    if (client_open && FD_ISSET(client_fd, &read_set)) {
      char buffer[16384];
      const int read = SSL_read(client, buffer, sizeof(buffer));
      if (read <= 0) {
        client_open = false;
        SSL_shutdown(upstream);
      } else {
        int written = 0;
        while (written < read) {
          const int chunk = SSL_write(upstream, buffer + written, read - written);
          if (chunk <= 0) {
            result->error = "upstream_write_failed";
            return false;
          }
          written += chunk;
        }
        result->client_to_upstream += static_cast<uint64_t>(read);
      }
    }
    if (upstream_open && FD_ISSET(upstream_fd, &read_set)) {
      char buffer[16384];
      const int read = SSL_read(upstream, buffer, sizeof(buffer));
      if (read <= 0) {
        upstream_open = false;
        SSL_shutdown(client);
      } else {
        int written = 0;
        while (written < read) {
          const int chunk = SSL_write(client, buffer + written, read - written);
          if (chunk <= 0) {
            result->error = "client_write_failed";
            return false;
          }
          written += chunk;
        }
        result->upstream_to_client += static_cast<uint64_t>(read);
      }
    }
  }
  return true;
}

}  // namespace

MitmServer::MitmServer(CertificateAuthority* authority, MitmOptions options)
    : authority_(authority), options_(std::move(options)) {}

bool MitmServer::decrypt_available() const {
  return authority_ != nullptr && authority_->Valid();
}

MitmResult MitmServer::Handle(intptr_t client_socket, const std::string& host,
                              int upstream_port,
                              const std::string& initial_client_bytes) {
  MitmResult result;
  if (host.empty() || upstream_port <= 0) {
    result.status = TlsStatus::kHandshakeFailed;
    result.error = "invalid_target";
    return result;
  }

  if (!decrypt_available()) {
    const int upstream = (options_.connect_upstream ? static_cast<int>(options_.connect_upstream(host,upstream_port)) : ConnectUpstream(host,upstream_port));
    if (upstream < 0) {
      result.status = TlsStatus::kHandshakeFailed;
      result.error = "upstream_connect_failed";
      return result;
    }
    const auto relay = http1::RelayBidirectional(
        static_cast<intptr_t>(client_socket), upstream, initial_client_bytes,
        10000);
    CloseRaw(static_cast<RawSocket>(upstream));
    result.status = relay.ok ? TlsStatus::kRelayOnly : TlsStatus::kHandshakeFailed;
    result.relayed = true;
    result.client_to_upstream = relay.client_to_upstream;
    result.upstream_to_client = relay.upstream_to_client;
    result.error = relay.error;
    return result;
  }

  SSL_CTX* server_context = SSL_CTX_new(TLS_server_method());
  SniContext sni_context;
  sni_context.server = this;
  sni_context.authority = authority_;
  sni_context.connect_host = &host;
  SSL_CTX_set_tlsext_servername_callback(server_context, SniCallback);
  SSL_CTX_set_tlsext_servername_arg(server_context, &sni_context);
  SSL_CTX_set_alpn_select_cb(server_context, AlpnSelect, &options_);
  SSL_CTX_set_min_proto_version(server_context, TLS1_2_VERSION);

  SSL* client_ssl = SSL_new(server_context);
  SSL_set_fd(client_ssl, static_cast<int>(client_socket));
  if (!initial_client_bytes.empty()) {
    BIO* membio = BIO_new_mem_buf(initial_client_bytes.data(),
                                  static_cast<int>(initial_client_bytes.size()));
    BIO* socket_bio = BIO_new_socket(static_cast<int>(client_socket), BIO_NOCLOSE);
    BIO_push(membio, socket_bio);
    SSL_set_bio(client_ssl, membio, socket_bio);
  }
  const int accept_rc = SSL_accept(client_ssl);
  if (accept_rc != 1) {
    result.status = TlsStatus::kHandshakeFailed;
    result.error = "client_handshake_failed";
    SSL_free(client_ssl);
    SSL_CTX_free(server_context);
    return result;
  }
  const unsigned char* selected_alpn = nullptr;
  unsigned int selected_alpn_length = 0;
  SSL_get0_alpn_selected(client_ssl, &selected_alpn, &selected_alpn_length);
  if (selected_alpn != nullptr) {
    result.alpn.assign(reinterpret_cast<const char*>(selected_alpn),
                       selected_alpn_length);
  }

  const int upstream_socket = (options_.connect_upstream ? static_cast<int>(options_.connect_upstream(host,upstream_port)) : ConnectUpstream(host,upstream_port));
  if (upstream_socket < 0) {
    result.status = TlsStatus::kHandshakeFailed;
    result.error = "upstream_connect_failed";
    SSL_free(client_ssl);
    SSL_CTX_free(server_context);
    return result;
  }

  SSL_CTX* client_context = SSL_CTX_new(TLS_client_method());
  SSL_CTX_set_min_proto_version(client_context, TLS1_2_VERSION);
  SSL_CTX_set_default_verify_paths(client_context);
  const std::string alpn_wire = AlpnWire(options_.alpn_protocols);
  if (!alpn_wire.empty()) {
    SSL_CTX_set_alpn_protos(
        client_context,
        reinterpret_cast<const unsigned char*>(alpn_wire.data()),
        static_cast<unsigned int>(alpn_wire.size()));
  }
  if (!options_.upstream_ca_pem.empty()) {
    X509* ca = PemToX509(options_.upstream_ca_pem);
    if (ca != nullptr) {
      X509_STORE_add_cert(SSL_CTX_get_cert_store(client_context), ca);
      X509_free(ca);
    }
  }
  SSL_CTX_set_verify(client_context,
                     options_.verify_upstream ? SSL_VERIFY_PEER : SSL_VERIFY_NONE,
                     nullptr);
  SSL* upstream_ssl = SSL_new(client_context);
  SSL_set_fd(upstream_ssl, upstream_socket);
  SSL_set_tlsext_host_name(upstream_ssl, host.c_str());
  if (options_.verify_upstream) {
    SSL_set1_host(upstream_ssl, host.c_str());
  }
  if (SSL_connect(upstream_ssl) != 1) {
    result.status = TlsStatus::kHandshakeFailed;
    result.error = "upstream_handshake_failed";
    SSL_free(upstream_ssl);
    SSL_CTX_free(client_context);
    CloseRaw(static_cast<RawSocket>(upstream_socket));
    SSL_free(client_ssl);
    SSL_CTX_free(server_context);
    return result;
  }

  if (!PumpTls(client_ssl, upstream_ssl, &result, 10000)) {
    result.status = TlsStatus::kHandshakeFailed;
  }

  SSL_shutdown(upstream_ssl);
  SSL_free(upstream_ssl);
  SSL_CTX_free(client_context);
  CloseRaw(static_cast<RawSocket>(upstream_socket));
  SSL_shutdown(client_ssl);
  SSL_free(client_ssl);
  SSL_CTX_free(server_context);
  return result;
}

}  // namespace aquascope::tls
