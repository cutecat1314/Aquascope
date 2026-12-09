#ifndef AQUASCOPE_COMMON_MATCH_H
#define AQUASCOPE_COMMON_MATCH_H

#include <cstddef>
#include <string>

namespace aquascope::common {

struct MatchOptions {
  bool case_sensitive = true;
  std::size_t budget_steps = 1000000;
};

struct MatchResult {
  bool matched = false;
  bool budget_exhausted = false;
  std::string error;
};

MatchResult MatchHost(const std::string& pattern, const std::string& host,
                      const MatchOptions& options = {});
MatchResult MatchHostWildcard(const std::string& pattern,
                              const std::string& host,
                              const MatchOptions& options = {});
MatchResult MatchUrl(const std::string& pattern, const std::string& url,
                     const MatchOptions& options = {});
bool ValidatePattern(const std::string& pattern, std::string* error);

}  // namespace aquascope::common

#endif