#include "rule_store.h"

#include <openssl/rand.h>

#include <cctype>
#include <set>
#include <stdexcept>

#include "sha256.h"

namespace aquascope::storage {
namespace {

RuleIdSource& TestRuleIdSource() {
  static RuleIdSource source;
  return source;
}

bool IsLowerHex32(const std::string& text) {
  if (text.size() != 32) {
    return false;
  }
  for (const char ch : text) {
    if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) {
      return false;
    }
  }
  return true;
}

bool IsSafeIdentifier(const std::string& value, std::size_t max_length) {
  if (value.empty() || value.size() > max_length) {
    return false;
  }
  for (const char ch : value) {
    const unsigned char uch = static_cast<unsigned char>(ch);
    if (!(std::isalnum(uch) || ch == '_' || ch == '-' || ch == '.')) {
      return false;
    }
  }
  return value != "." && value != "..";
}

bool IsSafeRelativeDir(const std::string& value) {
  if (value.empty() || value.find('\\') != std::string::npos) {
    return false;
  }
  std::size_t start = 0;
  while (start <= value.size()) {
    const std::size_t end = value.find('/', start);
    const std::string part =
        value.substr(start, end == std::string::npos ? std::string::npos
                                                     : end - start);
    if (part == ".." || part == "~") {
      return false;
    }
    if (end == std::string::npos) {
      break;
    }
    start = end + 1;
  }
  return true;
}

bool ValidItem(const json::Value& item,
               const std::vector<std::string>& required_fields) {
  if (!item.IsObject()) {
    return false;
  }
  for (const std::string& field : required_fields) {
    const json::Value* value = item.Find(field);
    if (value == nullptr || !value->IsString() || value->string_value.empty()) {
      return false;
    }
  }
  return true;
}

}  // namespace

std::string RuleIdPrefix(const std::string& kind) {
  if (kind == "block") return "blk";
  if (kind == "breakpoint") return "bkp";
  if (kind == "map") return "map";
  if (kind == "rewrite") return "rwt";
  if (kind == "script") return "scr";
  if (kind == "surge") return "srg";
  if (kind == "plugin") return "plg";
  return std::string();
}

bool IsRuleId(const std::string& kind, const std::string& id) {
  const std::string prefix = RuleIdPrefix(kind);
  if (prefix.empty() || id.size() != prefix.size() + 33) {
    return false;
  }
  if (id.compare(0, prefix.size(), prefix) != 0 || id[prefix.size()] != '_') {
    return false;
  }
  return IsLowerHex32(id.substr(prefix.size() + 1));
}

void SetRuleIdSourceForTest(RuleIdSource source) {
  TestRuleIdSource() = std::move(source);
}

std::string NewRuleId(const std::string& kind) {
  const std::string prefix = RuleIdPrefix(kind);
  if (prefix.empty()) {
    throw std::runtime_error("unknown_rule_kind");
  }
  std::string payload;
  if (const RuleIdSource& source = TestRuleIdSource(); source) {
    payload = source();
  }
  if (payload.empty()) {
    unsigned char bytes[16];
    if (RAND_bytes(bytes, sizeof(bytes)) != 1) {
      throw std::runtime_error("secure_random_failed");
    }
    static const char* hex = "0123456789abcdef";
    payload.reserve(32);
    for (const auto byte : bytes) {
      payload += hex[byte >> 4];
      payload += hex[byte & 15];
    }
  }
  if (!IsLowerHex32(payload)) {
    throw std::runtime_error("invalid_rule_id_source");
  }
  return prefix + "_" + payload;
}

RuleDocument LoadRuleDocument(
    const std::string& text, RuleLayout layout, const std::string& items_key,
    const std::vector<std::string>& required_item_fields,
    const std::vector<std::string>& extra_keys) {
  RuleDocument document;
  document.layout = layout;
  document.items_key = items_key;

  json::Value source;
  const json::ParseResult parsed = json::Parse(text, &source);
  if (!parsed.ok) {
    document.error = parsed.error;
    return document;
  }

  json::Value items = json::Value::Array();
  if (layout == RuleLayout::kList) {
    if (!source.IsArray()) {
      document.error = "ruleset_not_array";
      return document;
    }
    items = source;
    document.enabled = true;
  } else {
    if (!source.IsObject()) {
      document.error = "ruleset_not_object";
      return document;
    }
    const json::Value* enabled = source.Find("enabled");
    document.enabled = enabled != nullptr && enabled->AsBool(false);
    const json::Value* list = source.Find(items_key);
    if (list != nullptr) {
      if (!list->IsArray()) {
        document.error = "ruleset_items_not_array";
        return document;
      }
      items = *list;
    }
    for (const std::string& key : extra_keys) {
      const json::Value* extra = source.Find(key);
      document.extras.emplace_back(key, extra != nullptr ? *extra
                                                         : json::Value::Array());
    }
  }

  json::Value accepted = json::Value::Array();
  int index = 0;
  for (const json::Value& item : items.array) {
    if (ValidItem(item, required_item_fields)) {
      accepted.Push(item);
    } else {
      RuleIssue issue;
      issue.index = index;
      if (!item.IsObject()) {
        issue.code = "invalid_item";
        issue.detail = "item_not_object";
      } else {
        issue.code = "missing_field";
        for (const std::string& field : required_item_fields) {
          const json::Value* value = item.Find(field);
          if (value == nullptr || !value->IsString() ||
              value->string_value.empty()) {
            issue.detail = field;
            break;
          }
        }
      }
      document.issues.push_back(std::move(issue));
    }
    ++index;
  }
  document.items = std::move(accepted);

  if (layout == RuleLayout::kSet) {
    std::set<std::string> known = {"enabled", items_key};
    for (const std::string& key : extra_keys) {
      known.insert(key);
    }
    for (const auto& entry : source.object) {
      if (known.count(entry.first) == 0) {
        document.unknown_keys.push_back(entry.first);
      }
    }
  }

  document.ok = true;
  return document;
}

std::string SerializeRuleDocument(const RuleDocument& document) {
  if (document.layout == RuleLayout::kList) {
    return json::Serialize(document.items);
  }
  json::Value root = json::Value::Object();
  root.Set("enabled", json::Value::Bool(document.enabled));
  root.Set(document.items_key, document.items);
  for (const auto& extra : document.extras) {
    root.Set(extra.first, extra.second);
  }
  return json::Serialize(root);
}

SidecarPlan PlanSidecarCommit(const std::string& index_json,
                              const std::string& items_key, int item_index,
                              const std::string& sidecar_dir,
                              const std::string& item_id,
                              const std::string& sidecar_content,
                              const std::string& reference_field) {
  SidecarPlan plan;
  if (!IsSafeRelativeDir(sidecar_dir) || !IsSafeIdentifier(item_id, 64) ||
      reference_field.empty()) {
    plan.error = "invalid_arguments";
    return plan;
  }
  json::Value index;
  const json::ParseResult parsed = json::Parse(index_json, &index);
  if (!parsed.ok || !index.IsObject()) {
    plan.error = parsed.ok ? "index_not_object" : parsed.error;
    return plan;
  }
  json::Value* items = index.Find(items_key);
  if (items == nullptr || !items->IsArray() || item_index < 0 ||
      static_cast<std::size_t>(item_index) >= items->array.size()) {
    plan.error = "item_index_out_of_range";
    return plan;
  }
  if (!items->array[item_index].IsObject()) {
    plan.error = "item_not_object";
    return plan;
  }

  const std::string hash = crypto::Sha256Hex(sidecar_content).substr(0, 16);
  const std::string relative = sidecar_dir + "/" + item_id + "." + hash + ".json";
  items->array[item_index].Set(reference_field, json::Value::String(relative));

  plan.ok = true;
  plan.sidecar_relative = relative;
  plan.sidecar_content = sidecar_content;
  plan.index_json = json::Serialize(index);
  return plan;
}

CertIndexCheck CheckCertificateIndex(const std::string& index_json,
                                     const std::string& base_dir,
                                     const FileReader& reader) {
  CertIndexCheck result;
  if (!reader) {
    result.error = "missing_reader";
    return result;
  }
  json::Value source;
  const json::ParseResult parsed = json::Parse(index_json, &source);
  if (!parsed.ok) {
    result.error = parsed.error;
    return result;
  }
  if (!source.IsObject()) {
    result.error = "index_not_object";
    return result;
  }
  const json::Value* enabled = source.Find("enabled");
  result.enabled = enabled == nullptr || enabled->AsBool(true);
  const json::Value* list = source.Find("list");
  if (list == nullptr) {
    result.ok = true;
    return result;
  }
  if (!list->IsArray()) {
    result.error = "index_list_not_array";
    return result;
  }

  for (const json::Value& item : list->array) {
    CertEntryCheck entry;
    const json::Value* id = item.Find("id");
    if (id == nullptr || !id->IsString() || id->string_value.empty()) {
      entry.error = "missing_id";
      result.entries.push_back(std::move(entry));
      continue;
    }
    entry.id = id->string_value;
    if (!IsSafeIdentifier(entry.id, 64)) {
      entry.error = "invalid_id";
      result.entries.push_back(std::move(entry));
      continue;
    }

    const std::string cert_path = base_dir + "/client_certificates/" + entry.id + ".crt";
    const std::string key_path = base_dir + "/client_certificates/" + entry.id + ".key";
    std::string cert_bytes;
    std::string key_bytes;
    const bool has_cert = reader(cert_path, &cert_bytes);
    const bool has_key = reader(key_path, &key_bytes);
    entry.missing_cert = !has_cert;
    entry.missing_key = !has_key;
    if (has_cert) {
      entry.cert_sha256 = crypto::Sha256Hex(cert_bytes);
    }
    if (has_key) {
      entry.key_sha256 = crypto::Sha256Hex(key_bytes);
    }
    if (!has_cert) {
      entry.error = "missing_cert";
    } else if (!has_key) {
      entry.error = "missing_key";
    } else {
      entry.ok = true;
    }
    result.entries.push_back(std::move(entry));
  }

  result.ok = true;
  return result;
}

}  // namespace aquascope::storage