#include "router.h"

#include <cstdio>
#include <string>

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

void TestMethodTable() {
  using aquascope::runtime::FindUiMethod;
  Check(aquascope::runtime::UiMethods().size() == 23, "router method count");
  const auto* detail = FindUiMethod("getDetail");
  Check(detail != nullptr && detail->input_kind == "string" &&
            detail->release_method == "releaseDetail",
        "router getDetail contract");
  const auto* export_har = FindUiMethod("exportHar");
  Check(export_har != nullptr &&
            export_har->timeout_class == "system_interaction",
        "router exportHar system interaction");
  Check(FindUiMethod("missing") == nullptr, "router unknown method lookup");
  Check(aquascope::runtime::IsNavigationMethod("openFeature"),
        "router navigation method");
  Check(!aquascope::runtime::IsNavigationMethod("getSnapshot"),
        "router non-navigation method");
}

void TestDispatch() {
  using aquascope::runtime::BackendRouter;
  using aquascope::runtime::DispatchRequest;
  using aquascope::runtime::DispatchResult;

  BackendRouter router;
  DispatchRequest request;
  request.method = "missing";
  auto result = router.Dispatch(request, 0);
  Check(!result.ok && result.error == "unknown_method",
        "router unknown method rejected");

  request.method = "setCapture";
  request.payload = "not-bool";
  result = router.Dispatch(request, 0);
  Check(!result.ok && result.error == "invalid_arguments",
        "router bool input rejected");

  request.method = "runTool";
  request.payload = "{broken";
  result = router.Dispatch(request, 0);
  Check(!result.ok && result.error == "invalid_json_arguments",
        "router json input rejected");

  request.method = "getSnapshot";
  request.payload.clear();
  result = router.Dispatch(request, 0);
  Check(!result.ok && result.error == "route_unavailable",
        "router unbound handler explicit");

  BackendRouter with_handler([](const std::string& method,
                                const std::string& payload) {
    DispatchResult output;
    output.ok = true;
    output.output = method + ":" + payload;
    return output;
  });
  result = with_handler.Dispatch(request, 0);
  Check(result.ok && result.output == "getSnapshot:", "router handler dispatch");

  DispatchRequest navigation;
  navigation.method = "openFeature";
  navigation.payload = "toolbox";
  result = with_handler.Dispatch(navigation, 0);
  Check(result.ok && result.navigation, "router navigation flag");
  with_handler.SetAllowFallback(false);
  result = with_handler.Dispatch(navigation, 0);
  Check(!result.ok && result.error == "native_route_required",
        "router navigation requires native route");
}

void TestOperationManager() {
  using aquascope::runtime::BudgetClass;
  using aquascope::runtime::OperationManager;
  using aquascope::runtime::OperationSnapshot;
  using aquascope::runtime::OperationState;

  OperationManager operations;
  const uint64_t id = operations.Begin("getDetail", BudgetClass::kOrdinary, 1000);
  OperationSnapshot snapshot;
  Check(operations.Snapshot(id, &snapshot), "router operation snapshot");
  Check(snapshot.state == OperationState::kPending, "router operation pending");
  Check(operations.RemainingMs(id, 1000) == 45000, "router default budget");
  Check(operations.Begin("getDetail", BudgetClass::kCompute, 1000, 100) != 0,
        "router shorter budget accepted");

  const uint64_t interaction =
      operations.Begin("exportHar", BudgetClass::kSystemInteraction, 2000);
  Check(operations.Pause(interaction, 3000), "router interaction pauses");
  Check(operations.RemainingMs(interaction, 10000) == 44000,
        "router paused budget frozen");
  Check(operations.Resume(interaction, 20000), "router interaction resumes");
  Check(operations.RemainingMs(interaction, 21000) == 43000,
        "router paused time excluded");

  const uint64_t expire_id =
      operations.Begin("getSnapshot", BudgetClass::kOrdinary, 30000, 50);
  Check(operations.Expire(30300) >= 1, "router expire triggers");
  operations.Snapshot(expire_id, &snapshot);
  Check(snapshot.state == OperationState::kTimedOut,
        "router expired operation timed out");
  Check(snapshot.cancel_requested, "router timeout cancels bottom task");

  const uint64_t submit_id =
      operations.Begin("getBody", BudgetClass::kNetwork, 40000);
  Check(operations.Submit(submit_id, "{\"ok\":true}"),
        "router operation submits");
  Check(!operations.Submit(submit_id, "again"),
        "router duplicate submit rejected");
  operations.Snapshot(submit_id, &snapshot);
  Check(snapshot.state == OperationState::kSucceeded &&
            snapshot.output == "{\"ok\":true}",
        "router result retained after submit");

  const uint64_t cancel_id =
      operations.Begin("exportBody", BudgetClass::kSystemInteraction, 50000);
  Check(operations.Cancel(cancel_id), "router cancel accepted");
  Check(!operations.Submit(cancel_id, "ignored"),
        "router cancelled operation cannot submit");
  operations.Snapshot(cancel_id, &snapshot);
  Check(snapshot.state == OperationState::kCancelled &&
            snapshot.cancel_requested,
        "router cancel state");
}

void TestCoreRuntime() {
  using aquascope::runtime::CoreRuntime;
  using aquascope::runtime::RuntimeState;

  CoreRuntime runtime;
  Check(runtime.state() == RuntimeState::kBooting, "runtime booting");
  Check(runtime.busy(), "runtime busy while booting");
  Check(runtime.Ready(), "runtime ready");
  Check(runtime.running(), "runtime running after ready");
  Check(runtime.BeginQuiesce(), "runtime quiescing");
  Check(runtime.busy() && !runtime.running(), "runtime busy while quiescing");
  Check(runtime.Disposed(), "runtime disposed");
  Check(runtime.state() == RuntimeState::kDisposed, "runtime disposed state");
  Check(!runtime.Ready(), "runtime cannot ready after dispose");

  CoreRuntime failed;
  Check(failed.Fail("init_failed"), "runtime failure recorded");
  Check(failed.state() == RuntimeState::kFailed, "runtime failed state");
  Check(failed.error() == "init_failed", "runtime failure message");
  Check(!failed.Ready(), "runtime failed cannot ready");
  Check(std::string(aquascope::runtime::RuntimeStateString(
            RuntimeState::kFailed)) == "failed",
        "runtime state string");
}

}  // namespace

int main() {
  TestMethodTable();
  TestDispatch();
  TestOperationManager();
  TestCoreRuntime();
  if (g_failures != 0) {
    std::fprintf(stderr, "%d router check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("Router checks passed\n");
  return 0;
}