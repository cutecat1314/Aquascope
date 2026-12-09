#ifndef AQUASCOPE_TOOLS_SCRIPT_CONSOLE_H
#define AQUASCOPE_TOOLS_SCRIPT_CONSOLE_H

#include <cstdint>
#include <string>
#include <vector>

namespace aquascope::tools {

struct ScriptConsoleResult {
  bool ok = false;
  bool timed_out = false;
  bool cancelled = false;
  std::string output;
  std::vector<std::string> logs;
  std::string error;
};

ScriptConsoleResult RunScriptConsole(const std::string& source,
                                     const std::string& sandbox_root,
                                     uint32_t timeout_ms = 2000);

}  // namespace aquascope::tools

#endif