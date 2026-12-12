#include "match.h"

#include <cstdio>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::common::MatchHost;
using aquascope::common::MatchHostWildcard;
using aquascope::common::MatchOptions;
using aquascope::common::MatchUrl;
using aquascope::common::ValidatePattern;

void TestWildcard() {
  Check(MatchHost("*.example.test", "api.example.test").matched,
        "wildcard matches subdomain");
  Check(!MatchHost("*.example.test", "example.test").matched,
        "wildcard requires a subdomain label");
  Check(MatchHost("api.test", "xapi.test").matched,
        "plain pattern keeps legacy search semantics");
  Check(!MatchHost("api.test", "other.test").matched, "plain mismatch");
  Check(MatchHost("https://*.test/*", "https://a.test/x").matched,
        "url wildcard");
}

void TestQuestionEscaping() {
  Check(MatchHost("api?.test", "api?.test").matched, "question is literal");
  Check(!MatchHost("api?.test", "api1.test").matched,
        "question is not a wildcard");
}

void TestCaseSensitivity() {
  MatchOptions sensitive;
  sensitive.case_sensitive = true;
  Check(!MatchHost("API.test", "api.test", sensitive).matched,
        "case sensitive mismatch");
  MatchOptions insensitive;
  insensitive.case_sensitive = false;
  Check(MatchHost("API.test", "api.test", insensitive).matched,
        "case insensitive match");
}

void TestUnicodeAndRegex() {
  Check(MatchHost("*.测试.test", "api.测试.test").matched,
        "unicode wildcard");
  Check(MatchUrl("^https://api\\.test/.*$", "https://api.test/v1").matched,
        "regex pattern");
  Check(!MatchUrl("^https://api\\.test/.*$", "https://other.test/v1").matched,
        "regex mismatch");
  std::string error;
  Check(!ValidatePattern("https://[", &error) && !error.empty(),
        "invalid regex rejected");
  Check(ValidatePattern("*.test", &error), "wildcard validates");
}

void TestBudget() {
  MatchOptions options;
  options.budget_steps = 10;
  const auto result = MatchHost("*.example.test", "api.example.test", options);
  Check(result.budget_exhausted && !result.matched,
        "match budget stops runaway work");
  Check(result.error == "match_budget_exceeded", "budget error code");
}

// Compiled patterns are cached. The cache must not leak one option set into
// another, must stay correct after eviction, and must not cache failures.
void TestCompiledPatternCache() {
  MatchOptions sensitive;
  sensitive.case_sensitive = true;
  MatchOptions insensitive;
  insensitive.case_sensitive = false;
  for (int round = 0; round < 3; ++round) {
    Check(MatchHost("Cache.Example.test", "cache.example.test", insensitive)
              .matched,
          "cached pattern keeps insensitive semantics");
    Check(!MatchHost("Cache.Example.test", "cache.example.test", sensitive)
               .matched,
        "cached pattern keeps sensitive semantics");
    Check(MatchUrl("https://*.cache.test/api/*", "https://a.cache.test/api/v1")
              .matched,
          "cached url wildcard");
  }
  bool evicted_ok = true;
  for (int index = 0; index < 600; ++index) {
    const std::string pattern = "api" + std::to_string(index) + ".evict.test";
    const std::string host = "api" + std::to_string(index) + ".evict.test";
    if (!MatchHost(pattern, host).matched) {
      evicted_ok = false;
      break;
    }
  }
  Check(evicted_ok, "patterns stay correct past the cache capacity");
  for (int index = 0; index < 600; ++index) {
    const std::string pattern = "api" + std::to_string(index) + ".evict.test";
    const std::string host = "other" + std::to_string(index) + ".evict.test";
    if (MatchHost(pattern, host).matched) {
      evicted_ok = false;
      break;
    }
  }
  Check(evicted_ok, "evicted patterns do not report false matches");
  const auto invalid = MatchHost("(unclosed", "anything.test");
  Check(!invalid.matched && invalid.error.rfind("invalid_pattern", 0) == 0,
        "invalid pattern still reports an error after caching");
  const auto invalid_again = MatchHost("(unclosed", "anything.test");
  Check(!invalid_again.matched &&
            invalid_again.error.rfind("invalid_pattern", 0) == 0,
        "invalid pattern is not cached as a success");
}

// Block and hosts rules are documented as "* is the only wildcard". The entry
// point they use must agree with MatchHost on that, while still honouring real
// regex patterns that users wrote with explicit regex syntax.
void TestHostWildcardSemantics() {
  Check(MatchHostWildcard("example.com", "example.com").matched,
        "host wildcard matches the literal host");
  Check(!MatchHostWildcard("example.com", "exampleXcom").matched,
        "host wildcard treats '.' literally");
  Check(!MatchHostWildcard("api?.test", "api1.test").matched,
        "host wildcard treats '?' literally");
  Check(MatchHostWildcard("api?.test", "api?.test").matched,
        "host wildcard matches a literal '?'");
  Check(MatchHostWildcard("*.example.com", "api.example.com").matched,
        "host wildcard keeps '*'");
  Check(MatchHostWildcard("*://blocked0.test/*",
                          "https://blocked0.test/v1/items")
            .matched,
        "host wildcard matches a full url");
  Check(!MatchHostWildcard("*://blocked0.test/*",
                           "https://blocked00.test/v1/items")
             .matched,
        "host wildcard does not stretch across the literal dot");
  Check(MatchHostWildcard("^https://api\\.test/.*$", "https://api.test/v1")
            .matched,
        "host wildcard still honours regex syntax");
  Check(!MatchHostWildcard("^https://api\\.test/.*$", "https://other.test/v1")
             .matched,
        "host wildcard regex mismatch");
  Check(!MatchHostWildcard("", "example.com").matched, "empty pattern");
  MatchOptions options;
  options.budget_steps = 10;
  const auto budget = MatchHostWildcard("*.example.com", "api.example.com",
                                        options);
  Check(budget.budget_exhausted && !budget.matched,
        "host wildcard keeps the budget guard");
  Check(budget.error == "match_budget_exceeded", "host wildcard budget code");
}

}  // namespace

int main() {
  TestWildcard();
  TestQuestionEscaping();
  TestCaseSensitivity();
  TestUnicodeAndRegex();
  TestBudget();
  TestCompiledPatternCache();
  TestHostWildcardSemantics();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d match check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Match checks passed\n");
  return 0;
}