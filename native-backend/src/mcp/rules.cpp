#include "rules.h"

#include <algorithm>
#include <chrono>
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

RuleResult Failure(const std::string& error, const json::Value& details) {
  RuleResult result;
  result.error = error;
  result.details_json = json::Serialize(details);
  return result;
}

// A batch is a single write, so the cap keeps one MCP call from rewriting an
// unbounded document while still covering realistic "select all" workflows.
constexpr std::size_t kMaxBatchTargets = 200;

bool IsRuleKind(const std::string& kind) {
  return kind == "block" || kind == "breakpoint" || kind == "map" ||
         kind == "rewrite" || kind == "script" || kind == "surge" ||
         kind == "plugin";
}

json::Value BatchDetails(std::size_t limit, std::size_t requested) {
  json::Value details = json::Value::Object();
  details.Set("limit", json::Value::Integer(static_cast<int64_t>(limit)));
  details.Set("requested", json::Value::Integer(static_cast<int64_t>(requested)));
  return details;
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
                            "remoteUrl", "value", "policy", "description",
                            "module"}) {
      CheckString(args, key, &valid);
    }
    for (const char* key : {"enabled", "intercept_request",
                            "intercept_response", "interceptRequest",
                            "interceptResponse", "noResolve", "no_resolve"}) {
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
    CheckBool(args, "refresh", &valid);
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
  if (kind == "plugin" && (create || update)) {
    if (const auto* files = Get(args, "files")) {
      if (!files->IsObject()) {
        valid = false;
      } else {
        for (const auto& entry : files->object) {
          if (!entry.second.IsString()) valid = false;
        }
      }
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

// Script create/update results describe what the remote pull actually did, so
// a client can tell a fetched body from a cache hit or a fetch failure without
// re-reading the rule.
void AddRemoteReport(json::Value* root, const json::Value& item) {
  if (root == nullptr) return;
  const std::string url = Text(item, "remoteUrl");
  if (url.empty()) return;
  json::Value remote = json::Value::Object();
  remote.Set("url", json::Value::String(url));
  if (const int64_t fetched_at = Number(item, "remoteFetchedAt", 0);
      fetched_at > 0) {
    remote.Set("fetchedAt", json::Value::Integer(fetched_at));
    remote.Set("sha256", json::Value::String(Text(item, "remoteSha256")));
    remote.Set("bytes", json::Value::Integer(Number(item, "remoteBytes", 0)));
  }
  const std::string error = Text(item, "remoteError");
  if (!error.empty()) remote.Set("error", json::Value::String(error));
  root->Set("remote", remote);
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
  if (kind == "surge") {
    if (Has(args, "name")) {
      item.Set("name", json::Value::String(Text(args, "name")));
    }
    item.Set("type", json::Value::String(Text(args, "type")));
    item.Set("value", json::Value::String(Text(args, "value")));
    item.Set("policy", json::Value::String(Text(args, "policy")));
    item.Set("enabled", json::Value::Bool(Boolean(args, "enabled", true)));
    if (Has(args, "noResolve")) {
      item.Set("noResolve", json::Value::Bool(Boolean(args, "noResolve")));
    } else if (Has(args, "no_resolve")) {
      item.Set("noResolve", json::Value::Bool(Boolean(args, "no_resolve")));
    }
  }
  if (kind == "plugin") {
    item.Set("name", json::Value::String(Text(args, "name")));
    if (Has(args, "description")) {
      item.Set("description", json::Value::String(Text(args, "description")));
    }
    item.Set("module", json::Value::String(Text(args, "module")));
    if (const auto* files = Get(args, "files");
        files != nullptr && files->IsObject()) {
      item.Set("files", *files);
    } else {
      item.Set("files", json::Value::Object());
    }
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
  if (kind == "surge") {
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "type")) {
      item->Set("type", json::Value::String(Text(args, "type")));
    }
    if (Has(args, "value")) {
      item->Set("value", json::Value::String(Text(args, "value")));
    }
    if (Has(args, "policy")) {
      item->Set("policy", json::Value::String(Text(args, "policy")));
    }
    if (Has(args, "noResolve") || Has(args, "no_resolve")) {
      const bool value = Has(args, "noResolve")
          ? Boolean(args, "noResolve")
          : Boolean(args, "no_resolve");
      item->Set("noResolve", json::Value::Bool(value));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
  }
  if (kind == "plugin") {
    if (Has(args, "name")) {
      item->Set("name", json::Value::String(Text(args, "name")));
    }
    if (Has(args, "description")) {
      item->Set("description", json::Value::String(Text(args, "description")));
    }
    if (Has(args, "module")) {
      item->Set("module", json::Value::String(Text(args, "module")));
    }
    if (const auto* files = Get(args, "files");
        files != nullptr && files->IsObject()) {
      item->Set("files", *files);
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
    const int64_t fetched_at = Number(item, "remoteFetchedAt", 0);
    if (fetched_at > 0)
      summary.Set("remoteFetchedAt", json::Value::Integer(fetched_at));
    const std::string remote_error = Text(item, "remoteError");
    if (!remote_error.empty())
      summary.Set("remoteError", json::Value::String(remote_error));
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
  if (kind == "surge") {
    summary.Set("type", json::Value::String(Text(item, "type")));
    summary.Set("value", json::Value::String(Text(item, "value")));
    summary.Set("policy", json::Value::String(Text(item, "policy")));
    if (Has(item, "noResolve")) {
      summary.Set("noResolve", json::Value::Bool(Boolean(item, "noResolve")));
    }
  }
  if (kind == "plugin") {
    summary.Set("description", json::Value::String(Text(item, "description")));
    const auto* module = item.Find("module");
    summary.Set("moduleBytes",
                json::Value::Integer(module != nullptr && module->IsString()
                                         ? static_cast<int64_t>(
                                               module->string_value.size())
                                         : 0));
    const auto* files = item.Find("files");
    summary.Set("files", json::Value::Integer(
                             files != nullptr && files->IsObject()
                                 ? static_cast<int64_t>(files->object.size())
                                 : 0));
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

int64_t RuleService::NowMs() const {
  if (now_) return now_();
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

void RuleService::SyncRemoteScript(json::Value* item, const json::Value& args,
                                   int64_t previous_fetched_at_ms,
                                   const std::string& previous_url,
                                   const std::string& previous_script) {
  if (item == nullptr) return;
  script::RemoteSyncRequest request;
  request.url = Text(*item, "remoteUrl");
  request.previous_url = previous_url;
  request.previous_fetched_at_ms = previous_fetched_at_ms;
  const std::string authored = Text(args, "script");
  // A UI form round-trips the cached body it was shown; that must not look
  // like a hand-written script, or the cache lifetime could never expire.
  request.has_authored_script =
      !authored.empty() && authored != previous_script;
  request.refresh = Boolean(args, "refresh", false);
  if (request.url.empty()) {
    // Clearing the reference also clears the fetch metadata. The cached script
    // text stays: it is now just an inline body the user can keep editing.
    script::EraseKey(item, "remoteFetchedAt");
    script::EraseKey(item, "remoteSha256");
    script::EraseKey(item, "remoteBytes");
    script::EraseKey(item, "remoteError");
    return;
  }
  const script::RemoteSyncResult synced =
      script::SyncRemoteScript(request, remote_fetcher_, NowMs());
  if (synced.fetched) {
    item->Set("script", json::Value::String(synced.content));
    item->Set("remoteFetchedAt", json::Value::Integer(synced.fetched_at_ms));
    item->Set("remoteSha256", json::Value::String(synced.sha256));
    item->Set("remoteBytes",
              json::Value::Integer(static_cast<int64_t>(synced.bytes)));
    script::EraseKey(item, "remoteError");
  } else if (!synced.error.empty()) {
    // A failed refresh keeps the previous cached body and records why; the
    // rule write itself still succeeds.
    item->Set("remoteError", json::Value::String(synced.error));
  } else if (synced.cached) {
    script::EraseKey(item, "remoteError");
  }
}

RuleService::RuleService() {
  for (const auto* kind : {"block", "breakpoint", "map", "rewrite", "script",
                           "surge", "plugin"}) {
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

bool RuleService::FindRule(const std::string& kind, const std::string& id,
                           int64_t* index) const {
  const json::Value* rules = document(kind).Find("rules");
  if (rules == nullptr || !rules->IsArray() || id.empty()) return false;
  for (std::size_t offset = 0; offset < rules->array.size(); ++offset) {
    if (Text(rules->array[offset], "id") == id) {
      if (index != nullptr) *index = static_cast<int64_t>(offset);
      return true;
    }
  }
  return false;
}

bool RuleService::FindRuleAcrossKinds(const std::string& id, std::string* kind,
                                      int64_t* index) const {
  for (const auto* candidate : {"block", "breakpoint", "map", "rewrite",
                                "script", "surge", "plugin"}) {
    if (FindRule(candidate, id, index)) {
      if (kind != nullptr) *kind = candidate;
      return true;
    }
  }
  return false;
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

RuleResult RuleService::SetRulesEnabled(const json::Value& args) {
  if (!args.IsObject()) return Failure("invalid_argument");
  const json::Value* enabled = Get(args, "enabled");
  if (enabled == nullptr || !enabled->IsBool())
    return Failure("invalid_argument");
  const bool wanted = enabled->bool_value;

  std::string kind;
  if (const json::Value* value = Get(args, "kind")) {
    if (!value->IsString() || !IsRuleKind(value->string_value))
      return Failure("invalid_argument");
    kind = value->string_value;
  }
  const json::Value* ids = Get(args, "ids");
  const json::Value* indices = Get(args, "indices");
  const json::Value* all = Get(args, "all");
  if (all != nullptr && !all->IsBool()) return Failure("invalid_argument");
  // Exactly one selector: a caller must say which rules it means. There is no
  // implicit "everything" form, because a bare {"enabled":false} must never
  // disable the whole rule set by accident.
  const int selectors = (ids != nullptr ? 1 : 0) +
                        (indices != nullptr ? 1 : 0) +
                        (all != nullptr && all->bool_value ? 1 : 0);
  if (selectors != 1) return Failure("invalid_argument");
  if ((indices != nullptr || (all != nullptr && all->bool_value)) &&
      kind.empty()) {
    return Failure("invalid_argument");
  }
  if (ids != nullptr && (!ids->IsArray() || ids->array.empty()))
    return Failure("invalid_argument");
  if (indices != nullptr && (!indices->IsArray() || indices->array.empty()))
    return Failure("invalid_argument");
  if (ids != nullptr && ids->array.size() > kMaxBatchTargets)
    return Failure("batch_too_large", BatchDetails(kMaxBatchTargets, ids->array.size()));
  if (indices != nullptr && indices->array.size() > kMaxBatchTargets)
    return Failure("batch_too_large",
                   BatchDetails(kMaxBatchTargets, indices->array.size()));

  struct Target {
    std::string kind;
    int64_t index = -1;
  };
  std::vector<Target> targets;
  json::Value issues = json::Value::Array();
  auto reject = [&issues](const std::string& code, const json::Value& target) {
    json::Value issue = json::Value::Object();
    issue.Set("code", json::Value::String(code));
    issue.Set("target", target);
    issues.Push(std::move(issue));
  };

  if (ids != nullptr) {
    for (const auto& entry : ids->array) {
      json::Value target = json::Value::Object();
      if (!entry.IsString() || entry.string_value.empty()) {
        target.Set("id", entry);
        reject("invalid_argument", target);
        continue;
      }
      target.Set("id", json::Value::String(entry.string_value));
      int64_t index = -1;
      if (!kind.empty()) {
        if (!FindRule(kind, entry.string_value, &index)) {
          reject("rule_not_found", target);
          continue;
        }
        targets.push_back({kind, index});
      } else {
        std::string found_kind;
        if (!FindRuleAcrossKinds(entry.string_value, &found_kind, &index)) {
          reject("rule_not_found", target);
          continue;
        }
        targets.push_back({found_kind, index});
      }
    }
  } else if (indices != nullptr) {
    for (const auto& entry : indices->array) {
      json::Value target = json::Value::Object();
      target.Set("kind", json::Value::String(kind));
      target.Set("index", entry);
      int64_t index = -1;
      if (!IntegerValue(entry, &index)) {
        reject("invalid_argument", target);
        continue;
      }
      if (index < 0 || Item(kind, index) == nullptr) {
        reject("invalid_index", target);
        continue;
      }
      targets.push_back({kind, index});
    }
  } else {
    const json::Value* rules = document(kind).Find("rules");
    if (rules == nullptr || !rules->IsArray())
      return Failure("unknown_rule_kind");
    for (std::size_t offset = 0; offset < rules->array.size(); ++offset)
      targets.push_back({kind, static_cast<int64_t>(offset)});
    if (targets.size() > kMaxBatchTargets)
      return Failure("batch_too_large",
                     BatchDetails(kMaxBatchTargets, targets.size()));
  }

  if (!issues.array.empty()) {
    json::Value details = json::Value::Object();
    details.Set("issues", issues);
    details.Set("applied", json::Value::Bool(false));
    return Failure(issues.array.front().Find("code")->AsString("invalid_argument"),
                   details);
  }

  json::Value changed = json::Value::Array();
  int64_t unchanged = 0;
  for (const auto& target : targets) {
    json::Value* item = Item(target.kind, target.index);
    if (item == nullptr) continue;
    const bool previous = Boolean(*item, "enabled", true);
    if (previous == wanted) {
      ++unchanged;
      continue;
    }
    item->Set("enabled", json::Value::Bool(wanted));
    json::Value entry = json::Value::Object();
    entry.Set("kind", json::Value::String(target.kind));
    const std::string id = Text(*item, "id");
    if (!id.empty()) entry.Set("id", json::Value::String(id));
    entry.Set("index", json::Value::Integer(target.index));
    entry.Set("previous", json::Value::Bool(previous));
    changed.Push(std::move(entry));
  }

  json::Value root = json::Value::Object();
  root.Set("updated", json::Value::Bool(true));
  root.Set("enabled", json::Value::Bool(wanted));
  if (!kind.empty()) root.Set("kind", json::Value::String(kind));
  root.Set("count", json::Value::Integer(
                        static_cast<int64_t>(changed.array.size())));
  root.Set("unchanged", json::Value::Integer(unchanged));
  root.Set("changed", changed);
  return Success(json::Serialize(root));
}

RuleResult RuleService::SortRules(const json::Value& args) {
  if (!args.IsObject()) return Failure("invalid_argument");
  const json::Value* kind_value = Get(args, "kind");
  if (kind_value == nullptr || !kind_value->IsString() ||
      !IsRuleKind(kind_value->string_value)) {
    return Failure("invalid_argument");
  }
  const std::string kind = kind_value->string_value;
  const json::Value* by_value = Get(args, "by");
  if (by_value == nullptr || !by_value->IsString())
    return Failure("invalid_argument");
  const std::string by = by_value->string_value;
  if (by != "name" && by != "url" && by != "enabled")
    return Failure("invalid_argument");
  std::string order = "asc";
  if (const json::Value* order_value = Get(args, "order")) {
    if (!order_value->IsString()) return Failure("invalid_argument");
    order = order_value->string_value;
  }
  if (order != "asc" && order != "desc") return Failure("invalid_argument");

  json::Value* rules = documents_[kind].Find("rules");
  if (rules == nullptr || !rules->IsArray())
    return Failure("unknown_rule_kind");
  auto identity = [](const json::Value& item) {
    const std::string id = Text(item, "id");
    return !id.empty() ? id : Text(item, "url");
  };
  std::vector<std::string> before;
  before.reserve(rules->array.size());
  for (const auto& item : rules->array) before.push_back(identity(item));

  // stable_sort keeps the previous relative order for equal keys, so sorting
  // an already grouped category is a no-op instead of an arbitrary shuffle.
  std::stable_sort(rules->array.begin(), rules->array.end(),
                   [&](const json::Value& left, const json::Value& right) {
                     if (by == "enabled") {
                       const bool left_value = Boolean(left, "enabled", true);
                       const bool right_value = Boolean(right, "enabled", true);
                       if (left_value == right_value) return false;
                       return order == "asc" ? (!left_value && right_value)
                                             : (left_value && !right_value);
                     }
                     const std::string left_value = Text(left, by);
                     const std::string right_value = Text(right, by);
                     if (left_value == right_value) return false;
                     return order == "asc" ? left_value < right_value
                                           : left_value > right_value;
                   });

  json::Value listed = json::Value::Array();
  bool moved = false;
  for (std::size_t offset = 0; offset < rules->array.size(); ++offset) {
    const json::Value& item = rules->array[offset];
    json::Value summary = RuleSummary(item, kind);
    summary.Set("index", json::Value::Integer(static_cast<int64_t>(offset)));
    listed.Push(std::move(summary));
    if (before[offset] != identity(item)) moved = true;
  }
  json::Value root = json::Value::Object();
  root.Set("sorted", json::Value::Bool(true));
  root.Set("kind", json::Value::String(kind));
  root.Set("by", json::Value::String(by));
  root.Set("order", json::Value::String(order));
  root.Set("count", json::Value::Integer(
                        static_cast<int64_t>(rules->array.size())));
  root.Set("order_changed", json::Value::Bool(moved));
  root.Set("rules", listed);
  return Success(json::Serialize(root));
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
                 {"script", "scripts"},
                 {"surge", "surgeRules"},
                 {"plugin", "plugins"}};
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
  if (kind == "surge" &&
      (Text(args, "type").empty() || Text(args, "value").empty() ||
       Text(args, "policy").empty())) {
    return Failure("invalid_argument");
  }
  if (kind == "plugin" &&
      (Text(args, "name").empty() || Text(args, "module").empty())) {
    return Failure("invalid_argument");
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
  if (kind == "script") SyncRemoteScript(&item, args, 0, std::string(),
                                         std::string());
  const json::Value stored = item;
  rules->Push(std::move(item));
  json::Value root = json::Value::Object();
  root.Set("created", json::Value::Bool(true));
  root.Set("id", json::Value::String(id));
  root.Set("index", json::Value::Integer(index));
  // A fresh rule document starts disabled, exactly like a new category in the
  // UI. Report that state instead of letting a caller assume the new rule is
  // live: `applied:false` means it is stored but the engine will not match it
  // until the category switch (`setConfig` with this kind) is on.
  const json::Value* category_enabled = found->second.Find("enabled");
  const bool live = category_enabled == nullptr ||
                    category_enabled->AsBool(false);
  root.Set("categoryEnabled", json::Value::Bool(live));
  root.Set("applied", json::Value::Bool(live));
  root.Set("url", json::Value::String(Text(args, "url")));
  if (kind == "script") AddRemoteReport(&root, stored);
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
  if (kind == "surge") {
    for (const char* field : {"type", "value", "policy"}) {
      if (Has(args, field) && Text(args, field).empty()) {
        return Failure("invalid_argument");
      }
    }
  }
  if (kind == "plugin") {
    for (const char* field : {"name", "module"}) {
      if (Has(args, field) && Text(args, field).empty()) {
        return Failure("invalid_argument");
      }
    }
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
  const int64_t previous_fetched_at =
      kind == "script" ? Number(*item, "remoteFetchedAt", 0) : 0;
  const std::string previous_remote_url =
      kind == "script" ? Text(*item, "remoteUrl") : std::string();
  const std::string previous_script =
      kind == "script" ? Text(*item, "script") : std::string();
  MergeFields(kind, args, item);
  if (!kept_id.empty()) item->Set("id", json::Value::String(kept_id));
  if (kind == "script")
    SyncRemoteScript(item, args, previous_fetched_at, previous_remote_url,
                     previous_script);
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
  if (kind == "script")
    AddRemoteReport(&root, final_item == nullptr ? *item : *final_item);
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
  if (const int64_t fetched_at = Number(*item, "remoteFetchedAt", 0);
      fetched_at > 0) {
    root.Set("remoteFetchedAt", json::Value::Integer(fetched_at));
    root.Set("remoteSha256", json::Value::String(Text(*item, "remoteSha256")));
    root.Set("remoteBytes",
             json::Value::Integer(Number(*item, "remoteBytes", 0)));
  }
  if (const std::string remote_error = Text(*item, "remoteError");
      !remote_error.empty()) {
    root.Set("remoteError", json::Value::String(remote_error));
  }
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
