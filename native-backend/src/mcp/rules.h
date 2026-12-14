#ifndef AQUASCOPE_MCP_RULES_H
#define AQUASCOPE_MCP_RULES_H

#include <map>
#include <string>

#include "../storage/json_value.h"

namespace aquascope::mcp {

struct RuleResult {
  bool ok = false;
  std::string error;
  std::string json;
};

class RuleService {
 public:
  RuleService();
  json::Value State() const;
  bool LoadState(const json::Value& state);

  void set_revision(int64_t revision) { revision_ = revision; }
  int64_t revision() const { return revision_; }
  static bool ParseRevision(const json::Value& args, int64_t* revision);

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

  const json::Value& document(const std::string& kind) const;

 private:
  json::Value* Item(const std::string& kind, int64_t index);
  const json::Value* Item(const std::string& kind, int64_t index) const;
  // Dual-track addressing: an id wins over an index, and both must agree when
  // a caller sends them together.
  bool ResolveRuleIndex(const std::string& kind, const json::Value& args,
                        int64_t* index, std::string* error) const;

  std::map<std::string, json::Value> documents_;
  json::Value hosts_;
  int64_t revision_ = 0;
};

}  // namespace aquascope::mcp

#endif
