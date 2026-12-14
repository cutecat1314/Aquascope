#include "rules.h"

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <exception>
#include <limits>
#include <utility>

#include "../storage/rule_store.h"

namespace aquascope::mcp {
namespace {

RuleResult Failure(const std::string& error) {
  RuleResult result;
  result.error = error;
  return result;
}

RuleResult Success(const std::string& json) {
  RuleResult result;
  result.ok = true;
  result.json = json;
  return result;
}

const json::Value* Get(const json::Value& value, const std::string& key) {
  return value.IsObject() ? value.Find(key) : nullptr;
}

bool Has(const json::Value& value, const std::string& key) {
  return Get(value, key) != nullptr;
}

bool IntegerValue(const json::Value& value, int64_t* out) {
  if (!value.IsNumber() || value.number_text.empty()) return false;
  const std::string& text = value.number_text;
  std::size_t position = 0;
  bool negative = false;
  if (text[position] == '-') {
    negative = true;
    if (++position == text.size()) return false;
  }
  if (text[position] == '+' ||
      (position == 0 && text[position] == '0' && position + 1 < text.size())) {
    return false;
  }
  uint64_t parsed = 0;
  const uint64_t limit = negative
      ? static_cast<uint64_t>(std::numeric_limits<int64_t>::max()) + 1
      : static_cast<uint64_t>(std::numeric_limits<int64_t>::max());
  for (; position < text.size(); ++position) {
    const char ch = text[position];
    if (ch < '0' || ch > '9') return false;
    const uint64_t digit = static_cast<uint64_t>(ch - '0');
    if (parsed > (limit - digit) / 10) return false;
    parsed = parsed * 10 + digit;
  }
  if (out != nullptr) {
    *out = negative && parsed == limit
        ? std::numeric_limits<int64_t>::min()
        : static_cast<int64_t>(negative ? -parsed : parsed);
  }
  return true;
}

bool CheckString(const json::Value& args, const char* key, bool* valid) {
  const json::Value* value = Get(args, key);
  if (value != nullptr && !value->IsString()) *valid = false;
  return true;
}

bool CheckBool(const json::Value& args, const char* key, bool* valid) {
  const json::Value* value = Get(args, key);
  if (value != nullptr && !value->IsBool()) *valid = false;
  return true;
}

bool CheckIndex(const json::Value& args, bool* valid) {
  const json::Value* value = Get(args, "index");
  if (value == nullptr) return true;  // Existing callers return invalid_index.
  int64_t index = -1;
  if (!IntegerValue(*value, &index)) *valid = false;
  // Negative integers retain invalid_index rather than becoming type errors.
  return true;
}

bool CheckRewriteFields(const json::Value& value) {
  for (const char* key : {"key", "value", "redirectUrl", "target_url",
                          "path", "queryParam", "body", "bodyType",
                          "bodyFile", "method"}) {
    if (const auto* field = Get(value, key);
        field != nullptr && !field->IsString()) {
      return false;
    }
  }
  for (const char* key : {"enabled", "useRegex", "use_regex"}) {
    if (const auto* field = Get(value, key);
        field != nullptr && !field->IsBool()) {
      return false;
    }
  }
  for (const char* key : {"statusCode", "status_code"}) {
    if (const auto* field = Get(value, key)) {
      int64_t status = 0;
      if (!IntegerValue(*field, &status) || status < 0 || status > 599)
        return false;
    }
  }
  if (const auto* headers = Get(value, "headers")) {
    if (!headers->IsObject()) return false;
    for (const auto& entry : headers->object) {
      if (entry.second.IsString()) continue;
      if (!entry.second.IsArray()) return false;
      for (const auto& header : entry.second.array)
        if (!header.IsString()) return false;
    }
  }
  return true;
}

bool CheckRewriteOperation(const json::Value& operation) {
  if (!operation.IsObject()) return false;
  if (!CheckRewriteFields(operation)) return false;
  for (const char* key : {"type", "op"}) {
    if (const auto* kind = Get(operation, key);
        kind != nullptr && !kind->IsString()) {
      return false;
    }
  }
  if (const auto* values = Get(operation, "values")) {
    if (!values->IsObject() || !CheckRewriteFields(*values)) return false;
  }
  return true;
}

bool ValidateRuleArguments(const std::string& operation,
                           const std::string& kind,
                           const json::Value& args) {
  bool valid = args.IsObject();
  const bool create = operation == "create";
  const bool update = operation == "update";
  const bool remove = operation == "remove";
  const bool detail = operation == "detail";
  if (create || update) {
    for (const char* key : {"url", "name", "method", "body", "type",
                            "target_url", "script", "remote_url",
                            "remoteUrl"}) {
      CheckString(args, key, &valid);
    }
    for (const char* key : {"enabled", "intercept_request",
                            "intercept_response", "interceptRequest",
                            "interceptResponse"}) {
      CheckBool(args, key, &valid);
    }
    if (const auto* a = Get(args, "intercept_request")) {
      if (const auto* b = Get(args, "interceptRequest");
          b != nullptr && a->IsBool() && b->IsBool() &&
          a->bool_value != b->bool_value) {
        valid = false;
      }
    }
    if (const auto* a = Get(args, "remote_url")) {
      if (const auto* b = Get(args, "remoteUrl");
          b != nullptr && a->IsString() && b->IsString() &&
          a->string_value != b->string_value) {
        valid = false;
      }
    }
  }
  if (update || remove || detail) {
    CheckString(args, "id", &valid);
    CheckIndex(args, &valid);
  }
  if (remove) CheckBool(args, "enabled", &valid);
  if (kind == "map" && (create || update)) {
    if (const auto* status = Get(args, "status_code")) {
      int64_t code = 0;
      if (!IntegerValue(*status, &code) || code < 100 || code > 599)
        valid = false;
    }
    if (const auto* headers = Get(args, "headers");
        headers != nullptr && !headers->IsObject()) {
      valid = false;
    } else if (headers != nullptr) {
      for (const auto& entry : headers->object)
        if (!entry.second.IsString()) valid = false;
    }
  }
  if (kind == "rewrite" && (create || update)) {
    if (const auto* operations = Get(args, "operations");
        operations != nullptr && !operations->IsArray()) {
      valid = false;
    } else if (operations != nullptr) {
      for (const auto& operation_value : operations->array)
        if (!CheckRewriteOperation(operation_value)) valid = false;
    }
  }
  if (kind == "script" && (create || update)) {
    if (const auto* urls = Get(args, "urls"); urls != nullptr) {
      if (urls->IsString()) {
        if (urls->string_value.empty()) valid = false;
      } else if (urls->IsArray()) {
        if (urls->array.empty()) valid = false;
        for (const auto& url : urls->array)
          if (!url.IsString() || url.string_value.empty()) valid = false;
      } else {
        valid = false;
      }
    }
  }
  if (kind == "block" && (create || update)) {
    if (const auto* type = Get(args, "type"); type != nullptr &&
        (!type->IsString() || (type->string_value != "blockRequest" &&
                               type->string_value != "blockResponse"))) {
      valid = false;
    }
  }
  if (kind == "rewrite" && create) {
    if (const auto* type = Get(args, "type"); type != nullptr &&
        (!type->IsString() ||
         (type->string_value != "requestReplace" &&
          type->string_value != "responseReplace" &&
          type->string_value != "requestUpdate" &&
          type->string_value != "responseUpdate" &&
          type->string_value != "redirect"))) {
      valid = false;
    }
  }
  return valid;
}

bool ValidateHostArguments(const json::Value& args, const std::string& operation) {
  bool valid = args.IsObject();
  CheckString(args, "list", &valid);
  CheckString(args, "pattern", &valid);
  CheckBool(args, "enabled", &valid);
  if (const auto* list = Get(args, "list"); list != nullptr && list->IsString() &&
      list->string_value != "whitelist" && list->string_value != "blacklist") {
    valid = false;
  }
  if ((operation == "add" || operation == "remove")) {
    const auto* pattern = Get(args, "pattern");
    if (pattern == nullptr ||
        (pattern->IsString() && pattern->string_value.empty())) {
      // Missing/empty patterns retain host_pattern_required below.
      if (pattern != nullptr && !pattern->IsString()) valid = false;
    }
  }
  if (operation == "enabled" && Get(args, "enabled") == nullptr)
    return false;
  return valid;
}

std::string Text(const json::Value& value, const std::string& key,
                 const std::string& fallback = "") {
  const json::Value* found = Get(value, key);
  return found != nullptr ? found->AsString(fallback) : fallback;
}

int64_t Number(const json::Value& value, const std::string& key,
               int64_t fallback = 0) {
  const json::Value* found = Get(value, key);
  return found != nullptr ? found->AsInt(fallback) : fallback;
}

bool Boolean(const json::Value& value, const std::string& key,
             bool fallback = false) {
  const json::Value* found = Get(value, key);
  return found != nullptr && found->IsBool() ? found->AsBool(fallback)
                                             : fallback;
}

json::Value StringArray(const json::Value& args) {
  json::Value array = json::Value::Array();
  const json::Value* urls = Get(args, "urls");
  if (urls == nullptr) {
    return array;
  }
  if (urls->IsString()) {
    const std::string text = urls->string_value;
    std::size_t position = 0;
    while (position <= text.size()) {
      const std::size_t comma = text.find(',', position);
      const std::string part =
          text.substr(position, comma == std::string::npos
                                    ? std::string::npos
                                    : comma - position);
      if (!part.empty()) {
        array.Push(json::Value::String(part));
      }
      if (comma == std::string::npos) {
        break;
      }
      position = comma + 1;
    }
  } else if (urls->IsArray()) {
    for (const auto& item : urls->array) {
      if (item.IsString()) {
        array.Push(item);
      }
    }
  }
  return array;
}

json::Value Headers(const json::Value& args) {
  const json::Value* headers = Get(args, "headers");
  return headers != nullptr && headers->IsObject() ? *headers
                                                   : json::Value::Object();
}

std::string BlockType(const json::Value& args) {
  const std::string type = Text(args, "type", "blockRequest");
  return type == "blockResponse" ? "blockResponse" : "blockRequest";
}

std::string RemoteUrl(const json::Value& args) {
  if (const auto* url = Get(args, "remote_url"))
    return url->AsString("");
  return Text(args, "remoteUrl");
}

bool InterceptFlag(const json::Value& args, const char* snake_case,
                   const char* camel_case, bool fallback) {
  const json::Value* value = Get(args, snake_case);
  if (value == nullptr) value = Get(args, camel_case);
  return value != nullptr && value->IsBool() ? value->bool_value : fallback;
}

bool RemoteUrlValid(const json::Value& args) {
  if (!Has(args, "remote_url") && !Has(args, "remoteUrl")) {
    return true;
  }
  const std::string url = RemoteUrl(args);
  if (url.empty()) {
    return true;  // Clearing a previously stored value is allowed.
  }
  // This field is metadata only: the native engine never fetches it. Reject
  // credentials/control characters so a future fetcher cannot inherit a
  // poisoned URL, and so the field stays a plain https reference in UI/MCP.
  if (url.size() > 2048 || url.find_first_of("\r\n") != std::string::npos) {
    return false;
  }
  if (url.rfind("https://", 0) != 0 && url.rfind("http://", 0) != 0) {
    return false;
  }
  const std::size_t scheme = url.find("://");
  const std::size_t start = scheme + 3;
  const std::size_t stop = url.find_first_of("/?#", start);
  const std::string authority =
      url.substr(start, stop == std::string::npos ? std::string::npos
                                                  : stop - start);
  return !authority.empty() && authority.find('@') == std::string::npos;
}

json::Value MakeItem(const std::string& kind, const json::Value& args) {
  json::Value item = json::Value::Object();
  if (kind == "block") {
    item.Set("url", json::Value::String(Text(args, "url")));
    item.Set("type", json::Value::String(BlockType(args)));
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
    return item;
  }
  if (kind == "breakpoint") {
    item.Set("url", json::Value::String(Text(args, "url")));
    if (Has(args, "name")) {
      item.Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "method")) {
      item.Set("method", json::Value::String(Text(args, "method")));
    }
    item.Set("interceptRequest",
             json::Value::Bool(InterceptFlag(
                 args, "intercept_request", "interceptRequest", true)));
    item.Set("interceptResponse",
             json::Value::Bool(InterceptFlag(
                 args, "intercept_response", "interceptResponse", true)));
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
    return item;
  }
  if (kind == "map") {
    item.Set("url", json::Value::String(Text(args, "url")));
    if (Has(args, "name")) {
      item.Set("name", json::Value::String(Text(args, "name")));
    }
    item.Set("type", json::Value::String("local"));
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
    json::Value mapped = json::Value::Object();
    mapped.Set("statusCode", json::Value::Integer(Number(args, "status_code", 200)));
    mapped.Set("headers", Headers(args));
    mapped.Set("body", json::Value::String(Text(args, "body")));
    mapped.Set("bodyType", json::Value::String("text"));
    item.Set("item", mapped);
    return item;
  }
  if (kind == "rewrite") {
    item.Set("url", json::Value::String(Text(args, "url")));
    if (Has(args, "name")) {
      item.Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "type")) {
      item.Set("type", json::Value::String(Text(args, "type")));
    }
    if (Has(args, "method")) {
      item.Set("method", json::Value::String(Text(args, "method")));
    }
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
    json::Value items = json::Value::Array();
    const json::Value* operations = Get(args, "operations");
    if (operations != nullptr && operations->IsArray()) {
      for (const auto& operation : operations->array) {
        items.Push(operation);
      }
    }
    item.Set("items", items);
    return item;
  }
  if (kind == "script") {
    if (Has(args, "name")) {
      item.Set("name", json::Value::String(Text(args, "name")));
    }
    item.Set("urls", StringArray(args));
    item.Set("script", json::Value::String(Text(args, "script")));
    item.Set("remoteUrl", json::Value::String(RemoteUrl(args)));
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
  }
  return item;
}

void MergeFields(const std::string& kind, const json::Value& args,
                 json::Value* item) {
  if (kind == "block") {
    if (Has(args, "url")) {
      item->Set("url", json::Value::String(Text(args, "url")));
    }
    if (Has(args, "type")) {
      item->Set("type", json::Value::String(BlockType(args)));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
    return;
  }
  if (kind == "breakpoint") {
    if (Has(args, "url")) {
      item->Set("url", json::Value::String(Text(args, "url")));
    }
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "method")) {
      item->Set("method", json::Value::String(Text(args, "method")));
    }
    if (Has(args, "intercept_request") || Has(args, "interceptRequest")) {
      const bool value = Has(args, "intercept_request")
          ? Boolean(args, "intercept_request")
          : Boolean(args, "interceptRequest");
      item->Set("interceptRequest", json::Value::Bool(value));
    }
    if (Has(args, "intercept_response") || Has(args, "interceptResponse")) {
      const bool value = Has(args, "intercept_response")
          ? Boolean(args, "intercept_response")
          : Boolean(args, "interceptResponse");
      item->Set("interceptResponse", json::Value::Bool(value));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
    return;
  }
  if (kind == "map") {
    if (Has(args, "url")) {
      item->Set("url", json::Value::String(Text(args, "url")));
    }
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    json::Value* mapped = item->Find("item");
    if (mapped == nullptr || !mapped->IsObject()) {
      item->Set("item", json::Value::Object());
      mapped = item->Find("item");
    }
    if (Has(args, "status_code")) {
      mapped->Set("statusCode", json::Value::Integer(Number(args, "status_code")));
    }
    if (Has(args, "headers")) {
      mapped->Set("headers", Headers(args));
    }
    if (Has(args, "body")) {
      mapped->Set("body", json::Value::String(Text(args, "body")));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
    return;
  }
  if (kind == "rewrite") {
    if (Has(args, "url")) {
      item->Set("url", json::Value::String(Text(args, "url")));
    }
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "method")) {
      item->Set("method", json::Value::String(Text(args, "method")));
    }
    if (Has(args, "type")) {
      item->Set("type", json::Value::String(Text(args, "type")));
    }
    if (Has(args, "operations")) {
      item->Set("items", *Get(args, "operations"));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
    if (Has(args, "target_url")) {
      json::Value* items = item->Find("items");
      if (items != nullptr && items->IsArray()) {
        for (auto& operation : items->array) {
          if (Text(operation, "type") == "redirect") {
            operation.Set("redirectUrl",
                          json::Value::String(Text(args, "target_url")));
          }
        }
      }
    }
    return;
  }
  if (kind == "script") {
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "urls")) {
      item->Set("urls", StringArray(args));
    }
    if (Has(args, "script")) {
      item->Set("script", json::Value::String(Text(args, "script")));
    }
    if (Has(args, "remote_url") || Has(args, "remoteUrl")) {
      item->Set("remoteUrl", json::Value::String(RemoteUrl(args)));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
  }
}

json::Value RuleSummary(const json::Value& item, const std::string& kind) {
  json::Value summary = json::Value::Object();
  // Identity is reported next to the positional index; the index stays the
  // address every existing client uses.
  const std::string id = Text(item, "id");
  if (!id.empty()) summary.Set("id", json::Value::String(id));
  summary.Set("url", json::Value::String(Text(item, "url")));
  if (kind != "block") {
    summary.Set("name", json::Value::String(Text(item, "name")));
  }
  summary.Set("enabled", json::Value::Bool(Boolean(item, "enabled", true)));
  if (kind == "block") {
    summary.Set("type", json::Value::String(Text(item, "type")));
  }
  if (kind == "rewrite") {
    summary.Set("type", json::Value::String(Text(item, "type")));
    if (Has(item, "method")) {
      summary.Set("method", json::Value::String(Text(item, "method")));
    }
  }
  if (kind == "script") {
    const json::Value* urls = Get(item, "urls");
    summary.Set("urls", urls != nullptr ? *urls : json::Value::Array());
    summary.Set("remoteUrl", json::Value::String(Text(item, "remoteUrl")));
  }
  if (kind == "breakpoint") {
    summary.Set("interceptRequest",
                json::Value::Bool(Boolean(item, "interceptRequest", true)));
    summary.Set("interceptResponse",
                json::Value::Bool(Boolean(item, "interceptResponse", true)));
    if (Has(item, "method")) {
      summary.Set("method", json::Value::String(Text(item, "method")));
    }
  }
  return summary;
}

}  // namespace

bool RuleService::ParseRevision(const json::Value& args, int64_t* revision) {
  const json::Value* value = args.Find("expected_revision");
  if (value == nullptr) {
    if (revision != nullptr) *revision = -1;
    return true;
  }
  int64_t parsed = -1;
  if (!IntegerValue(*value, &parsed) || parsed < 0) return false;
  if (revision != nullptr) *revision = parsed;
  return true;
}

RuleService::RuleService() {
  for (const auto* kind : {"block", "breakpoint", "map", "rewrite", "script"}) {
    json::Value document = json::Value::Object();
    document.Set("enabled", json::Value::Bool(true));
    document.Set("rules", json::Value::Array());
    documents_[kind] = document;
  }
  hosts_ = json::Value::Object();
  for (const auto* list : {"whitelist", "blacklist"}) {
    json::Value entry = json::Value::Object();
    entry.Set("enabled", json::Value::Bool(true));
    entry.Set("patterns", json::Value::Array());
    hosts_.Set(list, entry);
  }
}

json::Value RuleService::State() const {
  json::Value state = json::Value::Object();
  for (const auto& pair : documents_) state.Set(pair.first, pair.second);
  state.Set("host_filters", hosts_);
  return state;
}

bool RuleService::LoadState(const json::Value& state) {
  if (!state.IsObject()) return false;
  auto candidate = documents_;
  for (auto& pair : candidate) {
    const auto* doc = state.Find(pair.first);
    if (doc == nullptr || !doc->IsObject()) return false;
    const auto* list = doc->Find("rules");
    if (list == nullptr || !list->IsArray()) return false;
    pair.second = *doc;
  }
  const auto* hosts = state.Find("host_filters");
  if (hosts != nullptr && !hosts->IsObject()) return false;
  documents_ = std::move(candidate);
  if (hosts != nullptr) hosts_ = *hosts;
  return true;
}

json::Value* RuleService::Item(const std::string& kind, int64_t index) {
  auto found = documents_.find(kind);
  if (found == documents_.end()) {
    return nullptr;
  }
  json::Value* rules = found->second.Find("rules");
  if (rules == nullptr || !rules->IsArray() || index < 0 ||
      static_cast<std::size_t>(index) >= rules->array.size()) {
    return nullptr;
  }
  return &rules->array[static_cast<std::size_t>(index)];
}

const json::Value* RuleService::Item(const std::string& kind,
                                     int64_t index) const {
  auto found = documents_.find(kind);
  if (found == documents_.end()) {
    return nullptr;
  }
  const json::Value* rules = found->second.Find("rules");
  if (rules == nullptr || !rules->IsArray() || index < 0 ||
      static_cast<std::size_t>(index) >= rules->array.size()) {
    return nullptr;
  }
  return &rules->array[static_cast<std::size_t>(index)];
}

const json::Value& RuleService::document(const std::string& kind) const {
  static const json::Value empty = json::Value::Object();
  auto found = documents_.find(kind);
  return found == documents_.end() ? empty : found->second;
}

bool RuleService::ResolveRuleIndex(const std::string& kind,
                                   const json::Value& args, int64_t* index,
                                   std::string* error) const {
  const json::Value* id = Get(args, "id");
  const json::Value* position = Get(args, "index");
  if (id == nullptr) {
    // Legacy callers keep the positional path and its invalid_index contract.
    if (position == nullptr) {
      *error = "invalid_index";
      return false;
    }
    int64_t parsed = -1;
    if (!IntegerValue(*position, &parsed) || parsed < 0 ||
        Item(kind, parsed) == nullptr) {
      *error = "invalid_index";
      return false;
    }
    *index = parsed;
    return true;
  }
  if (!id->IsString() || id->string_value.empty()) {
    *error = "invalid_argument";
    return false;
  }
  const std::string wanted = id->string_value;
  const json::Value* rules = document(kind).Find("rules");
  int64_t found = -1;
  if (rules != nullptr && rules->IsArray())
    for (std::size_t offset = 0; offset < rules->array.size(); ++offset)
      if (Text(rules->array[offset], "id") == wanted) {
        found = static_cast<int64_t>(offset);
        break;
      }
  if (found < 0) {
    *error = "rule_not_found";
    return false;
  }
  if (position != nullptr) {
    // Both addresses must name the same rule; anything else is a caller bug
    // rather than a missing rule.
    int64_t parsed = -1;
    if (!IntegerValue(*position, &parsed) || parsed != found) {
      *error = "invalid_argument";
      return false;
    }
  }
  *index = found;
  return true;
}

RuleResult RuleService::ListRules() const {
  json::Value root = json::Value::Object();
  const struct {
    const char* kind;
    const char* key;
  } mapping[] = {{"breakpoint", "breakpoints"},
                 {"block", "blocks"},
                 {"map", "mapLocal"},
                 {"rewrite", "rewrites"},
                 {"script", "scripts"}};
  for (const auto& entry : mapping) {
    const json::Value& document = this->document(entry.kind);
    const json::Value* rules = document.Find("rules");
    json::Value collection = json::Value::Object();
    collection.Set("enabled", json::Value::Bool(Boolean(document, "enabled", true)));
    json::Value list = json::Value::Array();
    if (rules != nullptr && rules->IsArray()) {
      for (std::size_t index = 0; index < rules->array.size(); ++index) {
        json::Value summary = RuleSummary(rules->array[index], entry.kind);
        summary.Set("index", json::Value::Integer(static_cast<int64_t>(index)));
        list.Push(summary);
      }
    }
    collection.Set("rules", list);
    root.Set(entry.key, collection);
  }
  return Success(json::Serialize(root));
}

RuleResult RuleService::ListHosts() const {
  return Success(json::Serialize(hosts_));
}

RuleResult RuleService::Create(const std::string& kind,
                               const json::Value& args) {
  auto found = documents_.find(kind);
  if (found == documents_.end()) {
    return Failure("unknown_rule_kind");
  }
  if (!ValidateRuleArguments("create", kind, args))
    return Failure("invalid_argument");
  if ((kind == "block" || kind == "map" || kind == "rewrite" ||
       kind == "breakpoint") &&
      Text(args, "url").empty()) {
    return Failure("url_required");
  }
  if (kind == "script" && !Has(args, "urls")) {
    return Failure("urls_required");
  }
  if (kind == "script" && !RemoteUrlValid(args)) {
    return Failure("invalid_remote_url");
  }
  json::Value* rules = found->second.Find("rules");
  const int64_t index = static_cast<int64_t>(rules->array.size());
  std::string id;
  try {
    id = storage::NewRuleId(kind);
  } catch (const std::exception& error) {
    return Failure(error.what());
  }
  json::Value item = MakeItem(kind, args);
  item.Set("id", json::Value::String(id));
  rules->Push(std::move(item));
  json::Value root = json::Value::Object();
  root.Set("created", json::Value::Bool(true));
  root.Set("id", json::Value::String(id));
  root.Set("index", json::Value::Integer(index));
  root.Set("url", json::Value::String(Text(args, "url")));
  if (kind == "block") {
    root.Set("type", json::Value::String(BlockType(args)));
  }
  if (kind == "rewrite" && Has(args, "target_url")) {
    root.Set("target", json::Value::String(Text(args, "target_url")));
  }
  return Success(json::Serialize(root));
}

RuleResult RuleService::Remove(const std::string& kind,
                               const json::Value& args) {
  auto found = documents_.find(kind);
  if (found == documents_.end()) {
    return Failure("unknown_rule_kind");
  }
  if (!ValidateRuleArguments("remove", kind, args))
    return Failure("invalid_argument");
  if (Has(args, "enabled")) {
    found->second.Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    json::Value root = json::Value::Object();
    root.Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    return Success(json::Serialize(root));
  }
  int64_t index = -1;
  std::string target_error;
  if (!ResolveRuleIndex(kind, args, &index, &target_error))
    return Failure(target_error);
  json::Value* rules = found->second.Find("rules");
  if (rules == nullptr || !rules->IsArray() || index < 0 ||
      static_cast<std::size_t>(index) >= rules->array.size()) {
    return Failure("invalid_index");
  }
  const std::string removed_id = Text(rules->array[static_cast<std::size_t>(index)],
                                      "id");
  rules->array.erase(rules->array.begin() + static_cast<std::ptrdiff_t>(index));
  json::Value root = json::Value::Object();
  root.Set("removed", json::Value::Bool(true));
  if (!removed_id.empty()) root.Set("id", json::Value::String(removed_id));
  root.Set("index", json::Value::Integer(index));
  return Success(json::Serialize(root));
}

RuleResult RuleService::Update(const std::string& kind,
                               const json::Value& args) {
  auto found = documents_.find(kind);
  if (found == documents_.end()) return Failure("unknown_rule_kind");
  if (!ValidateRuleArguments("update", kind, args))
    return Failure("invalid_argument");
  if (const auto* target = Get(args, "target_index")) {
    int64_t target_index = -1;
    if (!IntegerValue(*target, &target_index))
      return Failure("invalid_argument");
  }
  if (kind == "rewrite" && Has(args, "type")) {
    const std::string type = Text(args, "type");
    if (type != "requestReplace" && type != "responseReplace" &&
        type != "requestUpdate" && type != "responseUpdate" &&
        type != "redirect") {
      return Failure("invalid_argument");
    }
  }
  int64_t index = -1;
  std::string target_error;
  if (!ResolveRuleIndex(kind, args, &index, &target_error))
    return Failure(target_error);
  json::Value* item = Item(kind, index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  if (kind == "script" && !RemoteUrlValid(args)) {
    return Failure("invalid_remote_url");
  }
  if ((kind == "block" || kind == "map" || kind == "rewrite" ||
       kind == "breakpoint") &&
      Has(args, "url") && Text(args, "url").empty()) {
    return Failure("url_required");
  }
  if (kind == "rewrite" && Has(args, "target_url") &&
      Text(args, "target_url").empty()) {
    return Failure("invalid_argument");
  }
  int64_t final_index = index;
  int64_t target_index = index;
  if (Has(args, "target_index")) {
    target_index = Number(args, "target_index", -1);
    const json::Value* rules = found->second.Find("rules");
    if (rules == nullptr || !rules->IsArray() || target_index < 0 ||
        static_cast<std::size_t>(target_index) >= rules->array.size()) {
      return Failure("invalid_index");
    }
  }
  // A rule update replaces business fields only: the identity the caller
  // addressed survives even when the payload carries a different id.
  const std::string kept_id = Text(*item, "id");
  MergeFields(kind, args, item);
  if (!kept_id.empty()) item->Set("id", json::Value::String(kept_id));
  if (target_index != index) {
    json::Value* rules = found->second.Find("rules");
    json::Value moved = std::move(rules->array[static_cast<std::size_t>(index)]);
    rules->array.erase(rules->array.begin() +
                       static_cast<std::ptrdiff_t>(index));
    rules->array.insert(rules->array.begin() +
                            static_cast<std::ptrdiff_t>(target_index),
                        std::move(moved));
    final_index = target_index;
  }
  const json::Value* final_item = Item(kind, final_index);
  json::Value root = json::Value::Object();
  root.Set("updated", json::Value::Bool(true));
  const std::string final_id =
      final_item == nullptr ? Text(*item, "id") : Text(*final_item, "id");
  if (!final_id.empty()) root.Set("id", json::Value::String(final_id));
  root.Set("index", json::Value::Integer(final_index));
  if (final_index != index)
    root.Set("from_index", json::Value::Integer(index));
  root.Set("url", json::Value::String(Text(final_item == nullptr ? *item
                                                                 : *final_item,
                                            "url")));
  return Success(json::Serialize(root));
}

RuleResult RuleService::RewriteDetail(const json::Value& args) const {
  if (!ValidateRuleArguments("detail", "rewrite", args))
    return Failure("invalid_argument");
  int64_t index = -1;
  std::string target_error;
  if (!ResolveRuleIndex("rewrite", args, &index, &target_error))
    return Failure(target_error);
  const json::Value* item = Item("rewrite", index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  json::Value root = json::Value::Object();
  const std::string id = Text(*item, "id");
  if (!id.empty()) root.Set("id", json::Value::String(id));
  root.Set("index", json::Value::Integer(index));
  root.Set("url", json::Value::String(Text(*item, "url")));
  root.Set("type", json::Value::String(Text(*item, "type")));
  root.Set("enabled", json::Value::Bool(Boolean(*item, "enabled", true)));
  if (Has(*item, "method")) {
    root.Set("method", json::Value::String(Text(*item, "method")));
  }
  const json::Value* operations = item->Find("items");
  root.Set("operations",
           operations != nullptr ? *operations : json::Value::Array());
  return Success(json::Serialize(root));
}

RuleResult RuleService::ScriptDetail(const json::Value& args) const {
  if (!ValidateRuleArguments("detail", "script", args))
    return Failure("invalid_argument");
  int64_t index = -1;
  std::string target_error;
  if (!ResolveRuleIndex("script", args, &index, &target_error))
    return Failure(target_error);
  const json::Value* item = Item("script", index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  json::Value root = json::Value::Object();
  const std::string id = Text(*item, "id");
  if (!id.empty()) root.Set("id", json::Value::String(id));
  root.Set("index", json::Value::Integer(index));
  root.Set("name", json::Value::String(Text(*item, "name")));
  const json::Value* urls = item->Find("urls");
  root.Set("urls", urls != nullptr ? *urls : json::Value::Array());
  root.Set("enabled", json::Value::Bool(Boolean(*item, "enabled", true)));
  root.Set("remoteUrl", json::Value::String(Text(*item, "remoteUrl")));
  root.Set("script", json::Value::String(Text(*item, "script")));
  return Success(json::Serialize(root));
}

std::string RuleService::ScriptTemplate() const {
  return "function onRequest(context, request) {\n"
         "  return request;\n"
         "}\n"
         "function onResponse(context, request, response) {\n"
         "  return response;\n"
         "}\n";
}

RuleResult RuleService::AddHost(const json::Value& args) {
  if (!ValidateHostArguments(args, "add")) return Failure("invalid_argument");
  const std::string list = Text(args, "list", "blacklist");
  const std::string pattern = Text(args, "pattern");
  if (pattern.empty() || (list != "whitelist" && list != "blacklist")) {
    return Failure("invalid_host_arguments");
  }
  json::Value* entry = hosts_.Find(list);
  if (entry == nullptr) {
    return Failure("invalid_host_arguments");
  }
  json::Value* patterns = entry->Find("patterns");
  if (patterns == nullptr || !patterns->IsArray()) {
    entry->Set("patterns", json::Value::Array());
    patterns = entry->Find("patterns");
  }
  for (const auto& existing : patterns->array) {
    if (existing.AsString("") == pattern) {
      return Failure("host_exists");
    }
  }
  patterns->Push(json::Value::String(pattern));
  json::Value root = json::Value::Object();
  root.Set("added", json::Value::Bool(true));
  root.Set("list", json::Value::String(list));
  root.Set("pattern", json::Value::String(pattern));
  return Success(json::Serialize(root));
}

RuleResult RuleService::RemoveHost(const json::Value& args) {
  if (!ValidateHostArguments(args, "remove")) return Failure("invalid_argument");
  const std::string list = Text(args, "list", "blacklist");
  const std::string pattern = Text(args, "pattern");
  if (pattern.empty() || (list != "whitelist" && list != "blacklist")) {
    return Failure("invalid_host_arguments");
  }
  json::Value* entry = hosts_.Find(list);
  json::Value* patterns = entry != nullptr ? entry->Find("patterns") : nullptr;
  if (patterns == nullptr || !patterns->IsArray()) {
    return Failure("invalid_host_arguments");
  }
  for (auto position = patterns->array.begin(); position != patterns->array.end();
       ++position) {
    if (position->AsString("") == pattern) {
      patterns->array.erase(position);
      json::Value root = json::Value::Object();
      root.Set("removed", json::Value::Bool(true));
      root.Set("list", json::Value::String(list));
      root.Set("pattern", json::Value::String(pattern));
      return Success(json::Serialize(root));
    }
  }
  return Failure("host_not_found");
}

RuleResult RuleService::SetHostsEnabled(const json::Value& args) {
  if (!ValidateHostArguments(args, "enabled")) return Failure("invalid_argument");
  const std::string list = Text(args, "list", "blacklist");
  if (list != "whitelist" && list != "blacklist") {
    return Failure("invalid_host_arguments");
  }
  json::Value* entry = hosts_.Find(list);
  if (entry == nullptr) {
    return Failure("invalid_host_arguments");
  }
  const bool enabled = Boolean(args, "enabled", true);
  entry->Set("enabled", json::Value::Bool(enabled));
  json::Value root = json::Value::Object();
  root.Set("list", json::Value::String(list));
  root.Set("enabled", json::Value::Bool(enabled));
  return Success(json::Serialize(root));
}

}  // namespace aquascope::mcp
