#ifndef AQUASCOPE_BINDING_ENVIRONMENT_LIFETIME_H
#define AQUASCOPE_BINDING_ENVIRONMENT_LIFETIME_H

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <mutex>

#include "async_job.h"
#include "event_bridge.h"

namespace aquascope::binding {

struct CloseReport {
  bool performed = false;
  bool already_closed = false;
  uint64_t cancelled_jobs = 0;
  uint64_t released_events = 0;
  std::size_t released_bytes = 0;
};

class Environment {
 public:
  Environment(BridgeLimits limits, EventBridge::GapCallback gap_callback);
  ~Environment();

  Environment(const Environment&) = delete;
  Environment& operator=(const Environment&) = delete;

  bool Submit(const uint8_t* ptr, std::size_t len, uint64_t deadline_ms,
              JobRunner::Work work, uint64_t* job_id);
  PushStatus Publish(BridgeEvent event);
  bool IsClosed() const;
  CloseReport Close();

  JobSnapshot Job(uint64_t id) const;
  BridgeStats Stats() const;

 private:
  EventBridge bridge_;
  JobRunner jobs_;
  mutable std::mutex close_mu_;
  std::condition_variable close_cv_;
  int close_state_ = 0;
  CloseReport last_report_;
};

}  // namespace aquascope::binding

#endif