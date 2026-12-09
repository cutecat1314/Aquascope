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

}  // namespace

int main() {
  TestWildcard();
  TestQuestionEscaping();
  TestCaseSensitivity();
  TestUnicodeAndRegex();
  TestBudget();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d match check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Match checks passed\n");
  return 0;
}