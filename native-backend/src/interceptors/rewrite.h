#ifndef AQUASCOPE_INTERCEPTORS_REWRITE_H
#define AQUASCOPE_INTERCEPTORS_REWRITE_H

#include <functional>
#include <string>
#include <vector>

#include "chain.h"
#include "../common/environment.h"
#include "../storage/json_value.h"

namespace aquascope::interceptors {

enum class RewriteRuleKind {
  kRequestReplace = 0,
  kResponseReplace = 1,
  kRequestUpdate = 2,
  kResponseUpdate = 3,
  kRedirect = 4,
};

enum class RewriteItemKind {
  kRedirect = 0,
  kReplaceRequestLine,
  kReplaceRequestHeader,
  kReplaceRequestBody,
  kReplaceResponseStatus,
  kReplaceResponseHeader,
  kReplaceResponseBody,
  kUpdateBody,
  kAddQueryParam,
  kRemoveQueryParam,
  kUpdateQueryParam,
  kAddHeader,
  kRemoveHeader,
  kUpdateHeader,
};

struct RewriteItem {
  bool enabled = true;
  RewriteItemKind kind = RewriteItemKind::kUpdateBody;
  std::string key;
  std::string value;
  std::string redirect_url;
  std::string method;
  std::string path;
  std::string query_param;
  int status_code = 0;
  std::vector<aquascope::http1::Header> headers;
  std::string body;
  std::string body_type;
  std::string body_file;
  bool use_regex = true;
};

struct RewriteRule {
  bool enabled = true;
  std::string name;
  std::string url;
  RewriteRuleKind kind = RewriteRuleKind::kRequestUpdate;
  std::string method;
  std::string rewrite_path;
  std::vector<RewriteItem> items;
};

class RewriteTable {
 public:
  bool Load(const json::Value& document,
            const std::function<bool(const std::string& path, json::Value* out,
                                     std::string* error)>& loader,
            std::string* error);
  void AddRule(RewriteRule rule);
  const RewriteRule* Find(const std::string& url,
                          const std::vector<RewriteRuleKind>& kinds) const;
  const RewriteRule* FindRedirect(const std::string& url) const;
  bool enabled() const { return enabled_; }
  void SetEnabled(bool enabled) { enabled_ = enabled; }
  std::size_t Size() const { return rules_.size(); }

 private:
  bool enabled_ = true;
  std::vector<RewriteRule> rules_;
};

std::string RewriteRedirect(const RewriteRule& rule,
                            const environment::Config& env,
                            const std::string& url);

class RewriteInterceptor : public Interceptor {
 public:
  RewriteInterceptor(RewriteTable table, environment::Config env = {});
  std::string name() const override { return "rewrite"; }
  int priority() const override { return 0; }
  bool Run(Hook hook, Exchange* exchange, std::string* error) override;
  std::string RedirectFor(const std::string& url) const;

 private:
  void ApplyRequest(const RewriteRule& rule, Exchange* exchange);
  void ApplyResponse(const RewriteRule& rule, Exchange* exchange);

  RewriteTable table_;
  environment::Config env_;
};

}  // namespace aquascope::interceptors

#endif