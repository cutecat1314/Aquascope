#include "remote.h"

#include <algorithm>

namespace aquascope::remote {
namespace {

constexpr std::size_t kMaxDevices = 5;

uint64_t QueryNumber(const std::string& uri, const std::string& key) {
  const std::size_t position = uri.find(key + "=");
  if (position == std::string::npos) {
    return 0;
  }
  std::size_t begin = position + key.size() + 1;
  std::size_t end = begin;
  while (end < uri.size() && uri[end] != '&' && uri[end] != '#') {
    ++end;
  }
  uint64_t value = 0;
  for (std::size_t index = begin; index < end; ++index) {
    if (uri[index] < '0' || uri[index] > '9') {
      return 0;
    }
    value = value * 10 + static_cast<uint64_t>(uri[index] - '0');
  }
  return value;
}

std::string QueryText(const std::string& uri, const std::string& key) {
  const std::size_t position = uri.find(key + "=");
  if (position == std::string::npos) {
    return {};
  }
  std::size_t begin = position + key.size() + 1;
  std::size_t end = begin;
  while (end < uri.size() && uri[end] != '&' && uri[end] != '#') {
    ++end;
  }
  return uri.substr(begin, end - begin);
}

std::string Header(const std::vector<aquascope::http1::Header>& headers,
                   const std::string& name) {
  const auto values = aquascope::http1::HeaderValues(headers, name);
  return values.empty() ? std::string() : values.front();
}

}  // namespace

std::string RemoteDevice::Identification() const {
  return host + ":" + std::to_string(port);
}

RemoteManager::RemoteManager(Executor executor)
    : executor_(std::move(executor)) {}

RemoteManager::RemoteManager(
    Executor executor,
    std::function<bool(const std::string&, const json::Value&)> apply_config)
    : executor_(std::move(executor)), apply_config_(std::move(apply_config)) {}

std::string RemoteManager::Endpoint(const std::string& path) const {
  if (current_.host.empty() || current_.port == 0) {
    return {};
  }
  return "http://" + current_.host + ":" + std::to_string(current_.port) + path;
}

tools::HttpOutcome RemoteManager::Request(const std::string& method,
                                          const std::string& path,
                                          const std::string& body) const {
  tools::HttpSpec spec;
  // Remote devices are discovered on the local network by design.
  spec.scope = tools::OutboundScope::kLocalNetwork;
  spec.method = method;
  spec.url = Endpoint(path);
  spec.body = body;
  spec.timeout_ms = 3000;
  if (!body.empty()) {
    spec.headers.push_back({"Content-Type", "application/json"});
  }
  if (executor_) {
    return executor_(spec);
  }
  return tools::ExecuteHttp(spec);
}

void RemoteManager::Remember(RemoteDevice device) {
  devices_.erase(std::remove_if(devices_.begin(), devices_.end(),
                                [&device](const RemoteDevice& item) {
                                  return item.Identification() ==
                                         device.Identification();
                                }),
                 devices_.end());
  devices_.insert(devices_.begin(), std::move(device));
  if (devices_.size() > kMaxDevices) {
    devices_.resize(kMaxDevices);
  }
}

RemoteConnectResult RemoteManager::Connect(const std::string& host,
                                           uint16_t port) {
  RemoteConnectResult result;
  if (host.empty() || port == 0) {
    result.error = "invalid_remote_address";
    return result;
  }
  if (IsRemoved(host, port)) {
    result.error = "device_removed";
    return result;
  }
  current_ = RemoteDevice{};
  current_.host = host;
  current_.port = port;
  const tools::HttpOutcome outcome = Request("GET", "/ping", "");
  if (!outcome.ok) {
    result.error = outcome.error.empty() ? "remote_unreachable" : outcome.error;
    connected_ = false;
    return result;
  }
  if (outcome.body != "pong") {
    result.error = "remote_invalid_ping";
    connected_ = false;
    return result;
  }
  current_.os = Header(outcome.headers, "os");
  current_.hostname = Header(outcome.headers, "hostname");
  current_.connected = true;
  connected_ = true;
  Remember(current_);
  result.ok = true;
  result.device = current_;
  return result;
}

RemoteConnectResult RemoteManager::ConnectUri(const std::string& uri) {
  if (uri.rfind("http://", 0) == 0 || uri.rfind("https://", 0) == 0) {
    RemoteConnectResult result;
    result.error = "url_not_remote_device";
    return result;
  }
  if (uri.rfind("aquascope://connect", 0) != 0) {
    RemoteConnectResult result;
    result.error = "invalid_remote_uri";
    return result;
  }
  const std::string host = QueryText(uri, "host");
  const uint64_t port = QueryNumber(uri, "port");
  if (host.empty() || port == 0 || port > 65535) {
    RemoteConnectResult result;
    result.error = "invalid_remote_uri";
    return result;
  }
  return Connect(host, static_cast<uint16_t>(port));
}

void RemoteManager::Disconnect() {
  if (!current_.host.empty()) {
    for (auto& device : devices_) {
      if (device.Identification() == current_.Identification()) {
        device.connected = false;
      }
    }
  }
  current_.connected = false;
  connected_ = false;
}

bool RemoteManager::Remove(const std::string& host, uint16_t port) {
  const std::string id = host + ":" + std::to_string(port);
  if (std::find(removed_.begin(), removed_.end(), id) == removed_.end()) {
    removed_.push_back(id);
  }
  const auto before = devices_.size();
  devices_.erase(std::remove_if(devices_.begin(), devices_.end(),
                                [&id](const RemoteDevice& device) {
                                  return device.Identification() == id;
                                }),
                 devices_.end());
  if (current_.Identification() == id) {
    Disconnect();
  }
  return devices_.size() != before;
}

bool RemoteManager::AllowReconnect(const std::string& host, uint16_t port) {
  const std::string id = host + ":" + std::to_string(port);
  const auto position = std::find(removed_.begin(), removed_.end(), id);
  if (position == removed_.end()) {
    return false;
  }
  removed_.erase(position);
  return true;
}

bool RemoteManager::IsRemoved(const std::string& host, uint16_t port) const {
  const std::string id = host + ":" + std::to_string(port);
  return std::find(removed_.begin(), removed_.end(), id) != removed_.end();
}

std::vector<RemoteDevice> RemoteManager::List() const { return devices_; }

bool RemoteManager::current(RemoteDevice* out) const {
  if (!connected_ || current_.host.empty()) {
    return false;
  }
  if (out != nullptr) {
    *out = current_;
  }
  return true;
}

bool RemoteManager::FetchConfig(json::Value* out, std::string* error) {
  if (!connected_) {
    if (error != nullptr) {
      *error = "not_connected";
    }
    return false;
  }
  const tools::HttpOutcome outcome = Request("GET", "/config", "");
  if (!outcome.ok) {
    if (error != nullptr) {
      *error = outcome.error.empty() ? "config_fetch_failed" : outcome.error;
    }
    return false;
  }
  json::Value document;
  if (!json::Parse(outcome.body, &document).ok || !document.IsObject()) {
    if (error != nullptr) {
      *error = "config_invalid";
    }
    return false;
  }
  if (out != nullptr) {
    *out = document;
  }
  return true;
}

void RemoteManager::SetWriteCoordinator(runtime::WriteCoordinator* coordinator) {
  coordinator_ = coordinator;
}

SyncReport RemoteManager::SyncConfig(const json::Value& config,
                                     const SyncSelection& selection,
                                     uint64_t local_epoch,
                                     uint64_t remote_epoch) {
  SyncReport report;
  if (!config.IsObject()) {
    report.error = "config_invalid";
    return report;
  }
  const bool conflict = local_epoch != remote_epoch;
  bool lease_ok = true;
  runtime::WriteLease lease;
  if (coordinator_ != nullptr) {
    if (!coordinator_->ValidateEpoch(runtime::ResourceGroup::kRules, local_epoch)) {
      lease_ok = false;
      lease.error = "write_conflict";
    } else {
      lease = coordinator_->Acquire(runtime::ResourceGroup::kRules,
                                    local_epoch + 1);
      lease_ok = lease.ok;
    }
  }
  const struct {
    const char* name;
    bool selected;
  } items[] = {{"whitelist", selection.whitelist},
               {"blacklist", selection.blacklist},
               {"requestRewrites", selection.rewrite},
               {"scripts", selection.scripts}};
  for (const auto& item : items) {
    if (!item.selected) {
      continue;
    }
    SyncItemResult entry;
    entry.name = item.name;
    const json::Value* value = config.Find(item.name);
    if (value == nullptr) {
      entry.error = "config_item_missing";
      report.items.push_back(entry);
      continue;
    }
    if (conflict) {
      entry.conflict = true;
      entry.error = "config_conflict_local_kept";
      report.items.push_back(entry);
      continue;
    }
    if (!lease_ok) {
      entry.conflict = true;
      entry.error = lease.error.empty() ? "write_conflict" : lease.error;
      report.items.push_back(entry);
      continue;
    }
    if (apply_config_ && !apply_config_(item.name, *value)) {
      entry.error = "config_apply_failed";
      report.items.push_back(entry);
      continue;
    }
    entry.ok = true;
    report.items.push_back(entry);
  }
  if (coordinator_ != nullptr && lease_ok) {
    coordinator_->Release(lease);
  }
  report.ok = !report.items.empty();
  return report;
}

ShareResult RemoteManager::ShareHistory(const json::Value& payload) {
  ShareResult result;
  if (!connected_) {
    result.error = "not_connected";
    return result;
  }
  if (!payload.IsObject()) {
    result.error = "invalid_share_payload";
    return result;
  }
  const tools::HttpOutcome outcome =
      Request("POST", "/share/quick", json::Serialize(payload));
  if (!outcome.ok) {
    result.error = outcome.error.empty() ? "share_failed" : outcome.error;
    return result;
  }
  if (outcome.status != 200 || outcome.body != "ok") {
    result.error = "share_rejected";
    return result;
  }
  result.ok = true;
  result.batches = 1;
  return result;
}

ShareResult RemoteManager::ShareEntries(const std::vector<json::Value>& entries,
                                        const std::string& history_name,
                                        int batch_size) {
  ShareResult result;
  if (!connected_) {
    result.error = "not_connected";
    return result;
  }
  if (entries.empty()) {
    result.error = "share_entries_empty";
    return result;
  }
  const std::size_t size = batch_size > 0 ? static_cast<std::size_t>(batch_size)
                                          : entries.size();
  const std::size_t total = (entries.size() + size - 1) / size;
  const std::string batch_id = "remote-" + std::to_string(entries.size());
  for (std::size_t index = 0; index < total; ++index) {
    json::Value payload = json::Value::Object();
    payload.Set("shareType", json::Value::String("history"));
    payload.Set("historyName", json::Value::String(history_name));
    payload.Set("batchId", json::Value::String(batch_id));
    payload.Set("batchIndex", json::Value::Integer(static_cast<int64_t>(index + 1)));
    payload.Set("batchTotal", json::Value::Integer(static_cast<int64_t>(total)));
    json::Value batch = json::Value::Array();
    for (std::size_t position = index * size;
         position < entries.size() && position < (index + 1) * size; ++position) {
      batch.Push(entries[position]);
    }
    payload.Set("entries", batch);
    const tools::HttpOutcome outcome =
        Request("POST", "/share/quick", json::Serialize(payload));
    if (!outcome.ok || outcome.status != 200 || outcome.body != "ok") {
      result.error = outcome.error.empty() ? "share_rejected" : outcome.error;
      return result;
    }
    ++result.batches;
  }
  result.ok = true;
  return result;
}

}  // namespace aquascope::remote