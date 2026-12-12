#ifndef AQUASCOPE_INTERCEPTORS_MAP_H
#define AQUASCOPE_INTERCEPTORS_MAP_H

#include <functional>
#include <string>
#include <vector>

#include "chain.h"
#include "../common/environment.h"
#include "../storage/json_value.h"

namespace aquascope::interceptors {

struct MapItem {
  std::string script;
  int status_code = 200;
  std::vector<aquascope::http1::Header> headers;
  std::string body;
  std::string body_type;
  std::string body_file;
};

struct MapRule {
  std::string name;
  std::string url;
  std::string type;
  bool enabled = true;
  std::string item_path;
  MapItem item;
};

using RuleItemLoader =
    std::function<bool(const std::string& path, json::Value* out,
                       std::string* error)>;

using MapScriptRunner =
    std::function<bool(const std::string& source,
                       const std::string& request_json,
                       const std::function<bool()>& cancelled,
                       std::string* response_json, std::string* error)>;

class MapTable {
 public:
  bool Load(const json::Value& document, const RuleItemLoader& loader,
            std::string* error);
  void AddRule(MapRule rule);
  const MapRule* Find(const std::string& url) const;
  bool enabled() const { return enabled_; }
  void SetEnabled(bool enabled) { enabled_ = enabled; }
  std::size_t Size() const { return rules_.size(); }

 private:
  bool enabled_ = true;
  std::vector<MapRule> rules_;
};

class MapInterceptor : public Interceptor {
 public:
  explicit MapInterceptor(MapTable table, MapScriptRunner runner = nullptr,
                          environment::Config env = {});
  std::string name() const override { return "map"; }
  int priority() const override { return 0; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override;

 private:
  bool ApplyRule(const MapRule& rule, Exchange* exchange, std::string* error);

  MapTable table_;
  MapScriptRunner runner_;
  environment::Config env_;
};

}  // namespace aquascope::interceptors

#endif