#include "aquascope_core.h"
#include <cstdio>
#include <cstring>

namespace {
int failures = 0;
void Check(bool ok, const char* label) {
  if (!ok) { std::fprintf(stderr, "FAIL: %s\n", label); ++failures; }
}
void CheckRetired(pp_error error) {
  Check(error.code == PP_E_ABI_RETIRED, "retired code");
  Check(std::strcmp(error.message, "abi_retired") == 0, "stable retired message");
  Check(error.detail_ref == 0, "no misleading applied reference");
}
void TestRetiredSurface(pp_core* core) {
  uint64_t version = 99;
  CheckRetired(pp_runtime_start(core, nullptr, &version));
  Check(version == 0, "start clears version");
  version = 99;
  CheckRetired(pp_runtime_reconfigure(core, nullptr, &version));
  Check(version == 0, "reconfigure clears version");
  CheckRetired(pp_runtime_stop(core, 500));
  Check(pp_runtime_state_get(core) == PP_RUNTIME_CLOSED, "never claims listening");
  version = 99;
  CheckRetired(pp_rules_apply(core, nullptr, &version));
  Check(version == 0, "rules never claim applied");
  CheckRetired(pp_breakpoint_decide(core, nullptr, nullptr));
  pp_error error{};
  Check(pp_op_begin(core, PP_OP_TOOL, 10, &error) == nullptr, "no operation handle");
  CheckRetired(error);
  pp_op_state state = PP_OP_DONE;
  version = 99;
  CheckRetired(pp_op_status(nullptr, &state, &version));
  Check(state == PP_OP_FAILED && version == 0, "no false done state");
  CheckRetired(pp_op_cancel(nullptr));
  pp_page page{99, 99, "sentinel", 99};
  CheckRetired(pp_query_records(core, nullptr, &page));
  Check(page.count == 0 && page.next_offset == 0 && page.json_utf8 == nullptr &&
        page.json_len == 0, "query clears borrowed data");
  Check(pp_body_open(core, nullptr, &error) == nullptr, "no body handle");
  CheckRetired(error);
  uint8_t untouched = 77;
  Check(pp_body_read(nullptr, &untouched, 1) == PP_E_ABI_RETIRED && untouched == 77,
        "body read returns error without touching buffer");
  pp_job* job = reinterpret_cast<pp_job*>(1);
  CheckRetired(pp_export_start(core, nullptr, &job));
  Check(job == nullptr, "export clears job");
  pp_job_status status{PP_OP_DONE, 1000, 123};
  CheckRetired(pp_job_progress(nullptr, &status));
  Check(status.state == PP_OP_FAILED && status.progress_permille == 0 &&
        status.processed_bytes == 0, "job cannot report completion");
  pp_job_outcome outcome{0, "sentinel", 123};
  CheckRetired(pp_job_result(nullptr, &outcome));
  Check(outcome.code == PP_E_ABI_RETIRED && outcome.path_utf8 == nullptr &&
        outcome.total_bytes == 0, "job clears result");
  CheckRetired(pp_job_cancel(nullptr));
  // Null output pointers and old opaque addresses are safe diagnostics only.
  CheckRetired(pp_runtime_start(core, nullptr, nullptr));
  CheckRetired(pp_runtime_reconfigure(core, nullptr, nullptr));
  CheckRetired(pp_rules_apply(core, nullptr, nullptr));
  CheckRetired(pp_query_records(core, nullptr, nullptr));
  CheckRetired(pp_export_start(core, nullptr, nullptr));
  CheckRetired(pp_op_status(nullptr, nullptr, nullptr));
  CheckRetired(pp_job_progress(nullptr, nullptr));
  CheckRetired(pp_job_result(nullptr, nullptr));
  pp_core_destroy(core);
  pp_core_destroy(core);
  pp_body_close(nullptr);
  pp_job_release(nullptr);
}
}
int main() {
  Check(PP_CORE_ABI_RETIRED == 1, "retirement declared in public header");
  Check(pp_abi_version() == PP_ABI_VERSION && (pp_abi_version() >> 16) == 2,
        "major bump rejects ABI v1 consumer");
  Check(pp_capabilities() == 0, "no feature capabilities advertised");
  Check(std::strcmp(pp_code_string(PP_E_ABI_RETIRED), "abi_retired") == 0,
        "retired error named");
  Check(std::strcmp(pp_code_string(PP_E_NOT_IMPLEMENTED), "not_implemented") == 0,
        "historical code string preserved");
  Check(std::strcmp(pp_code_string(-999), "unknown_error") == 0, "unknown error");
  pp_error error{};
  pp_core_options options{PP_CORE_OPTIONS_VERSION, "unused", "unused", 0};
  Check(pp_core_create(&options, &error) == nullptr, "create is fail closed");
  CheckRetired(error);
  Check(pp_core_create(nullptr, nullptr) == nullptr, "null create is safe");
  Check(pp_core_epoch(nullptr) == 0, "no epoch issued");
  TestRetiredSurface(nullptr);
  TestRetiredSurface(reinterpret_cast<pp_core*>(1));
  if (failures) return 1;
  std::puts("Retired core ABI contract checks passed");
  return 0;
}
