// Surge module hot-path benchmark (report only; thresholds never gate CI).
//
// Covers the three Surge workloads PLAN_ROUND17 A4 asks to record:
//   * a 4096-rule mixed table load (with the same four plugins every run),
//   * first-match-wins rule scans that hit near the end and that miss,
//   * URL-REGEX match cost for hits.
// Numbers are host-only: they say nothing about device performance.
#include "surge.h"
#include "json_value.h"
#include "atomic_file.h"

#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

namespace {

using aquascope::json::Value;

constexpr int kRuleCount = 4096;
constexpr int kRegexRules = 512;
constexpr int kScanQueries = 200;
constexpr int kRegexQueries = 200;

double MsSince(std::chrono::steady_clock::time_point start) {
  return std::chrono::duration<double, std::milli>(
             std::chrono::steady_clock::now() - start)
      .count();
}

Value Metric(const char* name, double value, const char* unit) {
  Value metric = Value::Object();
  metric.Set("name", Value::String(name));
  metric.Set("value", Value::Number(std::to_string(value)));
  metric.Set("unit", Value::String(unit));
  return metric;
}

std::string RuleValue(int index) {
  return "host" + std::to_string(index) + ".example.com";
}

// A rule document mixing the four evaluation paths: constant-time domain
// suffix/keyword compares, exact domain compares and URL-REGEX matching. Only
// every 32nd rule is a regex, because a realistic imported module is dominated
// by domain rules; the regex-only benchmark below measures regex cost alone.
Value MixedRules() {
  Value list = Value::Array();
  for (int index = 0; index < kRuleCount; ++index) {
    Value rule = Value::Object();
    switch (index % 32) {
      case 0:
        rule.Set("type", Value::String("URL-REGEX"));
        rule.Set("value",
                 Value::String("^https?://rx" + std::to_string(index) +
                               "\\.example\\.com/path"));
        break;
      case 1:
        rule.Set("type", Value::String("DOMAIN"));
        rule.Set("value", Value::String(RuleValue(index)));
        break;
      case 2:
        rule.Set("type", Value::String("DOMAIN-KEYWORD"));
        rule.Set("value",
                 Value::String("kw" + std::to_string(index) + ".example"));
        break;
      default:
        rule.Set("type", Value::String("DOMAIN-SUFFIX"));
        rule.Set("value", Value::String(RuleValue(index)));
        break;
    }
    rule.Set("policy", Value::String("REJECT"));
    list.Push(rule);
  }
  Value document = Value::Object();
  document.Set("enabled", Value::Bool(true));
  document.Set("list", list);
  return document;
}

// Four plugins, each with rules plus rewrite/map/header/script sections, so
// the load benchmark also pays for module parsing and embedded script files.
Value FourPlugins() {
  Value list = Value::Array();
  for (int index = 0; index < 4; ++index) {
    Value plugin = Value::Object();
    plugin.Set("id", Value::String("plg_perf" + std::to_string(index)));
    plugin.Set("name", Value::String("Perf" + std::to_string(index)));
    plugin.Set("description", Value::String("benchmark module"));
    plugin.Set(
        "module",
        Value::String(
            "#!name=Perf" + std::to_string(index) +
            "\n[URL Rewrite]\n^https?://perf" +
            std::to_string(index) +
            "\\.example\\.com/(.*) https://target.example.com/$1 302\n"
            "[Map Local]\n^https?://map" + std::to_string(index) +
            "\\.example\\.com/ data.json status=200\n"
            "[Header Rewrite]\n^https?://hdr" + std::to_string(index) +
            "\\.example\\.com/ http-request set-header X-Perf yes\n"
            "[Script]\nhttp-request ^https?://script" + std::to_string(index) +
            "\\.example\\.com/ script-path=main.js\n"
            "[MITM]\nhostname = %APPEND% *.example.com\n"));
    Value files = Value::Object();
    files.Set("main.js", Value::String("$done({});"));
    files.Set("data.json", Value::String("{\"ok\":true}"));
    plugin.Set("files", files);
    list.Push(plugin);
  }
  Value document = Value::Object();
  document.Set("enabled", Value::Bool(true));
  document.Set("list", list);
  return document;
}

Value RegexOnlyRules() {
  Value list = Value::Array();
  for (int index = 0; index < kRegexRules; ++index) {
    Value rule = Value::Object();
    rule.Set("type", Value::String("URL-REGEX"));
    rule.Set("value", Value::String("^https?://regex" + std::to_string(index) +
                                   "\\.example\\.com/item/[0-9]+$"));
    rule.Set("policy", Value::String("REJECT"));
    list.Push(rule);
  }
  Value document = Value::Object();
  document.Set("enabled", Value::Bool(true));
  document.Set("list", list);
  return document;
}

std::vector<aquascope::http1::Header> HeadersFor(const std::string& host) {
  return {{"Host", host}, {"User-Agent", "AquascopePerf"}};
}

Value RunLoadBenchmark() {
  const Value surge = MixedRules();
  const Value plugins = FourPlugins();
  aquascope::interceptors::SurgeTable table;
  std::string error;
  const auto start = std::chrono::steady_clock::now();
  const bool loaded =
      aquascope::interceptors::SurgeTable::Load(surge, plugins, "", &table,
                                                &error);
  const double load_ms = MsSince(start);
  Value result = Value::Object();
  result.Set("id", Value::String("P7-PERF-01"));
  result.Set("rules", Value::Integer(kRuleCount));
  result.Set("plugins", Value::Integer(4));
  result.Set("loadedRules",
             Value::Integer(static_cast<int64_t>(table.Size())));
  Value metrics = Value::Array();
  metrics.Push(Metric("load", load_ms, "ms"));
  result.Set("metrics", metrics);
  result.Set("ok",
             Value::Bool(loaded && table.Size() == kRuleCount &&
                         table.plugins().size() == 4 && load_ms < 30000));
  return result;
}

Value RunScanBenchmark() {
  const Value surge = MixedRules();
  Value empty = Value::Object();
  empty.Set("enabled", Value::Bool(true));
  Value empty_list = Value::Array();
  empty.Set("list", empty_list);
  aquascope::interceptors::SurgeTable table;
  std::string error;
  if (!aquascope::interceptors::SurgeTable::Load(surge, empty, "", &table,
                                                 &error)) {
    Value failed = Value::Object();
    failed.Set("id", Value::String("P7-PERF-02"));
    failed.Set("metrics", Value::Array());
    failed.Set("ok", Value::Bool(false));
    return failed;
  }

  // Hits sit one rule from the end of the table, so each lookup walks almost
  // the whole list before first-match-wins stops it.
  const int hit_rule = kRuleCount - 2;
  const std::string hit_url = "https://" + RuleValue(hit_rule) + "/path";
  int hits = 0;
  const auto hit_start = std::chrono::steady_clock::now();
  for (int index = 0; index < kScanQueries; ++index) {
    if (table.Find(hit_url, HeadersFor(RuleValue(hit_rule))).rule != nullptr)
      ++hits;
  }
  const double hit_ms = MsSince(hit_start);

  // A miss walks every rule, including every URL-REGEX pattern.
  const std::string miss_url = "https://unmatched.example.net/path";
  int misses = 0;
  const auto miss_start = std::chrono::steady_clock::now();
  for (int index = 0; index < kScanQueries; ++index) {
    if (table.Find(miss_url, HeadersFor("unmatched.example.net")).rule ==
        nullptr)
      ++misses;
  }
  const double miss_ms = MsSince(miss_start);

  Value result = Value::Object();
  result.Set("id", Value::String("P7-PERF-02"));
  result.Set("rules", Value::Integer(kRuleCount));
  result.Set("queries", Value::Integer(kScanQueries));
  Value metrics = Value::Array();
  metrics.Push(Metric("hitNearEnd", hit_ms, "ms"));
  metrics.Push(Metric("missFullScan", miss_ms, "ms"));
  metrics.Push(Metric("perQueryHit",
                      hit_ms / static_cast<double>(kScanQueries), "ms"));
  metrics.Push(Metric("perQueryMiss",
                      miss_ms / static_cast<double>(kScanQueries), "ms"));
  result.Set("metrics", metrics);
  result.Set("ok",
             Value::Bool(hits == kScanQueries && misses == kScanQueries &&
                         hit_ms < 5000 && miss_ms < 5000));
  return result;
}

Value RunUrlRegexBenchmark() {
  const Value surge = RegexOnlyRules();
  Value empty = Value::Object();
  empty.Set("enabled", Value::Bool(true));
  empty.Set("list", Value::Array());
  aquascope::interceptors::SurgeTable table;
  std::string error;
  if (!aquascope::interceptors::SurgeTable::Load(surge, empty, "", &table,
                                                 &error)) {
    Value failed = Value::Object();
    failed.Set("id", Value::String("P7-PERF-03"));
    failed.Set("metrics", Value::Array());
    failed.Set("ok", Value::Bool(false));
    return failed;
  }

  // Each query matches a different regex, so the average scan stops halfway.
  int hits = 0;
  const auto start = std::chrono::steady_clock::now();
  for (int index = 0; index < kRegexQueries; ++index) {
    const int rule = index % kRegexRules;
    const std::string host = "regex" + std::to_string(rule) + ".example.com";
    const std::string url = "https://" + host + "/item/" +
                            std::to_string(1000 + rule);
    auto match = table.Find(url, HeadersFor(host));
    if (match.rule != nullptr) ++hits;
  }
  const double regex_ms = MsSince(start);

  Value result = Value::Object();
  result.Set("id", Value::String("P7-PERF-03"));
  result.Set("rules", Value::Integer(kRegexRules));
  result.Set("queries", Value::Integer(kRegexQueries));
  Value metrics = Value::Array();
  metrics.Push(Metric("match", regex_ms, "ms"));
  metrics.Push(Metric("perQuery",
                      regex_ms / static_cast<double>(kRegexQueries), "ms"));
  result.Set("metrics", metrics);
  result.Set("ok",
             Value::Bool(hits == kRegexQueries && regex_ms < 20000));
  return result;
}

}  // namespace

int main(int argc, char** argv) {
  const char* output = "build/P7-surge-perf.json";
  for (int index = 1; index + 1 < argc; ++index) {
    if (std::strcmp(argv[index], "--json") == 0) {
      output = argv[index + 1];
    }
  }

  Value report = Value::Object();
  report.Set("suite", Value::String("surge"));
  report.Set("generatedAt", Value::String("host-run"));
  report.Set("machine",
             Value::String(std::string("cpp") +
                           std::to_string(sizeof(void*) * 8) + "-bit"));
  report.Set("hardwareThreads",
             Value::Integer(
                 static_cast<int64_t>(std::thread::hardware_concurrency())));
  report.Set("device",
             Value::String("not-verified (host benchmark; not a device "
                           "conclusion)"));

  Value results = Value::Array();
  results.Push(RunLoadBenchmark());
  results.Push(RunScanBenchmark());
  results.Push(RunUrlRegexBenchmark());
  report.Set("results", results);

  const std::string serialized = aquascope::json::Serialize(report);
  if (!aquascope::storage::AtomicWriteFile(output, serialized, false).ok()) {
    std::fprintf(stderr, "cannot write %s\n", output);
    return 2;
  }
  std::printf("%s\n", serialized.c_str());
  return 0;
}
