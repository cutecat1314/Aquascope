#include "aquascope_prefs.h"

#include <cstdio>
#include <cstring>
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

std::vector<std::string> ReadFixtureLines() {
  const std::string path =
      std::string(AQUASCOPE_SOURCE_DIR) +
      "/test/fixtures/ohos_native_compat/inputs/prefs/string_list.txt";
  std::ifstream stream(path);
  std::vector<std::string> lines;
  std::string line;
  while (std::getline(stream, line)) {
    lines.push_back(line);
  }
  return lines;
}

std::string EncodeList(const std::vector<std::string>& items) {
  std::vector<const char*> pointers;
  for (const auto& item : items) {
    pointers.push_back(item.c_str());
  }
  char buffer[4096] = {0};
  const pp_prefs_status status = pp_prefs_encode_list(
      pointers.data(), pointers.size(), buffer, sizeof(buffer));
  Check(status == PP_PREFS_OK, "encode list succeeds");
  return buffer;
}

std::string DecodeList(const std::string& encoded, pp_prefs_status* status) {
  char buffer[4096] = {0};
  *status = pp_prefs_decode_list(encoded.c_str(), buffer, sizeof(buffer));
  return buffer;
}

void TestFixtureParity() {
  const std::vector<std::string> lines = ReadFixtureLines();
  Check(lines.size() >= 2, "prefs fixture has encoded and expected lines");
  if (lines.size() < 2) {
    return;
  }
  const std::string& encoded = lines[0];
  const std::string& expected_json = lines[1];

  Check(pp_prefs_is_string_list(encoded.c_str()) == 1, "fixture is a string list");
  pp_prefs_status status = PP_PREFS_OK;
  const std::string decoded = DecodeList(encoded, &status);
  Check(status == PP_PREFS_OK, "fixture decodes");
  Check(decoded == expected_json, "decode matches independent python encoding");

  const std::vector<std::string> items = {"a", "b", "中文", "a\"b", "line\nbreak"};
  Check(EncodeList(items) == encoded, "encode matches plugin encoding");
}

void TestRoundTrip() {
  const std::vector<std::string> items = {"", "x", "tab\tvalue", "slash\\value", "emoji \xF0\x9F\x98\x80"};
  const std::string encoded = EncodeList(items);
  pp_prefs_status status = PP_PREFS_OK;
  const std::string json = DecodeList(encoded, &status);
  Check(status == PP_PREFS_OK, "round-trip decode succeeds");
  Check(json.find("\"x\"") != std::string::npos, "round-trip keeps simple value");
  Check(json.find("\\t") != std::string::npos, "round-trip escapes tab");
  Check(json.find("\\u") == std::string::npos, "non-ascii stays utf-8");

  const std::string empty = EncodeList({});
  Check(empty == std::string(pp_prefs_list_identifier()) +
                       "W10=", "empty list encoding stable");
  status = PP_PREFS_OK;
  Check(DecodeList(empty, &status) == "[]" && status == PP_PREFS_OK,
        "empty list decodes");
}

void TestKeys() {
  char buffer[256] = {0};
  Check(pp_prefs_physical_key("cert_install_skip", buffer, sizeof(buffer)) ==
            PP_PREFS_OK,
        "physical key resolves");
  Check(std::strcmp(buffer, "flutter.cert_install_skip") == 0,
        "physical key uses flutter prefix");

  char logical[256] = {0};
  Check(pp_prefs_logical_key("flutter.remoteDeviceList", logical, sizeof(logical)) ==
            PP_PREFS_OK,
        "logical key resolves");
  Check(std::strcmp(logical, "remoteDeviceList") == 0, "logical key strips prefix");

  Check(pp_prefs_physical_key("flutter.already", buffer, sizeof(buffer)) ==
            PP_PREFS_INVALID,
        "double prefix rejected");
  Check(pp_prefs_logical_key("other.key", logical, sizeof(logical)) ==
            PP_PREFS_INVALID,
        "missing prefix rejected");
  Check(pp_prefs_physical_key("", buffer, sizeof(buffer)) == PP_PREFS_INVALID,
        "empty logical rejected");

  Check(pp_prefs_rule_count() == 6, "prefs rule table has six keys");
  for (int index = 0; index < pp_prefs_rule_count(); ++index) {
    const char* physical = pp_prefs_rule_physical_key(index);
    Check(physical != nullptr && std::strncmp(physical, "flutter.", 8) == 0,
          "rule physical key uses flutter prefix");
  }
  Check(std::strcmp(pp_prefs_rule_name(0), "cert_install_skip") == 0,
        "rule order stable");
  Check(pp_prefs_rule_name(-1) == nullptr, "rule bounds");
}

void TestReservedAndErrors() {
  const std::string identifier = pp_prefs_list_identifier();
  Check(pp_prefs_is_reserved_string(identifier.c_str()) == 1,
        "list identifier reserved");
  Check(pp_prefs_is_reserved_string(
            "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBCaWdJbnRlZ2Vy42") == 1,
        "big integer prefix reserved");
  Check(pp_prefs_is_reserved_string("plain text") == 0, "plain string allowed");

  pp_prefs_status status = PP_PREFS_OK;
  DecodeList("plain text", &status);
  Check(status == PP_PREFS_NOT_LIST, "non-list value rejected");

  DecodeList(identifier + "!!!!", &status);
  Check(status == PP_PREFS_INVALID, "invalid base64 rejected");

  DecodeList(identifier + "bm90LWpzb24=", &status);
  Check(status == PP_PREFS_JSON_ERROR, "invalid json rejected");

  char small[4] = {0};
  const char* items[] = {"long-value"};
  Check(pp_prefs_encode_list(items, 1, small, sizeof(small)) ==
            PP_PREFS_BUFFER_TOO_SMALL,
        "small buffer rejected");
  Check(pp_prefs_encode_list(nullptr, 1, small, sizeof(small)) ==
            PP_PREFS_INVALID,
        "null items rejected");
  Check(std::strcmp(pp_prefs_status_string(PP_PREFS_NOT_LIST),
                    "not_string_list") == 0,
        "status string stable");
}

}  // namespace

int main() {
  TestFixtureParity();
  TestRoundTrip();
  TestKeys();
  TestReservedAndErrors();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d prefs codec check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Prefs codec checks passed (%d rules)\n", pp_prefs_rule_count());
  return 0;
}