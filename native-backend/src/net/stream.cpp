#include "stream.h"

#include <openssl/pem.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>

#include "../storage/sha256.h"
#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif
namespace aquascope::net {
namespace {
void Close(SocketHandle fd) {
#ifdef _WIN32
  closesocket(static_cast<SOCKET>(fd));
#else
  ::close(static_cast<int>(fd));
#endif
}
bool TransientSocketFailure() {
#ifdef _WIN32
  const int error = WSAGetLastError();
  return error == WSAEWOULDBLOCK || error == WSAETIMEDOUT ||
         error == WSAEINTR;
#else
  return errno == EAGAIN || errno == EWOULDBLOCK || errno == ETIMEDOUT ||
         errno == EINTR;
#endif
}
int BioRead(BIO* bio, char* data, int length) {
  BIO_clear_retry_flags(bio);
  auto* stream = static_cast<Stream*>(BIO_get_data(bio));
  const int n = stream->ReadRaw(data, length);
  if (n > 0) stream->RecordHandshakeBytes(data, n);
  // The sockets are blocking with SO_RCVTIMEO. A timeout/WOULDBLOCK is not a
  // fatal TLS error: without the retry flag OpenSSL records a syscall failure
  // and the whole SSL object becomes unusable, which later surfaces as
  // seemingly unrelated SSL_write errors.
  if (n < 0 && TransientSocketFailure()) BIO_set_retry_read(bio);
  return n;
}
int BioWrite(BIO* bio, const char* data, int length) {
  BIO_clear_retry_flags(bio);
  auto* stream = static_cast<Stream*>(BIO_get_data(bio));
  if (stream->SuppressAlertRecord(data, length)) return length;
  const int n = stream->WriteRaw(data, length);
  if (n < 0 && TransientSocketFailure()) BIO_set_retry_write(bio);
  return n;
}
long BioCtrl(BIO*, int command, long, void*) {
  return command == BIO_CTRL_FLUSH ? 1 : 0;
}
BIO_METHOD* Method() {
  static BIO_METHOD* method = [] {
    auto* m = BIO_meth_new(BIO_TYPE_SOURCE_SINK, "aquascope transport");
    BIO_meth_set_read(m, BioRead);
    BIO_meth_set_write(m, BioWrite);
    BIO_meth_set_ctrl(m, BioCtrl);
    return m;
  }();
  return method;
}
int SelectAlpn(SSL*, const unsigned char** out, unsigned char* size,
               const unsigned char* in, unsigned int length, void* arg) {
  static const unsigned char h2[] = "\x02h2\x08http/1.1";
  static const unsigned char h1[] = "\x08http/1.1";
  bool use_h2 = arg != nullptr;
  const auto* wire = use_h2 ? h2 : h1;
  const auto count = use_h2 ? sizeof(h2) - 1 : sizeof(h1) - 1;
  return SSL_select_next_proto(const_cast<unsigned char**>(out), size, wire,
                               static_cast<unsigned int>(count), in,
                               length) == OPENSSL_NPN_NEGOTIATED
             ? SSL_TLSEXT_ERR_OK
             : SSL_TLSEXT_ERR_NOACK;
}
int SelectSni(SSL* ssl, int*, void* arg) {
  const char* host = SSL_get_servername(ssl, TLSEXT_NAMETYPE_host_name);
  return !host || static_cast<Stream*>(arg)->SetCertificate(host)
             ? SSL_TLSEXT_ERR_OK
             : SSL_TLSEXT_ERR_ALERT_FATAL;
}
}  // namespace
bool ConfigureClientTrust(SSL_CTX* context, const std::string& directory,
                          const std::string& ca_pem, std::string* error) {
  SSL_CTX_set_verify(context, SSL_VERIFY_PEER, nullptr);
  SSL_CTX_set_default_verify_paths(context);
  if (!directory.empty()) {
    static std::mutex mutex;
    static std::map<std::string, std::shared_ptr<X509_STORE>> stores;
    std::lock_guard<std::mutex> guard(mutex);
    auto key = directory + "/" + crypto::Sha256Hex(ca_pem);
    auto found = stores.find(key);
    if (found == stores.end()) {
      auto store =
          std::shared_ptr<X509_STORE>(X509_STORE_new(), X509_STORE_free);
      std::error_code ec;
      for (const auto& file :
           std::filesystem::directory_iterator(directory, ec)) {
        if (!file.is_regular_file(ec)) continue;
        BIO* bio = BIO_new_file(file.path().string().c_str(), "rb");
        if (!bio) continue;
        X509* cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
        if (!cert) {
          BIO_reset(bio);
          cert = d2i_X509_bio(bio, nullptr);
        }
        if (cert) {
          X509_STORE_add_cert(store.get(), cert);
          X509_free(cert);
        }
        BIO_free(bio);
      }
      if (ec) {
        *error = "system_directory_unreadable";
        return false;
      }
      if (stores.size() >= 8) stores.erase(stores.begin());
      found = stores.emplace(key, std::move(store)).first;
    }
    X509_STORE_up_ref(found->second.get());
    SSL_CTX_set_cert_store(context, found->second.get());
  }

  if (!ca_pem.empty()) {
    BIO* bio = BIO_new_mem_buf(ca_pem.data(), static_cast<int>(ca_pem.size()));
    while (X509* cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr)) {
      X509_STORE_add_cert(SSL_CTX_get_cert_store(context), cert);
      X509_free(cert);
    }
    BIO_free(bio);
  }
  return true;
}
Stream::Stream(SocketHandle fd, bool owned) : socket_(fd), owned_(owned) {}
Stream::~Stream() {
  if (ssl_) SSL_free(ssl_);
  if (context_) SSL_CTX_free(context_);
  if (owned_ && socket_ >= 0) Close(socket_);
}
std::unique_ptr<Stream> Stream::Connect(const std::string& host, uint16_t port,
                                        std::string* error, uint32_t timeout) {
  SocketHandle fd = -1;
  HostsResolver resolver;
  if (ConnectHost(host, port, static_cast<int>(timeout), resolver, &fd,
                  error) != UpstreamStatus::kOk)
    return {};
#ifdef _WIN32
  DWORD ms = timeout;
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<char*>(&ms),
             sizeof(ms));
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<char*>(&ms),
             sizeof(ms));
#else
  timeval tv{static_cast<long>(timeout / 1000),
             static_cast<long>((timeout % 1000) * 1000)};
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
#endif
  return std::make_unique<Stream>(fd, true);
}
std::unique_ptr<Stream> Stream::ConnectResolved(const std::string& address,
                                                 uint16_t port,
                                                 std::string* error,
                                                 uint32_t timeout_ms) {
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = AI_NUMERICHOST;
  addrinfo* result = nullptr;
  if (getaddrinfo(address.c_str(), std::to_string(port).c_str(), &hints,
                  &result) != 0 ||
      result == nullptr) {
    if (error != nullptr) *error = "unclassified_address";
    return {};
  }
  const SocketHandle invalid =
#ifdef _WIN32
      static_cast<SocketHandle>(INVALID_SOCKET);
#else
      static_cast<SocketHandle>(-1);
#endif
  SocketHandle fd = invalid;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    fd = ::socket(candidate->ai_family, candidate->ai_socktype,
                  candidate->ai_protocol);
    if (fd == invalid) continue;
#ifdef _WIN32
    DWORD ms = timeout_ms;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<char*>(&ms),
               sizeof(ms));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<char*>(&ms),
               sizeof(ms));
#else
    timeval tv{static_cast<long>(timeout_ms / 1000),
               static_cast<long>((timeout_ms % 1000) * 1000)};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
#endif
    if (connect(fd, candidate->ai_addr,
                static_cast<int>(candidate->ai_addrlen)) == 0)
      break;
#ifdef _WIN32
    closesocket(fd);
#else
    ::close(fd);
#endif
    fd = invalid;
  }
  freeaddrinfo(result);
  if (fd == invalid) {
    if (error != nullptr) *error = "connect_failed";
    return {};
  }
  return std::make_unique<Stream>(fd, true);
}

int Stream::ReadRaw(char* data, std::size_t count) {
  if (!input_.empty()) {
    auto n = std::min(count, input_.size());
    std::memcpy(data, input_.data(), n);
    input_.erase(0, n);
    return static_cast<int>(n);
  }
  return recv(socket_, data,
              static_cast<int>(std::min<std::size_t>(count, INT_MAX)), 0);
}
int Stream::WriteRaw(const char* data, std::size_t count) {
#ifdef MSG_NOSIGNAL
  return send(socket_, data, std::min<std::size_t>(count, INT_MAX),
              MSG_NOSIGNAL);
#else
  return send(socket_, data,
              static_cast<int>(std::min<std::size_t>(count, INT_MAX)), 0);
#endif
}
int Stream::Read(char* data, std::size_t count) {
  last_read_error_ = 0;
  last_ssl_error_ = SSL_ERROR_NONE;
  if (!application_input_.empty()) {
    auto n = std::min(count, application_input_.size());
    std::memcpy(data, application_input_.data(), n);
    application_input_.erase(0, n);
    return static_cast<int>(n);
  }
  if (!ssl_) {
    const int n = ReadRaw(data, count);
    if (n <= 0) {
#ifdef _WIN32
      last_read_error_ = n == 0 ? 0 : WSAGetLastError();
#else
      last_read_error_ = n == 0 ? 0 : errno;
#endif
    }
    return n;
  }
  const int n =
      SSL_read(ssl_, data, static_cast<int>(std::min<std::size_t>(count, INT_MAX)));
  if (n <= 0) {
    last_ssl_error_ = SSL_get_error(ssl_, n);
    if (last_ssl_error_ == SSL_ERROR_SYSCALL) {
#ifdef _WIN32
      last_read_error_ = WSAGetLastError();
#else
      last_read_error_ = errno;
#endif
    }
  }
  return n;
}

bool Stream::LastReadRetryable() const {
  if (last_ssl_error_ == SSL_ERROR_WANT_READ ||
      last_ssl_error_ == SSL_ERROR_WANT_WRITE)
    return true;
  if (last_ssl_error_ == SSL_ERROR_SYSCALL) {
#ifdef _WIN32
    return last_read_error_ == WSAEWOULDBLOCK ||
           last_read_error_ == WSAETIMEDOUT ||
           last_read_error_ == WSAEINTR;
#else
    return last_read_error_ == EAGAIN || last_read_error_ == EWOULDBLOCK ||
           last_read_error_ == ETIMEDOUT || last_read_error_ == EINTR;
#endif
  }
  if (last_ssl_error_ != SSL_ERROR_NONE) return false;
  if (last_read_error_ == 0) return false;
#ifdef _WIN32
  return last_read_error_ == WSAEWOULDBLOCK ||
         last_read_error_ == WSAETIMEDOUT || last_read_error_ == WSAEINTR;
#else
  return last_read_error_ == EAGAIN || last_read_error_ == EWOULDBLOCK ||
         last_read_error_ == ETIMEDOUT || last_read_error_ == EINTR;
#endif
}
bool Stream::Write(const std::string& data) {
  std::size_t pos = 0;
  while (pos < data.size()) {
    int n = ssl_ ? SSL_write(ssl_, data.data() + pos,
                             static_cast<int>(std::min<std::size_t>(
                                 data.size() - pos, INT_MAX)))
                 : WriteRaw(data.data() + pos, data.size() - pos);
    if (n <= 0) return false;
    pos += n;
  }
  return true;
}
bool Stream::Exact(std::size_t count, std::string* out) {
  out->clear();
  char data[16384];
  while (out->size() < count) {
    int n = Read(data, std::min(sizeof(data), count - out->size()));
    if (n <= 0) return false;
    out->append(data, n);
  }
  return true;
}
bool Stream::Line(std::string* out) {
  out->clear();
  char c;
  while (out->size() < 256u * 1024u) {
    if (Read(&c, 1) != 1) return false;
    out->push_back(c);
    if (out->size() >= 2 && out->compare(out->size() - 2, 2, "\r\n") == 0)
      return true;
  }
  return false;
}
bool Stream::Head(std::string* out, std::size_t limit) {
  out->clear();
  std::string line;
  while (out->size() < limit && Line(&line)) {
    *out += line;
    if (line == "\r\n") return true;
  }
  return false;
}
void Stream::PutBack(std::string bytes) {
  if (ssl_)
    application_input_ = std::move(bytes) + application_input_;
  else
    input_ = std::move(bytes) + input_;
}
bool Stream::Ready(uint32_t timeout) const {
  if (!application_input_.empty() || !input_.empty() ||
      (ssl_ && SSL_pending(ssl_) > 0))
    return true;
  fd_set reads;
  FD_ZERO(&reads);
  FD_SET(socket_, &reads);
  timeval tv{static_cast<long>(timeout / 1000),
             static_cast<long>((timeout % 1000) * 1000)};
  return select(static_cast<int>(socket_ + 1), &reads, nullptr, nullptr, &tv) >
         0;
}
std::string Stream::Protocol() const {
  const unsigned char* selected = nullptr;
  unsigned int length = 0;
  if (ssl_) SSL_get0_alpn_selected(ssl_, &selected, &length);
  return selected ? std::string(reinterpret_cast<const char*>(selected), length)
                  : "http/1.1";
}
void Stream::BeginServerHandshakeCapture() {
  handshake_bytes_.clear();
  wrote_server_handshake_ = false;
  capturing_handshake_ = true;
  suppress_alerts_ = true;
}
std::string Stream::TakeServerHandshakeBytes() {
  std::string bytes = std::move(handshake_bytes_);
  handshake_bytes_.clear();
  return bytes;
}
void Stream::RecordHandshakeBytes(const char* data, int length) {
  if (!capturing_handshake_ || data == nullptr || length <= 0) return;
  // The replay only needs the client's opening flight. Cap the buffer so a
  // peer cannot grow memory during an aborted handshake.
  constexpr std::size_t kMaxRecorded = 128u * 1024u;
  if (handshake_bytes_.size() >= kMaxRecorded) return;
  const std::size_t room = kMaxRecorded - handshake_bytes_.size();
  handshake_bytes_.append(data, std::min<std::size_t>(room,
                                                     static_cast<std::size_t>(length)));
}
bool Stream::SuppressAlertRecord(const char* data, int length) {
  if (data == nullptr || length <= 0) return false;
  const auto type = static_cast<unsigned char>(data[0]);
  if (!suppress_alerts_) {
    // 22 is the TLS handshake content type: once anything of ours reaches the
    // client, a raw replay of its ClientHello would desynchronise its state.
    if (type == 22) wrote_server_handshake_ = true;
    return false;
  }
  if (type == 21) return true;  // drop our alert, the peer must keep waiting
  if (type == 22) wrote_server_handshake_ = true;
  return false;
}
void Stream::DropTls() {
  if (ssl_ != nullptr) {
    SSL_free(ssl_);
    ssl_ = nullptr;
  }
  if (context_ != nullptr) {
    SSL_CTX_free(context_);
    context_ = nullptr;
  }
  authority_ = nullptr;
  application_input_.clear();
  capturing_handshake_ = false;
  suppress_alerts_ = false;
}
bool Stream::SetCertificate(const std::string& host) {
  tls::CertificateMaterial material;
  std::string error;
  if (!authority_ || authority_->IssueCached(host, IsIpLiteral(host), &material,
                                             &error) != tls::TlsStatus::kOk)
    return false;
  BIO* cert_bio = BIO_new_mem_buf(material.cert_pem.data(),
                                  static_cast<int>(material.cert_pem.size()));
  BIO* key_bio = BIO_new_mem_buf(material.key_pem.data(),
                                 static_cast<int>(material.key_pem.size()));
  X509* cert = PEM_read_bio_X509(cert_bio, nullptr, nullptr, nullptr);
  EVP_PKEY* key = PEM_read_bio_PrivateKey(key_bio, nullptr, nullptr, nullptr);
  bool ok = cert && key && SSL_use_certificate(ssl_, cert) == 1 &&
            SSL_use_PrivateKey(ssl_, key) == 1;
  X509_free(cert);
  EVP_PKEY_free(key);
  BIO_free(cert_bio);
  BIO_free(key_bio);
  if (!ok) return false;
  // The leaf is signed directly by the root CA, so send the chain explicitly.
  // Clients that only build a path from the presented chain (instead of
  // assuming the leaf issuer is already trusted) otherwise abort with an
  // unknown-issuer alert even when the root is installed.
  const std::string ca_pem = authority_->CaPem();
  if (!ca_pem.empty()) {
    BIO* ca_bio = BIO_new_mem_buf(ca_pem.data(), static_cast<int>(ca_pem.size()));
    if (ca_bio != nullptr) {
      X509* ca = PEM_read_bio_X509(ca_bio, nullptr, nullptr, nullptr);
      if (ca != nullptr) {
        SSL_add1_chain_cert(ssl_, ca);
        X509_free(ca);
      }
      BIO_free(ca_bio);
    }
  }
  return true;
}
bool Stream::StartServerTls(tls::CertificateAuthority* authority,
                            const std::string& host, bool http2,
                            std::string* error,
                            const std::string& client_ca_pem) {
  authority_ = authority;
  context_ = SSL_CTX_new(TLS_server_method());
  if (!context_) {
    *error = "tls_context_failed";
    return false;
  }
  SSL_CTX_set_min_proto_version(context_, TLS1_2_VERSION);
  if (!client_ca_pem.empty()) {
    if (!ConfigureClientTrust(context_, "", client_ca_pem, error)) return false;
    SSL_CTX_set_verify(
        context_, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT, nullptr);
  }
  SSL_CTX_set_alpn_select_cb(context_, SelectAlpn, http2 ? this : nullptr);
  SSL_CTX_set_tlsext_servername_callback(context_, SelectSni);
  SSL_CTX_set_tlsext_servername_arg(context_, this);
  ssl_ = SSL_new(context_);
  if (!ssl_ || !SetCertificate(host)) {
    *error = "tls_certificate_failed";
    return false;
  }
  auto* bio = BIO_new(Method());
  BIO_set_data(bio, this);
  BIO_set_init(bio, 1);
  SSL_set_bio(ssl_, bio, bio);
  BeginServerHandshakeCapture();
  if (SSL_accept(ssl_) != 1) {
    // Keep the recorded ClientHello for the caller's fail-open replay, but stop
    // suppressing alerts so the passthrough path behaves like a normal socket.
    capturing_handshake_ = false;
    suppress_alerts_ = false;
    *error = "client_tls_handshake_failed";
    return false;
  }
  capturing_handshake_ = false;
  suppress_alerts_ = false;
  handshake_bytes_.clear();
  return true;
}
bool Stream::StartClientTls(const std::string& host, const std::string& ca_pem,
                            std::string* error, bool http2,
                            const std::string& ca_directory,
                            const tls::ClientCertificate* certificate) {
  context_ = SSL_CTX_new(TLS_client_method());
  if (!context_) {
    *error = "tls_context_failed";
    return false;
  }
  SSL_CTX_set_min_proto_version(context_, TLS1_2_VERSION);
  static const unsigned char h2[] = "\x02h2\x08http/1.1";
  static const unsigned char h1[] = "\x08http/1.1";
  SSL_CTX_set_alpn_protos(context_, http2 ? h2 : h1,
                          http2 ? sizeof(h2) - 1 : sizeof(h1) - 1);
  if (!ConfigureClientTrust(context_, ca_directory, ca_pem, error))
    return false;
  if (certificate) {
    BIO* cert_bio =
        BIO_new_mem_buf(certificate->cert_pem.data(),
                        static_cast<int>(certificate->cert_pem.size()));
    BIO* key_bio =
        BIO_new_mem_buf(certificate->key_pem.data(),
                        static_cast<int>(certificate->key_pem.size()));
    X509* cert = PEM_read_bio_X509(cert_bio, nullptr, nullptr, nullptr);
    EVP_PKEY* key = PEM_read_bio_PrivateKey(key_bio, nullptr, nullptr, nullptr);
    bool ok = cert && key && SSL_CTX_use_certificate(context_, cert) == 1 &&
              SSL_CTX_use_PrivateKey(context_, key) == 1 &&
              SSL_CTX_check_private_key(context_) == 1;
    X509_free(cert);
    EVP_PKEY_free(key);
    BIO_free(cert_bio);
    BIO_free(key_bio);
    if (!ok) {
      *error = "client_certificate_invalid";
      return false;
    }
    for (const auto& pem : certificate->chain_pem) {
      BIO* bio = BIO_new_mem_buf(pem.data(), static_cast<int>(pem.size()));
      X509* extra = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
      BIO_free(bio);
      if (!extra || SSL_CTX_add_extra_chain_cert(context_, extra) != 1) {
        X509_free(extra);
        *error = "client_certificate_chain_invalid";
        return false;
      }
    }
  }
  ssl_ = SSL_new(context_);
  if (!ssl_) {
    *error = "tls_session_failed";
    return false;
  }
  SSL_set_tlsext_host_name(ssl_, host.c_str());
  if (IsIpLiteral(host))
    X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl_), host.c_str());
  else
    SSL_set1_host(ssl_, host.c_str());
  SSL_set_fd(ssl_, static_cast<int>(socket_));
  if (SSL_connect(ssl_) != 1) {
    *error = "upstream_tls_verification_failed";
    return false;
  }
  return true;
}
}  // namespace aquascope::net
