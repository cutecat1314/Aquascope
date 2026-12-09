#include "match.h"

#include <cctype>
#include <regex>

namespace aquascope::common {
namespace {

bool IsRegexSyntax(const std::string& pattern) {
  for (std::size_t index = 0; index < pattern.size(); ++index) {
    const char ch = pattern[index];
    if (ch == '\\') {
      return true;
    }
    if (ch == '(' || ch == ')' || ch == '[' || ch == ']' || ch == '{' ||
        ch == '}' || ch == '|' || ch == '+' || ch == '^' || ch == '$') {
      return true;
    }
  }
  return false;
}

std::string EscapeGlob(const std::string& pattern) {
  static const std::string kSpecial = R"(.^$|()[]{}+\\)";
  std::string escaped;
  for (const char ch : pattern) {
    if (ch == '*') {
      escaped.append(".*");
      continue;
    }
    if (ch == '?') {
      escaped.append("\\?");
      continue;
    }
    if (kSpecial.find(ch) != std::string::npos) {
      escaped.push_back('\\');
    }
    escaped.push_back(ch);
  }
  return escaped;
}

MatchResult Match(const std::string& pattern, const std::string& text,
                  const MatchOptions& options) {
  MatchResult result;
  if (pattern.empty() || text.empty()) {
    return result;
  }
  if (pattern.size() > 65536 || text.size() > 65536 ||
      pattern.size() * text.size() > options.budget_steps) {
    result.budget_exhausted = true;
    result.error = "match_budget_exceeded";
    return result;
  }
  const std::string expression =
      IsRegexSyntax(pattern) ? pattern : EscapeGlob(pattern);
  try {
    const std::regex::flag_type flags =
        std::regex::ECMAScript |
        (options.case_sensitive ? std::regex::flag_type{} : std::regex::icase);
    const std::regex compiled(expression, flags);
    result.matched = std::regex_search(text, compiled);
  } catch (const std::regex_error& error) {
    result.error = std::string("invalid_pattern:") + error.what();
  }
  return result;
}

}  // namespace

MatchResult MatchHost(const std::string& pattern, const std::string& host,
                      const MatchOptions& options) {
  return Match(pattern, host, options);
}

MatchResult MatchHostWildcard(const std::string& pattern,
                              const std::string& host,
                              const MatchOptions& options) {
  MatchResult result;
  if (pattern.empty() || host.empty()) {
    return result;
  }
  if (pattern.size() > 65536 || host.size() > 65536 ||
      pattern.size() * host.size() > options.budget_steps) {
    result.budget_exhausted = true;
    result.error = "match_budget_exceeded";
    return result;
  }
  std::string expression;
  expression.reserve(pattern.size());
  for (const char ch : pattern) {
    if (ch == '*') {
      expression.append(".*");
    } else {
      expression.push_back(ch);
    }
  }
  try {
    const std::regex::flag_type flags =
        std::regex::ECMAScript |
        (options.case_sensitive ? std::regex::flag_type{} : std::regex::icase);
    const std::regex compiled(expression, flags);
    result.matched = std::regex_search(host, compiled);
  } catch (const std::regex_error& error) {
    result.error = std::string("invalid_pattern:") + error.what();
  }
  return result;
}

MatchResult MatchUrl(const std::string& pattern, const std::string& url,
                     const MatchOptions& options) {
  return Match(pattern, url, options);
}

bool ValidatePattern(const std::string& pattern, std::string* error) {
  if (pattern.empty()) {
    *error = "empty_pattern";
    return false;
  }
  if (pattern.size() > 65536) {
    *error = "pattern_too_large";
    return false;
  }
  const std::string expression =
      IsRegexSyntax(pattern) ? pattern : EscapeGlob(pattern);
  try {
    const std::regex compiled(expression, std::regex::ECMAScript);
    (void)compiled;
  } catch (const std::regex_error& exception) {
    *error = std::string("invalid_pattern:") + exception.what();
    return false;
  }
  return true;
}

}  // namespace aquascope::common