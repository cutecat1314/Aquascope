#include "config_store.h"

#include <set>

namespace aquascope::storage {
namespace {

const std::set<std::string>& KnownKeys() {
  static const std::set<std::string> keys = {
      "port",           "enableSsl",       "startup",
      "enableSystemProxy", "enableDesktop", "enableSocks5",
      "proxyPassDomains", "externalProxy", "appWhitelist",
      "appWhitelistEnabled", "appBlacklist", "historyCacheTime",
      "enabledHttp2",   "whitelist",       "blacklist",
  };
  return keys;
}

bool BoolOf(const json::Value& object, const char* key, bool fallback) {
  const json::Value* value = object.Find(key);
  return value != nullptr ? value->AsBool(fallback) : fallback;
}

int64_t IntOf(const json::Value& object, const char* key, int64_t fallback) {
  const json::Value* value = object.Find(key);
  return value != nullptr ? value->AsInt(fallback) : fallback;
}

json::Value StringsOf(const json::Value& object, const char* key) {
  const json::Value* value = object.Find(key);
  if (value == nullptr) {
    return json::Value::Array();
  }
  std::vector<std::string> values;
  if (!value->AsStringArray(&values)) {
    return json::Value::Array();
  }
  json::Value array = json::Value::Array();
  for (const std::string& item : values) {
    array.Push(json::Value::String(item));
  }
  return array;
}

json::Value NormalizeHostList(const json::Value* source, bool default_enabled,
                              const std::vector<std::string>& default_patterns) {
  json::Value list = json::Value::Array();
  bool enabled = default_enabled;
  if (source == nullptr) {
    for (const std::string& pattern : default_patterns) {
      list.Push(json::Value::String(pattern));
    }
  } else {
    const json::Value* patterns = source->Find("list");
    if (patterns != nullptr && patterns->IsArray()) {
      for (const json::Value& item : patterns->array) {
        if (item.IsString()) {
          list.Push(json::Value::String(item.string_value));
        }
      }
    }
    enabled = source->Find("enabled") != nullptr
                  ? source->Find("enabled")->AsBool(false)
                  : false;
  }
  json::Value result = json::Value::Object();
  result.Set("list", std::move(list));
  result.Set("enabled", json::Value::Bool(enabled));
  return result;
}

json::Value NormalizeExternalProxy(const json::Value* source) {
  if (source == nullptr || !source->IsObject()) {
    return json::Value::Null();
  }
  const auto string_or_null = [source](const char* key) {
    const json::Value* value = source->Find(key);
    if (value != nullptr && value->IsString()) {
      return json::Value::String(value->string_value);
    }
    return json::Value::Null();
  };
  json::Value result = json::Value::Object();
  result.Set("enabled", json::Value::Bool(
                            source->Find("enabled") != nullptr &&
                            source->Find("enabled")->AsBool(false)));
  result.Set("capturePacket",
             json::Value::Bool(source->Find("capturePacket") != nullptr
                                   ? source->Find("capturePacket")->AsBool(true)
                                   : true));
  const json::Value* host = source->Find("host");
  result.Set("host", host != nullptr && host->IsString()
                         ? json::Value::String(host->string_value)
                         : json::Value::String("127.0.0.1"));
  const json::Value* port = source->Find("port");
  result.Set("port", port != nullptr && port->IsNumber() ? json::Value::Number(port->number_text)
                                                          : json::Value::Null());
  result.Set("username", string_or_null("username"));
  result.Set("password", string_or_null("password"));
  return result;
}

}  // namespace

ConfigLoadResult LoadConfig(const std::string& text,
                            const PlatformDefaults& defaults) {
  ConfigLoadResult result;
  json::Value source;
  const json::ParseResult parsed = json::Parse(text, &source);
  if (!parsed.ok) {
    result.status = ConfigLoadStatus::kParseError;
    result.error = parsed.error;
    return result;
  }
  if (!source.IsObject()) {
    result.status = ConfigLoadStatus::kParseError;
    result.error = "config_not_object";
    return result;
  }

  json::Value normalized = json::Value::Object();
  normalized.Set("port", json::Value::Integer(
                             IntOf(source, "port", 9099)));
  normalized.Set("enableSsl", json::Value::Bool(
                                  source.Find("enableSsl") != nullptr &&
                                  source.Find("enableSsl")->AsBool(false)));
  const json::Value* startup = source.Find("startup");
  normalized.Set("startup",
                 json::Value::Bool(startup != nullptr
                                       ? startup->AsBool(defaults.is_desktop)
                                       : defaults.is_desktop));
  const json::Value* system_proxy = source.Find("enableSystemProxy");
  const json::Value* legacy_desktop = source.Find("enableDesktop");
  const bool system_proxy_value =
      system_proxy != nullptr
          ? system_proxy->AsBool(true)
          : (legacy_desktop != nullptr ? legacy_desktop->AsBool(true) : true);
  normalized.Set("enableSystemProxy", json::Value::Bool(system_proxy_value));
  normalized.Set("enableSocks5", json::Value::Bool(BoolOf(source, "enableSocks5", true)));
  normalized.Set("proxyPassDomains",
                 source.Find("proxyPassDomains") != nullptr &&
                         source.Find("proxyPassDomains")->IsString()
                     ? json::Value::String(
                           source.Find("proxyPassDomains")->string_value)
                     : json::Value::String(defaults.proxy_pass_domains));
  normalized.Set("externalProxy",
                 NormalizeExternalProxy(source.Find("externalProxy")));
  normalized.Set("appWhitelist", StringsOf(source, "appWhitelist"));
  normalized.Set("appWhitelistEnabled",
                 json::Value::Bool(BoolOf(source, "appWhitelistEnabled", true)));
  const json::Value* app_blacklist = source.Find("appBlacklist");
  if (app_blacklist == nullptr || app_blacklist->IsNull()) {
    normalized.Set("appBlacklist", json::Value::Null());
  } else if (app_blacklist->IsArray()) {
    normalized.Set("appBlacklist", StringsOf(source, "appBlacklist"));
  } else {
    normalized.Set("appBlacklist", json::Value::Null());
  }
  normalized.Set("historyCacheTime",
                 json::Value::Integer(IntOf(source, "historyCacheTime", 0)));
  normalized.Set("enabledHttp2",
                 json::Value::Bool(BoolOf(source, "enabledHttp2", false)));
  normalized.Set("whitelist", NormalizeHostList(source.Find("whitelist"), false, {}));
  normalized.Set("blacklist",
                 NormalizeHostList(source.Find("blacklist"), true,
                                   {".*.apple.com", ".*.icloud.com"}));

  for (const auto& entry : source.object) {
    if (KnownKeys().count(entry.first) == 0) {
      result.unknown_keys.push_back(entry.first);
    }
  }
  result.normalized = std::move(normalized);
  result.status = ConfigLoadStatus::kOk;
  return result;
}

std::string SerializeConfig(const ConfigLoadResult& result) {
  return json::Serialize(result.normalized);
}

}  // namespace aquascope::storage