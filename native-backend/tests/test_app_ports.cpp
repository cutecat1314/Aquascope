#include "app_services.h"
#include "capture_session.h"
#include "favorites.h"
#include "materialize.h"
#include "replay.h"

#include <chrono>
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

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

std::string TempRoot() {
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_app_ports_" + std::to_string(NowMs())))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

bool SendAll(RawSocket socket, const std::string& data) {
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

RawSocket ConnectTo(int port) {
  const RawSocket handle = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = htons(static_cast<uint16_t>(port));
  if (connect(handle, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
    CloseRaw(handle);
    return kInvalid;
  }
  return handle;
}

std::string RequestProxy(int proxy_port, int upstream_port) {
  const RawSocket socket = ConnectTo(proxy_port);
  if (socket == kInvalid) {
    return {};
  }
  const std::string request =
      "GET http://127.0.0.1:" + std::to_string(upstream_port) +
      "/hello HTTP/1.1\r\nHost: 127.0.0.1:" +
      std::to_string(upstream_port) + "\r\nConnection: close\r\n\r\n";
  SendAll(socket, request);
  std::string response;
  char chunk[4096];
  while (true) {
    const int received = recv(socket, chunk, sizeof(chunk), 0);
    if (received <= 0) {
      break;
    }
    response.append(chunk, static_cast<std::size_t>(received));
  }
  CloseRaw(socket);
  return response;
}

struct Upstream {
  RawSocket listener = kInvalid;
  int port = 0;
  std::thread thread;
  Upstream() {
    listener = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address));
    listen(listener, 4);
    sockaddr_in bound{};
    int length = sizeof(bound);
    getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
    port = ntohs(bound.sin_port);
    thread = std::thread([this] {
      const RawSocket client = accept(listener, nullptr, nullptr);
      if (client == kInvalid) {
        return;
      }
      std::string request;
      char chunk[4096];
      while (request.find("\r\n\r\n") == std::string::npos) {
        const int got = recv(client, chunk, sizeof(chunk), 0);
        if (got <= 0) {
          break;
        }
        request.append(chunk, static_cast<std::size_t>(got));
      }
      const std::string response =
          "HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\nupstream";
      SendAll(client, response);
      CloseRaw(client);
    });
  }
  ~Upstream() {
    if (thread.joinable()) {
      thread.join();
    }
    if (listener != kInvalid) {
      CloseRaw(listener);
    }
  }
};

void TestPorts() {
  const std::string root = TempRoot();
  aquascope::capture::BodyStore bodies(root + "/bodies", 4u * 1024u * 1024u);
  aquascope::query::CaptureIndex index(&bodies);
  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  aquascope::capture::FavoriteStore favorites;
  aquascope::tools::ReplayManager replay;
  aquascope::runtime::CaptureSession session(&bodies, &index);
  std::string error;
  Check(session.Start(0, &error), "capture session starts");
  Upstream upstream;

  std::string copied;
  int interactions_begin = 0;
  int interactions_end = 0;
  std::vector<std::string> saved;
  aquascope::runtime::AppServicePorts ports;
  ports.set_capture = [&session](bool capturing) {
    session.SetCapturing(capturing);
    return true;
  };
  ports.clear_capture = [] { return true; };
  ports.copy_text = [&copied](const std::string& text) {
    copied = text;
    return true;
  };
  ports.save_file = [&saved](const std::string& name, const std::string&) {
    saved.push_back(name);
    return true;
  };
  ports.save_bytes = [&saved](const std::string& name, const std::string&) {
    saved.push_back(name);
    return true;
  };
  ports.snapshot = [&session] { return session.Snapshot(); };
  ports.config = [] { return std::string("{\"enabled\":true}"); };
  ports.set_config = [](const std::string& id, bool enabled) {
    return std::string("{\"id\":\"") + id + "\",\"enabled\":" +
           (enabled ? "true" : "false") + "}";
  };
  ports.editor = [](const std::string&) { return std::string("{\"ok\":true}"); };
  ports.interaction_begin = [&interactions_begin] { ++interactions_begin; };
  ports.interaction_end = [&interactions_end] { ++interactions_end; };

  aquascope::runtime::AppServices services(&bodies, &index, &history, &favorites,
                                          &replay, ports);
  services.SetStrictPorts(true);

  auto dispatch = [&services](const std::string& method, const std::string& payload) {
    return services.Handle(method, payload);
  };

  auto result = dispatch("setCapture", "true");
  Check(result.ok, "port setCapture starts capturing");
  Check(session.capturing(), "port setCapture toggles session");

  RequestProxy(session.port(), upstream.port);
  result = dispatch("getSnapshot", "");
  Check(result.ok && result.output.find("\"total\":1") != std::string::npos,
        "port snapshot shows one recorded request");
  Check(result.output.find("\"running\":true") != std::string::npos,
        "port snapshot running true");

  result = dispatch("setCapture", "false");
  Check(result.ok && !session.capturing(), "port setCapture false keeps listener");
  Check(session.listening(), "port setCapture false keeps listening");
  RequestProxy(session.port(), upstream.port);
  result = dispatch("getSnapshot", "");
  Check(result.output.find("\"total\":1") != std::string::npos,
        "port snapshot does not record when paused");

  result = dispatch("copyText", "hello");
  Check(result.ok && copied == "hello", "port copyText");
  result = dispatch("getConfig", "");
  Check(result.ok && result.output.find("enabled") != std::string::npos,
        "port getConfig");
  result = dispatch("setConfig", "{\"id\":\"capture\",\"enabled\":false}");
  Check(result.ok && result.output.find("\"enabled\":false") != std::string::npos,
        "port setConfig");
  result = dispatch("editor", "{\"feature\":\"xml\"}");
  Check(result.ok && result.output == "{\"ok\":true}", "port editor");

  const std::string body_path = (std::filesystem::path(root) / "body.bin").generic_string();
  result = dispatch("exportBody",
                    "{\"id\":1,\"side\":\"response\",\"targetPath\":\"" +
                        body_path + "\"}");
  Check(result.ok && result.output == "true" &&
            std::filesystem::exists(body_path),
        "port exportBody writes");
  result = dispatch("saveNativeImage", "png-bytes");
  Check(result.ok && !saved.empty() && saved.back() == "qrcode.png",
        "port saveNativeImage");
  Check(interactions_begin == 2 && interactions_end == 2,
        "port exports pause interaction");

  result = dispatch("clear", "");
  Check(result.ok && index.Total() == 0, "port clear resets index");
  result = dispatch("getDetail", "{\"id\":1}");
  Check(!result.ok && result.error == "request_expired",
        "port clear expires detail");

  aquascope::runtime::AppServicePorts missing = ports;
  missing.copy_text = nullptr;
  aquascope::runtime::AppServices broken(&bodies, &index, &history, &favorites,
                                         &replay, missing);
  broken.SetStrictPorts(true);
  const auto incomplete = broken.Handle("copyText", "x");
  Check(!incomplete.ok && incomplete.error == "ports_incomplete:copy_text",
        "port incomplete copy_text is explicit");

  session.Stop();
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

}  // namespace

int main() {
#ifdef _WIN32
  WSADATA data;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    std::fprintf(stderr, "WSAStartup failed\n");
    return 1;
  }
#endif
  TestPorts();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d app port check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("App port checks passed\n");
  return 0;
}