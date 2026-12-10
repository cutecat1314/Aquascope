#include "http_server.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <string>

#ifdef _WIN32
#include <winsock2.h>
#endif

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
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

  aquascope::mcp::AuthConfig auth;
  auth.token = "0123456789abcdef0123456789abcdef01234567";
  aquascope::mcp::McpHttpServer server;
  std::string error;
  Check(!server.Start("0.0.0.0", 0, auth, &context, &error) &&
            error == "mcp_loopback_required",
        "mcp server refuses non-loopback bind");
  Check(server.Start("127.0.0.1", 0, auth, &context, &error),
        "mcp http server starts");
  Check(server.port() != 0, "mcp http bound port");
  const uint16_t first_port = server.port();

  aquascope::tools::HttpSpec spec;
  spec.method = "POST";
  spec.url = "http://127.0.0.1:" + std::to_string(first_port) + "/mcp";
  spec.timeout_ms = 3000;
  spec.scope = aquascope::tools::OutboundScope::kLocalNetwork;
  spec.headers.push_back({"Authorization", "Bearer " + auth.token});
  spec.body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}";
  auto outcome = aquascope::tools::ExecuteHttp(spec);
  Check(outcome.ok && outcome.status == 200, "mcp http tools/list status");
  Check(outcome.body.find("tools") != std::string::npos &&
            outcome.body.find("list_flows") != std::string::npos,
        "mcp http tools/list payload");

  aquascope::tools::HttpSpec unauthorized = spec;
  unauthorized.headers.clear();
  outcome = aquascope::tools::ExecuteHttp(unauthorized);
  Check(outcome.status == 401, "mcp http unauthorized status");
  Check(outcome.body.empty(), "mcp http unauthorized body empty");

  aquascope::tools::HttpSpec call = spec;
  call.body =
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":"
      "{\"name\":\"list_flows\",\"arguments\":{}}}";
  outcome = aquascope::tools::ExecuteHttp(call);
  Check(outcome.ok && outcome.status == 200, "mcp http tools/call status");
  Check(outcome.body.find("records") != std::string::npos,
        "mcp http tools/call dispatches");
  Check(outcome.body.find("https://mcp.test/") != std::string::npos,
        "mcp http tools/call data");

  server.Stop();
  Check(!server.running(), "mcp http stopped");
  aquascope::tools::HttpSpec stopped = spec;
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
  aquascope::tools::HttpSpec reconfigured = spec;
  reconfigured.url = "http://127.0.0.1:" + std::to_string(server.port()) + "/mcp";
  outcome = aquascope::tools::ExecuteHttp(reconfigured);
  Check(outcome.status == 200, "mcp http reconfigured serves");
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
  TestServer();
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