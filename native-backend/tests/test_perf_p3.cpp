// Second performance suite: the gaps the first baseline left open.
//
// Every case runs against loopback fixtures with a fixed workload so the
// numbers are comparable between runs on the same host. Host numbers are not
// device conclusions; the report marks them as such.
#include "atomic_file.h"
#include "body_store.h"
#include "capture_index.h"
#include "chain.h"
#include "compression.h"
#include "connection.h"
#include "exporter.h"
#include "frame.h"
#include "json_value.h"
#include "listener.h"
#include "materialize.h"
#include "protocol.h"
#include "rule_engine.h"
#include "search.h"
#include "stream.h"
#include "zip.h"

#include <zlib.h>
#include <zstd.h>
#include <brotli/encode.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <random>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <psapi.h>
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/resource.h>
#include <unistd.h>
#endif

namespace {

#ifdef _WIN32
using RawSocket = SOCKET;
constexpr RawSocket kInvalidSocket = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalidSocket = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

constexpr std::size_t kForwardBodyBytes = 1024;
constexpr int kHttp1Requests = 200;
constexpr int kKeepAliveRequests = 50;
constexpr int kH2Streams = 100;
constexpr int kHistoryEntries = 2000;
constexpr int kHarRecords = 200;
constexpr int kRuleCount = 400;
constexpr int kHostEntries = 50;
constexpr int kRulesPerFamily = kRuleCount / 4;
constexpr int kRuleIterations = 500;

double MsSince(std::chrono::steady_clock::time_point start) {
  return std::chrono::duration<double, std::milli>(
             std::chrono::steady_clock::now() - start)
      .count();
}

// Peak working set of this process. Each body size runs in its own process
// (--memory-body-bytes) so a previous, larger case cannot hide the peak.
std::size_t PeakWorkingSetBytes() {
#ifdef _WIN32
  PROCESS_MEMORY_COUNTERS counters{};
  counters.cb = sizeof(counters);
  if (!GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb)) {
    return 0;
  }
  return counters.PeakWorkingSetSize;
#else
  struct rusage usage {};
  if (getrusage(RUSAGE_SELF, &usage) != 0) {
    return 0;
  }
  return static_cast<std::size_t>(usage.ru_maxrss) * 1024;
#endif
}

std::size_t CurrentWorkingSetBytes() {
#ifdef _WIN32
  PROCESS_MEMORY_COUNTERS counters{};
  counters.cb = sizeof(counters);
  if (!GetProcessMemoryInfo(GetCurrentProcess(), &counters, counters.cb)) {
    return 0;
  }
  return counters.WorkingSetSize;
#else
  return 0;  // ru_maxrss is the portable peak; current RSS is not needed.
#endif
}

double ElapsedSeconds(std::chrono::steady_clock::time_point start) {
  return std::chrono::duration<double>(std::chrono::steady_clock::now() -
                                       start)
      .count();
}

aquascope::json::Value Metric(const char* name, double value,
                              const char* unit) {
  aquascope::json::Value metric = aquascope::json::Value::Object();
  metric.Set("name", aquascope::json::Value::String(name));
  metric.Set("value", aquascope::json::Value::Number(std::to_string(value)));
  metric.Set("unit", aquascope::json::Value::String(unit));
  return metric;
}

aquascope::json::Value Case(const char* id) {
  aquascope::json::Value result = aquascope::json::Value::Object();
  result.Set("id", aquascope::json::Value::String(id));
  return result;
}

void Fail(aquascope::json::Value* result, const std::string& error) {
  result->Set("ok", aquascope::json::Value::Bool(false));
  result->Set("error", aquascope::json::Value::String(error));
}

// Fixed loopback origin: answers one request per connection with a constant
// body and closes, so the proxy's upstream leg is deterministic.
class OriginServer {
 public:
  explicit OriginServer(int requests,
                        std::size_t body_bytes = kForwardBodyBytes,
                        bool stream_sse = false, int latency_events = 0,
                        int event_delay_ms = 0)
      : remaining_(requests), body_bytes_(body_bytes),
        stream_sse_(stream_sse), latency_events_(latency_events),
        event_delay_ms_(event_delay_ms) {
    sent_ns_ = std::vector<std::atomic<int64_t>>(latency_events);
  }

  bool Start() {
    listener_ = socket(AF_INET, SOCK_STREAM, 0);
    if (listener_ == kInvalidSocket) {
      return false;
    }
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = 0;
    if (bind(listener_, reinterpret_cast<sockaddr*>(&address),
             sizeof(address)) != 0 ||
        listen(listener_, 64) != 0) {
      CloseRaw(listener_);
      listener_ = kInvalidSocket;
      return false;
    }
    sockaddr_in bound{};
    int length = sizeof(bound);
    getsockname(listener_, reinterpret_cast<sockaddr*>(&bound), &length);
    port_ = ntohs(bound.sin_port);
    thread_ = std::thread([this] { Serve(); });
    return true;
  }

  int port() const { return port_; }

  void Stop() {
    stopping_.store(true);
    if (thread_.joinable()) {
      thread_.join();
    }
    if (listener_ != kInvalidSocket) {
      CloseRaw(listener_);
      listener_ = kInvalidSocket;
    }
  }

  int served() const { return served_.load(); }

  int64_t sentNs(int index) const {
    return index >= 0 && index < static_cast<int>(sent_ns_.size())
               ? sent_ns_[index].load()
               : 0;
  }

 private:
  void Serve() {
    while (!stopping_.load() && served_.load() < remaining_.load()) {
      fd_set set;
      FD_ZERO(&set);
      FD_SET(listener_, &set);
      timeval wait{};
      wait.tv_sec = 0;
      wait.tv_usec = 100000;
      if (select(static_cast<int>(listener_) + 1, &set, nullptr, nullptr,
                 &wait) <= 0) {
        continue;
      }
      const RawSocket client = accept(listener_, nullptr, nullptr);
      if (client == kInvalidSocket) {
        return;
      }
      std::string head;
      char chunk[1024];
      while (head.find("\r\n\r\n") == std::string::npos) {
        const int received = recv(client, chunk, sizeof(chunk), 0);
        if (received <= 0) {
          break;
        }
        head.append(chunk, static_cast<std::size_t>(received));
      }
      if (stream_sse_) {
        const std::string head_response =
            "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
            "Transfer-Encoding: chunked\r\n\r\n";
        send(client, head_response.data(),
             static_cast<int>(head_response.size()), 0);
        if (latency_events_ > 0) {
          for (int index = 0; index < latency_events_; ++index) {
            if (event_delay_ms_ > 0) {
              std::this_thread::sleep_for(
                  std::chrono::milliseconds(event_delay_ms_));
            }
            const std::string event =
                "data: {\"seq\":" + std::to_string(index) + "}\n\n";
            char chunk_size[32];
            std::snprintf(chunk_size, sizeof(chunk_size), "%zx\r\n",
                          event.size());
            const std::string chunk =
                std::string(chunk_size) + event + "\r\n";
            sent_ns_[index].store(
                std::chrono::duration_cast<std::chrono::nanoseconds>(
                    std::chrono::steady_clock::now().time_since_epoch())
                    .count());
            if (send(client, chunk.data(), static_cast<int>(chunk.size()), 0) <=
                0) {
              break;
            }
          }
          const std::string end = "0\r\n\r\n";
          send(client, end.data(), static_cast<int>(end.size()), 0);
          CloseRaw(client);
          served_.fetch_add(1);
          continue;
        }
        // body_bytes_ counts event payload bytes. Each event is framed and
        // flushed immediately, with no artificial delay in memory mode.
        std::size_t remaining = body_bytes_;
        const std::string payload(4096, 'e');
        while (remaining > 0) {
          const std::size_t count = std::min(remaining, payload.size());
          const std::string event =
              "data: " + payload.substr(0, count) + "\n\n";
          const std::string wire =
              [&] {
                char size[32];
                std::snprintf(size, sizeof(size), "%zx\r\n", event.size());
                return std::string(size) + event + "\r\n";
              }();
          if (send(client, wire.data(), static_cast<int>(wire.size()), 0) <=
              0) {
            break;
          }
          remaining -= count;
        }
        const std::string end = "0\r\n\r\n";
        send(client, end.data(), static_cast<int>(end.size()), 0);
      } else {
        const std::string head_response =
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
            "Content-Length: " + std::to_string(body_bytes_) +
            "\r\nConnection: close\r\n\r\n";
        if (send(client, head_response.data(),
                 static_cast<int>(head_response.size()), 0) <= 0) {
          CloseRaw(client);
          return;
        }
        std::size_t remaining = body_bytes_;
        const std::string chunk(16384, 'o');
        while (remaining > 0) {
          const std::size_t count = std::min(remaining, chunk.size());
          int sent_now = 0;
          while (sent_now < static_cast<int>(count)) {
            const int written = send(client, chunk.data() + sent_now,
                                     static_cast<int>(count - sent_now), 0);
            if (written <= 0) break;
            sent_now += written;
          }
          if (sent_now != static_cast<int>(count)) break;
          remaining -= count;
        }
      }
      CloseRaw(client);
      served_.fetch_add(1);
    }
  }

  RawSocket listener_ = kInvalidSocket;
  int port_ = 0;
  std::atomic<int> remaining_;
  std::size_t body_bytes_ = kForwardBodyBytes;
  bool stream_sse_ = false;
  int latency_events_ = 0;
  int event_delay_ms_ = 0;
  std::vector<std::atomic<int64_t>> sent_ns_;
  std::atomic<int> served_{0};
  std::atomic<bool> stopping_{false};
  std::thread thread_;
};

// Runs the production ProtocolSession over a loopback listener.
class ProxyServer {
 public:
  bool Start() {
    aquascope::net::ListenerLimits limits;
    limits.max_connections = 256;
    listener_ = std::make_unique<aquascope::net::Listener>(limits);
    std::string error;
    if (!listener_->Start(0, &error)) {
      error_ = error;
      return false;
    }
    thread_ = std::thread([this] { Serve(); });
    return true;
  }

  int port() const { return listener_ ? listener_->port() : 0; }
  const std::string& error() const { return error_; }

  void Stop() {
    running_.store(false);
    if (thread_.joinable()) {
      thread_.join();
    }
    if (listener_) {
      listener_->Stop(500);
    }
  }

  void set_capture(aquascope::runtime::ProtocolCapture capture) {
    capture_ = std::move(capture);
  }

 private:
  void Serve() {
    while (running_.load()) {
      aquascope::net::SocketHandle handle = -1;
      if (!listener_->Accept(100, &handle)) {
        continue;
      }
      aquascope::net::Stream stream(handle, true);
      aquascope::runtime::ProtocolOptions options;
      options.enable_ssl = false;
      options.http2 = true;
      aquascope::runtime::ProtocolCapture capture = capture_;
      aquascope::runtime::ProtocolSession session(&chain_, options,
                                                  std::move(capture),
                                                  &running_);
      std::string error;
      session.Handle(stream, &error);
    }
  }

  std::unique_ptr<aquascope::net::Listener> listener_;
  aquascope::interceptors::InterceptorChain chain_;
  aquascope::runtime::ProtocolCapture capture_;
  std::atomic<bool> running_{true};
  std::string error_;
  std::thread thread_;
};

bool ReadAll(aquascope::net::Stream* stream, std::string* out) {
  char chunk[4096];
  while (true) {
    const int received = stream->Read(chunk, sizeof(chunk));
    if (received <= 0) {
      return !out->empty();
    }
    out->append(chunk, static_cast<std::size_t>(received));
  }
}

// Reads exactly one response, leaving the connection usable for the next one.
bool ReadOneResponse(aquascope::net::Stream* stream, std::string* head,
                     std::string* body) {
  head->clear();
  body->clear();
  char chunk[4096];
  while (head->find("\r\n\r\n") == std::string::npos) {
    const int received = stream->Read(chunk, sizeof(chunk));
    if (received <= 0) {
      return false;
    }
    head->append(chunk, static_cast<std::size_t>(received));
  }
  const std::size_t head_end = head->find("\r\n\r\n") + 4;
  body->assign(head->substr(head_end));
  head->resize(head_end);
  std::size_t expected = 0;
  const std::size_t position = head->find("Content-Length:");
  if (position != std::string::npos) {
    expected = static_cast<std::size_t>(
        std::strtoul(head->c_str() + position + 15, nullptr, 10));
  }
  while (body->size() < expected) {
    const int received = stream->Read(chunk, sizeof(chunk));
    if (received <= 0) {
      return false;
    }
    body->append(chunk, static_cast<std::size_t>(received));
  }
  return true;
}

aquascope::json::Value RunHttp1Forward() {
  aquascope::json::Value result = Case("P3-PERF-01");
  OriginServer origin(kHttp1Requests + kKeepAliveRequests);
  if (!origin.Start()) {
    Fail(&result, "origin_listen_failed");
    return result;
  }
  ProxyServer proxy;
  if (!proxy.Start()) {
    origin.Stop();
    Fail(&result, "proxy_listen_failed: " + proxy.error());
    return result;
  }
  const std::string request =
      "GET http://127.0.0.1:" + std::to_string(origin.port()) +
      "/data HTTP/1.1\r\nHost: 127.0.0.1:" + std::to_string(origin.port()) +
      "\r\nConnection: close\r\n\r\n";

  int completed = 0;
  std::size_t received_bytes = 0;
  const auto start = std::chrono::steady_clock::now();
  for (int index = 0; index < kHttp1Requests; ++index) {
    std::string error;
    auto stream = aquascope::net::Stream::Connect("127.0.0.1", proxy.port(),
                                                  &error, 5000);
    if (!stream) {
      break;
    }
    if (!stream->Write(request)) {
      break;
    }
    std::string response;
    if (!ReadAll(stream.get(), &response)) {
      break;
    }
    if (response.find("200 OK") == std::string::npos ||
        response.size() < kForwardBodyBytes) {
      break;
    }
    received_bytes += response.size();
    ++completed;
  }
  const double total_ms = MsSince(start);
  // Same path without the per-request client and upstream handshake: this
  // separates connection setup from forwarding cost.
  double keep_alive_ms = 0;
  int keep_alive_done = 0;
  {
    std::string error;
    auto stream = aquascope::net::Stream::Connect("127.0.0.1", proxy.port(),
                                                  &error, 5000);
    if (stream) {
      const std::string request =
          "GET http://127.0.0.1:" + std::to_string(origin.port()) +
          "/data HTTP/1.1\r\nHost: 127.0.0.1:" +
          std::to_string(origin.port()) + "\r\n\r\n";
      const auto keep_start = std::chrono::steady_clock::now();
      for (int index = 0; index < kKeepAliveRequests; ++index) {
        if (!stream->Write(request)) {
          break;
        }
        std::string head;
        std::string body;
        if (!ReadOneResponse(stream.get(), &head, &body)) {
          break;
        }
        if (body.size() != kForwardBodyBytes) {
          break;
        }
        ++keep_alive_done;
      }
      keep_alive_ms = MsSince(keep_start);
    }
  }
  proxy.Stop();
  origin.Stop();

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("total", total_ms, "ms"));
  metrics.Push(Metric("perRequest",
                      completed > 0 ? total_ms / completed : 0.0, "ms"));
  metrics.Push(Metric("requestsPerSecond",
                      total_ms > 0 ? completed * 1000.0 / total_ms : 0.0,
                      "req/s"));
  metrics.Push(Metric("responseBytes",
                      static_cast<double>(received_bytes), "bytes"));
  metrics.Push(Metric("keepAliveTotal", keep_alive_ms, "ms"));
  metrics.Push(Metric("keepAlivePerRequest",
                      keep_alive_done > 0 ? keep_alive_ms / keep_alive_done
                                          : 0.0,
                      "ms"));
  result.Set("requests", aquascope::json::Value::Integer(kHttp1Requests));
  result.Set("keepAliveRequests",
             aquascope::json::Value::Integer(kKeepAliveRequests));
  result.Set("keepAliveCompleted",
             aquascope::json::Value::Integer(keep_alive_done));
  result.Set("completed", aquascope::json::Value::Integer(completed));
  result.Set("bodyBytes", aquascope::json::Value::Integer(
                              static_cast<int64_t>(kForwardBodyBytes)));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      completed == kHttp1Requests &&
                      keep_alive_done == kKeepAliveRequests &&
                      origin.served() >= kHttp1Requests));
  return result;
}

aquascope::json::Value RunH2Forward() {
  aquascope::json::Value result = Case("P3-PERF-02");
  OriginServer origin(kH2Streams);
  if (!origin.Start()) {
    Fail(&result, "origin_listen_failed");
    return result;
  }
  ProxyServer proxy;
  if (!proxy.Start()) {
    origin.Stop();
    Fail(&result, "proxy_listen_failed: " + proxy.error());
    return result;
  }
  std::string error;
  auto client = aquascope::net::Stream::Connect("127.0.0.1", proxy.port(),
                                                &error, 5000);
  if (!client) {
    proxy.Stop();
    origin.Stop();
    Fail(&result, "client_connect_failed: " + error);
    return result;
  }
  // h2c prior knowledge: the proxy dispatches on the connection preface.
  client->Write(std::string("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", 24));
  client->Write(aquascope::http2::SerializeSettings({}, false));
  aquascope::http2::H2Connection decoder(false);

  int completed = 0;
  const auto start = std::chrono::steady_clock::now();
  for (int index = 0; index < kH2Streams; ++index) {
    const uint32_t stream_id = static_cast<uint32_t>(index * 2 + 1);
    const std::string block = decoder.SendHeaders(
        stream_id,
        {{":method", "GET"},
         {":path", "/data"},
         {":scheme", "http"},
         {":authority", "127.0.0.1:" + std::to_string(origin.port())}},
        true);
    if (!client->Write(block)) {
      break;
    }
    bool done = false;
    bool failed = false;
    std::size_t stream_bytes = 0;
    while (!done && !failed) {
      char chunk[8192];
      const int received = client->Read(chunk, sizeof(chunk));
      if (received <= 0) {
        failed = true;
        break;
      }
      std::vector<aquascope::http2::H2Event> events;
      if (!decoder.Receive(std::string(chunk, static_cast<std::size_t>(received)),
                           &events, &error)) {
        failed = true;
        break;
      }
      for (const auto& event : events) {
        if (event.kind == aquascope::http2::H2EventKind::kSettings &&
            !event.ack) {
          client->Write(decoder.SendSettingsAck());
        }
        if (event.stream_id == stream_id) {
          if (event.kind == aquascope::http2::H2EventKind::kData) {
            stream_bytes += event.data.size();
          }
          if (event.end_stream) {
            done = true;
          }
        }
      }
    }
    if (failed || !done) {
      break;
    }
    // The connection window is 64 KiB: without this the client stalls around
    // the 64th stream of a 1 KiB workload.
    if (stream_bytes > 0) {
      client->Write(decoder.SendWindowUpdate(
          0, static_cast<uint32_t>(stream_bytes)));
    }
    ++completed;
  }
  const double total_ms = MsSince(start);
  proxy.Stop();
  origin.Stop();

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("total", total_ms, "ms"));
  metrics.Push(Metric("perStream",
                      completed > 0 ? total_ms / completed : 0.0, "ms"));
  metrics.Push(Metric("streamsPerSecond",
                      total_ms > 0 ? completed * 1000.0 / total_ms : 0.0,
                      "stream/s"));
  result.Set("streams", aquascope::json::Value::Integer(kH2Streams));
  result.Set("completed", aquascope::json::Value::Integer(completed));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(completed == kH2Streams));
  return result;
}

std::string SamplePayload(std::size_t bytes) {
  const char* line =
      "{\"id\":12345,\"name\":\"aquascope\",\"tags\":[\"perf\",\"codec\"],"
      "\"nested\":{\"ok\":true,\"ratio\":0.625}}\n";
  std::string payload;
  payload.reserve(bytes + 128);
  while (payload.size() < bytes) {
    payload.append(line);
  }
  payload.resize(bytes);
  return payload;
}

std::string GzipSample(const std::string& input) {
  z_stream stream{};
  if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8,
                   Z_DEFAULT_STRATEGY) != Z_OK) {
    return {};
  }
  std::string output;
  output.resize(deflateBound(&stream, static_cast<uLong>(input.size())));
  stream.next_in = reinterpret_cast<Bytef*>(const_cast<char*>(input.data()));
  stream.avail_in = static_cast<uInt>(input.size());
  stream.next_out = reinterpret_cast<Bytef*>(output.data());
  stream.avail_out = static_cast<uInt>(output.size());
  const int status = deflate(&stream, Z_FINISH);
  output.resize(stream.total_out);
  deflateEnd(&stream);
  return status == Z_STREAM_END ? output : std::string();
}

std::string ZstdSample(const std::string& input) {
  std::string output(ZSTD_compressBound(input.size()), '\0');
  const std::size_t written =
      ZSTD_compress(output.data(), output.size(), input.data(), input.size(), 3);
  if (ZSTD_isError(written)) {
    return {};
  }
  output.resize(written);
  return output;
}

std::string BrotliSample(const std::string& input) {
  std::size_t capacity = BrotliEncoderMaxCompressedSize(input.size());
  std::string output(capacity, '\0');
  if (!BrotliEncoderCompress(5, 22, BROTLI_MODE_TEXT, input.size(),
                             reinterpret_cast<const uint8_t*>(input.data()),
                             &capacity,
                             reinterpret_cast<uint8_t*>(output.data()))) {
    return {};
  }
  output.resize(capacity);
  return output;
}

struct CodecCase {
  const char* name;
  aquascope::codec::CompressionKind kind;
  std::string sample;
};

aquascope::json::Value RunDecompress() {
  aquascope::json::Value result = Case("P3-PERF-03");
  const std::string payload = SamplePayload(256u * 1024u);
  const int iterations = 20;
  const std::size_t limit = 8u * 1024u * 1024u;
  std::vector<CodecCase> cases = {
      {"gzip", aquascope::codec::CompressionKind::kGzip, GzipSample(payload)},
      {"br", aquascope::codec::CompressionKind::kBrotli, BrotliSample(payload)},
      {"zstd", aquascope::codec::CompressionKind::kZstd, ZstdSample(payload)},
  };
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  bool ok = true;
  std::string failure;
  for (const auto& item : cases) {
    if (item.sample.empty()) {
      ok = false;
      failure = std::string(item.name) + "_sample_failed";
      continue;
    }
    auto warmup = aquascope::codec::DecompressPreview(item.kind, item.sample,
                                                      limit);
    if (!warmup.ok || warmup.data != payload) {
      ok = false;
      failure = std::string(item.name) + "_decode_mismatch";
      continue;
    }
    const auto start = std::chrono::steady_clock::now();
    std::size_t produced = 0;
    for (int index = 0; index < iterations; ++index) {
      auto decoded = aquascope::codec::DecompressPreview(item.kind, item.sample,
                                                         limit);
      produced += decoded.data.size();
    }
    const double elapsed_ms = MsSince(start);
    const double mib = static_cast<double>(produced) / (1024.0 * 1024.0);
    metrics.Push(Metric((std::string(item.name) + "MiBPerSecond").c_str(),
                        elapsed_ms > 0 ? mib * 1000.0 / elapsed_ms : 0.0,
                        "MiB/s"));
    metrics.Push(Metric((std::string(item.name) + "CompressedBytes").c_str(),
                        static_cast<double>(item.sample.size()), "bytes"));
  }
  result.Set("payloadBytes", aquascope::json::Value::Integer(
                                 static_cast<int64_t>(payload.size())));
  result.Set("iterations", aquascope::json::Value::Integer(iterations));
  result.Set("metrics", metrics);
  if (!ok) {
    Fail(&result, failure);
  } else {
    result.Set("ok", aquascope::json::Value::Bool(true));
  }
  return result;
}

aquascope::json::Value RunHistoryLoad() {
  aquascope::json::Value result = Case("P3-PERF-04");
  const std::string root =
      (std::filesystem::temp_directory_path() / "aquascope_perf_history")
          .string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  std::filesystem::create_directories(root + "/history", fs_error);
  aquascope::capture::HistoryCoordinator coordinator(root, root + "/history");
  aquascope::capture::HistoryIndex index;
  index.entries.reserve(kHistoryEntries);
  for (int item = 0; item < kHistoryEntries; ++item) {
    aquascope::capture::HistoryEntry entry;
    entry.name = "capture-" + std::to_string(item);
    entry.path = "history/capture-" + std::to_string(item) + ".har";
    entry.request_length = 1 + static_cast<uint64_t>(item % 7);
    entry.file_size = 2048 + item;
    entry.create_time_ms = 1767225600000 + item;
    index.entries.push_back(std::move(entry));
  }
  std::string error;
  const auto commit_start = std::chrono::steady_clock::now();
  if (!coordinator.CommitIndex(&index, &error)) {
    std::filesystem::remove_all(root, fs_error);
    Fail(&result, "history_commit_failed: " + error);
    return result;
  }
  const double commit_ms = MsSince(commit_start);

  const int iterations = 5;
  std::size_t loaded = 0;
  const auto load_start = std::chrono::steady_clock::now();
  for (int round = 0; round < iterations; ++round) {
    aquascope::capture::HistoryIndex loaded_index;
    if (!coordinator.LoadIndex(&loaded_index, &error)) {
      std::filesystem::remove_all(root, fs_error);
      Fail(&result, "history_load_failed: " + error);
      return result;
    }
    loaded = loaded_index.entries.size();
  }
  const double load_ms = MsSince(load_start) / iterations;
  std::filesystem::remove_all(root, fs_error);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("commit", commit_ms, "ms"));
  metrics.Push(Metric("load", load_ms, "ms"));
  metrics.Push(Metric("loadPerEntry",
                      loaded > 0 ? load_ms * 1000.0 / loaded : 0.0, "us"));
  result.Set("entries", aquascope::json::Value::Integer(kHistoryEntries));
  result.Set("loaded", aquascope::json::Value::Integer(
                           static_cast<int64_t>(loaded)));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      loaded == static_cast<std::size_t>(kHistoryEntries)));
  return result;
}

aquascope::json::Value RunHarExport() {
  aquascope::json::Value result = Case("P3-PERF-05");
  const std::string root =
      (std::filesystem::temp_directory_path() / "aquascope_perf_har").string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  std::filesystem::create_directories(root, fs_error);
  aquascope::capture::BodyStore store(root + "/bodies", 4u * 1024u * 1024u);
  aquascope::query::CaptureIndex index;
  const std::string body(512, 'h');
  for (int item = 0; item < kHarRecords; ++item) {
    uint64_t request_id = 0;
    uint64_t response_id = 0;
    store.Create(static_cast<uint64_t>(item) + 1, 1, 0, &request_id);
    store.Append(request_id, reinterpret_cast<const uint8_t*>(body.data()),
                 body.size(), true);
    store.Flush(request_id);
    store.Create(static_cast<uint64_t>(item) + 1, 2, 0, &response_id);
    store.Append(response_id, reinterpret_cast<const uint8_t*>(body.data()),
                 body.size(), true);
    store.Flush(response_id);
    aquascope::query::RecordSummary summary;
    summary.record_id = static_cast<uint64_t>(item) + 1;
    summary.request_body_id = request_id;
    summary.response_body_id = response_id;
    summary.method = "GET";
    summary.url = "https://bench.test/item/" + std::to_string(item);
    summary.status = 200;
    summary.reason = "OK";
    summary.request_headers = {{"Host", "bench.test"}};
    summary.response_headers = {{"Content-Type", "application/json"}};
    summary.request_bytes = body.size();
    summary.response_bytes = body.size();
    summary.epoch = 1;
    summary.sequence = static_cast<uint32_t>(item);
    summary.applied_version = 1;
    summary.started_ms = 1767225600000 + item;
    index.Add(summary);
  }
  const std::string target = root + "/export.har";
  const auto start = std::chrono::steady_clock::now();
  const auto report = aquascope::exporting::ExportHar(&index, &store, target);
  const double export_ms = MsSince(start);
  std::error_code size_error;
  const auto bytes = std::filesystem::file_size(target, size_error);
  std::filesystem::remove_all(root, fs_error);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("export", export_ms, "ms"));
  metrics.Push(Metric("perRecord",
                      export_ms * 1000.0 / kHarRecords, "us"));
  result.Set("records", aquascope::json::Value::Integer(kHarRecords));
  result.Set("bytes", aquascope::json::Value::Integer(
                          size_error ? 0 : static_cast<int64_t>(bytes)));
  result.Set("metrics", metrics);
  if (!report.ok()) {
    Fail(&result, "har_export_failed: " + report.error);
  } else {
    result.Set("ok", aquascope::json::Value::Bool(
                        !size_error && bytes > 0 &&
                        report.bytes_written == bytes));
  }
  return result;
}

aquascope::json::Value RunRuleEngine() {
  aquascope::json::Value result = Case("P3-PERF-06");
  const std::string root =
      (std::filesystem::temp_directory_path() / "aquascope_perf_rules").string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  std::filesystem::create_directories(root, fs_error);

  aquascope::interceptors::InterceptorChain chain;
  aquascope::runtime::RuleEngine engine(root, &chain);
  aquascope::json::Value documents = aquascope::json::Value::Object();

  aquascope::json::Value hosts = aquascope::json::Value::Object();
  hosts.Set("enabled", aquascope::json::Value::Bool(true));
  aquascope::json::Value host_list = aquascope::json::Value::Array();
  for (int item = 0; item < kHostEntries; ++item) {
    aquascope::json::Value entry = aquascope::json::Value::Object();
    entry.Set("host", aquascope::json::Value::String(
                          "api" + std::to_string(item) + ".bench.test"));
    entry.Set("toAddress", aquascope::json::Value::String(
                               "10.0.0." + std::to_string(item + 1)));
    host_list.Push(entry);
  }
  hosts.Set("list", host_list);
  documents.Set("hosts", hosts);

  aquascope::json::Value block = aquascope::json::Value::Object();
  aquascope::json::Value block_list = aquascope::json::Value::Array();
  for (int item = 0; item < kRulesPerFamily; ++item) {
    aquascope::json::Value rule = aquascope::json::Value::Object();
    rule.Set("url", aquascope::json::Value::String(
                        "*://blocked" + std::to_string(item) + ".test/*"));
    rule.Set("enabled", aquascope::json::Value::Bool(true));
    block_list.Push(rule);
  }
  block.Set("list", block_list);
  documents.Set("block", block);

  aquascope::json::Value map = aquascope::json::Value::Object();
  aquascope::json::Value map_rules = aquascope::json::Value::Array();
  for (int item = 0; item < kRulesPerFamily; ++item) {
    aquascope::json::Value rule = aquascope::json::Value::Object();
    rule.Set("name", aquascope::json::Value::String(
                         "map" + std::to_string(item)));
    rule.Set("url", aquascope::json::Value::String(
                        "*://mapped" + std::to_string(item) + ".test/*"));
    rule.Set("type", aquascope::json::Value::String("local"));
    rule.Set("enabled", aquascope::json::Value::Bool(true));
    aquascope::json::Value body = aquascope::json::Value::Object();
    body.Set("statusCode", aquascope::json::Value::Integer(200));
    body.Set("body", aquascope::json::Value::String("{\"mapped\":true}"));
    aquascope::json::Value headers = aquascope::json::Value::Object();
    headers.Set("Content-Type",
                aquascope::json::Value::String("application/json"));
    body.Set("headers", headers);
    rule.Set("item", body);
    map_rules.Push(rule);
  }
  map.Set("rules", map_rules);
  documents.Set("map", map);

  aquascope::json::Value breakpoint = aquascope::json::Value::Object();
  aquascope::json::Value pause_rules = aquascope::json::Value::Array();
  for (int item = 0; item < kRulesPerFamily; ++item) {
    aquascope::json::Value rule = aquascope::json::Value::Object();
    rule.Set("url", aquascope::json::Value::String(
                        "*://pause" + std::to_string(item) + ".test/*"));
    // Disabled: the cost of walking them is what this case measures, without
    // parking the benchmark on a breakpoint.
    rule.Set("enabled", aquascope::json::Value::Bool(false));
    pause_rules.Push(rule);
  }
  breakpoint.Set("rules", pause_rules);
  documents.Set("breakpoint", breakpoint);

  std::string error;
  const auto apply_start = std::chrono::steady_clock::now();
  if (!engine.Apply(documents, 1, &error)) {
    std::filesystem::remove_all(root, fs_error);
    Fail(&result, "rule_apply_failed: " + error);
    return result;
  }
  const double apply_ms = MsSince(apply_start);

  const auto start = std::chrono::steady_clock::now();
  int matched = 0;
  int resolved = 0;
  for (int index = 0; index < kRuleIterations; ++index) {
    aquascope::interceptors::Exchange exchange;
    exchange.request_id = static_cast<uint64_t>(index) + 1;
    exchange.method = "GET";
    // Half the requests miss every rule, half hit a late map rule: the first
    // pays the full scan, the second pays scan-until-match.
    exchange.url = (index % 2 == 0)
                       ? "https://api7.bench.test/v1/items?page=" +
                             std::to_string(index)
                       : "https://mapped60.test/v1/items";
    exchange.request_headers = {{"Host", "bench.test"}};
    exchange.epoch = 1;
    // Walk the hooks a real request walks. Hosts resolves at preConnect, the
    // block/breakpoint/script/network families at onRequest, and map only at
    // execute -- measuring onRequest alone would never reach a map rule.
    chain.Run(aquascope::interceptors::Hook::kPreConnect, &exchange);
    if (exchange.connect_url != exchange.url) {
      ++resolved;
    }
    chain.Run(aquascope::interceptors::Hook::kOnRequest, &exchange);
    chain.Run(aquascope::interceptors::Hook::kExecute, &exchange);
    if (exchange.synthetic_response) {
      ++matched;
    }
  }
  const double run_ms = MsSince(start);
  std::filesystem::remove_all(root, fs_error);

  const int rule_total =
      kHostEntries + kRulesPerFamily * 3;  // hosts, block, map, breakpoint
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("apply", apply_ms, "ms"));
  metrics.Push(Metric("run", run_ms, "ms"));
  metrics.Push(Metric("perRequest",
                      run_ms * 1000.0 / kRuleIterations, "us"));
  result.Set("rules", aquascope::json::Value::Integer(rule_total));
  result.Set("requests", aquascope::json::Value::Integer(kRuleIterations));
  result.Set("resolved", aquascope::json::Value::Integer(resolved));
  result.Set("synthetic", aquascope::json::Value::Integer(matched));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                      matched == kRuleIterations / 2 &&
                      resolved == kRuleIterations / 2));
  return result;
}

aquascope::json::Value RunBodyMemory(std::size_t body_bytes, bool capture,
                                     bool stream = false) {
  const std::string id = (stream ? "P3-PERF-MEM-SSE-"
                                 : capture ? "P3-PERF-MEM-CAPTURE-"
                                           : "P3-PERF-MEM-NOCAPTURE-") +
                         std::to_string(body_bytes);
  aquascope::json::Value result = Case(id.c_str());
  result.Set("bodyBytes",
             aquascope::json::Value::Integer(static_cast<int64_t>(body_bytes)));
  result.Set("capture", aquascope::json::Value::Bool(capture));
  result.Set("streaming", aquascope::json::Value::Bool(stream));
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_perf_mem_" + std::to_string(body_bytes) + "_" +
        (stream ? "sse" : capture ? "cap" : "raw")))
          .string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  std::filesystem::create_directories(root + "/bodies", fs_error);

  OriginServer origin(1, body_bytes, stream);
  ProxyServer proxy;
  std::unique_ptr<aquascope::capture::BodyStore> store;
  std::unique_ptr<aquascope::query::CaptureIndex> index;
  std::atomic<uint64_t> record_id{1};
  if (capture) {
    store = std::make_unique<aquascope::capture::BodyStore>(
        root + "/bodies", 4u * 1024u * 1024u);
    index = std::make_unique<aquascope::query::CaptureIndex>(store.get());
    aquascope::runtime::ProtocolCapture callbacks;
    callbacks.next_id = [&] { return record_id.fetch_add(1); };
    callbacks.begin = [&](const aquascope::interceptors::Exchange& exchange) {
      aquascope::query::RecordSummary summary;
      summary.record_id = exchange.request_id;
      summary.method = exchange.method;
      summary.url = exchange.url;
      uint64_t request_body = 0;
      uint64_t response_body = 0;
      store->Create(summary.record_id, 0, 0, &request_body);
      store->Create(summary.record_id, 1, 0, &response_body);
      summary.request_body_id = request_body;
      summary.response_body_id = response_body;
      index->Add(summary);
    };
    callbacks.bytes = [&](uint64_t id, uint32_t side, const std::string& bytes) {
      aquascope::query::RecordSummary summary;
      if (index->Find(id, &summary) != aquascope::query::QueryStatus::kOk) {
        return;
      }
      const uint64_t body = side ? summary.response_body_id
                                 : summary.request_body_id;
      store->Append(body, reinterpret_cast<const uint8_t*>(bytes.data()),
                    bytes.size(), true);
      store->Flush(body);
    };
    callbacks.frame = [&](uint64_t id, uint32_t side,
                          const std::string& data, uint32_t opcode) {
      aquascope::query::RecordSummary summary;
      if (index->Find(id, &summary) != aquascope::query::QueryStatus::kOk) {
        return;
      }
      uint32_t count = 0;
      index->FrameCount(id, &count);
      aquascope::json::Value frame = aquascope::json::Value::Object();
      frame.Set("index", aquascope::json::Value::Integer(count));
      frame.Set("opcode", aquascope::json::Value::Integer(opcode));
      frame.Set("fin", aquascope::json::Value::Bool(true));
      frame.Set("fromClient", aquascope::json::Value::Bool(side == 0));
      frame.Set("time", aquascope::json::Value::String(""));
      frame.Set("bytes", aquascope::json::Value::Integer(data.size()));
      frame.Set("text", aquascope::json::Value::String(data.substr(0, 4096)));
      frame.Set("clipped", aquascope::json::Value::Bool(data.size() > 4096));
      index->AppendFrame(id, aquascope::json::Serialize(frame));
    };
    callbacks.complete = [&](const aquascope::interceptors::Exchange& exchange) {
      aquascope::query::RecordSummary summary;
      if (index->Find(exchange.request_id, &summary) !=
          aquascope::query::QueryStatus::kOk) {
        return;
      }
      // Ordinary responses are buffered by Exchange and persisted once here.
      // SSE uses callbacks.bytes while streaming and must not be appended a
      // second time from response_body (which stays empty on that path).
      if (!stream && !exchange.response_body.empty()) {
        store->Append(summary.response_body_id,
                      reinterpret_cast<const uint8_t*>(
                          exchange.response_body.data()),
                      exchange.response_body.size(), true);
        store->Flush(summary.response_body_id);
      }
      index->Update(exchange.request_id, exchange.status,
                    exchange.request_body.size(),
                    exchange.response_body.size());
    };
    proxy.set_capture(std::move(callbacks));
  }
  if (!origin.Start() || !proxy.Start()) {
    Fail(&result, "loopback_start_failed");
    origin.Stop();
    proxy.Stop();
    return result;
  }

  std::string error;
  auto client = aquascope::net::Stream::Connect("127.0.0.1", proxy.port(),
                                                &error, 10000);
  std::string response;
  bool complete = false;
  if (client) {
    const std::string request =
        "GET http://127.0.0.1:" + std::to_string(origin.port()) +
        (stream ? "/events" : "/large") +
        " HTTP/1.1\r\nHost: 127.0.0.1:" +
        std::to_string(origin.port()) +
        (stream ? "\r\nAccept: text/event-stream" : "") +
        "\r\nConnection: close\r\n\r\n";
    const bool wrote = client->Write(request);
    if (stream) {
      // Consume and discard chunks so the client does not add a second whole
      // body copy. The proxy path is what this memory case measures.
      char chunk[16384];
      std::size_t received = 0;
      bool terminal = false;
      std::string tail;
      const auto deadline =
          std::chrono::steady_clock::now() + std::chrono::seconds(60);
      while (wrote && std::chrono::steady_clock::now() < deadline) {
        const int n = client->Read(chunk, sizeof(chunk));
        if (n <= 0) break;
        received += static_cast<std::size_t>(n);
        tail.append(chunk, static_cast<std::size_t>(n));
        if (tail.size() > 128) tail = tail.substr(tail.size() - 128);
        if (tail.find("0\r\n\r\n") != std::string::npos) {
          terminal = true;
          break;
        }
      }
      complete = terminal && received >= body_bytes;
    } else {
      complete = wrote && ReadAll(client.get(), &response) &&
                 response.size() >= body_bytes;
    }
  }
  const std::size_t peak = PeakWorkingSetBytes();
  const std::size_t current = CurrentWorkingSetBytes();
  std::size_t stored = 0;
  std::size_t memory = 0;
  std::size_t spool = 0;
  if (store) {
    stored = store->SpoolBytes();
    memory = store->MemoryBytes();
    spool = store->SpoolBytes();
  }
  proxy.Stop();
  origin.Stop();
  store.reset();
  index.reset();
  std::filesystem::remove_all(root, fs_error);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("peakWorkingSet", static_cast<double>(peak), "bytes"));
  metrics.Push(Metric("currentWorkingSet", static_cast<double>(current),
                      "bytes"));
  metrics.Push(Metric("bodyBuffer", static_cast<double>(response.size()),
                      "bytes"));
  metrics.Push(Metric("bodyStoreMemory", static_cast<double>(memory), "bytes"));
  metrics.Push(Metric("bodyStoreSpool", static_cast<double>(spool), "bytes"));
  result.Set("metrics", metrics);
  result.Set("note", aquascope::json::Value::String(
                         "host peak working set; not device RSS. The client "
                         "also retains the whole response for verification."));
  result.Set("ok", aquascope::json::Value::Bool(complete));
  return result;
}

aquascope::json::Value RunHistoryScale(std::size_t entries) {
  aquascope::json::Value result = Case(("P3-PERF-HISTORY-" +
                                        std::to_string(entries)).c_str());
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_perf_history_" + std::to_string(entries)))
          .string();
  std::error_code fs_error;
  std::filesystem::remove_all(root, fs_error);
  std::filesystem::create_directories(root + "/history", fs_error);
  aquascope::capture::HistoryCoordinator coordinator(root, root + "/history");
  aquascope::capture::HistoryIndex index;
  index.entries.reserve(entries);
  for (std::size_t item = 0; item < entries; ++item) {
    aquascope::capture::HistoryEntry entry;
    entry.name = "capture-" + std::to_string(item);
    entry.path = "history/capture-" + std::to_string(item) + ".har";
    entry.request_length = 1 + static_cast<uint64_t>(item % 7);
    entry.file_size = 2048 + item;
    entry.create_time_ms = 1767225600000 + static_cast<int64_t>(item);
    index.entries.push_back(std::move(entry));
  }
  std::string error;
  const auto commit_start = std::chrono::steady_clock::now();
  if (!coordinator.CommitIndex(&index, &error)) {
    Fail(&result, "history_commit_failed: " + error);
    return result;
  }
  const double commit_ms = MsSince(commit_start);

  aquascope::capture::HistoryIndex loaded;
  const auto load_start = std::chrono::steady_clock::now();
  const bool loaded_ok = coordinator.LoadIndex(&loaded, &error);
  const double load_ms = MsSince(load_start);

  // In-memory list paging is direct indexing, independent of offset. These
  // timings document 2k/20k/100k without conflating them with HAR line scans.
  const auto page_start = std::chrono::steady_clock::now();
  std::size_t page_total = 0;
  for (int round = 0; round < 200; ++round) {
    const std::size_t offset = (round % 2 == 0)
                                   ? 0
                                   : loaded.entries.size() > 32
                                         ? loaded.entries.size() - 32
                                         : 0;
    const std::size_t end = std::min(loaded.entries.size(), offset + 32);
    page_total += end - offset;
  }
  const double page_ms = MsSince(page_start) / 200.0;

  // Build SearchDocument once, then run the production linear matcher. The
  // last-page query forces a full scan and collects every hit.
  std::vector<aquascope::query::SearchDocument> documents;
  documents.reserve(loaded.entries.size());
  for (std::size_t item = 0; item < loaded.entries.size(); ++item) {
    aquascope::query::SearchDocument document;
    document.record_id = item + 1;
    document.method = "GET";
    document.url = "https://history.test/items/" + std::to_string(item) +
                   "?needle=match";
    document.status = 200;
    document.started_ms = static_cast<int64_t>(item);
    documents.push_back(std::move(document));
  }
  aquascope::query::SearchQuery query;
  query.keyword = "needle=match";
  query.fields = {aquascope::query::SearchField::kUrl};
  query.offset = static_cast<uint32_t>(entries > 50 ? entries - 50 : 0);
  query.limit = 50;
  query.timeout_ms = 0;
  const auto search_start = std::chrono::steady_clock::now();
  const auto search = aquascope::query::Search(documents, query, 0);
  const double search_ms = MsSince(search_start);

  // Materialize a minimal line-delimited HAR archive and time the real
  // ReadArchivePage first/last-page scans. Last page is O(offset).
  const std::string archive_path = root + "/history/scale.har";
  {
    std::FILE* file = std::fopen(archive_path.c_str(), "wb");
    if (file == nullptr) {
      Fail(&result, "archive_open_failed");
      return result;
    }
    const std::string line =
        "{\"request\":{\"method\":\"GET\",\"url\":"
        "\"https://history.test/item\"},\"response\":{\"status\":200}}\n";
    for (std::size_t item = 0; item < entries; ++item) {
      if (std::fwrite(line.data(), 1, line.size(), file) != line.size()) {
        std::fclose(file);
        Fail(&result, "archive_write_failed");
        return result;
      }
    }
    std::fclose(file);
  }
  double archive_first_ms = 0;
  double archive_last_ms = 0;
  std::size_t archive_last_lines = 0;
  {
    const auto first_start = std::chrono::steady_clock::now();
    const auto first =
        aquascope::capture::HistoryCoordinator::ReadArchivePage(
            archive_path, 0, 50);
    archive_first_ms = MsSince(first_start);
    const auto last_start = std::chrono::steady_clock::now();
    const auto last =
        aquascope::capture::HistoryCoordinator::ReadArchivePage(
            archive_path, static_cast<uint32_t>(entries - 50), 50);
    archive_last_ms = MsSince(last_start);
    archive_last_lines = last.lines.size();
    if (!first.ok() || !last.ok()) {
      Fail(&result, "archive_page_failed");
      return result;
    }
  }
  const std::size_t peak = PeakWorkingSetBytes();
  std::filesystem::remove_all(root, fs_error);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("commit", commit_ms, "ms"));
  metrics.Push(Metric("load", load_ms, "ms"));
  metrics.Push(Metric("page", page_ms, "ms"));
  metrics.Push(Metric("searchLast", search_ms, "ms"));
  metrics.Push(Metric("archiveFirst", archive_first_ms, "ms"));
  metrics.Push(Metric("archiveLast", archive_last_ms, "ms"));
  metrics.Push(Metric("peakWorkingSet", static_cast<double>(peak), "bytes"));
  result.Set("entries",
             aquascope::json::Value::Integer(static_cast<int64_t>(entries)));
  result.Set("searchScanned",
             aquascope::json::Value::Integer(static_cast<int64_t>(
                 search.scanned)));
  result.Set("searchHits", aquascope::json::Value::Integer(
                               static_cast<int64_t>(search.hits.size())));
  result.Set("metrics", metrics);
  result.Set("ok", aquascope::json::Value::Bool(
                       loaded_ok && loaded.entries.size() == entries &&
                       search.hits.size() == 50 && page_total > 0 &&
                       archive_last_lines == 50));
  return result;
}

struct ExportFixture {
  std::string root;
  std::unique_ptr<aquascope::capture::BodyStore> store;
  std::unique_ptr<aquascope::query::CaptureIndex> index;
};

ExportFixture MakeExportFixture(std::size_t records) {
  ExportFixture fixture;
  fixture.root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_perf_export_" + std::to_string(records)))
          .string();
  std::error_code error;
  std::filesystem::remove_all(fixture.root, error);
  std::filesystem::create_directories(fixture.root + "/bodies", error);
  fixture.store = std::make_unique<aquascope::capture::BodyStore>(
      fixture.root + "/bodies", 4u * 1024u * 1024u);
  fixture.index =
      std::make_unique<aquascope::query::CaptureIndex>(fixture.store.get());
  const std::string body(512, 'h');
  for (std::size_t item = 0; item < records; ++item) {
    uint64_t request_id = 0;
    uint64_t response_id = 0;
    fixture.store->Create(item + 1, 1, 0, &request_id);
    fixture.store->Append(request_id,
                          reinterpret_cast<const uint8_t*>(body.data()),
                          body.size(), true);
    fixture.store->Flush(request_id);
    fixture.store->Create(item + 1, 2, 0, &response_id);
    fixture.store->Append(response_id,
                          reinterpret_cast<const uint8_t*>(body.data()),
                          body.size(), true);
    fixture.store->Flush(response_id);
    aquascope::query::RecordSummary summary;
    summary.record_id = item + 1;
    summary.request_body_id = request_id;
    summary.response_body_id = response_id;
    summary.method = "GET";
    summary.url = "https://bench.test/item/" + std::to_string(item);
    summary.status = 200;
    summary.reason = "OK";
    summary.request_headers = {{"Host", "bench.test"}};
    summary.response_headers = {{"Content-Type", "application/json"}};
    summary.request_bytes = body.size();
    summary.response_bytes = body.size();
    summary.started_ms = 1767225600000 + static_cast<int64_t>(item);
    fixture.index->Add(summary);
  }
  return fixture;
}

aquascope::json::Value RunExportScale(std::size_t records, bool zip) {
  const std::string id = zip ? "P3-PERF-ZIP-" + std::to_string(records)
                             : "P3-PERF-HAR-" + std::to_string(records);
  aquascope::json::Value result = Case(id.c_str());
  auto fixture = MakeExportFixture(records);
  const std::string target =
      fixture.root + (zip ? "/export.zip" : "/export.har");
  const auto start = std::chrono::steady_clock::now();
  bool ok = false;
  std::string error;
  uint64_t bytes_written = 0;
  if (!zip) {
    const auto report = aquascope::exporting::ExportHar(
        fixture.index.get(), fixture.store.get(), target);
    ok = report.ok();
    error = report.error;
    bytes_written = report.bytes_written;
  } else {
    aquascope::exporting::ZipWriter writer(target);
    ok = writer.Open(&error);
    for (std::size_t item = 0; ok && item < records; ++item) {
      aquascope::query::RecordSummary summary;
      if (fixture.index->Find(item + 1, &summary) !=
          aquascope::query::QueryStatus::kOk) {
        ok = false;
        error = "record_missing";
        break;
      }
      ok = writer.AddBodyEntry(fixture.store.get(),
                               std::to_string(item) + "/response.bin",
                               summary.response_body_id, nullptr, &error);
    }
    if (ok) {
      ok = writer.Close(&error);
    } else {
      writer.Abort();
    }
  }
  const double elapsed_ms = MsSince(start);
  const std::size_t peak = PeakWorkingSetBytes();
  std::error_code fs_error;
  const auto file_bytes = std::filesystem::file_size(target, fs_error);
  if (!fs_error) {
    bytes_written = static_cast<uint64_t>(file_bytes);
  }
  std::filesystem::remove_all(fixture.root, fs_error);

  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("export", elapsed_ms, "ms"));
  metrics.Push(Metric("perRecord",
                       records ? elapsed_ms * 1000.0 / records : 0.0, "us"));
  metrics.Push(Metric("peakWorkingSet", static_cast<double>(peak), "bytes"));
  metrics.Push(Metric("bytes", static_cast<double>(bytes_written), "bytes"));
  result.Set("records",
             aquascope::json::Value::Integer(static_cast<int64_t>(records)));
  result.Set("streamingBodyReads", aquascope::json::Value::Bool(true));
  result.Set("metrics", metrics);
  if (!ok) {
    Fail(&result, "export_failed: " + error);
  } else {
    result.Set("ok", aquascope::json::Value::Bool(bytes_written > 0));
  }
  return result;
}

aquascope::json::Value RunSseLatency(int events = 200) {
  aquascope::json::Value result = Case("P3-PERF-SSE-LATENCY");
  OriginServer origin(1, 0, true, events, 10);
  ProxyServer proxy;
  if (!origin.Start() || !proxy.Start()) {
    Fail(&result, "sse_latency_start_failed");
    origin.Stop();
    proxy.Stop();
    return result;
  }
  std::string error;
  auto client = aquascope::net::Stream::Connect("127.0.0.1", proxy.port(),
                                                &error, 10000);
  if (!client ||
      !client->Write(
          "GET http://127.0.0.1:" + std::to_string(origin.port()) +
          "/latency HTTP/1.1\r\nHost: 127.0.0.1\r\nAccept: "
          "text/event-stream\r\nConnection: close\r\n\r\n")) {
    Fail(&result, "sse_latency_connect_failed");
    origin.Stop();
    proxy.Stop();
    return result;
  }
  std::vector<double> latencies;
  std::string buffer;
  char chunk[4096];
  while (static_cast<int>(latencies.size()) < events) {
    const int n = client->Read(chunk, sizeof(chunk));
    if (n <= 0) break;
    buffer.append(chunk, static_cast<std::size_t>(n));
    std::size_t position = 0;
    while (true) {
      const auto at = buffer.find("\"seq\":", position);
      if (at == std::string::npos) break;
      const auto end = buffer.find('}', at);
      if (end == std::string::npos) break;
      const int seq = std::atoi(buffer.c_str() + at + 6);
      const auto observed =
          std::chrono::duration_cast<std::chrono::nanoseconds>(
              std::chrono::steady_clock::now().time_since_epoch())
              .count();
      const int64_t sent = origin.sentNs(seq);
      if (seq == static_cast<int>(latencies.size()) && sent > 0 &&
          observed >= sent) {
        latencies.push_back(static_cast<double>(observed - sent) / 1e6);
      }
      position = end + 1;
    }
    if (buffer.size() > 65536) buffer.clear();
  }
  double total = 0;
  double maximum = 0;
  for (double value : latencies) {
    total += value;
    maximum = std::max(maximum, value);
  }
  std::sort(latencies.begin(), latencies.end());
  const double p95 = latencies.empty()
                         ? 0
                         : latencies[static_cast<std::size_t>(
                               std::ceil(0.95 * latencies.size())) -
                           1];
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  metrics.Push(Metric("events", static_cast<double>(latencies.size()), "count"));
  metrics.Push(Metric("avgLatency",
                      latencies.empty() ? 0 : total / latencies.size(), "ms"));
  metrics.Push(Metric("p95Latency", p95, "ms"));
  metrics.Push(Metric("maxLatency", maximum, "ms"));
  result.Set("metrics", metrics);
  result.Set("eventDelayMs", aquascope::json::Value::Integer(10));
  result.Set("ok", aquascope::json::Value::Bool(
                       static_cast<int>(latencies.size()) == events));
  proxy.Stop();
  origin.Stop();
  return result;
}

aquascope::json::Value RunCompressionReal(std::size_t bytes, bool binary) {
  const std::string id = "P3-PERF-CODEC-" +
                         std::string(binary ? "binary-" : "text-") +
                         std::to_string(bytes);
  aquascope::json::Value result = Case(id.c_str());
  std::string input(bytes, '\0');
  if (binary) {
    std::mt19937 rng(1234567u + static_cast<uint32_t>(bytes));
    for (char& value : input) {
      value = static_cast<char>(rng() & 0xff);
    }
  } else {
    const std::string line =
        "{\"id\":12345,\"name\":\"aquascope\",\"ok\":true} ";
    for (std::size_t position = 0; position < input.size(); ++position) {
      input[position] = line[position % line.size()];
    }
  }
  struct Item {
    const char* name;
    aquascope::codec::CompressionKind kind;
    std::string compressed;
  };
  std::vector<Item> items;
  items.push_back({"gzip", aquascope::codec::CompressionKind::kGzip,
                   GzipSample(input)});
  items.push_back(
      {"br", aquascope::codec::CompressionKind::kBrotli, BrotliSample(input)});
  items.push_back({"zstd", aquascope::codec::CompressionKind::kZstd,
                   ZstdSample(input)});
  aquascope::json::Value metrics = aquascope::json::Value::Array();
  bool ok = true;
  std::string failure;
  for (auto& item : items) {
    if (item.compressed.empty()) {
      ok = false;
      failure = std::string(item.name) + "_compress_failed";
      continue;
    }
    // Preserve the explicit full-preview policy for this benchmark: these
    // samples are below both the byte and ratio ceilings.
    auto decoded = aquascope::codec::DecompressPreview(
        item.kind, item.compressed, bytes + 1024, 0);
    if (!decoded.ok || decoded.data != input) {
      ok = false;
      failure = std::string(item.name) + "_decode_failed:" + decoded.error;
      continue;
    }
    const auto start = std::chrono::steady_clock::now();
    auto again = aquascope::codec::DecompressPreview(
        item.kind, item.compressed, bytes + 1024, 0);
    const double elapsed_ms = MsSince(start);
    metrics.Push(Metric((std::string(item.name) + "MiBPerSecond").c_str(),
                         elapsed_ms > 0
                             ? static_cast<double>(bytes) / (1024.0 * 1024.0) *
                                   1000.0 / elapsed_ms
                             : 0.0,
                         "MiB/s"));
    metrics.Push(Metric((std::string(item.name) + "CompressedBytes").c_str(),
                        static_cast<double>(item.compressed.size()), "bytes"));
    if (!again.ok) {
      ok = false;
      failure = std::string(item.name) + "_second_decode_failed";
    }
  }
  result.Set("payloadBytes",
             aquascope::json::Value::Integer(static_cast<int64_t>(bytes)));
  result.Set("binary", aquascope::json::Value::Bool(binary));
  result.Set("metrics", metrics);
  if (!ok) {
    Fail(&result, failure);
  } else {
    result.Set("ok", aquascope::json::Value::Bool(true));
  }
  return result;
}

}  // namespace

int main(int argc, char** argv) {
  const char* output = "build/P3-perf.json";
  std::string only;
  std::size_t memory_body_bytes = 0;
  bool memory_capture = false;
  bool memory_stream = false;
  for (int index = 1; index + 1 < argc; ++index) {
    if (std::strcmp(argv[index], "--json") == 0) {
      output = argv[index + 1];
    } else if (std::strcmp(argv[index], "--only") == 0) {
      only = argv[index + 1];
    } else if (std::strcmp(argv[index], "--memory-body-bytes") == 0) {
      memory_body_bytes = static_cast<std::size_t>(
          std::strtoull(argv[index + 1], nullptr, 10));
    } else if (std::strcmp(argv[index], "--memory-capture") == 0) {
      memory_capture = std::strcmp(argv[index + 1], "1") == 0;
    } else if (std::strcmp(argv[index], "--memory-stream") == 0) {
      memory_stream = std::strcmp(argv[index + 1], "1") == 0;
    }
  }
#ifdef _WIN32
  WSADATA data;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    std::fprintf(stderr, "WSAStartup failed\n");
    return 2;
  }
#endif

  aquascope::json::Value report = aquascope::json::Value::Object();
  report.Set("suite", aquascope::json::Value::String("p3"));
  report.Set("generatedAt", aquascope::json::Value::String("host-run"));
  report.Set("machine", aquascope::json::Value::String(
                            std::string("cpp") +
                            std::to_string(sizeof(void*) * 8) + "-bit"));
  report.Set("hardwareThreads", aquascope::json::Value::Integer(
                                    static_cast<int64_t>(
                                        std::thread::hardware_concurrency())));
  report.Set("device", aquascope::json::Value::String(
                           "not-verified (host benchmark; not a device conclusion)"));

  aquascope::json::Value results = aquascope::json::Value::Array();
  if (only == "memory") {
    results.Push(RunBodyMemory(memory_body_bytes, memory_capture,
                               memory_stream));
  } else if (only == "history") {
    results.Push(RunHistoryScale(2000));
    results.Push(RunHistoryScale(20000));
    results.Push(RunHistoryScale(100000));
  } else if (only == "export") {
    results.Push(RunExportScale(1000, false));
    results.Push(RunExportScale(10000, false));
    results.Push(RunExportScale(1000, true));
    results.Push(RunExportScale(10000, true));
  } else if (only == "codec-real") {
    results.Push(RunCompressionReal(1u * 1024u * 1024u, false));
    results.Push(RunCompressionReal(1u * 1024u * 1024u, true));
    results.Push(RunCompressionReal(8u * 1024u * 1024u, false));
    results.Push(RunCompressionReal(8u * 1024u * 1024u, true));
    results.Push(RunSseLatency());
  } else if (only == "extended") {
    results.Push(RunHistoryScale(2000));
    results.Push(RunHistoryScale(20000));
    results.Push(RunHistoryScale(100000));
    results.Push(RunExportScale(1000, false));
    results.Push(RunExportScale(10000, false));
    results.Push(RunExportScale(1000, true));
    results.Push(RunExportScale(10000, true));
    results.Push(RunCompressionReal(1u * 1024u * 1024u, false));
    results.Push(RunCompressionReal(1u * 1024u * 1024u, true));
    results.Push(RunCompressionReal(8u * 1024u * 1024u, false));
    results.Push(RunCompressionReal(8u * 1024u * 1024u, true));
    results.Push(RunSseLatency());
  } else if (!only.empty()) {
    std::fprintf(stderr, "unknown --only value: %s\n", only.c_str());
    return 2;
  } else {
    results.Push(RunHttp1Forward());
    results.Push(RunH2Forward());
    results.Push(RunDecompress());
    results.Push(RunHistoryLoad());
    results.Push(RunHarExport());
    results.Push(RunRuleEngine());
  }
  report.Set("results", results);

  const std::string serialized = aquascope::json::Serialize(report);
  if (!aquascope::storage::AtomicWriteFile(output, serialized, false).ok()) {
    std::fprintf(stderr, "cannot write %s\n", output);
    return 2;
  }
  std::printf("%s\n", serialized.c_str());
#ifdef _WIN32
  WSACleanup();
#endif
  return 0;
}
