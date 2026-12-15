#include "surface.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <random>
#include <sstream>

#include "../storage/json_value.h"

namespace aquascope::mcp {
namespace {

const std::vector<McpToolInfo> kTools = {
    {"add_favorite", false},
    {"add_host", false},
    {"clear_session", true},
    {"create_block", false},
    {"create_breakpoint", false},
    {"create_map_local", false},
    {"create_plugin", false},
    {"create_redirect", false},
    {"create_rewrite", false},
    {"create_script", false},
    {"create_surge_rule", false},
    {"enable_ssl_proxying", true},
    {"export_flow_curl", false},
    {"generate_code", false},
    {"get_certificate_status", false},
    {"get_flow_body", false},
    {"get_flow_detail", false},
    {"get_flow_messages", false},
    {"get_proxy_status", false},
    {"get_rewrite_detail", false},
    {"get_script_detail", false},
    {"get_script_template", false},
    {"get_ssl_proxying_list", false},
    {"list_flows", false},
    {"list_histories", false},
    {"list_hosts", false},
    {"list_rules", false},
    {"remove_block", true},
    {"remove_breakpoint", true},
    {"remove_host", true},
    {"remove_map_rule", true},
    {"remove_plugin", true},
    {"remove_rewrite_rule", true},
    {"remove_script", true},
    {"remove_surge_rule", true},
    {"replay_flow", false},
    {"search_flows", false},
    {"send_request", false},
    {"set_hosts_enabled", false},
    {"set_rules_enabled", false},
    {"set_system_proxy", true},
    {"sort_rules", false},
    {"toggle_recording", true},
    {"update_block", false},
    {"update_breakpoint", false},
    {"update_map_local", false},
    {"update_plugin", false},
    {"update_redirect", false},
    {"update_rewrite", false},
    {"update_script", false},
    {"update_surge_rule", false},
};

const char* kSetupShell = "/mcp/setup.sh";
const char* kSetupPowershell = "/mcp/setup.ps1";

std::string ErrorBody(const json::Value& id, int code,
                      const std::string& message) {
  json::Value error = json::Value::Object();
  error.Set("code", json::Value::Integer(code));
  error.Set("message", json::Value::String(message));
  json::Value response = json::Value::Object();
  response.Set("jsonrpc", json::Value::String("2.0"));
  response.Set("id", id);
  response.Set("error", error);
  return json::Serialize(response);
}

json::Value SchemaString(bool non_empty = false) {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("string"));
  if (non_empty) field.Set("minLength", json::Value::Integer(1));
  return field;
}

json::Value SchemaBool() {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("boolean"));
  return field;
}

json::Value SchemaIndex(bool minimum = true) {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("integer"));
  if (minimum) field.Set("minimum", json::Value::Integer(0));
  return field;
}

// Stable rule identity: the three-letter kind prefix plus 128 random bits.
json::Value SchemaRuleId() {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("string"));
  field.Set("pattern", json::Value::String("^[a-z]{3}_[0-9a-f]{32}$"));
  return field;
}

json::Value SchemaEnum(const std::vector<const char*>& values) {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("string"));
  json::Value allowed = json::Value::Array();
  for (const char* value : values) allowed.Push(json::Value::String(value));
  field.Set("enum", std::move(allowed));
  return field;
}

// Batch selectors share the engine's cap so a schema-validated call can never
// trip the runtime limit after the client already confirmed the arguments.
json::Value SchemaTargetArray(const json::Value& items) {
  json::Value field = json::Value::Object();
  field.Set("type", json::Value::String("array"));
  field.Set("items", items);
  field.Set("minItems", json::Value::Integer(1));
  field.Set("maxItems", json::Value::Integer(200));
  return field;
}

json::Value SchemaRequired(const char* field) {
  json::Value entry = json::Value::Object();
  entry.Set("required", json::Value::Array());
  entry.Find("required")->array.push_back(json::Value::String(field));
  return entry;
}

json::Value RewriteValueProperties() {
  auto properties = json::Value::Object();
  for (const char* key : {"key", "value", "redirectUrl", "target_url",
                          "method", "path", "queryParam", "body", "bodyType",
                          "bodyFile"}) {
    properties.Set(key, SchemaString());
  }
  properties.Set("useRegex", SchemaBool());
  properties.Set("use_regex", SchemaBool());
  auto status = json::Value::Object();
  status.Set("type", json::Value::String("integer"));
  status.Set("minimum", json::Value::Integer(0));
  status.Set("maximum", json::Value::Integer(599));
  properties.Set("statusCode", status);
  properties.Set("status_code", status);
  auto headers = json::Value::Object();
  headers.Set("type", json::Value::String("object"));
  auto header_value = json::Value::Object();
  auto header_types = json::Value::Array();
  header_types.Push(json::Value::String("string"));
  header_types.Push(json::Value::String("array"));
  header_value.Set("type", std::move(header_types));
  header_value.Set("items", SchemaString());
  headers.Set("additionalProperties", std::move(header_value));
  properties.Set("headers", std::move(headers));
  return properties;
}

bool IsRuleToolName(const std::string& name) {
  static const std::vector<std::string> rule_tools = {
      "list_rules", "list_hosts", "get_rewrite_detail", "get_script_detail",
      "create_block", "update_block", "remove_block",
      "create_breakpoint", "update_breakpoint", "remove_breakpoint",
      "create_map_local", "update_map_local", "remove_map_rule",
      "create_rewrite", "update_rewrite", "create_redirect",
      "update_redirect", "remove_rewrite_rule",
      "create_script", "update_script", "remove_script",
      "create_surge_rule", "update_surge_rule", "remove_surge_rule",
      "create_plugin", "update_plugin", "remove_plugin",
      "add_host", "remove_host", "set_hosts_enabled",
      "set_rules_enabled", "sort_rules"};
  return std::find(rule_tools.begin(), rule_tools.end(), name) !=
         rule_tools.end();
}

bool RuleToolSchema(const std::string& name, json::Value* properties,
                    std::vector<std::string>* required,
                    json::Value* any_of) {
  if (!IsRuleToolName(name)) return false;
  // Rule schemas are tool-specific; do not leave contradictory generic types
  // from the historical shared table (notably urls/headers/operations).
  *properties = json::Value::Object();
  properties->Set("expected_revision", SchemaIndex());
  if (name == "list_rules" || name == "list_hosts") return true;

  if (name == "set_rules_enabled") {
    // One explicit selector is required; the runtime rejects a bare
    // {"enabled":false} instead of disabling every rule by accident.
    properties->Set("enabled", SchemaBool());
    required->push_back("enabled");
    properties->Set("kind", SchemaEnum(
                                {"block", "breakpoint", "map", "rewrite",
                                 "script", "surge", "plugin"}));
    properties->Set("ids", SchemaTargetArray(SchemaRuleId()));
    properties->Set("indices", SchemaTargetArray(SchemaIndex()));
    properties->Set("all", SchemaBool());
    any_of->Push(SchemaRequired("ids"));
    any_of->Push(SchemaRequired("indices"));
    any_of->Push(SchemaRequired("all"));
    return true;
  }
  if (name == "sort_rules") {
    properties->Set("kind", SchemaEnum(
                                {"block", "breakpoint", "map", "rewrite",
                                 "script", "surge", "plugin"}));
    required->push_back("kind");
    properties->Set("by", SchemaEnum({"name", "url", "enabled"}));
    required->push_back("by");
    properties->Set("order", SchemaEnum({"asc", "desc"}));
    return true;
  }
  if (name == "create_surge_rule" || name == "update_surge_rule" ||
      name == "remove_surge_rule") {
    const bool create = name == "create_surge_rule";
    const bool update = name == "update_surge_rule";
    if (update || name == "remove_surge_rule") {
      properties->Set("id", SchemaRuleId());
      properties->Set("index", SchemaIndex());
      any_of->Push(SchemaRequired("id"));
      any_of->Push(SchemaRequired("index"));
    }
    if (name == "remove_surge_rule") {
      properties->Set("enabled", SchemaBool());
      any_of->Push(SchemaRequired("enabled"));
    }
    if (update) properties->Set("target_index", SchemaIndex());
    if (create || update) {
      properties->Set("type", SchemaEnum(
                                  {"DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD",
                                   "IP-CIDR", "IP-CIDR6", "URL-REGEX",
                                   "USER-AGENT", "DEST-PORT", "FINAL"}));
      properties->Set("value", SchemaString());
      properties->Set("policy", SchemaEnum(
                                    {"DIRECT", "PROXY", "REJECT", "REJECT-DROP"}));
      properties->Set("name", SchemaString());
      properties->Set("enabled", SchemaBool());
      properties->Set("noResolve", SchemaBool());
      if (create) {
        required->push_back("type");
        required->push_back("value");
        required->push_back("policy");
      }
    }
    return true;
  }
  if (name == "create_plugin" || name == "update_plugin" ||
      name == "remove_plugin") {
    const bool create = name == "create_plugin";
    const bool update = name == "update_plugin";
    if (update || name == "remove_plugin") {
      properties->Set("id", SchemaRuleId());
      properties->Set("index", SchemaIndex());
      any_of->Push(SchemaRequired("id"));
      any_of->Push(SchemaRequired("index"));
    }
    if (name == "remove_plugin") {
      properties->Set("enabled", SchemaBool());
      any_of->Push(SchemaRequired("enabled"));
    }
    if (update) properties->Set("target_index", SchemaIndex());
    if (create || update) {
      properties->Set("name", SchemaString());
      properties->Set("description", SchemaString());
      properties->Set("module", SchemaString());
      auto files = json::Value::Object();
      files.Set("type", json::Value::String("object"));
      auto file_value = json::Value::Object();
      file_value.Set("type", json::Value::String("string"));
      files.Set("additionalProperties", std::move(file_value));
      properties->Set("files", std::move(files));
      properties->Set("enabled", SchemaBool());
      if (create) {
        required->push_back("name");
        required->push_back("module");
      }
    }
    return true;
  }

  const bool create = name.rfind("create_", 0) == 0 || name == "add_host";
  const bool update = name.rfind("update_", 0) == 0;
  const bool detail = name == "get_rewrite_detail" ||
                      name == "get_script_detail";
  const bool remove = name.rfind("remove_", 0) == 0;
  const bool host = name == "add_host" || name == "remove_host" ||
                    name == "set_hosts_enabled";
  if (update || detail) {
    // Dual-track addressing: the stable id is preferred, while the positional
    // index stays valid for every existing client.
    properties->Set("id", SchemaRuleId());
    properties->Set("index", SchemaIndex());
    any_of->Push(SchemaRequired("id"));
    any_of->Push(SchemaRequired("index"));
  }
  if (update && name != "update_hosts")
    properties->Set("target_index", SchemaIndex());
  if (remove && !host) {
    properties->Set("id", SchemaRuleId());
    properties->Set("index", SchemaIndex());
    properties->Set("enabled", SchemaBool());
    any_of->Push(SchemaRequired("id"));
    any_of->Push(SchemaRequired("index"));
    any_of->Push(SchemaRequired("enabled"));
  }

  if (host) {
    auto list = SchemaString();
    auto values = json::Value::Array();
    values.Push(json::Value::String("whitelist"));
    values.Push(json::Value::String("blacklist"));
    list.Set("enum", std::move(values));
    properties->Set("list", std::move(list));
    if (name != "set_hosts_enabled") {
      properties->Set("pattern", SchemaString(true));
      required->push_back("pattern");
    } else {
      properties->Set("enabled", SchemaBool());
      required->push_back("enabled");
    }
    return true;
  }

  const bool block = name.find("block") != std::string::npos;
  const bool breakpoint = name.find("breakpoint") != std::string::npos;
  const bool map = name.find("map_local") != std::string::npos ||
                   name == "remove_map_rule";
  const bool rewrite = name.find("rewrite") != std::string::npos ||
                       name.find("redirect") != std::string::npos;
  const bool script = name.find("script") != std::string::npos &&
                      name != "get_script_template";

  if (!script && (create || update)) {
    properties->Set("url", SchemaString(true));
    if (create) required->push_back("url");
  }
  if (!block && (create || update))
    properties->Set("name", SchemaString());
  if ((breakpoint || rewrite) && (create || update))
    properties->Set("method", SchemaString());
  if ((create || update) && (breakpoint || rewrite))
    properties->Set("enabled", SchemaBool());
  if (block && (create || update)) {
    auto type = SchemaString();
    auto values = json::Value::Array();
    values.Push(json::Value::String("blockRequest"));
    values.Push(json::Value::String("blockResponse"));
    type.Set("enum", std::move(values));
    properties->Set("type", std::move(type));
    properties->Set("enabled", SchemaBool());
  }
  if (breakpoint && (create || update)) {
    properties->Set("intercept_request", SchemaBool());
    properties->Set("intercept_response", SchemaBool());
    properties->Set("interceptRequest", SchemaBool());
    properties->Set("interceptResponse", SchemaBool());
    properties->Set("enabled", SchemaBool());
  }
  if (map && (create || update)) {
    auto status = json::Value::Object();
    status.Set("type", json::Value::String("integer"));
    status.Set("minimum", json::Value::Integer(100));
    status.Set("maximum", json::Value::Integer(599));
    properties->Set("status_code", std::move(status));
    auto headers = json::Value::Object();
    headers.Set("type", json::Value::String("object"));
    auto header_value = json::Value::Object();
    header_value.Set("type", json::Value::String("string"));
    headers.Set("additionalProperties", std::move(header_value));
    properties->Set("headers", std::move(headers));
    properties->Set("body", SchemaString());
    properties->Set("enabled", SchemaBool());
  }
  if (rewrite && (create || update)) {
    if (name != "create_rewrite") {
      properties->Set("target_url", SchemaString(true));
      if (create && name == "create_redirect")
        required->push_back("target_url");
    }
    if (name != "create_redirect") {
      auto type = SchemaString();
      auto values = json::Value::Array();
      for (const char* value : {"requestReplace", "responseReplace",
                                "requestUpdate", "responseUpdate", "redirect"})
        values.Push(json::Value::String(value));
      type.Set("enum", std::move(values));
      properties->Set("type", std::move(type));
    }
    if (name != "create_redirect") {
      auto operations = json::Value::Object();
      operations.Set("type", json::Value::String("array"));
      auto item = json::Value::Object();
      item.Set("type", json::Value::String("object"));
      item.Set("additionalProperties", json::Value::Bool(true));
      auto operation_properties = json::Value::Object();
      operation_properties.Set("type", SchemaString());
      operation_properties.Set("op", SchemaString());
      operation_properties.Set("enabled", SchemaBool());
      auto values_schema = json::Value::Object();
      values_schema.Set("type", json::Value::String("object"));
      values_schema.Set("properties", RewriteValueProperties());
      operation_properties.Set("values", std::move(values_schema));
      for (const auto& entry : RewriteValueProperties().object)
        operation_properties.Set(entry.first, entry.second);
      item.Set("properties", std::move(operation_properties));
      operations.Set("items", std::move(item));
      properties->Set("operations", std::move(operations));
    }
  }
  if (script && (create || update)) {
    auto urls = json::Value::Object();
    auto types = json::Value::Array();
    types.Push(json::Value::String("string"));
    types.Push(json::Value::String("array"));
    urls.Set("type", std::move(types));
    urls.Set("minLength", json::Value::Integer(1));
    urls.Set("minItems", json::Value::Integer(1));
    urls.Set("items", SchemaString(true));
    properties->Set("urls", std::move(urls));
    properties->Set("script", SchemaString());
    properties->Set("remote_url", SchemaString());
    properties->Set("remoteUrl", SchemaString());
    // Explicit re-pull of remote_url, bypassing the cache lifetime. The pull
    // itself is https-only, public-only, capped and non-fatal on failure.
    properties->Set("refresh", SchemaBool());
    properties->Set("enabled", SchemaBool());
    if (create) required->push_back("urls");
  }
  return true;
}

std::string ToolListBody(const json::Value& id) {
  json::Value tools = json::Value::Array();
  for (const auto& tool : kTools) {
    json::Value item = json::Value::Object();
    item.Set("name", json::Value::String(tool.name));
    item.Set("description", json::Value::String(tool.name));
    item.Set("confirmationRequired",
             json::Value::Bool(ToolRequiresConfirmation(tool.name)));
    auto schema=json::Value::Object();schema.Set("type",json::Value::String("object"));
    auto properties=json::Value::Object();
    for(const auto* name:{"url","method","body","name","type","replacement","pattern","query","target_url","script","token","file","language","direction","list","remoteUrl"}){auto field=json::Value::Object();field.Set("type",json::Value::String("string"));properties.Set(name,field);}
    for(const auto* name:{"id","recordId","index","limit","length","offset","start","count","nowMs","status_code","replayId"}){auto field=json::Value::Object();field.Set("type",json::Value::String("integer"));properties.Set(name,field);}
    if (tool.name == "add_favorite") {
      // The historical wire form is a JSON string; numeric ids are accepted
      // for clients generated from the former all-integer property table.
      auto id = json::Value::Object();
      auto types = json::Value::Array();
      types.Push(json::Value::String("string"));
      types.Push(json::Value::String("integer"));
      id.Set("type", std::move(types));
      properties.Set("id", id);
    }
    for(const auto* name:{"enabled","interceptRequest","interceptResponse","use_regex","confirm"}){auto field=json::Value::Object();field.Set("type",json::Value::String("boolean"));properties.Set(name,field);}
    for(const auto* name:{"headers","operations","urls","patterns"})properties.Set(name,json::Value::Object());
    std::vector<std::string> required;
    auto any_of = json::Value::Array();
    const bool rule_tool =
        RuleToolSchema(tool.name, &properties, &required, &any_of);
    if (!rule_tool) {
      // Non-rule tools retain the established shared property table.
    }
    schema.Set("properties",properties);
    if (!required.empty()) {
      auto required_json = json::Value::Array();
      for (const auto& name : required)
        required_json.Push(json::Value::String(name));
      schema.Set("required", std::move(required_json));
    }
    if (rule_tool && !any_of.array.empty())
      schema.Set("anyOf", std::move(any_of));
    schema.Set("additionalProperties",json::Value::Bool(true));item.Set("inputSchema",schema);
    tools.Push(item);
  }
  json::Value result = json::Value::Object();
  result.Set("tools", tools);
  json::Value response = json::Value::Object();
  response.Set("jsonrpc", json::Value::String("2.0"));
  response.Set("id", id);
  response.Set("result", result);
  return json::Serialize(response);
}

std::string ToolCallBody(const json::Value& id, const std::string& name) {
  const McpToolInfo* tool = FindTool(name);
  if (tool == nullptr) {
    return ErrorBody(id, -32602, "unknown_tool");
  }
  json::Value result = json::Value::Object();
  result.Set("tool", json::Value::String(name));
  result.Set("destructive", json::Value::Bool(tool->destructive));
  json::Value response = json::Value::Object();
  response.Set("jsonrpc", json::Value::String("2.0"));
  response.Set("id", id);
  response.Set("result", result);
  return json::Serialize(response);
}

std::string LowerKey(const std::string& name) {
  std::string lowered = name;
  for (char& ch : lowered) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return lowered;
}

bool IsSensitiveKey(const std::string& name,
                    const std::vector<std::string>& sensitive) {
  std::string lowered;
  for (char ch : LowerKey(name)) {
    if (ch != '_' && ch != '-') lowered.push_back(ch);
  }
  for (const auto& key : sensitive) {
    std::string candidate;
    for (char ch : LowerKey(key)) {
      if (ch != '_' && ch != '-') candidate.push_back(ch);
    }
    if (!candidate.empty() && lowered.size() >= candidate.size() &&
        lowered.compare(lowered.size() - candidate.size(), candidate.size(),
                        candidate) == 0)
      return true;
  }
  return false;
}

std::string RedactUrlUserInfo(const std::string& text) {
  std::string output = text;
  static const std::vector<std::string> kQueryKeys = {
      "access_token", "refresh_token", "token", "api_key", "apikey",
      "password", "secret", "signature"};
  for (const auto& key : kQueryKeys) {
    std::size_t position = 0;
    while ((position = output.find(key + "=", position)) !=
           std::string::npos) {
      const bool boundary =
          position == 0 || output[position - 1] == '?' ||
          output[position - 1] == '&';
      const std::size_t value_start = position + key.size() + 1;
      std::size_t value_end = output.find_first_of("&#\"' ", value_start);
      if (boundary && value_end != std::string::npos) {
        output.replace(value_start, value_end - value_start, "***");
        position = value_start + 3;
      } else if (boundary) {
        output.replace(value_start, std::string::npos, "***");
        break;
      } else {
        position = value_start;
      }
    }
  }
  std::size_t search_from = 0;
  while (true) {
    const std::size_t scheme = output.find("://", search_from);
    if (scheme == std::string::npos) break;
    const std::size_t authority_start = scheme + 3;
    std::size_t authority_end = output.find_first_of("/?#", authority_start);
    if (authority_end == std::string::npos) authority_end = output.size();
    const std::size_t at = output.find('@', authority_start);
    if (at == std::string::npos || at >= authority_end) {
      search_from = authority_start;
      continue;
    }
    output.replace(authority_start, at - authority_start, "***");
    search_from = authority_start + 4;
  }
  return output;
}

json::Value RedactValue(const json::Value& value,
                        const std::vector<std::string>& sensitive) {
  if (value.IsObject()) {
    const json::Value* name = value.Find("name");
    if (name == nullptr || !name->IsString()) name = value.Find("key");
    const json::Value* field_value = value.Find("value");
    if (name != nullptr && name->IsString() && field_value != nullptr &&
        IsSensitiveKey(name->string_value, sensitive)) {
      json::Value copy = value;
      copy.Set("value", json::Value::String("***"));
      return copy;
    }
    json::Value object = json::Value::Object();
    for (const auto& entry : value.object) {
      if (IsSensitiveKey(entry.first, sensitive)) {
        object.Set(entry.first, json::Value::String("***"));
      } else if (entry.second.IsString()) {
        object.Set(entry.first,
                   json::Value::String(
                       RedactUrlUserInfo(entry.second.string_value)));
      } else {
        object.Set(entry.first, RedactValue(entry.second, sensitive));
      }
    }
    return object;
  }
  if (value.IsArray()) {
    json::Value array = json::Value::Array();
    for (const auto& item : value.array) array.Push(RedactValue(item, sensitive));
    return array;
  }
  return value;
}

}  // namespace

const std::vector<McpToolInfo>& Tools() { return kTools; }

const McpToolInfo* FindTool(const std::string& name) {
  for (const auto& tool : kTools) {
    if (tool.name == name) {
      return &tool;
    }
  }
  return nullptr;
}

bool IsRuleTool(const std::string& name) { return IsRuleToolName(name); }

bool ToolRequiresConfirmation(const std::string& name) {
  static const std::vector<std::string> confirmed = {
      "clear_session", "enable_ssl_proxying", "remove_block",
      "remove_breakpoint", "remove_host", "remove_map_rule",
      "remove_plugin", "remove_rewrite_rule", "remove_script",
      "remove_surge_rule", "replay_flow",
      "send_request", "set_system_proxy", "toggle_recording"};
  return std::find(confirmed.begin(), confirmed.end(), name) != confirmed.end();
}

AuthResult AuthLimiter::Authenticate(const std::string& authorization_header,
                                     const AuthConfig& config,
                                     int64_t now_ms) {
  AuthResult result;
  if (!config.required) {
    result.status = AuthStatus::kAuthorized;
    return result;
  }
  if (now_ms < lockout_until_) {
    result.status = AuthStatus::kRateLimited;
    result.retry_after_seconds =
        static_cast<int>((lockout_until_ - now_ms + 999) / 1000);
    return result;
  }
  if (!config.token.empty() &&
      authorization_header == "Bearer " + config.token) {
    failures_ = 0;
    result.status = AuthStatus::kAuthorized;
    return result;
  }
  ++failures_;
  result.status = AuthStatus::kUnauthorized;
  result.www_authenticate = "Bearer";
  if (failures_ >= kMaxFailures) {
    lockout_until_ = now_ms + kLockoutMs;
    failures_ = 0;
    result.status = AuthStatus::kRateLimited;
    result.retry_after_seconds = static_cast<int>(kLockoutMs / 1000);
  }
  return result;
}

void AuthLimiter::Reset() {
  failures_ = 0;
  lockout_until_ = 0;
}

std::string GenerateToken(uint64_t seed, int64_t now_ms) {
  std::mt19937_64 generator(seed ^ static_cast<uint64_t>(now_ms));
  static const char* kHex = "0123456789abcdef";
  std::string token;
  token.reserve(48);
  for (int index = 0; index < 24; ++index) {
    const unsigned char value = static_cast<unsigned char>(generator() & 0xff);
    token.push_back(kHex[value >> 4]);
    token.push_back(kHex[value & 0x0f]);
  }
  return token;
}

Response Handle(const Request& request, const AuthConfig& config,
                AuthLimiter* limiter, int64_t now_ms) {
  Response response;
  if (request.path != "/mcp" && request.path != kSetupShell &&
      request.path != kSetupPowershell) {
    response.status = 404;
    response.body = "not_found";
    return response;
  }
  if (limiter == nullptr) {
    AuthLimiter local;
    const AuthResult auth = local.Authenticate(request.authorization, config,
                                               now_ms);
    if (auth.status != AuthStatus::kAuthorized) {
      response.status =
          auth.status == AuthStatus::kRateLimited ? 429 : 401;
      response.www_authenticate = auth.www_authenticate;
      response.body.clear();
      return response;
    }
  } else {
    const AuthResult auth =
        limiter->Authenticate(request.authorization, config, now_ms);
    if (auth.status != AuthStatus::kAuthorized) {
      response.status = auth.status == AuthStatus::kRateLimited ? 429 : 401;
      response.www_authenticate = auth.www_authenticate;
      if (auth.retry_after_seconds > 0) {
        response.retry_after = std::to_string(auth.retry_after_seconds);
      }
      response.body.clear();
      return response;
    }
  }
  if (request.path != "/mcp") {
    response.status = 200;
    response.body = request.path == kSetupShell ? "#!/bin/sh\n"
                                                 : "# powershell setup\n";
    return response;
  }
  if (request.method != "POST") {
    response.status = 405;
    response.body = "method_not_allowed";
    return response;
  }
  json::Value document;
  const json::ParseResult parsed = json::Parse(request.body, &document);
  if (!parsed.ok || !document.IsObject()) {
    response.status = 200;
    response.body = ErrorBody(json::Value::Null(), -32700, "parse_error");
    return response;
  }
  const json::Value* method = document.Find("method");
  const json::Value* id = document.Find("id");
  const json::Value request_id = id ? *id : json::Value::Null();
  const std::string method_name = method != nullptr ? method->AsString("") : "";
  if (method_name == "initialize") {
    json::Value result = json::Value::Object();
    result.Set("protocolVersion", json::Value::String("2024-11-05"));
    auto capabilities=json::Value::Object();capabilities.Set("tools",json::Value::Object());result.Set("capabilities",capabilities);
    auto info=json::Value::Object();info.Set("name",json::Value::String("Aquascope Native"));info.Set("version",json::Value::String("2.0.0"));result.Set("serverInfo",info);
    json::Value response_value = json::Value::Object();
    response_value.Set("jsonrpc", json::Value::String("2.0"));
    response_value.Set("id", request_id);
    response_value.Set("result", result);
    response.body = json::Serialize(response_value);
    return response;
  }
  if (id == nullptr && method_name.rfind("notifications/",0)==0) { response.status=202;response.body.clear();return response; }
  if (method_name == "ping") { auto reply=json::Value::Object();reply.Set("jsonrpc",json::Value::String("2.0"));reply.Set("id",request_id);reply.Set("result",json::Value::Object());response.body=json::Serialize(reply);return response; }
  if (method_name == "tools/list") {
    response.body = ToolListBody(request_id);
    return response;
  }
  if (method_name == "tools/call") {
    const json::Value* params = document.Find("params");
    const json::Value* name = params != nullptr ? params->Find("name") : nullptr;
    response.body =
        ToolCallBody(request_id, name != nullptr ? name->AsString("") : "");
    return response;
  }
  response.body = ErrorBody(request_id, -32601, "method_not_found");
  return response;
}

std::string RedactJsonPayload(const std::string& json,
                              const std::vector<std::string>& sensitive_keys) {
  json::Value document;
  if (!json::Parse(json, &document).ok) {
    return json;
  }
  return json::Serialize(RedactValue(document, sensitive_keys));
}

const char* ServerStateString(ServerState state) {
  switch (state) {
    case ServerState::kStopped:
      return "stopped";
    case ServerState::kStarting:
      return "starting";
    case ServerState::kRunning:
      return "running";
    case ServerState::kStopping:
      return "stopping";
    case ServerState::kFailed:
      return "failed";
    default:
      return "unknown";
  }
}

bool ServerStateMachine::Start() {
  if (state_ != ServerState::kStopped) {
    return false;
  }
  state_ = ServerState::kStarting;
  state_ = ServerState::kRunning;
  error_.clear();
  return true;
}

bool ServerStateMachine::Stop() {
  if (state_ == ServerState::kStopped) {
    return false;
  }
  state_ = ServerState::kStopping;
  port_released_ = true;
  state_ = ServerState::kStopped;
  return true;
}

bool ServerStateMachine::Fail(const std::string& error) {
  if (state_ == ServerState::kFailed) {
    return false;
  }
  error_ = error;
  state_ = ServerState::kFailed;
  return true;
}

bool ServerStateMachine::Reconfigure(const std::string& endpoint) {
  if (state_ != ServerState::kRunning) {
    return false;
  }
  previous_endpoint_ = endpoint_;
  state_ = ServerState::kStopping;
  port_released_ = true;
  state_ = ServerState::kStarting;
  endpoint_ = endpoint;
  state_ = ServerState::kRunning;
  return true;
}

}  // namespace aquascope::mcp