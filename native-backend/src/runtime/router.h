#ifndef AQUASCOPE_RUNTIME_ROUTER_H
#define AQUASCOPE_RUNTIME_ROUTER_H

#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace aquascope::runtime {

struct UiMethodInfo {
  std::string method;
  std::string input_kind;
  std::string output_kind;
  std::string timeout_class;
  std::string release_method;
};

const std::vector<UiMethodInfo>& UiMethods();
const UiMethodInfo* FindUiMethod(const std::string& method);
bool IsNavigationMethod(const std::string& method);

enum class BudgetClass {
  kOrdinary = 0,
  kCompute = 1,
  kNetwork = 2,
  kSystemInteraction = 3,
};

BudgetClass ClassifyBudget(const std::string& timeout_class);
const char* BudgetClassName(BudgetClass budget);

enum class OperationState {
  kPending = 0,
  kSucceeded = 1,
  kFailed = 2,
  kCancelled = 3,
  kTimedOut = 4,
};

constexpr int64_t kDefaultBudgetMs = 45 * 1000;

struct OperationSnapshot {
  uint64_t operation_id = 0;
  std::string method;
  BudgetClass budget = BudgetClass::kOrdinary;
  OperationState state = OperationState::kPending;
  bool submitted = false;
  bool cancel_requested = false;
  int64_t budget_ms = kDefaultBudgetMs;
  int64_t started_ms = 0;
  int64_t paused_ms = 0;
  int64_t pause_started_ms = -1;
  uint64_t epoch = 0;
  std::string output;
  std::string error;
};

class OperationManager {
 public:
  uint64_t Begin(const std::string& method, BudgetClass budget, int64_t now_ms,
                 int64_t budget_ms = kDefaultBudgetMs);
  bool Submit(uint64_t operation_id, const std::string& output);
  bool Fail(uint64_t operation_id, const std::string& error);
  bool Cancel(uint64_t operation_id);
  bool Pause(uint64_t operation_id, int64_t now_ms);
  bool Resume(uint64_t operation_id, int64_t now_ms);
  bool Snapshot(uint64_t operation_id, OperationSnapshot* out) const;
  int64_t RemainingMs(uint64_t operation_id, int64_t now_ms) const;
  int Expire(int64_t now_ms);
  uint64_t epoch() const { return epoch_; }
  std::size_t Size() const { return operations_.size(); }

 private:
  OperationSnapshot* Find(uint64_t operation_id);
  static int64_t RemainingMsLocked(const OperationSnapshot& operation,
                                   int64_t now_ms);

  mutable std::mutex mutex_;
  uint64_t next_id_ = 1;
  uint64_t epoch_ = 1;
  std::vector<OperationSnapshot> operations_;
};

struct DispatchRequest {
  std::string method;
  std::string payload;
};

struct DispatchResult {
  bool ok = false;
  bool navigation = false;
  std::string output;
  std::string error;
};

using DispatchHandler =
    std::function<DispatchResult(const std::string& method,
                                 const std::string& payload)>;

class BackendRouter {
 public:
  explicit BackendRouter(DispatchHandler handler = nullptr);

  void SetHandler(DispatchHandler handler);
  void SetAllowFallback(bool allow);
  bool allow_fallback() const { return allow_fallback_; }

  DispatchResult Dispatch(const DispatchRequest& request, int64_t now_ms);
  OperationManager& operations() { return operations_; }
  const OperationManager& operations() const { return operations_; }

 private:
  DispatchHandler handler_;
  bool allow_fallback_ = true;
  OperationManager operations_;
};

enum class RuntimeState {
  kBooting = 0,
  kReady = 1,
  kFailed = 2,
  kQuiescing = 3,
  kDisposed = 4,
};

const char* RuntimeStateString(RuntimeState state);

class CoreRuntime {
 public:
  bool Ready();
  bool Fail(const std::string& error);
  bool BeginQuiesce();
  bool Disposed();

  RuntimeState state() const { return state_; }
  const std::string& error() const { return error_; }
  bool running() const;
  bool busy() const;

 private:
  RuntimeState state_ = RuntimeState::kBooting;
  std::string error_;
};

}  // namespace aquascope::runtime

#endif