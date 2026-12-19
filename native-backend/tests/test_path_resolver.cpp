#include "aquascope_path.h"

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

const char* kSupport = "/data/app/support";
const char* kProxy = "/data/app/support/.aquascope";

pp_path_roots Roots() {
  pp_path_roots roots{};
  roots.support_root = kSupport;
  roots.proxy_config_root = kProxy;
  return roots;
}

std::string Resolve(const pp_path_roots& roots, const char* logical,
                    const char* placeholder, pp_path_status* status) {
  char buffer[1024] = {0};
  *status = pp_path_resolve(&roots, logical, placeholder, buffer, sizeof(buffer));
  return buffer;
}

struct Expected {
  const char* logical;
  int root;
  const char* relative;
  bool placeholder;
};

const Expected kExpected[] = {
    {"config", 1, "config.cnf", false},
    {"request_rewrite", 1, "request_rewrite.json", false},
    {"request_rewrite_item", 1, "rewrite/x.json", true},
    {"request_crypto", 1, "request_crypto.json", false},
    {"request_map", 0, "request_map.json", false},
    {"request_map_item", 0, "request_map/x.json", true},
    {"script", 0, "script.json", false},
    {"hosts", 0, "hosts.json", false},
    {"request_breakpoint", 0, "request_breakpoint.json", false},
    {"request_block", 0, "request_block.json", false},
    {"request_surge", 0, "request_surge.json", false},
    {"request_plugin", 0, "request_plugin.json", false},
    {"network_condition", 0, "network_condition.json", false},
    {"environments", 0, "environments.json", false},
    {"client_certificates_index", 0, "client_certificates.json", false},
    {"client_certificate_item", 0, "client_certificates/x.crt", true},
    {"histories", 0, "histories.json", false},
    {"history_dir", 0, "history", false},
    {"history_file", 0, "history/x", true},
    {"favorites", 0, "favorites.json", false},
    {"mihomo_connection_history", 0, "mihomo/connection-history.json", false},
    {"mihomo_connection_favorites", 0, "mihomo/connection-favorites.json", false},
    {"report_servers", 0, "report_servers.json", false},
    {"ui_config", 0, "ui_config.json", false},
    {"ca_certificate", 0, "ca.crt", false},
    {"ca_private_key", 0, "ca_key.pem", false},
};

void TestEveryRule() {
  const pp_path_roots roots = Roots();
  Check(pp_path_rule_count() == static_cast<int>(sizeof(kExpected) / sizeof(kExpected[0])),
        "path rule count matches expected table");
  for (const Expected& expected : kExpected) {
    pp_path_status status = PP_PATH_OK;
    const std::string path =
        Resolve(roots, expected.logical, expected.placeholder ? "x" : nullptr, &status);
    Check(status == PP_PATH_OK, expected.logical);
    const std::string prefix = expected.root == 0 ? kSupport : kProxy;
    Check(path == prefix + "/" + expected.relative, expected.logical);
  }
}

void TestPlaceholderRules() {
  const pp_path_roots roots = Roots();
  pp_path_status status = PP_PATH_OK;
  Resolve(roots, "request_rewrite_item", nullptr, &status);
  Check(status == PP_PATH_PLACEHOLDER_REQUIRED, "placeholder rule requires value");

  Resolve(roots, "request_rewrite_item", "..", &status);
  Check(status == PP_PATH_INVALID_PATH, "dot-dot placeholder rejected");

  Resolve(roots, "request_rewrite_item", "a/b", &status);
  Check(status == PP_PATH_INVALID_PATH, "separator in placeholder rejected");

  Resolve(roots, "config", "extra", &status);
  Check(status == PP_PATH_INVALID_PATH, "placeholder on fixed rule rejected");

  Resolve(roots, "unknown_entry", nullptr, &status);
  Check(status == PP_PATH_UNKNOWN_LOGICAL, "unknown logical rejected");
}

void TestStoredPaths() {
  const pp_path_roots roots = Roots();
  char buffer[1024] = {0};

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_PROXY_CONFIG, "/rewrite/a.json", 0,
                               buffer, sizeof(buffer)) == PP_PATH_OK,
        "leading separator sidecar resolves");
  Check(std::strcmp(buffer, "/data/app/support/.aquascope/rewrite/a.json") == 0,
        "leading separator stays relative to proxy root");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "request_map/a.json", 0,
                               buffer, sizeof(buffer)) == PP_PATH_OK,
        "relative sidecar resolves");
  Check(std::strcmp(buffer, "/data/app/support/request_map/a.json") == 0,
        "relative sidecar uses support root");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "../evil.json", 0,
                               buffer, sizeof(buffer)) == PP_PATH_TRAVERSAL,
        "parent traversal rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "a/../../b.json", 0,
                               buffer, sizeof(buffer)) == PP_PATH_TRAVERSAL,
        "embedded traversal rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "/data/app/support/ca.crt",
                               1, buffer, sizeof(buffer)) == PP_PATH_OK,
        "absolute path inside support root accepted");
  Check(std::strcmp(buffer, "/data/app/support/ca.crt") == 0,
        "absolute path preserved");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "/data/app/support/../secret",
                               1, buffer, sizeof(buffer)) == PP_PATH_TRAVERSAL,
        "absolute traversal rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "/etc/passwd", 1,
                               buffer, sizeof(buffer)) == PP_PATH_OUTSIDE_ROOT,
        "absolute path outside roots rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "/rewrite/a.json", 1,
                               buffer, sizeof(buffer)) == PP_PATH_OUTSIDE_ROOT,
        "absolute mode does not reinterpret leading separator");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "C:\\Windows\\x", 0,
                               buffer, sizeof(buffer)) == PP_PATH_OUTSIDE_ROOT,
        "drive letter rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, "//server/share/x", 0,
                               buffer, sizeof(buffer)) == PP_PATH_OUTSIDE_ROOT,
        "UNC path rejected");

  Check(pp_path_resolve_stored(&roots, PP_PATH_ROOT_SUPPORT, ".", 0, buffer,
                               sizeof(buffer)) == PP_PATH_INVALID_PATH,
        "empty relative rejected");
}

void TestHistoryBasenameFallback() {
  const pp_path_roots roots = Roots();
  char buffer[1024] = {0};

  Check(pp_path_resolve_history(&roots, "/tmp/old/000123.txt", buffer,
                                sizeof(buffer)) == PP_PATH_OK,
        "history basename fallback resolves");
  Check(std::strcmp(buffer, "/data/app/support/history/000123.txt") == 0,
        "history file pinned to support history directory");

  Check(pp_path_resolve_history(&roots, "C:\\old\\session.txt", buffer,
                                sizeof(buffer)) == PP_PATH_OK,
        "windows-style history basename accepted");
  Check(std::strcmp(buffer, "/data/app/support/history/session.txt") == 0,
        "history basename uses last separator");

  Check(pp_path_resolve_history(&roots, "../", buffer, sizeof(buffer)) ==
            PP_PATH_INVALID_PATH,
        "empty history basename rejected");
  Check(pp_path_resolve_history(&roots, "/tmp/..", buffer, sizeof(buffer)) ==
            PP_PATH_INVALID_PATH,
        "dot-dot history basename rejected");
}

void TestRootsAndBuffers() {
  char buffer[1024] = {0};
  pp_path_roots empty{};
  Check(pp_path_resolve(&empty, "config", nullptr, buffer, sizeof(buffer)) ==
            PP_PATH_INVALID_ROOT,
        "missing roots rejected");

  const pp_path_roots roots = Roots();
  char small[8] = {0};
  Check(pp_path_resolve(&roots, "config", nullptr, small, sizeof(small)) ==
            PP_PATH_BUFFER_TOO_SMALL,
        "small buffer rejected");
  Check(pp_path_resolve(&roots, "config", nullptr, nullptr, 0) ==
            PP_PATH_BUFFER_TOO_SMALL,
        "null buffer rejected");

  Check(std::strcmp(pp_path_status_string(PP_PATH_TRAVERSAL), "traversal") == 0,
        "status string stable");
  Check(std::strcmp(pp_path_rule_name(0), "config") == 0, "rule name ordered");
  Check(pp_path_rule_name(-1) == nullptr && pp_path_rule_name(999) == nullptr,
        "rule name bounds");
}

void TestResolveDoesNotCreateFiles() {
  const std::filesystem::path root =
      std::filesystem::temp_directory_path() / "aquascope_path_probe";
  std::filesystem::remove_all(root);
  const std::string support = (root / "support").string();
  const std::string proxy = (root / "support" / ".aquascope").string();
  pp_path_roots roots{};
  roots.support_root = support.c_str();
  roots.proxy_config_root = proxy.c_str();
  pp_path_status status = PP_PATH_OK;
  const std::string path = Resolve(roots, "hosts", nullptr, &status);
  Check(status == PP_PATH_OK && path == support + "/hosts.json",
        "resolve returns path without creating it");
  Check(!std::filesystem::exists(support), "support root untouched");
  Check(!std::filesystem::exists(proxy), "proxy root untouched");
}

}  // namespace

int main() {
  TestEveryRule();
  TestPlaceholderRules();
  TestStoredPaths();
  TestHistoryBasenameFallback();
  TestRootsAndBuffers();
  TestResolveDoesNotCreateFiles();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d path resolver check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Path resolver checks passed (%d rules)\n", pp_path_rule_count());
  return 0;
}