#include "rule_store.h"
#include "sha256.h"

#include <cstdio>
#include <fstream>
#include <string>
#include <vector>


#ifndef AQUASCOPE_SOURCE_DIR
#define AQUASCOPE_SOURCE_DIR "."
#endif

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string ReadFile(const std::string& relative) {
  std::ifstream stream(std::string(AQUASCOPE_SOURCE_DIR) + "/" + relative,
                       std::ios::binary);
  std::string content((std::istreambuf_iterator<char>(stream)),
                      std::istreambuf_iterator<char>());
  while (!content.empty() && (content.back() == '\n' || content.back() == '\r')) {
    content.pop_back();
  }
  return content;
}

struct DocCase {
  const char* name;
  aquascope::storage::RuleLayout layout;
  const char* items_key;
  std::vector<std::string> required;
  std::vector<std::string> extras;
};

void TestDocuments() {
  const std::vector<DocCase> cases = {
      {"rewrite", aquascope::storage::RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"map", aquascope::storage::RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"scripts", aquascope::storage::RuleLayout::kSet, "list", {"scriptPath"}, {}},
      {"block", aquascope::storage::RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"breakpoint", aquascope::storage::RuleLayout::kSet, "list", {"url"}, {}},
      {"crypto", aquascope::storage::RuleLayout::kSet, "list", {"name", "urlPattern"}, {}},
      {"hosts", aquascope::storage::RuleLayout::kSet, "list", {"host"}, {}},
      {"environment", aquascope::storage::RuleLayout::kSet, "list", {"id", "name"}, {}},
      {"network_condition", aquascope::storage::RuleLayout::kSet, "rules",
       {"url", "profileId"}, {"customProfiles"}},
      {"client_certificates", aquascope::storage::RuleLayout::kSet, "list",
       {"id", "host"}, {}},
      {"report_servers", aquascope::storage::RuleLayout::kList, "",
       {"name", "serverUrl"}, {}},
  };

  for (const DocCase& item : cases) {
    const std::string input = ReadFile(
        std::string("test/fixtures/ohos_native_compat/inputs/rulesets/") +
        item.name + ".json");
    const std::string expected = ReadFile(
        std::string("test/fixtures/ohos_native_compat/expected/rulesets/") +
        item.name + ".normalized.json");
    const auto document = aquascope::storage::LoadRuleDocument(
        input, item.layout, item.items_key, item.required, item.extras);
    Check(document.ok, item.name);
    Check(aquascope::storage::SerializeRuleDocument(document) == expected,
          "ruleset serializes byte-identical");
  }
}

void TestInvalidEntryIsolated() {
  const auto document = aquascope::storage::LoadRuleDocument(
      ReadFile("test/fixtures/ohos_native_compat/inputs/rulesets/block.json"),
      aquascope::storage::RuleLayout::kSet, "list", {"url", "type"}, {});
  Check(document.ok, "block document parses");
  Check(document.items.array.size() == 1, "invalid block entry skipped");
  Check(document.issues.size() == 1, "invalid block entry reported");
  Check(document.issues[0].index == 1, "invalid entry index");
  Check(document.issues[0].detail == "url", "missing field named");

  const auto rewrite = aquascope::storage::LoadRuleDocument(
      ReadFile("test/fixtures/ohos_native_compat/inputs/rulesets/rewrite.json"),
      aquascope::storage::RuleLayout::kSet, "list", {"url", "type"}, {});
  Check(rewrite.unknown_keys.size() == 1 && rewrite.unknown_keys[0] == "__unknown",
        "unknown top-level key reported");
  Check(aquascope::storage::SerializeRuleDocument(rewrite).find("__unknown") ==
            std::string::npos,
        "unknown top-level key dropped");

  const auto condition = aquascope::storage::LoadRuleDocument(
      ReadFile("test/fixtures/ohos_native_compat/inputs/rulesets/network_condition.json"),
      aquascope::storage::RuleLayout::kSet, "rules", {"url", "profileId"},
      {"customProfiles"});
  Check(condition.extras.size() == 1, "custom profiles preserved");
  Check(condition.extras[0].second.array.size() == 1, "custom profile entry kept");
}

void TestSidecarPlan() {
  Check(aquascope::crypto::Sha256Hex("abc") ==
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "sha256 vector abc");
  Check(aquascope::crypto::Sha256Hex("") ==
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "sha256 vector empty");

  const std::string index =
      R"({"enabled":true,"list":[{"url":"https://a.test/*","type":"requestUpdate","rewritePath":"rewrite/old.json"}]})";
  const std::string content = R"({"ops":[]})";
  const auto plan = aquascope::storage::PlanSidecarCommit(
      index, "list", 0, "rewrite", "abc", content, "rewritePath");
  Check(plan.ok, "sidecar plan ok");
  Check(plan.sidecar_relative.rfind("rewrite/abc.", 0) == 0,
        "sidecar uses content-addressed name");
  Check(plan.sidecar_relative.size() > std::string("rewrite/abc.").size(),
        "sidecar carries hash suffix");
  Check(plan.index_json.find("rewrite/old.json") == std::string::npos,
        "old reference replaced");
  Check(plan.index_json.find(plan.sidecar_relative) != std::string::npos,
        "new reference present");

  const auto again = aquascope::storage::PlanSidecarCommit(
      index, "list", 0, "rewrite", "abc", content, "rewritePath");
  Check(again.sidecar_relative == plan.sidecar_relative,
        "same content yields same sidecar (idempotent)");

  Check(!aquascope::storage::PlanSidecarCommit(index, "list", 5, "rewrite", "abc",
                                              content, "rewritePath")
             .ok,
        "out-of-range item rejected");
  Check(!aquascope::storage::PlanSidecarCommit(index, "list", 0, "../escape", "abc",
                                              content, "rewritePath")
             .ok,
        "traversal directory rejected");
  Check(!aquascope::storage::PlanSidecarCommit(index, "list", 0, "rewrite", "..",
                                              content, "rewritePath")
             .ok,
        "dot-dot id rejected");
}

void TestCertificateIndex() {
  const std::string index =
      R"({"enabled":true,"list":[{"id":"c1","host":"a.test"},{"id":"c2","host":"b.test"},{"id":"c3","host":"c.test"}]})";
  const std::string base = "/data/support";
  const auto reader = [](const std::string& path, std::string* out) {
    if (path == "/data/support/client_certificates/c1.crt" ||
        path == "/data/support/client_certificates/c1.key") {
      *out = "pair-1";
      return true;
    }
    if (path == "/data/support/client_certificates/c2.crt") {
      *out = "cert-only";
      return true;
    }
    return false;
  };
  const auto result = aquascope::storage::CheckCertificateIndex(index, base, reader);
  Check(result.ok, "certificate index parses");
  Check(result.entries.size() == 3, "all certificate entries reported");
  Check(result.entries[0].ok && !result.entries[0].cert_sha256.empty(),
        "complete pair accepted and fingerprinted");
  Check(!result.entries[1].ok && result.entries[1].missing_key,
        "missing key reported");
  Check(result.entries[1].error == "missing_key", "missing key code");
  Check(!result.entries[2].ok && result.entries[2].missing_cert,
        "missing cert reported");
  Check(result.entries[2].error == "missing_cert", "missing cert code");

  const auto broken = aquascope::storage::CheckCertificateIndex(
      R"({"enabled":true,"list":[{"id":"../escape","host":"x"}]})", base, reader);
  Check(broken.ok && !broken.entries[0].ok &&
            broken.entries[0].error == "invalid_id",
        "unsafe certificate id rejected");

  const auto defaults =
      aquascope::storage::CheckCertificateIndex(R"({"list":[]})", base, reader);
  Check(defaults.ok && defaults.enabled, "missing enabled defaults true");
}

void TestRuleIds() {
  using aquascope::storage::IsRuleId;
  using aquascope::storage::NewRuleId;
  using aquascope::storage::RuleIdPrefix;
  Check(RuleIdPrefix("block") == "blk" && RuleIdPrefix("breakpoint") == "bkp" &&
            RuleIdPrefix("map") == "map" && RuleIdPrefix("rewrite") == "rwt" &&
            RuleIdPrefix("script") == "scr" &&
            RuleIdPrefix("hosts").empty(),
        "each MCP rule kind owns a short id prefix");
  aquascope::storage::SetRuleIdSourceForTest(
      [] { return std::string("0123456789abcdef0123456789abcdef"); });
  const std::string block = NewRuleId("block");
  Check(block == "blk_0123456789abcdef0123456789abcdef",
        "injected id source makes CTest deterministic");
  Check(IsRuleId("block", block) && !IsRuleId("script", block) &&
            !IsRuleId("block", "blk_0123456789ABCDEF0123456789abcdef") &&
            !IsRuleId("block", "blk_0123456789abcdef") &&
            !IsRuleId("block", "block_0123456789abcdef0123456789abcdef"),
        "rule id validation is prefix and lowercase-hex strict");
  Check(!IsRuleId("hosts", "blk_0123456789abcdef0123456789abcdef"),
        "kinds without identity reject every id");
  aquascope::storage::SetRuleIdSourceForTest(nullptr);
  const std::string random_block = NewRuleId("script");
  Check(IsRuleId("script", random_block) && random_block.size() == 36,
        "production ids stay 36 characters of [a-z0-9_] with 128 random bits");
}

}  // namespace

int main() {
  TestDocuments();
  TestInvalidEntryIsolated();
  TestSidecarPlan();
  TestCertificateIndex();
  TestRuleIds();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d rule store check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Rule store checks passed\n");
  return 0;
}