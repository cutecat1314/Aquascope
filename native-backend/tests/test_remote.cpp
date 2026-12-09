#include "remote.h"
#include "write_coordinator.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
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
void ShutdownRaw(RawSocket socket) { shutdown(socket, SD_BOTH); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
void ShutdownRaw(RawSocket socket) { shutdown(socket, SHUT_RDWR); }
#endif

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

std::string PathOf(const std::string& head) {
  const std::size_t first = head.find(' ');
  const std::size_t second = head.find(' ', first + 1);
  return head.substr(first + 1, second - first - 1);
}

std::size_t ContentLength(const std::string& head) {
  const std::size_t position = head.find("Content-Length:");
  if (position == std::string::npos) {
    return 0;
  }
  return static_cast<std::size_t>(std::atoi(head.c_str() + position + 15));
}

struct Server {
  RawSocket listener = kInvalid;
  int port = 0;
  std::atomic<bool> running{true};
  std::thread thread;
  std::vector<std::string> share_bodies;
  int ping_count = 0;

  bool Start() {
    listener = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address));
    listen(listener, 16);
    sockaddr_in bound{};
    int length = sizeof(bound);
    getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
    port = ntohs(bound.sin_port);
    thread = std::thread([this] {
      while (running.load()) {
        const RawSocket client = accept(listener, nullptr, nullptr);
        if (client == kInvalid) {
          break;
        }
        std::string raw;
        char chunk[4096];
        while (raw.find("\r\n\r\n") == std::string::npos) {
          const int got = recv(client, chunk, sizeof(chunk), 0);
          if (got <= 0) {
            break;
          }
          raw.append(chunk, static_cast<std::size_t>(got));
        }
        const std::size_t head_end = raw.find("\r\n\r\n") + 4;
        const std::string head = raw.substr(0, head_end);
        std::string body = raw.substr(head_end);
        const std::size_t content_length = ContentLength(head);
        while (body.size() < content_length) {
          const int got = recv(client, chunk, sizeof(chunk), 0);
          if (got <= 0) {
            break;
          }
          body.append(chunk, static_cast<std::size_t>(got));
        }
        const std::string path = PathOf(head);
        std::string response;
        if (path == "/ping") {
          ++ping_count;
          response =
              "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nos: linux\r\n"
              "hostname: remote-host\r\nConnection: close\r\n\r\npong";
        } else if (path == "/config") {
          const std::string config =
              "{\"whitelist\":{},\"blacklist\":{},\"requestRewrites\":[],"
              "\"scripts\":[]}";
          response = "HTTP/1.1 200 OK\r\nContent-Length: " +
                     std::to_string(config.size()) +
                     "\r\nConnection: close\r\n\r\n" + config;
        } else if (path == "/share/quick") {
          share_bodies.push_back(body);
          response =
              "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok";
        } else {
          response =
              "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        }
        SendAll(client, response);
        CloseRaw(client);
      }
    });
    return true;
  }

  void Stop() {
    running.store(false);
    if (listener != kInvalid) {
      ShutdownRaw(listener);
      CloseRaw(listener);
      listener = kInvalid;
    }
    if (thread.joinable()) {
      thread.join();
    }
  }
};

void TestConnectAndConfig() {
  Server server;
  Check(server.Start(), "remote server starts");
  aquascope::remote::RemoteManager manager;
  auto result = manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port));
  Check(result.ok, "remote connect pong");
  Check(result.device.os == "linux", "remote os header");
  Check(result.device.hostname == "remote-host", "remote hostname header");
  Check(manager.List().size() == 1, "remote list remembers device");

  manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port));
  Check(manager.List().size() == 1, "remote list de-duplicates");

  aquascope::json::Value config;
  std::string error;
  Check(manager.FetchConfig(&config, &error), "remote fetch config");
  Check(config.Find("whitelist") != nullptr, "remote config payload");

  std::vector<std::string> applied;
  aquascope::remote::RemoteManager syncing(
      nullptr, [&applied](const std::string& name, const aquascope::json::Value&) {
        applied.push_back(name);
        return true;
      });
  syncing.Connect("127.0.0.1", static_cast<uint16_t>(server.port));
  const aquascope::remote::SyncSelection selection;
  const auto report = syncing.SyncConfig(config, selection, 3, 3);
  Check(report.ok && report.items.size() == 4, "remote sync all items");
  Check(applied.size() == 4, "remote sync applied items");
  bool saw_whitelist = false;
  for (const auto& item : report.items) {
    Check(item.ok, "remote sync item ok");
    if (item.name == "whitelist") {
      saw_whitelist = true;
    }
  }
  Check(saw_whitelist, "remote sync whitelist item");

  aquascope::remote::SyncSelection partial;
  partial.whitelist = true;
  partial.blacklist = false;
  partial.rewrite = false;
  partial.scripts = false;
  const auto partial_report = syncing.SyncConfig(config, partial, 3, 3);
  Check(partial_report.items.size() == 1, "remote sync selected items only");

  const auto conflict = syncing.SyncConfig(config, selection, 3, 4);
  Check(conflict.items.size() == 4, "remote sync conflict items");
  bool conflict_seen = false;
  for (const auto& item : conflict.items) {
    if (item.conflict) {
      conflict_seen = true;
      Check(!item.ok && item.error == "config_conflict_local_kept",
            "remote conflict keeps local");
    }
  }
  Check(conflict_seen, "remote conflict reported");

  const auto uri = manager.ConnectUri("aquascope://connect?host=127.0.0.1&port=" +
                                      std::to_string(server.port));
  Check(uri.ok, "remote scan uri connects");
  Check(!manager.ConnectUri("aquascope://connect?host=&port=1").ok,
        "remote invalid uri rejected");
  manager.Disconnect();
  aquascope::remote::RemoteDevice current;
  Check(!manager.current(&current), "remote disconnected");
  server.Stop();
}

void TestShareAndRemove() {
  Server server;
  Check(server.Start(), "remote share server starts");
  aquascope::remote::RemoteManager manager;
  Check(manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port)).ok,
        "remote share connect");

  std::vector<aquascope::json::Value> entries;
  for (int index = 0; index < 120; ++index) {
    aquascope::json::Value entry = aquascope::json::Value::Object();
    entry.Set("_id", aquascope::json::Value::String(std::to_string(index)));
    entry.Set("url", aquascope::json::Value::String("https://share.test/" +
                                                   std::to_string(index)));
    entries.push_back(entry);
  }
  const auto shared = manager.ShareEntries(entries, "remote-history", 50);
  Check(shared.ok && shared.batches == 3, "remote share batches");
  Check(server.share_bodies.size() == 3, "remote share requests");
  if (!server.share_bodies.empty()) {
    aquascope::json::Value first;
    Check(aquascope::json::Parse(server.share_bodies.front(), &first).ok,
          "remote share payload parses");
    Check(first.Find("shareType")->AsString("") == "history",
          "remote share type");
    Check(first.Find("batchTotal")->AsInt(0) == 3, "remote share total");
    Check(first.Find("batchIndex")->AsInt(0) == 1, "remote share index");
    Check(first.Find("entries")->array.size() == 50,
          "remote share batch size");
    Check(first.Find("historyName")->AsString("") == "remote-history",
          "remote share history name");
  }

  aquascope::json::Value single = aquascope::json::Value::Object();
  single.Set("shareType", aquascope::json::Value::String("entry"));
  single.Set("entry", entries.front());
  Check(manager.ShareHistory(single).ok, "remote share single entry");

  Check(manager.Remove("127.0.0.1", static_cast<uint16_t>(server.port)),
        "remote remove device");
  Check(manager.List().empty(), "remote removed from list");
  const auto reconnect =
      manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port));
  Check(!reconnect.ok && reconnect.error == "device_removed",
        "remote removed device does not auto reconnect");
  Check(manager.AllowReconnect("127.0.0.1", static_cast<uint16_t>(server.port)),
        "remote allow reconnect");
  Check(manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port)).ok,
        "remote reconnect after allow");
  server.Stop();
}


void TestWriteCoordinator() {
  Server server;
  Check(server.Start(), "remote coordinator server starts");
  aquascope::remote::RemoteManager manager;
  Check(manager.Connect("127.0.0.1", static_cast<uint16_t>(server.port)).ok,
        "remote coordinator connect");
  aquascope::json::Value config;
  std::string error;
  Check(manager.FetchConfig(&config, &error), "remote coordinator config");

  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_remote_lock_" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count())))
          .string();
  std::filesystem::create_directories(root);
  aquascope::runtime::WriteCoordinator coordinator(root);
  const auto seed =
      coordinator.Acquire(aquascope::runtime::ResourceGroup::kRules, 1);
  coordinator.Release(seed);
  manager.SetWriteCoordinator(&coordinator);

  aquascope::remote::SyncSelection selection;
  const auto report = manager.SyncConfig(config, selection, 1, 1);
  bool all_ok = report.items.size() == 4;
  for (const auto& item : report.items) {
    all_ok = all_ok && item.ok && !item.conflict;
  }
  Check(all_ok, "remote coordinator sync applies");
  Check(coordinator.CurrentEpoch(aquascope::runtime::ResourceGroup::kRules) == 2,
        "remote coordinator advances epoch");

  const auto hold =
      coordinator.Acquire(aquascope::runtime::ResourceGroup::kRules, 3);
  Check(hold.ok, "remote coordinator holds lease");
  const auto busy = manager.SyncConfig(config, selection, 2, 2);
  bool all_conflict = busy.items.size() == 4;
  for (const auto& item : busy.items) {
    all_conflict = all_conflict && item.conflict && !item.ok &&
                   item.error == "write_conflict";
  }
  Check(all_conflict, "remote coordinator stale epoch conflicts");
  coordinator.Release(hold);
  server.Stop();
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
  TestConnectAndConfig();
  TestShareAndRemove();
  TestWriteCoordinator();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d remote check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Remote checks passed\n");
  return 0;
}