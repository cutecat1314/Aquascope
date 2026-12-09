#ifndef AQUASCOPE_STORAGE_CONFIG_STORE_H
#define AQUASCOPE_STORAGE_CONFIG_STORE_H

#include <cstdint>
#include <string>
#include <vector>

#include "../storage/json_value.h"

namespace aquascope::storage {

struct PlatformDefaults {
  bool is_desktop = false;
  std::string proxy_pass_domains = "";
};

enum class ConfigLoadStatus { kOk = 0, kParseError = 1 };

struct ConfigLoadResult {
  ConfigLoadStatus status = ConfigLoadStatus::kOk;
  std::string error;
  json::Value normalized = json::Value::Object();
  std::vector<std::string> unknown_keys;
};

ConfigLoadResult LoadConfig(const std::string& text,
                            const PlatformDefaults& defaults);

std::string SerializeConfig(const ConfigLoadResult& result);

}  // namespace aquascope::storage

#endif