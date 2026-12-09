#include "upstream.h"

#include <atomic>
#include <cstdio>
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

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

using aquascope::net::BypassMatcher;
using aquascope::net::HostsResolver;
using aquascope::net::UpstreamStatus;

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
  const RawSocket handle = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(handle, reinterpret_cast<sockaddr*>(&address), sizeof(address)) !=
      0) {
    CloseRaw(handle);
    return kInvalidSocket;
  }
  return handle;
}

bool ReadExactRaw(RawSocket socket, std::string* buffer, std::size_t length) {
  while (buffer->size() < length) {
    char chunk[2048];
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      return false;
    }
    buffer->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

bool SendRawData(RawSocket socket, const std::string& data) {
  std::size_t sent = 0;
  while (sent < data.size()) {
    const int written =
        send(socket, data.data() + sent, static_cast<int>(data.size() - sent), 0);
    if (written <= 0) {
      return false;
    }
    sent += static_cast<std::size_t>(written);
  }
  return true;
}

struct Reader {
  RawSocket socket = kInvalidSocket;
  std::string buffer;

  bool Read(std::size_t length, std::string* out) {
    while (buffer.size() < length) {
      char chunk[2048];
      const int received = recv(socket, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        return false;
      }
      buffer.append(chunk, static_cast<std::size_t>(received));
    }
    *out = buffer.substr(0, length);
    buffer.erase(0, length);
    return true;
  }

  bool ReadUntil(const std::string& terminator, std::string* out) {
    while (buffer.find(terminator) == std::string::npos) {
      char chunk[2048];
      const int received = recv(socket, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        return false;
      }
      buffer.append(chunk, static_cast<std::size_t>(received));
    }
    const std::size_t end = buffer.find(terminator) + terminator.size();
    *out = buffer.substr(0, end);
    buffer.erase(0, end);
    return true;
  }

  void Echo() {
    if (!buffer.empty()) {
      send(socket, buffer.data(), static_cast<int>(buffer.size()), 0);
      buffer.clear();
    }
    char chunk[2048];
    while (true) {
      const int received = recv(socket, chunk, sizeof(chunk), 0);
      if (received <= 0) {
        return;
      }
      send(socket, chunk, received, 0);
    }
  }
};

void TestBypassAndHosts() {
  BypassMatcher bypass;
  bypass.Add("*.example.test");
  bypass.Add("10.*");
  bypass.Add("api.test");
  Check(bypass.ShouldBypass("api.example.test"), "bypass wildcard subdomain");
  Check(bypass.ShouldBypass("10.1.2.3"), "bypass ip network");
  Check(bypass.ShouldBypass("api.test"), "bypass exact host");
  Check(!bypass.ShouldBypass("other.test"), "bypass unmatched host");
  Check(bypass.Size() == 3, "bypass size");
  Check(aquascope::net::IsSelfEndpoint("127.0.0.1", 9099, 9099),
        "self endpoint detected");
  Check(!aquascope::net::IsSelfEndpoint("127.0.0.1", 9098, 9099),
        "different port is not self");

  HostsResolver hosts;
  hosts.Add("api.test", "127.0.0.1");
  hosts.Add("*.internal", "127.0.0.1");
  std::string address;
  Check(hosts.Resolve("api.test", &address) && address == "127.0.0.1",
        "hosts exact mapping");
  Check(hosts.Resolve("db.internal", &address) && address == "127.0.0.1",
        "hosts wildcard mapping");
  Check(!hosts.Resolve("other.test", &address), "hosts unknown host");
}

void TestConnectHost() {
  int port = 0;
  const int listener = CreateListener(&port);
  std::thread server([listener] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      return;
    }
    char buffer[16];
    const int received = recv(client, buffer, sizeof(buffer), 0);
    if (received > 0) {
      send(client, buffer, received, 0);
    }
    CloseRaw(client);
  });

  HostsResolver hosts;
  aquascope::net::SocketHandle handle = -1;
  std::string error;
  const auto status =
      aquascope::net::ConnectHost("127.0.0.1", port, 1000, hosts, &handle, &error);
  Check(status == UpstreamStatus::kOk && handle != -1, "connect host succeeds");
  if (status == UpstreamStatus::kOk) {
    Check(SendRawData(static_cast<RawSocket>(handle), "ping"), "connect write");
    std::string echoed;
    Check(ReadExactRaw(static_cast<RawSocket>(handle), &echoed, 4) &&
              echoed == "ping",
          "connect read");
    CloseRaw(static_cast<RawSocket>(handle));
  }
  server.join();
  aquascope::net::SocketHandle fallback=-1;
  Check(aquascope::net::ConnectHost("localhost",port,1000,hosts,&fallback,&error)==UpstreamStatus::kOk,"DNS candidates fall back from IPv6 to the IPv4-only listener");
  if(fallback!=-1)CloseRaw(static_cast<RawSocket>(fallback));
  CloseRaw(listener);
  const auto v6=socket(AF_INET6,SOCK_STREAM,0);sockaddr_in6 address6{};address6.sin6_family=AF_INET6;address6.sin6_addr=in6addr_loopback;
  bool listening=v6!=kInvalidSocket&&bind(v6,reinterpret_cast<sockaddr*>(&address6),sizeof(address6))==0&&listen(v6,2)==0;
  Check(listening,"IPv6 loopback listener is available");
  if(listening){socklen_t size=sizeof(address6);getsockname(v6,reinterpret_cast<sockaddr*>(&address6),&size);aquascope::net::SocketHandle client6=-1;Check(aquascope::net::ConnectHost("::1",ntohs(address6.sin6_port),1000,hosts,&client6,&error)==UpstreamStatus::kOk,"native upstream connects to an IPv6 literal");if(client6!=-1)CloseRaw(static_cast<RawSocket>(client6));}
  if(v6!=kInvalidSocket)CloseRaw(v6);

  aquascope::net::SocketHandle refused = -1;
  const auto failed =
      aquascope::net::ConnectHost("127.0.0.1", 1, 200, hosts, &refused, &error);
  Check(failed == UpstreamStatus::kConnectFailed || failed == UpstreamStatus::kTimeout,
        "connect refused reported");

  const auto dns = aquascope::net::ConnectHost(
      "no-such-host.invalid", 80, 200, hosts, &refused, &error);
  Check(dns == UpstreamStatus::kDnsFailed, "dns failure reported");
}

void TestSocks5() {
  int port = 0;
  const int listener = CreateListener(&port);
  std::atomic<bool> auth_ok{false};
  std::thread server([listener, &auth_ok] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      return;
    }
    Reader reader{client, {}};
    std::string greeting;
    if (!reader.Read(2, &greeting)) {
      return;
    }
    const int methods = static_cast<uint8_t>(greeting[1]);
    std::string rest;
    reader.Read(static_cast<std::size_t>(methods), &rest);
    SendRawData(client, std::string("\x05\x02", 2));
    std::string auth;
    if (!reader.Read(2, &auth)) {
      return;
    }
    const int user_len = static_cast<uint8_t>(auth[1]);
    std::string user;
    reader.Read(static_cast<std::size_t>(user_len), &user);
    std::string pass_len;
    reader.Read(1, &pass_len);
    std::string pass;
    reader.Read(static_cast<std::size_t>(static_cast<uint8_t>(pass_len[0])),
                &pass);
    auth_ok = user == "user" && pass == "pass";
    SendRawData(client, std::string("\x01\x00", 2));
    std::string request;
    reader.Read(4, &request);
    const int address_type = static_cast<uint8_t>(request[3]);
    std::string address;
    if (address_type == 0x03) {
      std::string length;
      reader.Read(1, &length);
      reader.Read(static_cast<std::size_t>(static_cast<uint8_t>(length[0])),
                  &address);
    } else if (address_type == 0x01) {
      reader.Read(4, &address);
    } else {
      reader.Read(16, &address);
    }
    std::string port_bytes;
    reader.Read(2, &port_bytes);
    SendRawData(client, std::string("\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00",
                                    10));
    reader.Echo();
    CloseRaw(client);
  });

  const RawSocket client = ConnectTo(port);
  const auto status = aquascope::net::ConnectViaSocks5(
      static_cast<aquascope::net::SocketHandle>(client), "api.test", 443, "user",
      "pass", nullptr);
  Check(status == UpstreamStatus::kOk, "socks5 connect succeeds");
  Check(auth_ok.load(), "socks5 credentials forwarded");
  Check(SendRawData(client, "hi"), "socks5 tunnel write");
  std::string echoed;
  Check(ReadExactRaw(client, &echoed, 2) && echoed == "hi",
        "socks5 tunnel read");
  CloseRaw(client);
  server.join();
  CloseRaw(listener);
}

void TestHttpProxy() {
  int port = 0;
  const int listener = CreateListener(&port);
  std::string captured;
  std::thread server([listener, &captured] {
    const RawSocket client = accept(listener, nullptr, nullptr);
    if (client == kInvalidSocket) {
      return;
    }
    Reader reader{client, {}};
    std::string head;
    if (!reader.ReadUntil("\r\n\r\n", &head)) {
      return;
    }
    captured = head;
    SendRawData(client, "HTTP/1.1 200 Connection established\r\n\r\n");
    reader.Echo();
    CloseRaw(client);
  });

  const RawSocket client = ConnectTo(port);
  const auto status = aquascope::net::ConnectViaHttpProxy(
      static_cast<aquascope::net::SocketHandle>(client), "api.test", 443, "user",
      "pass", nullptr);
  Check(status == UpstreamStatus::kOk, "http proxy connect succeeds");
  Check(captured.find("CONNECT api.test:443 HTTP/1.1") != std::string::npos,
        "http proxy connect line");
  Check(captured.find("Proxy-Authorization: Basic dXNlcjpwYXNz") !=
            std::string::npos,
        "http proxy basic auth header");
  Check(SendRawData(client, "hi"), "http proxy tunnel write");
  std::string echoed;
  Check(ReadExactRaw(client, &echoed, 2) && echoed == "hi",
        "http proxy tunnel read");
  CloseRaw(client);
  server.join();
  CloseRaw(listener);
}

}  // namespace

int main() {
#ifdef _WIN32
  WSADATA winsock{};
  WSAStartup(MAKEWORD(2, 2), &winsock);
#endif

  TestBypassAndHosts();

  TestConnectHost();

  TestSocks5();

  TestHttpProxy();

  if (g_failures != 0) {
    std::fprintf(stderr, "%d upstream check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Upstream checks passed\n");
  return 0;
}