#include "core_runtime.h"

#include <chrono>

namespace aquascope::runtime {

const char* TakeoverStateString(TakeoverState state) {
  switch (state) {
    case TakeoverState::kIdle:
      return "idle";
    case TakeoverState::kRunningSteps:
      return "running_steps";
    case TakeoverState::kRunning:
      return "running";
    case TakeoverState::kFailed:
      return "failed";
    case TakeoverState::kRolledBack:
      return "rolled_back";
    case TakeoverState::kRollbackFailed:
      return "rollback_failed";
    default:
      return "unknown";
  }
}

CoreRuntimeTakeover::CoreRuntimeTakeover(TakeoverHooks hooks)
    : hooks_(std::move(hooks)) {}

int64_t CoreRuntimeTakeover::Now() const {
  if (hooks_.now_ms) {
    return hooks_.now_ms();
  }
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

bool CoreRuntimeTakeover::RunStep(
    const std::string& name, const std::function<bool(std::string*)>& hook,
    TakeoverResult* result) {
  StepReceipt receipt;
  receipt.step = name;
  receipt.started_ms = Now();
  std::string error;
  const bool ok = hook ? hook(&error) : true;
  receipt.ok = ok;
  receipt.error = error;
  receipt.finished_ms = Now();
  result->steps.push_back(std::move(receipt));
  if (!ok) {
    Fail(result, error.empty() ? name + "_failed" : error);
    return false;
  }
  return CheckExclusivity(result, name);
}

bool CoreRuntimeTakeover::CheckExclusivity(TakeoverResult* result,
                                           const std::string& step) {
  if (hooks_.old_core_active && hooks_.old_core_active()) {
    result->dual_traffic = true;
    Fail(result, "dual_traffic:" + step);
    return false;
  }
  if (hooks_.old_writer_active && hooks_.old_writer_active()) {
    result->dual_write = true;
    Fail(result, "dual_write:" + step);
    return false;
  }
  return true;
}

void CoreRuntimeTakeover::Fail(TakeoverResult* result,
                               const std::string& error) {
  result->error = error;
  error_ = error;
  bool rollback_ok = true;
  if (hooks_.rollback) {
    rollback_ok = hooks_.rollback();
  }
  result->rollback_ok = rollback_ok;
  state_ = rollback_ok ? TakeoverState::kRolledBack
                       : TakeoverState::kRollbackFailed;
  result->state = state_;
  result->running = false;
  result->busy = false;
}

TakeoverResult CoreRuntimeTakeover::Run(uint64_t local_epoch,
                                       uint64_t remote_epoch) {
  TakeoverResult result;
  error_.clear();
  state_ = TakeoverState::kRunningSteps;
  result.state = state_;
  result.busy = true;

  if (local_epoch != remote_epoch) {
    Fail(&result, "config_conflict");
    return result;
  }

  if (!RunStep("stop_accepting", hooks_.stop_accepting, &result)) {
    return result;
  }
  if (!RunStep("drain", hooks_.drain, &result)) {
    return result;
  }
  if (!RunStep("close_writers", hooks_.close_writers, &result)) {
    return result;
  }
  const uint64_t next_epoch = local_epoch + 1;
  const std::function<bool(std::string*)> acquire =
      [this, next_epoch](std::string* error) {
        return hooks_.acquire_lease ? hooks_.acquire_lease(next_epoch, error)
                                    : false;
      };
  if (!RunStep("acquire_lease", acquire, &result)) {
    return result;
  }
  if (!RunStep("load_data", hooks_.load_data, &result)) {
    return result;
  }
  if (!RunStep("start_core", hooks_.start_core, &result)) {
    return result;
  }
  if (!RunStep("confirm", hooks_.confirm, &result)) {
    return result;
  }

  state_ = TakeoverState::kRunning;
  applied_version_ = next_epoch;
  result.state = state_;
  result.running = true;
  result.busy = false;
  result.applied_version = applied_version_;
  return result;
}

}  // namespace aquascope::runtime