#include "tools.h"
#include "json_value.h"

#include <cstdio>
#include <fstream>
#include <sstream>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

void ExpectOutput(const std::string& operation, const std::string& input,
                  const std::string& expected) {
  const aquascope::tools::ToolResult result =
      aquascope::tools::RunTool(operation, input, 0);
  Check(result.ok, ("tool succeeds: " + operation).c_str());
  Check(result.output == expected,
        ("tool output matches: " + operation).c_str());
}

void TestOperations() {
  ExpectOutput("url.encode", "a b&c", "a%20b%26c");
  ExpectOutput("url.decode", "a%20b%26c", "a b&c");
  ExpectOutput("base64.encode", "hello", "aGVsbG8=");
  ExpectOutput("base64.decode", "aGVsbG8=", "hello");
  ExpectOutput("hex.encode", "AB", "41 42");
  ExpectOutput("hex.decode", "41 42", "AB");
  ExpectOutput("hash.md5", "abc", "900150983cd24fb0d6963f7d28e17f72");
  ExpectOutput("hash.sha256", "abc",
               "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  ExpectOutput("time.seconds", "1700000000", "2023-11-14T22:13:20.000Z");
  ExpectOutput("time.milliseconds", "1700000000000",
               "2023-11-14T22:13:20.000Z");
  ExpectOutput("time.now", "", "1970-01-01T00:00:00.000Z");

  const auto formatted =
      aquascope::tools::RunTool("json.format", "{\"a\":1,\"b\":[2]}", 0);
  Check(formatted.ok, "json format succeeds");
  Check(formatted.output.find("\n  \"a\": 1") != std::string::npos,
        "json format uses two spaces");
  Check(formatted.output.find("\n    2\n") != std::string::npos,
        "json format indents nested array");

  const auto minified =
      aquascope::tools::RunTool("json.minify", "{ \"a\" : 1 }", 0);
  Check(minified.ok && minified.output == "{\"a\":1}",
        "json minify compacts");
}

void TestLimitsAndErrors() {
  const std::string big(aquascope::tools::kToolInputLimit + 1, 'a');
  const auto input_limit = aquascope::tools::RunTool("hash.md5", big, 0);
  Check(!input_limit.ok && input_limit.error == "tool_input_limit",
        "tool input limit");

  std::string deep = "AB";
  const auto output_limit = aquascope::tools::RunTool(
      "hex.encode", deep, 0, aquascope::tools::kToolInputLimit, 4);
  Check(!output_limit.ok && output_limit.error == "tool_output_limit",
        "tool output limit");

  const auto unknown = aquascope::tools::RunTool("unknown.op", "x", 0);
  Check(!unknown.ok && unknown.error == "unknown_tool_operation",
        "tool unknown operation");

  const auto invalid_json = aquascope::tools::RunTool("json.format", "{\"a\":", 0);
  Check(!invalid_json.ok, "tool invalid json rejected");
  Check(invalid_json.error.rfind("invalid_json:", 0) == 0,
        "tool invalid json reports offset");

  const auto invalid_hex = aquascope::tools::RunTool("hex.decode", "0", 0);
  Check(!invalid_hex.ok && invalid_hex.error == "invalid_hex",
        "tool invalid hex");

  const auto invalid_time = aquascope::tools::RunTool("time.seconds", "abc", 0);
  Check(!invalid_time.ok && invalid_time.error == "invalid_timestamp",
        "tool invalid timestamp");
}

void TestDartFixture() {
  const std::string path = std::string(AQUASCOPE_SOURCE_DIR) +
                           "/test/fixtures/ohos_native_tools_compat/expected/"
                           "tools.json";
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  aquascope::json::Value fixture;
  const aquascope::json::ParseResult parsed =
      aquascope::json::Parse(buffer.str(), &fixture);
  Check(parsed.ok, "tool fixture parses");
  if (!parsed.ok) {
    return;
  }
  const aquascope::json::Value* cases = fixture.Find("cases");
  Check(cases != nullptr && cases->IsArray(), "tool fixture cases");
  if (cases != nullptr && cases->IsArray()) {
    for (const aquascope::json::Value& item : cases->array) {
      const std::string operation = item.Find("operation")->AsString("");
      const std::string input = item.Find("input")->AsString("");
      const std::string expected = item.Find("output")->AsString("");
      const aquascope::tools::ToolResult result =
          aquascope::tools::RunTool(operation, input, 0);
      Check(result.ok, "tool fixture succeeds");
      if (result.output != expected) {
        std::fprintf(stderr, "FAIL: tool fixture %s actual=%s\n",
                     operation.c_str(), result.output.c_str());
        ++g_failures;
      }
    }
  }
  const aquascope::json::Value* time_now = fixture.Find("timeNow");
  Check(time_now != nullptr && time_now->Find("utcIso")->AsBool(false),
        "tool fixture time.now format");
  const aquascope::tools::ToolResult now =
      aquascope::tools::RunTool("time.now", "", 0);
  Check(now.ok && now.output == "1970-01-01T00:00:00.000Z",
        "tool time.now honors injected clock");
}

}  // namespace

int main() {
  TestOperations();
  TestLimitsAndErrors();
  TestDartFixture();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d tool check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Tool checks passed\n");
  return 0;
}