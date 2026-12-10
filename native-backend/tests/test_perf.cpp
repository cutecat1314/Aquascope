#include "atomic_file.h"
#include "body_store.h"
#include "capture_index.h"
#include "event_bridge.h"
#include "json_value.h"
#include "listener.h"
#include "upstream.h"
#include "connection.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <regex>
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

#ifdef _WIN32
using RawSocket = SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

double MsSince(std::chrono::steady_clock::time_point start) {
  return std::chrono::duration<double, std::milli>(
             std::chrono::steady_clock::now() - start)
      .count();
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
    return static_cast<RawSocket>(-1);
  }
  return handle;
}

aquascope::json::Value Metric(const char* name, double value,
                             const char* unit) {
  aquascope::json::Value metric = aquascope::json::Value::Object();
  metric.Set("name", aquascope::json::Value::String(name));
  metric.Set("value", aquascope::json::Value::Number(std::to_string(value)));
  metric.Set("unit", aquascope::json::Value::String(unit));
  return metric;
}

aquascope::json::Value RunIndexBenchmark() {
  aquascope::query::CaptureIndex index;
  const auto add_start = std::chrono::steady_clock::now();
  for (uint64_t id = 1; id <= 1000; ++id) {
    aquascope::query::RecordSummary summary;
    summary.record_id = id;
    summary.method = "GET";
    summary.url = "https://bench.test/" + std::to_string(id);
    summary.status = 200;
    summary.request_bytes = 128;
    summary.response_bytes = 2048;
    summary.epoch = 1;
    summary.sequence = static_cast<uint32_t>(id);
    summary.applied_version = 1;
    summary.started_ms = 1767225600000 + static_cast<int64_t>(id);
    index.Add(summary);
  }
  const double add_ms = MsSince(add_start);

  const auto summary_start = std::chrono::steady_clock::now();
  aquascope::query::QueryPage page;
  index.Summary(0, &page);
  const std::size_t summary_items = page.items.size();
  const double summary_ms = MsSince(summary_start);

  const auto query_start = std::chrono::steady_clock::now();
  uint32_t offset = 0;
  uint32_t pages = 0;
  while (true) {
    if (index.Query(offset, 0, &page) != aquascope::query::QueryStatus::kOk) {
      break;
    }
    ++pages;
    offset = page.next_offset;
    if (!page.has_more) {
      break;
    }
  }
  const double query_ms = MsSince(query_start);

  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P2-PERF-01"));
  result.Set("records", aquascope::json::Value::Integer(1000));
  result.Set("summaryItems",
             aquascope::json::Value::Integer(
                 static_cast<int64_t>(summary_items)));
  result.Set("queryPages", aquascope::json::Value::Integer(pages));
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("add1000", add_ms, "ms"));
  metrics.Push(Metric("summary", summary_ms, "ms"));
  metrics.Push(Metric("queryAll", query_ms, "ms"));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(add_ms < 1000 && query_ms < 1000));
  return result;
}

aquascope::json::Value RunConnectionBenchmark() {
  aquascope::net::ListenerLimits limits;
  limits.max_connections = 200;
  aquascope::net::Listener listener(limits);
  std::string error;
  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P2-PERF-02"));
  result.Set("requested", aquascope::json::Value::Integer(200));
  if (!listener.Start(0, &error)) {
    result.Set("ok", aquascope::json::Value::Bool(false));
    result.Set("error", aquascope::json::Value::String(error));
    return result;
  }
  const int port = listener.port();
  std::vector<RawSocket> clients;
  const auto connect_start = std::chrono::steady_clock::now();
  for (int index = 0; index < 200; ++index) {
    const RawSocket client = ConnectTo(port);
    if (client != static_cast<RawSocket>(-1)) {
      clients.push_back(client);
    }
  }
  const double connect_ms = MsSince(connect_start);

  std::vector<aquascope::net::SocketHandle> accepted;
  const auto accept_start = std::chrono::steady_clock::now();
  while (accepted.size() < clients.size()) {
    aquascope::net::SocketHandle handle = -1;
    if (!listener.Accept(100, &handle)) {
      break;
    }
    accepted.push_back(handle);
  }
  const double accept_ms = MsSince(accept_start);

  for (const auto handle : accepted) {
    listener.CloseConnection(handle);
  }
  for (const RawSocket client : clients) {
    CloseRaw(client);
  }
  listener.Stop(500);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("connect200", connect_ms, "ms"));
  metrics.Push(Metric("accept200", accept_ms, "ms"));
  result.Set("connected", aquascope::json::Value::Integer(
                              static_cast<int64_t>(clients.size())));
  result.Set("accepted", aquascope::json::Value::Integer(
                             static_cast<int64_t>(accepted.size())));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      clients.size() == 200 && accepted.size() == 200));
  return result;
}

aquascope::json::Value RunBodyBenchmark() {
  const std::string root =
      (std::filesystem::temp_directory_path() / "aquascope_perf_bodies").string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  aquascope::capture::BodyStore store(root, 8 * 1024 * 1024);
  uint64_t body_id = 0;
  store.Create(1, 1, 0, &body_id);
  std::string data(1024 * 1024, 'x');

  const auto start = std::chrono::steady_clock::now();
  for (std::size_t offset = 0; offset < data.size(); offset += 64 * 1024) {
    const std::size_t length = std::min<std::size_t>(64 * 1024, data.size() - offset);
    store.Append(body_id, reinterpret_cast<const uint8_t*>(data.data() + offset),
                 length, true);
  }
  const double append_ms = MsSince(start);
  const auto flush_start = std::chrono::steady_clock::now();
  store.Flush(body_id);
  const double flush_ms = MsSince(flush_start);

  aquascope::capture::BodyMeta meta;
  store.Meta(body_id, &meta);
  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P2-PERF-03"));
  result.Set("bytes", aquascope::json::Value::Integer(
                          static_cast<int64_t>(meta.total_bytes)));
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("append1MiB", append_ms, "ms"));
  metrics.Push(Metric("flush1MiB", flush_ms, "ms"));
  result.Set("metrics", metrics);
  result.Set("budgetMs", aquascope::json::Value::Integer(20));
  result.Set("ok", aquascope::json::Value::Bool(
                      append_ms + flush_ms <= 20.0 &&
                      meta.total_bytes == data.size()));
  std::filesystem::remove_all(root, fs_error);
  return result;
}

aquascope::json::Value RunEventBenchmark() {
  int gaps = 0;
  aquascope::binding::BridgeLimits limits;
  limits.max_items = 200;
  limits.max_bytes = 4 * 1024 * 1024;
  aquascope::binding::EventBridge bridge(
      limits, [&gaps](const aquascope::binding::GapInfo&) { ++gaps; });

  const auto start = std::chrono::steady_clock::now();
  for (uint64_t id = 1; id <= 300; ++id) {
    aquascope::binding::BridgeEvent event;
    event.kind = aquascope::binding::EventKind::kSnapshot;
    event.request_id = id;
    event.epoch = 1;
    event.applied_version = 1;
    event.payload = std::string(1024, 's');
    bridge.Push(std::move(event));
  }
  const double push_ms = MsSince(start);

  std::vector<double> latencies;
  for (int index = 0; index < 50; ++index) {
    aquascope::binding::BridgeEvent event;
    const auto pop_start = std::chrono::steady_clock::now();
    if (!bridge.Pop(&event)) {
      break;
    }
    latencies.push_back(MsSince(pop_start));
  }
  double average_latency = 0;
  for (const double value : latencies) {
    average_latency += value;
  }
  if (!latencies.empty()) {
    average_latency /= static_cast<double>(latencies.size());
  }

  const auto stats = bridge.Stats();
  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P2-PERF-04"));
  result.Set("pushed", aquascope::json::Value::Integer(300));
  result.Set("queued", aquascope::json::Value::Integer(
                           static_cast<int64_t>(stats.items)));
  result.Set("gaps", aquascope::json::Value::Integer(gaps));
  result.Set("dropped", aquascope::json::Value::Integer(
                            static_cast<int64_t>(stats.dropped)));
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("push300", push_ms, "ms"));
  metrics.Push(Metric("popLatencyAvg", average_latency, "ms"));
  result.Set("metrics", metrics);
  result.Set("budgetMs", aquascope::json::Value::Integer(1000));
  result.Set("ok", aquascope::json::Value::Bool(
                      stats.items <= 200 && gaps > 0 && average_latency < 1000));
  return result;
}

aquascope::json::Value RunRuleBenchmark() {
  std::vector<std::string> patterns;
  patterns.reserve(1000);
  for (int rule = 0; rule < 1000; ++rule)
    patterns.push_back("api" + std::to_string(rule) + ".bench*.test");
  std::vector<std::string> hosts;
  hosts.reserve(200);
  for (int host = 0; host < 200; ++host)
    hosts.push_back("api" + std::to_string(host) + ".bench.test");

  const auto wildcard_start = std::chrono::steady_clock::now();
  int wildcard_matches = 0;
  for (const auto& host : hosts)
    for (const auto& pattern : patterns)
      if (aquascope::net::HostPatternMatches(pattern, host)) ++wildcard_matches;
  const double wildcard_ms = MsSince(wildcard_start);

  const std::regex pattern(
      "^https://api[0-9]+\\.bench\\.test/v[0-9]+/items\\?page=[0-9]+$");
  const auto regex_start = std::chrono::steady_clock::now();
  int regex_matches = 0;
  for (int round = 0; round < 10; ++round) {
    for (int index = 0; index < 2000; ++index) {
      const std::string url = "https://api" + std::to_string(index % 200) +
                              ".bench.test/v1/items?page=" +
                              std::to_string(index);
      if (std::regex_match(url, pattern)) ++regex_matches;
    }
  }
  const double regex_ms = MsSince(regex_start);

  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P6-PERF-01"));
  result.Set("wildcardChecks", aquascope::json::Value::Integer(200000));
  result.Set("regexChecks", aquascope::json::Value::Integer(20000));
  result.Set("wildcardMatches",
             aquascope::json::Value::Integer(wildcard_matches));
  result.Set("regexMatches", aquascope::json::Value::Integer(regex_matches));
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("wildcard200k", wildcard_ms, "ms"));
  metrics.Push(Metric("regex20k", regex_ms, "ms"));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      wildcard_matches > 0 && regex_matches > 0 &&
                      wildcard_ms < 5000 && regex_ms < 5000));
  return result;
}

aquascope::json::Value RunH2Benchmark() {
  aquascope::http2::H2Connection client(false);
  aquascope::http2::H2Connection server(true);
  std::vector<aquascope::http2::H2Event> events;
  std::string error;
  std::size_t wire_bytes = 0;
  std::size_t decoded = 0;
  const auto start = std::chrono::steady_clock::now();
  bool ok = true;
  for (int index = 0; index < 2000 && ok; ++index) {
    const std::string block = client.SendHeaders(
        static_cast<uint32_t>(index * 2 + 1),
        {{":method", "GET"},
         {":path", "/bench/" + std::to_string(index)},
         {":scheme", "https"},
         {":authority", "bench.test"},
         {"accept", "*/*"}},
        true);
    wire_bytes += block.size();
    events.clear();
    if (!server.Receive(block, &events, &error)) {
      ok = false;
      break;
    }
    decoded += events.size();
  }
  const double headers_ms = MsSince(start);
  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String("P6-PERF-02"));
  result.Set("streams", aquascope::json::Value::Integer(2000));
  result.Set("wireBytes",
             aquascope::json::Value::Integer(static_cast<int64_t>(wire_bytes)));
  result.Set("decoded",
             aquascope::json::Value::Integer(static_cast<int64_t>(decoded)));
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("encodeDecode2000", headers_ms, "ms"));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      ok && decoded == 2000 && headers_ms < 5000));
  return result;
}

}  // namespace

int main(int argc, char** argv) {  const char* output = "build/P2-perf.json";
  for (int index = 1; index + 1 < argc; ++index) {
    if (std::strcmp(argv[index], "--json") == 0) {
      output = argv[index + 1];
    }
  }

  aquascope::json::Value report = aquascope::json::Value::Object();
  report.Set("suite", aquascope::json::Value::String("p2"));
  report.Set("generatedAt", aquascope::json::Value::String("host-run"));
  report.Set("machine",
             aquascope::json::Value::String(
                 std::string("cpp") + std::to_string(sizeof(void*) * 8) + "-bit"));
  report.Set("hardwareThreads",
             aquascope::json::Value::Integer(
                 static_cast<int64_t>(std::thread::hardware_concurrency())));
  report.Set("queueBudget", aquascope::json::Value::Integer(200));

  aquascope::json::Value suite = aquascope::json::Value::Array();
  suite.Push(RunIndexBenchmark());
  suite.Push(RunConnectionBenchmark());
  suite.Push(RunBodyBenchmark());
  suite.Push(RunEventBenchmark());
  suite.Push(RunRuleBenchmark());
  suite.Push(RunH2Benchmark());
  report.Set("results", suite);

  const std::string serialized = aquascope::json::Serialize(report);
  if (!aquascope::storage::AtomicWriteFile(output, serialized, false).ok()) {
    std::fprintf(stderr, "cannot write %s\n", output);
    return 2;
  }
  std::printf("%s\n", serialized.c_str());
  return 0;
}