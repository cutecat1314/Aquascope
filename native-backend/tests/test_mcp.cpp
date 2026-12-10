#include "surface.h"
#include "json_value.h"
#include "json_helpers.h"

#include <cstdio>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

aquascope::mcp::AuthConfig Config() {
  aquascope::mcp::AuthConfig config;
  config.token = "0123456789abcdef0123456789abcdef01234567";
  config.required = true;
  return config;
}

void TestCatalog() {
  Check(aquascope::mcp::Tools().size() == 43, "mcp tool count");
  Check(aquascope::mcp::FindTool("list_flows") != nullptr, "mcp tool lookup");
  Check(aquascope::mcp::FindTool("clear_session")->destructive,
        "mcp destructive tool marked");
  Check(!aquascope::mcp::FindTool("add_favorite")->destructive,
        "mcp read tool not destructive");
  Check(aquascope::mcp::FindTool("missing") == nullptr, "mcp unknown tool");

  const std::string token = aquascope::mcp::GenerateToken(7, 1000);
  Check(token.size() == 48, "mcp token length");
  bool hex = true;
  for (const char ch : token) {
    if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) {
      hex = false;
    }
  }
  Check(hex, "mcp token is hex");
  Check(token != aquascope::mcp::GenerateToken(8, 1000),
        "mcp token varies with seed");
}

void TestAuthAndRateLimit() {
  aquascope::mcp::AuthLimiter limiter;
  const auto config = Config();
  auto result = limiter.Authenticate("Bearer " + config.token, config, 1000);
  Check(result.status == aquascope::mcp::AuthStatus::kAuthorized,
        "mcp bearer accepted");
  result = limiter.Authenticate("Bearer wrong", config, 1000);
  Check(result.status == aquascope::mcp::AuthStatus::kUnauthorized,
        "mcp wrong bearer rejected");
  Check(result.www_authenticate == "Bearer", "mcp unauthorized hint");
  for (int attempt = 0; attempt < 4; ++attempt) {
    limiter.Authenticate("Bearer wrong", config, 1000);
  }
  result = limiter.Authenticate("Bearer " + config.token, config, 1000);
  Check(result.status == aquascope::mcp::AuthStatus::kRateLimited,
        "mcp rate limits repeated failures");
  Check(result.retry_after_seconds > 0, "mcp retry after present");
  result = limiter.Authenticate("Bearer " + config.token, config, 62000);
  Check(result.status == aquascope::mcp::AuthStatus::kAuthorized,
        "mcp rate limit expires");
}

void TestHandle() {
  aquascope::mcp::AuthLimiter limiter;
  const auto config = Config();
  aquascope::mcp::Request request;
  request.method = "POST";
  request.path = "/mcp";
  request.authorization = "Bearer " + config.token;

  request.body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}";
  auto response = aquascope::mcp::Handle(request, config, &limiter, 1000);
  Check(response.status == 200, "mcp tools/list status");
  aquascope::json::Value document;
  Check(aquascope::json::Parse(response.body, &document).ok,
        "mcp tools/list body parses");
  Check(document.Find("result")->Find("tools")->array.size() == 43,
        "mcp tools/list complete");

  request.body =
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":"
      "{\"name\":\"clear_session\"}}";
  response = aquascope::mcp::Handle(request, config, &limiter, 1000);
  Check(response.body.find("\"destructive\":true") != std::string::npos,
        "mcp destructive call visible after auth");

  request.body =
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":"
      "{\"name\":\"missing\"}}";
  response = aquascope::mcp::Handle(request, config, &limiter, 1000);
  Check(response.body.find("unknown_tool") != std::string::npos,
        "mcp unknown tool error");

  request.body = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"missing\"}";
  response = aquascope::mcp::Handle(request, config, &limiter, 1000);
  Check(response.body.find("method_not_found") != std::string::npos,
        "mcp unknown method error");

  aquascope::mcp::Request unauthorized = request;
  unauthorized.authorization.clear();
  response = aquascope::mcp::Handle(unauthorized, config, &limiter, 2000);
  Check(response.status == 401, "mcp unauthorized status");
  Check(response.body.empty(), "mcp unauthorized does not leak data");
  Check(response.www_authenticate == "Bearer", "mcp unauthorized hint");

  aquascope::mcp::Request setup = request;
  setup.path = "/mcp/setup.sh";
  setup.authorization = "Bearer " + config.token;
  response = aquascope::mcp::Handle(setup, config, &limiter, 2000);
  Check(response.status == 200 && !response.body.empty(),
        "mcp authorized setup script");

  aquascope::mcp::Request wrong_path = request;
  wrong_path.path = "/other";
  response = aquascope::mcp::Handle(wrong_path, config, &limiter, 2000);
  Check(response.status == 404, "mcp unknown path");
}

void TestRedaction() {
  const std::string payload =
      "{\"headers\":[{\"name\":\"Authorization\",\"value\":\"Bearer secret\"}],"
      "\"nested\":{\"cookie\":\"session=1\"},\"items\":[{\"token\":\"abc\"}]}";
  const std::string redacted = aquascope::mcp::RedactJsonPayload(
      payload, {"authorization", "cookie", "token"});
  Check(redacted.find("Bearer secret") == std::string::npos,
        "mcp redaction hides header value");
  Check(redacted.find("session=1") == std::string::npos,
        "mcp redaction hides cookie");
  Check(redacted.find("abc") == std::string::npos,
        "mcp redaction hides nested token");
  Check(redacted.find("headers") != std::string::npos,
        "mcp redaction keeps structure");
  Check(redacted.find("***") != std::string::npos,
        "mcp redaction uses replacement");
  auto parsed = aquascope::runtime::Parse(redacted);
  const auto* headers = parsed.Find("headers");
  Check(headers != nullptr && headers->IsArray() &&
            headers->array[0].Find("value")->string_value == "***",
        "mcp header pair value is redacted without stringifying object");
  Check(parsed.Find("nested")->Find("cookie")->string_value == "***" &&
            parsed.Find("items")->array[0].Find("token")->string_value == "***",
        "mcp recursive redaction preserves nested JSON types");
  const std::string typed = aquascope::mcp::RedactJsonPayload(
      "{\"total\":2,\"ok\":true,\"items\":[1,\"two\"],\"url\":\"https://user:pass@example.test/path\"}",
      {"authorization"});
  auto typed_doc = aquascope::runtime::Parse(typed);
  Check(typed_doc.Find("total")->AsInt(0) == 2 &&
            typed_doc.Find("ok")->AsBool(false) &&
            typed_doc.Find("items")->array[0].AsInt(0) == 1,
        "mcp redaction preserves numbers booleans and arrays");
  Check(typed_doc.Find("url")->string_value.find("user:pass") ==
            std::string::npos &&
            typed_doc.Find("url")->string_value.find("***@example.test") !=
                std::string::npos,
        "mcp URL userinfo is redacted");
  const std::string query = aquascope::mcp::RedactJsonPayload(
      "{\"url\":\"https://example.test/?access_token=query-secret&keep=1\","
      "\"operations\":[{\"key\":\"Cookie\",\"value\":\"session-secret\"}]}",
      {"cookie", "token"});
  Check(query.find("query-secret") == std::string::npos &&
            query.find("session-secret") == std::string::npos &&
            query.find("keep=1") != std::string::npos,
        "mcp query tokens and operation key/value headers are redacted");
  const std::string invalid = aquascope::mcp::RedactJsonPayload(
      "not json", {"authorization"});
  Check(invalid == "not json", "mcp redaction keeps invalid payload");
}

void TestServerState() {
  aquascope::mcp::ServerStateMachine machine;
  Check(machine.Start(), "mcp server starts");
  Check(machine.state() == aquascope::mcp::ServerState::kRunning,
        "mcp server running");
  Check(machine.Reconfigure("127.0.0.1:9098"), "mcp server reconfigures");
  Check(machine.previous_endpoint() == "", "mcp previous endpoint empty");
  Check(machine.endpoint() == "127.0.0.1:9098", "mcp new endpoint");
  Check(machine.port_released(), "mcp old port released");
  Check(machine.Stop(), "mcp server stops");
  Check(machine.state() == aquascope::mcp::ServerState::kStopped,
        "mcp server stopped");
  Check(!machine.Stop(), "mcp double stop rejected");
  Check(machine.Fail("bind failed"), "mcp failure recorded");
  Check(machine.state() == aquascope::mcp::ServerState::kFailed,
        "mcp failed state");
  Check(!machine.Start(), "mcp failed state cannot start");
  Check(std::string(aquascope::mcp::ServerStateString(
            aquascope::mcp::ServerState::kFailed)) == "failed",
        "mcp state string");
}

}  // namespace

int main() {
  TestCatalog();
  TestAuthAndRateLimit();
  TestHandle();
  TestRedaction();
  TestServerState();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d mcp check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("MCP checks passed\n");
  return 0;
}