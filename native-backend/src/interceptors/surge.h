#ifndef AQUASCOPE_INTERCEPTORS_SURGE_H
#define AQUASCOPE_INTERCEPTORS_SURGE_H

#include <cstdint>
#include <functional>
#include <memory>
#include <regex>
#include <string>
#include <vector>

#include "chain.h"
#include "../script/host.h"
#include "../storage/json_value.h"

namespace aquascope::interceptors {

enum class SurgePolicy {
  kDirect = 0,
  kProxy,
  kReject,
  kRejectDrop,
};

enum class SurgeMatchType {
  kDomain = 0,
  kDomainSuffix,
  kDomainKeyword,
  kIpCidr,
  kIpCidr6,
  kUrlRegex,
  kUserAgent,
  kDestPort,
  kFinal,
};

struct SurgeRule {
  bool enabled = true;
  std::string name;
  SurgeMatchType type = SurgeMatchType::kDomain;
  std::string value;
  std::string policy_name;
  SurgePolicy policy = SurgePolicy::kDirect;
  bool no_resolve = false;
  std::shared_ptr<std::regex> url_regex;
  unsigned char network[16] = {};
  int prefix = 0;
  int port_low = -1;
  int port_high = -1;
};

struct SurgeHeaderRewrite {
  std::shared_ptr<std::regex> pattern;
  bool response = false;
  std::string action;
  std::string name;
  std::string value;
};

struct SurgeUrlRewrite {
  std::shared_ptr<std::regex> pattern;
  std::string target;
  int status = 302;
};

struct SurgeMapLocal {
  std::shared_ptr<std::regex> pattern;
  std::string path;
  int status = 200;
  // Set when the mapped file is embedded in the plugin's `files` map. The
  // runtime serves it directly and never writes it to disk.
  std::string body;
  bool embedded = false;
};

struct SurgeScript {
  std::shared_ptr<std::regex> pattern;
  bool response = false;
  std::string script_path;
  std::string source;
  std::string argument;
  bool requires_body = false;
};

struct SurgePlugin {
  std::string id;
  std::string name;
  std::string description;
  std::vector<SurgeRule> rules;
  std::vector<SurgeUrlRewrite> rewrites;
  std::vector<SurgeMapLocal> maps;
  std::vector<SurgeHeaderRewrite> header_rewrites;
  std::vector<SurgeScript> scripts;
  std::vector<std::string> mitm_hostnames;
};

struct SurgeMatch {
  const SurgeRule* rule = nullptr;
  std::string label;
};

class SurgeTable {
 public:
  static bool Load(const json::Value& surge_document,
                   const json::Value& plugin_document,
                   const std::string& support_root, SurgeTable* out,
                   std::string* error);
  SurgeMatch Find(const std::string& url,
                  const std::vector<aquascope::http1::Header>& headers) const;
  bool enabled() const { return enabled_; }
  std::size_t Size() const { return rules_.size(); }
  const std::vector<SurgePlugin>& plugins() const { return plugins_; }
  // Union of every enabled plugin's `[MITM]` hostname entries, in plugin order.
  // Entries keep a leading '-' when the module excludes a host. The runtime
  // uses this list to extend TLS decryption to hosts a module explicitly asks
  // for; it is derived state and is never written into the proxy config.
  std::vector<std::string> MitmHostnames() const;
  const std::string& support_root() const { return root_; }

 private:
  bool enabled_ = true;
  std::string root_;
  std::vector<SurgeRule> rules_;
  std::vector<SurgePlugin> plugins_;
};

class SurgeInterceptor : public Interceptor {
 public:
  SurgeInterceptor(SurgeTable table, script::FetchHandler fetch = nullptr,
                   script::RequestFetchHandler request_fetch = nullptr);
  std::string name() const override { return "surge"; }
  int priority() const override { return -100; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override;

 private:
  bool ApplyRequestRules(Exchange* exchange);
  bool RunPluginRequest(Exchange* exchange, std::string* error,
                        bool body_available);
  bool RunPluginExecute(Exchange* exchange, std::string* error);
  bool RunPluginResponse(Exchange* exchange, std::string* error);
  SurgeTable table_;
  script::FetchHandler fetch_;
  script::RequestFetchHandler request_fetch_;
};

// Parses a Surge rule line such as `DOMAIN-SUFFIX,example.com,REJECT` or
// `FINAL,DIRECT`. Exposed for tests and for module `[Rule]` sections.
bool ParseSurgeRuleLine(const std::string& line, SurgeRule* out,
                        std::string* error);

// Parses a Surge module/plugin text (`.sgmodule` style) into structured
// sections. Unsupported sections are ignored so a community module can be
// imported without dropping the sections Aquascope implements.
bool ParseSurgeModule(const std::string& text, const std::string& plugin_name,
                      SurgePlugin* out, std::string* error);

}  // namespace aquascope::interceptors

#endif
