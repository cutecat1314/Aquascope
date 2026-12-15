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

// Embeds a filesystem path in a JSON string literal. Windows paths contain
// backslashes, and an unescaped `\b`/`\t` is a valid JSON escape, so building a
// request by concatenation silently corrupts the identifier on Windows.
std::string JsonQuote(const std::string& text) {
  std::string out = "\"";
  for (const char ch : text) {
    switch (ch) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default: out.push_back(ch); break;
    }
  }
  out.push_back('"');
  return out;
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
      "get_flow_messages", R"({"recordId":1,"start":99,"count":10})", context);
  Check(!result.ok && result.error == "frames_not_found",
        "mcp existing record with an invalid frame offset keeps frames_not_found");

  result = aquascope::mcp::DispatchTool(
      "list_histories", "{\"offset\":0,\"limit\":10}", context);
  Check(result.ok && result.result_json.find("1710000000000.txt") !=
                         std::string::npos,
        "mcp list_histories");
  result = aquascope::mcp::DispatchTool(
      "list_histories", R"({"offset":0,"limit":0})", context);
  Check(result.ok && result.result_json.find("\"items\":[]") !=
                         std::string::npos,
        "mcp list_histories preserves an explicit empty page");
  for (const auto* arguments : {R"({"offset":-1})", R"({"offset":"0"})",
                                R"({"offset":1.5})",
                                R"({"offset":4294967296})"}) {
    result = aquascope::mcp::DispatchTool("list_histories", arguments, context);
    Check(!result.ok && result.error == "invalid_offset",
          "mcp list_histories rejects invalid offsets before uint32 conversion");
  }
  for (const auto* arguments : {R"({"limit":-1})", R"({"limit":"10"})",
                                R"({"limit":1.5})", R"({"limit":201})",
                                R"({"limit":4294967296})"}) {
    result = aquascope::mcp::DispatchTool("list_histories", arguments, context);
    Check(!result.ok && result.error == "invalid_limit",
          "mcp list_histories rejects invalid or unbounded limits");
  }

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

  // Strict rule arguments reject malformed values before mutating state.
  const std::vector<std::pair<std::string, std::string>> invalid_rules = {
      {"create_block", R"({"url":123})"},
      {"create_block", R"({"url":"https://x.test/*","type":"deny"})"},
      {"create_breakpoint", R"({"url":"https://x.test/*","enabled":"true"})"},
      {"create_map_local", R"({"url":"https://x.test/*","status_code":99})"},
      {"create_map_local", R"({"url":"https://x.test/*","status_code":600})"},
      {"create_map_local", R"({"url":"https://x.test/*","status_code":1.5})"},
      {"create_map_local", R"({"url":"https://x.test/*","headers":{"X":1}})"},
      {"create_rewrite", R"({"url":"https://x.test/*","operations":{}})"},
      {"create_rewrite", R"({"url":"https://x.test/*","type":"unknown"})"},
      {"create_redirect", R"({"url":"https://x.test/*"})"},
      {"create_redirect", R"({"url":"https://x.test/*","target_url":""})"},
      {"create_redirect", R"({"url":"https://x.test/*","target_url":1})"},
      {"create_script", R"({"urls":[],"script":"x"})"},
      {"create_script", R"({"urls":[1],"script":"x"})"},
      {"update_block", R"({"index":"0","enabled":false})"},
      {"update_block", R"({"index":0,"enabled":"false"})"},
      {"get_rewrite_detail", R"({"index":1.5})"},
      {"add_host", R"({"list":"invalid","pattern":"x"})"},
      {"add_host", R"({"list":1,"pattern":"x"})"},
      {"set_hosts_enabled", R"({"enabled":"false"})"},
  };
  for (const auto& entry : invalid_rules) {
    result = aquascope::mcp::DispatchTool(entry.first, entry.second, context);
    Check(!result.ok && result.error == "invalid_argument",
          "mcp strict rule argument rejection");
  }

  result = aquascope::mcp::DispatchTool("create_block",
      R"({"url":"https://keep.test/*","enabled":true})", context);
  Check(result.ok, "strict fixture block created");
  result = aquascope::mcp::DispatchTool("update_block",
      R"({"index":0,"enabled":"false","url":"https://changed.test/*"})", context);
  Check(!result.ok && result.error == "invalid_argument",
        "invalid update is rejected before any field is merged");
  result = aquascope::mcp::DispatchTool("list_rules", "{}", context);
  Check(result.ok && result.result_json.find("https://keep.test/*") !=
                         std::string::npos &&
              result.result_json.find("https://changed.test/*") ==
                         std::string::npos,
        "rejected update leaves the original rule untouched");
  result = aquascope::mcp::DispatchTool("remove_block", "{\"index\":-1}",
                                       context);
  Check(!result.ok && result.error == "invalid_index",
        "negative integer index keeps invalid_index semantics");
  result = aquascope::mcp::DispatchTool("remove_block", "{\"index\":0}",
                                       context);
  Check(result.ok, "strict fixture block removed");

  result = aquascope::mcp::DispatchTool("create_breakpoint",
      R"({"url":"https://alias.test/*","interceptRequest":false,"interceptResponse":true})",
      context);
  Check(result.ok, "camelCase breakpoint aliases accepted");
  result = aquascope::mcp::DispatchTool("update_breakpoint",
      R"({"index":0,"intercept_request":true,"interceptRequest":false})", context);
  Check(!result.ok && result.error == "invalid_argument",
        "conflicting breakpoint aliases rejected");
  result = aquascope::mcp::DispatchTool("remove_breakpoint",
                                       "{\"index\":0}", context);
  Check(result.ok, "alias breakpoint removed");

  result = aquascope::mcp::DispatchTool("create_script",
      R"({"urls":"https://alias-script.test/*","remoteUrl":"https://cdn.test/s.js"})",
      context);
  Check(result.ok, "camelCase remoteUrl accepted");
  result = aquascope::mcp::DispatchTool("get_script_detail",
                                       "{\"index\":0}", context);
  Check(result.ok && result.result_json.find("https://cdn.test/s.js") !=
                         std::string::npos,
        "remoteUrl alias is persisted and returned");
  result = aquascope::mcp::DispatchTool("update_script",
      R"({"index":0,"remote_url":"https://a.test/s.js","remoteUrl":"https://b.test/s.js"})",
      context);
  Check(!result.ok && result.error == "invalid_argument",
        "conflicting remote URL aliases rejected");
  result = aquascope::mcp::DispatchTool("remove_script", "{\"index\":0}",
                                       context);
  Check(result.ok, "alias script removed");

  result = aquascope::mcp::DispatchTool("create_map_local",
      R"({"url":"https://status.test/*","status_code":204,"headers":{"X-A":"b"}})",
      context);
  Check(result.ok, "valid map status and string headers accepted");
  result = aquascope::mcp::DispatchTool("remove_map_rule", "{\"index\":0}",
                                       context);
  Check(result.ok, "valid map removed");

  result = aquascope::mcp::DispatchTool("create_rewrite",
      R"({"url":"https://ops.test/*","type":"requestUpdate","operations":[{"type":"addHeader","key":"X-A","value":"1"}]})",
      context);
  Check(result.ok, "valid rewrite operations accepted");
  result = aquascope::mcp::DispatchTool("update_rewrite",
      R"({"index":0,"operations":[{"type":"removeHeader","key":"X-A"}]})",
      context);
  Check(result.ok, "update_rewrite replaces operations after validation");
  result = aquascope::mcp::DispatchTool("get_rewrite_detail",
                                       "{\"index\":0}", context);
  Check(result.ok && result.result_json.find("removeHeader") !=
                         std::string::npos,
        "updated rewrite operations are visible");
  result = aquascope::mcp::DispatchTool("remove_rewrite_rule",
                                       "{\"index\":0}", context);
  Check(result.ok, "strict fixture rewrite removed");
  result = aquascope::mcp::DispatchTool("create_redirect",
      R"({"url":"https://redirect.test/*","target_url":"https://target.test/"})",
      context);
  Check(result.ok, "valid redirect target accepted");
  result = aquascope::mcp::DispatchTool("remove_rewrite_rule",
                                       "{\"index\":0}", context);
  Check(result.ok, "valid redirect removed");

  result = aquascope::mcp::DispatchTool("create_block", "{\"url\":", context);
  Check(!result.ok && result.error == "invalid_arguments",
        "malformed create JSON is rejected before default arguments execute");
  result = aquascope::mcp::DispatchTool("list_rules", "{}", context);
  Check(result.ok && result.result_json.find("\"blocks\"") !=
                         std::string::npos,
        "malformed create cannot add a default block");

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

  // Record-id contract: canonical `recordId` and historical `id` are aliases
  // on every live-flow tool; wrong JSON types must not fall back to id 0.
  result = aquascope::mcp::DispatchTool(
      "export_flow_curl", R"({"recordId":1})", context);
  Check(result.ok, "mcp curl export accepts the recordId alias");
  result = aquascope::mcp::DispatchTool(
      "generate_code", R"({"recordId":1,"language":"fetch"})", context);
  Check(result.ok && result.result_json.find("fetch(") != std::string::npos,
        "mcp generate_code accepts the recordId alias");
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"id":1})", context);
  Check(result.ok && result.result_json.find("https://one.test/") !=
                         std::string::npos,
        "mcp detail accepts the historical id alias");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body", R"({"id":1})", context);
  Check(result.ok, "mcp body accepts the historical id alias");
  result = aquascope::mcp::DispatchTool(
      "get_flow_messages", R"({"id":1,"count":10})", context);
  Check(result.ok && result.result_json.find("frame-a") != std::string::npos,
        "mcp messages accept the historical id alias");

  const std::vector<std::pair<std::string, std::string>> invalid_id_args = {
      {"export_flow_curl", R"({"recordId":"1"})"},
      {"export_flow_curl", R"({"id":true})"},
      {"generate_code", R"({"id":null})"},
      {"get_flow_detail", R"({"recordId":-1})"},
      {"get_flow_detail", R"({"recordId":1.5})"},
      {"get_flow_body", R"({"recordId":0})"},
      {"get_flow_messages", R"({})"},
      {"get_flow_detail", R"({})"},
      {"get_flow_body", R"({})"},
      {"export_flow_curl", R"({})"},
      {"generate_code", R"({})"},
      {"get_flow_detail", R"({"recordId":"1"})"},
      {"get_flow_body", R"({"id":false})"},
      {"get_flow_messages", R"({"recordId":[]})"},
      {"export_flow_curl", R"({"recordId":1e0})"},
      {"generate_code", R"({"id":1.0})"},
      {"export_flow_curl", R"({"recordId":null})"},
      {"generate_code", R"({"recordId":-9223372036854775809})"},
      {"get_flow_messages", R"({"recordId":9223372036854775808})"},
      {"generate_code", R"({"recordId":1,"id":2})"},
      {"get_flow_detail", R"({"recordId":1,"id":"1"})"},
      {"get_flow_body", R"({"recordId":9223372036854775808})"},
  };
  for (const auto& entry : invalid_id_args) {
    result = aquascope::mcp::DispatchTool(entry.first, entry.second, context);
    Check(!result.ok && result.error == "invalid_record_id",
          ("mcp invalid record id rejected: " + entry.first + " " +
           entry.second)
              .c_str());
  }
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"recordId":999})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp valid but unknown detail id keeps record_not_found");
  result = aquascope::mcp::DispatchTool(
      "export_flow_curl", R"({"recordId":999})", context);
  Check(!result.ok && result.error == "request_expired",
        "mcp valid but unknown export id keeps request_expired");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body", R"({"recordId":999})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp valid but unknown body id reports record_not_found");
  result = aquascope::mcp::DispatchTool(
      "get_flow_messages", R"({"recordId":999})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp valid but unknown message id reports record_not_found");
  result = aquascope::mcp::DispatchTool(
      "add_favorite", R"({"id":"9223372036854775808"})", context);
  Check(!result.ok && result.error == "invalid_record_id",
        "mcp add_favorite rejects overflowing string ids without wrapping");
  result = aquascope::mcp::DispatchTool("add_favorite", R"({"id":1})", context);
  Check(result.ok, "mcp add_favorite accepts the same numeric id as its schema");
  for (const auto* arguments : {R"({"id":"abc"})", R"({"id":0})",
                                R"({"id":-1})", R"({"id":1.5})",
                                R"({"id":true})", R"({})"}) {
    result = aquascope::mcp::DispatchTool("add_favorite", arguments, context);
    Check(!result.ok && result.error == "invalid_record_id",
          "mcp add_favorite rejects malformed ids explicitly");
  }
  result = aquascope::mcp::DispatchTool("add_favorite", R"({"id":"999"})",
                                       context);
  Check(!result.ok && result.error == "request_expired",
        "mcp add_favorite keeps request_expired for a valid missing record");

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
  result = aquascope::mcp::DispatchTool(
      "get_flow_body", R"({"recordId":3,"direction":"request"})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp body read rejects released record before body lookup");
  result = aquascope::mcp::DispatchTool(
      "get_flow_messages", R"({"recordId":3})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp message read rejects released record before frame paging");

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

// Archived flows are reachable through the same three read tools by passing
// `historyId`, without adding any tool to the surface. These checks pin the
// contract: the archive is the only source, identifiers cannot escape the
// history directory, and a capability the archive does not have is reported as
// such instead of as an empty result.
void TestHistoryArchive() {
  const std::string root = TempRoot();
  aquascope::capture::HistoryCoordinator history(root, root + "/history");
  std::string error;
  const std::string first_line =
      R"({"_id":"h1","startedDateTime":"2024-03-09T16:00:00.000Z",)"
      R"("request":{"method":"GET","url":"https://archive.test/alpha?token=url-secret",)"
      R"("httpVersion":"HTTP/1.1","headers":[{"name":"Accept","value":"text/plain"},)"
      R"({"name":"Authorization","value":"Bearer archive-secret"}],)"
      R"("postData":{"text":"cGF5bG9hZA==","encoding":"base64"}},)"
      R"("response":{"status":201,"statusText":"Created","httpVersion":"HTTP/1.1",)"
      R"("headers":[{"name":"Content-Type","value":"text/plain"},)"
      R"({"name":"Set-Cookie","value":"session=archive-cookie"}],)"
      R"("content":{"size":11,"mimeType":"text/plain","text":"aGVsbG8td29ybGQ=","encoding":"base64"}}})";
  const std::string second_line =
      R"({"_id":"h2","startedDateTime":"2024-03-09T16:00:01.000Z",)"
      R"("request":{"method":"POST","url":"https://archive.test/beta",)"
      R"("httpVersion":"HTTP/1.1","headers":[]},)"
      R"("response":{"status":204,"statusText":"No Content","httpVersion":"HTTP/1.1",)"
      R"("headers":[],"content":{"size":0,"mimeType":"text/plain","text":""}}})";
  aquascope::capture::HistoryEntry entry;
  Check(history.Materialize("1710000000000.txt",
                            {first_line, second_line}, 1710000000000LL, &entry,
                            &error),
        "history archive fixture written");
  aquascope::capture::HistoryIndex history_index;
  history.LoadIndex(&history_index, &error);
  history_index.entries.push_back(entry);
  history.CommitIndex(&history_index, &error);

  aquascope::capture::BodyStore store(root + "/bodies", 1024 * 1024);
  aquascope::query::CaptureIndex index(&store);
  aquascope::tools::ReplayManager replay;
  aquascope::mcp::RuleService rules;
  aquascope::capture::FavoriteStore favorites;
  aquascope::runtime::AppServicePorts ports;
  aquascope::runtime::AppServices app(&store, &index, &history, &favorites,
                                     &replay, ports);
  aquascope::mcp::McpContext context;
  context.index = &index;
  context.bodies = &store;
  context.history = &history;
  context.replay = &replay;
  context.rules = &rules;
  context.favorites = &favorites;
  context.app = &app;
  context.redact_content = false;

  auto result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      R"({"historyId":"1710000000000","recordIndex":0})", context);
  Check(result.ok && result.result_json.find("\"source\":\"history\"") !=
                         std::string::npos &&
            result.result_json.find("\"historyId\":\"1710000000000\"") !=
                std::string::npos &&
            result.result_json.find("\"method\":\"GET\"") != std::string::npos &&
            result.result_json.find("\"status\":201") != std::string::npos &&
            result.result_json.find("\"reason\":\"Created\"") !=
                std::string::npos &&
            result.result_json.find("\"protocol\":\"HTTP/1.1\"") !=
                std::string::npos,
        "mcp detail reads an archived record by historyId");
  Check(result.ok && result.result_json.find("\"name\":\"Accept\"") !=
                         std::string::npos &&
            result.result_json.find("\"name\":\"Content-Type\"") !=
                std::string::npos &&
            result.result_json.find("\"headersRedacted\":false") !=
                std::string::npos &&
            result.result_json.find("\"framesAvailable\":false") !=
                std::string::npos,
        "mcp detail reports archived headers and states frames are absent");
  if (!result.ok) {
    std::fprintf(stderr, "history detail error=%s\n", result.error.c_str());
  }

  // The same archive must resolve through the full file name and through the
  // absolute path list_histories reports, not just the stem.
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      R"({"historyId":"1710000000000.txt","recordIndex":1})", context);
  Check(result.ok && result.result_json.find("\"method\":\"POST\"") !=
                         std::string::npos,
        "mcp detail accepts the archive file name as historyId");
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      "{\"historyId\":" + JsonQuote(entry.path) + ",\"recordIndex\":1}",
      context);
  Check(result.ok && result.result_json.find("\"status\":204") !=
                         std::string::npos,
        "mcp detail accepts the archive path as historyId");
  if (!result.ok) {
    std::fprintf(stderr, "history path detail error=%s path=%s\n",
                 result.error.c_str(), entry.path.c_str());
  }
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"recordIndex":1})", context);
  std::fprintf(stderr, "history recordIndex-only actual=%s err=%s\n",
               result.result_json.c_str(), result.error.c_str());

  result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      R"({"historyId":"1710000000000","recordIndex":9})", context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp detail reports an out-of-range archive record index");
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      R"({"historyId":"1710000000000","recordIndex":-1})", context);
  Check(!result.ok && result.error == "invalid_record_index",
        "mcp detail rejects a negative archive record index");
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"historyId":"missing","recordIndex":0})", context);
  Check(!result.ok && result.error == "history_not_found",
        "mcp detail does not fall back to the live index for an unknown archive");
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail", R"({"historyId":"","recordIndex":0})", context);
  Check(!result.ok && result.error == "invalid_history_id",
        "mcp detail rejects an empty historyId");

  // Path escape attempts must be refused by the identifier guard, never by a
  // filesystem probe that could read a neighbouring file.
  for (const char* escape :
       {"../1710000000000", "../../support", "C:/Windows/win.ini",
        "sub/1710000000000"}) {
    result = aquascope::mcp::DispatchTool(
        "get_flow_detail",
        std::string("{\"historyId\":\"") + escape + "\",\"recordIndex\":0}",
        context);
    Check(!result.ok && result.error.rfind("history_", 0) == 0,
          "mcp detail refuses a historyId that escapes the archive directory");
  }

  // The identifier guard above only sees ids that match a known entry. A
  // tampered or migrated index can also point an entry outside the history
  // directory, so pin the directory check itself instead of relying on a
  // filesystem probe to reject it.
  {
    aquascope::capture::HistoryIndex tampered;
    history.LoadIndex(&tampered, &error);
    tampered.entries[0].name = "outside";
    tampered.entries[0].path =
        (std::filesystem::path(root) / "outside.txt").string();
    history.CommitIndex(&tampered, &error);
    result = aquascope::mcp::DispatchTool(
        "get_flow_detail", R"({"historyId":"outside","recordIndex":0})",
        context);
    Check(!result.ok && result.error == "history_path_outside_support",
          "mcp detail refuses an index entry outside the history directory");
    history.CommitIndex(&history_index, &error);
  }

  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      R"({"historyId":"1710000000000","recordIndex":0,"direction":"response"})",
      context);
  Check(result.ok && result.result_json.find("\"totalBytes\":11") !=
                         std::string::npos &&
            result.result_json.find("aGVsbG8td29ybGQ=") != std::string::npos,
        "mcp body decodes an archived base64 payload");
  if (!result.ok) {
    std::fprintf(stderr, "history body error=%s\n", result.error.c_str());
  }
  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      R"({"historyId":"1710000000000","recordIndex":0,"direction":"response",)"
      R"("offset":6,"length":5})",
      context);
  Check(result.ok && result.result_json.find("\"length\":5") !=
                         std::string::npos &&
            result.result_json.find("d29ybGQ=") != std::string::npos,
        "mcp body slices an archived payload by offset and length");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      R"({"historyId":"1710000000000","recordIndex":0,"direction":"request"})",
      context);
  Check(result.ok && result.result_json.find("cGF5bG9hZA==") !=
                         std::string::npos,
        "mcp body reads an archived request payload");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      R"({"historyId":"1710000000000","recordIndex":0,"direction":"response",)"
      R"("offset":99})",
      context);
  Check(!result.ok && result.error == "invalid_offset",
        "mcp body rejects an offset past the archived payload");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body",
      R"({"historyId":"1710000000000","recordIndex":0,"length":65537})",
      context);
  Check(!result.ok && result.error == "invalid_length",
        "mcp body keeps the page bound for archived payloads");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body", R"({"historyId":"1710000000000","recordIndex":1})",
      context);
  Check(!result.ok && result.error == "body_not_found",
        "mcp body reports an absent archived payload instead of empty bytes");

  result = aquascope::mcp::DispatchTool(
      "get_flow_messages",
      R"({"historyId":"1710000000000","recordIndex":0,"start":0,"count":10})",
      context);
  Check(!result.ok && result.error == "frames_unavailable_for_history",
        "mcp messages states that archived records carry no frames");

  context.redact_content = true;
  result = aquascope::mcp::DispatchTool(
      "get_flow_detail",
      R"({"historyId":"1710000000000","recordIndex":0})", context);
  Check(result.ok && result.result_json.find("\"headersRedacted\":true") !=
                         std::string::npos &&
            result.result_json.find("archive-secret") == std::string::npos &&
            result.result_json.find("archive-cookie") == std::string::npos &&
            result.result_json.find("\"requestHeaders\":[]") !=
                std::string::npos,
        "mcp archived detail redacts header arrays while protection is enabled");
  result = aquascope::mcp::DispatchTool(
      "get_flow_body", R"({"historyId":"1710000000000","recordIndex":0})",
      context);
  Check(!result.ok && result.error == "raw_content_redacted",
        "mcp archived body stays denied while protection is enabled");
  context.redact_content = false;

  result = aquascope::mcp::DispatchTool(
      "search_flows",
      R"({"historyId":"1710000000000","query":"beta","limit":10})", context);
  Check(result.ok && result.result_json.find("\"source\":\"history\"") !=
                         std::string::npos &&
            result.result_json.find("\"recordIndex\":1") != std::string::npos &&
            result.result_json.find("\"total\":1") != std::string::npos,
        "mcp search reads a single archive and reports archive record indices");
  result = aquascope::mcp::DispatchTool(
      "search_flows",
      R"({"historyId":"1710000000000","query":"get","limit":10})", context);
  Check(result.ok && result.result_json.find("\"recordIndex\":0") !=
                         std::string::npos &&
            result.result_json.find("archive.test/alpha") != std::string::npos,
        "mcp search matches an archived method case-insensitively");
  result = aquascope::mcp::DispatchTool(
      "search_flows",
      R"({"historyId":"1710000000000","query":"archive.test","limit":1})",
      context);
  Check(result.ok && result.result_json.find("\"hasMore\":true") !=
                         std::string::npos,
        "mcp search reports more archived hits beyond the page");
  result = aquascope::mcp::DispatchTool(
      "search_flows",
      R"({"historyId":"1710000000000","query":"gamma","limit":10})", context);
  Check(result.ok && result.result_json.find("\"total\":0") !=
                         std::string::npos,
        "mcp search returns an empty page for an archive miss");
  result = aquascope::mcp::DispatchTool(
      "search_flows", R"({"historyId":"missing","query":"x"})", context);
  Check(!result.ok && result.error == "history_not_found",
        "mcp search refuses an unknown archive instead of scanning the index");

  // Without a historyId every tool keeps its live behaviour, so the extension
  // is additive rather than a behaviour change for existing callers.
  result = aquascope::mcp::DispatchTool("get_flow_detail", R"({"recordId":1})",
                                       context);
  Check(!result.ok && result.error == "record_not_found",
        "mcp detail without historyId still reads only the live index");
  result = aquascope::mcp::DispatchTool("search_flows", R"({"query":"x"})",
                                       context);
  Check(result.ok && result.result_json.find("\"source\"") ==
                         std::string::npos,
        "mcp search without historyId keeps the live result shape");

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

void TestStrictRuleUpdates() {
  aquascope::mcp::RuleService rules;
  aquascope::mcp::McpContext context;
  context.rules = &rules;
  auto call = [&](const std::string& name, const std::string& arguments) {
    return aquascope::mcp::DispatchTool(name, arguments, context);
  };
  auto state = [&] { return aquascope::json::Serialize(rules.State()); };
  auto expect_unchanged = [&](const std::string& before,
                               const std::string& name,
                               const std::string& arguments,
                               const std::string& error) {
    const auto result = call(name, arguments);
    Check(!result.ok && result.error == error,
          ("strict update rejects " + name + " " + arguments).c_str());
    Check(state() == before,
          ("rejected update is atomic " + name + " " + arguments).c_str());
  };

  auto created = call("create_block",
      R"({"url":"https://block-strict.test/*","type":"blockRequest"})");
  Check(created.ok, "strict update block fixture created");
  const std::string block_before = state();
  expect_unchanged(block_before, "update_block",
      R"({"index":0,"type":"deny","url":"https://must-not-merge.test/*"})",
      "invalid_argument");
  expect_unchanged(block_before, "update_block",
      R"({"index":0,"type":1})", "invalid_argument");
  expect_unchanged(block_before, "update_block",
      R"({"index":0,"url":""})", "url_required");

  created = call("create_breakpoint",
      R"({"url":"https://bp-strict.test/*","interceptRequest":false,"interceptResponse":false})");
  Check(created.ok, "camelCase breakpoint fixture created");
  const auto breakpoint = rules.State().Find("breakpoint")->Find("rules")
                              ->array[0];
  Check(breakpoint.Find("interceptRequest")->IsBool() &&
            !breakpoint.Find("interceptRequest")->bool_value &&
            breakpoint.Find("interceptResponse")->IsBool() &&
            !breakpoint.Find("interceptResponse")->bool_value,
        "create breakpoint persists camelCase aliases");
  const std::string breakpoint_before = state();
  expect_unchanged(breakpoint_before, "update_breakpoint",
      R"({"index":0,"interceptRequest":"false"})", "invalid_argument");

  created = call("create_map_local",
      R"({"url":"https://map-strict.test/*","name":"map-name","status_code":200})");
  Check(created.ok, "named map fixture created");
  Check(rules.State().Find("map")->Find("rules")->array[0].Find("name")
                ->AsString("") == "map-name",
        "map name is accepted and persisted");
  const std::string map_before = state();
  expect_unchanged(map_before, "update_map_local",
      R"({"index":0,"name":1})", "invalid_argument");
  expect_unchanged(map_before, "update_map_local",
      R"({"index":0,"status_code":201.5})", "invalid_argument");

  created = call("create_rewrite",
      R"({"url":"https://ops-strict.test/*","type":"requestUpdate","operations":[{"type":"addHeader","values":{"key":"X-A","value":"1","useRegex":false,"statusCode":201,"headers":{"X-List":["a"]}}}]})");
  Check(created.ok, "nested rewrite operation fixture created");
  const std::string rewrite_before = state();
  for (const std::string arguments : {
           R"({"index":0,"operations":{}})",
           R"({"index":0,"operations":[1]})",
           R"({"index":0,"operations":[{"type":"addHeader","enabled":"yes"}]})",
           R"({"index":0,"operations":[{"type":"addHeader","values":[]}]})",
           R"({"index":0,"operations":[{"values":{"useRegex":1}}]})",
           R"({"index":0,"operations":[{"values":{"statusCode":"201"}}]})",
           R"({"index":0,"operations":[{"values":{"statusCode":600}}]})",
           R"({"index":0,"operations":[{"values":{"headers":{"X":[1]}}}]})",
           R"({"index":0,"operations":[{"op":1}]})",
           R"({"index":0,"target_url":""})"}) {
    expect_unchanged(rewrite_before, "update_rewrite", arguments,
                     "invalid_argument");
  }
  expect_unchanged(rewrite_before, "update_rewrite",
                   R"({"index":0,"url":""})", "url_required");
  auto valid_update = call("update_rewrite",
      R"({"index":0,"type":"responseUpdate","operations":[{"op":"replaceResponseStatus","values":{"statusCode":204,"headers":{"X-A":"b"}}}]})");
  Check(valid_update.ok, "valid nested update_rewrite accepted");
  auto detail = call("get_rewrite_detail", R"({"index":0})");
  Check(detail.ok && detail.result_json.find("replaceResponseStatus") !=
                         std::string::npos &&
            detail.result_json.find("204") != std::string::npos,
        "valid nested rewrite operations replace stored items");

  created = call("create_script",
      R"({"urls":"https://script-strict.test/*","remoteUrl":"https://cdn.test/a.js"})");
  Check(created.ok, "script strict fixture created");
  const std::string script_before = state();
  expect_unchanged(script_before, "update_script",
      R"({"index":0,"remoteUrl":1})", "invalid_argument");
  auto clear_remote = call("update_script",
                           R"({"index":0,"remote_url":""})");
  Check(clear_remote.ok, "empty remote_url remains allowed to clear metadata");
  auto script_detail = call("get_script_detail", R"({"index":0})");
  Check(script_detail.ok &&
            script_detail.result_json.find("\"remoteUrl\":\"\"") !=
                std::string::npos,
        "empty remote_url clears stored metadata");

  const auto missing_url = call("create_block", R"({})");
  Check(!missing_url.ok && missing_url.error == "url_required",
        "missing create url keeps url_required");
  const auto missing_index = call("update_block", R"({"enabled":false})");
  Check(!missing_index.ok && missing_index.error == "invalid_index",
        "missing update index keeps invalid_index");
  const auto missing_delete_target = call("remove_block", R"({})");
  Check(!missing_delete_target.ok &&
            missing_delete_target.error == "invalid_index",
        "remove without index or category flag does not delete a default rule");
}

void TestRuleMovementAndRevision() {
  aquascope::mcp::RuleService rules;
  rules.set_revision(7);
  aquascope::mcp::McpContext context;
  context.rules = &rules;
  auto call = [&](const std::string& name, const std::string& arguments) {
    return aquascope::mcp::DispatchTool(name, arguments, context);
  };
  auto urls = [&] {
    std::vector<std::string> result;
    const auto listed = call("list_rules", "{}");
    if (!listed.ok) return result;
    aquascope::json::Value root;
    if (!aquascope::json::Parse(listed.result_json, &root).ok) return result;
    const auto* blocks = root.Find("blocks")->Find("rules");
    for (const auto& block : blocks->array)
      result.push_back(block.Find("url")->AsString(""));
    return result;
  };
  for (int index = 0; index < 3; ++index) {
    const std::string url = "https://move-" + std::to_string(index) + ".test/*";
    const auto created = call("create_block",
        "{\"url\":\"" + url + "\",\"expected_revision\":7}");
    Check(created.ok, "movement fixture created at revision 7");
  }
  Check(urls() == std::vector<std::string>({
                    "https://move-0.test/*", "https://move-1.test/*",
                    "https://move-2.test/*"}),
        "movement fixture initial order");
  auto listed = call("list_rules", R"({"expected_revision":7})");
  Check(listed.ok && listed.result_json.find("\"revision\":7") !=
                         std::string::npos,
        "list_rules exposes current revision and accepts matching precondition");
  auto stale = call("update_block",
                    R"({"index":0,"enabled":false,"expected_revision":6})");
  Check(!stale.ok && stale.error == "rules_changed" &&
            stale.details_json.find("\"current_revision\":7") !=
                std::string::npos,
        "stale expected_revision conflicts before update");
  Check(urls()[0] == "https://move-0.test/*" &&
            rules.document("block").Find("rules")->array[0]
                    .Find("enabled")->AsBool(true),
        "stale revision does not mutate rule or enabled state");
  auto bad_revision = call("list_rules", R"({"expected_revision":7.0})");
  Check(!bad_revision.ok && bad_revision.error == "invalid_argument",
        "non-integer expected_revision is rejected");
  bad_revision = call("list_rules", R"({"expected_revision":-1})");
  Check(!bad_revision.ok && bad_revision.error == "invalid_argument",
        "negative expected_revision is rejected");

  auto moved = call("update_block",
                    R"({"index":0,"target_index":2,"type":"blockResponse"})");
  Check(moved.ok && moved.result_json.find("\"index\":2") !=
                         std::string::npos &&
            moved.result_json.find("\"from_index\":0") != std::string::npos,
        "move first rule to final position and report final index");
  Check(urls() == std::vector<std::string>({
                    "https://move-1.test/*", "https://move-2.test/*",
                    "https://move-0.test/*"}),
        "first-to-last movement uses final-position semantics");
  Check(rules.document("block").Find("rules")->array[2]
                    .Find("type")->AsString("") == "blockResponse",
        "field update and movement commit together");

  moved = call("update_block", R"({"index":2,"target_index":0})");
  Check(moved.ok, "move last rule back to first");
  Check(urls()[0] == "https://move-0.test/*" && urls()[2] == "https://move-2.test/*",
        "last-to-first movement reverses order");
  auto noop = call("update_block", R"({"index":1,"target_index":1})");
  Check(noop.ok && noop.result_json.find("from_index") == std::string::npos,
        "target_index equal to index is a successful no-op without from_index");

  const std::string before = aquascope::json::Serialize(rules.State());
  for (const std::string arguments : {
           R"({"index":0,"target_index":9})",
           R"({"index":0,"target_index":-1})",
           R"({"index":0,"target_index":1.5})",
           R"({"index":0,"target_index":"2"})",
           R"({"index":0,"target_index":9223372036854775808})"}) {
    const auto invalid = call("update_block", arguments);
    Check(!invalid.ok &&
              (invalid.error == "invalid_index" ||
               invalid.error == "invalid_argument"),
          ("invalid target_index rejected: " + arguments).c_str());
    Check(aquascope::json::Serialize(rules.State()) == before,
          ("invalid movement is atomic: " + arguments).c_str());
  }
  const auto stale_remove = call("remove_block",
      R"({"index":0,"confirm":true,"expected_revision":6})");
  Check(!stale_remove.ok && stale_remove.error == "rules_changed",
        "remove honors expected_revision before deletion");
  Check(aquascope::json::Serialize(rules.State()) == before,
        "stale remove leaves every rule unchanged");
  const auto stale_host = call("add_host",
      R"({"pattern":"stale.invalid","expected_revision":6})");
  Check(!stale_host.ok && stale_host.error == "rules_changed",
        "host writes honor expected_revision");
  const auto legacy = call("update_block", R"({"index":0,"enabled":false})");
  Check(legacy.ok, "omitting expected_revision preserves legacy clients");
}

void TestRuleIdentityAddressing() {
  aquascope::mcp::RuleService rules;
  rules.set_revision(3);
  aquascope::mcp::McpContext context;
  context.rules = &rules;
  auto call = [&](const std::string& name, const std::string& arguments) {
    return aquascope::mcp::DispatchTool(name, arguments, context);
  };
  auto id_of = [](const std::string& json) {
    aquascope::json::Value root;
    if (!aquascope::json::Parse(json, &root).ok) return std::string();
    const auto* id = root.Find("id");
    return id == nullptr ? std::string() : id->AsString("");
  };
  auto blocks = [&] { return rules.document("block").Find("rules"); };

  const auto first = call("create_block", R"({"url":"https://id-one.test/*"})");
  const auto second = call("create_block", R"({"url":"https://id-two.test/*"})");
  const std::string first_id = id_of(first.result_json);
  const std::string second_id = id_of(second.result_json);
  Check(first.ok && second.ok && first_id.size() == 36 &&
            first_id.rfind("blk_", 0) == 0 &&
            second_id.rfind("blk_", 0) == 0 && first_id != second_id,
        "create returns a per-item stable id");

  aquascope::json::Value listed;
  Check(aquascope::json::Parse(call("list_rules", "{}").result_json, &listed).ok &&
            listed.Find("blocks")->Find("rules")->array[0].Find("id")->AsString("") ==
                first_id &&
            listed.Find("blocks")->Find("rules")->array[1].Find("id")->AsString("") ==
                second_id,
        "list_rules reports ids next to the indexes");

  const auto by_id = call("update_block",
                          R"({"id":")" + second_id + R"(","enabled":false})");
  Check(by_id.ok && id_of(by_id.result_json) == second_id &&
            by_id.result_json.find("\"index\":1") != std::string::npos &&
            !blocks()->array[1].Find("enabled")->AsBool(true),
        "update accepts an id without an index");

  const std::string before = aquascope::json::Serialize(rules.State());
  const auto conflicting = call(
      "update_block", R"({"id":")" + second_id + R"(","index":0,"enabled":true})");
  Check(!conflicting.ok && conflicting.error == "invalid_argument" &&
            aquascope::json::Serialize(rules.State()) == before,
        "a conflicting id and index is invalid_argument and changes nothing");

  const auto removed = call("remove_block", R"({"id":")" + first_id + R"("})");
  Check(removed.ok && id_of(removed.result_json) == first_id &&
            removed.result_json.find("\"index\":0") != std::string::npos &&
            blocks()->array.size() == 1,
        "remove accepts an id and reports it with the deleted index");
  const auto gone =
      call("update_block", R"({"id":")" + first_id + R"(","enabled":true})");
  Check(!gone.ok && gone.error == "rule_not_found",
        "a deleted id reports rule_not_found instead of invalid_index");
  const auto gone_remove = call("remove_block", R"({"id":")" + first_id + R"("})");
  Check(!gone_remove.ok && gone_remove.error == "rule_not_found",
        "remove of a deleted id is rule_not_found");
  const auto positional =
      call("update_block", R"({"index":0,"enabled":true})");
  Check(positional.ok && id_of(positional.result_json) == second_id,
        "the legacy index path keeps working and preserves identity");

  const auto rewrite = call(
      "create_rewrite",
      R"({"url":"https://id-rewrite.test/*","type":"requestUpdate","operations":[{"type":"addHeader","key":"X-A","value":"1"}]})");
  const std::string rewrite_id = id_of(rewrite.result_json);
  const auto detail = call("get_rewrite_detail", R"({"id":")" + rewrite_id + R"("})");
  Check(rewrite.ok && detail.ok && id_of(detail.result_json) == rewrite_id &&
            detail.result_json.find("\"index\":0") != std::string::npos,
        "get_rewrite_detail addresses a rule by id");
  const auto detail_conflict = call(
      "get_rewrite_detail", R"({"id":")" + rewrite_id + R"(","index":3})");
  Check(!detail_conflict.ok && detail_conflict.error == "invalid_argument",
        "detail rejects an index that names another rule");
  const auto detail_missing =
      call("get_rewrite_detail", R"({"id":"rwt_00000000000000000000000000000000"})");
  Check(!detail_missing.ok && detail_missing.error == "rule_not_found",
        "detail reports rule_not_found for an unknown id");
  const auto script_missing =
      call("get_script_detail", R"({"id":"rwt_00000000000000000000000000000000"})");
  Check(!script_missing.ok && script_missing.error == "rule_not_found",
        "an id from another kind never resolves");
  const auto empty_id = call("update_block", R"({"id":""})");
  Check(!empty_id.ok && empty_id.error == "invalid_argument",
        "an empty id is invalid_argument");
  const auto typed_id = call("update_block", R"({"id":7})");
  Check(!typed_id.ok && typed_id.error == "invalid_argument",
        "a non-string id is invalid_argument");
}

void TestRuleBatchAndSort() {
  aquascope::mcp::RuleService rules;
  rules.set_revision(11);
  aquascope::mcp::McpContext context;
  context.rules = &rules;
  auto call = [&](const std::string& name, const std::string& arguments) {
    return aquascope::mcp::DispatchTool(name, arguments, context);
  };
  auto id_of = [](const std::string& json) {
    aquascope::json::Value root;
    if (!aquascope::json::Parse(json, &root).ok) return std::string();
    const auto* id = root.Find("id");
    return id == nullptr ? std::string() : id->AsString("");
  };
  auto enabled_of = [&](const std::string& kind, std::size_t index) {
    const auto* rules_list = rules.document(kind).Find("rules");
    if (rules_list == nullptr || index >= rules_list->array.size()) return false;
    const auto* enabled = rules_list->array[index].Find("enabled");
    return enabled == nullptr || enabled->AsBool(false);
  };
  auto ids_of = [&](const std::string& kind) {
    std::vector<std::string> result;
    const auto* rules_list = rules.document(kind).Find("rules");
    if (rules_list == nullptr) return result;
    for (const auto& item : rules_list->array) {
      const auto* id = item.Find("id");
      result.push_back(id == nullptr ? std::string() : id->AsString(""));
    }
    return result;
  };

  const std::string z = id_of(call("create_block", R"({"url":"https://z.test/*"})").result_json);
  const std::string a = id_of(call("create_block", R"({"url":"https://a.test/*"})").result_json);
  const std::string m = id_of(call("create_block", R"({"url":"https://m.test/*"})").result_json);
  const std::string rewrite =
      id_of(call("create_rewrite",
                 R"({"url":"https://r.test/*","type":"requestUpdate"})")
                .result_json);
  Check(z.rfind("blk_", 0) == 0 && a.rfind("blk_", 0) == 0 &&
            m.rfind("blk_", 0) == 0 && rewrite.rfind("rwt_", 0) == 0,
        "batch fixture created with stable ids");

  auto batch = call("set_rules_enabled",
      "{\"enabled\":false,\"kind\":\"block\",\"ids\":[\"" + z + "\",\"" + m + "\"]}");
  Check(batch.ok && batch.result_json.find("\"count\":2") != std::string::npos &&
            batch.result_json.find("\"unchanged\":0") != std::string::npos &&
            batch.result_json.find("\"previous\":true") != std::string::npos,
        "batch disable reports count, previous state and one commit");
  Check(!enabled_of("block", 0) && enabled_of("block", 1) && !enabled_of("block", 2),
        "batch disable touched exactly the selected rules");
  auto repeat = call("set_rules_enabled",
      "{\"enabled\":false,\"kind\":\"block\",\"ids\":[\"" + z + "\",\"" + m + "\"]}");
  Check(repeat.ok && repeat.result_json.find("\"count\":0") != std::string::npos &&
            repeat.result_json.find("\"unchanged\":2") != std::string::npos,
        "repeating the same batch is a reported no-op");
  const auto cross_kind =
      call("set_rules_enabled", "{\"enabled\":false,\"ids\":[\"" + rewrite + "\"]}");
  Check(cross_kind.ok && !enabled_of("rewrite", 0),
        "ids without kind address a rule across categories");
  const auto mismatch = call("set_rules_enabled",
      "{\"enabled\":true,\"kind\":\"block\",\"ids\":[\"" + rewrite + "\"]}");
  Check(!mismatch.ok && mismatch.error == "rule_not_found",
        "an id outside the requested kind is rule_not_found");
  const auto by_indices =
      call("set_rules_enabled", R"({"enabled":true,"kind":"block","indices":[0,2]})");
  Check(by_indices.ok && enabled_of("block", 0) && enabled_of("block", 2) &&
            by_indices.result_json.find("\"count\":2") != std::string::npos,
        "indices address batch targets inside one category");
  const auto all_off =
      call("set_rules_enabled", R"({"enabled":false,"kind":"block","all":true})");
  Check(all_off.ok && !enabled_of("block", 0) && !enabled_of("block", 1) &&
            !enabled_of("block", 2) &&
            all_off.result_json.find("\"count\":3") != std::string::npos,
        "all:true applies to every rule in the category");

  const std::string before = aquascope::json::Serialize(rules.State());
  for (const std::string arguments : {
           R"({"enabled":false})",
           R"({"enabled":false,"kind":"block"})",
           R"({"enabled":false,"kind":"block","all":true,"ids":["blk_00000000000000000000000000000000"]})",
           R"({"kind":"block","indices":[0]})",
           R"({"enabled":"false","kind":"block","indices":[0]})",
           R"({"enabled":false,"indices":[0]})",
           R"({"enabled":false,"kind":"nope","indices":[0]})",
           R"({"enabled":false,"kind":"block","indices":[]})",
           R"({"enabled":false,"kind":"block","indices":["0"]})",
           R"({"enabled":false,"kind":"block","indices":[9]})",
           R"({"enabled":false,"kind":"block","indices":[0,9223372036854775808]})"}) {
    const auto invalid = call("set_rules_enabled", arguments);
    Check(!invalid.ok, ("invalid batch rejected: " + arguments).c_str());
    Check(aquascope::json::Serialize(rules.State()) == before,
          ("invalid batch is atomic: " + arguments).c_str());
  }
  const auto missing = call(
      "set_rules_enabled",
      R"({"enabled":true,"kind":"block","ids":["blk_00000000000000000000000000000000"]})");
  Check(!missing.ok && missing.error == "rule_not_found" &&
            missing.details_json.find("\"issues\"") != std::string::npos &&
            missing.details_json.find("\"applied\":false") != std::string::npos,
        "unknown batch ids report structured issues and apply nothing");
  Check(aquascope::json::Serialize(rules.State()) == before,
        "an unknown batch id leaves every rule unchanged");

  std::string oversized = R"({"enabled":true,"kind":"block","ids":[)";
  for (int index = 0; index < 201; ++index) {
    if (index != 0) oversized += ",";
    oversized += "\"blk_00000000000000000000000000000000\"";
  }
  oversized += "]}";
  const auto too_large = call("set_rules_enabled", oversized);
  Check(!too_large.ok && too_large.error == "batch_too_large" &&
            too_large.details_json.find("\"limit\":200") != std::string::npos,
        "batches above the target cap fail before mutation");
  const auto stale = call("set_rules_enabled",
      R"({"enabled":true,"kind":"block","all":true,"expected_revision":10})");
  Check(!stale.ok && stale.error == "rules_changed",
        "a stale revision rejects the whole batch");
  Check(aquascope::json::Serialize(rules.State()) == before,
        "a stale revision leaves the whole batch unapplied");
  const auto fresh = call("set_rules_enabled",
      R"({"enabled":true,"kind":"block","all":true,"expected_revision":11})");
  Check(fresh.ok && enabled_of("block", 0), "a matching revision applies the batch");

  auto sorted = call("sort_rules", R"({"kind":"block","by":"url"})");
  Check(sorted.ok && ids_of("block") == std::vector<std::string>({a, m, z}) &&
            sorted.result_json.find("\"order_changed\":true") != std::string::npos &&
            sorted.result_json.find("\"count\":3") != std::string::npos,
        "sort_rules orders one category by url ascending");
  sorted = call("sort_rules", R"({"kind":"block","by":"url","order":"desc"})");
  Check(sorted.ok && ids_of("block") == std::vector<std::string>({z, m, a}),
        "sort_rules honors descending order");
  sorted = call("sort_rules", R"({"kind":"block","by":"url"})");
  Check(sorted.ok && ids_of("block") == std::vector<std::string>({a, m, z}),
        "re-sorting an already sorted category is stable");
  const auto stable = call("sort_rules", R"({"kind":"block","by":"enabled"})");
  Check(stable.ok && ids_of("block") == std::vector<std::string>({a, m, z}) &&
            stable.result_json.find("\"order_changed\":false") != std::string::npos,
        "sorting by an equal key keeps the previous order");
  const std::string before_sort = aquascope::json::Serialize(rules.State());
  for (const std::string arguments : {
           R"({"by":"url"})",
           R"({"kind":"nope","by":"url"})",
           R"({"kind":"block"})",
           R"({"kind":"block","by":"index"})",
           R"({"kind":"block","by":"url","order":"sideways"})",
           R"({"kind":"block","by":"url","order":1})"}) {
    const auto invalid = call("sort_rules", arguments);
    Check(!invalid.ok && invalid.error == "invalid_argument",
          ("invalid sort rejected: " + arguments).c_str());
    Check(aquascope::json::Serialize(rules.State()) == before_sort,
          ("invalid sort leaves the order unchanged: " + arguments).c_str());
  }
}

void TestRemoteScriptPull() {
  // Policy is pure and testable without sockets.
  Check(aquascope::script::IsFetchableRemoteScriptUrl("https://cdn.test/a.js"),
        "https remote script urls are fetchable");
  Check(!aquascope::script::IsFetchableRemoteScriptUrl("http://cdn.test/a.js"),
        "plaintext remote script urls are never fetched");
  Check(!aquascope::script::IsFetchableRemoteScriptUrl(""),
        "empty remote script urls are not fetchable");
  Check(aquascope::script::RemoteScriptCacheFresh(1000, 1000 + 10),
        "a fresh remote cache entry is reused");
  Check(!aquascope::script::RemoteScriptCacheFresh(
            1000, 1000 + aquascope::script::kRemoteScriptTtlMs + 1),
        "an expired remote cache entry is refetched");
  Check(!aquascope::script::RemoteScriptCacheFresh(0, 1000),
        "a rule without a fetch timestamp is never fresh");

  aquascope::mcp::RuleService rules;
  rules.set_revision(5);
  int64_t now = 1700000000000;
  rules.SetNowForTest([&now] { return now; });
  int fetches = 0;
  std::string last_url;
  bool fail_fetch = false;
  std::string fail_error;
  std::string body = "function onRequest(c,r){return r;}";
  rules.SetRemoteFetcher([&](const std::string& url) {
    ++fetches;
    last_url = url;
    aquascope::script::RemoteFetchOutcome outcome;
    if (fail_fetch) {
      outcome.error = fail_error;
      return outcome;
    }
    outcome.ok = true;
    outcome.content = body;
    return outcome;
  });
  aquascope::mcp::McpContext context;
  context.rules = &rules;
  auto call = [&](const std::string& name, const std::string& arguments) {
    return aquascope::mcp::DispatchTool(name, arguments, context);
  };
  auto detail = [&]() {
    return call("get_script_detail", R"({"index":0})").result_json;
  };

  const auto created = call(
      "create_script",
      R"({"urls":"https://remote.test/*","remote_url":"https://cdn.test/a.js"})");
  Check(created.ok && fetches == 1 && last_url == "https://cdn.test/a.js",
        "create_script pulls the remote script once");
  Check(created.result_json.find("\"remote\":{") != std::string::npos &&
            created.result_json.find("\"sha256\":\"") != std::string::npos &&
            created.result_json.find("\"bytes\":") != std::string::npos,
        "create result reports the pulled body");
  const std::string first_detail = detail();
  Check(first_detail.find("\"script\":\"function onRequest") !=
                std::string::npos &&
            first_detail.find("\"remoteFetchedAt\":1700000000000") !=
                std::string::npos &&
            first_detail.find("\"remoteSha256\":\"") != std::string::npos &&
            first_detail.find("\"remoteError\"") == std::string::npos,
        "the pulled body is cached on the rule with its hash and timestamp");

  auto cached = call("update_script", R"({"index":0,"enabled":true})");
  Check(cached.ok && fetches == 1,
        "saving an unchanged rule reuses the cached remote body inside its TTL");
  Check(detail().find("\"script\":\"function onRequest") != std::string::npos,
        "a cache hit keeps the stored body");

  now += 5000;
  auto refreshed =
      call("update_script", R"({"index":0,"refresh":true})");
  Check(refreshed.ok && fetches == 2 &&
            detail().find("\"remoteFetchedAt\":1700000005000") !=
                std::string::npos,
        "refresh:true forces a re-pull and a new fetch timestamp");

  now += aquascope::script::kRemoteScriptTtlMs + 1;
  auto expired = call("update_script", R"({"index":0,"enabled":true})");
  Check(expired.ok && fetches == 3,
        "an expired cache entry is refreshed on the next rule save");

  const std::string good_body = body;
  body.assign(aquascope::script::kMaxRemoteScriptBytes + 1, 'x');
  now += 1000;
  const auto limited =
      call("update_script", R"({"index":0,"refresh":true})");
  Check(limited.ok && limited.result_json.find("remote_source_limit") !=
                          std::string::npos,
        "an oversized remote body is rejected with remote_source_limit");
  Check(detail().find("\"script\":\"function onRequest") != std::string::npos,
        "a rejected remote body keeps the previous cached script");
  body = good_body;

  fail_fetch = true;
  fail_error = "";
  now += 1000;
  const auto failed =
      call("update_script", R"({"index":0,"refresh":true})");
  Check(failed.ok && failed.result_json.find("remote_source_unavailable") !=
                         std::string::npos &&
            detail().find("\"remoteError\":\"remote_source_unavailable\"") !=
                std::string::npos,
        "a transport failure is reported as remote_source_unavailable");
  Check(detail().find("\"script\":\"function onRequest") != std::string::npos,
        "a failed refresh keeps the last good script body");
  fail_fetch = false;

  // A UI save posts back the body it showed; that must still honour the TTL.
  now += aquascope::script::kRemoteScriptTtlMs + 1;
  const auto resaved = call(
      "update_script", "{\"index\":0,\"script\":\"" + good_body + "\"}");
  Check(resaved.ok && fetches == 6,
        "saving the cached body back still refreshes an expired copy");

  const auto insecure = call(
      "create_script",
      R"({"urls":"https://plain.test/*","remote_url":"http://cdn.test/b.js"})");
  Check(insecure.ok &&
            insecure.result_json.find("remote_source_insecure") !=
                std::string::npos,
        "http remote urls stay stored metadata but are never fetched");
  Check(fetches == 6, "a plaintext remote url does not reach the transport");

  const auto authored = call(
      "create_script",
      R"json({"urls":"https://typed.test/*","remote_url":"https://cdn.test/c.js","script":"local()"})json");
  const auto authored_detail = call("get_script_detail", R"({"index":2})");
  Check(authored.ok && fetches == 6 && authored_detail.ok &&
            authored_detail.result_json.find("\"script\":\"local()\"") !=
                std::string::npos,
        "an authored script is not overwritten by a remote pull");

  const auto cleared =
      call("update_script", R"({"index":0,"remote_url":""})");
  Check(cleared.ok &&
            detail().find("\"remoteUrl\":\"\"") != std::string::npos &&
            detail().find("\"remoteFetchedAt\"") == std::string::npos &&
            detail().find("\"remoteError\"") == std::string::npos,
        "clearing remote_url drops the fetch metadata but keeps the body");
  const auto typed_refresh =
      call("update_script", R"({"index":0,"refresh":1})");
  Check(!typed_refresh.ok && typed_refresh.error == "invalid_argument",
        "a non-boolean refresh is invalid_argument");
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
  TestStrictRuleUpdates();
  TestRuleMovementAndRevision();
  TestRuleIdentityAddressing();
  TestRuleBatchAndSort();
  TestRemoteScriptPull();
  TestHistoryArchive();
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
