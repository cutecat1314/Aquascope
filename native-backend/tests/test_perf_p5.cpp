#include "capture/body_store.h"
#include "capture/materialize.h"
#include "interceptors/network_condition.h"
#include "net/listener.h"
#include "query/capture_index.h"
#include "query/search.h"
#include "runtime/router.h"
#include "script/host.h"
#include "streams/ws.h"
#include "tools/tools.h"

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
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

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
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

std::string TempRoot(const std::string& name) {
  const std::string root =
      (std::filesystem::temp_directory_path() /
       (name + std::to_string(NowMs())))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

int64_t TestConnections() {
  aquascope::net::Listener listener;
  std::string error;
  if (!listener.Start(0, &error)) {
    std::fprintf(stderr, "listener start failed: %s\n", error.c_str());
    return -1;
  }
  const int port = listener.port();
  std::vector<RawSocket> clients;
  clients.reserve(200);
  const auto started = NowMs();
  for (int index = 0; index < 200; ++index) {
    const RawSocket client = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(static_cast<uint16_t>(port));
    if (connect(client, reinterpret_cast<sockaddr*>(&address),
                sizeof(address)) == 0) {
      clients.push_back(client);
    } else {
      CloseRaw(client);
    }
  }
  int accepted = 0;
  for (int index = 0; index < static_cast<int>(clients.size()); ++index) {
    aquascope::net::SocketHandle handle = -1;
    if (listener.Accept(2000, &handle)) {
      ++accepted;
      listener.CloseConnection(handle);
    }
  }
  const int64_t elapsed = NowMs() - started;
  for (const RawSocket client : clients) {
    CloseRaw(client);
  }
  listener.Stop(100);
  Check(static_cast<int>(clients.size()) == 200, "perf 200 clients connect");
  Check(accepted == 200, "perf 200 connections accepted");
  return elapsed;
}

int64_t TestRecords(const std::string& root) {
  aquascope::capture::BodyStore store(root + "/bodies", 4u * 1024u * 1024u);
  aquascope::query::CaptureIndex index(&store);
  const auto started = NowMs();
  for (int record = 1; record <= 1000; ++record) {
    aquascope::query::RecordSummary summary;
    summary.record_id = static_cast<uint64_t>(record);
    summary.method = "GET";
    summary.url = "https://perf.test/" + std::to_string(record);
    summary.status = 200;
    index.Add(summary);
  }
  aquascope::query::QueryPage page;
  const bool ok = index.Query(0, 200, &page) == aquascope::query::QueryStatus::kOk;
  const int64_t elapsed = NowMs() - started;
  Check(ok && page.total == 1000 && page.items.size() == 200,
        "perf 1000 records indexed and paged");
  return elapsed;
}

int64_t TestSlowUi() {
  aquascope::runtime::OperationManager operations;
  const auto started = NowMs();
  for (int index = 0; index < 1000; ++index) {
    const uint64_t id = operations.Begin("getDetail",
                                         aquascope::runtime::BudgetClass::kOrdinary,
                                         index);
    operations.Pause(id, index);
    operations.Resume(id, index + 1);
    operations.Submit(id, "{}");
    aquascope::runtime::OperationSnapshot snapshot;
    operations.Snapshot(id, &snapshot);
  }
  const int64_t elapsed = NowMs() - started;
  Check(elapsed < 200, "perf slow ui control bounded");
  return elapsed;
}

int64_t TestLargeFrame() {
  std::string frame;
  frame.push_back(static_cast<char>(0x82));
  frame.push_back(static_cast<char>(127));
  const uint64_t size = 4u * 1024u * 1024u;
  for (int shift = 56; shift >= 0; shift -= 8) {
    frame.push_back(static_cast<char>((size >> shift) & 0xff));
  }
  frame.append(static_cast<std::size_t>(size), 'x');
  aquascope::streams::WsParser parser;
  std::vector<aquascope::streams::WsFrame> frames;
  std::string error;
  const auto started = NowMs();
  const aquascope::streams::WsParseStatus status = parser.Feed(frame, &frames, &error);
  const int64_t elapsed = NowMs() - started;
  Check(status == aquascope::streams::WsParseStatus::kOk && frames.size() == 1 &&
            frames[0].payload.size() == size,
        "perf 4MiB frame parsed");
  return elapsed;
}


struct SearchTimes {
  int64_t cold = 0;
  int64_t hot = 0;
};

SearchTimes TestSearchMillion() {
  std::vector<aquascope::query::SearchDocument> documents;
  documents.reserve(1000000);
  for (int index = 0; index < 1000000; ++index) {
    aquascope::query::SearchDocument document;
    document.record_id = static_cast<uint64_t>(index);
    document.method = "GET";
    document.url = (index % 2 == 0 ? "https://hit.test/" : "https://miss.test/") +
                   std::to_string(index);
    document.started_ms = index;
    documents.push_back(std::move(document));
  }
  aquascope::query::SearchQuery query;
  query.keyword = "hit.test";
  query.fields = {aquascope::query::SearchField::kUrl};
  query.sort = aquascope::query::SearchSort::kStarted;
  query.offset = 499950;
  query.limit = 50;
  SearchTimes times;
  const auto cold_start = NowMs();
  const auto cold = aquascope::query::Search(documents, query, 0);
  times.cold = NowMs() - cold_start;
  const auto hot_start = NowMs();
  const auto hot = aquascope::query::Search(documents, query, 0);
  times.hot = NowMs() - hot_start;
  Check(cold.total == 500000 && cold.hits.size() == 50,
        "perf million search cold");
  Check(hot.total == 500000 && hot.hits.size() == 50,
        "perf million search hot");
  Check(times.cold < 5000, "perf million search cold bounded");
  Check(times.hot < 5000, "perf million search hot bounded");
  return times;
}

int64_t TestConcurrentScripts(const std::string& root) {
  std::atomic<int> failures{0};
  const auto started = NowMs();
  std::vector<std::thread> threads;
  for (int thread_index = 0; thread_index < 8; ++thread_index) {
    threads.emplace_back([&failures, &root, thread_index] {
      aquascope::script::ScriptLimits limits;
      limits.timeout_ms = 2000;
      aquascope::script::ScriptHost host(
          root + "/script-" + std::to_string(thread_index), limits);
      for (int iteration = 0; iteration < 5; ++iteration) {
        const auto result = host.Run("1 + 1", "{}");
        if (!result.ok) {
          ++failures;
        }
      }
    });
  }
  for (auto& thread : threads) {
    thread.join();
  }
  const int64_t elapsed = NowMs() - started;
  Check(failures.load() == 0, "perf concurrent scripts succeed");
  Check(elapsed < 5000, "perf concurrent scripts bounded");
  return elapsed;
}


struct WeakTimes {
  int64_t zero = 0;
  int64_t latency_overhead = 0;
  int64_t bandwidth_overhead = 0;
};

WeakTimes TestWeakNetwork() {
  aquascope::interceptors::NetworkCondition condition;
  aquascope::interceptors::NetworkConditionConfig config;
  config.enabled = true;
  condition.Configure(config);
  std::string error;
  WeakTimes times;
  const auto zero_start = NowMs();
  for (int index = 0; index < 1000; ++index) {
    condition.Apply("https://weak.test/", 1024, nullptr, &error);
  }
  times.zero = NowMs() - zero_start;

  config.latency_ms = 20;
  condition.Configure(config);
  const auto latency_start = NowMs();
  for (int index = 0; index < 10; ++index) {
    condition.Apply("https://weak.test/", 0, nullptr, &error);
  }
  times.latency_overhead = (NowMs() - latency_start) - 200;

  config.latency_ms = 0;
  config.bandwidth_kbps = 1000;
  condition.Configure(config);
  const auto bandwidth_start = NowMs();
  condition.Apply("https://weak.test/", 100000, nullptr, &error);
  times.bandwidth_overhead = (NowMs() - bandwidth_start) - 800;

  Check(times.zero < 50, "perf weak zero overhead");
  Check(times.latency_overhead < 300, "perf weak latency overhead");
  Check(times.bandwidth_overhead < 300, "perf weak bandwidth overhead");
  return times;
}

int64_t TestConcurrentTools() {
  const auto started = NowMs();
  std::vector<std::thread> threads;
  std::atomic<int> failures{0};
  for (int thread_index = 0; thread_index < 8; ++thread_index) {
    threads.emplace_back([&failures] {
      const std::string input(4096, 'a');
      for (int iteration = 0; iteration < 25; ++iteration) {
        const auto result = aquascope::tools::RunTool("hash.md5", input, 0);
        if (!result.ok || result.output.size() != 32) {
          ++failures;
        }
      }
    });
  }
  for (auto& thread : threads) {
    thread.join();
  }
  const int64_t elapsed = NowMs() - started;
  Check(failures.load() == 0, "perf concurrent tools succeed");
  Check(elapsed < 3000, "perf concurrent tools bounded");
  return elapsed;
}

struct ArchiveTimes {
  int64_t cold = 0;
  int64_t hot = 0;
};

ArchiveTimes TestArchive(const std::string& root) {
  const std::string archive = root + "/million.txt";
  {
    std::ofstream stream(archive, std::ios::binary | std::ios::trunc);
    for (int index = 0; index < 1000000; ++index) {
      stream << "{\"_id\":\"" << index << "\"},\n";
    }
  }
  aquascope::capture::HistoryCoordinator coordinator(root, root + "/history");
  ArchiveTimes times;
  const auto cold_start = NowMs();
  const auto cold = coordinator.ReadArchivePage(archive, 999990, 5);
  times.cold = NowMs() - cold_start;
  const auto hot_start = NowMs();
  const auto hot = coordinator.ReadArchivePage(archive, 999990, 5);
  times.hot = NowMs() - hot_start;
  Check(cold.ok() && cold.lines.size() == 5, "perf million archive cold page");
  Check(hot.ok() && hot.lines.size() == 5, "perf million archive hot page");
  Check(times.cold < 5000, "perf million archive cold bounded");
  Check(times.hot < 1000, "perf million archive hot bounded");
  return times;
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
  const std::string root = TempRoot("aquascope_p5_perf_");
  const int64_t connections = TestConnections();
  const int64_t records = TestRecords(root);
  const int64_t slow_ui = TestSlowUi();
  const int64_t frame = TestLargeFrame();
  const int64_t concurrent = TestConcurrentTools();
  const WeakTimes weak = TestWeakNetwork();
  const SearchTimes search = TestSearchMillion();
  const int64_t scripts = TestConcurrentScripts(root);
  const ArchiveTimes archive = TestArchive(root);
  std::printf(
      "{\"connections_200_ms\":%lld,\"records_1000_ms\":%lld,"
      "\"slow_ui_1000_ms\":%lld,\"frame_4mib_ms\":%lld,"
      "\"concurrent_tools_200_ms\":%lld,\"archive_cold_ms\":%lld,"
      "\"archive_hot_ms\":%lld}\n",
      static_cast<long long>(connections), static_cast<long long>(records),
      static_cast<long long>(slow_ui), static_cast<long long>(frame),
      static_cast<long long>(concurrent),
      static_cast<long long>(archive.cold),
      static_cast<long long>(archive.hot));
  std::printf("P5_EXTRA search_cold=%lld search_hot=%lld scripts=%lld",
              static_cast<long long>(search.cold),
              static_cast<long long>(search.hot),
              static_cast<long long>(scripts));
  std::putchar(10);
  std::printf("WK_EXTRA weak_zero=%lld latency_overhead=%lld bandwidth_overhead=%lld",
              static_cast<long long>(weak.zero),
              static_cast<long long>(weak.latency_overhead),
              static_cast<long long>(weak.bandwidth_overhead));
  std::putchar(10);
  std::error_code code;
  std::filesystem::remove_all(root, code);
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d p5 perf check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("P5 perf checks passed\n");
  return 0;
}