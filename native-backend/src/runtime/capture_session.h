#ifndef AQUASCOPE_RUNTIME_CAPTURE_SESSION_H
#define AQUASCOPE_RUNTIME_CAPTURE_SESSION_H

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <mutex>
#include <map>
#include <set>
#include <vector>

#include "capture/body_store.h"
#include "http1/transaction.h"
#include "interceptors/chain.h"
#include "net/listener.h"
#include "query/capture_index.h"
#include "protocol.h"

namespace aquascope::json { struct Value; }

namespace aquascope::runtime {

class CaptureSession {
 public:
  CaptureSession(capture::BodyStore* bodies, query::CaptureIndex* index,
                 interceptors::InterceptorChain* chain = nullptr);
  ~CaptureSession();

  bool Start(uint16_t port, std::string* error);
  void Stop();

  void SetCapturing(bool capturing);
  bool capturing() const { return capturing_.load(); }
  bool listening() const;
  uint16_t port() const { return port_; }
  std::shared_ptr<UpstreamH2Pool> h2_pool() const {
    std::lock_guard<std::mutex> lock(options_mutex_);
    return h2_pool_;
  }
  uint64_t recorded() const { return recorded_.load(); }

  json::Value SnapshotValue() const;
  std::string Snapshot() const;
  void Configure(ProtocolOptions options);
  void Clear();
  void OnFinished(std::function<void(uint64_t)> callback){finished_=std::move(callback); }

 private:
  void Loop();
  void Record(const interceptors::Exchange& exchange);
  void ResetCaptureState();
  void Begin(const interceptors::Exchange& exchange);
  void Append(uint64_t record, uint32_t direction, const std::string& data);
  void Frame(uint64_t record, uint32_t direction, const std::string& data, uint32_t opcode);
  struct Worker { std::thread thread; std::shared_ptr<std::atomic<bool>> done; };
  std::mutex workers_mutex_;
  std::set<net::SocketHandle> active_;
  std::vector<Worker> workers_;
  mutable std::mutex options_mutex_;
  std::unique_ptr<ProtocolOptions> options_;
  std::shared_ptr<UpstreamH2Pool> h2_pool_;

  std::function<void(uint64_t)> finished_;
  capture::BodyStore* bodies_ = nullptr;
  query::CaptureIndex* index_ = nullptr;
  interceptors::InterceptorChain* chain_ = nullptr;
  interceptors::InterceptorChain owned_chain_;
  net::Listener listener_;
  std::thread thread_;
  std::atomic<bool> running_{false};
  std::atomic<bool> capturing_{true};
  std::atomic<uint64_t> recorded_{0};
  std::atomic<uint64_t> next_record_id_{1};
  uint16_t port_ = 0;
};

}  // namespace aquascope::runtime

#endif
