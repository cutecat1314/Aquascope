#include "dispatcher.h"

#include <cstdio>
#include <algorithm>
#include <string>
#include <vector>

#include "../storage/json_value.h"
#include "../tools/advanced.h"

namespace aquascope::mcp {
namespace {

constexpr uint32_t kListLimit = 200;

std::string Base64(const std::string& input) {
  static const char* alphabet =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string output;
  std::size_t position = 0;
  while (position < input.size()) {
    const unsigned char first = static_cast<unsigned char>(input[position]);
    const unsigned char second = position + 1 < input.size()
                                     ? static_cast<unsigned char>(input[position + 1])
                                     : 0;
    const unsigned char third = position + 2 < input.size()
                                    ? static_cast<unsigned char>(input[position + 2])
                                    : 0;
    output.push_back(alphabet[first >> 2]);
    output.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
    output.push_back(position + 1 < input.size()
                         ? alphabet[((second & 0x0f) << 2) | (third >> 6)]
                         : '=');
    output.push_back(position + 2 < input.size() ? alphabet[third & 0x3f] : '=');
    position += 3;
  }
  return output;
}

const json::Value* Find(const json::Value& value, const std::string& key) {
  return value.IsObject() ? value.Find(key) : nullptr;
}

std::string Text(const json::Value& args, const std::string& key,
                 const std::string& fallback = "") {
  const json::Value* value = Find(args, key);
  return value != nullptr ? value->AsString(fallback) : fallback;
}

int64_t Number(const json::Value& args, const std::string& key,
               int64_t fallback = 0) {
  const json::Value* value = Find(args, key);
  return value != nullptr ? value->AsInt(fallback) : fallback;
}

json::Value SummaryJson(const query::RecordSummary& summary) {
  json::Value item = json::Value::Object();
  item.Set("recordId", json::Value::Integer(static_cast<int64_t>(summary.record_id)));
  item.Set("method", json::Value::String(summary.method));
  item.Set("url", json::Value::String(summary.url));
  item.Set("status", json::Value::Integer(summary.status));
  item.Set("requestBytes",
           json::Value::Integer(static_cast<int64_t>(summary.request_bytes)));
  item.Set("responseBytes",
           json::Value::Integer(static_cast<int64_t>(summary.response_bytes)));
  item.Set("startedMs", json::Value::Integer(summary.started_ms));
  return item;
}


McpCallResult ListFlows(McpContext& context) {
  McpCallResult result;
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  query::QueryPage page;
  if (context.index->Query(0, kListLimit, &page) != query::QueryStatus::kOk) {
    result.error = "query_failed";
    return result;
  }
  json::Value records = json::Value::Array();
  for (const auto& summary : page.items) {
    records.Push(SummaryJson(summary));
  }
  json::Value root = json::Value::Object();
  root.Set("records", records);
  root.Set("total", json::Value::Integer(page.total));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult SearchFlows(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  json::Value args;
  if (!json::Parse(arguments, &args).ok || !args.IsObject()) {
    args = json::Value::Object();
  }
  query::QueryPage page;
  if (context.index->Query(0, kListLimit, &page) != query::QueryStatus::kOk) {
    result.error = "query_failed";
    return result;
  }
  std::vector<query::SearchDocument> documents;
  documents.reserve(page.items.size());
  for (const auto& summary : page.items) {
    query::SearchDocument document;
    document.record_id = summary.record_id;
    document.method = summary.method;
    document.url = summary.url;
    document.status = summary.status;
    document.started_ms = summary.started_ms;
    documents.push_back(std::move(document));
  }
  query::SearchQuery query;
  query.keyword = Text(args, "query");
  query.offset = static_cast<uint32_t>(Number(args, "offset", 0));
  query.limit = static_cast<uint32_t>(Number(args, "limit", 50));
  query.fields = {query::SearchField::kUrl};
  if (query.limit == 0) {
    query.limit = 50;
  }
  const query::SearchResult search =
      query::Search(documents, query, Number(args, "nowMs", 0));
  json::Value hits = json::Value::Array();
  for (const auto& hit : search.hits) {
    json::Value item = json::Value::Object();
    item.Set("recordId", json::Value::Integer(static_cast<int64_t>(hit.record_id)));
    item.Set("method", json::Value::String(hit.method));
    item.Set("url", json::Value::String(hit.url));
    item.Set("status", json::Value::Integer(hit.status));
    hits.Push(item);
  }
  json::Value root = json::Value::Object();
  root.Set("hits", hits);
  root.Set("total", json::Value::Integer(search.total));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult GetFlowDetail(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  query::RecordSummary summary;
  if (context.index->Find(static_cast<uint64_t>(Number(args, "recordId")),
                          &summary) != query::QueryStatus::kOk) {
    result.error = "record_not_found";
    return result;
  }
  result.ok = true;
  result.result_json = json::Serialize(SummaryJson(summary));
  return result;
}

McpCallResult GetFlowBody(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.redact_content) {
    result.error = "raw_content_redacted";
    return result;
  }
  if (context.index == nullptr || context.bodies == nullptr) {
    result.error = "body_store_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  const uint64_t record_id = static_cast<uint64_t>(Number(args, "recordId"));
  const std::string direction = Text(args, "direction", "response");
  query::RecordSummary summary;
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    result.error = "record_not_found";
    return result;
  }
  const uint64_t body_id =
      direction == "request" ? summary.request_body_id : summary.response_body_id;
  const auto offset=Number(args,"offset",0),length=Number(args,"length",4096);
  capture::BodyMeta meta;
  if(context.bodies->Meta(body_id,&meta)!=capture::BodyStatus::kOk){result.error="body_not_found";return result;}
  if(offset<0||static_cast<uint64_t>(offset)>meta.total_bytes){result.error="invalid_offset";return result;}
  if(length<0||length>65536){result.error="invalid_length";return result;}
  std::string data;
  auto count=std::min<uint64_t>(static_cast<uint64_t>(length),meta.total_bytes-static_cast<uint64_t>(offset));
  if(context.bodies->Read(body_id,static_cast<uint64_t>(offset),static_cast<std::size_t>(count),&data)!=capture::BodyStatus::kOk){result.error="body_read_failed";return result;}
  json::Value root = json::Value::Object();
  root.Set("base64", json::Value::String(Base64(data)));
  root.Set("length", json::Value::Integer(static_cast<int64_t>(data.size())));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult GetFlowMessages(const std::string& arguments,
                              McpContext& context) {
  McpCallResult result;
  if (context.redact_content) {
    result.error = "raw_content_redacted";
    return result;
  }
  if (context.index == nullptr) {
    result.error = "index_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  std::vector<std::string> frames;
  if (context.index->FramePage(
          static_cast<uint64_t>(Number(args, "recordId")),
          static_cast<uint32_t>(Number(args, "start")),
          static_cast<uint32_t>(Number(args, "count", 50)), &frames) !=
      query::QueryStatus::kOk) {
    result.error = "frames_not_found";
    return result;
  }
  json::Value items = json::Value::Array();
  for (const auto& frame : frames) {
    items.Push(json::Value::String(frame));
  }
  json::Value root = json::Value::Object();
  root.Set("frames", items);
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult ListHistories(const std::string& arguments,
                            McpContext& context) {
  McpCallResult result;
  if (context.history == nullptr) {
    result.error = "history_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  capture::HistoryIndex index;
  std::string error;
  if (!context.history->LoadIndex(&index, &error)) {
    result.error = error.empty() ? "history_index_failed" : error;
    return result;
  }
  const auto page = capture::HistoryCoordinator::Page(
      index, static_cast<uint32_t>(Number(args, "offset", 0)),
      static_cast<uint32_t>(Number(args, "limit", 50)));
  json::Value items = json::Value::Array();
  for (const auto& entry : page) {
    json::Value item = json::Value::Object();
    item.Set("name", json::Value::String(entry.name));
    item.Set("path", json::Value::String(entry.path));
    item.Set("requestLength",
             json::Value::Integer(static_cast<int64_t>(entry.request_length)));
    item.Set("fileSize", json::Value::Integer(entry.file_size));
    item.Set("createTime", json::Value::Integer(entry.create_time_ms));
    items.Push(item);
  }
  json::Value root = json::Value::Object();
  root.Set("items", items);
  root.Set("generation", json::Value::String(index.generation));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult SendRequest(const std::string& arguments, const McpContext& context) {
  McpCallResult result;
  json::Value args = json::Value::Object();
  if (!json::Parse(arguments, &args).ok || !args.IsObject()) {
    result.error = "invalid_arguments";
    return result;
  }
  tools::HttpSpec spec;
  spec.ca_directory=context.ca_directory;spec.ca_pem=context.ca_pem;
  // An MCP client is untrusted input: it may only reach public addresses.
  spec.scope = tools::OutboundScope::kPublicOnly;
  spec.method = Text(args, "method", "GET");
  spec.url = Text(args, "url");
  spec.body = Text(args, "body");
  if (spec.url.empty()) {
    result.error = "url_missing";
    return result;
  }
  const json::Value* headers = Find(args, "headers");
  if (headers != nullptr && headers->IsArray()) {
    for (const auto& header : headers->array) {
      spec.headers.push_back({Text(header, "name"), Text(header, "value")});
    }
  }
  const auto outcome = tools::ExecuteHttp(spec);
  if (!outcome.ok) {
    result.error = outcome.error;
    return result;
  }
  json::Value root = json::Value::Object();
  root.Set("status", json::Value::Integer(outcome.status));
  if (!context.redact_content)
    root.Set("body", json::Value::String(outcome.body));
  else
    root.Set("bodyRedacted", json::Value::Bool(true));
  root.Set("elapsedMs", json::Value::Integer(outcome.elapsed_ms));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}

McpCallResult ReplayFlow(const std::string& arguments, McpContext& context) {
  McpCallResult result;
  if (context.replay == nullptr) {
    result.error = "replay_unavailable";
    return result;
  }
  json::Value args = json::Value::Object();
  json::Parse(arguments, &args);
  const auto outcome =
      context.replay->Execute(static_cast<uint64_t>(Number(args, "replayId")));
  if (!outcome.ok) {
    result.error = outcome.error;
    return result;
  }
  json::Value root = json::Value::Object();
  root.Set("status", json::Value::Integer(outcome.status));
  if (!context.redact_content)
    root.Set("body", json::Value::String(outcome.body));
  else
    root.Set("bodyRedacted", json::Value::Bool(true));
  result.ok = true;
  result.result_json = json::Serialize(root);
  return result;
}


McpCallResult SuccessResult(const std::string& json) {
  McpCallResult result;
  result.ok = true;
  result.result_json = json;
  return result;
}

McpCallResult ErrorResult(const std::string& error) {
  McpCallResult result;
  result.ok = false;
  result.error = error;
  return result;
}

bool ParseArgs(const std::string& text, json::Value* out) {
  if (text.empty()) {
    *out = json::Value::Object();
    return true;
  }
  return json::Parse(text, out).ok && out->IsObject();
}

McpCallResult FromRule(const RuleResult& rule) {
  if (rule.ok) {
    return SuccessResult(rule.json);
  }
  return ErrorResult(rule.error);
}

McpCallResult RuleCreate(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Create(kind, args));
}

McpCallResult RuleRemove(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Remove(kind, args));
}

McpCallResult RuleUpdate(McpContext& context, const std::string& kind,
                         const json::Value& args) {
  if (context.rules == nullptr) {
    return ErrorResult("rule_service_unavailable");
  }
  return FromRule(context.rules->Update(kind, args));
}

McpCallResult AddFavoriteTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr || context.favorites == nullptr) {
    return ErrorResult("favorite_unavailable");
  }
  const std::string id = Text(args, "id");
  if (id.empty()) {
    return ErrorResult("request_expired");
  }
  uint64_t record_id = 0;
  for (const char ch : id) {
    if (ch < '0' || ch > '9') {
      return ErrorResult("request_expired");
    }
    record_id = record_id * 10 + static_cast<uint64_t>(ch - '0');
  }
  query::RecordSummary summary;
  if (context.index->Find(record_id, &summary) != query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  capture::FavoriteRecord record;
  record.request_id = id;
  record.name = summary.url;
  record.request = json::Value::Object();
  record.request.Set("_id", json::Value::String(id));
  record.request.Set("uri", json::Value::String(summary.url));
  record.request.Set("method", json::Value::String(summary.method));
  record.request.Set("headers", json::Value::Array());
  record.request.Set("body", json::Value::String(""));
  record.has_response = false;
  const capture::FavoriteAddResult added = context.favorites->Add(std::move(record));
  if (!added.ok) {
    return ErrorResult(added.error.empty() ? "favorite_save_failed" : added.error);
  }
  return SuccessResult("{\"saved\":true,\"id\":\"" + id + "\"}");
}

McpCallResult ExportFlowCurlTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr) {
    return ErrorResult("index_unavailable");
  }
  query::RecordSummary summary;
  if (context.index->Find(static_cast<uint64_t>(Number(args, "id")), &summary) !=
      query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  tools::CurlRequest request;
  request.method = summary.method;
  request.url = summary.url;
  json::Value root = json::Value::Object();
  root.Set("curl", json::Value::String(tools::CurlExport(request)));
  return SuccessResult(json::Serialize(root));
}

McpCallResult GenerateCodeTool(const json::Value& args, McpContext& context) {
  if (context.index == nullptr) {
    return ErrorResult("index_unavailable");
  }
  query::RecordSummary summary;
  if (context.index->Find(static_cast<uint64_t>(Number(args, "id")), &summary) !=
      query::QueryStatus::kOk) {
    return ErrorResult("request_expired");
  }
  const std::string language = Text(args, "language", "curl");
  tools::CurlRequest request;
  request.method = summary.method;
  request.url = summary.url;
  std::string code;
  if (language == "curl") {
    code = tools::CurlExport(request);
  } else if (language == "fetch") {
    code = "fetch('" + summary.url + "', {method: '" + summary.method + "'})";
  } else if (language == "python") {
    code = "import requests\nrequests.request('" + summary.method + "', '" +
           summary.url + "')";
  } else {
    return ErrorResult("invalid_language");
  }
  json::Value root = json::Value::Object();
  root.Set("language", json::Value::String(language));
  root.Set("code", json::Value::String(code));
  return SuccessResult(json::Serialize(root));
}

McpCallResult ClearSessionTool(const json::Value& args, McpContext& context) {
  const json::Value* confirm = args.Find("confirm");
  if (confirm == nullptr || !confirm->IsBool() || !confirm->AsBool(false)) {
    return ErrorResult("confirm_required");
  }
  if (context.app == nullptr) {
    return ErrorResult("clear_unavailable");
  }
  const runtime::DispatchResult cleared = context.app->Handle("clear", "");
  if (!cleared.ok) {
    return ErrorResult(cleared.error);
  }
  return SuccessResult("{\"cleared\":true}");
}

McpCallResult RuntimeTool(const std::string& name, const json::Value& args,
                          McpContext& context) {
  if (!context.runtime_action) {
    McpCallResult result;
    result.ok = false;
    result.implemented = false;
    result.error = "action_unavailable:" + name;
    return result;
  }
  return context.runtime_action(name, json::Serialize(args));
}

}  // namespace

McpCallResult DispatchTool(const std::string& name,
                           const std::string& arguments_json,
                           McpContext& context) {
  json::Value arguments = json::Value::Object();
  const bool arguments_ok = ParseArgs(arguments_json, &arguments);
  if (name == "list_rules") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ListRules());
  }
  if (name == "list_hosts") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ListHosts());
  }
  if (name == "get_script_template") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    json::Value root = json::Value::Object();
    root.Set("template", json::Value::String(context.rules->ScriptTemplate()));
    return SuccessResult(json::Serialize(root));
  }
  if (name == "get_rewrite_detail") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->RewriteDetail(arguments));
  }
  if (name == "get_script_detail") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->ScriptDetail(arguments));
  }
  if (name == "create_block") {
    return RuleCreate(context, "block", arguments);
  }
  if (name == "remove_block") {
    return RuleRemove(context, "block", arguments);
  }
  if (name == "update_block") {
    return RuleUpdate(context, "block", arguments);
  }
  if (name == "create_breakpoint") {
    return RuleCreate(context, "breakpoint", arguments);
  }
  if (name == "remove_breakpoint") {
    return RuleRemove(context, "breakpoint", arguments);
  }
  if (name == "update_breakpoint") {
    return RuleUpdate(context, "breakpoint", arguments);
  }
  if (name == "create_map_local") {
    return RuleCreate(context, "map", arguments);
  }
  if (name == "remove_map_rule") {
    return RuleRemove(context, "map", arguments);
  }
  if (name == "update_map_local") {
    return RuleUpdate(context, "map", arguments);
  }
  if (name == "create_rewrite") {
    return RuleCreate(context, "rewrite", arguments);
  }
  if (name == "create_redirect") {
    json::Value redirect = arguments;
    redirect.Set("type", json::Value::String("redirect"));
    json::Value operations = json::Value::Array();
    json::Value operation = json::Value::Object();
    operation.Set("type", json::Value::String("redirect"));
    operation.Set("enabled", json::Value::Bool(true));
    operation.Set("redirectUrl", json::Value::String(Text(arguments, "target_url")));
    operations.Push(operation);
    redirect.Set("operations", operations);
    return RuleCreate(context, "rewrite", redirect);
  }
  if (name == "remove_rewrite_rule") {
    return RuleRemove(context, "rewrite", arguments);
  }
  if (name == "update_redirect" || name == "update_rewrite") {
    return RuleUpdate(context, "rewrite", arguments);
  }
  if (name == "create_script") {
    return RuleCreate(context, "script", arguments);
  }
  if (name == "remove_script") {
    return RuleRemove(context, "script", arguments);
  }
  if (name == "update_script") {
    return RuleUpdate(context, "script", arguments);
  }
  if (name == "add_host") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->AddHost(arguments));
  }
  if (name == "remove_host") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->RemoveHost(arguments));
  }
  if (name == "set_hosts_enabled") {
    if (context.rules == nullptr) {
      return ErrorResult("rule_service_unavailable");
    }
    return FromRule(context.rules->SetHostsEnabled(arguments));
  }
  if (name == "add_favorite") {
    return AddFavoriteTool(arguments, context);
  }
  if (name == "export_flow_curl") {
    return ExportFlowCurlTool(arguments, context);
  }
  if (name == "generate_code") {
    return GenerateCodeTool(arguments, context);
  }
  if (name == "clear_session") {
    return ClearSessionTool(arguments, context);
  }
  if (name == "set_system_proxy" || name == "toggle_recording" ||
      name == "enable_ssl_proxying" || name == "get_certificate_status" ||
      name == "get_ssl_proxying_list") {
    return RuntimeTool(name, arguments, context);
  }
  if (!arguments_ok) {
    return ErrorResult("invalid_arguments");
  }
  if (name == "list_flows") {
    return ListFlows(context);
  }
  if (name == "search_flows") {
    return SearchFlows(arguments_json, context);
  }
  if (name == "get_flow_detail") {
    return GetFlowDetail(arguments_json, context);
  }
  if (name == "get_flow_body") {
    return GetFlowBody(arguments_json, context);
  }
  if (name == "get_flow_messages") {
    return GetFlowMessages(arguments_json, context);
  }
  if (name == "list_histories") {
    return ListHistories(arguments_json, context);
  }
  if (name == "send_request") {
    return SendRequest(arguments_json, context);
  }
  if (name == "replay_flow") {
    return ReplayFlow(arguments_json, context);
  }
  if (name == "get_proxy_status" && context.proxy_status) {
    McpCallResult result;
    result.ok = true;
    result.result_json = context.proxy_status();
    return result;
  }
  return ErrorResult("unknown_tool");
}

}  // namespace aquascope::mcp
