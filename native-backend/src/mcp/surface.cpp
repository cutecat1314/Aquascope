#include "surface.h"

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
    {"create_redirect", false},
    {"create_rewrite", false},
    {"create_script", false},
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
    {"remove_rewrite_rule", true},
    {"remove_script", true},
    {"replay_flow", false},
    {"search_flows", false},
    {"send_request", false},
    {"set_hosts_enabled", false},
    {"set_system_proxy", true},
    {"toggle_recording", true},
    {"update_block", false},
    {"update_breakpoint", false},
    {"update_map_local", false},
    {"update_redirect", false},
    {"update_rewrite", false},
    {"update_script", false},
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

std::string ToolListBody(const json::Value& id) {
  json::Value tools = json::Value::Array();
  for (const auto& tool : kTools) {
    json::Value item = json::Value::Object();
    item.Set("name", json::Value::String(tool.name));
    item.Set("description", json::Value::String(tool.name));
    auto schema=json::Value::Object();schema.Set("type",json::Value::String("object"));
    auto properties=json::Value::Object();
    for(const auto* name:{"url","method","body","name","type","replacement","pattern","query","target_url","script","token","file","language","direction","list","remoteUrl"}){auto field=json::Value::Object();field.Set("type",json::Value::String("string"));properties.Set(name,field);}
    for(const auto* name:{"id","recordId","index","limit","length","offset","start","count","nowMs","status_code","replayId"}){auto field=json::Value::Object();field.Set("type",json::Value::String("integer"));properties.Set(name,field);}
    for(const auto* name:{"enabled","interceptRequest","interceptResponse","use_regex"}){auto field=json::Value::Object();field.Set("type",json::Value::String("boolean"));properties.Set(name,field);}
    for(const auto* name:{"headers","operations","urls","patterns"})properties.Set(name,json::Value::Object());
    schema.Set("properties",properties);schema.Set("additionalProperties",json::Value::Bool(true));item.Set("inputSchema",schema);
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

std::string RedactValue(const json::Value& value,
                        const std::vector<std::string>& sensitive) {
  const auto is_sensitive = [&sensitive](const std::string& name) {
    std::string lowered = name;
    for (char& ch : lowered) {
      ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    }
    for (const auto& key : sensitive) {
      if (key == lowered) {
        return true;
      }
    }
    return false;
  };
  if (value.IsObject()) {
    const json::Value* name = value.Find("name");
    const json::Value* field_value = value.Find("value");
    if (name != nullptr && name->IsString() && field_value != nullptr &&
        field_value->IsString() && is_sensitive(name->string_value)) {
      json::Value copy = value;
      copy.Set("value", json::Value::String("***"));
      return json::Serialize(copy);
    }
    json::Value object = json::Value::Object();
    for (const auto& entry : value.object) {
      object.Set(entry.first,
                 is_sensitive(entry.first)
                     ? json::Value::String("***")
                     : json::Value::String(RedactValue(entry.second, sensitive)));
    }
    return json::Serialize(object);
  }
  if (value.IsArray()) {
    json::Value array = json::Value::Array();
    for (const auto& item : value.array) {
      json::Value parsed;
      const std::string text = RedactValue(item, sensitive);
      if (json::Parse(text, &parsed).ok) {
        array.Push(parsed);
      } else {
        array.Push(json::Value::String(text));
      }
    }
    return json::Serialize(array);
  }
  return json::Serialize(value);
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
  return RedactValue(document, sensitive_keys);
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