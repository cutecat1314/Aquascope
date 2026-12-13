#include "dispatcher.h"
#include "surface.h"
#include "app_services.h"
#include "favorites.h"
#include "rules.h"

#include <chrono>
#include <cstdio>
#include <filesystem>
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
constexpr RawSocket kInvalid = INVALID_SOCKET;
void CloseRaw(RawSocket socket) { closesocket(socket); }
#else
using RawSocket = int;
constexpr RawSocket kInvalid = -1;
void CloseRaw(RawSocket socket) { ::close(socket); }
#endif

std::string TempRoot() {
  const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope_mcp_tools_" + std::to_string(stamp)))
          .string();
  std::filesystem::create_directories(root);
  return root;
}

void TestDispatch() {
  const std::string root = TempRoot();
  aquascope::capture::BodyStore store(root + "/bodies", 1024 * 1024);
  uint64_t request_body = 0;
  uint64_t response_body = 0;
  store.Create(1, 1, 0, &request_body);
  store.Append(request_body, reinterpret_cast<const uint8_t*>("request"), 7, true);
  store.Create(1, 2, 0, &response_body);
  store.Append(response_body, reinterpret_cast<const uint8_t*>("response"), 8, true);
  store.Flush(response_body);

  aquascope::query::CaptureIndex index(&store);
  aquascope::query::RecordSummary first;
  first.record_id = 1;
  first.request_body_id = request_body;
  first.response_body_id = response_body;
  first.method = "GET";
  first.url = "https://one.test/?token=url-secret";
  first.status = 200;
  first.protocol = "HTTP/2";
  first.reason = "OK";
  first.request_headers = {{":method", "GET"},
                           {"X-Test", "request-value"},
                           {"X-Quoted", "a'b"},
                           {"Content-Length", "7"},
                           {"Authorization", "Bearer header-secret"},
                           {"Accept-Encoding", "gzip, br"}};
  first.response_headers = {{"Content-Type", "text/plain"},
                            {"Set-Cookie", "session=response-secret"}};
  index.Add(first);
  index.UpdateDetails(1, "OK", first.request_headers, first.response_headers);
  aquascope::query::RecordSummary second;
  second.record_id = 2;
  second.method = "POST";
  second.url = "https://two.test/";
  second.status = 404;
  index.Add(second);
  index.AppendFrame(1, "frame-a");
  index.AppendFrame(1, "frame-b");

  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  aquascope::capture::HistoryEntry entry;
  std::string error;
  history.Materialize("1710000000000.txt", {"{\"_id\":\"h1\"}"}, 1710000000000LL,
                      &entry, &error);
  aquascope::capture::HistoryIndex history_index;
  history.LoadIndex(&history_index, &error);
  history_index.entries.push_back(entry);
  history.CommitIndex(&history_index, &error);

  aquascope::tools::ReplayManager replay;
  aquascope::mcp::McpContext context;
  aquascope::mcp::RuleService rules;
  aquascope::capture::FavoriteStore favorites;
  aquascope::runtime::AppServicePorts ports;
  aquascope::runtime::AppServices app(&store, &index, &history, &favorites,
                                     &replay, ports);
  context.index = &index;
  context.bodies = &store;
  context.history = &history;
  context.replay = &replay;
  context.rules = &rules;
  context.favorites = &favorites;
  context.app = &app;
  context.proxy_status = [] { return std::string("{\"running\":true}"); };

  auto result = aquascope::mcp::DispatchTool("list_flows", "{}", context);
  Check(result.ok && result.implemented, "mcp list_flows ok");
  Check(result.result_json.find("\"total\":2") != std::string::npos,
        "mcp list_flows total");
  Check(result.result_json.find("https://one.test/") != std::string::npos,
        "mcp list_flows record");
  Check(result.result_json.find("\"matchedTotal\":2") != std::string::npos &&
            result.result_json.find("\"nextOffset\":2") != std::string::npos,
        "mcp list_flows keeps total and pagination metadata compatible");

  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"offset":1,"limit":1})", context);
  Check(result.ok && result.result_json.find("https://one.test/") !=
                         std::string::npos &&
            result.result_json.find("two.test") == std::string::npos,
        "mcp list_flows offset and limit preserve newest-first order");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"offset":99,"limit":1})", context);
  Check(!result.ok && result.error == "invalid_offset",
        "mcp list_flows offset beyond index rejected");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"limit":0})", context);
  Check(!result.ok && result.error == "invalid_limit",
        "mcp list_flows zero limit rejected");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"limit":201})", context);
  Check(!result.ok && result.error == "invalid_limit",
        "mcp list_flows limit upper bound");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"method":"POST"})", context);
  Check(result.ok && result.result_json.find("\"matchedTotal\":1") !=
                         std::string::npos &&
            result.result_json.find("two.test") != std::string::npos &&
            result.result_json.find("\"windowScoped\":true") !=
                std::string::npos &&
            result.result_json.find("\"windowLimited\":false") !=
                std::string::npos,
        "mcp list_flows method filter reports scope without false truncation");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"status":200})", context);
  Check(result.ok && result.result_json.find("\"matchedTotal\":1") !=
                         std::string::npos &&
            result.result_json.find("one.test") != std::string::npos,
        "mcp list_flows exact status filter");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"method":"DELETE"})", context);
  Check(result.ok && result.result_json.find("\"matchedTotal\":0") !=
                         std::string::npos,
        "mcp list_flows filter miss returns empty page");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"method":"DELETE","offset":1})", context);
  Check(!result.ok && result.error == "invalid_offset",
        "mcp list_flows filtered offset beyond match set rejected");
  result = aquascope::mcp::DispatchTool(
      "list_flows", R"({"host":"one.test"})", context);
  Check(!result.ok && result.error == "host_filter_not_indexed",
        "mcp list_flows rejects host filter missing from the index");

  result = aquascope::mcp::DispatchTool(
      "search_flows", "{\"query\":\"two\",\"limit\":10}", context);
  Check(result.ok && result.result_json.find("\"total\":1") != std::string::npos,
        "mcp search_flows filters");
  result = aquascope::mcp::DispatchTool(
      "search_flows", R"({"query":"POST","limit":10})", context);
  Check(result.ok && result.result_json.find("\"total\":1") !=
                         std::string::npos &&
            result.result_json.find("two.test") != std::string::npos,
        "mcp search_flows matches method as well as URL");

  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", "{\"recordId\":1}", context);
  Check(result.ok && result.result_json.find("https://one.test/") !=
                         std::string::npos,
        "mcp get_flow_detail");
  Check(result.ok && result.result_json.find("\"protocol\":\"HTTP/2\"") !=
                         std::string::npos &&
            result.result_json.find("\"reason\":\"OK\"") !=
                std::string::npos &&
            result.result_json.find("\"requestHeaders\":[]") !=
                std::string::npos &&
            result.result_json.find("\"responseHeaders\":[]") !=
                std::string::npos &&
            result.result_json.find("\"headersRedacted\":true") !=
                std::string::npos,
        "mcp detail redacts all header arrays while protection is enabled");

  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      "{\"recordId\":1,\"direction\":\"response\",\"offset\":0,\"length\":8}",
      context);
  Check(!result.ok && result.error == "raw_content_redacted",
        "mcp raw body denied while content protection is enabled");
  result = aquascope::mcp::DispatchTool(
      "get_flow_messages", "{\"recordId\":1,\"start\":0,\"count\":10}", context);
  Check(!result.ok && result.error == "raw_content_redacted",
        "mcp raw stream frames denied while content protection is enabled");
  result = aquascope::mcp::DispatchTool("export_flow_curl", R"({"id":1})",
                                       context);
  Check(result.ok && result.result_json.find("header-secret") ==
                         std::string::npos &&
            result.result_json.find("request") == std::string::npos &&
            result.result_json.find("\"bodyStatus\":\"redacted\"") !=
                std::string::npos &&
            result.result_json.find("\"headersIncluded\":false") !=
                std::string::npos,
        "mcp curl export omits raw headers and body while redaction is enabled");
  Check(result.ok && result.result_json.find("url-secret") ==
                         std::string::npos &&
            result.result_json.find("%2A%2A%2A") == std::string::npos,
        "mcp redacted curl export scrubs URL query secret without corrupting JSON");
  context.redact_content = false;
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"recordId":1})", context);
  Check(result.ok && result.result_json.find("\"headersRedacted\":false") !=
                         std::string::npos &&
            result.result_json.find("\"name\":\"X-Test\"") !=
                std::string::npos &&
            result.result_json.find("\"value\":\"request-value\"") !=
                std::string::npos &&
            result.result_json.find("\"name\":\"Content-Type\"") !=
                std::string::npos &&
            result.result_json.find("\":method\"") == std::string::npos,
        "mcp detail exposes ordinary headers and omits HTTP/2 pseudo headers");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      "{\"recordId\":1,\"direction\":\"response\",\"offset\":0,\"length\":8}",
      context);
  Check(result.ok && result.result_json.find("cmVzcG9uc2U=") !=
                         std::string::npos,
        "mcp get_flow_body base64");
  if (!result.ok || result.result_json.find("cmVzcG9uc2U=") ==
                        std::string::npos) {
    std::fprintf(stderr, "get_flow_body actual: %s error=%s\n",
                 result.result_json.c_str(), result.error.c_str());
  }

  result=aquascope::mcp::DispatchTool("get_flow_body",R"({"recordId":1})",context);
  Check(result.ok&&result.result_json.find("cmVzcG9uc2U=")!=std::string::npos,"default MCP body page clips to the short body length");
  result=aquascope::mcp::DispatchTool("get_flow_body",R"({"recordId":1,"offset":-1})",context);
  Check(!result.ok&&result.error=="invalid_offset","negative MCP body offset rejected");
  result=aquascope::mcp::DispatchTool("get_flow_body",R"({"recordId":1,"length":65537})",context);
  Check(!result.ok&&result.error=="invalid_length","MCP body page allocation stays bounded");
  result = aquascope::mcp::DispatchTool(
      "get_flow_messages", "{\"recordId\":1,\"start\":0,\"count\":10}", context);
  Check(result.ok && result.result_json.find("frame-a") != std::string::npos,
        "mcp get_flow_messages");

  result = aquascope::mcp::DispatchTool(
      "list_histories", "{\"offset\":0,\"limit\":10}", context);
  Check(result.ok && result.result_json.find("1710000000000.txt") !=
                         std::string::npos,
        "mcp list_histories");

  result = aquascope::mcp::DispatchTool("get_proxy_status", "{}", context);
  Check(result.ok && result.result_json.find("running") != std::string::npos,
        "mcp get_proxy_status");

  result = aquascope::mcp::DispatchTool("get_script_template", "{}", context);
  Check(result.ok && result.result_json.find("onRequest") != std::string::npos,
        "mcp script template");

  result = aquascope::mcp::DispatchTool(
      "create_block", "{\"url\":\"https://block.test/*\"}", context);
  Check(result.ok && result.result_json.find("\"created\":true") !=
                         std::string::npos,
        "mcp create_block");
  result = aquascope::mcp::DispatchTool("list_rules", "{}", context);
  Check(result.ok && result.result_json.find("https://block.test/*") !=
                         std::string::npos,
        "mcp list_rules contains block");
  result = aquascope::mcp::DispatchTool(
      "update_block", "{\"index\":0,\"type\":\"blockResponse\"}", context);
  Check(result.ok && result.result_json.find("\"updated\":true") !=
                         std::string::npos,
        "mcp update_block");
  result = aquascope::mcp::DispatchTool("remove_block", "{\"index\":0}", context);
  Check(result.ok, "mcp remove_block");

  result = aquascope::mcp::DispatchTool(
      "create_breakpoint", "{\"url\":\"https://bp.test/*\"}", context);
  Check(result.ok, "mcp create_breakpoint");
  result = aquascope::mcp::DispatchTool(
      "update_breakpoint", "{\"index\":0,\"name\":\"bp\"}", context);
  Check(result.ok, "mcp update_breakpoint");
  result = aquascope::mcp::DispatchTool(
      "remove_breakpoint", "{\"index\":0}", context);
  Check(result.ok, "mcp remove_breakpoint");

  result = aquascope::mcp::DispatchTool(
      "create_map_local",
      "{\"url\":\"https://map.test/*\",\"status_code\":202,\"body\":\"x\"}",
      context);
  Check(result.ok, "mcp create_map_local");
  result = aquascope::mcp::DispatchTool(
      "update_map_local", "{\"index\":0,\"body\":\"y\"}", context);
  Check(result.ok, "mcp update_map_local");
  result = aquascope::mcp::DispatchTool("remove_map_rule", "{\"index\":0}",
                                       context);
  Check(result.ok, "mcp remove_map_rule");

  result = aquascope::mcp::DispatchTool(
      "create_redirect",
      "{\"url\":\"https://old.test/*\",\"target_url\":\"https://new.test/*\"}",
      context);
  Check(result.ok && result.result_json.find("https://new.test/*") !=
                         std::string::npos,
        "mcp create_redirect");
  result = aquascope::mcp::DispatchTool(
      "get_rewrite_detail", "{\"index\":0}", context);
  Check(result.ok && result.result_json.find("https://new.test/*") !=
                         std::string::npos,
        "mcp get_rewrite_detail");
  result = aquascope::mcp::DispatchTool(
      "update_redirect", "{\"index\":0,\"target_url\":\"https://newer.test/*\"}",
      context);
  Check(result.ok, "mcp update_redirect");
  result = aquascope::mcp::DispatchTool("remove_rewrite_rule", "{\"index\":0}",
                                       context);
  Check(result.ok, "mcp remove_rewrite_rule");

  result = aquascope::mcp::DispatchTool(
      "create_rewrite",
      "{\"url\":\"https://rw.test/*\",\"type\":\"requestUpdate\","
      "\"operations\":[{\"type\":\"addHeader\",\"key\":\"X-A\",\"value\":\"1\"}]}",
      context);
  Check(result.ok, "mcp create_rewrite");
  result = aquascope::mcp::DispatchTool(
      "update_rewrite", "{\"index\":0,\"name\":\"rw\"}", context);
  Check(result.ok, "mcp update_rewrite");
  result = aquascope::mcp::DispatchTool("remove_rewrite_rule", "{\"index\":0}",
                                       context);
  Check(result.ok, "mcp remove generic rewrite");

  result = aquascope::mcp::DispatchTool(
      "create_script",
      "{\"urls\":\"https://script.test/*\",\"script\":\"onRequest\"}", context);
  Check(result.ok, "mcp create_script");
  result = aquascope::mcp::DispatchTool(
      "get_script_detail", "{\"index\":0}", context);
  Check(result.ok && result.result_json.find("onRequest") != std::string::npos,
        "mcp get_script_detail");
  result = aquascope::mcp::DispatchTool(
      "update_script", "{\"index\":0,\"name\":\"s\"}", context);
  Check(result.ok, "mcp update_script");
  result = aquascope::mcp::DispatchTool(
      "update_script",
      "{\"index\":0,\"remote_url\":\"http://user:pass@script.test/s.js\"}",
      context);
  Check(!result.ok && result.error == "invalid_remote_url",
        "script remote_url rejects embedded credentials");
  result = aquascope::mcp::DispatchTool(
      "create_script",
      "{\"urls\":\"https://script.test/*\",\"remote_url\":\"file:///etc/passwd\"}",
      context);
  Check(!result.ok && result.error == "invalid_remote_url",
        "script remote_url rejects non-http schemes");
  result = aquascope::mcp::DispatchTool(
      "update_script",
      "{\"index\":0,\"remote_url\":\"https://scripts.test/s.js\"}", context);
  Check(result.ok, "script remote_url accepts credential-free https");
  result = aquascope::mcp::DispatchTool("remove_script", "{\"index\":0}",
                                       context);
  Check(result.ok, "mcp remove_script");

  result = aquascope::mcp::DispatchTool(
      "add_host", "{\"list\":\"blacklist\",\"pattern\":\"*.blocked.test\"}",
      context);
  Check(result.ok, "mcp add_host");
  result = aquascope::mcp::DispatchTool("remove_host",
                                       "{\"list\":\"blacklist\","
                                       "\"pattern\":\"*.blocked.test\"}",
                                       context);
  Check(result.ok, "mcp remove_host");
  result = aquascope::mcp::DispatchTool(
      "set_hosts_enabled", "{\"list\":\"blacklist\",\"enabled\":false}",
      context);
  Check(result.ok && result.result_json.find("\"enabled\":false") !=
                         std::string::npos,
        "mcp set_hosts_enabled");

  result = aquascope::mcp::DispatchTool("add_favorite", "{\"id\":\"1\"}",
                                       context);
  Check(result.ok && result.result_json.find("\"saved\":true") !=
                         std::string::npos,
        "mcp add_favorite");
  result = aquascope::mcp::DispatchTool("export_flow_curl", "{\"id\":1}",
                                       context);
  Check(result.ok && result.result_json.find("https://one.test/") !=
                         std::string::npos,
        "mcp export_flow_curl");
  Check(result.ok && result.result_json.find("X-Test: request-value") !=
                         std::string::npos &&
            result.result_json.find("--data-raw 'request'") !=
                std::string::npos &&
            result.result_json.find("Content-Length") == std::string::npos &&
            result.result_json.find("gzip, br") == std::string::npos &&
            result.result_json.find("gzip") != std::string::npos &&
            result.result_json.find("a'\\\\''b") != std::string::npos &&
            result.result_json.find(":method") == std::string::npos &&
            result.result_json.find("\"bodyStatus\":\"included\"") !=
                std::string::npos &&
            result.result_json.find("\"headersIncluded\":true") !=
                std::string::npos,
        "mcp export_flow_curl includes headers and body with curl filtering");
  result = aquascope::mcp::DispatchTool(
      "generate_code", "{\"id\":1,\"language\":\"fetch\"}", context);
  Check(result.ok && result.result_json.find("fetch(") != std::string::npos,
        "mcp generate_code fetch");
  Check(result.ok && result.result_json.find("\\\"X-Test\\\"") !=
                         std::string::npos &&
            result.result_json.find("\\\"body\\\":\\\"request\\\"") !=
                std::string::npos &&
            result.result_json.find("Content-Length") == std::string::npos &&
            result.result_json.find("br") == std::string::npos,
        "mcp generate_code fetch includes headers/body and curl-safe filters");
  result = aquascope::mcp::DispatchTool(
      "generate_code", R"({"id":1,"language":"python"})", context);
  Check(result.ok && result.result_json.find("requests.request") !=
                         std::string::npos &&
            result.result_json.find("headers=") != std::string::npos &&
            result.result_json.find("data=\\\"request\\\"") !=
                std::string::npos,
        "mcp generate_code python includes headers and body");
  result = aquascope::mcp::DispatchTool(
      "generate_code", R"({"id":1,"language":"ruby"})", context);
  Check(!result.ok && result.error == "invalid_language",
        "mcp generate_code rejects unsupported language before export");

  result = aquascope::mcp::DispatchTool("export_flow_curl", R"({"id":2})",
                                       context);
  Check(result.ok && result.result_json.find("\"bodyStatus\":\"absent\"") !=
                         std::string::npos,
        "mcp curl export absent request body is explicit");

  std::string large(65537, 'x');
  uint64_t large_body = 0;
  store.Create(2, 1, 0, &large_body);
  store.Append(large_body, reinterpret_cast<const uint8_t*>(large.data()),
               large.size(), true);
  aquascope::query::RecordSummary third;
  third.record_id = 3;
  third.request_body_id = large_body;
  third.method = "POST";
  third.url = "https://three.test/upload";
  third.status = 201;
  index.Add(third);
  result = aquascope::mcp::DispatchTool("export_flow_curl", R"({"id":3})",
                                       context);
  Check(result.ok && result.result_json.find("\"bodyStatus\":\"truncated\"") !=
                         std::string::npos &&
            result.result_json.find("\"bodyBytes\":65536") !=
                std::string::npos &&
            result.result_json.find("\"bodyTotalBytes\":65537") !=
                std::string::npos &&
            result.result_json.find("\"bodyTruncated\":true") !=
                std::string::npos,
        "mcp curl export bounds large bodies and reports truncation");
  uint64_t binary_body = 0;
  const std::string binary("\0\xfe\xff", 3);
  store.Create(4, 1, 0, &binary_body);
  store.Append(binary_body, reinterpret_cast<const uint8_t*>(binary.data()),
               binary.size(), true);
  aquascope::query::RecordSummary binary_record;
  binary_record.record_id = 4;
  binary_record.request_body_id = binary_body;
  binary_record.method = "POST";
  binary_record.url = "https://four.test/binary";
  binary_record.status = 200;
  index.Add(binary_record);
  result = aquascope::mcp::DispatchTool("export_flow_curl", R"({"id":4})",
                                       context);
  Check(result.ok && result.result_json.find("\"bodyStatus\":\"binary_body_omitted\"") !=
                         std::string::npos &&
            result.result_json.find("--data") == std::string::npos,
        "mcp curl export omits non-UTF8/NUL body instead of emitting invalid text");

  Check(index.Release(3) == aquascope::query::QueryStatus::kOk,
        "mcp released record fixture");
  result = aquascope::mcp::DispatchTool("export_flow_curl", R"({"id":3})",
                                       context);
  Check(!result.ok && result.error == "request_expired",
        "mcp curl export rejects released record");

  context.runtime_action = [](const std::string& name, const std::string&) {
    aquascope::mcp::McpCallResult runtime;
    runtime.ok = true;
    runtime.result_json = "{\"tool\":\"" + name + "\"}";
    return runtime;
  };
  result = aquascope::mcp::DispatchTool(
      "set_system_proxy", "{\"enabled\":true}", context);
  Check(result.ok && result.result_json.find("set_system_proxy") !=
                         std::string::npos,
        "mcp runtime action");
  context.runtime_action = nullptr;
  result = aquascope::mcp::DispatchTool(
      "get_certificate_status", "{}", context);
  Check(!result.ok && !result.implemented &&
            result.error.rfind("action_unavailable:", 0) == 0,
        "mcp runtime action unavailable is explicit");

  result = aquascope::mcp::DispatchTool("clear_session", "{\"confirm\":true}",
                                       context);
  Check(result.ok && index.Total() == 0, "mcp clear_session");

  for (const auto& tool : aquascope::mcp::Tools()) {
    const auto probe = aquascope::mcp::DispatchTool(tool.name, "{}", context);
    Check(probe.error.rfind("tool_not_implemented:", 0) != 0,
          "mcp tool has an implementation path");
  }
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

void TestNetworkTools() {
  const RawSocket listener = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in address{};
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  address.sin_port = 0;
  bind(listener, reinterpret_cast<sockaddr*>(&address), sizeof(address));
  listen(listener, 4);
  sockaddr_in bound{};
  int length = sizeof(bound);
  getsockname(listener, reinterpret_cast<sockaddr*>(&bound), &length);
  const int port = ntohs(bound.sin_port);
  std::thread server([&] {
    for (int request_index = 0; request_index < 1; ++request_index) {
      const RawSocket client = accept(listener, nullptr, nullptr);
      if (client == kInvalid) {
        return;
      }
      std::string buffer;
      char chunk[4096];
      while (buffer.find("\r\n\r\n") == std::string::npos) {
        const int got = recv(client, chunk, sizeof(chunk), 0);
        if (got <= 0) {
          break;
        }
        buffer.append(chunk, static_cast<std::size_t>(got));
      }
      const std::string response =
          "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok";
      std::size_t sent = 0;
      while (sent < response.size()) {
        const int written = send(client, response.data() + sent,
                                 static_cast<int>(response.size() - sent), 0);
        if (written <= 0) {
          break;
        }
        sent += static_cast<std::size_t>(written);
      }
      CloseRaw(client);
    }
  });

  aquascope::mcp::McpContext context;
  // An MCP client is untrusted: send_request must not reach loopback, so the
  // loopback server below is only contacted by the replay path.
  const auto sent = aquascope::mcp::DispatchTool(
      "send_request",
      "{\"method\":\"GET\",\"url\":\"http://127.0.0.1:" + std::to_string(port) +
          "/one\"}",
      context);
  Check(!sent.ok && sent.error == "blocked_address",
        "mcp send_request refuses loopback");

  aquascope::tools::ReplayManager replay;
  aquascope::tools::HttpSpec spec;
  spec.method = "GET";
  spec.url = "http://127.0.0.1:" + std::to_string(port) + "/two";
  spec.timeout_ms = 2000;
  const uint64_t replay_id = replay.Add("two", spec);
  context.replay = &replay;
  const auto replayed = aquascope::mcp::DispatchTool(
      "replay_flow", "{\"replayId\":" + std::to_string(replay_id) + "}",
      context);
  server.join();
  CloseRaw(listener);
  Check(replayed.ok && replayed.result_json.find("\"status\":200") !=
                           std::string::npos,
        "mcp replay_flow");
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
  TestDispatch();
  TestNetworkTools();
#ifdef _WIN32
  WSACleanup();
#endif
  if (g_failures != 0) {
    std::fprintf(stderr, "%d mcp tool check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("MCP tool checks passed\n");
  return 0;
}