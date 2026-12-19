#include <chrono>
#include <cstdlib>
#include <fstream>
#ifdef _WIN32
#include <process.h>
#else
#include <sys/wait.h>
#include <unistd.h>
#endif
#include <filesystem>
#include <future>
#include <iostream>
#include <thread>

#include "net/stream.h"
#include "runtime/json_helpers.h"
#include "runtime/native_backend.h"
#include "runtime/rule_fetch.h"
#include "storage/atomic_file.h"

using namespace aquascope;
using json::Value;
using runtime::Number;
using runtime::Parse;
using runtime::Text;
namespace {
int failures = 0;
void Check(bool condition, const char* name) {
  if (!condition) {
    ++failures;
    std::cerr << "FAIL: " << name << '\n';
  }
}
std::string Editor(runtime::NativeBackend& app, const std::string& feature,
                   const std::string& action,
                   const Value& fields = Value::Object(),
                   const std::string& token = "") {
  auto q = Value::Object();
  q.Set("feature", Value::String(feature));
  q.Set("action", Value::String(action));
  q.Set("token", Value::String(token));
  auto rows = Value::Array();
  for (const auto& pair : fields.object) {
    auto field = Value::Object();
    field.Set("id", Value::String(pair.first));
    field.Set("value", pair.second);
    rows.Push(field);
  }
  q.Set("fields", rows);
  return app.Editor(json::Serialize(q));
}
std::string Get(uint16_t port, const std::string& url,
                const std::string& body = "") {
  std::string error;
  auto client = net::Stream::Connect("127.0.0.1", port, &error);
  if (!client) return "connect:" + error;
  std::string request = (body.empty() ? "GET " : "POST ") + url +
                        " HTTP/1.1\r\nHost: native.test\r\nConnection: "
                        "close\r\nContent-Length: " +
                        std::to_string(body.size()) + "\r\n\r\n" + body;
  if (!client->Write(request)) return "write_failed";
  std::string head;
  if (!client->Head(&head)) return "no_response";
  http1::ResponseHead parsed;
  std::size_t used;
  http1::ParseResponseHead(head, &used, &parsed, &error);
  auto lengths = http1::HeaderValues(parsed.headers, "Content-Length");
  std::string payload;
  if (!lengths.empty())
    client->Exact(static_cast<std::size_t>(std::stoull(lengths.front())),
                  &payload);
  return std::to_string(parsed.status) + ":" + payload;
}
std::string Rpc(uint16_t port, const std::string& body,
                const std::string& token) {
  std::string error;
  auto client = net::Stream::Connect("127.0.0.1", port, &error);
  if (!client) return "";
  std::string request =
      "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: " +
      std::to_string(body.size()) + "\r\n";
  if (!token.empty()) request += "Authorization: Bearer " + token + "\r\n";
  request += "\r\n" + body;
  client->Write(request);
  std::string head;
  if (!client->Head(&head)) return "";
  http1::ResponseHead parsed;
  std::size_t used;
  http1::ParseResponseHead(head, &used, &parsed, &error);
  auto length = http1::HeaderValues(parsed.headers, "Content-Length");
  std::string payload;
  if (!length.empty()) client->Exact(std::stoull(length.front()), &payload);
  return std::to_string(parsed.status) + ":" + payload;
}
std::string Field(const Value& state, const std::string& key) {
  const auto* rows = state.Find("fields");
  if (rows)
    for (const auto& row : rows->array)
      if (Text(row, "id") == key) return Text(row, "value");
  return "";
}
void TestPlatformListenerLifecycle(int* failures) {
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope-listener-life-" + std::to_string(runtime::NowMs())))
          .string();
  std::filesystem::create_directories(root + "/.aquascope");
  runtime::NativeBackend app(root);
  Check(app.Handle("bindPlatform", "true").ok,
        "listener lifecycle binds platform");

  std::mutex mutex;
  std::condition_variable cv;
  bool entered = false;
  bool release = false;
  app.SetPlatformCommandListener([&](uint64_t, bool) {
    std::unique_lock<std::mutex> lock(mutex);
    entered = true;
    cv.notify_all();
    cv.wait(lock, [&] { return release; });
  });
  std::string command_error;
  bool command_completed = true;
  std::thread command([&] {
    command_completed =
        app.platform_capture_for_test(true, &command_error, 1);
  });
  {
    std::unique_lock<std::mutex> lock(mutex);
    cv.wait_for(lock, std::chrono::seconds(5), [&] { return entered; });
    Check(entered, "old listener entered controlled callback");
  }
  app.SetPlatformCommandListener([](uint64_t, bool) {});
  app.SetPlatformCommandListener(nullptr);
  auto stopping = std::async(std::launch::async, [&app] { app.Stop(); });
  Check(stopping.wait_for(std::chrono::milliseconds(100)) ==
            std::future_status::timeout,
        "Stop waits for another thread's active push submission");
  {
    std::lock_guard<std::mutex> lock(mutex);
    release = true;
  }
  cv.notify_all();
  Check(stopping.wait_for(std::chrono::seconds(5)) ==
            std::future_status::ready,
        "Stop finishes after old push submission returns");
  command.join();
  Check(!command_completed && command_error == "runtime_closed",
        "Stop releases the waiting platform command as runtime_closed");

  std::error_code code;
  std::filesystem::remove_all(root, code);

  const std::string reentrant_root = root + "-reentrant";
  std::filesystem::create_directories(reentrant_root + "/.aquascope");
  runtime::NativeBackend reentrant_app(reentrant_root);
  Check(reentrant_app.Handle("bindPlatform", "true").ok,
        "reentrant listener lifecycle binds platform");
  bool reentered = false;
  reentrant_app.SetPlatformCommandListener([&](uint64_t, bool) {
    reentrant_app.Stop();
    reentered = true;
  });
  std::string reentrant_error;
  Check(reentrant_app.platform_capture_for_test(false, &reentrant_error, 1) == false,
        "reentrant Stop closes the pending platform command");
  Check(reentered, "listener may call Stop from its own dispatch thread");
  reentrant_app.SetPlatformCommandListener(nullptr);
  std::filesystem::remove_all(reentrant_root, code);
  *failures += reentered ? 0 : 1;
}

bool IsHex32(const std::string& value) {
  if (value.size() != 32) return false;
  for (const char ch : value)
    if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) return false;
  return true;
}

bool IsStableId(const std::string& prefix, const std::string& value) {
  return value.rfind(prefix + "_", 0) == 0 &&
         IsHex32(value.substr(prefix.size() + 1));
}

// The startup backfill is the only writer that adds identity to persisted
// rules; it must run once per upgrade, commit atomically, and never rewrite
// rules that already carry usable ids.
void TestRuleIdBackfill() {
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope-rule-id-" + std::to_string(runtime::NowMs()))).string();
  std::filesystem::create_directories(root + "/.aquascope");
  const std::string kept = "blk_0123456789abcdef0123456789abcdef";
  storage::AtomicWriteFile(
      root + "/request_block.json",
      R"({"enabled":false,"list":[{"url":"https://one.invalid/*","type":"blockRequest","enabled":true,"id":")" +
          kept +
          R"("},{"url":"https://two.invalid/*","type":"blockRequest","enabled":true,"id":")" +
          kept + R"("}]})",
      false);
  storage::AtomicWriteFile(
      root + "/request_breakpoint.json",
      R"({"enabled":false,"list":[{"url":"https://bp.invalid/*","interceptRequest":true,"interceptResponse":true,"enabled":true,"id":"bkp_not-a-stable-id"}]})",
      false);
  uint64_t migrated_version = 0;
  std::string block_id;
  std::string duplicate_id;
  std::string breakpoint_id;
  {
    runtime::NativeBackend app(root);
    migrated_version = app.applied_version();
    Check(migrated_version == 2,
          "startup backfill commits the ids and bumps the revision exactly once");
    std::string text;
    storage::ReadFileBytes(root + "/request_block.json", &text);
    auto blocks = Parse(text);
    const auto* list = blocks.Find("list");
    Check(list != nullptr && list->array.size() == 2,
          "backfill keeps every block item");
    if (list != nullptr && list->array.size() == 2) {
      block_id = Text(list->array[0], "id");
      duplicate_id = Text(list->array[1], "id");
      Check(block_id == kept && Text(list->array[0], "url") ==
                                    "https://one.invalid/*",
            "a usable persisted id survives the backfill untouched");
      Check(!duplicate_id.empty() && duplicate_id != block_id &&
                IsStableId("blk", duplicate_id),
            "a duplicated id is regenerated for the later item");
    }
    storage::ReadFileBytes(root + "/request_breakpoint.json", &text);
    auto breakpoints = Parse(text);
    const auto* breakpoint_list = breakpoints.Find("list");
    if (breakpoint_list != nullptr && breakpoint_list->array.size() == 1) {
      breakpoint_id = Text(breakpoint_list->array[0], "id");
      Check(IsStableId("bkp", breakpoint_id),
            "a malformed id is replaced with a kind-prefixed identifier");
    }
    auto listed = Parse(app.CallMcp("list_rules", "{}").result_json);
    const auto* exposed = listed.Find("blocks")->Find("rules");
    Check(exposed != nullptr && exposed->array.size() == 2 &&
              Text(exposed->array[0], "id") == block_id &&
              Text(exposed->array[1], "id") == duplicate_id,
          "list_rules exposes the persisted ids next to the indexes");
  }
  {
    runtime::NativeBackend reopened(root);
    Check(reopened.applied_version() == migrated_version,
          "a second startup with stable ids neither rewrites nor bumps");
    std::string text;
    storage::ReadFileBytes(root + "/request_block.json", &text);
    auto blocks = Parse(text);
    Check(Text(blocks.Find("list")->array[1], "id") == duplicate_id,
          "regenerated ids are stable across restarts");
  }
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

// A3 evidence: a rejected import must not disturb the active snapshot or the
// files on disk. The production path validates the submitted documents before
// it prepares the write transaction (native_backend.cpp:1020), so a bad
// document cannot half-apply: the engine keeps the last accepted revision and
// the persisted rule files keep their bytes.
void TestRejectedImportKeepsState() {
  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope-import-atomic-" + std::to_string(runtime::NowMs()))).string();
  std::filesystem::create_directories(root + "/.aquascope");
  {
    runtime::NativeBackend app(root);
    const std::vector<std::string> kinds = {
        "hosts",   "map",       "rewrite",   "breakpoint", "script",
        "block",   "environment", "network_condition", "crypto", "surge",
        "plugin"};
    auto documents = [&](const char* surge_type) {
      auto docs = Value::Object();
      for (const auto& kind : kinds) {
        auto doc = Value::Object();
        doc.Set("enabled", Value::Bool(true));
        auto list = Value::Array();
        if (kind == "surge") {
          auto rule = Value::Object();
          rule.Set("type", Value::String(surge_type));
          rule.Set("value", Value::String("keep.test"));
          rule.Set("policy", Value::String("REJECT"));
          list.Push(rule);
        }
        doc.Set("list", list);
        docs.Set(kind, doc);
      }
      return docs;
    };
    std::string error;
    Check(app.CommitDocuments(documents("DOMAIN-SUFFIX"), &error),
          "essential: a valid import is accepted");
    Check(app.applied_version() == 2,
          "essential: an accepted import advances the revision");
    const std::string path = root + "/request_surge.json";
    std::string before;
    Check(storage::ReadFileBytes(path, &before) && !before.empty(),
          "essential: an accepted import persists the rule document");
    const uint64_t revision = app.applied_version();
    error.clear();
    Check(!app.CommitDocuments(documents("NOPE"), &error) && !error.empty(),
          "essential: an invalid import is rejected with an error");
    Check(app.applied_version() == revision,
          "essential: a rejected import leaves the revision unchanged");
    std::string after;
    Check(storage::ReadFileBytes(path, &after) && after == before,
          "essential: a rejected import leaves the persisted bytes unchanged");
    bool rejected_transaction = false;
    std::error_code code;
    const std::string journal_root = root + "/.native-transactions";
    if (std::filesystem::exists(journal_root, code)) {
      for (const auto& entry :
           std::filesystem::directory_iterator(journal_root, code)) {
        const std::string name = entry.path().filename().string();
        if (name.find("-" + std::to_string(revision + 1)) != std::string::npos)
          rejected_transaction = true;
      }
    }
    Check(!rejected_transaction,
          "essential: a rejected import prepares no transaction on disk");
    std::string recovery_error;
    Check(app.CommitDocuments(documents("DOMAIN"), &recovery_error),
          "essential: a later valid import still applies after a rejection");
  }
  std::error_code code;
  std::filesystem::remove_all(root, code);
}
// Module `[MITM]` host names are derived, per-host opt-ins for TLS decryption:
// they extend the persisted whitelist but never bypass the blacklist, and they
// are reported (not persisted) by get_ssl_proxying_list.
void TestModuleMitmPolicy() {
  auto config = Parse(R"({"whitelist":{"enabled":true,"list":["*.ok.test"]},
      "blacklist":{"enabled":true,"list":["blocked.ok.test"]}})");
  const std::vector<std::string> module = {"*.module.test",
                                           "-skip.module.test",
                                           "api.module.test"};
  Check(runtime::DecryptHostAllowed(config, module, "a.ok.test"),
        "whitelisted host is decrypted");
  Check(!runtime::DecryptHostAllowed(config, module, "blocked.ok.test"),
        "blacklisted host is never decrypted");
  Check(runtime::DecryptHostAllowed(config, module, "x.module.test"),
        "module [MITM] host is decrypted despite the whitelist");
  Check(!runtime::DecryptHostAllowed(config, module, "skip.module.test"),
        "module exclusion removes the module opt-in");
  Check(!runtime::DecryptHostAllowed(config, module, "other.test"),
        "unknown host stays excluded by the whitelist");
  auto open = Parse(R"({"whitelist":{"enabled":false,"list":[]}})");
  Check(runtime::DecryptHostAllowed(open, {}, "any.test"),
        "a disabled whitelist keeps decrypting every host");

  const std::string root =
      (std::filesystem::temp_directory_path() /
       ("aquascope-surge-mitm-" + std::to_string(runtime::NowMs()))).string();
  std::filesystem::create_directories(root + "/.aquascope");
  storage::AtomicWriteFile(
      root + "/request_plugin.json",
      R"({"enabled":true,"list":[{"id":"plg_0123456789abcdef0123456789abcdef","name":"Mitm","module":"[MITM]\nhostname = %APPEND% *.module.test, api.module.test, -skip.module.test\n[General]\nignored = yes\n"}]})",
      false);
  {
    runtime::NativeBackend app(root);
    auto result = app.CallMcp("get_ssl_proxying_list", "{}");
    auto listed = Parse(result.result_json);
    const auto* hosts = listed.Find("moduleMitmHostnames");
    Check(hosts != nullptr && hosts->array.size() == 3 &&
              hosts->array[0].AsString("") == "*.module.test" &&
              hosts->array[2].AsString("") == "-skip.module.test" &&
              Number(listed, "moduleMitmCount") == 3,
          "get_ssl_proxying_list reports the derived module MITM hostnames");
    std::string text;
    storage::ReadFileBytes(root + "/.aquascope/config.cnf", &text);
    Check(text.find("module.test") == std::string::npos,
          "module MITM hosts are never written into config.cnf");
  }
  std::error_code code;
  std::filesystem::remove_all(root, code);
}

// Rule-script fetch is assembled by runtime::MakeGuardedRuleFetch /
// runtime::MakeGuardedRuleRequestFetch -- the exact handlers NativeBackend
// installs -- so these checks cover production wiring, not a copy of it. The
// guard layer refuses non-https and credential-bearing URLs before the
// transport is reached; the transport classifies the numeric address before it
// opens a socket, which is why a refused target yields the stable
// `blocked_address` token instead of a connection error.
void TestRuleFetchOutboundPolicy() {
  const auto fetch = runtime::MakeGuardedRuleFetch("", "");
  const auto request_fetch = runtime::MakeGuardedRuleRequestFetch("", "");
  Check(fetch != nullptr && request_fetch != nullptr,
        "essential: the rule-script fetch handlers are installed");
  const std::vector<std::string> refused_targets = {
      "https://127.0.0.1:9/",
      "https://[::1]/",
      "https://10.0.0.1/",
      "https://169.254.169.254/latest/meta-data/",
      "https://[::ffff:127.0.0.1]/",
      "https://[fe80::1]/",
  };
  for (const auto& url : refused_targets) {
    std::string error;
    const auto response = fetch(url, {}, 1500, &error);
    Check(error == "blocked_address" && response.status_code == 0 &&
              response.body.empty(),
          "essential: $httpClient refuses a private or metadata target");
    script::FetchRequest request;
    request.url = url;
    request.method = "POST";
    request.body = "probe";
    std::string request_error;
    const auto request_response =
        request_fetch(request, {}, 1500, &request_error);
    Check(request_error == "blocked_address" &&
              request_response.status_code == 0 &&
              request_response.body.empty(),
          "essential: request-mode fetch refuses the same target");
  }
  std::string scheme_error;
  fetch("http://127.0.0.1:9/", {}, 1500, &scheme_error);
  Check(scheme_error == "insecure_fetch_scheme",
        "essential: the guard refuses a plain-http target before transport");
  std::string credential_error;
  fetch("https://user:secret@127.0.0.1:9/", {}, 1500, &credential_error);
  Check(credential_error == "invalid_fetch_url",
        "essential: the guard refuses a credential-bearing target");
  std::string empty_error;
  fetch("", {}, 1500, &empty_error);
  Check(empty_error == "insufficient_fetch_target",
        "essential: the guard refuses an empty target");
  Check(tools::ClassifyOutboundAddress("::1", tools::OutboundScope::kLocalNetwork)
            .empty() &&
            tools::ClassifyOutboundAddress(
                "169.254.169.254", tools::OutboundScope::kLocalNetwork) ==
                "metadata_address",
        "essential: the local-network scope still refuses metadata endpoints");
}

}  // namespace
int main(int argc, char** argv) {
  if (argc >= 2 && std::string(argv[1]) == "--snapshot-bench") {
    const std::string root = (std::filesystem::temp_directory_path() /
        ("aquascope-snapshot-bench-" + std::to_string(runtime::NowMs()))).string();
    std::filesystem::create_directories(root + "/.aquascope");
    runtime::NativeBackend app(root);
    for (uint64_t id = 1; id <= 200; ++id) {
      query::RecordSummary row;
      row.record_id = id;
      row.method = id % 2 ? "GET" : "POST";
      row.url = "https://example.test/api/items/" + std::to_string(id) + "?kind=test";
      row.protocol = "HTTP/1.1";
      row.reason = "OK";
      row.status = 200;
      row.started_ms = 1765500000000LL + id;
      row.request_bytes = 128;
      row.response_bytes = 4096;
      if (app.index().Add(row) != query::QueryStatus::kOk) return 2;
    }
    const std::string baseline = app.Handle("getSnapshot", "").output;
    if (argc >= 3) {
      std::ofstream out(argv[2], std::ios::binary | std::ios::trunc);
      out << baseline;
    }
    for (int round = 0; round < 5; ++round) {
      const auto begin = std::chrono::steady_clock::now();
      std::size_t bytes = 0;
      for (int n = 0; n < 100; ++n) {
        auto result = app.Handle("getSnapshot", "");
        if (!result.ok || result.output != baseline) {
          std::cerr << "snapshot mismatch at " << n << '\n';
          return 3;
        }
        bytes += result.output.size();
      }
      const auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(
          std::chrono::steady_clock::now() - begin).count();
      std::cout << "SNAPSHOT_BENCH round=" << round << " iterations=100 total_us="
                << elapsed << " average_us=" << (elapsed / 100.0)
                << " bytes_per_snapshot=" << (bytes / 100) << '\n';
    }
    return 0;
  }
  if (argc == 3 && std::string(argv[1]) == "--crash-root") {
    runtime::NativeBackend owner(argv[2]);
    std::_Exit(0);
  }
  Check(runtime::IsoFromMs(0) == "1970-01-01T00:00:00.000Z" &&
            runtime::IsoFromMs(1700000000123LL) == "2023-11-14T22:13:20.123Z",
        "shared millisecond timestamps use the UI ISO format");
  auto root = (std::filesystem::temp_directory_path() /
               ("aquascope-production-" + std::to_string(runtime::NowMs())))
                  .string();
  std::filesystem::create_directories(root + "/.aquascope");
  storage::AtomicWriteFile(
      root + "/.aquascope/config.cnf",
      "{\"port\":0,\"enableSsl\":true,\"enabledHttp2\":true}", false);
  // Legacy managers create zero-byte files before the first save.
  for (const auto* name : {"hosts.json", "request_map.json", "script.json",
                           "client_certificates.json", "report_servers.json"})
    storage::AtomicWriteFile(root + "/" + name, "", false);
  uint64_t revision_to_survive_restart = 0;
  try {
    {
      runtime::NativeBackend app(root);
      Check(app.applied_version() == 1,
            "startup without rule items performs no identity backfill write");
      auto prefs = Value::Object();
      prefs.Set("document", Value::String(R"({"theme":"dark","locale":"zh-CN","accent":"#FF556677","nativeUiFuture":{"keep":true}})"));
      Editor(app, "preferences", "save", prefs);
      auto presentation = Parse(app.Handle("getSnapshot", "").output);
      Check(presentation.Find("presentation") &&
                Text(*presentation.Find("presentation"), "theme") == "dark" &&
                Text(*presentation.Find("presentation"), "accent") == "#FF556677",
            "persisted native preferences reach the production UI snapshot");
      {
        const std::string first = app.Handle("getSnapshot", "").output;
        const auto initial = app.snapshot_counters_for_test();
        Check(app.Handle("getSnapshot", "").output == first,
              "idle snapshot cache preserves exact JSON");
        auto idle = app.snapshot_counters_for_test();
        Check(idle.cache_hits == initial.cache_hits + 1 &&
                  idle.rebuilds == initial.rebuilds,
              "idle snapshot is served without rebuilding");
        Check(app.Handle("setConfig", "{\"id\":\"clearConfirm\",\"enabled\":false}").ok,
              "snapshot preference mutation succeeds");
        const std::string confirmation_off = app.Handle("getSnapshot", "").output;
        Check(confirmation_off != first &&
                  runtime::Boolean(Parse(confirmation_off), "confirmClear") == false,
              "preference mutation invalidates snapshot cache");
        interceptors::PauseEntry pause;
        pause.key.request_id = 8172;
        pause.key.pause_id = 1;
        Check(app.rules().pauses().Pause(pause) ==
                  interceptors::PauseStatus::kOk,
              "snapshot pause fixture queued");
        const std::string paused = app.Handle("getSnapshot", "").output;
        Check(Number(*Parse(paused).Find("presentation"), "pausedCount") == 1,
              "pause count changes snapshot without an index revision");
        app.rules().pauses().Release(pause.key);
        Check(app.Handle("getSnapshot", "").output == confirmation_off,
              "pause release restores exact cached value");

        Check(app.Handle("bindPlatform", "true").ok,
              "snapshot platform binding succeeds");
        std::thread command_thread([&app] {
          std::string error;
          app.platform_capture_for_test(false, &error);
        });
        std::string commanded;
        for (int n = 0; n < 100; ++n) {
          commanded = app.Handle("getSnapshot", "").output;
          if (commanded.find("platformCommand") != std::string::npos) break;
          std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        auto command = Parse(commanded).Find("platformCommand");
        Check(command != nullptr && !runtime::Boolean(*command, "enabled", true),
              "platform command id changes snapshot cache key");
        const int64_t command_id = command == nullptr ? 0 : Number(*command, "id");
        app.Handle("platformState", "{\"id\":" + std::to_string(command_id) +
                                     ",\"running\":false,\"error\":\"\"}");
        command_thread.join();
        const std::string receipted = app.Handle("getSnapshot", "").output;
        Check(receipted.find("platformCommand") == std::string::npos,
              "platform receipt removes command from cached snapshot");

        query::RecordSummary row;
        row.record_id = 8173;
        row.method = "GET";
        row.url = "https://snapshot.invalid/before";
        row.status = 200;
        Check(app.index().Add(row) == query::QueryStatus::kOk,
              "snapshot row fixture added");
        const std::string added = app.Handle("getSnapshot", "").output;
        Check(added != receipted && added.find("snapshot.invalid") != std::string::npos,
              "row addition invalidates snapshot cache");
        Check(app.index().UpdateIdentity(row.record_id, "POST",
                  "https://snapshot.invalid/after", "HTTP/2") == query::QueryStatus::kOk,
              "snapshot row updated");
        const std::string changed = app.Handle("getSnapshot", "").output;
        Check(changed != added && changed.find("/after") != std::string::npos &&
                  changed.find("HTTP/2") != std::string::npos,
              "row identity update invalidates snapshot cache");
        app.index().Clear();
        const std::string cleared = app.Handle("getSnapshot", "").output;
        Check(cleared != changed && Parse(cleared).Find("items")->array.empty(),
              "clear invalidates snapshot cache");

        // Push delivery is an optimization over the same pending command that
        // the snapshot poll exposes. A throwing listener must not block it.
        std::mutex pushed_mutex;
        std::condition_variable pushed_cv;
        std::vector<std::pair<uint64_t, bool>> pushed;
        app.SetPlatformCommandListener([&](uint64_t id, bool enabled) {
          std::lock_guard<std::mutex> lock(pushed_mutex);
          pushed.push_back({id, enabled});
          pushed_cv.notify_all();
        });
        std::thread pushed_thread([&app] {
          std::string error;
          Check(app.platform_capture_for_test(true, &error),
                "pushed platform command completes after receipt");
        });
        uint64_t pushed_id = 0;
        {
          std::unique_lock<std::mutex> lock(pushed_mutex);
          pushed_cv.wait_for(lock, std::chrono::seconds(5),
                             [&] { return !pushed.empty(); });
          Check(pushed.size() == 1 && pushed[0].second,
                "platform command listener receives id and target state");
          if (!pushed.empty()) pushed_id = pushed[0].first;
        }
        app.Handle("platformState", "{\"id\":" + std::to_string(pushed_id) +
                                     ",\"running\":true,\"error\":\"\"}");
        pushed_thread.join();
        app.SetPlatformCommandListener([](uint64_t, bool) {
          throw std::runtime_error("listener failure must be swallowed");
        });
        std::string listener_error;
        std::thread throwing_thread([&app, &listener_error] {
          Check(app.platform_capture_for_test(false, &listener_error, 2),
                "throwing listener does not fail the command by itself");
        });
        uint64_t second_id = 0;
        for (int n = 0; n < 200; ++n) {
          auto pending = Parse(app.Handle("getSnapshot", "").output)
                             .Find("platformCommand");
          second_id = pending == nullptr ? 0 : Number(*pending, "id");
          if (second_id != 0) break;
          std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        Check(second_id != 0, "second platform command becomes pending");
        app.Handle("platformState", "{\"id\":" + std::to_string(second_id) +
                                     ",\"running\":false,\"error\":\"\"}");
        throwing_thread.join();
        app.SetPlatformCommandListener(nullptr);

        // A missing receipt is "state unconfirmed", not proof of failure. The
        // request stays pending so a late platform receipt is still accepted.
        std::string timeout_error;
        Check(app.platform_capture_for_test(true, &timeout_error, 1) == false &&
                  timeout_error == "platform_state_unconfirmed",
              "platform receipt timeout reports unconfirmed state");
        auto late_pending = Parse(app.Handle("getSnapshot", "").output)
                                .Find("platformCommand");
        const uint64_t late_id =
            late_pending == nullptr ? 0 : Number(*late_pending, "id");
        Check(late_id != 0, "timed-out command remains pending for a late receipt");
        app.Handle("platformState", "{\"id\":" + std::to_string(late_id) +
                                     ",\"running\":true,\"error\":\"\"}");
        std::string after_late;
        std::thread late_thread([&app, &after_late] {
          Check(app.platform_capture_for_test(false, &after_late, 2),
                "command after a late receipt is accepted");
        });
        uint64_t last_id = 0;
        for (int n = 0; n < 200; ++n) {
          auto pending = Parse(app.Handle("getSnapshot", "").output)
                                .Find("platformCommand");
          last_id = pending == nullptr ? 0 : Number(*pending, "id");
          if (last_id > late_id) break;
          std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        Check(last_id > late_id, "follow-up command becomes pending");
        app.Handle("platformState", "{\"id\":" + std::to_string(last_id) +
                                     ",\"running\":false,\"error\":\"\"}");
        late_thread.join();
      }
      bool conflict = false;
      try {
        runtime::NativeBackend second(root);
      } catch (const std::exception&) {
        conflict = true;
      }
      Check(conflict,
            "live production writer cannot be stolen by another owner");
      Check(app.SetCapture(true), "production listener starts");
      auto route = Parse(
          app.Editor(R"({"feature":"features","action":"edit","item":"mcp"})"));
      Check(Text(route, "route") == "mcp",
            "native feature catalog routes the actual UI selection into MCP "
            "editor");
      auto config = Parse(app.Config());
      Check(Number(config, "version") == 1 &&
                config.Find("rules")->array.size() == 6,
            "configuration is a native UI DTO");
      Check(app.Handle("setConfig", "{\"id\":\"map\",\"enabled\":true}").ok,
            "map enabled through UI port");
      auto mapped =
          app.CallMcp("create_map_local",
                      "{\"url\":\"http://no-network.invalid/"
                      "*\",\"status_code\":201,\"body\":\"native-map\"}");
      Check(mapped.ok, "MCP updates the production rule store");
      const auto valid_version = app.applied_version();
      const auto invalid_update = app.CallMcp(
          "update_map_local",
          R"({"index":0,"status_code":"202","body":"must-not-commit"})");
      Check(!invalid_update.ok &&
                invalid_update.error == "invalid_argument" &&
                app.applied_version() == valid_version,
            "invalid MCP rule update cannot reach production persistence");
      Check(app.CallMcp("remove_map_rule", "{\"index\":").error ==
                "invalid_arguments",
            "malformed MCP rule removal is rejected before confirmation/defaults");
      Check(
          Get(app.port(), "http://no-network.invalid/path") == "201:native-map",
          "UI/MCP rule changes alter real traffic without upstream DNS");
      query::QueryPage page;
      app.index().Query(0, 200, &page);
      Check(!page.items.empty() && page.items.back().status == 201,
            "real traffic reaches shared capture index");

      const auto first_block = app.CallMcp("create_block",
          R"({"url":"https://revision-one.invalid/*"})");
      const auto second_block = app.CallMcp("create_block",
          R"({"url":"https://revision-two.invalid/*"})");
      Check(first_block.ok && second_block.ok,
            "production revision movement fixtures created");
      const uint64_t revision_before_move = app.applied_version();
      auto listed_rules = app.CallMcp("list_rules", "{}");
      auto listed_document = Parse(listed_rules.result_json);
      const auto* revision_value = listed_document.Find("revision");
      Check(listed_rules.ok && revision_value != nullptr &&
                revision_value->AsInt(-1) ==
                    static_cast<int64_t>(revision_before_move),
            "production list_rules reports the committed configuration revision");
      const auto stale_move = app.CallMcp("update_block",
          R"({"index":0,"target_index":1,"expected_revision":1})");
      Check(!stale_move.ok && stale_move.error == "rules_changed" &&
                stale_move.details_json.find(
                    "\"current_revision\":" +
                    std::to_string(revision_before_move)) != std::string::npos &&
                app.applied_version() == revision_before_move,
            "production stale expected_revision blocks movement and commit");
      const auto valid_move = app.CallMcp("update_block",
          "{\"index\":0,\"target_index\":1,\"expected_revision\":" +
              std::to_string(revision_before_move) + "}");
      Check(valid_move.ok && app.applied_version() == revision_before_move + 1 &&
                valid_move.result_json.find(
                    "\"revision\":" +
                    std::to_string(revision_before_move + 1)) !=
                    std::string::npos,
            "matching revision permits one atomic move and returns new revision");
      auto moved_rules = Parse(app.CallMcp("list_rules", "{}").result_json);
      const auto* block_rules =
          moved_rules.Find("blocks")->Find("rules");
      Check(block_rules != nullptr && block_rules->array.size() == 2 &&
                block_rules->array[0].Find("url")->AsString("") ==
                    "https://revision-two.invalid/*" &&
                block_rules->array[1].Find("url")->AsString("") ==
                    "https://revision-one.invalid/*",
            "production target_index persists final order");
      const auto invalid_target = app.CallMcp("update_block",
          R"({"index":0,"target_index":99,"enabled":false})");
      Check(!invalid_target.ok && invalid_target.error == "invalid_index" &&
                app.applied_version() == revision_before_move + 1,
            "invalid production target_index does not commit partial field update");
      const auto retry_after_reload = app.CallMcp("update_block",
          "{\"index\":1,\"enabled\":false,\"expected_revision\":" +
              std::to_string(revision_before_move + 1) + "}");
      Check(retry_after_reload.ok &&
                app.applied_version() == revision_before_move + 2,
            "client reload with current revision recovers after conflict");
      const auto legacy_update = app.CallMcp("update_block",
          R"({"index":1,"enabled":true})");
      Check(legacy_update.ok &&
                app.applied_version() == revision_before_move + 3,
            "legacy caller without expected_revision remains compatible");
      // P0: the rule editor round trips the revision it rendered, so a save
      // built from a stale view is rejected instead of overwriting a rule set
      // another writer already replaced.
      auto editor_view = Parse(Editor(app, "breakpoint", "get"));
      const std::string stale_revision = Field(editor_view, "revision");
      Check(!stale_revision.empty(),
            "rule editor exposes the configuration revision it rendered");
      const auto editor_fixture = app.CallMcp(
          "create_breakpoint", R"({"url":"https://editor-stale.invalid/*"})");
      Check(editor_fixture.ok, "rule editor revision fixture created");
      const auto revision_after_editor_fixture = app.applied_version();
      auto stale_save = Value::Object();
      stale_save.Set("revision", Value::String(stale_revision));
      stale_save.Set(
          "rule",
          Value::String("{\"url\":\"https://editor-stale.invalid/*\","
                        "\"enabled\":true}"));
      std::string stale_error;
      try {
        Editor(app, "breakpoint", "save", stale_save);
      } catch (const std::exception& error) { stale_error = error.what(); }
      Check(stale_error == "rules_changed" &&
                app.applied_version() == revision_after_editor_fixture &&
                Parse(app.CallMcp("list_rules", "{}").result_json)
                        .Find("breakpoints")
                        ->Find("rules")
                        ->array.size() == 1,
            "stale rule editor save is rejected and never reaches the store");
      auto fresh_view = Parse(Editor(app, "breakpoint", "get"));
      auto fresh_save = Value::Object();
      fresh_save.Set("revision", Value::String(Field(fresh_view, "revision")));
      fresh_save.Set(
          "rule",
          Value::String("{\"url\":\"https://editor-fresh.invalid/*\","
                        "\"enabled\":true}"));
      Editor(app, "breakpoint", "save", fresh_save);
      Check(app.applied_version() == revision_after_editor_fixture + 1 &&
                Parse(app.CallMcp("list_rules", "{}").result_json)
                        .Find("breakpoints")
                        ->Find("rules")
                        ->array.size() == 2,
            "rule editor save with the current revision still commits");
      revision_to_survive_restart = app.applied_version();

      auto rule = Value::Object();
      rule.Set("rule",
               Value::String("{\"url\":\"http://pause.invalid/"
                             "*\",\"interceptRequest\":true,"
                             "\"interceptResponse\":false,\"enabled\":true}"));
      Editor(app, "breakpoint", "save", rule);
      Check(app.Handle("setConfig", "{\"id\":\"breakpoint\",\"enabled\":true}")
                .ok,
            "breakpoint enabled through the native config");
      auto map = Value::Object();
      map.Set(
          "rule",
          Value::String(
              "{\"url\":\"http://pause.invalid/"
              "*\",\"type\":\"script\",\"enabled\":true,\"item\":{\"script\":"
              "\"JSON.stringify({statusCode:202,body:__request.body})\"}}"));
      Editor(app, "map", "save", map);
      auto traffic = std::async(std::launch::async, [&] {
        return Get(app.port(), "http://pause.invalid/body", "old");
      });
      for (int count = 0; count < 200 && app.rules().pauses().Pending().empty();
           ++count)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
      auto state = Parse(Editor(app, "paused", "get"));
      Check(!Text(state, "token").empty(),
            "real request is exposed to native paused editor");
      auto fields = Value::Object();
      fields.Set("bodyKind", Value::String("text"));
      fields.Set("body", Value::String("edited-by-native"));
      Editor(app, "paused", "resume", fields, Text(state, "token"));
      Check(
          traffic.get() == "202:edited-by-native",
          "native editor resumes the actual pending flow with modified bytes");
      Check(app.rules().pauses().Pending().empty(),
            "decided pause is released");

      // The favorite entry point stores the captured request with its bytes.
      query::QueryPage favorite_page;
      app.index().Query(0, 200, &favorite_page);
      Check(!favorite_page.items.empty(), "captured record is available");
      if (!favorite_page.items.empty()) {
        const auto& row = favorite_page.items.back();
        auto favorite_query = Value::Object();
        favorite_query.Set("feature", Value::String("favorites"));
        favorite_query.Set("action", Value::String("add_favorite"));
        favorite_query.Set("requestId",
                           Value::String(std::to_string(row.record_id)));
        auto favorite_state = Parse(app.Editor(json::Serialize(favorite_query)));
        bool stored = false;
        const auto* items = favorite_state.Find("items");
        if (items)
          for (const auto& item : items->array)
            if (Text(item, "detail") == std::to_string(row.record_id) &&
                Text(item, "title") == row.url)
              stored = true;
        Check(stored, "add_favorite stores the captured request in the list");
        auto exported = Parse(app.Editor(
            R"({"feature":"favorites","action":"export"})"));
        Check(!Text(exported, "output").empty() &&
                  Text(exported, "output").find(row.url) != std::string::npos,
              "the stored favorite exports the original request URL");
      }
      for (const auto& invalid : {"", "abc", "12a"}) {
        auto bad = Value::Object();
        bad.Set("feature", Value::String("favorites"));
        bad.Set("action", Value::String("add_favorite"));
        bad.Set("requestId", Value::String(invalid));
        std::string message;
        try {
          app.Editor(json::Serialize(bad));
        } catch (const std::exception& error) { message = error.what(); }
        Check(message == "invalid_request_id",
              "add_favorite rejects a malformed request id");
      }
      {
        auto missing = Value::Object();
        missing.Set("feature", Value::String("favorites"));
        missing.Set("action", Value::String("add_favorite"));
        missing.Set("requestId", Value::String("999999999"));
        std::string message;
        try {
          app.Editor(json::Serialize(missing));
        } catch (const std::exception& error) { message = error.what(); }
        Check(message == "request_expired",
              "add_favorite reports an expired request id");
      }

      // Media preview validates a staged file and never touches preferences.
      std::filesystem::create_directories(root + "/media");
      storage::AtomicWriteFile(root + "/media/clip.mp4", "media-bytes", false);
      storage::AtomicWriteFile(root + "/media/notes.txt", "not-media", false);
      auto MediaQuery = [&](const std::string& action, const std::string& path) {
        auto query = Value::Object();
        query.Set("feature", Value::String("media"));
        query.Set("action", Value::String(action));
        if (!path.empty()) {
          auto rows = Value::Array();
          auto field = Value::Object();
          field.Set("id", Value::String("path"));
          field.Set("value", Value::String(path));
          rows.Push(field);
          query.Set("fields", rows);
        }
        return query;
      };
      {
        auto empty = Parse(app.Editor(json::Serialize(MediaQuery("get", ""))));
        Check(Text(empty, "output").empty() && Text(empty, "token").empty(),
              "media starts without a preview");
        Check(empty.Find("actions") && empty.Find("actions")->array.size() == 2,
              "media exposes only read and pick actions");
      }
      {
        auto state = Parse(app.Editor(
            json::Serialize(MediaQuery("pick", root + "/media/clip.mp4"))));
        Check(Text(state, "token") == "video/mp4",
              "media reports the mime type of the staged file");
        Check(Text(state, "output").rfind("file://", 0) == 0 &&
                  Text(state, "output").find("clip.mp4") != std::string::npos,
              "media exposes a file URI for the staged file");
      }
      for (const auto& entry :
           {std::pair<const char*, const char*>{"notes.txt", "media_type_unsupported"},
            std::pair<const char*, const char*>{"../favorites.json", "media_file_unavailable"},
            std::pair<const char*, const char*>{"missing.mp4", "media_file_unavailable"}}) {
        std::string message;
        try {
          app.Editor(json::Serialize(
              MediaQuery("pick", root + "/media/" + entry.first)));
        } catch (const std::exception& error) { message = error.what(); }
        Check(message == entry.second, entry.first);
      }
      {
        std::string message;
        try {
          app.Editor(json::Serialize(MediaQuery("save", "")));
        } catch (const std::exception& error) { message = error.what(); }
        Check(message == "unknown_media_action",
              "media rejects any writing action");
        auto preferences = Parse(Editor(app, "preferences", "get"));
        Check(Text(preferences, "document").find("media-bytes") == std::string::npos,
              "media preview never writes user preferences");
      }

      auto script_fields = Value::Object();
      script_fields.Set(
          "rule",
          Value::String(
              R"({"urls":["http://script.invalid/*"],"enabled":true,"script":"function onRequest(ctx,req){req.headers['X-Native']='header';req.body='script-body';return req;} function onResponse(ctx,req,res){res.headers['X-Response']='yes';res.body+='-response';return res;}"})"));
      Editor(app, "scripts", "save", script_fields);
      Check(app.Handle("setConfig", R"({"id":"scripts","enabled":true})").ok,
            "native script chain enabled");
      Check(
          app.CallMcp(
                 "create_map_local",
                 R"({"url":"http://script.invalid/*","status_code":200,"body":"mapped"})")
              .ok,
          "script test map created");
      Check(
          Get(app.port(), "http://script.invalid/flow", "input") ==
              "200:mapped-response",
          "script response hook changes synthetic response on actual traffic");
      app.index().Query(0, 200, &page);
      bool script_headers = false;
      for (const auto& row : page.items)
        if (row.url == "http://script.invalid/flow") {
          auto request_headers =
              http1::HeaderValues(row.request_headers, "X-Native");
          auto response_headers =
              http1::HeaderValues(row.response_headers, "X-Response");
          script_headers =
              !request_headers.empty() && request_headers.front() == "header" &&
              !response_headers.empty() && response_headers.front() == "yes";
        }
      Check(script_headers,
            "script request and response headers reach the production detail "
            "index");
      auto version = app.applied_version();
      auto invalid =
          app.CallMcp("create_map_local", R"({"url":"","status_code":200})");
      Check(!invalid.ok && app.applied_version() == version,
            "failed rule validation leaves version unchanged");
      auto replay_fields = Value::Object();
      replay_fields.Set("url", Value::String("http://127.0.0.1:1/replay"));
      replay_fields.Set("name", Value::String("saved-native-replay"));
      auto replay = Parse(Editor(app, "replay", "save", replay_fields));
      Check(Number(replay, "selected") == 0 &&
                replay.Find("items")->array.size() == 1,
            "native replay selection uses row offset and persists actual "
            "request");
      auto mcp_fields = Value::Object();
      mcp_fields.Set("port", Value::String("0"));
      Editor(app, "mcp", "start", mcp_fields);
      auto mcp_state = Parse(Editor(app, "mcp", "get"));
      auto token = Field(mcp_state, "token");
      Check(token.size() == 48 && app.mcp_port() != 0,
            "mobile MCP has a secure token and real listener");
      auto rpc =
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/"
          "call\",\"params\":{\"name\":\"get_proxy_status\",\"arguments\":{}}}";
      Check(Rpc(app.mcp_port(), rpc, "") == "401:",
            "mobile MCP rejects missing authentication without data");
      Check(Rpc(app.mcp_port(), rpc, token).rfind("200:", 0) == 0,
            "authenticated MCP reaches shared native runtime");
      auto initialized = Rpc(
          app.mcp_port(),
          R"({"jsonrpc":"2.0","id":91,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"native-test","version":"1"}}})",
          token);
      auto init = Parse(initialized.substr(4));
      Check(
          Number(init, "id") == 91 && init.Find("result")->Find("serverInfo") &&
              init.Find("result")->Find("capabilities")->Find("tools"),
          "MCP initialization preserves numeric id and publishes capabilities");
      auto listed = Parse(
          Rpc(app.mcp_port(),
              R"({"jsonrpc":"2.0","id":"schema","method":"tools/list"})", token)
              .substr(4));
      auto tools = listed.Find("result")->Find("tools");
      bool schemas = tools && tools->array.size() == 51;
      if (schemas)
        for (const auto& tool : tools->array)
          schemas = schemas && tool.Find("inputSchema") &&
                    Text(*tool.Find("inputSchema"), "type") == "object";
      Check(schemas && Text(listed, "id") == "schema",
            "all 51 MCP tools expose input schemas and preserve string ids");
      const auto unconfirmed = app.CallMcp("send_request",
          R"({"method":"GET","url":"http://127.0.0.1:1/should-not-send"})");
      Check(!unconfirmed.ok && unconfirmed.error == "confirmation_required",
            "production MCP active request requires explicit confirmation");
      query::RecordSummary protected_summary;
      protected_summary.record_id = 917263;
      protected_summary.url = "https://confirmation.invalid/";
      app.index().Add(protected_summary);
      const auto unconfirmed_clear = app.CallMcp("clear_session", "{}");
      Check(!unconfirmed_clear.ok &&
                unconfirmed_clear.error == "confirmation_required" &&
                app.index().Find(protected_summary.record_id,
                                 &protected_summary) ==
                    query::QueryStatus::kOk,
            "unconfirmed clear_session does not clear captured records");
      protected_summary.url = "https://user:pass@confirmation.invalid/";
      app.index().UpdateIdentity(protected_summary.record_id, "GET",
                                 protected_summary.url, "HTTP/1.1");
      const auto protected_detail = app.CallMcp(
          "get_flow_detail", R"({"recordId":917263})");
      Check(protected_detail.ok &&
                protected_detail.result_json.find("user:pass") ==
                    std::string::npos,
            "production MCP redacts URL userinfo");
      const auto protected_body = app.CallMcp(
          "get_flow_body", R"({"recordId":917263})");
      Check(!protected_body.ok &&
                protected_body.error == "raw_content_redacted",
            "production MCP denies raw body by default");
      auto called = Parse(Rpc(app.mcp_port(), rpc, token).substr(4));
      auto result = called.Find("result");
      Check(Number(called, "id") == 1 && result && result->Find("content") &&
                result->Find("content")->array.size() == 1 &&
                !runtime::Boolean(*result, "isError", true),
            "MCP tool results use standard content envelope");
      Check(Rpc(app.mcp_port(),
                R"({"jsonrpc":"2.0","method":"notifications/initialized"})",
                token) == "202:",
            "MCP initialization notification has no JSON-RPC reply");

      std::string audit;
      storage::ReadFileBytes(root + "/mcp-audit.jsonl", &audit);
      Check(audit.find("get_proxy_status") != std::string::npos &&
                audit.find(token) == std::string::npos,
            "MCP audit records outcome without credentials");

      Editor(app, "mcp", "stop");
      Check(app.Handle("bindPlatform", "true").ok,
            "native platform controller binds");
      auto operation = std::async(std::launch::async, [&] {
        return app.CallMcp("set_system_proxy", R"({"enabled":true,"confirm":true})");
      });
      uint64_t command = 0;
      for (int n = 0; n < 200 && !command; ++n) {
        auto snapshot = Parse(app.Handle("getSnapshot", "").output);
        auto pending = snapshot.Find("platformCommand");
        if (pending)
          command = Number(*pending, "id");
        else
          std::this_thread::sleep_for(std::chrono::milliseconds(5));
      }
      Check(command != 0 && operation.wait_for(std::chrono::milliseconds(0)) !=
                                std::future_status::ready,
            "MCP waits for actual platform receipt");
      auto receipt = Value::Object();
      receipt.Set("id", Value::Integer(command));
      receipt.Set("running", Value::Bool(false));
      receipt.Set("error", Value::String("vpn_permission_denied"));
      Check(app.Handle("platformState", json::Serialize(receipt)).ok,
            "VPN receipt accepted");
      auto denied = operation.get();
      Check(!denied.ok && denied.error == "vpn_permission_denied",
            "MCP returns actual VPN failure instead of success");
      app.Stop();
      std::string histories;
      Check(storage::ReadFileBytes(root+"/histories.json",&histories),"captured history index exists");
      auto recorded=Parse(histories);
      bool timed=recorded.IsArray()&&!recorded.array.empty();
      for(const auto& entry:recorded.array) timed=timed && Text(entry,"name")==capture::HistoryCoordinator::TimeName(Number(entry,"createTime"));
      Check(timed,"real captured archive names are persisted as local creation time");
      revision_to_survive_restart = app.applied_version();
    }
    {
      runtime::NativeBackend reopened(root);
      auto saved_prefs = Parse(reopened.Handle("getSnapshot", "").output);
      Check(saved_prefs.Find("presentation") && Text(*saved_prefs.Find("presentation"), "locale") == "zh-CN" &&
                Editor(reopened, "preferences", "get").find("nativeUiFuture") != std::string::npos,
            "native presentation and unknown preference fields survive restart");
      Check(reopened.SetCapture(true),
            "native backend can restart with existing CA and rules");
      Check(Parse(Editor(reopened, "replay", "get"))
                    .Find("items")
                    ->array.size() == 1,
            "replay requests survive native backend restart");
      Check(Get(reopened.port(), "http://no-network.invalid/after-restart") ==
                "201:native-map",
            "committed production rules survive restart");
      auto restarted_rules =
          Parse(reopened.CallMcp("list_rules", "{}").result_json);
      Check(reopened.applied_version() == revision_to_survive_restart,
            "configuration version survives restart");
      Check(restarted_rules.Find("revision") != nullptr &&
                restarted_rules.Find("revision")->AsInt(-1) ==
                    static_cast<int64_t>(revision_to_survive_restart),
            "restarted list_rules exposes recovered revision");
      const auto* restarted_blocks =
          restarted_rules.Find("blocks")->Find("rules");
      Check(restarted_blocks != nullptr && restarted_blocks->array.size() == 2 &&
                restarted_blocks->array[0].Find("url")->AsString("") ==
                    "https://revision-two.invalid/*",
            "moved block order survives restart");
      Check(
          reopened
              .CallMcp(
                  "create_map_local",
                  R"({"url":"http://reopened.invalid/*","body":"fresh-after-restart"})")
              .ok,
          "new rule created after backend restart");
      Check(Get(reopened.port(), "http://reopened.invalid/body") ==
                "200:fresh-after-restart",
            "new response forwarded after backend restart");
      Value raw_access = Value::Object();
      raw_access.Set("redactContent", Value::String("false"));
      Editor(reopened, "mcp", "save_protection", raw_access);
      query::QueryPage page;
      reopened.index().Query(0, 200, &page);
      bool fresh = false;
      for (const auto& row : page.items)
        if (row.url == "http://reopened.invalid/body") {
          auto args = Value::Object();
          args.Set("recordId", Value::Integer(row.record_id));
          auto body = reopened.CallMcp("get_flow_body", json::Serialize(args));
          fresh = body.ok &&
                  body.result_json.find("ZnJlc2gtYWZ0ZXItcmVzdGFydA==") !=
                      std::string::npos;
        }
      Check(fresh,
            "MCP reads new body bytes after recovery without aliasing previous "
            "ids");
    }
  } catch (const std::exception& error) {
    ++failures;
    std::cerr << "EXCEPTION: " << error.what() << '\n';
  }
  TestPlatformListenerLifecycle(&failures);
  TestRuleIdBackfill();
  TestModuleMitmPolicy();
  TestRuleFetchOutboundPolicy();
  TestRejectedImportKeepsState();
  const auto crash_root = root + "-crash";
#ifdef _WIN32
  const char* child_args[] = {argv[0], "--crash-root", crash_root.c_str(),
                              nullptr};
  Check(_spawnv(_P_WAIT, argv[0], child_args) == 0,
        "child process holds leases then exits without cleanup");
#else
  auto child = fork();
  if (child == 0) {
    execl(argv[0], argv[0], "--crash-root", crash_root.c_str(),
          static_cast<char*>(nullptr));
    std::_Exit(127);
  }
  int status = 0;
  if (child > 0) waitpid(child, &status, 0);
  Check(child > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0,
        "child process holds leases then exits without cleanup");
#endif
  try {
    runtime::NativeBackend restarted(crash_root);
    Check(restarted.Handle("getConfig", "").ok,
          "production restarts after forced process exit without deleting data "
          "or locks");
  } catch (const std::exception& error) {
    ++failures;
    std::cerr << "forced restart: " << error.what() << '\n';
  }
  // Test artifacts stay in the OS temp tree for failure inspection.
  std::cout << "Native backend integration failures: " << failures << '\n';
  return failures ? 1 : 0;
}
