#include "config_store.h"

#include <cstdio>
#include <fstream>
#include <string>

#include "../storage/config_store.h"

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

const char* kProxyPassDomains = "localhost,127.0.0.1";

aquascope::storage::PlatformDefaults Defaults() {
  aquascope::storage::PlatformDefaults defaults;
  defaults.is_desktop = false;
  defaults.proxy_pass_domains = kProxyPassDomains;
  return defaults;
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

aquascope::storage::ConfigLoadResult LoadFixture(const char* name) {
  return aquascope::storage::LoadConfig(
      ReadFile(std::string("test/fixtures/ohos_native_compat/inputs/config/") + name),
      Defaults());
}

void TestMissingFields() {
  const auto result = LoadFixture("missing_fields.cnf");
  Check(result.status == aquascope::storage::ConfigLoadStatus::kOk, "missing fields parse");
  const auto& normalized = result.normalized;
  Check(normalized.Find("port")->AsInt(0) == 9099, "default port is 9099");
  Check(normalized.Find("enableSsl")->AsBool(true) == false,
        "missing enableSsl follows old equality check");
  Check(normalized.Find("startup")->AsBool(true) == false,
        "missing startup follows platform default");
  Check(normalized.Find("enableSystemProxy")->AsBool(false) == true,
        "missing system proxy defaults true");
  Check(normalized.Find("enableSocks5")->AsBool(false) == true,
        "missing socks5 defaults true");
  Check(normalized.Find("enabledHttp2")->AsBool(true) == false,
        "missing http2 defaults false");
  Check(normalized.Find("historyCacheTime")->AsInt(-1) == 0,
        "missing history cache time is zero");
  Check(normalized.Find("externalProxy")->IsNull(), "missing external proxy is null");
  Check(normalized.Find("appWhitelist")->array.empty(), "missing app whitelist empty");
  Check(normalized.Find("appWhitelistEnabled")->AsBool(false) == true,
        "missing app whitelist enabled defaults true");
  Check(normalized.Find("appBlacklist")->IsNull(), "missing app blacklist is null");

  const auto* whitelist = normalized.Find("whitelist");
  Check(whitelist->Find("list")->array.empty(), "default whitelist empty");
  Check(whitelist->Find("enabled")->AsBool(true) == false, "default whitelist disabled");

  const auto* blacklist = normalized.Find("blacklist");
  Check(blacklist->Find("enabled")->AsBool(false) == true, "default blacklist enabled");
  const auto* patterns = blacklist->Find("list");
  Check(patterns->array.size() == 2, "default blacklist has two patterns");
  Check(patterns->array[0].string_value == ".*.apple.com", "default blacklist apple");
  Check(patterns->array[1].string_value == ".*.icloud.com", "default blacklist icloud");

  const auto* pass_domains = normalized.Find("proxyPassDomains");
  Check(pass_domains->IsString() &&
            pass_domains->string_value == "localhost,127.0.0.1",
        "platform bypass domains used as comma-separated string");

  const std::string expected =
      ReadFile("test/fixtures/ohos_native_compat/expected/config/missing.normalized.json");
  Check(aquascope::storage::SerializeConfig(result) == expected,
        "missing fields serialize byte-identical to python reference");
}

void TestUnknownFields() {
  const auto result = LoadFixture("unknown_fields.cnf");
  Check(result.status == aquascope::storage::ConfigLoadStatus::kOk, "unknown fields parse");
  Check(result.normalized.Find("port")->AsInt(0) == 8080, "known port retained");
  Check(result.unknown_keys.size() == 2, "unknown keys reported");
  if (result.unknown_keys.size() == 2) {
    Check(result.unknown_keys[0] == "future_flag" ||
              result.unknown_keys[1] == "future_flag",
          "future_flag reported");
  }
  const std::string serialized = aquascope::storage::SerializeConfig(result);
  Check(serialized.find("future_flag") == std::string::npos, "unknown key dropped");
  Check(serialized.find("nested") == std::string::npos, "unknown nested key dropped");

  const std::string expected =
      ReadFile("test/fixtures/ohos_native_compat/expected/config/unknown.normalized.json");
  Check(serialized == expected, "unknown fields serialize byte-identical");
}

void TestCorruptFile() {
  const auto result = LoadFixture("corrupt.cnf");
  Check(result.status == aquascope::storage::ConfigLoadStatus::kParseError,
        "corrupt file reports parse error");
  Check(!result.error.empty(), "corrupt file carries error");
  Check(result.normalized.object.empty(), "corrupt file produces no defaults");
}

void TestIdempotentZeroValue() {
  const auto first = LoadFixture("missing_fields.cnf");
  const std::string serialized = aquascope::storage::SerializeConfig(first);
  const auto second = aquascope::storage::LoadConfig(serialized, Defaults());
  Check(second.status == aquascope::storage::ConfigLoadStatus::kOk, "serialized config reloads");
  Check(second.normalized.Find("historyCacheTime")->AsInt(-1) == 0,
        "zero history cache time survives round-trip");
  Check(aquascope::storage::SerializeConfig(second) == serialized,
        "round-trip is byte-identical");
}

void TestLegacyAndNestedFields() {
  const auto legacy = aquascope::storage::LoadConfig(
      R"({"enableDesktop":false})", Defaults());
  Check(legacy.normalized.Find("enableSystemProxy")->AsBool(true) == false,
        "legacy enableDesktop is honored");

  const auto proxy = aquascope::storage::LoadConfig(
      R"({"externalProxy":{"enabled":true,"host":"proxy.test","port":8080,"username":"u"}})",
      Defaults());
  const auto* external = proxy.normalized.Find("externalProxy");
  Check(external->Find("enabled")->AsBool(false) == true, "external proxy enabled");
  Check(external->Find("capturePacket")->AsBool(false) == true,
        "external proxy capturePacket default");
  Check(external->Find("host")->string_value == "proxy.test", "external proxy host");
  Check(external->Find("port")->AsInt(0) == 8080, "external proxy port");
  Check(external->Find("password")->IsNull(), "external proxy password null");

  const auto empty_blacklist = aquascope::storage::LoadConfig(
      R"({"blacklist":{"list":[],"enabled":false}})", Defaults());
  const auto* blacklist = empty_blacklist.normalized.Find("blacklist");
  Check(blacklist->Find("list")->array.empty(), "explicit empty blacklist kept");
  Check(blacklist->Find("enabled")->AsBool(true) == false, "explicit blacklist disabled");
}

void TestUiPreferencesAreSeparate() {
  const auto result = LoadFixture("missing_fields.cnf");
  const std::string serialized = aquascope::storage::SerializeConfig(result);
  for (const char* key : {"clearConfirm", "mcpEnabled", "toolbarPins", "themeMode"}) {
    Check(serialized.find(key) == std::string::npos,
          "proxy config does not contain ui preference");
  }
}

}  // namespace

int main() {
  TestMissingFields();
  TestUnknownFields();
  TestCorruptFile();
  TestIdempotentZeroValue();
  TestLegacyAndNestedFields();
  TestUiPreferencesAreSeparate();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d config store check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Config store checks passed\n");
  return 0;
}