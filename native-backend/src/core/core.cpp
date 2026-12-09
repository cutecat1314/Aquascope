#include "aquascope_core.h"

// Compatibility diagnostics for the explicitly retired P0 core ABI.
// Production N-API uses C++ AppServices directly. Older consumers fail closed.
namespace {
pp_error Retired() { return {PP_E_ABI_RETIRED, "abi_retired", 0}; }
void SetRetired(pp_error* error) { if (error) *error = Retired(); }
void ClearVersion(uint64_t* version) { if (version) *version = 0; }
}

extern "C" {
uint32_t pp_abi_version(void) { return PP_ABI_VERSION; }
uint32_t pp_capabilities(void) { return 0; }
const char* pp_code_string(int32_t code) {
  switch (code) {
    case PP_OK: return "ok";
    case PP_E_INVALID_ARGUMENT: return "invalid_argument";
    case PP_E_STALE_HANDLE: return "stale_handle";
    case PP_E_BUSY: return "busy";
    case PP_E_PORT_IN_USE: return "port_in_use";
    case PP_E_DRAINING: return "draining";
    case PP_E_NOT_IMPLEMENTED: return "not_implemented"; // historical error code
    case PP_E_DISK: return "disk_error";
    case PP_E_CONFIG_WRITE_FAILED: return "config_write_failed";
    case PP_E_ROLLBACK_FAILED: return "rollback_failed";
    case PP_E_CHUNK_LIMIT: return "chunk_limit";
    case PP_E_UNKNOWN_TOOL_OPERATION: return "unknown_tool_operation";
    case PP_E_ABI_RETIRED: return "abi_retired";
    default: return "unknown_error";
  }
}
pp_core* pp_core_create(const pp_core_options*, pp_error* error) {
  SetRetired(error);
  return nullptr;
}
void pp_core_destroy(pp_core*) {}
uint64_t pp_core_epoch(const pp_core*) { return 0; }
pp_error pp_runtime_start(pp_core*, const pp_runtime_config*, uint64_t* version) {
  ClearVersion(version);
  return Retired();
}
pp_error pp_runtime_reconfigure(pp_core*, const pp_runtime_config*, uint64_t* version) {
  ClearVersion(version);
  return Retired();
}
pp_error pp_runtime_stop(pp_core*, uint32_t) { return Retired(); }
pp_runtime_state pp_runtime_state_get(const pp_core*) { return PP_RUNTIME_CLOSED; }
pp_error pp_rules_apply(pp_core*, const pp_rules_blob*, uint64_t* version) {
  ClearVersion(version);
  return Retired();
}
pp_error pp_breakpoint_decide(pp_core*, const pp_pause_key*, const pp_decision*) {
  return Retired();
}
pp_operation* pp_op_begin(pp_core*, pp_op_kind, uint64_t, pp_error* error) {
  SetRetired(error);
  return nullptr;
}
pp_error pp_op_cancel(pp_operation*) { return Retired(); }
pp_error pp_op_status(const pp_operation*, pp_op_state* state, uint64_t* version) {
  if (state) *state = PP_OP_FAILED;
  ClearVersion(version);
  return Retired();
}
pp_error pp_query_records(pp_core*, const pp_query*, pp_page* page) {
  if (page) *page = {};
  return Retired();
}
pp_body_reader* pp_body_open(pp_core*, const pp_body_ref*, pp_error* error) {
  SetRetired(error);
  return nullptr;
}
pp_ssize_t pp_body_read(pp_body_reader*, uint8_t*, size_t) {
  return PP_E_ABI_RETIRED;
}
void pp_body_close(pp_body_reader*) {}
pp_error pp_export_start(pp_core*, const pp_export_spec*, pp_job** job) {
  if (job) *job = nullptr;
  return Retired();
}
pp_error pp_job_progress(pp_job*, pp_job_status* status) {
  if (status) { *status = {}; status->state = PP_OP_FAILED; }
  return Retired();
}
pp_error pp_job_cancel(pp_job*) { return Retired(); }
pp_error pp_job_result(pp_job*, pp_job_outcome* outcome) {
  if (outcome) { *outcome = {}; outcome->code = PP_E_ABI_RETIRED; }
  return Retired();
}
void pp_job_release(pp_job*) {}
}
