#ifndef AQUASCOPE_REMOTE_REMOTE_H
#define AQUASCOPE_REMOTE_REMOTE_H

#include <functional>
#include <string>
#include <vector>

#include "../runtime/write_coordinator.h"
#include "../storage/json_value.h"
#include "../tools/http_client.h"

namespace aquascope::remote {

struct RemoteDevice {
  std::string host;
  uint16_t port = 0;
  std::string os;
  std::string hostname;
  bool ip_proxy = false;
  bool connected = false;
  std::string Identification() const;
};

struct RemoteConnectResult {
  bool ok = false;
  std::string error;
  RemoteDevice device;
};

struct SyncItemResult {
  std::string name;
  bool ok = false;
  bool conflict = false;
  std::string error;
};

struct SyncSelection {
  bool whitelist = true;
  bool blacklist = true;
  bool rewrite = true;
  bool scripts = true;
};

struct SyncReport {
  bool ok = false;
  std::string error;
  std::vector<SyncItemResult> items;
};

struct ShareResult {
  bool ok = false;
  std::string error;
  int batches = 0;
};

class RemoteManager {
 public:
  using Executor = std::function<tools::HttpOutcome(const tools::HttpSpec&)>;

  explicit RemoteManager(Executor executor = nullptr);
  RemoteManager(Executor executor, std::function<bool(const std::string&,
                                                      const json::Value&)>
                                     apply_config);

  RemoteConnectResult Connect(const std::string& host, uint16_t port);
  RemoteConnectResult ConnectUri(const std::string& uri);
  void Disconnect();
  bool Remove(const std::string& host, uint16_t port);
  bool AllowReconnect(const std::string& host, uint16_t port);
  bool IsRemoved(const std::string& host, uint16_t port) const;

  void SetWriteCoordinator(runtime::WriteCoordinator* coordinator);

  std::vector<RemoteDevice> List() const;
  bool current(RemoteDevice* out) const;

  bool FetchConfig(json::Value* out, std::string* error);
  SyncReport SyncConfig(const json::Value& config,
                        const SyncSelection& selection, uint64_t local_epoch,
                        uint64_t remote_epoch);

  ShareResult ShareHistory(const json::Value& payload);
  ShareResult ShareEntries(const std::vector<json::Value>& entries,
                           const std::string& history_name,
                           int batch_size = 50);

 private:
  std::string Endpoint(const std::string& path) const;
  tools::HttpOutcome Request(const std::string& method,
                             const std::string& path,
                             const std::string& body) const;
  void Remember(RemoteDevice device);

  Executor executor_;
  std::function<bool(const std::string&, const json::Value&)> apply_config_;
  std::vector<RemoteDevice> devices_;
  std::vector<std::string> removed_;
  RemoteDevice current_;
  runtime::WriteCoordinator* coordinator_ = nullptr;
  bool connected_ = false;
};

}  // namespace aquascope::remote

#endif