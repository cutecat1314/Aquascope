#include "map.h"

#include <fstream>
#include <sstream>

#include "../common/environment.h"
#include "../common/match.h"

namespace aquascope::interceptors {
namespace {

bool ReadFile(const std::string& path, std::string* out, std::string* error) {
  std::ifstream stream(path, std::ios::binary);
  if (!stream) {
    if (error != nullptr) {
      *error = "map_body_file_unreadable";
    }
    return false;
  }
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  *out = buffer.str();
  return true;
}

MapItem ParseItem(const json::Value& document) {
  MapItem item;
  if (!document.IsObject()) {
    return item;
  }
  const json::Value* script = document.Find("script");
  const json::Value* status = document.Find("statusCode");
  const json::Value* body = document.Find("body");
  const json::Value* body_type = document.Find("bodyType");
  const json::Value* body_file = document.Find("bodyFile");
  item.script = script != nullptr ? script->AsString("") : "";
  item.status_code = status != nullptr ? static_cast<int>(status->AsInt(200)) : 200;
  item.body = body != nullptr ? body->AsString("") : "";
  item.body_type = body_type != nullptr ? body_type->AsString("") : "";
  item.body_file = body_file != nullptr ? body_file->AsString("") : "";
  const json::Value* headers = document.Find("headers");
  if (headers != nullptr && headers->IsObject()) {
    for (const auto& entry : headers->object) {
      if (entry.second.IsString()) {
        item.headers.push_back({entry.first, entry.second.string_value});
      } else if (entry.second.IsArray()) {
        for (const json::Value& value : entry.second.array) {
          if (value.IsString()) {
            item.headers.push_back({entry.first, value.string_value});
          }
        }
      }
    }
  }
  return item;
}

std::string JsonString(const std::string& value) {
  std::string output = "\"";
  for (const char ch : value) {
    switch (ch) {
      case '"':
        output.append("\\\"");
        break;
      case '\\':
        output.append("\\\\");
        break;
      case '\n':
        output.append("\\n");
        break;
      case '\r':
        output.append("\\r");
        break;
      case '\t':
        output.append("\\t");
        break;
      default:
        output.push_back(ch);
        break;
    }
  }
  output.push_back('"');
  return output;
}

std::string RequestJson(const Exchange& exchange) {
  std::string json = "{\"method\":" + JsonString(exchange.method) +
                     ",\"url\":" + JsonString(exchange.url) +
                     ",\"headers\":[";
  for (std::size_t index = 0; index < exchange.request_headers.size(); ++index) {
    if (index != 0) {
      json.push_back(',');
    }
    json += "[" + JsonString(exchange.request_headers[index].name) + "," +
            JsonString(exchange.request_headers[index].value) + "]";
  }
  json += "],\"body\":" + JsonString(exchange.request_body) + "}";
  return json;
}

bool ApplyScriptResponse(const std::string& response_json, Exchange* exchange,
                         std::string* error) {
  json::Value document;
  const json::ParseResult parsed = json::Parse(response_json, &document);
  if (!parsed.ok || !document.IsObject()) {
    if (error != nullptr) {
      *error = "map_script_invalid_response";
    }
    return false;
  }
  const json::Value* status = document.Find("statusCode");
  if (status == nullptr) {
    status = document.Find("status");
  }
  exchange->status = status != nullptr ? static_cast<int>(status->AsInt(200)) : 200;
  exchange->response_headers.clear();
  const json::Value* headers = document.Find("headers");
  if (headers != nullptr && headers->IsObject()) {
    for (const auto& entry : headers->object) {
      if (entry.second.IsString()) {
        exchange->response_headers.push_back(
            {entry.first, entry.second.string_value});
      } else if (entry.second.IsArray()) {
        for (const json::Value& value : entry.second.array) {
          if (value.IsString()) {
            exchange->response_headers.push_back({entry.first,
                                                  value.string_value});
          }
        }
      }
    }
  }
  std::string body;
  const json::Value* body_value = document.Find("body");
  if (body_value != nullptr && body_value->IsString()) {
    body = body_value->string_value;
  } else if (body_value != nullptr && body_value->IsObject()) {
    body = json::Serialize(*body_value);
  }
  exchange->response_body = body;
  exchange->synthetic_response = true;
  return true;
}

}  // namespace

bool MapTable::Load(const json::Value& document, const RuleItemLoader& loader,
                    std::string* error) {
  if (!document.IsObject()) {
    if (error != nullptr) {
      *error = "invalid_map_document";
    }
    return false;
  }
  MapTable table;
  const json::Value* enabled = document.Find("enabled");
  table.enabled_ = enabled == nullptr || enabled->AsBool(true);
  const json::Value* rules = document.Find("rules");
  if (rules == nullptr) rules = document.Find("list");
  if (rules != nullptr && rules->IsArray()) {
    for (const json::Value& element : rules->array) {
      if (!element.IsObject()) {
        continue;
      }
      MapRule rule;
      const json::Value* name = element.Find("name");
      const json::Value* url = element.Find("url");
      const json::Value* type = element.Find("type");
      const json::Value* rule_enabled = element.Find("enabled");
      const json::Value* item_path = element.Find("itemPath");
      rule.name = name != nullptr ? name->AsString("") : "";
      rule.url = url != nullptr ? url->AsString("") : "";
      rule.type = type != nullptr ? type->AsString("local") : "local";
      rule.enabled = rule_enabled == nullptr || rule_enabled->AsBool(true);
      rule.item_path = item_path != nullptr ? item_path->AsString("") : "";
      const json::Value* inline_item = element.Find("item");
      if (inline_item != nullptr) rule.item = ParseItem(*inline_item);
      if (inline_item == nullptr && !rule.item_path.empty() && loader) {
        json::Value loaded;
        std::string load_error;
        if (!loader(rule.item_path, &loaded, &load_error)) {
          if (error != nullptr) {
            *error = load_error.empty() ? "map_item_load_failed" : load_error;
          }
          return false;
        }
        rule.item = ParseItem(loaded);
      }
      table.rules_.push_back(std::move(rule));
    }
  }
  *this = std::move(table);
  return true;
}

void MapTable::AddRule(MapRule rule) { rules_.push_back(std::move(rule)); }

const MapRule* MapTable::Find(const std::string& url) const {
  if (!enabled_ || url.empty()) {
    return nullptr;
  }
  for (const MapRule& rule : rules_) {
    if (!rule.enabled) {
      continue;
    }
    if (common::MatchUrl(rule.url, url).matched) {
      return &rule;
    }
  }
  return nullptr;
}

MapInterceptor::MapInterceptor(MapTable table, MapScriptRunner runner,
                               environment::Config env)
    : table_(std::move(table)), runner_(std::move(runner)),
      env_(std::move(env)) {}

bool MapInterceptor::Run(Hook hook, Exchange* exchange, std::string* error) {
  if (exchange == nullptr || hook != Hook::kExecute) {
    return false;
  }
  const MapRule* rule = table_.Find(exchange->url);
  if (rule == nullptr) {
    return false;
  }
  return ApplyRule(*rule, exchange, error);
}

bool MapInterceptor::ApplyRule(const MapRule& rule, Exchange* exchange,
                               std::string* error) {
  environment::BuiltinSources sources = environment::DefaultBuiltinSources();

  if (rule.type == "script") {
    if (!runner_) {
      if (error != nullptr) {
        *error = "map_script_runner_missing";
      }
      return false;
    }
    std::string response_json;
    std::string run_error;
    if (!runner_(rule.item.script, RequestJson(*exchange), exchange->cancelled,
                 &response_json, &run_error)) {
      if (error != nullptr) {
        *error = run_error.empty() ? "map_script_failed" : run_error;
      }
      return false;
    }
    return ApplyScriptResponse(response_json, exchange, error);
  }

  exchange->status = rule.item.status_code;
  exchange->response_headers.clear();
  for (const auto& header : rule.item.headers) {
    exchange->response_headers.push_back(
        {header.name, environment::Render(env_, header.value, sources)});
  }
  std::string body;
  if (rule.item.body_type == "file") {
    if (!ReadFile(rule.item.body_file, &body, error)) {
      return false;
    }
  } else {
    body = environment::Render(env_, rule.item.body, sources);
  }
  exchange->response_body = body;
  exchange->synthetic_response = true;
  return true;
}

}  // namespace aquascope::interceptors
