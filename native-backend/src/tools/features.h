#ifndef AQUASCOPE_TOOLS_FEATURES_H
#define AQUASCOPE_TOOLS_FEATURES_H

#include <cstddef>
#include <string>
#include <vector>

namespace aquascope::tools {

struct FeatureInfo {
  std::string name;
  std::string route;
  std::string test_id;
};

const std::vector<FeatureInfo>& Features();
const FeatureInfo* FindFeature(const std::string& name);
std::string RouteFor(const std::string& name);

struct FeatureLimits {
  std::size_t fields = 64;
  std::size_t actions = 20;
  std::size_t items = 100;
  std::size_t output_bytes = 512u * 1024u;
  std::size_t token_chars = 128;
};

struct FeatureValidation {
  bool ok = false;
  std::string error;
};

FeatureValidation ValidateAction(const std::string& feature,
                                 std::size_t field_count, std::size_t action_count,
                                 std::size_t item_count, std::size_t output_bytes,
                                 std::size_t token_chars,
                                 const FeatureLimits& limits = {});

struct RuleGetResult {
  bool ok = false;
  std::string operation;
  std::string seed_url;
  std::string error;
};

bool IsRuleFeature(const std::string& feature);
RuleGetResult PrepareRuleGet(const std::string& feature,
                             const std::string& request_url);

std::string CompareText(const std::string& left, const std::string& right);
std::string UnicodeEscape(const std::string& text);
std::string UnicodeUnescape(const std::string& text);
bool RegexpMatch(const std::string& pattern, const std::string& text,
                 bool case_sensitive, bool* matched, std::string* error);
std::string RegexpReplace(const std::string& pattern, const std::string& text,
                          const std::string& replacement, bool case_sensitive,
                          std::string* error);
std::string XmlFormat(const std::string& text, std::string* error);
std::string CertificateSha256(const std::string& certificate);

}  // namespace aquascope::tools

#endif