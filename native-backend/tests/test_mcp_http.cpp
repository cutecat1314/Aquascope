#include "http_server.h"
#include "json_value.h"

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <filesystem>
#include <future>
#include <mutex>
#include <stdexcept>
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
std::mutex g_failures_mutex;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::lock_guard<std::mutex> lock(g_failures_mutex);
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string TempRoot() {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_mcp_http_" + std::to_string(stamp)))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

using Clock = std::chrono::steady_clock;
using Milliseconds = std::chrono::milliseconds;

int64_t ElapsedMs(Clock::time_point start) {
  return std::chrono::duration_cast<Milliseconds>(Clock::now() - start).count();
}

constexpr const char* kToken = "0123456789abcdef0123456789abcdef01234567";
constexpr int kConnectionLimit = 4;

aquascope::mcp::AuthConfig Auth() {
  aquascope::mcp::AuthConfig auth;
  auth.token = kToken;
  return auth;
}

aquascope::tools::HttpSpec McpSpec(uint16_t port, const std::string& body) {
  aquascope::tools::HttpSpec spec;
  spec.method = "POST";
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/mcp";
  spec.timeout_ms = 5000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.headers.push_back({"Authorization", "Bearer " + std::string(kToken)});
  spec.body = body;
  return spec;
}

std::string ListBody(int id) {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + std::to_string(id) +
         ",\"method\":\"tools/list\"}";
}

std::string CallBody(int id, const std::string& name = "list_flows",
                     const std::string& arguments = "{}") {
  return "{\"jsonrpc\":\"2.0\",\"id\":" + std::to_string(id) +
         ",\"method\":\"tools/call\",\"params\":{\"name\":\"" + name +
         "\",\"arguments\":" + arguments + "}}";
}

using HttpResponse = aquascope::tools::HttpOutcome;
using HttpResponseFuture = std::future<HttpResponse>;

HttpResponseFuture Launch(const aquascope::tools::HttpSpec& spec) {
  return std::async(std::launch::async,
                    [spec] { return aquascope::tools::ExecuteHttp(spec); });
}

class InvokeGate {
 public:
  explicit InvokeGate(bool block) : block_(block) {}

  aquascope::mcp::McpCallResult Call() {
    {
      std::unique_lock<std::mutex> lock(mutex_);
      ++calls_;
      cv_.notify_all();
      if (block_) {
        cv_.wait(lock, [this] { return released_; });
      }
    }
    if (delay_ > Milliseconds(0)) {
      std::this_thread::sleep_for(delay_);
    }
    aquascope::mcp::McpCallResult result;
    result.ok = true;
    result.result_json = "{\"gate\":true}";
    return result;
  }

  bool WaitForCalls(int expected) {
    std::unique_lock<std::mutex> lock(mutex_);
    return cv_.wait_for(lock, Milliseconds(5000),
                        [this, expected] { return calls_ >= expected; });
  }

  void Release() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      released_ = true;
    }
    cv_.notify_all();
  }

  void set_delay(Milliseconds delay) { delay_ = delay; }

 private:
  std::mutex mutex_;
  std::condition_variable cv_;
  int calls_ = 0;
  bool block_ = false;
  bool released_ = false;
  Milliseconds delay_{0};
};

bool WaitForHttp(const aquascope::tools::HttpSpec& spec) {
  const auto deadline = Clock::now() + Milliseconds(5000);
  while (Clock::now() < deadline) {
    auto outcome = aquascope::tools::ExecuteHttp(spec);
    if (outcome.status == 200) {
      return true;
    }
    std::this_thread::sleep_for(Milliseconds(10));
  }
  return false;
}

void TestTwoClientLatency() {
  InvokeGate gate(false);
  gate.set_delay(Milliseconds(200));
  aquascope::mcp::McpContext context;
  context.invoke = [&](const std::string&, const std::string&) {
    return gate.Call();
  };
  auto auth = Auth();
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "latency server starts");

  const auto slow = McpSpec(server.port(), CallBody(1));
  const auto fast = McpSpec(server.port(), ListBody(2));
  std::vector<int64_t> samples;
  for (int iteration = 0; iteration < 5; ++iteration) {
    auto slow_future = Launch(slow);
    Check(gate.WaitForCalls(iteration + 1), "slow tool call entered");
    std::this_thread::sleep_for(Milliseconds(50));
    const auto fast_start = Clock::now();
    auto fast_outcome = aquascope::tools::ExecuteHttp(fast);
    samples.push_back(ElapsedMs(fast_start));
    Check(fast_outcome.status == 200, "latency B request completes");
    auto slow_outcome = slow_future.get();
    Check(slow_outcome.status == 200, "latency A request completes");
  }

  int64_t total = 0;
  std::printf("MCP two-client B latency ms (5 samples):");
  for (const auto sample : samples) {
    std::printf(" %lld", static_cast<long long>(sample));
    total += sample;
  }
  std::printf(" avg=%.1f\n", static_cast<double>(total) / samples.size());
  std::fflush(stdout);
  server.Stop();
}

void TestConcurrentCompletion() {
  InvokeGate gate(true);
  aquascope::mcp::McpContext context;
  context.invoke = [&](const std::string&, const std::string&) {
    return gate.Call();
  };
  auto auth = Auth();
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "concurrent server starts");

  auto slow_future = Launch(McpSpec(server.port(), CallBody(1)));
  Check(gate.WaitForCalls(1), "concurrent blocked call entered");
  const auto fast_start = Clock::now();
  auto fast_future = Launch(McpSpec(server.port(), ListBody(2)));
  const bool ready =
      fast_future.wait_for(Milliseconds(250)) == std::future_status::ready;
  const int64_t elapsed = ElapsedMs(fast_start);
  Check(ready, "MCP.http concurrent completion: B finishes within 250ms while A is blocked");
  if (!ready) {
    gate.Release();
  }
  if (ready) {
    auto fast_outcome = fast_future.get();
    Check(fast_outcome.status == 200, "concurrent B response status");
  } else {
    fast_future.get();
  }
  gate.Release();
  Check(slow_future.get().status == 200, "concurrent A response status");
  std::printf("MCP gated B completion: %s, %lld ms\n",
              ready ? "ready" : "timeout", static_cast<long long>(elapsed));
  server.Stop();
}

void TestConnectionLimit() {
  InvokeGate gate(true);
  aquascope::mcp::McpContext context;
  context.invoke = [&](const std::string&, const std::string&) {
    return gate.Call();
  };
  auto auth = Auth();
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "limit server starts");

  std::vector<HttpResponseFuture> calls;
  for (int index = 0; index < kConnectionLimit; ++index) {
    calls.push_back(Launch(McpSpec(server.port(), CallBody(index + 1))));
  }
  const bool filled = gate.WaitForCalls(kConnectionLimit);
  Check(filled, "MCP.http connection limit: four calls occupy all workers");

  if (filled) {
    aquascope::tools::HttpSpec excess =
        McpSpec(server.port(), ListBody(100));
    excess.timeout_ms = 2000;
    auto rejected = aquascope::tools::ExecuteHttp(excess);
    Check(!rejected.ok && rejected.status == 0,
          "MCP.http over-limit: fifth connection is closed without a new HTTP error");
  }

  gate.Release();
  for (auto& call : calls) {
    Check(call.get().status == 200, "bounded connection call completes");
  }
  Check(WaitForHttp(McpSpec(server.port(), ListBody(200))),
        "connection slots are reused after completion");
  server.Stop();
}

void TestExceptionIsolation() {
  InvokeGate gate(true);
  aquascope::mcp::McpContext context;
  context.invoke = [&](const std::string& name, const std::string&) {
    if (name == "throw_now") {
      throw std::runtime_error("injected_mcp_failure");
    }
    return gate.Call();
  };
  auto auth = Auth();
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "exception server starts");

  auto blocked = Launch(McpSpec(server.port(), CallBody(1)));
  Check(gate.WaitForCalls(1), "exception isolation blocked call entered");
  auto throwing = Launch(McpSpec(server.port(), CallBody(2, "throw_now")));
  if (throwing.wait_for(Milliseconds(3000)) != std::future_status::ready) {
    gate.Release();
  }
  auto failed = throwing.get();
  Check(!failed.ok, "MCP.http exception isolation: throwing connection closes");

  auto other = aquascope::tools::ExecuteHttp(McpSpec(server.port(), ListBody(3)));
  Check(other.status == 200,
        "MCP.http exception isolation: other connection still served");
  gate.Release();
  Check(blocked.get().status == 200, "blocked connection survives peer exception");
  Check(WaitForHttp(McpSpec(server.port(), ListBody(4))),
        "worker remains usable after tool exception");
  server.Stop();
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

RawSocket OpenRawConnection(uint16_t port) {
  RawSocket socket_handle = socket(AF_INET, SOCK_STREAM, 0);
  if (socket_handle == kInvalidSocket) {
    return kInvalidSocket;
  }
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_port = htons(port);
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (connect(socket_handle, reinterpret_cast<sockaddr*>(&address),
              sizeof(address)) != 0) {
    CloseRaw(socket_handle);
    return kInvalidSocket;
  }
  return socket_handle;
}

void TestStopReclaims() {
  auto auth = Auth();
  aquascope::mcp::McpContext context;
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "stop server starts");

  const RawSocket idle = OpenRawConnection(server.port());
  Check(idle != kInvalidSocket, "idle raw MCP connection opened");
  auto stop_start = Clock::now();
  auto stopped = std::async(std::launch::async, [&] { server.Stop(); });
  bool stop_ready = stopped.wait_for(Milliseconds(3000)) ==
                    std::future_status::ready;
  Check(stop_ready, "MCP.http Stop: idle receive connection is reclaimed");
  if (!stop_ready && idle != kInvalidSocket) {
    CloseRaw(idle);
  }
  stopped.get();
  const int64_t stop_ms = ElapsedMs(stop_start);
  std::printf("MCP Stop with idle connection: %lld ms\n",
              static_cast<long long>(stop_ms));
  if (idle != kInvalidSocket) {
    CloseRaw(idle);
  }

  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "server restarts after Stop");
  Check(WaitForHttp(McpSpec(server.port(), ListBody(1))),
        "restarted workers serve requests");

  InvokeGate gate(true);
  server.Stop();
  context.invoke = [&](const std::string&, const std::string&) {
    return gate.Call();
  };
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "active-stop server starts");
  auto active = Launch(McpSpec(server.port(), CallBody(2)));
  Check(gate.WaitForCalls(1), "active Stop call entered");
  auto active_stop = std::async(std::launch::async, [&] { server.Stop(); });
  gate.Release();
  stop_ready = active_stop.wait_for(Milliseconds(3000)) ==
               std::future_status::ready;
  Check(stop_ready, "MCP.http Stop: active call worker joined after invocation released");
  active_stop.get();
  active.get();
  Check(!server.running(), "MCP.http Stop leaves stopped state");
}

void TestServer() {
  const std::string root = TempRoot();
  aquascope::capture::BodyStore store(root + "/bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  aquascope::query::RecordSummary summary;
  summary.record_id = 1;
  summary.method = "GET";
  summary.url = "https://mcp.test/";
  summary.status = 200;
  index.Add(summary);

  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  aquascope::tools::ReplayManager replay;
  aquascope::mcp::McpContext context;
  context.index = &index;
  context.bodies = &store;
  context.history = &history;
  context.replay = &replay;
  context.proxy_status = [] { return std::string("{\"running\":true}"); };

  auto auth = Auth();
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(!server.Start("0.0.0.0", 0, auth, &context, &error) &&
            error == "mcp_loopback_required",
        "mcp server refuses non-loopback bind");
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "mcp http server starts");
  Check(server.port() != 0, "mcp http bound port");
  const uint16_t first_port = server.port();

  auto spec = McpSpec(first_port, ListBody(1));
  spec.timeout_ms = 3000;
  auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(outcome.ok && outcome.status == 200, "mcp http tools/list status");
  Check(outcome.body.find("tools") != std::string::npos &&
            outcome.body.find("list_flows") != std::string::npos,
        "mcp http tools/list payload");

  auto unauthorized = spec;
  unauthorized.headers.clear();
  outcome = aquascope::tools::ExecuteHttp(unauthorized);
  Check(outcome.status == 401, "mcp http unauthorized status");
  Check(outcome.body.empty(), "mcp http unauthorized body empty");

  auto call = McpSpec(first_port, CallBody(2));
  outcome = aquascope::tools::ExecuteHttp(call);
  Check(outcome.ok && outcome.status == 200, "mcp http tools/call status");
  Check(outcome.body.find("records") != std::string::npos,
        "mcp http tools/call dispatches");
  Check(outcome.body.find("https://mcp.test/") != std::string::npos,
        "mcp http tools/call data");

  auto confirm = McpSpec(first_port, CallBody(3, "clear_session"));
  outcome = aquascope::tools::ExecuteHttp(confirm);
  Check(outcome.status == 200 &&
            outcome.body.find("confirm_required") != std::string::npos,
        "mcp http destructive call still requires confirmation");

  // A JSON-RPC client escapes every separator in an absolute path, so a
  // Windows archive path arrives as `C:\\Users\\...`. If the parser rejected
  // the escapes it would drop the whole request as unparsable, which the client
  // can only see as an empty 200. Drive the real path through the wire format.
  {
    aquascope::capture::HistoryEntry archive;
    Check(history.Materialize(
              "1710000000001.txt",
              {R"({"_id":"h1","request":{"method":"GET","url":"https://mcp.test/archived",)"
               R"("httpVersion":"HTTP/1.1","headers":[]},)"
               R"("response":{"status":200,"statusText":"OK","httpVersion":"HTTP/1.1",)"
               R"("headers":[],"content":{"size":0,"mimeType":"text/plain","text":""}}})"},
              1710000000001LL, &archive, &error),
          "mcp http history fixture written");
    aquascope::capture::HistoryIndex history_index;
    history.LoadIndex(&history_index, &error);
    history_index.entries.push_back(archive);
    history.CommitIndex(&history_index, &error);

    aquascope::json::Value arguments = aquascope::json::Value::Object();
    arguments.Set("historyId", aquascope::json::Value::String(archive.path));
    arguments.Set("recordIndex", aquascope::json::Value::Integer(0));
    const std::string escaped = aquascope::json::Serialize(arguments);
    Check(escaped.find("\\\\") != std::string::npos,
          "mcp http escaped archive path carries separators as JSON escapes");
    outcome = aquascope::tools::ExecuteHttp(
        McpSpec(first_port, CallBody(9, "get_flow_detail", escaped)));
    Check(outcome.status == 200 &&
              outcome.body.find("https://mcp.test/archived") !=
                  std::string::npos,
          "mcp http parses escaped separators in tool arguments");
  }
  auto confirmed =
      McpSpec(first_port, CallBody(4, "clear_session", "{\"confirm\":true}"));
  outcome = aquascope::tools::ExecuteHttp(confirmed);
  Check(outcome.status == 200 &&
            outcome.body.find("confirm_required") == std::string::npos &&
            outcome.body.find("clear_unavailable") != std::string::npos,
        "mcp http explicit confirmation reaches unchanged tool validation");

  server.Stop();
  Check(!server.running(), "mcp http stopped");
  auto stopped = spec;
  stopped.timeout_ms = 300;
  outcome = aquascope::tools::ExecuteHttp(stopped);
  Check(!outcome.ok, "mcp http stopped rejects connections");

  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "mcp http restarts");
  const uint16_t second_port = server.port();
  Check(second_port != 0 && second_port != first_port,
        "mcp http rebinds new port");
  Check(server.Reconfigure("127.0.0.1", 0, &error),
        "mcp http reconfigures");
  Check(server.port() != second_port, "mcp http reconfigure port changes");
  outcome = aquascope::tools::ExecuteHttp(
      McpSpec(server.port(), ListBody(4)));
  Check(outcome.status == 200, "mcp http reconfigured serves");
  server.Stop();
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

bool Selected(int argc, char** argv, const char* name) {
  return argc < 2 || std::string(argv[1]) == name;
}

}  // namespace

int main(int argc, char** argv) {
#ifdef _WIN32
  WSADATA data;
  if (WSAStartup(MAKEWORD(2, 2), &data) != 0) {
    std::fprintf(stderr, "WSAStartup failed\n");
    return 1;
  }
#endif
  if (Selected(argc, argv, "latency")) TestTwoClientLatency();
  if (Selected(argc, argv, "concurrent")) TestConcurrentCompletion();
  if (Selected(argc, argv, "limit")) TestConnectionLimit();
  if (Selected(argc, argv, "exception")) TestExceptionIsolation();
  if (Selected(argc, argv, "stop")) TestStopReclaims();
  if (Selected(argc, argv, "server")) TestServer();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d mcp http check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("MCP HTTP checks passed\n");
  return 0;
}
