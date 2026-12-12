#include "match.h"

#include <cctype>
#include <deque>
#include <memory>
#include <mutex>
#include <regex>
#include <string>
#include <unordered_map>

namespace aquascope::common {
namespace {

// Compiling a std::regex costs far more than running it, and every rule match
// used to compile its pattern again. A bounded cache keeps the per-request cost
// to a lookup while still refusing to grow without limit when patterns come
// from user rules. Entries are immutable once stored, so concurrent searches
// share them safely.
constexpr std::size_t kRegexCacheCapacity = 512;

class RegexCache {
 public:
  std::shared_ptr<const std::regex> Find(const std::string& key) {
    std::lock_guard<std::mutex> guard(mutex_);
    const auto found = entries_.find(key);
    return found == entries_.end() ? nullptr : found->second;
  }

  void Store(const std::string& key,
             std::shared_ptr<const std::regex> compiled) {
    std::lock_guard<std::mutex> guard(mutex_);
    if (entries_.size() >= kRegexCacheCapacity && !order_.empty()) {
      entries_.erase(order_.front());
      order_.pop_front();
    }
    if (entries_.emplace(key, std::move(compiled)).second) {
      order_.push_back(key);
    }
  }

 private:
  std::mutex mutex_;
  std::unordered_map<std::string, std::shared_ptr<const std::regex>> entries_;
  std::deque<std::string> order_;
};

RegexCache& Cache() {
  static RegexCache cache;
  return cache;
}

std::shared_ptr<const std::regex> Compile(const std::string& expression,
                                          bool case_sensitive,
                                          std::string* error) {
  std::string key = expression;
  key.push_back('\x1f');
  key.push_back(case_sensitive ? '1' : '0');
  if (auto cached = Cache().Find(key)) {
    return cached;
  }
  try {
    const std::regex::flag_type flags =
        std::regex::ECMAScript |
        (case_sensitive ? std::regex::flag_type{} : std::regex::icase);
    auto compiled = std::make_shared<const std::regex>(expression, flags);
    Cache().Store(key, compiled);
    return compiled;
  } catch (const std::regex_error& exception) {
    *error = std::string("invalid_pattern:") + exception.what();
    return nullptr;
  }
}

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

// Patterns without regex syntax are plain globs: only '*' is special and '?'
// stays literal. Matching those with std::regex costs microseconds per call,
// which dominates a rule list walk, so they get a direct matcher with the same
// substring semantics as regex_search.
bool GlobFrom(const std::string& pattern, const std::string& text,
              std::size_t start, bool case_sensitive) {
  const auto same = [case_sensitive](char left, char right) {
    if (case_sensitive) {
      return left == right;
    }
    return std::tolower(static_cast<unsigned char>(left)) ==
           std::tolower(static_cast<unsigned char>(right));
  };
  std::size_t pattern_index = 0;
  std::size_t text_index = start;
  std::size_t star = std::string::npos;
  std::size_t resume = start;
  while (text_index < text.size()) {
    if (pattern_index == pattern.size()) {
      return true;
    }
    if (pattern[pattern_index] == '*') {
      star = pattern_index++;
      resume = text_index;
      continue;
    }
    if (same(pattern[pattern_index], text[text_index])) {
      ++pattern_index;
      ++text_index;
      continue;
    }
    if (star == std::string::npos) {
      return false;
    }
    pattern_index = star + 1;
    text_index = ++resume;
  }
  while (pattern_index < pattern.size() && pattern[pattern_index] == '*') {
    ++pattern_index;
  }
  return pattern_index == pattern.size();
}

bool GlobSearch(const std::string& pattern, const std::string& text,
                bool case_sensitive) {
  // A leading '*' can already absorb every prefix, so scanning the remaining
  // start offsets would only repeat work the star handles.
  if (!pattern.empty() && pattern[0] == '*') {
    return GlobFrom(pattern, text, 0, case_sensitive);
  }
  for (std::size_t start = 0; start <= text.size(); ++start) {
    if (GlobFrom(pattern, text, start, case_sensitive)) {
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
  if (!IsRegexSyntax(pattern)) {
    result.matched = GlobSearch(pattern, text, options.case_sensitive);
    return result;
  }
  const std::string expression = pattern;
  std::string compile_error;
  const auto compiled = Compile(expression, options.case_sensitive,
                                &compile_error);
  if (!compiled) {
    result.error = compile_error;
    return result;
  }
  result.matched = std::regex_search(text, *compiled);
  return result;
}

}  // namespace

MatchResult MatchHost(const std::string& pattern, const std::string& host,
                      const MatchOptions& options) {
  return Match(pattern, host, options);
}

// Block and hosts rules are surfaced in the UI as "URL pattern (supports *)",
// so '*' is the only wildcard and every other character is literal. This entry
// point used to build a regex on the fly: it cost one compile per rule walked
// and silently let '.' and '?' act as regex syntax, so a rule written for
// "example.com" also matched "exampleXcom". Sharing the wildcard matcher keeps
// the documented contract and removes that per-rule compile. Patterns that do
// use regex syntax (backslash, groups, anchors, ...) still take the regex path
// through Match().
MatchResult MatchHostWildcard(const std::string& pattern,
                              const std::string& host,
                              const MatchOptions& options) {
  return Match(pattern, host, options);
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