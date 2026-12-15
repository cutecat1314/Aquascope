#include "native_backend.h"

#include <openssl/rand.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <regex>

#include "../common/match.h"
#include "../export/exporter.h"
#include "../storage/atomic_file.h"
#include "../storage/config_store.h"
#include "../storage/rule_store.h"
#include "../storage/sha256.h"
#include "json_helpers.h"
#include "write_coordinator.h"

namespace aquascope::runtime {
namespace {
json::Value EmptyRules() {
  auto doc = json::Value::Object();
  doc.Set("enabled", json::Value::Bool(false));
  doc.Set("list", json::Value::Array());
  return doc;
}
void Erase(json::Value* v, const std::string& key) {
  auto& rows = v->object;
  rows.erase(std::remove_if(rows.begin(), rows.end(),
                            [&](const auto& row) { return row.first == key; }),
             rows.end());
}
std::string Token() {
  unsigned char bytes[24];
  if (RAND_bytes(bytes, sizeof(bytes)) != 1)
    throw std::runtime_error("secure_random_failed");
  const char* hex = "0123456789abcdef";
  std::string text;
  for (auto byte : bytes) {
    text += hex[byte >> 4];
    text += hex[byte & 15];
  }
  return text;
}
const std::vector<std::string> names = {
    "hosts", "map",         "rewrite",           "breakpoint", "script",
    "block", "environment", "network_condition", "crypto",
    "surge", "plugin"};
}  // namespace
struct NativeBackend::LeaseSet {
  WriteCoordinator owner;
  std::vector<WriteLease> held;
  uint64_t epoch = 1;
  explicit LeaseSet(const std::string& root)
      : owner(root + "/.native-ownership") {
    owner.RecoverStaleLocks();
    for (int index = 0; index < 8; ++index)
      epoch = std::max(
          epoch, owner.CurrentEpoch(static_cast<ResourceGroup>(index)) + 1);
    try {
      for (int index = 0; index < 8; ++index) {
        auto lease = owner.Acquire(static_cast<ResourceGroup>(index), epoch);
        if (!lease.ok) throw std::runtime_error(lease.error);
        held.push_back(lease);
      }
    } catch (...) {
      for (const auto& lease : held) owner.Release(lease);
      throw;
    }
  }
  ~LeaseSet() {
    for (const auto& lease : held) owner.Release(lease);
  }
};

json::Value NativeBackend::ReadDocument(const std::string& path,
                                        const json::Value& fallback) const {
  std::string text;
  if (!storage::ReadFileBytes(path, &text) ||
      text.find_first_not_of(" \t\r\n") == std::string::npos)
    return fallback;
  json::Value doc;
  if (!json::Parse(text, &doc).ok)
    throw std::runtime_error("invalid_persisted_json:" +
                             std::filesystem::path(path).filename().string());
  return doc;
}
std::string NativeBackend::RulePath(const std::string& name) const {
  std::string file = name;
  if (name == "environment")
    file = "environments";
  else if (name != "hosts" && name != "script" && name != "network_condition")
    file = "request_" + name;
  return root_ +
         ((name == "rewrite" || name == "crypto") ? "/.aquascope/" : "/") +
         file + ".json";
}
NativeBackend::NativeBackend(std::string root, std::string ca_directory)
    : root_(std::move(root)),
      ca_directory_(std::move(ca_directory)),
      leases_(std::make_unique<LeaseSet>(root_)),
      upstream_ca_pem_(
          Text(ReadDocument(root_ + "/ui_config.json", json::Value::Object()),
               "nativeUpstreamCaPem")),
      engine_(root_, &chain_),
      bodies_(root_ + "/bodies", 64u * 1024u * 1024u),
      index_(&bodies_),
      history_(root_, root_ + "/history"),
      capture_(&bodies_, &index_, &chain_) {
  std::error_code ec;
  std::filesystem::create_directories(root_ + "/.aquascope", ec);
  if (ec) throw std::runtime_error("support_root_write_failed");
  std::filesystem::create_directories(root_ + "/exports", ec);
  auto recovery = storage::RecoverTransactions(root_ + "/.native-transactions");
  if (recovery.failed_state)
    throw std::runtime_error("transaction_recovery_failed");
  auto defaults = json::Value::Object();
  defaults.Set("enableSsl", json::Value::Bool(true));
  defaults.Set("port", json::Value::Integer(9099));
  config_ = ReadDocument(root_ + "/.aquascope/config.cnf", defaults);
  auto loaded = storage::LoadConfig(json::Serialize(config_),
                                    {false, "localhost,127.0.0.1"});
  if (loaded.status != storage::ConfigLoadStatus::kOk)
    throw std::runtime_error("invalid_proxy_config");
  config_ = loaded.normalized;
  preferences_ = ReadDocument(root_ + "/ui_config.json", json::Value::Object());
  // Keep presentation defaults in the manager that serves and persists edits.
  for (const auto& entry : std::vector<std::pair<std::string, json::Value>>{
           {"theme", json::Value::String("system")}, {"locale", json::Value::String("")},
           {"accent", json::Value::String("#FF4A6CF7")}, {"bottomNavigation", json::Value::Bool(true)},
           {"clearConfirm", json::Value::Bool(true)}})
    if (!preferences_.Find(entry.first)) preferences_.Set(entry.first, entry.second);
  if (const auto* saved = preferences_.Find("nativeReplay");
      saved && saved->IsArray()) {
    std::vector<tools::ReplayEntry> entries;
    for (const auto& item : saved->array) {
      tools::ReplayEntry entry;
      entry.id = static_cast<uint64_t>(Number(item, "id"));
      entry.name = Text(item, "name");
      entry.spec.url = Text(item, "url");
      entry.spec.method = Text(item, "method", "GET");
      entry.spec.body = Text(item, "body");
      entry.spec.ca_directory = ca_directory_;
      entry.spec.ca_pem = upstream_ca_pem_;
      if (const auto* headers = item.Find("headers");
          headers && headers->IsArray())
        for (const auto& header : headers->array)
          entry.spec.headers.push_back(
              {Text(header, "name"), Text(header, "value")});
      if (entry.id) entries.push_back(std::move(entry));
    }
    replay_.Restore(std::move(entries));
  }
  std::string error;
  bool ca_exists = std::filesystem::exists(root_ + "/ca.crt") ||
                   std::filesystem::exists(root_ + "/ca_key.pem");
  if (ca_exists) {
    if (!authority_.LoadFromFiles(root_ + "/ca.crt", root_ + "/ca_key.pem",
                                  &error))
      throw std::runtime_error("invalid_existing_ca");
  } else {
    tls::CertificateMaterial material;
    if (!authority_.Generate(&error) || !authority_.ExportMaterial(&material, &error))
      throw std::runtime_error("ca_generation_failed");
    CommitCertificate(material, false);
  }
  version_.store(static_cast<uint64_t>(
      Number(ReadDocument(root_ + "/.native-state.json", json::Value::Object()),
             "version", 1)));
  const auto recovered_bodies = bodies_.Recover();
  if (!recovered_bodies.ok) throw std::runtime_error("body_recovery_failed");
  recovered_corrupt_bodies_ = recovered_bodies.corrupted;
  if (std::filesystem::exists(root_ + "/favorites.json")) {
    if (!favorites_.Load(root_ + "/favorites.json", &error))
      throw std::runtime_error("favorites_load_failed");
  }
  LoadRules();
  // One startup backfill for the five MCP rule documents, committed as a
  // single transaction before the engine builds its tables. A failure keeps
  // the ids in memory but exposes and addresses none of them, so rule storage
  // availability wins over identity; the next successful write persists them.
  try {
    if (EnsureRuleIds()) {
      std::string id_error;
      Audit("rule_id_backfill", CommitDocuments(documents_, &id_error));
    }
  } catch (const std::exception&) {
    Audit("rule_id_backfill", false);
  }
  reports_ = std::make_unique<interceptors::ReportQueue>(
      32, 2000, [this](const std::string& payload, uint32_t timeout) {
        auto servers =
            ReadDocument(root_ + "/report_servers.json", json::Value::Array());
        bool ok = true;
        if (servers.IsArray())
          for (const auto& server : servers.array) {
            if (!Boolean(server, "enabled", true)) continue;
            auto url = Text(server, "serverUrl");
            if (interceptors::ReportQueue::IsSelfTarget(url, capture_.port()))
              continue;
            tools::HttpSpec request;
            request.method = "POST";
            request.url = url;
            request.body = payload;
            request.timeout_ms = timeout;
            request.ca_directory = ca_directory_;
            // The target is a user-configured webhook, which may live on the
            // local network, but it still must not reach metadata endpoints.
            request.scope = tools::OutboundScope::kLocalNetwork;
            request.headers.push_back({"Content-Type", "application/json"});
            ok = tools::ExecuteHttp(request).ok && ok;
          }
        return ok;
      });
  engine_.SetReport(
      [this](const std::string& payload) { reports_->Enqueue(payload); });
  engine_.SetFetch([this](const std::string& url,
                          const script::CancelCheck& cancelled,
                          uint32_t remaining_ms, std::string* fetch_error) {
    tools::HttpSpec spec;
    spec.url = url;
    spec.timeout_ms = std::min<uint32_t>(1500, remaining_ms);
    spec.cancelled = cancelled;
    spec.ca_directory = ca_directory_;
    spec.ca_pem = upstream_ca_pem_;
    // Rule scripts are shared artifacts: their fetch may not probe loopback,
    // private ranges or cloud metadata, and its body is capped well below the
    // generic client ceiling because it becomes a JS string.
    spec.scope = tools::OutboundScope::kPublicOnly;
    spec.max_body_bytes = 8u * 1024u * 1024u;
    auto result = tools::ExecuteHttp(spec);
    if (!result.ok) {
      *fetch_error = result.error.empty() ? "fetch_failed" : result.error;
      return script::FetchResponse{};
    }
    script::FetchResponse out;
    out.status_code = result.status;
    out.body = std::move(result.body);
    for (const auto& header : result.headers)
      out.headers[header.name] = header.value;
    return out;
  });
  engine_.SetRequestFetch(
      [this](const script::FetchRequest& request,
             const script::CancelCheck& cancelled, uint32_t remaining_ms,
             std::string* fetch_error) {
        tools::HttpSpec spec;
        spec.method = request.method.empty() ? "GET" : request.method;
        spec.url = request.url;
        spec.timeout_ms = std::min<uint32_t>(1500, remaining_ms);
        spec.cancelled = cancelled;
        spec.ca_directory = ca_directory_;
        spec.ca_pem = upstream_ca_pem_;
        spec.scope = tools::OutboundScope::kPublicOnly;
        spec.max_body_bytes = 8u * 1024u * 1024u;
        spec.body = request.body;
        for (const auto& header : request.headers) {
          spec.headers.push_back({header.first, header.second});
        }
        auto result = tools::ExecuteHttp(spec);
        if (!result.ok) {
          *fetch_error = result.error.empty() ? "fetch_failed" : result.error;
          return script::FetchResponse{};
        }
        script::FetchResponse out;
        out.status_code = result.status;
        out.body = std::move(result.body);
        for (const auto& header : result.headers)
          out.headers[header.name] = header.value;
        return out;
      });
  if (!engine_.Apply(documents_, version_, &error))
    throw std::runtime_error(error);
  ConfigureProtocol();
  capture_.OnFinished([this](uint64_t id) { PersistCapture(id); });
  capture_.SetCapturing(false);
  AppServicePorts ports;
  ports.set_capture = [this](bool enabled) { return SetCapture(enabled); };
  ports.clear_capture = [this] {
    capture_.Clear();
    return true;
  };
  ports.snapshot = [this] { return Snapshot(); };
  ports.config = [this] { return Config(); };
  ports.set_config = [this](const std::string& id, bool value) {
    return SetConfig(id, value);
  };
  ports.editor = [this](const std::string& payload) { return Editor(payload); };
  ports.copy_text = [this](const std::string& value) {
    clipboard_ = value;
    return true;
  };
  ports.save_file = [this](const std::string& name, const std::string& data) {
    if (name.find_first_of("/\\") != std::string::npos || name == "..")
      return false;
    return storage::AtomicWriteFile(root_ + "/exports/" + name, data, false)
        .ok();
  };
  ports.save_bytes = ports.save_file;
  ports.interaction_begin = [] {};
  ports.interaction_end = [] {};
  services_ = std::make_unique<AppServices>(&bodies_, &index_, &history_,
                                            &favorites_, &replay_, ports);
  services_->SetStrictPorts(true);
  mcp_context_.index = &index_;
  mcp_context_.bodies = &bodies_;
  mcp_context_.history = &history_;
  mcp_context_.favorites = &favorites_;
  mcp_context_.replay = &replay_;
  mcp_context_.rules = &mcp_rules_;
  // Remote rule scripts are pulled through the same public-only http client as
  // script fetch(), capped and non-fatal: a failed pull is reported on the
  // rule and never fails the rule write.
  mcp_rules_.SetRemoteFetcher(
      [this](const std::string& url) { return FetchRemoteScript(url); });
  mcp_context_.app = services_.get();
  mcp_context_.ca_directory = ca_directory_;
  mcp_context_.ca_pem = upstream_ca_pem_;
  mcp_context_.proxy_status = [this] { return Snapshot(); };
  mcp_context_.invoke = [this](const std::string& name,
                               const std::string& arguments) {
    return CallMcp(name, arguments);
  };
  mcp_context_.audit = [this](const std::string& name, bool ok) {
    Audit(name, ok);
  };
  mcp_context_.runtime_action = [this](const std::string& name,
                                       const std::string& arguments) {
    auto args = Parse(arguments);
    mcp::McpCallResult result;
    result.ok = true;
    if (name == "toggle_recording" || name == "set_system_proxy")
      result.ok = PlatformCapture(
          Boolean(args, "enabled", !capture_.capturing()), &result.error);
    else if (name == "enable_ssl_proxying")
      result.ok = !SetConfig("https", Boolean(args, "enabled", true)).empty();
    else if (name == "get_certificate_status") {
      const auto info = authority_.Info();
      auto status = json::Value::Object();
      status.Set("available", json::Value::Bool(authority_.Valid()));
      status.Set("sha256", json::Value::String(authority_.CaSha256()));
      status.Set("subject", json::Value::String(info.subject));
      status.Set("issuer", json::Value::String(info.issuer));
      status.Set("validFrom", json::Value::String(info.valid_from));
      status.Set("validTo", json::Value::String(info.valid_to));
      status.Set("validNow", json::Value::Bool(info.valid_now));
      status.Set("isCa", json::Value::Bool(info.is_ca));
      // The app cannot read the HarmonyOS trust store, so it never reports a
      // trusted CA; the caller has to verify the fingerprint manually.
      status.Set("trust", json::Value::String("unverified"));
      status.Set("trustDetectable", json::Value::Bool(false));
      result.result_json = json::Serialize(status);
      return result;
    } else if (name == "get_ssl_proxying_list") {
      // Report the persisted host filter plus the derived Surge `[MITM]`
      // hostnames, so a client can see hosts that modules opt into decryption
      // without those names being written into config.cnf.
      auto list = config_;
      const auto module_hosts = engine_.SurgeMitmHostnames();
      auto hostnames = json::Value::Array();
      for (const auto& host : module_hosts)
        hostnames.Push(json::Value::String(host));
      list.Set("moduleMitmHostnames", std::move(hostnames));
      list.Set("moduleMitmCount",
               json::Value::Integer(static_cast<int64_t>(module_hosts.size())));
      result.result_json = json::Serialize(list);
      return result;
    } else {
      result.ok = false;
      result.error = "system_proxy_is_vpn_managed";
    }
    result.result_json = Snapshot();
    return result;
  };
  SyncMcpRules();
  auto* mcp_settings = preferences_.Find("nativeMcp");
  if (mcp_settings && Boolean(*mcp_settings, "enabled") && !StartMcp())
    throw std::runtime_error("mcp_start_failed");
}
NativeBackend::~NativeBackend() { Stop(); }
void NativeBackend::LoadRules() {
  documents_ = json::Value::Object();
  for (const auto& name : names)
    documents_.Set(name, ReadDocument(RulePath(name), EmptyRules()));
}
// Stable rule ids are object identity, not a sort key: matching and priority
// keep reading the persisted array order. Backfill happens once, in place, so
// a document without changes is never rewritten.
bool NativeBackend::EnsureRuleIds() {
  bool changed = false;
  for (const auto& kind : {"block", "breakpoint", "map", "rewrite", "script",
                           "surge", "plugin"}) {
    auto* document = documents_.Find(kind);
    if (document == nullptr) continue;
    auto* list = document->Find("list");
    if (list == nullptr || !list->IsArray()) continue;
    std::vector<std::string> seen;
    for (auto& item : list->array) {
      if (!item.IsObject()) continue;
      const std::string current = Text(item, "id");
      if (!storage::IsRuleId(kind, current) ||
          std::find(seen.begin(), seen.end(), current) != seen.end()) {
        // A missing, malformed or duplicated id is replaced; the earlier item
        // keeps a duplicated value so restored backups stay addressable.
        const std::string id = storage::NewRuleId(kind);
        item.Set("id", json::Value::String(id));
        seen.push_back(id);
        changed = true;
      } else {
        seen.push_back(current);
      }
    }
  }
  return changed;
}
bool DecryptHostAllowed(const json::Value& config,
                        const std::vector<std::string>& module_hostnames,
                        const std::string& host) {
  const json::Value* whitelist = config.Find("whitelist");
  const bool whitelist_on =
      whitelist != nullptr && Boolean(*whitelist, "enabled");
  bool whitelisted = false;
  if (whitelist != nullptr) {
    for (const auto& item : Items(*whitelist)) {
      whitelisted =
          whitelisted || common::MatchHost(item.AsString(""), host).matched;
    }
  }
  const json::Value* blacklist = config.Find("blacklist");
  if (blacklist != nullptr && Boolean(*blacklist, "enabled")) {
    for (const auto& item : Items(*blacklist)) {
      if (common::MatchHost(item.AsString(""), host).matched) return false;
    }
  }
  if (!whitelist_on || whitelisted) return true;
  // An enabled whitelist would exclude this host. A module can opt it in, but
  // its own '-' entries still remove that opt-in.
  for (const auto& pattern : module_hostnames) {
    if (pattern.size() > 1 && pattern.front() == '-' &&
        common::MatchHost(pattern.substr(1), host).matched) {
      return false;
    }
  }
  for (const auto& pattern : module_hostnames) {
    if (!pattern.empty() && pattern.front() != '-' &&
        common::MatchHost(pattern, host).matched) {
      return true;
    }
  }
  return false;
}

void NativeBackend::ConfigureProtocol() {
  ProtocolOptions options;
  options.authority = &authority_;
  options.epoch = static_cast<uint32_t>(leases_->epoch);
  options.enable_ssl = Boolean(config_, "enableSsl");
  options.http2 = Boolean(config_, "enabledHttp2");
  options.upstream_ca_directory = ca_directory_;
  options.upstream_ca_pem = upstream_ca_pem_;
  auto certificates =
      ReadDocument(root_ + "/client_certificates.json", json::Value::Object());
  options.client_certificates = std::make_shared<tls::ClientCertMatcher>();
  if (Boolean(certificates, "enabled", true))
    for (const auto& item : Items(certificates)) {
      if (!Boolean(item, "enabled", true)) continue;
      auto id = Text(item, "id");
      if (id.empty() ||
          id.find_first_not_of("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstu"
                               "vwxyz0123456789._-") != std::string::npos ||
          id == "..")
        throw std::runtime_error("invalid_client_certificate_id");
      std::string cert, key;
      if (!storage::ReadFileBytes(root_ + "/client_certificates/" + id + ".crt",
                                  &cert) ||
          !storage::ReadFileBytes(root_ + "/client_certificates/" + id + ".key",
                                  &key))
        throw std::runtime_error("client_certificate_files_missing");
      auto imported = tls::ImportPem(cert, key);
      if (imported.status != tls::ClientCertStatus::kOk)
        throw std::runtime_error("client_certificate_invalid");
      auto domains = item.Find("domains");
      if (!domains) domains = item.Find("hosts");
      if (domains && domains->IsArray())
        for (const auto& domain : domains->array)
          options.client_certificates->Add(domain.AsString(""),
                                           imported.certificate);
      else if (!Text(item, "host").empty())
        options.client_certificates->Add(Text(item, "host"),
                                         imported.certificate);
  }
  auto config = config_;
  auto module_hostnames = engine_.SurgeMitmHostnames();
  options.decrypt_host = [config, module_hostnames](const std::string& host) {
    return DecryptHostAllowed(config, module_hostnames, host);
  };
  options.tls_fallback = [this](const std::string& host,
                                const std::string& reason) {
    std::lock_guard<std::mutex> guard(tls_fallback_mutex_);
    ++tls_fallback_count_;
    tls_fallback_host_ = host;
    tls_fallback_reason_ = reason;
    tls_fallback_ms_ = NowMs();
    const int64_t until = tls_fallback_ms_ + 10 * 60 * 1000;
    if (tls_passthrough_until_.size() >= 64) {
      for (auto it = tls_passthrough_until_.begin();
           it != tls_passthrough_until_.end();) {
        if (it->second < tls_fallback_ms_) {
          it = tls_passthrough_until_.erase(it);
        } else {
          ++it;
        }
      }
      if (tls_passthrough_until_.size() >= 64) tls_passthrough_until_.clear();
    }
    tls_passthrough_until_[host] = until;
  };
  options.tls_passthrough = [this](const std::string& host) {
    std::lock_guard<std::mutex> guard(tls_fallback_mutex_);
    auto found = tls_passthrough_until_.find(host);
    if (found == tls_passthrough_until_.end()) return false;
    if (found->second < NowMs()) {
      tls_passthrough_until_.erase(found);
      return false;
    }
    return true;
  };
  options.connect = [this, config](const std::string& host, uint16_t port,
                                   std::string* error) {
    if (net::IsSelfEndpoint(host, port, capture_.port())) {
      *error = "proxy_loop";
      return std::unique_ptr<net::Stream>{};
    }
    const auto* proxy = config.Find("externalProxy");
    if (proxy && proxy->IsObject() && Boolean(*proxy, "enabled", true) &&
        !Text(*proxy, "host").empty()) {
      auto stream = net::Stream::Connect(
          Text(*proxy, "host"), static_cast<uint16_t>(Number(*proxy, "port")),
          error);
      if (!stream) return stream;
      auto status =
          Text(*proxy, "type") == "socks5"
              ? net::ConnectViaSocks5(stream->socket(), host, port,
                                      Text(*proxy, "username"),
                                      Text(*proxy, "password"), error)
              : net::ConnectViaHttpProxy(stream->socket(), host, port,
                                         Text(*proxy, "username"),
                                         Text(*proxy, "password"), error);
      if (status != net::UpstreamStatus::kOk)
        return std::unique_ptr<net::Stream>{};
      return stream;
    }
    return net::Stream::Connect(host, port, error);
  };
  capture_.Configure(std::move(options));
}
void NativeBackend::PersistCapture(uint64_t id) {
  query::RecordSummary summary;
  if (index_.Find(id, &summary) != query::QueryStatus::kOk) return;
  std::lock_guard<std::mutex> guard(history_mutex_);
  std::string error;
  capture::HistoryIndex index;
  if (!history_.LoadIndex(&index, &error)) {
    history_error_ = error;
    return;
  }
  if (history_path_.empty())
    history_path_ =
        root_ + "/history/native-" + std::to_string(NowMs()) + ".har";
  std::error_code code;
  std::filesystem::create_directories(root_ + "/history", code);
  std::FILE* file = std::fopen(history_path_.c_str(), "ab");
  if (!file) {
    history_error_ = "history_open_failed";
    return;
  }
  auto result = exporting::WriteHarRecord(file, summary, &bodies_);
  bool flushed = std::fflush(file) == 0;
  std::fclose(file);
  if (!result.ok() || !flushed) {
    history_error_ = result.ok() ? "history_flush_failed" : result.error;
    return;
  }
  auto found = std::find_if(
      index.entries.begin(), index.entries.end(),
      [&](const auto& entry) { return entry.path == history_path_; });
  if (found == index.entries.end()) {
    capture::HistoryEntry entry;
    entry.path = history_path_;
    entry.create_time_ms = NowMs();
    entry.name = capture::HistoryCoordinator::TimeName(entry.create_time_ms);
    index.entries.push_back(entry);
    found = index.entries.end() - 1;
  }
  ++found->request_length;
  found->file_size =
      static_cast<int64_t>(std::filesystem::file_size(history_path_, code));
  if (!history_.CommitIndex(&index, &error)) history_error_ = error;
}
NativeBackend::SnapshotCounters NativeBackend::snapshot_counters_for_test() {
  std::lock_guard<std::mutex> lock(snapshot_mutex_);
  return {snapshot_rebuilds_, snapshot_cache_hits_};
}

std::string NativeBackend::Snapshot() {
  std::lock_guard<std::mutex> snapshot_lock(snapshot_mutex_);
  for (;;) {
    const uint64_t revision = index_.revision();
    std::string history_error;
    bool history_available = false;
    {
      std::unique_lock<std::mutex> guard(history_mutex_, std::try_to_lock);
      history_available = guard.owns_lock();
      if (history_available) history_error = history_error_;
    }

    std::string key;
    auto field = [&key](const std::string& value) {
      key.append(std::to_string(value.size()));
      key.push_back(':');
      key.append(value);
      key.push_back(';');
    };
    field(std::to_string(revision));
    field(history_available ? history_error : std::string("history-busy"));

    bool listening = false;
    bool capturing = false;
    uint16_t session_port = 0;
    int64_t configured_port = 9099;
    bool confirm_clear = true;
    bool bottom_navigation = true;
    std::string theme, locale, accent;
    std::size_t paused = 0;
    {
      std::lock_guard<std::recursive_mutex> lock(control_);
      listening = capture_.listening();
      capturing = capture_.capturing();
      session_port = capture_.port();
      configured_port = std::max<int64_t>(1, Number(config_, "port", 9099));
      confirm_clear = Boolean(preferences_, "clearConfirm", true);
      theme = Text(preferences_, "theme", "system");
      if (theme != "system" && theme != "light" && theme != "dark") theme = "system";
      locale = Text(preferences_, "locale");
      if (locale.size() > 35) locale.clear();
      accent = Text(preferences_, "accent", "#FF4A6CF7");
      static const std::regex color("^#[0-9a-fA-F]{8}$");
      if (!std::regex_match(accent, color)) accent = "#FF4A6CF7";
      bottom_navigation = Boolean(preferences_, "bottomNavigation", true);
      paused = engine_.pauses().Pending().size();
    }

    bool platform_bound = false;
    bool vpn_running = false;
    bool command_pending = false;
    uint64_t command_id = 0;
    bool command_enabled = false;
    {
      std::lock_guard<std::mutex> lock(platform_mutex_);
      platform_bound = platform_bound_;
      vpn_running = vpn_running_;
      command_pending = platform_request_ > platform_receipt_;
      command_id = platform_request_;
      command_enabled = platform_enabled_;
    }
    field(listening ? "listen" : "stopped");
    field(capturing ? "capture" : "paused");
    field(std::to_string(session_port));
    field(std::to_string(configured_port));
    field(confirm_clear ? "confirm" : "no-confirm");
    field(theme);
    field(locale);
    field(accent);
    field(bottom_navigation ? "bottom" : "no-bottom");
    field(std::to_string(paused));
    field(platform_bound ? (vpn_running ? "vpn-on" : "vpn-off") : "platform-unbound");
    field(command_pending ? std::to_string(command_id) : std::string("no-command"));
    if (command_pending) field(command_enabled ? "enable" : "disable");
    field(std::to_string(recovered_corrupt_bodies_));
    uint64_t tls_fallback_count = 0;
    std::string tls_fallback_host, tls_fallback_reason;
    int64_t tls_fallback_ms = 0;
    {
      std::lock_guard<std::mutex> guard(tls_fallback_mutex_);
      tls_fallback_count = tls_fallback_count_;
      tls_fallback_host = tls_fallback_host_;
      tls_fallback_reason = tls_fallback_reason_;
      tls_fallback_ms = tls_fallback_ms_;
    }
    field(std::to_string(tls_fallback_count));
    field(tls_fallback_host);
    field(tls_fallback_reason);

    if (snapshot_initialized_ && key == snapshot_key_) {
      ++snapshot_cache_hits_;
      return snapshot_cache_;
    }

    // CaptureIndex changes must not land between Query and the revision that
    // authorizes reuse. Retry rather than caching a mixed row/revision state.
    if (revision != index_.revision()) continue;
    auto value = capture_.SnapshotValue();
    if (revision != index_.revision()) continue;
    value.Set("running", json::Value::Bool(capturing));
    value.Set("port", json::Value::Integer(static_cast<int64_t>(
        listening ? session_port : configured_port)));

    value.Set("recoveredCorruptBodies",
              json::Value::Integer(recovered_corrupt_bodies_));
    if (tls_fallback_count > 0) {
      // Degraded interception is reported separately from decrypted traffic:
      // the counter only grows when a MITM handshake failed and the connection
      // was tunneled (or dropped) instead of decrypted.
      auto fallback = json::Value::Object();
      fallback.Set("count", json::Value::Integer(
                                static_cast<int64_t>(tls_fallback_count)));
      fallback.Set("lastHost", json::Value::String(tls_fallback_host));
      fallback.Set("lastReason", json::Value::String(tls_fallback_reason));
      fallback.Set("lastTime", json::Value::String(IsoFromMs(tls_fallback_ms)));
      value.Set("tlsFallback", fallback);
    }
    if (history_available && !history_error.empty())
      value.Set("error", json::Value::String(history_error));
    if (!listening)
      value.Set("port", json::Value::Integer(configured_port));
    value.Set("confirmClear", json::Value::Bool(confirm_clear));
    auto presentation = json::Value::Object();
    presentation.Set("theme", json::Value::String(theme));
    presentation.Set("locale", json::Value::String(locale));
    presentation.Set("accent", json::Value::String(accent));
    presentation.Set("bottomNavigation", json::Value::Bool(bottom_navigation));
    presentation.Set("pausedCount", json::Value::Integer(static_cast<int64_t>(paused)));
    value.Set("presentation", presentation);
    if (platform_bound) {
      value.Set("running", json::Value::Bool(vpn_running && capturing));
      if (command_pending) {
        auto command = json::Value::Object();
        command.Set("id", json::Value::Integer(static_cast<int64_t>(command_id)));
        command.Set("enabled", json::Value::Bool(command_enabled));
        value.Set("platformCommand", command);
      }
    }
    snapshot_cache_ = json::Serialize(value);
    snapshot_key_ = std::move(key);
    snapshot_initialized_ = true;
    ++snapshot_rebuilds_;
    return snapshot_cache_;
  }
}
bool NativeBackend::PlatformCapture(bool enabled, std::string* error,
                                    std::chrono::seconds timeout) {
  std::unique_lock<std::mutex> lock(platform_mutex_);
  if (!platform_bound_) {
    lock.unlock();
    return SetCapture(enabled);
  }
  if (closed_.load()) {
    *error = "runtime_closed";
    return false;
  }
  if (platform_request_ > platform_receipt_) {
    *error = "platform_operation_busy";
    return false;
  }
  const auto request = ++platform_request_;
  platform_enabled_ = enabled;
  platform_error_.clear();
  auto listener = platform_listener_;
  if (listener) ++platform_dispatch_threads_[std::this_thread::get_id()];
  lock.unlock();
  // Never run application/N-API code while holding the platform lock: the
  // callback may synchronously call back into the backend.
  if (listener) {
    try {
      listener->callback(request, enabled);
    } catch (...) {
      // Push is only an optimization; the snapshot poll remains authoritative.
    }
    // Drop this worker's registration reference before marking the dispatch
    // complete. If it was retired, its N-API resources are reclaimed here, so
    // Stop() never observes an empty in-flight table while a TSFN destructor
    // is still pending in this thread.
    listener.reset();
    lock.lock();
    auto active = platform_dispatch_threads_.find(std::this_thread::get_id());
    if (active != platform_dispatch_threads_.end() && --active->second == 0)
      platform_dispatch_threads_.erase(active);
    if (closed_.load()) platform_changed_.notify_all();
    lock.unlock();
  }
  lock.lock();
  if (!platform_changed_.wait_for(lock, timeout, [&] {
        return closed_.load() || platform_receipt_ >= request;
      })) {
    // The platform may have completed the operation after the UI thread was
    // suspended; a timeout does not prove it did not run. Leave the request
    // pending so a later receipt is still accepted, and tell the caller to
    // re-read state before retrying.
    *error = "platform_state_unconfirmed";
    return false;
  }
  if (closed_.load()) {
    *error = "runtime_closed";
    return false;
  }
  *error = platform_error_;
  if (error->empty() && vpn_running_ != enabled) *error = "vpn_state_mismatch";
  return error->empty();
}

void NativeBackend::SetPlatformCommandListener(
    PlatformCommandListener listener) {
  auto registration = listener
      ? std::make_shared<PlatformListenerRegistration>(std::move(listener))
      : nullptr;
  std::shared_ptr<PlatformListenerRegistration> previous;
  {
    std::lock_guard<std::mutex> lock(platform_mutex_);
    previous = std::move(platform_listener_);
    platform_listener_ = std::move(registration);
  }
  // The previous registration may own the N-API TSFN. Destroy its last JS-side
  // reference outside platform_mutex_; in-flight workers keep it alive safely.
  previous.reset();
}
bool NativeBackend::SetCapture(bool enabled) {
  if (closed_.load()) return false;
  std::lock_guard<std::recursive_mutex> lock(control_);
  if (enabled && !capture_.listening()) {
    engine_.pauses().Restart();
    std::string error;
    if (!capture_.Start(static_cast<uint16_t>(Number(config_, "port", 9099)),
                        &error))
      return false;
  }
  if (!enabled)
    engine_.pauses().StopCapture();
  else
    engine_.pauses().Restart();
  capture_.SetCapturing(enabled);
  return true;
}
void NativeBackend::Stop() {
  if (closed_.exchange(true)) return;
  {
    std::lock_guard<std::recursive_mutex> barrier(control_);
  }
  std::shared_ptr<PlatformListenerRegistration> detached;
  {
    std::unique_lock<std::mutex> lock(platform_mutex_);
    detached = std::move(platform_listener_);
    // Do not destroy the N-API environment while a worker is inside its push
    // callback. This waits only for the non-blocking TSFN submission, not for
    // the ArkTS command action or its platform receipt.
    const auto caller = std::this_thread::get_id();
    platform_changed_.wait(lock, [&] {
      return std::all_of(platform_dispatch_threads_.begin(),
                         platform_dispatch_threads_.end(),
                         [&](const auto& entry) { return entry.first == caller; });
    });
  }
  detached.reset();
  platform_changed_.notify_all();
  if (services_) services_->StopExports();
  engine_.pauses().StopCapture();
  mcp_.Stop();
  capture_.Stop();
  if (reports_) reports_->Stop();
}
std::string NativeBackend::Config() {
  std::lock_guard<std::recursive_mutex> lock(control_);
  auto result = json::Value::Object();
  result.Set("version", json::Value::Integer(1));
  result.Set("port", json::Value::Integer(Number(config_, "port", 9099)));
  result.Set("https", json::Value::Bool(Boolean(config_, "enableSsl")));
  result.Set("theme",
             json::Value::String(Text(preferences_, "theme", "system")));
  result.Set("locale", json::Value::String(Text(preferences_, "locale")));
  result.Set("clearConfirm",
             json::Value::Bool(Boolean(preferences_, "clearConfirm", true)));
  auto rules = json::Value::Array();
  for (const auto& id :
       {"block", "rewrite", "map", "crypto", "scripts", "breakpoint"}) {
    auto key = std::string(id) == "scripts" ? "script" : id;
    const auto* doc = documents_.Find(key);
    auto rule = json::Value::Object();
    rule.Set("id", json::Value::String(id));
    rule.Set("enabled", json::Value::Bool(doc && Boolean(*doc, "enabled")));
    rule.Set("count", json::Value::Integer(doc ? Items(*doc).size() : 0));
    rules.Push(rule);
  }
  result.Set("rules", rules);
  auto vpn = json::Value::Object();
  vpn.Set("proxyHost", json::Value::String("127.0.0.1"));
  vpn.Set("proxyPort",
          json::Value::Integer(capture_.listening()
                                   ? capture_.port()
                                   : Number(config_, "port", 9099)));
  auto empty = json::Value::Array();
  auto allow = config_.Find("appWhitelist"),
       deny = config_.Find("appBlacklist");
  const bool whitelist = Boolean(config_, "appWhitelistEnabled");
  vpn.Set("allowApps", whitelist && allow && allow->IsArray() ? *allow : empty);
  vpn.Set("disallowApps",
          !whitelist && deny && deny->IsArray() ? *deny : empty);
  auto domains = json::Value::Array();
  auto pass = Text(config_, "proxyPassDomains");
  std::istringstream input(pass);
  std::string domain;
  while (std::getline(input, domain, ','))
    if (!domain.empty()) domains.Push(json::Value::String(domain));
  vpn.Set("proxyPassDomains", domains);
  result.Set("vpn", vpn);
  return json::Serialize(result);
}
std::string NativeBackend::SetConfig(const std::string& id, bool enabled) {
  std::lock_guard<std::recursive_mutex> lock(control_);
  auto key = id == "scripts" ? "script" : id;
  if (documents_.Find(key)) {
    auto candidate = documents_;
    candidate.Find(key)->Set("enabled", json::Value::Bool(enabled));
    std::string error;
    if (!CommitDocuments(candidate, &error)) return "";
  } else if (id == "https") {
    auto before = config_;
    config_.Set("enableSsl", json::Value::Bool(enabled));
    std::string error;
    if (!CommitDocuments(documents_, &error)) {
      config_ = before;
      return "";
    }
  } else if (id == "clearConfirm") {
    preferences_.Set("clearConfirm", json::Value::Bool(enabled));
    SavePreferences();
  } else
    return "";
  return Config();
}

bool NativeBackend::CommitConfig(std::string* error) {
  std::lock_guard<std::recursive_mutex> lock(control_);
  if (closed_.load()) {
    *error = "runtime_closed";
    return false;
  }
  // Settings never touch rule documents, so the configuration alone is
  // published in one atomic replace instead of the multi-document rule
  // transaction. The rule version and the applied rule snapshot stay intact.
  if (!storage::AtomicWriteFile(root_ + "/.aquascope/config.cnf",
                                json::Serialize(config_), false)
           .ok()) {
    *error = "config_write_failed";
    return false;
  }
  ConfigureProtocol();
  return true;
}
bool NativeBackend::CommitDocuments(const json::Value& source,
                                    std::string* error) {
  std::lock_guard<std::recursive_mutex> lock(control_);
  if (closed_.load()) {
    *error = "runtime_closed";
    return false;
  }
  auto candidate = source;
  std::vector<storage::TxEntry> entries;
  for (const auto& kind : names) {
    auto* doc = candidate.Find(kind);
    if (!doc || !doc->IsObject()) {
      *error = "invalid_rule_document";
      return false;
    }
    auto list = json::Value::Array();
    for (auto item : Items(*doc)) {
      std::string content, path, key;
      if (kind == "map" && item.Find("item")) {
        content = json::Serialize(*item.Find("item"));
        path = "request_map/" + crypto::Sha256Hex(content) + ".json";
        key = "itemPath";
      }
      if (kind == "rewrite" && item.Find("items")) {
        content = json::Serialize(*item.Find("items"));
        path = ".aquascope/rewrite/" + crypto::Sha256Hex(content) + ".json";
        key = "rewritePath";
      }
      if (kind == "script" && item.Find("script")) {
        content = Text(item, "script");
        path = "scripts/" + crypto::Sha256Hex(content) + ".js";
        key = "scriptPath";
      }
      if (!key.empty()) {
        entries.push_back({root_ + "/" + path, content});
        item.Set(key, json::Value::String(kind == "rewrite" ? path.substr(10)
                                                            : path));
        Erase(&item, kind == "map"       ? "item"
                     : kind == "rewrite" ? "items"
                                         : "script");
      }
      list.Push(item);
    }
    doc->Set("list", list);
    Erase(doc, "rules");
    entries.push_back({RulePath(kind), json::Serialize(*doc)});
  }
  auto receipt = json::Value::Object();
  receipt.Set("version",
              json::Value::Integer(static_cast<int64_t>(version_.load() + 1)));
  entries.push_back({root_ + "/.native-state.json", json::Serialize(receipt)});
  entries.push_back(
      {root_ + "/.aquascope/config.cnf", json::Serialize(config_)});
  // Validate using the candidate's inline values before publishing anything.
  interceptors::InterceptorChain validation;
  RuleEngine validator(root_, &validation);
  // Validate `source`, not `candidate`: normalization already replaced inline
  // map/rewrite/script payloads with sidecar references whose files are written
  // further down, so validating the normalized form would read missing files.
  // Loaders therefore accept both shapes (`list` and `rules`).
  if (!validator.Apply(source, version_ + 1, error)) return false;
  const auto tx =
      "rules-" + std::to_string(NowMs()) + "-" + std::to_string(version_ + 1);
  for (const auto& entry : entries) {
    std::error_code code;
    std::filesystem::create_directories(
        std::filesystem::path(entry.target_path).parent_path(), code);
    if (code) {
      *error = "rule_directory_create_failed";
      return false;
    }
  }
  auto prepared = storage::PrepareTransaction(root_ + "/.native-transactions",
                                              tx, version_, entries);
  if (prepared.status != storage::TxStatus::kOk) {
    *error = prepared.error;
    return false;
  }
  auto committed =
      storage::CommitTransaction(root_ + "/.native-transactions", tx);
  if (committed.status != storage::TxStatus::kOk) {
    auto rollback =
        storage::RollbackTransaction(root_ + "/.native-transactions", tx);
    *error = rollback.status == storage::TxStatus::kOk ? committed.error
                                                       : "rollback_failed";
    return false;
  }
  if (!engine_.Apply(candidate, version_ + 1, error)) return false;
  documents_ = std::move(candidate);
  ++version_;
  ConfigureProtocol();
  SyncMcpRules();
  return true;
}
void NativeBackend::SyncMcpRules() {
  auto state = mcp_rules_.State();
  for (const auto& name : {"block", "breakpoint", "map", "rewrite", "script",
                           "surge", "plugin"}) {
    auto doc = *documents_.Find(name);
    auto list = json::Value::Array();
    for (auto item : Items(doc)) {
      std::string sidecar =
          Text(item, std::string(name) == "map"       ? "itemPath"
                     : std::string(name) == "rewrite" ? "rewritePath"
                                                      : "scriptPath");
      if (!sidecar.empty()) {
        auto path = std::string(name) == "rewrite"
                        ? root_ + "/.aquascope/" + sidecar
                        : root_ + "/" + sidecar;
        std::string data;
        if (storage::ReadFileBytes(path, &data)) {
          if (std::string(name) == "script")
            item.Set("script", json::Value::String(data));
          else {
            json::Value value;
            if (json::Parse(data, &value).ok)
              item.Set(std::string(name) == "map" ? "item" : "items", value);
          }
        }
      }
      list.Push(item);
    }
    doc.Set("rules", list);
    Erase(&doc, "list");
    state.Set(name, doc);
  }
  auto filters = json::Value::Object();
  for (const auto* name : {"whitelist", "blacklist"}) {
    auto* existing = config_.Find(name);
    auto filter = existing ? *existing : json::Value::Object();
    auto values = json::Value::Array();
    for (const auto& item : Items(filter)) values.Push(item);
    filter.Set("patterns", values);
    Erase(&filter, "list");
    filters.Set(name, filter);
  }
  state.Set("host_filters", filters);
  mcp_rules_.LoadState(state);
  mcp_rules_.set_revision(version_.load());
}
mcp::McpCallResult NativeBackend::CallMcp(const std::string& name,
                                          const std::string& arguments) {
  json::Value parsed_arguments;
  if (!json::Parse(arguments.empty() ? "{}" : arguments, &parsed_arguments).ok) {
    mcp::McpCallResult invalid;
    invalid.error = "invalid_arguments";
    return invalid;
  }
  const bool needs_confirmation = mcp::ToolRequiresConfirmation(name);
  if (needs_confirmation &&
      !Boolean(parsed_arguments, "confirm", false)) {
    mcp::McpCallResult confirmation;
    confirmation.ok = false;
    confirmation.error = "confirmation_required";
    return confirmation;
  }
  const auto* mcp_preferences = preferences_.Find("nativeMcp");
  mcp_context_.redact_content =
      mcp_preferences != nullptr
          ? Boolean(*mcp_preferences, "redactContent",
                    Boolean(preferences_, "mcpRedactEnabled", true))
          : Boolean(preferences_, "mcpRedactEnabled", true);
  auto protect_result = [this](mcp::McpCallResult result) {
    if (result.ok && mcp_context_.redact_content) {
      static const std::vector<std::string> kSensitiveKeys = {
          "authorization", "cookie", "set-cookie", "proxy-authorization",
          "x-api-key", "api-key", "apikey", "token", "access_token",
          "refresh_token", "secret", "password", "private_key"};
      result.result_json =
          mcp::RedactJsonPayload(result.result_json, kSensitiveKeys);
    }
    return result;
  };
  if (name == "toggle_recording" || name == "set_system_proxy" ||
      name == "send_request" || name == "replay_flow" ||
      name == "get_proxy_status" || name == "list_flows" ||
      name == "search_flows" || name == "get_flow_detail" ||
      name == "get_flow_body" || name == "get_flow_messages" ||
      name == "generate_code")
    return protect_result(mcp::DispatchTool(name, arguments, mcp_context_));
  std::lock_guard<std::recursive_mutex> lock(control_);
  if (closed_.load()) {
    mcp::McpCallResult result;
    result.error = "runtime_closed";
    return result;
  }
  auto before = mcp_rules_.State();
  auto config_before = config_;
  auto favorites_before = favorites_;
  const uint64_t before_revision = version_.load();
  auto result = mcp::DispatchTool(name, arguments, mcp_context_);
  auto after = mcp_rules_.State();
  if (result.ok && json::Serialize(before) != json::Serialize(after)) {
    auto candidate = documents_;
    // Every rule kind the MCP surface can write must be copied back into the
    // document snapshot, otherwise a successful tool call is reported as
    // committed while the engine keeps the previous tables.
    for (const auto& kind : {"block", "breakpoint", "map", "rewrite", "script",
                             "surge", "plugin"})
      candidate.Set(kind, *after.Find(kind));
    const auto* filters = after.Find("host_filters");
    if (filters)
      for (const auto& pair : filters->object) {
        auto value = pair.second;
        const auto* patterns = value.Find("patterns");
        value.Set("list", patterns ? *patterns : json::Value::Array());
        Erase(&value, "patterns");
        config_.Set(pair.first, value);
      }
    std::string error;
    if (!CommitDocuments(candidate, &error)) {
      config_ = config_before;
      mcp_rules_.LoadState(before);
      result.ok = false;
      result.error = error;
    }
  }
  if (result.ok && name == "add_favorite") {
    std::string error;
    if (!favorites_.Save(root_ + "/favorites.json", &error)) {
      favorites_ = std::move(favorites_before);
      result.ok = false;
      result.error = error;
    }
  }
  if (mcp::IsRuleTool(name)) {
    const int64_t revision = static_cast<int64_t>(
        result.ok && version_.load() > before_revision
            ? version_.load()
            : static_cast<uint64_t>(mcp_rules_.revision()));
    result = mcp::AnnotateRuleResult(std::move(result), revision);
  }
  return protect_result(result);
}
script::RemoteFetchOutcome NativeBackend::FetchRemoteScript(
    const std::string& url) {
  script::RemoteFetchOutcome outcome;
  if (!script::IsFetchableRemoteScriptUrl(url)) {
    outcome.error = "remote_source_insecure";
    return outcome;
  }
  tools::HttpSpec spec;
  spec.url = url;
  spec.timeout_ms = script::kRemoteScriptTimeoutMs;
  // Rule scripts are shared artifacts: never let a URL probe loopback, private
  // ranges or cloud metadata, and never follow a redirect out of https.
  spec.scope = tools::OutboundScope::kPublicOnly;
  spec.max_body_bytes = script::kMaxRemoteScriptBytes;
  spec.follow_redirects = false;
  spec.ca_directory = ca_directory_;
  spec.ca_pem = upstream_ca_pem_;
  const tools::HttpOutcome result = tools::ExecuteHttp(spec);
  if (!result.ok || result.status < 200 || result.status > 299) {
    // Keep one stable token: transport details would leak target internals into
    // a rule document and the UI error map has no per-transport message.
    outcome.error = "remote_source_unavailable";
    return outcome;
  }
  if (result.body.size() > script::kMaxRemoteScriptBytes) {
    outcome.error = "remote_source_limit";
    return outcome;
  }
  outcome.ok = true;
  outcome.content = result.body;
  return outcome;
}

void NativeBackend::SavePreferences() {
  if (closed_.load()) throw std::runtime_error("runtime_closed");
  const std::string serialized = json::Serialize(preferences_);
  // Presentation saves arrive on every tap of "save"; skip the replace when
  // the file already carries exactly these bytes.
  std::string existing;
  if (storage::ReadFileBytes(root_ + "/ui_config.json", &existing) &&
      existing == serialized)
    return;
  if (!storage::AtomicWriteFile(root_ + "/ui_config.json", serialized, false)
           .ok())
    throw std::runtime_error("preference_write_failed");
}
bool NativeBackend::StartMcp() {
  if (closed_.load()) return false;
  auto* settings = preferences_.Find("nativeMcp");
  if (!settings) {
    auto value = json::Value::Object();
    value.Set("token", json::Value::String(Token()));
    value.Set("port", json::Value::Integer(9127));
    preferences_.Set("nativeMcp", value);
    settings = preferences_.Find("nativeMcp");
  }
  if (Text(*settings, "token").empty())
    settings->Set("token", json::Value::String(Token()));
  SavePreferences();
  mcp::AuthConfig auth;
  auth.required = true;
  auth.token = Text(*settings, "token");
  std::string error;
  // The MCP API exposes captured bodies and mutation tools. Ignore legacy
  // preferences that requested all interfaces: only the device loopback is a
  // supported trust boundary. Remote access requires an explicit, separately
  // hardened tunnel rather than binding to every Wi-Fi/VPN interface.
  return mcp_.Start("127.0.0.1",
                    static_cast<uint16_t>(Number(*settings, "port", 9127)),
                    auth, &mcp_context_, &error);
}
void NativeBackend::Audit(const std::string& name, bool ok) {
  std::lock_guard<std::mutex> lock(audit_mutex_);
  auto event = json::Value::Object();
  event.Set("timeMs", json::Value::Integer(NowMs()));
  event.Set("tool", json::Value::String(name));
  event.Set("ok", json::Value::Bool(ok));
  const auto* tool = mcp::FindTool(name);
  event.Set("destructive", json::Value::Bool(tool && tool->destructive));
  const auto path = root_ + "/mcp-audit.jsonl";
  std::error_code ec;
  if (std::filesystem::exists(path, ec) &&
      std::filesystem::file_size(path, ec) > 2u * 1024u * 1024u) {
    std::filesystem::remove(path + ".1", ec);
    std::filesystem::rename(path, path + ".1", ec);
  }
  std::ofstream file(path, std::ios::app | std::ios::binary);
  file << json::Serialize(event) << '\n';
}
DispatchResult NativeBackend::Handle(const std::string& method,
                                     const std::string& payload) {
  try {
    if (closed_.load()) throw std::runtime_error("runtime_closed");
    if (method == "bindPlatform") {
      std::shared_ptr<PlatformListenerRegistration> detached;
      {
        std::lock_guard<std::mutex> lock(platform_mutex_);
        platform_bound_ = payload == "true";
        if (!platform_bound_) detached = std::move(platform_listener_);
      }
      detached.reset();
      return {true, false, "true", ""};
    }
    if (method == "platformState") {
      const auto receipt = Parse(payload);
      {
        std::lock_guard<std::mutex> lock(platform_mutex_);
        vpn_running_ = Boolean(receipt, "running");
        const auto id = static_cast<uint64_t>(Number(receipt, "id", 0));
        if (id == platform_request_) {
          platform_receipt_ = id;
          platform_error_ = Text(receipt, "error");
        }
      }
      platform_changed_.notify_all();
      return {true, false, "true", ""};
    }
    return services_->Handle(method, payload);
  } catch (const std::exception& e) {
    DispatchResult result;
    result.error = e.what();
    return result;
  }
}
}  // namespace aquascope::runtime
