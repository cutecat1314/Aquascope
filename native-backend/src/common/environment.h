#ifndef AQUASCOPE_COMMON_ENVIRONMENT_H
#define AQUASCOPE_COMMON_ENVIRONMENT_H

#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::environment {

struct Variable {
  std::string key;
  std::string value;
  bool enabled = true;
};

struct Group {
  std::string id;
  std::string name;
  bool is_global = false;
  std::vector<Variable> variables;
};

struct Config {
  bool enabled = true;
  std::string active_id;
  std::vector<Group> groups;
};

struct BuiltinSources {
  std::function<int64_t()> now_ms;
  std::function<std::string(std::size_t length)> random_string;
  std::function<std::string()> uuid;
  std::function<int()> random_int;
};

Config ParseConfig(const json::Value& document);
std::map<std::string, std::string> FlatMap(const Config& config);

BuiltinSources DefaultBuiltinSources();
std::string ResolveBuiltin(const std::string& name,
                           const BuiltinSources& sources);

std::string Render(const Config& config, const std::string& input,
                   const BuiltinSources& sources = DefaultBuiltinSources());
std::string RenderBuiltinsOnly(
    const std::string& input,
    const BuiltinSources& sources = DefaultBuiltinSources());

}  // namespace aquascope::environment

#endif