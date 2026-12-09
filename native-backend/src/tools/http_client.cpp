#include "http_client.h"
#include "../net/stream.h"

#include <openssl/err.h>
#include <openssl/rand.h>
#include "../streams/ws.h"
#include <openssl/ssl.h>

#include <algorithm>
#include <chrono>
#include <cstring>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#endif

namespace aquascope::tools {
namespace {

constexpr std::size_t kMaxBody = 64u * 1024u * 1024u;

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseSocket(RawSocket socket) { closesocket(socket); }
void SetTimeout(RawSocket socket, uint32_t timeout_ms) {
  DWORD value = timeout_ms;
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO,
             reinterpret_cast<const char*>(&value), sizeof(value));
  setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO,
             reinterpret_cast<const char*>(&value), sizeof(value));
}
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseSocket(RawSocket socket) { ::close(socket); }
void SetTimeout(RawSocket socket, uint32_t timeout_ms) {
  timeval value{};
  value.tv_sec = timeout_ms / 1000;
  value.tv_usec = (timeout_ms % 1000) * 1000;
  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &value, sizeof(value));
  setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &value, sizeof(value));
}
#endif

struct UrlParts {
  std::string scheme;
  std::string host;
  std::string path;
  uint16_t port = 80;
  bool valid = false;
};

UrlParts ParseUrl(const std::string& url) {
  UrlParts parts;
  const std::size_t scheme = url.find("://");
  if (scheme == std::string::npos) {
    return parts;
  }
  parts.scheme = url.substr(0, scheme);
  const bool secure = parts.scheme == "https" || parts.scheme == "wss";
  const std::size_t start = scheme + 3;
  std::size_t stop = url.find_first_of("/?#", start);
  if (stop == std::string::npos) {
    stop = url.size();
  }
  std::string authority = url.substr(start, stop - start);
  const std::size_t at = authority.find('@');
  if (at != std::string::npos) {
    authority = authority.substr(at + 1);
  }
  std::string port_text;
  if(!authority.empty()&&authority[0]=='['){auto close=authority.find(']');if(close==std::string::npos)return parts;parts.host=authority.substr(1,close-1);if(close+1<authority.size()){if(authority[close+1]!=':')return parts;port_text=authority.substr(close+2);}}
  else {auto colon=authority.rfind(':');parts.host=authority.substr(0,colon);if(colon!=std::string::npos)port_text=authority.substr(colon+1);}
  parts.port=secure?443:80;
  if(!port_text.empty()){try{std::size_t used;auto port=std::stoul(port_text,&used);if(used!=port_text.size()||port==0||port>65535)return parts;parts.port=static_cast<uint16_t>(port);}catch(...){return parts;}}
  parts.path = stop == url.size() ? "/" : url.substr(stop);
  if(!parts.path.empty()&&parts.path[0]=='?')parts.path.insert(0,"/");
  auto fragment=parts.path.find('#');if(fragment!=std::string::npos)parts.path.resize(fragment);if(parts.path.empty())parts.path="/";
  parts.valid = !parts.host.empty() && parts.port != 0;
  return parts;
}

RawSocket Connect(const UrlParts& parts, uint32_t timeout_ms,
                  std::string* error) {
  addrinfo hints{};
  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* result = nullptr;
  const std::string port = std::to_string(parts.port);
  if (getaddrinfo(parts.host.c_str(), port.c_str(), &hints, &result) != 0) {
    if (error != nullptr) {
      *error = "dns_failed";
    }
    return kInvalid;
  }
  RawSocket socket_handle = kInvalid;
  for (addrinfo* candidate = result; candidate != nullptr;
       candidate = candidate->ai_next) {
    socket_handle = socket(candidate->ai_family, candidate->ai_socktype,
                           candidate->ai_protocol);
    if (socket_handle == kInvalid) {
      continue;
    }
    SetTimeout(socket_handle, timeout_ms);
    if (connect(socket_handle, candidate->ai_addr,
                static_cast<int>(candidate->ai_addrlen)) == 0) {
      break;
    }
    CloseSocket(socket_handle);
    socket_handle = kInvalid;
  }
  freeaddrinfo(result);
  if (socket_handle == kInvalid && error != nullptr) {
    *error = "connect_failed";
  }
  return socket_handle;
}

bool SendAll(RawSocket socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written = send(socket, data.data() + sent,
                             static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

bool RecvUntil(RawSocket socket, const std::string& terminator,
               std::string* buffer, bool* closed) {
  while (buffer->find(terminator) == std::string::npos) {
    if (buffer->size() > 256u * 1024u) {
      return false;
    }
    char chunk[8192];
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      *closed = true;
      return false;
    }
    buffer->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

bool RecvExact(RawSocket socket, std::size_t length, std::string* out) {
  out->clear();
  out->reserve(length);
  while (out->size() < length) {
    char chunk[8192];
    const std::size_t remaining = length - out->size();
    const int received = recv(socket, chunk,
                              static_cast<int>(std::min(remaining, sizeof(chunk))), 0);
    if (received <= 0) {
      return false;
    }
    out->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

std::string ChunkedPayload(const std::string& raw) {
  std::string payload;
  std::size_t position = 0;
  while (position < raw.size()) {
    const std::size_t line_end = raw.find("\r\n", position);
    if (line_end == std::string::npos) {
      break;
    }
    std::size_t size = 0;
    for (std::size_t index = position; index < line_end; ++index) {
      const char ch = raw[index];
      int digit = -1;
      if (ch >= '0' && ch <= '9') {
        digit = ch - '0';
      } else if (ch >= 'a' && ch <= 'f') {
        digit = ch - 'a' + 10;
      } else if (ch >= 'A' && ch <= 'F') {
        digit = ch - 'A' + 10;
      } else {
        break;
      }
      size = size * 16 + static_cast<std::size_t>(digit);
    }
    if (size == 0) {
      break;
    }
    if (line_end + 2 + size > raw.size()) {
      break;
    }
    payload.append(raw, line_end + 2, size);
    position = line_end + 2 + size + 2;
  }
  return payload;
}

std::string HeaderValue(const std::vector<aquascope::http1::Header>& headers,
                        const std::string& name) {
  const auto values = aquascope::http1::HeaderValues(headers, name);
  return values.empty() ? std::string() : values.front();
}

SSL_CTX* CreateSslContext(const HttpSpec& spec) {
  SSL_CTX* context = SSL_CTX_new(TLS_client_method());
  if (context != nullptr) {
    std::string error;
    if(!net::ConfigureClientTrust(context,spec.ca_directory,spec.ca_pem,&error)){SSL_CTX_free(context);return nullptr;}
  }
  return context;
}

}  // namespace

HttpOutcome ExecuteHttp(const HttpSpec& spec) {
  HttpOutcome outcome;
  const auto started = std::chrono::steady_clock::now();
  const UrlParts parts = ParseUrl(spec.url);
  if (!parts.valid || (parts.scheme!="http"&&parts.scheme!="https")) {
    outcome.error = "invalid_url";
    return outcome;
  }
  const bool secure = parts.scheme == "https";
  std::string error;
  const RawSocket socket_handle = Connect(parts, spec.timeout_ms, &error);
  if (socket_handle == kInvalid) {
    outcome.error = error;
    return outcome;
  }
  SSL_CTX* ssl_context = nullptr;
  SSL* ssl = nullptr;
  if (secure) {
    ssl_context = CreateSslContext(spec);
    if (ssl_context == nullptr) {
      CloseSocket(socket_handle);
      outcome.error = "tls_init_failed";
      return outcome;
    }
    ssl = SSL_new(ssl_context);
    SSL_set_tlsext_host_name(ssl, parts.host.c_str());
    if(net::IsIpLiteral(parts.host))X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl),parts.host.c_str());else SSL_set1_host(ssl,parts.host.c_str());
    SSL_set_fd(ssl, static_cast<int>(socket_handle));
    if (SSL_connect(ssl) != 1) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
      CloseSocket(socket_handle);
      outcome.error = "tls_handshake_failed";
      return outcome;
    }
  }
  const auto send_bytes = [&](const std::string& data) {
    if (ssl != nullptr) {
      std::size_t offset=0;while(offset<data.size()){int size=SSL_write(ssl,data.data()+offset,static_cast<int>(std::min<std::size_t>(data.size()-offset,16384)));if(size<=0)return false;offset+=size;}return true;
    }
    return SendAll(socket_handle, data);
  };
  const auto recv_until = [&](const std::string& terminator,
                              std::string* buffer) {
    if (ssl == nullptr) {
      bool closed = false;
      return RecvUntil(socket_handle, terminator, buffer, &closed);
    }
    while (buffer->find(terminator) == std::string::npos) {
      char chunk[8192];
      const int received = SSL_read(ssl, chunk, sizeof(chunk));
      if (received <= 0) {
        return false;
      }
      buffer->append(chunk, static_cast<std::size_t>(received));
    }
    return true;
  };
  const auto recv_exact = [&](std::size_t length, std::string* out) {
    if (ssl == nullptr) {
      return RecvExact(socket_handle, length, out);
    }
    out->clear();
    while (out->size() < length) {
      char chunk[8192];
      const std::size_t remaining = length - out->size();
      const int received = SSL_read(
          ssl, chunk, static_cast<int>(std::min(remaining, sizeof(chunk))));
      if (received <= 0) {
        return false;
      }
      out->append(chunk, static_cast<std::size_t>(received));
    }
    return true;
  };

  aquascope::http1::RequestHead head;
  head.method = spec.method;
  head.target = parts.path;
  head.version = "HTTP/1.1";
  head.headers = spec.headers;
  std::string host_header = parts.host;
  if ((secure && parts.port != 443) || (!secure && parts.port != 80)) {
    host_header.append(":").append(std::to_string(parts.port));
  }
  bool has_host = false;
  bool has_length = false;
  for (const auto& header : head.headers) {
    const std::string lowered = [&header] {
      std::string value = header.name;
      for (char& ch : value) {
        ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
      }
      return value;
    }();
    if (lowered == "host") {
      has_host = true;
    }
    if (lowered == "content-length") {
      has_length = true;
    }
  }
  if (!has_host) {
    head.headers.push_back({"Host", host_header});
  }
  if (!spec.body.empty() && !has_length) {
    head.headers.push_back({"Content-Length", std::to_string(spec.body.size())});
  }
  std::string wire = aquascope::http1::SerializeRequestHead(head);
  wire.append(spec.body);
  const bool sent = send_bytes(wire);
  if (!sent) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = "write_failed";
    return outcome;
  }
  std::string raw;
  if (!recv_until("\r\n\r\n", &raw)) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = "response_head_incomplete";
    return outcome;
  }
  const std::size_t head_end = raw.find("\r\n\r\n") + 4;
  aquascope::http1::ResponseHead response;
  std::size_t consumed = 0;
  std::string parse_error;
  if (aquascope::http1::ParseResponseHead(raw.substr(0, head_end), &consumed,
                                         &response, &parse_error) !=
      aquascope::http1::ParseStatus::kOk) {
    if (ssl != nullptr) {
      SSL_free(ssl);
      SSL_CTX_free(ssl_context);
    }
    CloseSocket(socket_handle);
    outcome.error = parse_error.empty() ? "response_head_invalid" : parse_error;
    return outcome;
  }
  std::string body = raw.substr(head_end);
  auto framing = aquascope::http1::FramingFromHeaders(response.headers, true);
  if(spec.method=="HEAD"||response.status==204||response.status==304) {framing.kind=http1::BodyKind::kNone;body.clear();}
  if (framing.kind == aquascope::http1::BodyKind::kContentLength) {
    const std::size_t length = static_cast<std::size_t>(framing.length);
    if (length > kMaxBody) {
      outcome.error = "response_body_too_large";
    } else {
      std::string tail;
      if (body.size() < length) {
        if(recv_exact(length-body.size(),&tail))body.append(tail);
        else outcome.error="response_body_incomplete";
      }
      body = body.substr(0, length);
    }
  } else if (framing.kind == aquascope::http1::BodyKind::kChunked) {
    while (true) {
      const auto decoded = aquascope::http1::DecodeChunked(body);
      if (decoded.status == aquascope::http1::ParseStatus::kOk) {
        body = ChunkedPayload(decoded.raw);
        break;
      }
      if (decoded.status == aquascope::http1::ParseStatus::kInvalid) {
        outcome.error = "response_chunked_invalid";
        break;
      }
      char chunk[8192];
      const int received = ssl != nullptr
                               ? SSL_read(ssl, chunk, sizeof(chunk))
                               : recv(socket_handle, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        outcome.error = "response_chunked_incomplete";
        break;
      }
      body.append(chunk, static_cast<std::size_t>(received));
      if (body.size() > kMaxBody) {
        outcome.error = "response_body_too_large";
        break;
      }
    }
  }
  if (ssl != nullptr) {
    SSL_shutdown(ssl);
    SSL_free(ssl);
    SSL_CTX_free(ssl_context);
  }
  CloseSocket(socket_handle);
  if (!outcome.error.empty()) {
    return outcome;
  }
  outcome.ok = true;
  outcome.status = response.status;
  outcome.reason = response.reason;
  outcome.headers = response.headers;
  outcome.body = body;
  outcome.elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                           std::chrono::steady_clock::now() - started)
                           .count();
  return outcome;
}

WsOutcome ExecuteWebSocket(const std::string& url,
                           const std::vector<std::string>& send_messages,
                           uint32_t timeout_ms, const std::string& ca_directory,
                           const std::string& ca_pem) {
  WsOutcome outcome; const auto parts=ParseUrl(url);
  if(!parts.valid || (parts.scheme!="ws" && parts.scheme!="wss")) {outcome.error="invalid_ws_url";return outcome;}
  auto stream=net::Stream::Connect(parts.host,parts.port,&outcome.error,timeout_ms);
  if(!stream) return outcome;
  if(parts.scheme=="wss" && !stream->StartClientTls(parts.host,ca_pem,&outcome.error,false,ca_directory)) return outcome;
  unsigned char nonce[16]; if(RAND_bytes(nonce,sizeof(nonce))!=1){outcome.error="ws_random_failed";return outcome;}
  unsigned char encoded[25]; EVP_EncodeBlock(encoded,nonce,sizeof(nonce)); const std::string key(reinterpret_cast<char*>(encoded));
  const auto expected=streams::WsHandshake({{"Upgrade","websocket"},{"Connection","Upgrade"},{"Sec-WebSocket-Key",key},{"Sec-WebSocket-Version","13"}});
  if(!stream->Write("GET "+parts.path+" HTTP/1.1\r\nHost: "+parts.host+":"+std::to_string(parts.port)+"\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: "+key+"\r\nSec-WebSocket-Version: 13\r\n\r\n")){outcome.error="ws_handshake_write_failed";return outcome;}
  std::string head; http1::ResponseHead response; std::size_t used;
  if(!stream->Head(&head)||http1::ParseResponseHead(head,&used,&response,&outcome.error)!=http1::ParseStatus::kOk){outcome.error="ws_handshake_incomplete";return outcome;}
  outcome.status=response.status;
  if(response.status!=101 || HeaderValue(response.headers,"Sec-WebSocket-Accept")!=expected.accept_key){outcome.error="ws_upgrade_rejected";return outcome;}
  auto send_frame=[&](unsigned opcode,const std::string& bytes){
    if(bytes.size()>kMaxBody)return false;
    unsigned char mask[4]; if(RAND_bytes(mask,4)!=1)return false;
    std::string frame(1,static_cast<char>(0x80|opcode));
    if(bytes.size()<126)frame+=static_cast<char>(0x80|bytes.size());
    else if(bytes.size()<=65535){frame+=static_cast<char>(0xfe);frame+=static_cast<char>(bytes.size()>>8);frame+=static_cast<char>(bytes.size());}
    else{frame+=static_cast<char>(0xff);for(int shift=56;shift>=0;shift-=8)frame+=static_cast<char>(static_cast<uint64_t>(bytes.size())>>shift);}
    frame.append(reinterpret_cast<char*>(mask),4);
    for(std::size_t i=0;i<bytes.size();++i)frame+=static_cast<char>(static_cast<unsigned char>(bytes[i])^mask[i%4]);
    return stream->Write(frame);
  };
  streams::WsParser parser; parser.SetClientMode(true); streams::WsMessageAssembler assembler;
  for(const auto& message:send_messages){
    if(!send_frame(1,message)){outcome.error="ws_write_failed";return outcome;}
    bool received=false;
    while(!received){char bytes[16384];int n=stream->Read(bytes,sizeof(bytes));if(n<=0){outcome.error="ws_read_failed";return outcome;}
      std::vector<streams::WsFrame> frames;
      if(parser.Feed(std::string(bytes,n),&frames,&outcome.error)==streams::WsParseStatus::kInvalid)return outcome;
      for(const auto& frame:frames){
        if(frame.opcode==streams::WsOpcode::kPing){if(!send_frame(10,frame.payload)){outcome.error="ws_write_failed";return outcome;}continue;}
        if(frame.opcode==streams::WsOpcode::kPong)continue;
        if(frame.opcode==streams::WsOpcode::kClose){outcome.error="ws_closed";return outcome;}
        streams::WsMessage joined;
        if(assembler.Add(frame,&joined,&outcome.error)){outcome.messages.push_back(joined.payload);received=true;}
        else if(!outcome.error.empty())return outcome;
      }
    }
  }
  send_frame(8,""); outcome.ok=true;return outcome;
}

}  // namespace aquascope::tools
