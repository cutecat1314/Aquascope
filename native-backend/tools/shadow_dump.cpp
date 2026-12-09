#include "atomic_file.h"
#include "config_store.h"
#include "rule_store.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {

struct RuleSpec {
  const char* name;
  aquascope::storage::RuleLayout layout;
  const char* items_key;
  std::vector<std::string> required;
  std::vector<std::string> extras;
};

std::vector<RuleSpec> Specs() {
  using aquascope::storage::RuleLayout;
  return {
      {"rewrite", RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"map", RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"scripts", RuleLayout::kSet, "list", {"scriptPath"}, {}},
      {"block", RuleLayout::kSet, "list", {"url", "type"}, {}},
      {"breakpoint", RuleLayout::kSet, "list", {"url"}, {}},
      {"crypto", RuleLayout::kSet, "list", {"name", "urlPattern"}, {}},
      {"hosts", RuleLayout::kSet, "list", {"host"}, {}},
      {"environment", RuleLayout::kSet, "list", {"id", "name"}, {}},
      {"network_condition", RuleLayout::kSet, "rules", {"url", "profileId"},
       {"customProfiles"}},
      {"client_certificates", RuleLayout::kSet, "list", {"id", "host"}, {}},
      {"report_servers", RuleLayout::kList, "", {"name", "serverUrl"}, {}},
  };
}

std::string ReadInput(const char* path) {
  std::string text;
  if (!aquascope::storage::ReadFileBytes(path, &text)) {
    std::fprintf(stderr, "cannot read %s\n", path);
    std::exit(2);
  }
  return text;
}

void WriteOutput(const char* path, const std::string& content) {
  if (!aquascope::storage::AtomicWriteFile(path, content, false).ok()) {
    std::fprintf(stderr, "cannot write %s\n", path);
    std::exit(3);
  }
}

}  // namespace

int main(int argc, char** argv) {
  if (argc >= 4 && std::strcmp(argv[1], "config") == 0) {
    const std::string input = ReadInput(argv[2]);
    aquascope::storage::PlatformDefaults defaults;
    defaults.is_desktop = false;
    defaults.proxy_pass_domains = "localhost,127.0.0.1";
    const auto result = aquascope::storage::LoadConfig(input, defaults);
    if (result.status != aquascope::storage::ConfigLoadStatus::kOk) {
      std::fprintf(stderr, "config parse error: %s\n", result.error.c_str());
      return 4;
    }
    WriteOutput(argv[3], aquascope::storage::SerializeConfig(result));
    return 0;
  }

  if (argc >= 5 && std::strcmp(argv[1], "rule") == 0) {
    const std::string name = argv[2];
    const std::string input = ReadInput(argv[3]);
    for (const RuleSpec& spec : Specs()) {
      if (name != spec.name) {
        continue;
      }
      const auto document = aquascope::storage::LoadRuleDocument(
          input, spec.layout, spec.items_key, spec.required, spec.extras);
      if (!document.ok) {
        std::fprintf(stderr, "rule parse error: %s\n", document.error.c_str());
        return 4;
      }
      WriteOutput(argv[4], aquascope::storage::SerializeRuleDocument(document));
      return 0;
    }
    std::fprintf(stderr, "unknown rule document: %s\n", name.c_str());
    return 5;
  }

  std::fprintf(stderr,
               "usage: shadow_dump config <input> <out> | shadow_dump rule "
               "<name> <input> <out>\n");
  return 1;
}