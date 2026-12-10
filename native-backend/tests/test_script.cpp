#include "host.h"

#include <atomic>
#include <cstdio>
#include <filesystem>
#include <string>

namespace {

int g_failures = 0;
std::string g_root;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

aquascope::script::FetchResponse MockFetch(const std::string&) {
  aquascope::script::FetchResponse response;
  response.status_code = 200;
  response.headers["content-type"] = "text/plain";
  response.body = "mock-body";
  return response;
}

bool HasLog(const aquascope::script::ScriptResult& result, const std::string& text) {
  for (const std::string& line : result.logs) {
    if (line.find(text) != std::string::npos) {
      return true;
    }
  }
  return false;
}

void TestLegacyScriptRunsUnchanged() {
  const std::string source = R"(
async function onRequest() {
    const fetchResponse = await fetch('https://httpbin.org/anything');
    console.log(fetchResponse.headers['content-type']);
    console.log(await fetchResponse.text());
    return fetchResponse.body;
}
onRequest().then(response => { console.log('result', response); });
)";
  aquascope::script::ScriptLimits limits;
  limits.timeout_ms = 2000;
  aquascope::script::ScriptHost host(g_root, limits, MockFetch);
  const auto result = host.Run(source, "{}", nullptr);
  Check(result.ok, "legacy style script runs");
  Check(HasLog(result, "text/plain"), "fetch headers exposed");
  Check(HasLog(result, "mock-body"), "fetch body/text exposed");
  Check(HasLog(result, "result mock-body"), "promise chain completes");
}

void TestFileSandbox() {
  aquascope::script::ScriptHost host(g_root, {}, MockFetch);
  const auto write_read = host.Run(
      "File('data.txt').writeAsStringSync('hello');"
      "console.log(File('data.txt').readAsStringSync());"
      "console.log(String(File('data.txt').existsSync()));",
      "{}", nullptr);
  Check(write_read.ok, "sandbox file script runs");
  Check(HasLog(write_read, "hello"), "sandbox file read back");
  Check(HasLog(write_read, "true"), "sandbox file exists");

  const auto escape = host.Run(
      "File('../escape.txt').writeAsStringSync('x');", "{}", nullptr);
  Check(!escape.ok && escape.error.find("sandbox") != std::string::npos,
        "path traversal rejected");
  Check(!std::filesystem::exists(g_root + "/../escape.txt"),
        "traversal writes nothing outside sandbox");

  const auto secret = host.Run(
      "File('./ui_config.json').readAsStringSync();", "{}", nullptr);
  Check(!secret.ok && secret.error.find("sandbox") != std::string::npos,
        "script cannot read MCP token preferences through File");
  const auto ca = host.Run(
      "File('client_certificates/private.key').readAsStringSync();", "{}",
      nullptr);
  Check(!ca.ok && ca.error.find("sandbox") != std::string::npos,
        "script cannot read client certificate keys through File");
}

void TestMd5() {
  aquascope::script::ScriptHost host(g_root, {}, MockFetch);
  const auto result = host.Run("console.log(md5('abc'));", "{}", nullptr);
  Check(result.ok, "md5 script runs");
  Check(HasLog(result, "900150983cd24fb0d6963f7d28e17f72"), "md5 vector");
}

void TestTimeoutAndRecovery() {
  aquascope::script::ScriptLimits limits;
  limits.timeout_ms = 100;
  aquascope::script::ScriptHost host(g_root, limits, MockFetch);
  const auto timeout = host.Run("while (true) {}", "{}", nullptr);
  Check(!timeout.ok && timeout.timed_out, "infinite loop times out");
  const auto after = host.Run("console.log('alive');", "{}", nullptr);
  Check(after.ok && HasLog(after, "alive"), "host usable after timeout");

  const auto thrown = host.Run("throw new Error('boom');", "{}", nullptr);
  Check(!thrown.ok && thrown.error.find("boom") != std::string::npos,
        "script exception reported");
}

void TestCancel() {
  aquascope::script::ScriptLimits limits;
  limits.timeout_ms = 5000;
  aquascope::script::ScriptHost host(g_root, limits, MockFetch);
  std::atomic<bool> cancel{true};
  const auto result = host.Run("while (true) {}", "{}", &cancel);
  Check(!result.ok && result.cancelled, "cancel stops script");
}

void TestPromiseMicrotasks() {
  aquascope::script::ScriptHost host(g_root, {}, MockFetch);
  const auto result =
      host.Run("Promise.resolve(42).then(v => console.log(v));", "{}", nullptr);
  Check(result.ok && HasLog(result, "42"), "microtask executed");
}

void TestEnvironmentRecycle() {
  aquascope::script::ScriptHost host(g_root, {}, MockFetch);
  for (int index = 0; index < 20; ++index) {
    const auto result = host.Run("console.log('cycle');", "{}", nullptr);
    Check(result.ok, "environment recreated cleanly");
  }
}

}  // namespace

int main() {
  g_root = (std::filesystem::temp_directory_path() / "aquascope_script_probe").string();
  std::error_code error;
  std::filesystem::remove_all(g_root, error);
  std::filesystem::create_directories(g_root, error);

  TestLegacyScriptRunsUnchanged();
  TestFileSandbox();
  TestMd5();
  TestTimeoutAndRecovery();
  TestCancel();
  TestPromiseMicrotasks();
  TestEnvironmentRecycle();

  std::filesystem::remove_all(g_root, error);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d script check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Script host checks passed\n");
  return 0;
}