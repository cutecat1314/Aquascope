#include "features.h"
#include "tools.h"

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

void TestCatalog() {
  Check(aquascope::tools::Features().size() == 42, "feature catalog count");
  for (const auto& feature : aquascope::tools::Features()) {
    Check(aquascope::tools::FindFeature(feature.name) != nullptr,
          "feature lookup finds every entry");
    Check(!feature.test_id.empty(), "feature has test id");
  }
  Check(aquascope::tools::RouteFor("jsonTree") == "structure",
        "jsonTree routes to structure");
  Check(aquascope::tools::RouteFor("http") == "editor", "http routes to editor");
  Check(aquascope::tools::RouteFor("mcp") == "settings", "mcp routes to settings");
  Check(aquascope::tools::RouteFor("media") == "library",
        "media routes to library");
  Check(aquascope::tools::RouteFor("missing").empty(),
        "unknown feature has no route");
}

void TestLimits() {
  using aquascope::tools::ValidateAction;
  Check(ValidateAction("text", 64, 20, 100, 512 * 1024, 128).ok,
        "feature limits accept bounds");
  Check(ValidateAction("text", 65, 0, 0, 0, 0).error ==
            "feature_fields_limit",
        "feature fields limit");
  Check(ValidateAction("text", 0, 21, 0, 0, 0).error ==
            "feature_actions_limit",
        "feature actions limit");
  Check(ValidateAction("text", 0, 0, 101, 0, 0).error ==
            "feature_items_limit",
        "feature items limit");
  Check(ValidateAction("text", 0, 0, 0, 512 * 1024 + 1, 0).error ==
            "feature_output_limit",
        "feature output limit");
  Check(ValidateAction("text", 0, 0, 0, 0, 129).error ==
            "feature_token_limit",
        "feature token limit");
  Check(ValidateAction("missing", 0, 0, 0, 0, 0).error == "unknown_feature",
        "feature unknown");
}

void TestRuleGet() {
  for (const auto* name : {"block", "breakpoint", "crypto", "rewrite", "map",
                           "scripts", "hosts", "environment"}) {
    const auto result = aquascope::tools::PrepareRuleGet(
        name, "https://api.test/path");
    Check(result.ok, "rule feature prepares get");
    Check(result.operation == "new", "rule get becomes new");
    Check(result.seed_url == "https://api.test/path",
          "rule new uses request url seed");
  }
  Check(!aquascope::tools::PrepareRuleGet("text", "https://x").ok,
        "non-rule feature rejects get");
  Check(aquascope::tools::PrepareRuleGet("rewrite", "").error ==
            "seed_url_missing",
        "rule get requires seed url");
}

void TestAdvancedTools() {
  const std::string diff = aquascope::tools::CompareText("a\nb", "a\nc");
  Check(diff.find("- b") != std::string::npos, "compare marks removed line");
  Check(diff.find("+ c") != std::string::npos, "compare marks added line");

  const std::string escaped = aquascope::tools::UnicodeEscape("aé");
  Check(escaped.find("\\u00") != std::string::npos,
        "unicode escape produces tokens");
  Check(aquascope::tools::UnicodeUnescape(escaped) == "aé",
        "unicode escape round-trips");

  bool matched = false;
  std::string error;
  Check(aquascope::tools::RegexpMatch("^a+$", "aaa", true, &matched, &error),
        "regexp match compiles");
  Check(matched, "regexp match finds text");
  Check(!aquascope::tools::RegexpMatch("(", "x", true, &matched, &error),
        "invalid regexp is reported");
  Check(error.rfind("invalid_regexp:", 0) == 0, "regexp error code");
  Check(aquascope::tools::RegexpReplace("a", "banana", "X", true, &error) ==
            "bXnXnX",
        "regexp replace works");

  const std::string xml =
      aquascope::tools::XmlFormat("<a><b>t</b></a>", &error);
  Check(xml.find("\n  <b>") != std::string::npos, "xml format indents");
  Check(xml.find("t") != std::string::npos, "xml format keeps text");

  const std::string certificate = "-----BEGIN CERTIFICATE-----";
  Check(aquascope::tools::CertificateSha256(certificate) ==
            aquascope::tools::Sha256Hex(certificate),
        "certificate hash matches sha256");
}

}  // namespace

int main() {
  TestCatalog();
  TestLimits();
  TestRuleGet();
  TestAdvancedTools();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d feature check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Feature checks passed\n");
  return 0;
}