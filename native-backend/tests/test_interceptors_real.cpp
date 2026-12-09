#include "block.h"
#include "breakpoint.h"
#include "chain.h"
#include "crypto_body.h"
#include "environment.h"
#include "hosts.h"
#include "json_value.h"
#include "map.h"
#include "network_condition.h"
#include "report.h"
#include "rewrite.h"

#include <cstdio>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

std::string ReadAll(const std::string& path) {
  std::ifstream stream(path, std::ios::binary);
  std::ostringstream buffer;
  buffer << stream.rdbuf();
  return buffer.str();
}

const aquascope::json::Value* Get(const aquascope::json::Value& value,
                                 const std::string& key) {
  return value.Find(key);
}

std::string Text(const aquascope::json::Value& value, const std::string& key,
                 const std::string& fallback = "") {
  const aquascope::json::Value* found = value.Find(key);
  return found != nullptr ? found->AsString(fallback) : fallback;
}

std::vector<aquascope::http1::Header> ParseHeaders(
    const aquascope::json::Value& value) {
  std::vector<aquascope::http1::Header> headers;
  if (!value.IsObject()) {
    return headers;
  }
  for (const auto& entry : value.object) {
    if (entry.second.IsString()) {
      headers.push_back({entry.first, entry.second.string_value});
    } else if (entry.second.IsArray()) {
      for (const aquascope::json::Value& item : entry.second.array) {
        headers.push_back({entry.first, item.AsString("")});
      }
    }
  }
  return headers;
}

std::map<std::string, std::vector<std::string>> HeaderMap(
    const std::vector<aquascope::http1::Header>& headers) {
  std::map<std::string, std::vector<std::string>> map;
  for (const auto& header : headers) {
    map[header.name].push_back(header.value);
  }
  return map;
}

bool SameHeaders(
    const std::vector<aquascope::http1::Header>& actual,
    const aquascope::json::Value& expected) {
  const auto actual_map = HeaderMap(actual);
  std::map<std::string, std::vector<std::string>> expected_map;
  if (expected.IsObject()) {
    for (const auto& entry : expected.object) {
      if (entry.second.IsString()) {
        expected_map[entry.first].push_back(entry.second.string_value);
      } else if (entry.second.IsArray()) {
        for (const aquascope::json::Value& value : entry.second.array) {
          expected_map[entry.first].push_back(value.AsString(""));
        }
      }
    }
  }
  return actual_map == expected_map;
}

void CheckHeaders(const std::vector<aquascope::http1::Header>& actual,
                  const aquascope::json::Value& expected, const char* what) {
  if (!SameHeaders(actual, expected)) {
    std::fprintf(stderr, "FAIL: %s\n  actual:", what);
    for (const auto& entry : HeaderMap(actual)) {
      std::fprintf(stderr, " %s=", entry.first.c_str());
      for (const auto& value : entry.second) {
        std::fprintf(stderr, "[%s]", value.c_str());
      }
    }
    std::fprintf(stderr, "\n  expected:");
    if (expected.IsObject()) {
      for (const auto& entry : expected.object) {
        std::fprintf(stderr, " %s=", entry.first.c_str());
        if (entry.second.IsString()) {
          std::fprintf(stderr, "[%s]", entry.second.string_value.c_str());
        } else if (entry.second.IsArray()) {
          for (const auto& value : entry.second.array) {
            std::fprintf(stderr, "[%s]", value.AsString("").c_str());
          }
        }
      }
    }
    std::fprintf(stderr, "\n");
    ++g_failures;
  }
}

const aquascope::json::Value* ResolveItems(
    const aquascope::json::Value& items, const std::string& path) {
  if (path.empty()) {
    return nullptr;
  }
  std::string key = path;
  while (!key.empty() && key[0] == '/') {
    key.erase(0, 1);
  }
  const aquascope::json::Value* direct = items.Find(path);
  if (direct != nullptr) {
    return direct;
  }
  return items.Find("/" + key);
}

void TestEnvironment(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "environment");
  const aquascope::environment::Config config =
      aquascope::environment::ParseConfig(*Get(section, "config"));
  const aquascope::json::Value& inputs = *Get(section, "inputs");
  const aquascope::json::Value& expected = *Get(section, "expected");
  Check(inputs.array.size() == expected.array.size(), "environment case count");
  for (std::size_t index = 0; index < inputs.array.size() &&
                              index < expected.array.size();
       ++index) {
    const std::string rendered = aquascope::environment::Render(
        config, inputs.array[index].AsString(""));
    Check(rendered == expected.array[index].AsString(""),
          "environment render matches legacy");
  }
  Check(aquascope::environment::FlatMap(config).at("host") == "dev.test",
        "environment active overrides global");
}

void TestHosts(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "hosts");
  aquascope::interceptors::HostsTable table;
  std::string error;
  Check(aquascope::interceptors::HostsTable::Load(*Get(section, "config"),
                                                 &table, &error),
        "hosts config loads");
  const aquascope::json::Value& inputs = *Get(section, "inputs");
  const aquascope::json::Value& expected = *Get(section, "expected");
  for (std::size_t index = 0;
       index < inputs.array.size() && index < expected.array.size(); ++index) {
    const std::string address = table.Resolve(inputs.array[index].AsString(""));
    const aquascope::json::Value& want = expected.array[index];
    if (want.IsString()) {
      Check(address == want.string_value, "hosts resolve matches legacy");
    } else {
      Check(address.empty(), "hosts miss matches legacy");
    }
  }
}

void TestBlock(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "block");
  aquascope::interceptors::BlockTable table;
  std::string error;
  Check(aquascope::interceptors::BlockTable::Load(*Get(section, "config"),
                                                 &table, &error),
        "block config loads");
  const aquascope::json::Value& inputs = *Get(section, "inputs");
  const aquascope::json::Value& expected = *Get(section, "expected");
  for (std::size_t index = 0;
       index < inputs.array.size() && index < expected.array.size(); ++index) {
    const std::string url = inputs.array[index].AsString("");
    const aquascope::json::Value& want = expected.array[index];
    const aquascope::json::Value* request = want.Find("request");
    const aquascope::json::Value* response = want.Find("response");
    Check(table.Blocks(url, aquascope::interceptors::BlockTarget::kRequest) ==
              (request != nullptr && request->AsBool(false)),
          "block request matches legacy");
    Check(table.Blocks(url, aquascope::interceptors::BlockTarget::kResponse) ==
              (response != nullptr && response->AsBool(false)),
          "block response matches legacy");
  }
}

void TestRewrite(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "rewrite");
  const aquascope::json::Value& items = *Get(section, "items");
  const aquascope::json::Value& environment = *Get(fixture, "environment");
  const aquascope::environment::Config env =
      aquascope::environment::ParseConfig(*Get(environment, "config"));

  aquascope::interceptors::RewriteTable table;
  std::string error;
  const auto loader = [&items](const std::string& path,
                               aquascope::json::Value* out,
                               std::string* load_error) {
    const aquascope::json::Value* found = ResolveItems(items, path);
    if (found == nullptr) {
      if (load_error != nullptr) {
        *load_error = "fixture_item_missing";
      }
      return false;
    }
    *out = *found;
    return true;
  };
  aquascope::json::Value rules_document = aquascope::json::Value::Object();
  rules_document.Set("enabled", aquascope::json::Value::Bool(true));
  rules_document.Set("rules", *Get(section, "rules"));
  if (!table.Load(rules_document, loader, &error)) {
    std::fprintf(stderr, "rewrite load error: %s\n", error.c_str());
    ++g_failures;
  }
  aquascope::interceptors::RewriteInterceptor rewrite(table, env);

  const aquascope::json::Value& cases = *Get(section, "cases");
  const aquascope::json::Value& expected = *Get(section, "expected");
  for (std::size_t index = 0;
       index < cases.array.size() && index < expected.array.size(); ++index) {
    const aquascope::json::Value& input = cases.array[index];
    const aquascope::json::Value& want = expected.array[index];
    aquascope::interceptors::Exchange exchange;
    exchange.method = Text(input, "method");
    exchange.url = Text(input, "url");
    exchange.request_headers = ParseHeaders(*Get(input, "requestHeaders"));
    exchange.request_body = Text(input, "requestBody");
    exchange.status = static_cast<int>(Get(input, "responseStatus")->AsInt(0));
    exchange.response_headers = ParseHeaders(*Get(input, "responseHeaders"));
    exchange.response_body = Text(input, "responseBody");

    rewrite.Run(aquascope::interceptors::Hook::kOnRequest, &exchange, &error);
    rewrite.Run(aquascope::interceptors::Hook::kOnResponse, &exchange, &error);

    Check(exchange.method == Text(want, "method"), "rewrite method matches");
    Check(exchange.url == Text(want, "url"), "rewrite url matches");
    Check(exchange.request_body == Text(want, "requestBody"),
          "rewrite request body matches");
    Check(exchange.status == static_cast<int>(Get(want, "responseStatus")->AsInt(0)),
          "rewrite response status matches");
    Check(exchange.response_body == Text(want, "responseBody"),
          "rewrite response body matches");
    CheckHeaders(exchange.request_headers, *Get(want, "requestHeaders"),
                 "rewrite request headers match");
    CheckHeaders(exchange.response_headers, *Get(want, "responseHeaders"),
                 "rewrite response headers match");
  }

  const aquascope::json::Value& redirect = *Get(section, "redirect");
  const std::string target =
      rewrite.RedirectFor(Text(redirect, "input"));
  Check(target == Text(redirect, "expected"), "rewrite redirect matches");
}

void TestMap(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "map");
  const aquascope::json::Value& environment = *Get(fixture, "environment");
  const aquascope::environment::Config env =
      aquascope::environment::ParseConfig(*Get(environment, "config"));
  const aquascope::json::Value& item = *Get(section, "item");
  aquascope::json::Value rules = aquascope::json::Value::Object();
  rules.Set("enabled", aquascope::json::Value::Bool(true));
  aquascope::json::Value list = aquascope::json::Value::Array();
  list.Push(*Get(section, "rule"));
  rules.Set("rules", list);

  aquascope::interceptors::MapTable table;
  std::string error;
  const auto loader = [&item](const std::string&, aquascope::json::Value* out,
                              std::string*) {
    *out = item;
    return true;
  };
  Check(table.Load(rules, loader, &error), "map rules load");
  aquascope::interceptors::MapInterceptor map(table, nullptr, env);
  aquascope::interceptors::Exchange exchange;
  exchange.method = "GET";
  exchange.url = Text(section, "url");
  const bool short_circuit =
      map.Run(aquascope::interceptors::Hook::kExecute, &exchange, &error);
  const aquascope::json::Value& want = *Get(section, "expected");
  Check(short_circuit, "map execute short circuits");
  Check(exchange.status == static_cast<int>(Get(want, "status")->AsInt(0)),
        "map status matches legacy");
  Check(exchange.response_body == Text(want, "body"), "map body matches legacy");
  CheckHeaders(exchange.response_headers, *Get(want, "headers"),
               "map headers match legacy");
}

void TestCrypto(const aquascope::json::Value& fixture) {
  const aquascope::json::Value& section = *Get(fixture, "crypto");
  aquascope::codec::CryptoKeyConfig config;
  const aquascope::json::Value& raw = *Get(section, "config");
  config.key = Text(raw, "key");
  config.iv = Text(raw, "iv");
  config.iv_source = Text(raw, "ivSource", "manual");
  config.mode = Text(raw, "mode", "ECB");
  config.padding = Text(raw, "padding", "PKCS7");
  config.iv_prefix_length = static_cast<int>(Get(raw, "ivPrefixLength")->AsInt(16));
  config.key_length = static_cast<int>(Get(raw, "keyLength")->AsInt(128));

  const std::string cipher = Text(section, "cipherBase64");
  const aquascope::codec::CryptoDecodeResult result =
      aquascope::codec::DecodeWithConfig(cipher, config, "utf-8");
  const aquascope::json::Value& want = *Get(section, "expected");
  Check(result.ok == want.Find("ok")->AsBool(false), "crypto decode ok");
  Check(result.text == Text(want, "text"), "crypto plaintext matches legacy");
  Check(result.has_text == want.Find("hasText")->AsBool(false),
        "crypto hasText matches legacy");
}

void TestRealChainOrder() {
  const aquascope::environment::Config env{};
  aquascope::interceptors::HostsTable hosts;
  hosts.Add({"id", "", "example.test", "127.0.0.1", true, false});
  aquascope::interceptors::BlockTable block;
  block.Add({"https://blocked.test/*",
             aquascope::interceptors::BlockTarget::kRequest, true});
  aquascope::interceptors::MapTable map;
  aquascope::interceptors::RewriteTable rewrite;
  aquascope::interceptors::NetworkCondition condition;
  aquascope::interceptors::ReportQueue report(8, 100,
                                             [](const std::string&, uint32_t) {
                                               return true;
                                             });
  aquascope::interceptors::BreakpointQueue breakpoints;

  aquascope::interceptors::InterceptorChain chain;
  chain.Apply(
      {std::make_shared<aquascope::interceptors::HostsInterceptor>(hosts),
       std::make_shared<aquascope::interceptors::MapInterceptor>(map),
       std::make_shared<aquascope::interceptors::RewriteInterceptor>(rewrite),
       std::make_shared<aquascope::interceptors::BlockInterceptor>(block)},
      1);
  aquascope::interceptors::Exchange exchange;
  exchange.url = "https://example.test/path";
  chain.Run(aquascope::interceptors::Hook::kPreConnect, &exchange);
  Check(exchange.url == "https://example.test/path",
        "real hosts keeps request url");
  Check(exchange.connect_url == "https://127.0.0.1/path",
        "real hosts rewrites connect target");
  Check(exchange.trace.size() == 4, "real chain runs all interceptors");

  aquascope::interceptors::Exchange blocked;
  blocked.url = "https://blocked.test/path";
  blocked.upstream_connections = 3;
  const auto result =
      chain.Run(aquascope::interceptors::Hook::kOnRequest, &blocked);
  Check(result == aquascope::interceptors::ChainResult::kShortCircuit,
        "real block short circuits on request");
  Check(blocked.blocked_request, "real block marks request");
  Check(blocked.upstream_connections == 0, "real block avoids upstream");
  report.Stop();
  (void)condition;
  (void)breakpoints;
}

}  // namespace

int main() {
  const std::string path = std::string(AQUASCOPE_SOURCE_DIR) +
                           "/test/fixtures/ohos_native_interceptor_compat/"
                           "expected/interceptors.json";
  const std::string content = ReadAll(path);
  aquascope::json::Value fixture;
  const aquascope::json::ParseResult parsed =
      aquascope::json::Parse(content, &fixture);
  if (!parsed.ok) {
    std::fprintf(stderr, "fixture parse failed: %s\n", parsed.error.c_str());
    return 1;
  }
  TestEnvironment(fixture);
  TestHosts(fixture);
  TestBlock(fixture);
  TestRewrite(fixture);
  TestMap(fixture);
  TestCrypto(fixture);
  TestRealChainOrder();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d interceptor check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Interceptor real checks passed\n");
  return 0;
}