#include "script_console.h"

#include "../script/host.h"

namespace aquascope::tools {

ScriptConsoleResult RunScriptConsole(const std::string& source,
                                     const std::string& sandbox_root,
                                     uint32_t timeout_ms) {
  ScriptConsoleResult result;
  aquascope::script::ScriptLimits limits;
  limits.timeout_ms = timeout_ms;
  aquascope::script::ScriptHost host(sandbox_root, limits);
  const aquascope::script::ScriptResult run = host.Run(source, "{}");
  result.ok = run.ok;
  result.timed_out = run.timed_out;
  result.cancelled = run.cancelled;
  result.output = run.output;
  result.logs = run.logs;
  result.error = run.error;
  return result;
}

}  // namespace aquascope::tools