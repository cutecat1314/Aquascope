#include "rules.h"

#include <algorithm>
#include <cstddef>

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

bool RemoteUrlValid(const json::Value& args) {
  if (!Has(args, "remote_url")) {
    return true;
  }
  const std::string url = Text(args, "remote_url");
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
             json::Value::Bool(Boolean(args, "intercept_request", true)));
    item.Set("interceptResponse",
             json::Value::Bool(Boolean(args, "intercept_response", true)));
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
    item.Set("remoteUrl", json::Value::String(Text(args, "remote_url")));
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
    if (Has(args, "intercept_request")) {
      item->Set("interceptRequest",
                json::Value::Bool(Boolean(args, "intercept_request")));
    }
    if (Has(args, "intercept_response")) {
      item->Set("interceptResponse",
                json::Value::Bool(Boolean(args, "intercept_response")));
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
    if (Has(args, "remote_url")) {
      item->Set("remoteUrl", json::Value::String(Text(args, "remote_url")));
    }
    if (Has(args, "enabled")) {
      item->Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    }
  }
}

json::Value RuleSummary(const json::Value& item, const std::string& kind) {
  json::Value summary = json::Value::Object();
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
  rules->Push(MakeItem(kind, args));
  json::Value root = json::Value::Object();
  root.Set("created", json::Value::Bool(true));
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
  if (Has(args, "enabled")) {
    found->second.Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    json::Value root = json::Value::Object();
    root.Set("enabled", json::Value::Bool(Boolean(args, "enabled")));
    return Success(json::Serialize(root));
  }
  const int64_t index = Number(args, "index", -1);
  json::Value* rules = found->second.Find("rules");
  if (rules == nullptr || !rules->IsArray() || index < 0 ||
      static_cast<std::size_t>(index) >= rules->array.size()) {
    return Failure("invalid_index");
  }
  rules->array.erase(rules->array.begin() + static_cast<std::ptrdiff_t>(index));
  json::Value root = json::Value::Object();
  root.Set("removed", json::Value::Bool(true));
  root.Set("index", json::Value::Integer(index));
  return Success(json::Serialize(root));
}

RuleResult RuleService::Update(const std::string& kind,
                               const json::Value& args) {
  const int64_t index = Number(args, "index", -1);
  json::Value* item = Item(kind, index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  if (kind == "script" && !RemoteUrlValid(args)) {
    return Failure("invalid_remote_url");
  }
  MergeFields(kind, args, item);
  json::Value root = json::Value::Object();
  root.Set("updated", json::Value::Bool(true));
  root.Set("index", json::Value::Integer(index));
  root.Set("url", json::Value::String(Text(*item, "url")));
  return Success(json::Serialize(root));
}

RuleResult RuleService::RewriteDetail(const json::Value& args) const {
  const int64_t index = Number(args, "index", -1);
  const json::Value* item = Item("rewrite", index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  json::Value root = json::Value::Object();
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
  const int64_t index = Number(args, "index", -1);
  const json::Value* item = Item("script", index);
  if (item == nullptr) {
    return Failure("invalid_index");
  }
  json::Value root = json::Value::Object();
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
