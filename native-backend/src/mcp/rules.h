#ifndef AQUASCOPE_MCP_RULES_H
#define AQUASCOPE_MCP_RULES_H

#include <functional>
#include <map>
#include <string>
#include <utility>

#include "../script/remote_loader.h"
#include "../storage/json_value.h"

namespace aquascope::mcp {

struct RuleResult {
  bool ok = false;
  std::string error;
  std::string json;
  // Machine-readable error context: rejected batch targets, limits and the
  // per-target reason. Serialized as the MCP structuredContent block.
  std::string details_json;
};

class RuleService {
 public:
  RuleService();
  json::Value State() const;
  bool LoadState(const json::Value& state);

  void set_revision(int64_t revision) { revision_ = revision; }
  int64_t revision() const { return revision_; }
  static bool ParseRevision(const json::Value& args, int64_t* revision);

  // Injected public-only transport for `remote_url` script pulls. Without it
  // the rule still saves and reports remote_source_unavailable, so offline
  // clients and unit tests never depend on the network.
  void SetRemoteFetcher(script::RemoteScriptFetcher fetcher) {
    remote_fetcher_ = std::move(fetcher);
  }
  // Deterministic clock for tests around the remote cache lifetime.
  void SetNowForTest(std::function<int64_t()> now) { now_ = std::move(now); }

  RuleResult ListRules() const;
  RuleResult ListHosts() const;
  RuleResult Create(const std::string& kind, const json::Value& args);
  RuleResult Remove(const std::string& kind, const json::Value& args);
  RuleResult Update(const std::string& kind, const json::Value& args);
  RuleResult RewriteDetail(const json::Value& args) const;
  RuleResult ScriptDetail(const json::Value& args) const;
  std::string ScriptTemplate() const;

  RuleResult AddHost(const json::Value& args);
  RuleResult RemoveHost(const json::Value& args);
  RuleResult SetHostsEnabled(const json::Value& args);

  // Bulk enable/disable over an explicit target selection. The whole batch is
  // validated before anything is written: either every target changes or the
  // call fails and leaves the documents untouched.
  RuleResult SetRulesEnabled(const json::Value& args);
  // Stable reorder inside one rule category. Rule order is first-match-wins
  // for block/map/rewrite/script, so this is a priority change, not a view.
  RuleResult SortRules(const json::Value& args);

  const json::Value& document(const std::string& kind) const;

 private:
  bool FindRule(const std::string& kind, const std::string& id,
                int64_t* index) const;
  bool FindRuleAcrossKinds(const std::string& id, std::string* kind,
                           int64_t* index) const;
  // Pulls and caches `remote_url` for a script rule. Failures are recorded on
  // the rule (remoteError) and never fail the write itself.
  void SyncRemoteScript(json::Value* item, const json::Value& args,
                        int64_t previous_fetched_at_ms,
                        const std::string& previous_url,
                        const std::string& previous_script);
  int64_t NowMs() const;
  json::Value* Item(const std::string& kind, int64_t index);
  const json::Value* Item(const std::string& kind, int64_t index) const;
  // Dual-track addressing: an id wins over an index, and both must agree when
  // a caller sends them together.
  bool ResolveRuleIndex(const std::string& kind, const json::Value& args,
                        int64_t* index, std::string* error) const;

  std::map<std::string, json::Value> documents_;
  json::Value hosts_;
  int64_t revision_ = 0;
  script::RemoteScriptFetcher remote_fetcher_;
  std::function<int64_t()> now_;
};

}  // namespace aquascope::mcp

#endif
