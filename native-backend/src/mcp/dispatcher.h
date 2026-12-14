#ifndef AQUASCOPE_MCP_DISPATCHER_H
#define AQUASCOPE_MCP_DISPATCHER_H

#include <functional>
#include <string>

#include "../capture/body_store.h"
#include "../capture/favorites.h"
#include "../capture/materialize.h"
#include "../query/capture_index.h"
#include "../query/search.h"
#include "../tools/http_client.h"
#include "../runtime/app_services.h"
#include "../tools/replay.h"
#include "rules.h"

namespace aquascope::mcp {

struct McpCallResult {
  bool ok = false;
  bool implemented = true;
  std::string result_json;
  std::string error;
  // Optional machine-readable error context (for example current_revision).
  std::string details_json;
};

struct McpContext {
  query::CaptureIndex* index = nullptr;
  capture::BodyStore* bodies = nullptr;
  capture::HistoryCoordinator* history = nullptr;
  tools::ReplayManager* replay = nullptr;
  RuleService* rules = nullptr;
  capture::FavoriteStore* favorites = nullptr;
  runtime::AppServices* app = nullptr;
  std::string ca_directory;
  std::string ca_pem;
  // When true (the secure default), raw body/frame bytes are not exposed and
  // NativeBackend redacts structured tool output. Direct dispatcher tests may
  // inspect bytes with this set false, but production keeps it true unless the
  // user explicitly disables MCP content redaction in the app.
  bool redact_content = true;
  std::function<std::string()> proxy_status;
  std::function<McpCallResult(const std::string&, const std::string&)> runtime_action;
  std::function<McpCallResult(const std::string&, const std::string&)> invoke;
  // Audit receives only tool name and outcome; tokens and arguments stay private.
  std::function<void(const std::string&, bool)> audit;
};

McpCallResult DispatchTool(const std::string& name,
                           const std::string& arguments_json,
                           McpContext& context);
McpCallResult AnnotateRuleResult(McpCallResult result, int64_t revision);

}  // namespace aquascope::mcp

#endif
