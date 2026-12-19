#include "interceptors/surge.h"

#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>

#include "interceptors/chain.h"
#include "mcp/dispatcher.h"
#include "mcp/rules.h"
#include "mcp/surface.h"
#include "runtime/rule_engine.h"
#include "storage/rule_store.h"

namespace {

int g_failures = 0;

void Check(bool condition, const char* what) {
  if (!condition) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

using aquascope::interceptors::Exchange;
using aquascope::interceptors::Hook;
using aquascope::interceptors::InterceptorChain;
using aquascope::interceptors::SurgeInterceptor;
using aquascope::interceptors::SurgeMatchType;
using aquascope::interceptors::SurgeTable;
using aquascope::json::Value;

Value ParseJson(const std::string& text) {
  Value value;
  aquascope::json::Parse(text, &value);
  return value;
}

std::string TempRoot(const std::string& name) {
  const auto root = std::filesystem::temp_directory_path() /
                    ("aquascope-surge-" + name);
  std::error_code ec;
  std::filesystem::remove_all(root, ec);
  std::filesystem::create_directories(root, ec);
  return root.string();
}

void WriteFile(const std::string& path, const std::string& content) {
  std::ofstream output(path, std::ios::binary);
  output << content;
}

void TestRuleParsing() {
  using aquascope::interceptors::ParseSurgeRuleLine;
  aquascope::interceptors::SurgeRule rule;
  std::string error;
  Check(ParseSurgeRuleLine("DOMAIN-SUFFIX,example.com,REJECT", &rule, &error) &&
            rule.type == SurgeMatchType::kDomainSuffix &&
            rule.value == "example.com" &&
            rule.policy == aquascope::interceptors::SurgePolicy::kReject,
        "domain-suffix rule parses with reject policy");
  Check(ParseSurgeRuleLine("domain-keyword,ads,reject-drop", &rule, &error) &&
            rule.type == SurgeMatchType::kDomainKeyword &&
            rule.policy == aquascope::interceptors::SurgePolicy::kRejectDrop,
        "case-insensitive rule type and reject-drop policy");
  Check(ParseSurgeRuleLine("FINAL,DIRECT", &rule, &error) &&
            rule.type == SurgeMatchType::kFinal &&
            rule.policy == aquascope::interceptors::SurgePolicy::kDirect,
        "FINAL rule parses without a value");
  Check(ParseSurgeRuleLine("IP-CIDR,10.0.0.0/8,REJECT,no-resolve", &rule,
                           &error) &&
            rule.type == SurgeMatchType::kIpCidr && rule.prefix == 8 &&
            rule.no_resolve,
        "IP-CIDR rule parses prefix and no-resolve option");
  Check(ParseSurgeRuleLine("IP-CIDR6,2001:db8::/32,DIRECT", &rule, &error) &&
            rule.type == SurgeMatchType::kIpCidr6 && rule.prefix == 32,
        "IP-CIDR6 rule parses prefix");
  Check(ParseSurgeRuleLine("DEST-PORT,8443,DIRECT", &rule, &error) &&
            rule.port_low == 8443 && rule.port_high == 8443,
        "DEST-PORT single port parses");
  Check(ParseSurgeRuleLine("DEST-PORT,8000-8100,DIRECT", &rule, &error) &&
            rule.port_low == 8000 && rule.port_high == 8100,
        "DEST-PORT range parses");
  Check(!ParseSurgeRuleLine("UNKNOWN-TYPE,a,REJECT", &rule, &error) &&
            error == "invalid_argument",
        "unknown rule type is rejected");
  Check(!ParseSurgeRuleLine("IP-CIDR,999.0.0.0/8,REJECT", &rule, &error),
        "invalid IPv4 CIDR is rejected");
  Check(!ParseSurgeRuleLine("URL-REGEX,[,REJECT", &rule, &error),
        "invalid URL regex is rejected");
  Check(!ParseSurgeRuleLine("DOMAIN-SUFFIX,example.com", &rule, &error),
        "missing policy is rejected");
}

void TestRuleMatching() {
  const auto root = TempRoot("match");
  auto surge = ParseJson(R"({
    "enabled": true,
    "ruleSets": {
      "ads": ["DOMAIN-SUFFIX,ads.test", "DOMAIN,exact.ads.test"]
    },
    "list": [
      {"type":"DOMAIN","value":"blocked.test","policy":"REJECT"},
      {"type":"DOMAIN-SUFFIX","value":"suffix.test","policy":"REJECT"},
      {"type":"DOMAIN-KEYWORD","value":"track","policy":"REJECT"},
      {"type":"IP-CIDR","value":"10.0.0.0/8","policy":"REJECT"},
      {"type":"IP-CIDR6","value":"2001:db8::/32","policy":"REJECT"},
      {"type":"URL-REGEX","value":"secret[0-9]+","policy":"REJECT"},
      {"type":"USER-AGENT","value":"*EvilAgent*","policy":"REJECT"},
      {"type":"DEST-PORT","value":"8080","policy":"REJECT"},
      {"type":"RULE-SET","value":"ads","policy":"REJECT"}
    ]
  })");
  auto plugins = ParseJson(R"({"enabled": true, "list": []})");
  SurgeTable table;
  std::string error;
  Check(SurgeTable::Load(surge, plugins, root, &table, &error),
        "surge table loads");
  auto matched = [&](const std::string& url,
                     const std::string& user_agent = "") {
    std::vector<aquascope::http1::Header> headers;
    if (!user_agent.empty()) headers.push_back({"User-Agent", user_agent});
    return table.Find(url, headers).rule != nullptr;
  };
  Check(matched("https://blocked.test/a"), "DOMAIN matches exact host");
  Check(!matched("https://sub.blocked.test/a"), "DOMAIN does not match subdomain");
  Check(matched("https://a.suffix.test/"), "DOMAIN-SUFFIX matches subdomain");
  Check(matched("https://suffix.test/"), "DOMAIN-SUFFIX matches apex");
  Check(!matched("https://notsuffix.test/"), "DOMAIN-SUFFIX requires label boundary");
  Check(matched("https://my-tracker.test/"), "DOMAIN-KEYWORD matches substring");
  Check(matched("http://10.1.2.3/x"), "IP-CIDR matches IPv4 in range");
  Check(!matched("http://11.0.0.1/x"), "IP-CIDR rejects outside range");
  Check(matched("http://[2001:db8::1]/x"), "IP-CIDR6 matches bracketed IPv6");
  Check(matched("https://x.test/secret42"), "URL-REGEX matches URL");
  Check(matched("https://x.test/", "Mozilla EvilAgent/1"), "USER-AGENT wildcard matches");
  Check(!matched("https://x.test/", "Mozilla/5.0"), "USER-AGENT wildcard rejects");
  Check(matched("https://x.test:8080/"), "DEST-PORT matches explicit port");
  auto port_doc = ParseJson(R"({"enabled":true,"list":[
    {"type":"DEST-PORT","value":"443","policy":"DIRECT"}]})");
  SurgeTable port_table;
  Check(SurgeTable::Load(port_doc, plugins, root, &port_table, &error) &&
            port_table.Find("https://x.test/", {}).rule != nullptr,
        "DEST-PORT falls back to 443 for https");
  Check(matched("https://a.ads.test/"), "RULE-SET expands DOMAIN-SUFFIX");
  Check(matched("https://exact.ads.test/"), "RULE-SET expands DOMAIN");
  Check(!matched("https://unrelated.test/"), "no rule matches unrelated traffic");
  auto final_doc = ParseJson(R"({"enabled":true,"list":[
    {"type":"DOMAIN","value":"known.test","policy":"REJECT"},
    {"type":"FINAL","policy":"DIRECT"}]})");
  SurgeTable final_table;
  Check(SurgeTable::Load(final_doc, plugins, root, &final_table, &error),
        "table with FINAL loads");
  const auto final_match = final_table.Find("https://unrelated.test/", {});
  Check(final_match.rule != nullptr &&
            final_match.rule->policy ==
                aquascope::interceptors::SurgePolicy::kDirect,
        "FINAL matches remaining traffic and keeps its DIRECT policy");
  const auto first_match = final_table.Find("https://known.test/", {});
  Check(first_match.rule != nullptr &&
            first_match.rule->policy ==
                aquascope::interceptors::SurgePolicy::kReject,
        "first matching rule wins before FINAL");

  auto bad = ParseJson(R"({"enabled":true,"list":[
    {"type":"DOMAIN","value":"x.test","policy":"REJECT"},
    {"type":"DOMAIN","value":"y.test","policy":"REJECT"}]})");
  auto with_bad = ParseJson(R"({"enabled":true,"list":[
    {"type":"NOPE","value":"x.test","policy":"REJECT"}]})");
  SurgeTable ignored;
  Check(!SurgeTable::Load(with_bad, plugins, root, &ignored, &error),
        "invalid surge rule document fails validation");
  auto missing_set = ParseJson(R"({"enabled":true,"list":[
    {"type":"RULE-SET","value":"missing","policy":"REJECT"}]})");
  Check(!SurgeTable::Load(missing_set, plugins, root, &ignored, &error),
        "unknown RULE-SET reference fails validation");
  (void)bad;
}

void TestInterceptorReject() {
  const auto root = TempRoot("reject");
  auto surge = ParseJson(R"({"enabled":true,"list":[
    {"type":"DOMAIN-SUFFIX","value":"reject.test","policy":"REJECT-DROP"},
    {"type":"FINAL","policy":"DIRECT"}]})");
  auto plugins = ParseJson(R"({"enabled":true,"list":[]})");
  SurgeTable table;
  std::string error;
  Check(SurgeTable::Load(surge, plugins, root, &table, &error),
        "reject table loads");
  InterceptorChain chain;
  chain.Apply({std::make_shared<SurgeInterceptor>(std::move(table))}, 1);
  Exchange exchange;
  exchange.url = "https://reject.test/path";
  exchange.method = "GET";
  const auto result = chain.Run(Hook::kOnRequest, &exchange);
  Check(result == aquascope::interceptors::ChainResult::kShortCircuit &&
            exchange.blocked_request,
        "REJECT-DROP short-circuits and marks the request blocked");
  bool traced = false;
  for (const auto& entry : exchange.trace) {
    if (entry.find("surge:REJECT-DROP:") != std::string::npos) traced = true;
  }
  Check(traced, "surge decision is recorded in the exchange trace");

  Exchange direct;
  direct.url = "https://allowed.test/path";
  direct.method = "GET";
  const auto passthrough = chain.Run(Hook::kOnRequest, &direct);
  Check(passthrough == aquascope::interceptors::ChainResult::kContinue &&
            !direct.blocked_request,
        "DIRECT policy passes through");
}

void TestPluginModule() {
  const auto root = TempRoot("plugin-parse");
  auto surge = ParseJson(R"({"enabled":true,"list":[]})");
  auto plugins = ParseJson(R"({"enabled":true,"list":[{
    "id":"plg_0123456789abcdef0123456789abcdef",
    "name":"Demo",
    "description":"demo module",
    "module":"#!name=Demo Module\n#!desc=Example\n[Rule]\nDOMAIN-SUFFIX,module.test,REJECT\n[URL Rewrite]\n^https?://old\\.test/(.*) https://new.test/$1 302\n[Map Local]\n^https?://map\\.test/ data.json status=200\n[Header Rewrite]\n^https?://hdr\\.test/ http-request set-header X-Injected yes\n^https?://hdr\\.test/ http-response del-header Server\n[Script]\nhttp-request ^https?://script\\.test/ script-path=main.js, requires-body=false\nhttp-response ^https?://script\\.test/ script-path=resp.js\n[MITM]\nhostname = %APPEND% *.test, api.test, -skip.test, *.test\n[General]\nignored = true\n",
    "files": {
      "main.js": "console.log('request');",
      "resp.js": "console.log('response');"
    }
  }]})");
  SurgeTable table;
  std::string error;
  Check(SurgeTable::Load(surge, plugins, root, &table, &error),
        "plugin module loads");
  Check(table.plugins().size() == 1, "one plugin is registered");
  const auto& plugin = table.plugins()[0];
  Check(plugin.name == "Demo" && plugin.description == "demo module",
        "plugin metadata prefers the item fields");
  Check(plugin.rules.size() == 1, "plugin [Rule] section parses");
  Check(plugin.rewrites.size() == 1, "plugin [URL Rewrite] section parses");
  Check(plugin.maps.size() == 1 && plugin.maps[0].path == "data.json",
        "plugin [Map Local] section parses");
  Check(plugin.header_rewrites.size() == 2, "plugin [Header Rewrite] parses both phases");
  Check(plugin.scripts.size() == 2 && plugin.scripts[0].source == "console.log('request');" &&
            plugin.scripts[1].source == "console.log('response');",
        "plugin embedded files resolve script sources");
  Check(plugin.mitm_hostnames.size() == 4 &&
            plugin.mitm_hostnames[0] == "*.test" &&
            plugin.mitm_hostnames[2] == "-skip.test",
        "plugin [MITM] hostnames are recorded, %APPEND% stripped, exclusions kept");
  const auto module_mitm = table.MitmHostnames();
  Check(module_mitm.size() == 3 && module_mitm[0] == "*.test" &&
            module_mitm[1] == "api.test" && module_mitm[2] == "-skip.test",
        "MitmHostnames deduplicates across entries and keeps module order");
  Check(table.Find("https://module.test/", {}).rule != nullptr,
        "plugin [Rule] participates in first-match-wins evaluation");

  auto bad_plugins = ParseJson(R"({"enabled":true,"list":[{
    "id":"plg_0123456789abcdef0123456789abcdef",
    "name":"Bad",
    "module":"[Rule]\nNOT-A-RULE\n"
  }]})");
  SurgeTable ignored;
  Check(!SurgeTable::Load(surge, bad_plugins, root, &ignored, &error),
        "malformed plugin module fails validation");
}

void TestPluginRuntime() {
  const auto root = TempRoot("plugin-runtime");
  WriteFile(root + "/data.json", "{\"mapped\":true}");
  auto surge = ParseJson(R"({"enabled":true,"list":[]})");
  auto plugins = ParseJson(R"({"enabled":true,"list":[{
    "id":"plg_0123456789abcdef0123456789abcdef",
    "name":"Runtime",
    "module":"[URL Rewrite]\n^https?://old\\.test/(.*) https://new.test/$1 302\n[Map Local]\n^https?://map\\.test/ data.json status=200\n^https?://missing\\.test/ absent.json\n^https?://embedded\\.test/ embedded.json\n[Header Rewrite]\n^https?://hdr\\.test/ http-request set-header X-Injected yes\n^https?://hdr\\.test/ http-response del-header Server\n[Script]\nhttp-request ^https?://req\\.test/ script-path=req.js\nhttp-request ^https?://mock\\.test/ script-path=mock.js\nhttp-response ^https?://resp\\.test/ script-path=resp.js\nhttp-request ^https?://fetch\\.test/ script-path=fetch.js\nhttp-request ^https?://store\\.test/ script-path=store.js\nhttp-request ^https?://load\\.test/ script-path=load.js\nhttp-request ^https?://storenum\\.test/ script-path=store_num.js\nhttp-request ^https?://loadnum\\.test/ script-path=load_num.js\nhttp-request ^https?://refuse\\.test/ script-path=refuse.js\nhttp-request ^https?://needsbody\\.test/ script-path=body.js, requires-body=true\nhttp-response ^https?://needsbody\\.test/ script-path=respbody.js, requires-body=true\n",
    "files": {
      "req.js": "$done({headers: {'X-From-Script': 'yes'}, body: 'rewritten', url: 'https://req.test/changed'});",
      "mock.js": "$done({response: {status: 403, headers: {'Content-Type': 'text/plain'}, body: 'denied'}});",
      "resp.js": "$done({response: {status: 201, headers: {'Content-Type': 'text/plain'}, body: 'from-response-script'}});",
      "fetch.js": "$httpClient.get('https://api.test/value', function(err, resp, body) { $done({headers: {'X-Fetched': err ? 'err' : body}}); });",
      "store.js": "$persistentStore.write('stored-value', 'token'); $done({});",
      "load.js": "$done({headers: {'X-Stored': String($persistentStore.read('token'))}});",
      "store_num.js": "$persistentStore.write(42, 7); $done({});",
      "load_num.js": "$done({headers: {'X-Num-Key': String($persistentStore.read(7)), 'X-Num-Value': String($persistentStore.read('7')), 'X-Num-Type': typeof $persistentStore.read('7'), 'X-Missing': String($persistentStore.read('absent'))}});",
      "refuse.js": "$httpClient.get('http://plain.test/x', function(err, resp, body) { $done({headers: {'X-Refused': err ? String(err) : 'allowed'}}); });",
      "body.js": "$done({headers: {'X-Body-Script': 'ran'}});",
      "respbody.js": "$done({body: 'response-body-ran'});",
      "embedded.json": "{\"embedded\":true}"
    }
  }]})");
  SurgeTable table;
  std::string error;
  Check(SurgeTable::Load(surge, plugins, root, &table, &error),
        "runtime plugin loads");
  InterceptorChain chain;
  aquascope::script::RequestFetchHandler fetcher =
      [](const aquascope::script::FetchRequest& request,
         const aquascope::script::CancelCheck&, uint32_t, std::string* why) {
        if (request.url != "https://api.test/value") {
          *why = "unexpected_url";
          return aquascope::script::FetchResponse{};
        }
        aquascope::script::FetchResponse response;
        response.status_code = 200;
        response.body = "remote-ok";
        return response;
      };
  chain.Apply(
      {std::make_shared<SurgeInterceptor>(
          std::move(table), nullptr,
          aquascope::script::GuardedRuleRequestFetch(fetcher))},
      1);

  Exchange rewrite;
  rewrite.url = "https://old.test/path?x=1";
  rewrite.method = "GET";
  const auto rewrite_result = chain.Run(Hook::kExecute, &rewrite);
  Check(rewrite_result == aquascope::interceptors::ChainResult::kShortCircuit &&
            rewrite.status == 302 && rewrite.synthetic_response &&
            !rewrite.response_headers.empty() &&
            rewrite.response_headers[0].name == "Location" &&
            rewrite.response_headers[0].value == "https://new.test/path?x=1",
        "URL Rewrite produces a synthetic redirect with capture expansion");

  Exchange mapped;
  mapped.url = "https://map.test/anything";
  mapped.method = "GET";
  const auto map_result = chain.Run(Hook::kExecute, &mapped);
  Check(map_result == aquascope::interceptors::ChainResult::kShortCircuit &&
            mapped.status == 200 && mapped.response_body == "{\"mapped\":true}",
        "Map Local serves the configured file");
  bool json_type = false;
  for (const auto& header : mapped.response_headers) {
    if (header.name == "Content-Type" &&
        header.value.find("application/json") != std::string::npos) {
      json_type = true;
    }
  }
  Check(json_type, "Map Local sets Content-Type from the file extension");

  Exchange missing;
  missing.url = "https://missing.test/anything";
  missing.method = "GET";
  const auto missing_result = chain.Run(Hook::kExecute, &missing);
  Check(missing_result == aquascope::interceptors::ChainResult::kShortCircuit &&
            missing.status == 404 && missing.response_body == "map_local_file_missing" &&
            missing.response_reason == "Not Found",
        "Map Local reports a missing file as 404 Not Found");

  Exchange embedded;
  embedded.url = "https://embedded.test/anything";
  embedded.method = "GET";
  const auto embedded_result = chain.Run(Hook::kExecute, &embedded);
  Check(embedded_result == aquascope::interceptors::ChainResult::kShortCircuit &&
            embedded.status == 200 &&
            embedded.response_body == "{\"embedded\":true}",
        "Map Local serves a plugin-embedded file without writing it to disk");

  Exchange header_request;
  header_request.url = "https://hdr.test/x";
  header_request.method = "GET";
  header_request.response_headers.push_back({"Server", "upstream"});
  chain.Run(Hook::kOnRequest, &header_request);
  bool injected = false;
  for (const auto& header : header_request.request_headers) {
    if (header.name == "X-Injected" && header.value == "yes") injected = true;
  }
  Check(injected, "request Header Rewrite adds the configured header");
  chain.Run(Hook::kOnResponse, &header_request);
  bool server_removed = true;
  for (const auto& header : header_request.response_headers) {
    if (header.name == "Server") server_removed = false;
  }
  Check(server_removed, "response Header Rewrite removes the configured header");

  Exchange request_script;
  request_script.url = "https://req.test/x";
  request_script.method = "POST";
  request_script.request_body = "original";
  chain.Run(Hook::kOnRequest, &request_script);
  bool script_header = false;
  for (const auto& header : request_script.request_headers) {
    if (header.name == "X-From-Script" && header.value == "yes") script_header = true;
  }
  Check(script_header && request_script.request_body == "rewritten" &&
            request_script.url == "https://req.test/changed",
        "request script mutates headers, body and URL through $done");

  Exchange mock;
  mock.url = "https://mock.test/x";
  mock.method = "GET";
  chain.Run(Hook::kOnRequest, &mock);
  Check(mock.synthetic_response && mock.status == 403 &&
            mock.response_body == "denied" && mock.response_reason == "Forbidden",
        "request script can return a synthetic response with a real reason phrase");

  Exchange response_script;
  response_script.url = "https://resp.test/x";
  response_script.method = "GET";
  response_script.status = 200;
  response_script.response_body = "original";
  chain.Run(Hook::kOnResponse, &response_script);
  Check(response_script.status == 201 &&
            response_script.response_body == "from-response-script",
        "response script mutates status and body through $done");

  Exchange fetched;
  fetched.url = "https://fetch.test/x";
  fetched.method = "GET";
  chain.Run(Hook::kOnRequest, &fetched);
  bool fetched_header = false;
  for (const auto& header : fetched.request_headers) {
    if (header.name == "X-Fetched" && header.value == "remote-ok") {
      fetched_header = true;
    }
  }
  Check(fetched_header, "$httpClient.get reaches the request fetch handler");

  Exchange store;
  store.url = "https://store.test/x";
  store.method = "GET";
  chain.Run(Hook::kOnRequest, &store);
  Exchange load;
  load.url = "https://load.test/x";
  load.method = "GET";
  chain.Run(Hook::kOnRequest, &load);
  bool stored_header = false;
  for (const auto& header : load.request_headers) {
    if (header.name == "X-Stored" && header.value == "stored-value") {
      stored_header = true;
    }
  }
  Check(stored_header, "$persistentStore keeps values across plugin scripts");

  // `$httpClient` must obey the same outbound policy as `fetch`: a plain http
  // target is refused before the handler, so the callback sees the policy token
  // rather than the handler's own "unexpected_url" answer.
  Exchange refused;
  refused.url = "https://refuse.test/x";
  refused.method = "GET";
  chain.Run(Hook::kOnRequest, &refused);
  bool refused_header = false;
  for (const auto& header : refused.request_headers) {
    if (header.name == "X-Refused" &&
        header.value == "insecure_fetch_scheme") {
      refused_header = true;
    }
  }
  Check(refused_header, "$httpClient refuses plain http before the transport");

  // Keys and values are stringified, and an absent key reads as null.
  Exchange store_num;
  store_num.url = "https://storenum.test/x";
  store_num.method = "GET";
  chain.Run(Hook::kOnRequest, &store_num);
  Exchange load_num;
  load_num.url = "https://loadnum.test/x";
  load_num.method = "GET";
  chain.Run(Hook::kOnRequest, &load_num);
  std::string num_key;
  std::string num_value;
  std::string num_type;
  std::string num_missing;
  for (const auto& header : load_num.request_headers) {
    if (header.name == "X-Num-Key") num_key = header.value;
    if (header.name == "X-Num-Value") num_value = header.value;
    if (header.name == "X-Num-Type") num_type = header.value;
    if (header.name == "X-Missing") num_missing = header.value;
  }
  Check(num_key == "42", "$persistentStore stringifies numeric keys");
  Check(num_value == "42", "$persistentStore stringifies stored values");
  Check(num_type == "string", "$persistentStore only ever stores strings");
  Check(num_missing == "null", "$persistentStore returns null for absent keys");

  // A corrupt store file must read as null and self-heal on the next write
  // instead of failing the script.
  {
    std::ofstream corrupt(root + "/surge_store.json", std::ios::binary);
    corrupt << "{not json";
  }
  Exchange load_corrupt;
  load_corrupt.url = "https://load.test/x";
  load_corrupt.method = "GET";
  chain.Run(Hook::kOnRequest, &load_corrupt);
  bool corrupt_null = false;
  for (const auto& header : load_corrupt.request_headers) {
    if (header.name == "X-Stored" && header.value == "null") corrupt_null = true;
  }
  Check(corrupt_null, "corrupt $persistentStore file reads as null");
  Exchange rewrite_corrupt;
  rewrite_corrupt.url = "https://store.test/x";
  rewrite_corrupt.method = "GET";
  chain.Run(Hook::kOnRequest, &rewrite_corrupt);
  Exchange load_healed;
  load_healed.url = "https://load.test/x";
  load_healed.method = "GET";
  chain.Run(Hook::kOnRequest, &load_healed);
  bool healed = false;
  for (const auto& header : load_healed.request_headers) {
    if (header.name == "X-Stored" && header.value == "stored-value") healed = true;
  }
  Check(healed, "a write after corruption restores a usable store");

  // requires-body: the flag is an availability guard. A body-declaring request
  // whose bytes are missing must skip the script (and say so in the trace)
  // instead of running it against an empty body; a buffered body runs normally.
  auto has_header = [](const Exchange& exchange, const std::string& name,
                       const std::string& value) {
    for (const auto& header : exchange.request_headers) {
      if (header.name == name && header.value == value) return true;
    }
    return false;
  };
  auto traced = [](const Exchange& exchange, const std::string& needle) {
    for (const auto& entry : exchange.trace) {
      if (entry.find(needle) != std::string::npos) return true;
    }
    return false;
  };
  Exchange missing_body;
  missing_body.url = "https://needsbody.test/x";
  missing_body.method = "POST";
  missing_body.request_headers.push_back({"Content-Length", "5"});
  chain.Run(Hook::kOnRequest, &missing_body);
  Check(!has_header(missing_body, "X-Body-Script", "ran") &&
            traced(missing_body, "requires-body-skip"),
        "requires-body script is skipped when a declared body is unavailable");
  Exchange buffered_body;
  buffered_body.url = "https://needsbody.test/x";
  buffered_body.method = "POST";
  buffered_body.request_body = "hello";
  buffered_body.request_headers.push_back({"Content-Length", "5"});
  chain.Run(Hook::kOnRequest, &buffered_body);
  Check(has_header(buffered_body, "X-Body-Script", "ran"),
        "requires-body script runs when the buffered body is present");
  Exchange missing_response;
  missing_response.url = "https://needsbody.test/x";
  missing_response.status = 200;
  missing_response.response_headers.push_back({"Content-Length", "10"});
  missing_response.response_body.clear();
  chain.Run(Hook::kOnResponse, &missing_response);
  Check(missing_response.response_body.empty() &&
            traced(missing_response, "requires-body-skip"),
        "response requires-body script is skipped when the body is unavailable");
  Exchange buffered_response;
  buffered_response.url = "https://needsbody.test/x";
  buffered_response.status = 200;
  buffered_response.response_headers.push_back({"Content-Length", "10"});
  buffered_response.response_body = "0123456789";
  chain.Run(Hook::kOnResponse, &buffered_response);
  Check(buffered_response.response_body == "response-body-ran",
        "response requires-body script rewrites a buffered body");

  // Header phase: a `requires-body=false` request script runs as soon as the
  // head is parsed, sees no body, and must not run again once the body exists.
  Exchange head_phase;
  head_phase.url = "https://req.test/x";
  head_phase.method = "POST";
  head_phase.request_headers.push_back({"Content-Length", "9"});
  chain.Run(Hook::kOnRequestHead, &head_phase);
  Check(has_header(head_phase, "X-From-Script", "yes") &&
            head_phase.url == "https://req.test/changed",
        "header-phase script runs on headers and rewrites the URL");
  Check(head_phase.request_body == "rewritten" &&
            head_phase.request_body_replaced,
        "header-phase body is recorded as a replacement, not a live body");
  head_phase.request_head_intercepted = true;
  chain.Run(Hook::kOnRequest, &head_phase);
  int script_traces = 0;
  for (const auto& entry : head_phase.trace) {
    if (entry == "surge-plugin:script:Runtime") ++script_traces;
  }
  Check(script_traces == 1,
        "buffered phase does not re-run a header-only script");

  Exchange body_head;
  body_head.url = "https://needsbody.test/x";
  body_head.method = "POST";
  body_head.request_headers.push_back({"Content-Length", "5"});
  chain.Run(Hook::kOnRequestHead, &body_head);
  Check(!has_header(body_head, "X-Body-Script", "ran"),
        "requires-body script does not run in the header phase");
  body_head.request_head_intercepted = true;
  body_head.request_body = "hello";
  chain.Run(Hook::kOnRequest, &body_head);
  Check(has_header(body_head, "X-Body-Script", "ran"),
        "requires-body script runs once the buffered body exists");
}

void TestRuleIds() {
  using aquascope::storage::IsRuleId;
  using aquascope::storage::NewRuleId;
  using aquascope::storage::RuleIdPrefix;
  Check(RuleIdPrefix("surge") == "srg" && RuleIdPrefix("plugin") == "plg",
        "surge and plugin kinds own rule id prefixes");
  const std::string surge_id = NewRuleId("surge");
  const std::string plugin_id = NewRuleId("plugin");
  Check(IsRuleId("surge", surge_id) && IsRuleId("plugin", plugin_id) &&
            !IsRuleId("plugin", surge_id),
        "surge and plugin ids are validated per kind");
}

void TestMcpTools() {
  Check(aquascope::mcp::Tools().size() == 51, "MCP exposes 51 tools");
  for (const char* name : {"create_surge_rule", "update_surge_rule",
                           "remove_surge_rule", "create_plugin", "update_plugin",
                           "remove_plugin"}) {
    Check(aquascope::mcp::FindTool(name) != nullptr,
          "surge/plugin MCP tool is registered");
  }
  aquascope::mcp::RuleService service;
  aquascope::mcp::McpContext context;
  context.rules = &service;
  auto call = [&](const std::string& name, const std::string& args) {
    return aquascope::mcp::DispatchTool(name, args, context);
  };
  auto created = call("create_surge_rule",
                      R"({"name":"ads","type":"DOMAIN-SUFFIX","value":"ads.test","policy":"REJECT"})");
  Check(created.ok, "create_surge_rule succeeds");
  Check(created.result_json.find("\"applied\":true") != std::string::npos,
        "create reports applied:true when the category is enabled");
  // A fresh document in production starts disabled; a rule created there must
  // say so instead of looking live.
  Check(call("remove_surge_rule", R"({"enabled":false})").ok,
        "surge category can be switched off");
  auto disabled_create = call(
      "create_surge_rule",
      R"({"type":"DOMAIN","value":"off.test","policy":"REJECT"})");
  Check(disabled_create.ok &&
            disabled_create.result_json.find("\"applied\":false") !=
                std::string::npos &&
            disabled_create.result_json.find("\"categoryEnabled\":false") !=
                std::string::npos,
        "create reports applied:false for a disabled category");
  Check(call("remove_surge_rule", R"({"enabled":true})").ok,
        "surge category is switched back on");
  auto listed = call("list_rules", "{}");
  Check(listed.ok && listed.result_json.find("surgeRules") != std::string::npos &&
            listed.result_json.find("ads.test") != std::string::npos &&
            listed.result_json.find("srg_") != std::string::npos,
        "list_rules reports surge rules with stable ids");
  auto plugin = call("create_plugin",
                     R"({"name":"demo","module":"[Rule]\nDOMAIN-SUFFIX,demo.test,REJECT\n"})");
  Check(plugin.ok && plugin.result_json.find("plg_") != std::string::npos,
        "create_plugin succeeds with a plugin id");
  auto bad = call("create_surge_rule",
                  R"({"type":"DOMAIN","value":"x.test"})");
  Check(!bad.ok && bad.error == "invalid_argument",
        "create_surge_rule requires a policy");
  auto enabled = call("set_rules_enabled",
                      R"({"kind":"surge","enabled":false,"all":true})");
  Check(enabled.ok, "set_rules_enabled accepts the surge kind");
  auto updated = call("update_surge_rule",
                      R"({"id":")" + std::string(created.result_json.substr(
                          created.result_json.find("srg_"), 36)) +
                          R"(","policy":"DIRECT"})");
  Check(updated.ok, "update_surge_rule addresses a rule by stable id");
  auto removed = call("remove_plugin", R"({"id":")" + std::string(
                          plugin.result_json.substr(
                              plugin.result_json.find("plg_"), 36)) +
                          R"(","confirm":true})");
  Check(removed.ok, "remove_plugin accepts a stable id");
}

// A3 evidence at the engine boundary: RuleEngine::Apply loads and validates
// every table before it swaps the interceptor chain (rule_engine.cpp:335), so a
// snapshot that fails validation cannot change what the chain matches. The test
// keeps the last accepted snapshot live, submits a bad one, and checks both the
// recorded version and the still-active rule.
void TestRejectedSnapshotKeepsChain() {
  aquascope::json::Value docs = [] {
    auto out = aquascope::json::Value::Object();
    for (const char* kind :
         {"hosts", "map", "rewrite", "breakpoint", "script", "block",
          "environment", "network_condition", "crypto", "surge", "plugin"}) {
      auto doc = aquascope::json::Value::Object();
      doc.Set("enabled", aquascope::json::Value::Bool(true));
      doc.Set("list", aquascope::json::Value::Array());
      out.Set(kind, doc);
    }
    return out;
  }();
  auto set_surge = [&docs](const char* rows) {
    docs.Set("surge", ParseJson(rows));
  };
  const auto root = TempRoot("snapshot-atomic");
  InterceptorChain chain;
  aquascope::runtime::RuleEngine engine(root, &chain);
  std::string error;
  set_surge(
      R"({"enabled":true,"list":[{"type":"DOMAIN-SUFFIX","value":"keep.test","policy":"REJECT"}]})");
  Check(engine.Apply(docs, 2, &error), "the first snapshot applies");
  Exchange first;
  first.url = "https://keep.test/path";
  first.method = "GET";
  Check(chain.Run(Hook::kOnRequest, &first) ==
                aquascope::interceptors::ChainResult::kShortCircuit &&
            first.blocked_request && first.applied_version == 2,
        "the accepted snapshot blocks its host at version 2");
  set_surge(
      R"({"enabled":true,"list":[{"type":"NOPE","value":"keep.test","policy":"REJECT"}]})");
  error.clear();
  Check(!engine.Apply(docs, 3, &error) && !error.empty(),
        "a snapshot with an unknown rule type is rejected before it is applied");
  Exchange after_reject;
  after_reject.url = "https://keep.test/path";
  after_reject.method = "GET";
  Check(chain.Run(Hook::kOnRequest, &after_reject) ==
                aquascope::interceptors::ChainResult::kShortCircuit &&
            after_reject.blocked_request,
        "the rejected snapshot leaves the previous rule matching");
  Check(after_reject.applied_version == 2,
        "the rejected snapshot does not advance the chain version");
  set_surge(
      R"({"enabled":true,"list":[{"type":"DOMAIN","value":"new.test","policy":"REJECT"}]})");
  Check(engine.Apply(docs, 3, &error), "a later valid snapshot still applies");
  Exchange next;
  next.url = "https://new.test/path";
  next.method = "GET";
  Check(chain.Run(Hook::kOnRequest, &next) ==
                aquascope::interceptors::ChainResult::kShortCircuit &&
            next.applied_version == 3,
        "the recovery snapshot replaces the rule set at version 3");
}

}  // namespace

int main() {
  TestRuleParsing();
  TestRuleMatching();
  TestInterceptorReject();
  TestPluginModule();
  TestPluginRuntime();
  TestRuleIds();
  TestMcpTools();
  TestRejectedSnapshotKeepsChain();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d surge test(s) failed\n", g_failures);
    return 1;
  }
  std::printf("surge tests passed\n");
  return 0;
}
