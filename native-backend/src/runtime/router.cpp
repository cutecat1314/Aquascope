#include "router.h"

#include <algorithm>
#include <mutex>

#include "../storage/json_value.h"

namespace aquascope::runtime {
namespace {

const std::vector<UiMethodInfo> kMethods = {
    {"getSnapshot", "none", "plain", "ordinary", ""},
    {"setCapture", "bool", "bool", "ordinary", ""},
    {"clear", "none", "bool", "ordinary", ""},
    {"getDetail", "string", "plain", "ordinary", "releaseDetail"},
    {"getJsonDocument", "json_string", "plain", "ordinary", "releaseDetail"},
    {"getBody", "json_string", "plain", "ordinary", "releaseDetail"},
    {"getFrames", "json_string", "plain", "ordinary", "releaseDetail"},
    {"exportBody", "json_string", "plain", "system_interaction", ""},
    {"exportHar", "json_string", "json_string", "system_interaction", ""},
    {"releaseDetail", "string", "bool", "ordinary", ""},
    {"releaseLibrary", "string", "bool", "ordinary", ""},
    {"copyText", "string", "bool", "ordinary", ""},
    {"runTool", "json_string", "json_string", "ordinary", ""},
    {"structure", "json_string", "json_string", "ordinary", ""},
    {"editor", "json_string", "json_string", "ordinary", ""},
    {"saveNativeImage", "bytes", "plain", "system_interaction", ""},
    {"releaseAdvanced", "string", "bool", "ordinary", ""},
    {"getConfig", "none", "json_string", "ordinary", "releaseLibrary"},
    {"setConfig", "json_string", "json_string", "ordinary", ""},
    {"openFeature", "string", "plain", "ordinary", ""},
    {"openSection", "string", "plain", "ordinary", ""},
    {"openRequest", "string", "plain", "ordinary", ""},
    {"copyUrl", "string", "bool", "ordinary", ""},
};

bool IsJsonInput(const std::string& kind) { return kind == "json_string"; }

DispatchResult Failure(const std::string& error) {
  DispatchResult result;
  result.ok = false;
  result.error = error;
  return result;
}

}  // namespace

const std::vector<UiMethodInfo>& UiMethods() { return kMethods; }

const UiMethodInfo* FindUiMethod(const std::string& method) {
  for (const auto& item : kMethods) {
    if (item.method == method) {
      return &item;
    }
  }
  return nullptr;
}

bool IsNavigationMethod(const std::string& method) {
  return method == "openFeature" || method == "openSection" ||
         method == "openRequest";
}

BudgetClass ClassifyBudget(const std::string& timeout_class) {
  if (timeout_class == "compute") {
    return BudgetClass::kCompute;
  }
  if (timeout_class == "network") {
    return BudgetClass::kNetwork;
  }
  if (timeout_class == "system_interaction") {
    return BudgetClass::kSystemInteraction;
  }
  return BudgetClass::kOrdinary;
}

const char* BudgetClassName(BudgetClass budget) {
  switch (budget) {
    case BudgetClass::kCompute:
      return "compute";
    case BudgetClass::kNetwork:
      return "network";
    case BudgetClass::kSystemInteraction:
      return "system_interaction";
    default:
      return "ordinary";
  }
}

OperationSnapshot* OperationManager::Find(uint64_t operation_id) {
  for (auto& operation : operations_) {
    if (operation.operation_id == operation_id) {
      return &operation;
    }
  }
  return nullptr;
}

uint64_t OperationManager::Begin(const std::string& method, BudgetClass budget,
                                 int64_t now_ms, int64_t budget_ms) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot operation;
  operation.operation_id = next_id_++;
  operation.method = method;
  operation.budget = budget;
  operation.budget_ms = budget_ms > 0 ? budget_ms : kDefaultBudgetMs;
  operation.started_ms = now_ms;
  operation.epoch = epoch_;
  operations_.push_back(operation);
  return operation.operation_id;
}

bool OperationManager::Submit(uint64_t operation_id, const std::string& output) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot* operation = Find(operation_id);
  if (operation == nullptr || operation->state != OperationState::kPending) {
    return false;
  }
  operation->state = OperationState::kSucceeded;
  operation->submitted = true;
  operation->output = output;
  return true;
}

bool OperationManager::Fail(uint64_t operation_id, const std::string& error) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot* operation = Find(operation_id);
  if (operation == nullptr || operation->state != OperationState::kPending) {
    return false;
  }
  operation->state = OperationState::kFailed;
  operation->error = error;
  return true;
}

bool OperationManager::Cancel(uint64_t operation_id) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot* operation = Find(operation_id);
  if (operation == nullptr || operation->state != OperationState::kPending) {
    return false;
  }
  operation->state = OperationState::kCancelled;
  operation->cancel_requested = true;
  return true;
}

bool OperationManager::Pause(uint64_t operation_id, int64_t now_ms) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot* operation = Find(operation_id);
  if (operation == nullptr || operation->state != OperationState::kPending ||
      operation->pause_started_ms >= 0) {
    return false;
  }
  operation->pause_started_ms = now_ms;
  return true;
}

bool OperationManager::Resume(uint64_t operation_id, int64_t now_ms) {
  std::lock_guard<std::mutex> guard(mutex_);
  OperationSnapshot* operation = Find(operation_id);
  if (operation == nullptr || operation->state != OperationState::kPending ||
      operation->pause_started_ms < 0) {
    return false;
  }
  if (now_ms > operation->pause_started_ms) {
    operation->paused_ms += now_ms - operation->pause_started_ms;
  }
  operation->pause_started_ms = -1;
  return true;
}

bool OperationManager::Snapshot(uint64_t operation_id,
                                OperationSnapshot* out) const {
  std::lock_guard<std::mutex> guard(mutex_);
  for (const auto& operation : operations_) {
    if (operation.operation_id == operation_id) {
      if (out != nullptr) {
        *out = operation;
      }
      return true;
    }
  }
  return false;
}

int64_t OperationManager::RemainingMs(uint64_t operation_id,
                                      int64_t now_ms) const {
  std::lock_guard<std::mutex> guard(mutex_);
  for (const auto& operation : operations_) {
    if (operation.operation_id != operation_id) {
      continue;
    }
    const int64_t effective_now =
        operation.pause_started_ms >= 0 ? operation.pause_started_ms : now_ms;
    const int64_t elapsed =
        effective_now - operation.started_ms - operation.paused_ms;
    return std::max<int64_t>(0, operation.budget_ms - elapsed);
  }
  return 0;
}

int OperationManager::Expire(int64_t now_ms) {
  std::lock_guard<std::mutex> guard(mutex_);
  int expired = 0;
  for (auto& operation : operations_) {
    if (operation.state != OperationState::kPending) {
      continue;
    }
    if (RemainingMsLocked(operation, now_ms) > 0) {
      continue;
    }
    operation.state = OperationState::kTimedOut;
    operation.cancel_requested = true;
    operation.error = "operation_timeout";
    ++expired;
  }
  return expired;
}

int64_t OperationManager::RemainingMsLocked(const OperationSnapshot& operation,
                                            int64_t now_ms) {
  const int64_t effective_now =
      operation.pause_started_ms >= 0 ? operation.pause_started_ms : now_ms;
  const int64_t elapsed =
      effective_now - operation.started_ms - operation.paused_ms;
  return operation.budget_ms - elapsed;
}

BackendRouter::BackendRouter(DispatchHandler handler)
    : handler_(std::move(handler)) {}

void BackendRouter::SetHandler(DispatchHandler handler) {
  handler_ = std::move(handler);
}

void BackendRouter::SetAllowFallback(bool allow) { allow_fallback_ = allow; }

DispatchResult BackendRouter::Dispatch(const DispatchRequest& request,
                                       int64_t now_ms) {
  const UiMethodInfo* method = FindUiMethod(request.method);
  if (method == nullptr) {
    return Failure("unknown_method");
  }
  if (IsNavigationMethod(request.method)) {
    if (!allow_fallback_) {
      return Failure("native_route_required");
    }
    DispatchResult result;
    result.ok = true;
    result.navigation = true;
    return result;
  }
  if (method->input_kind == "none") {
    if (!request.payload.empty()) {
      return Failure("invalid_arguments");
    }
  } else if (method->input_kind == "bool") {
    if (request.payload != "true" && request.payload != "false") {
      return Failure("invalid_arguments");
    }
  } else if (IsJsonInput(method->input_kind)) {
    json::Value document;
    if (!json::Parse(request.payload, &document).ok) {
      return Failure("invalid_json_arguments");
    }
  } else if (method->input_kind == "bytes") {
    if (request.payload.empty() || request.payload.size() > 4u * 1024u * 1024u) {
      return Failure("invalid_arguments");
    }
  }
  if (!handler_) {
    return Failure("route_unavailable");
  }
  return handler_(request.method, request.payload);
}

const char* RuntimeStateString(RuntimeState state) {
  switch (state) {
    case RuntimeState::kBooting:
      return "booting";
    case RuntimeState::kReady:
      return "ready";
    case RuntimeState::kFailed:
      return "failed";
    case RuntimeState::kQuiescing:
      return "quiescing";
    case RuntimeState::kDisposed:
      return "disposed";
    default:
      return "unknown";
  }
}

bool CoreRuntime::Ready() {
  if (state_ != RuntimeState::kBooting) {
    return false;
  }
  state_ = RuntimeState::kReady;
  error_.clear();
  return true;
}

bool CoreRuntime::Fail(const std::string& error) {
  if (state_ != RuntimeState::kBooting && state_ != RuntimeState::kReady) {
    return false;
  }
  state_ = RuntimeState::kFailed;
  error_ = error;
  return true;
}

bool CoreRuntime::BeginQuiesce() {
  if (state_ != RuntimeState::kReady) {
    return false;
  }
  state_ = RuntimeState::kQuiescing;
  return true;
}

bool CoreRuntime::Disposed() {
  if (state_ != RuntimeState::kQuiescing) {
    return false;
  }
  state_ = RuntimeState::kDisposed;
  return true;
}

bool CoreRuntime::running() const { return state_ == RuntimeState::kReady; }

bool CoreRuntime::busy() const {
  return state_ == RuntimeState::kBooting || state_ == RuntimeState::kQuiescing;
}

}  // namespace aquascope::runtime