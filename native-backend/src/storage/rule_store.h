#ifndef AQUASCOPE_STORAGE_RULE_STORE_H
#define AQUASCOPE_STORAGE_RULE_STORE_H

#include <functional>
#include <string>
#include <utility>
#include <vector>

#include "json_value.h"

namespace aquascope::storage {

enum class RuleLayout { kSet = 0, kList = 1 };

struct RuleIssue {
  int index = 0;
  std::string code;
  std::string detail;
};

struct RuleDocument {
  bool ok = false;
  std::string error;
  RuleLayout layout = RuleLayout::kSet;
  std::string items_key = "list";
  bool enabled = false;
  json::Value items = json::Value::Array();
  std::vector<std::pair<std::string, json::Value>> extras;
  std::vector<RuleIssue> issues;
  std::vector<std::string> unknown_keys;
};

RuleDocument LoadRuleDocument(
    const std::string& text, RuleLayout layout, const std::string& items_key,
    const std::vector<std::string>& required_item_fields,
    const std::vector<std::string>& extra_keys = {});

std::string SerializeRuleDocument(const RuleDocument& document);

struct SidecarPlan {
  bool ok = false;
  std::string error;
  std::string sidecar_relative;
  std::string sidecar_content;
  std::string index_json;
};

SidecarPlan PlanSidecarCommit(const std::string& index_json,
                              const std::string& items_key, int item_index,
                              const std::string& sidecar_dir,
                              const std::string& item_id,
                              const std::string& sidecar_content,
                              const std::string& reference_field);

struct CertEntryCheck {
  std::string id;
  bool ok = false;
  bool missing_cert = false;
  bool missing_key = false;
  std::string cert_sha256;
  std::string key_sha256;
  std::string error;
};

struct CertIndexCheck {
  bool ok = false;
  std::string error;
  bool enabled = false;
  std::vector<CertEntryCheck> entries;
};

using FileReader = std::function<bool(const std::string&, std::string*)>;

// Stable identity for the five MCP rule documents (block, breakpoint, map,
// rewrite, script). The id is object identity only: it never takes part in
// matching, priority or sidecar naming, and the array order stays the only
// priority source.
std::string RuleIdPrefix(const std::string& kind);
bool IsRuleId(const std::string& kind, const std::string& id);
// Deterministic payload source for tests; an empty function restores
// RAND_bytes. A source must return 32 lowercase hex characters.
using RuleIdSource = std::function<std::string()>;
void SetRuleIdSourceForTest(RuleIdSource source);
std::string NewRuleId(const std::string& kind);

CertIndexCheck CheckCertificateIndex(const std::string& index_json,
                                     const std::string& base_dir,
                                     const FileReader& reader);

}  // namespace aquascope::storage

#endif