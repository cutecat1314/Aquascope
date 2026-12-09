#include "environment.h"

#include <chrono>
#include <cstdio>
#include <ctime>
#include <random>

namespace aquascope::environment {
namespace {

const char* kRandomCharacters =
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";

bool IsTokenChar(char value) {
  if (value == '$' || value == '.' || value == '-' || value == '_') {
    return true;
  }
  return (value >= 'a' && value <= 'z') || (value >= 'A' && value <= 'Z') ||
         (value >= '0' && value <= '9');
}

std::string LocalTimeText(int64_t now_ms, bool with_time) {
  const std::time_t seconds = static_cast<std::time_t>(now_ms / 1000);
  std::tm local{};
#ifdef _WIN32
  localtime_s(&local, &seconds);
#else
  localtime_r(&seconds, &local);
#endif
  char buffer[32];
  if (with_time) {
    std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02d %02d:%02d:%02d",
                  local.tm_year + 1900, local.tm_mon + 1, local.tm_mday,
                  local.tm_hour, local.tm_min, local.tm_sec);
  } else {
    std::snprintf(buffer, sizeof(buffer), "%04d-%02d-%02d",
                  local.tm_year + 1900, local.tm_mon + 1, local.tm_mday);
  }
  return buffer;
}

std::string RandomString(std::size_t length) {
  static thread_local std::mt19937 generator{std::random_device{}()};
  std::uniform_int_distribution<std::size_t> distribution(
      0, sizeof(kRandomCharacters) - 2);
  std::string value;
  value.reserve(length);
  for (std::size_t index = 0; index < length; ++index) {
    value.push_back(kRandomCharacters[distribution(generator)]);
  }
  return value;
}

std::string UuidV4() {
  static thread_local std::mt19937 generator{std::random_device{}()};
  std::uniform_int_distribution<int> distribution(0, 255);
  unsigned char bytes[16];
  for (unsigned char& byte : bytes) {
    byte = static_cast<unsigned char>(distribution(generator));
  }
  bytes[6] = static_cast<unsigned char>((bytes[6] & 0x0f) | 0x40);
  bytes[8] = static_cast<unsigned char>((bytes[8] & 0x3f) | 0x80);
  char text[37];
  std::snprintf(text, sizeof(text),
                "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-"
                "%02x%02x%02x%02x%02x%02x",
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]);
  return text;
}

const Group* GlobalGroup(const Config& config) {
  for (const Group& group : config.groups) {
    if (group.is_global) {
      return &group;
    }
  }
  return nullptr;
}

const Group* ActiveGroup(const Config& config) {
  if (config.active_id.empty()) {
    return nullptr;
  }
  for (const Group& group : config.groups) {
    if (!group.is_global && group.id == config.active_id) {
      return &group;
    }
  }
  return nullptr;
}

const std::string* Lookup(const Group& group, const std::string& key) {
  for (const Variable& variable : group.variables) {
    if (variable.enabled && variable.key == key) {
      return &variable.value;
    }
  }
  return nullptr;
}

std::string ResolveUserVariable(const Config& config, const std::string& name,
                                bool* found) {
  *found = false;
  if (const Group* active = ActiveGroup(config)) {
    if (const std::string* value = Lookup(*active, name)) {
      *found = true;
      return *value;
    }
  }
  if (const Group* global = GlobalGroup(config)) {
    if (const std::string* value = Lookup(*global, name)) {
      *found = true;
      return *value;
    }
  }
  return {};
}

std::string RenderTokens(const std::string& input,
                         const std::function<std::string(
                             const std::string&, bool*)>& resolve) {
  std::string output;
  output.reserve(input.size());
  std::size_t position = 0;
  while (position < input.size()) {
    const std::size_t open = input.find("{{", position);
    if (open == std::string::npos) {
      output.append(input, position, std::string::npos);
      break;
    }
    output.append(input, position, open - position);
    const std::size_t close = input.find("}}", open + 2);
    if (close == std::string::npos) {
      output.append(input, open, std::string::npos);
      break;
    }
    std::size_t begin = open + 2;
    std::size_t end = close;
    while (begin < end && (input[begin] == ' ' || input[begin] == '\t')) {
      ++begin;
    }
    while (end > begin && (input[end - 1] == ' ' || input[end - 1] == '\t')) {
      --end;
    }
    bool valid = end > begin;
    for (std::size_t index = begin; valid && index < end; ++index) {
      valid = IsTokenChar(input[index]);
    }
    if (!valid) {
      output.append(input, open, close + 2 - open);
      position = close + 2;
      continue;
    }
    const std::string name = input.substr(begin, end - begin);
    bool found = false;
    const std::string value = resolve(name, &found);
    if (found) {
      output.append(value);
    } else {
      output.append(input, open, close + 2 - open);
    }
    position = close + 2;
  }
  return output;
}

}  // namespace

Config ParseConfig(const json::Value& document) {
  Config config;
  if (!document.IsObject()) {
    return config;
  }
  config.enabled = document.Find("enabled") == nullptr ||
                   document.Find("enabled")->AsBool(true);
  if (const json::Value* active = document.Find("activeId")) {
    if (active->IsString()) {
      config.active_id = active->string_value;
    }
  }
  const json::Value* environments = document.Find("environments");
  if (environments == nullptr) environments = document.Find("list");
  if (environments == nullptr || !environments->IsArray()) {
    return config;
  }
  for (const json::Value& element : environments->array) {
    if (!element.IsObject()) {
      continue;
    }
    Group group;
    const json::Value* id = element.Find("id");
    const json::Value* name = element.Find("name");
    const json::Value* global = element.Find("isGlobal");
    group.id = id != nullptr ? id->AsString("") : "";
    group.name = name != nullptr ? name->AsString("") : "";
    group.is_global = global != nullptr && global->AsBool(false);
    const json::Value* variables = element.Find("variables");
    if (variables != nullptr && variables->IsArray()) {
      for (const json::Value& item : variables->array) {
        if (!item.IsObject()) {
          continue;
        }
        Variable variable;
        const json::Value* key = item.Find("key");
        const json::Value* value = item.Find("value");
        const json::Value* enabled = item.Find("enabled");
        variable.key = key != nullptr ? key->AsString("") : "";
        variable.value = value != nullptr ? value->AsString("") : "";
        variable.enabled = enabled == nullptr || enabled->AsBool(true);
        group.variables.push_back(variable);
      }
    }
    config.groups.push_back(group);
  }
  return config;
}

std::map<std::string, std::string> FlatMap(const Config& config) {
  std::map<std::string, std::string> flat;
  if (!config.enabled) {
    return flat;
  }
  if (const Group* global = GlobalGroup(config)) {
    for (const Variable& variable : global->variables) {
      if (variable.enabled) {
        flat[variable.key] = variable.value;
      }
    }
  }
  if (const Group* active = ActiveGroup(config)) {
    for (const Variable& variable : active->variables) {
      if (variable.enabled) {
        flat[variable.key] = variable.value;
      }
    }
  }
  return flat;
}

BuiltinSources DefaultBuiltinSources() {
  BuiltinSources sources;
  sources.now_ms = [] {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
  };
  sources.random_string = [](std::size_t length) {
    return RandomString(length);
  };
  sources.uuid = [] { return UuidV4(); };
  sources.random_int = [] { return 0; };
  return sources;
}

std::string ResolveBuiltin(const std::string& name,
                           const BuiltinSources& sources) {
  if (name == "$date") {
    return LocalTimeText(sources.now_ms(), false);
  }
  if (name == "$datetime") {
    return LocalTimeText(sources.now_ms(), true);
  }
  if (name == "$timestamp") {
    return std::to_string(sources.now_ms() / 1000);
  }
  if (name == "$timestampMs") {
    return std::to_string(sources.now_ms());
  }
  if (name == "$guid" || name == "$uuid") {
    return sources.uuid();
  }
  if (name == "$randomString") {
    return sources.random_string(8);
  }
  if (name == "$randomInt") {
    return std::to_string(sources.random_int());
  }
  return {};
}

std::string Render(const Config& config, const std::string& input,
                   const BuiltinSources& sources) {
  if (input.empty() || input.find("{{") == std::string::npos) {
    return input;
  }
  if (!config.enabled) {
    return input;
  }
  return RenderTokens(input, [&config, &sources](const std::string& name,
                                                 bool* found) {
    if (!name.empty() && name[0] == '$') {
      std::string value = ResolveBuiltin(name, sources);
      *found = !value.empty();
      return value;
    }
    return ResolveUserVariable(config, name, found);
  });
}

std::string RenderBuiltinsOnly(const std::string& input,
                               const BuiltinSources& sources) {
  if (input.empty() || input.find("{{") == std::string::npos) {
    return input;
  }
  return RenderTokens(input, [&sources](const std::string& name, bool* found) {
    if (name.empty() || name[0] != '$') {
      *found = false;
      return std::string();
    }
    std::string value = ResolveBuiltin(name, sources);
    *found = !value.empty();
    return value;
  });
}

}  // namespace aquascope::environment