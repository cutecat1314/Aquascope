#ifndef AQUASCOPE_RUNTIME_NATIVE_BACKEND_H
#define AQUASCOPE_RUNTIME_NATIVE_BACKEND_H
#include <condition_variable>
#include <mutex>

#include "../interceptors/report.h"
#include "../mcp/http_server.h"
#include "../storage/transaction_store.h"
#include "../tls/cert_authority.h"
#include "app_services.h"
#include "capture_session.h"
#include "rule_engine.h"

namespace aquascope::runtime {
// One production owner, shared unchanged by N-API and host integration tests.
class NativeBackend {
 public:
  explicit NativeBackend(std::string support_root,
                         std::string ca_directory = "");
  ~NativeBackend();
  NativeBackend(const NativeBackend&) = delete;
  NativeBackend& operator=(const NativeBackend&) = delete;
  DispatchResult Handle(const std::string& method, const std::string& payload);
  mcp::McpCallResult CallMcp(const std::string& name,
                             const std::string& arguments);
  bool SetCapture(bool enabled);
  void Stop();
  std::string Editor(const std::string& payload);
  std::string Config();
  bool CommitDocuments(const json::Value& documents, std::string* error);
  uint16_t port() const { return capture_.port(); }
  uint16_t mcp_port() const { return mcp_.port(); }
  uint64_t applied_version() const { return version_; }
  query::CaptureIndex& index() { return index_; }
  std::shared_ptr<UpstreamH2Pool> h2_pool_for_test() {
    return capture_.h2_pool();
  }
  RuleEngine& rules() { return engine_; }
  const std::string& root() const { return root_; }
  struct SnapshotCounters { uint64_t rebuilds = 0; uint64_t cache_hits = 0; };
  SnapshotCounters snapshot_counters_for_test();
  bool platform_capture_for_test(bool enabled, std::string* error) {
    return PlatformCapture(enabled, error);
  }

 private:
  void PersistCapture(uint64_t id);
  std::mutex history_mutex_;
  std::string history_path_;
  std::string history_error_;
  int recovered_corrupt_bodies_ = 0;
  std::string Snapshot();
  std::mutex snapshot_mutex_;
  std::string snapshot_key_;
  std::string snapshot_cache_;
  uint64_t snapshot_rebuilds_ = 0;
  uint64_t snapshot_cache_hits_ = 0;
  bool snapshot_initialized_ = false;
  bool PlatformCapture(bool enabled, std::string* error);
  void ConfigureProtocol();
  bool CommitConfig(std::string* error);
  void LoadRules();
  void SyncMcpRules();
  bool StartMcp();
  void SavePreferences();
  std::string CertificateEditor(const json::Value& query);
  std::string HistoryEditor(const json::Value& query);
  uint64_t history_sequence_ = 0;
  void CommitCertificate(const tls::CertificateMaterial& material, bool backup);
  uint64_t certificate_sequence_ = 0;
  void Audit(const std::string& name, bool ok);
  std::string SetConfig(const std::string& id, bool enabled);
  std::string RulePath(const std::string& name) const;
  json::Value ReadDocument(const std::string& path,
                           const json::Value& fallback) const;
  std::string root_;
  std::string ca_directory_;
  struct LeaseSet;
  std::unique_ptr<LeaseSet> leases_;
  std::atomic<bool> closed_{false};
  std::recursive_mutex control_;
  std::mutex audit_mutex_;
  std::mutex platform_mutex_;
  std::condition_variable platform_changed_;
  bool platform_bound_ = false, vpn_running_ = false, platform_enabled_ = false;
  uint64_t platform_request_ = 0, platform_receipt_ = 0;
  std::string platform_error_;
  json::Value config_, preferences_, documents_;
  const std::string upstream_ca_pem_;
  std::atomic<uint64_t> version_{1};
  tls::CertificateAuthority authority_;
  interceptors::InterceptorChain chain_;
  RuleEngine engine_;
  capture::BodyStore bodies_;
  query::CaptureIndex index_;
  capture::HistoryCoordinator history_;
  capture::FavoriteStore favorites_;
  tools::ReplayManager replay_;
  CaptureSession capture_;
  mcp::RuleService mcp_rules_;
  mcp::McpContext mcp_context_;
  mcp::McpHttpServer mcp_;
  std::unique_ptr<interceptors::ReportQueue> reports_;
  std::unique_ptr<AppServices> services_;
  std::string clipboard_;
};
}  // namespace aquascope::runtime
#endif
