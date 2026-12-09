#include "script_console.h"

#include <cstdio>
#include <filesystem>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

}  // namespace

int main() {
  const std::string root =
      (std::filesystem::temp_directory_path() / "aquascope_script_console")
          .string();
  std::filesystem::create_directories(root);
  const auto result = aquascope::tools::RunScriptConsole(
      "console.log('console-ok'); 'console-result';", root, 2000);
  Check(result.ok, "script console runs");
  Check(result.output.find("console-result") != std::string::npos,
        "script console output");
  bool saw_log = false;
  for (const auto& log : result.logs) {
    if (log.find("console-ok") != std::string::npos) {
      saw_log = true;
    }
  }
  Check(saw_log, "script console logs captured");
  const auto timeout = aquascope::tools::RunScriptConsole(
      "while (true) {}", root, 50);
  Check(!timeout.ok && timeout.timed_out, "script console timeout");
  std::error_code code;
  std::filesystem::remove_all(root, code);
  if (g_failures != 0) {
    std::fprintf(stderr, "%d script console check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Script console checks passed\n");
  return 0;
}