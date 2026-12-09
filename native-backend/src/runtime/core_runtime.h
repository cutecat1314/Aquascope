#ifndef AQUASCOPE_RUNTIME_CORE_RUNTIME_H
#define AQUASCOPE_RUNTIME_CORE_RUNTIME_H

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace aquascope::runtime {

enum class TakeoverState {
  kIdle = 0,
  kRunningSteps = 1,
  kRunning = 2,
  kFailed = 3,
  kRolledBack = 4,
  kRollbackFailed = 5,
};

const char* TakeoverStateString(TakeoverState state);

struct StepReceipt {
  std::string step;
  bool ok = false;
  std::string error;
  int64_t started_ms = 0;
  int64_t finished_ms = 0;
};

struct TakeoverHooks {
  std::function<bool(std::string*)> stop_accepting;
  std::function<bool(std::string*)> drain;
  std::function<bool(std::string*)> close_writers;
  std::function<bool(uint64_t epoch, std::string*)> acquire_lease;
  std::function<bool(std::string*)> load_data;
  std::function<bool(std::string*)> start_core;
  std::function<bool(std::string*)> confirm;
  std::function<bool()> rollback;
  std::function<bool()> old_core_active;
  std::function<bool()> old_writer_active;
  std::function<int64_t()> now_ms;
};

struct TakeoverResult {
  TakeoverState state = TakeoverState::kIdle;
  std::vector<StepReceipt> steps;
  bool running = false;
  bool busy = false;
  bool dual_traffic = false;
  bool dual_write = false;
  bool rollback_ok = false;
  uint64_t applied_version = 0;
  std::string error;
};

class CoreRuntimeTakeover {
 public:
  explicit CoreRuntimeTakeover(TakeoverHooks hooks);

  TakeoverResult Run(uint64_t local_epoch, uint64_t remote_epoch);
  TakeoverState state() const { return state_; }
  bool running() const { return state_ == TakeoverState::kRunning; }
  bool busy() const { return state_ == TakeoverState::kRunningSteps; }
  uint64_t applied_version() const { return applied_version_; }
  const std::string& error() const { return error_; }

 private:
  int64_t Now() const;
  bool RunStep(const std::string& name,
               const std::function<bool(std::string*)>& hook,
               TakeoverResult* result);
  bool CheckExclusivity(TakeoverResult* result, const std::string& step);
  void Fail(TakeoverResult* result, const std::string& error);

  TakeoverHooks hooks_;
  TakeoverState state_ = TakeoverState::kIdle;
  uint64_t applied_version_ = 0;
  std::string error_;
};

}  // namespace aquascope::runtime

#endif