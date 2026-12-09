#ifndef AQUASCOPE_CORE_H
#define AQUASCOPE_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* P0 core ABI retired in P6; see contracts/core-abi.json. No runtime
 * capabilities remain here. Application calls use N-API AppServices.
 * The separate path/prefs helper ABIs remain supported. */
#define PP_CORE_ABI_RETIRED 1u
#define PP_ABI_MAJOR 2u
#define PP_ABI_MINOR 0u
#define PP_ABI_VERSION ((PP_ABI_MAJOR << 16) | PP_ABI_MINOR)

#define PP_CORE_OPTIONS_VERSION 1u
#define PP_RUNTIME_CONFIG_VERSION 1u
#define PP_RULES_BLOB_VERSION 1u

typedef struct pp_core pp_core;
typedef struct pp_operation pp_operation;
typedef struct pp_job pp_job;
typedef struct pp_body_reader pp_body_reader;
typedef int64_t pp_ssize_t;

/** @abi capability bitmap; bits are append-only and negotiated at load. */
typedef enum pp_capability {
  PP_CAP_CORE = 1u << 0,
  PP_CAP_TLS = 1u << 1,
  PP_CAP_HTTP2 = 1u << 2,
  PP_CAP_WEBSOCKET = 1u << 3,
  PP_CAP_SSE = 1u << 4,
  PP_CAP_MQTT = 1u << 5,
  PP_CAP_SCRIPT = 1u << 6,
  PP_CAP_EXPORT = 1u << 7,
  PP_CAP_MCP = 1u << 8
} pp_capability;

/** @abi stable snake_case error codes. */
typedef enum pp_code {
  PP_OK = 0,
  PP_E_INVALID_ARGUMENT = -1,
  PP_E_STALE_HANDLE = -2,
  PP_E_BUSY = -3,
  PP_E_PORT_IN_USE = -4,
  PP_E_DRAINING = -5,
  PP_E_NOT_IMPLEMENTED = -6,
  PP_E_DISK = -7,
  PP_E_CONFIG_WRITE_FAILED = -8,
  PP_E_ROLLBACK_FAILED = -9,
  PP_E_CHUNK_LIMIT = -10,
  PP_E_UNKNOWN_TOOL_OPERATION = -11,
  PP_E_ABI_RETIRED = -12
} pp_code;

/** @abi per-operation error object; never a process-global last_error. */
typedef struct pp_error {
  int32_t code;
  const char* message;
  uint64_t detail_ref;
} pp_error;

typedef enum pp_runtime_state {
  PP_RUNTIME_CLOSED = 0,
  PP_RUNTIME_BINDING = 1,
  PP_RUNTIME_LISTENING = 2,
  PP_RUNTIME_DRAINING = 3,
  PP_RUNTIME_FAILED = 4
} pp_runtime_state;

typedef enum pp_op_kind {
  PP_OP_QUERY = 1,
  PP_OP_EXPORT = 2,
  PP_OP_TOOL = 3,
  PP_OP_NETWORK = 4
} pp_op_kind;

typedef enum pp_op_state {
  PP_OP_PENDING = 0,
  PP_OP_RUNNING = 1,
  PP_OP_DONE = 2,
  PP_OP_CANCELLED = 3,
  PP_OP_FAILED = 4
} pp_op_state;

typedef struct pp_core_options {
  uint32_t struct_version;
  const char* support_root;
  const char* proxy_config_root;
  uint32_t flags;
} pp_core_options;

/** Buffers carry ptr+len; the callee copies before returning. */
typedef struct pp_runtime_config {
  uint32_t struct_version;
  const uint8_t* json_utf8;
  size_t json_len;
} pp_runtime_config;

typedef struct pp_rules_blob {
  uint32_t struct_version;
  const uint8_t* json_utf8;
  size_t json_len;
  uint64_t base_version;
} pp_rules_blob;

typedef struct pp_pause_key {
  uint64_t request_id;
  uint32_t epoch;
  uint32_t direction;
} pp_pause_key;

typedef struct pp_decision {
  uint32_t action;
  const uint8_t* body_utf8;
  size_t body_len;
} pp_decision;

typedef struct pp_query {
  uint32_t offset;
  uint32_t limit;
  uint32_t flags;
  const char* filter_utf8;
} pp_query;

typedef struct pp_page {
  uint32_t count;
  uint32_t next_offset;
  const char* json_utf8;
  size_t json_len;
} pp_page;

typedef struct pp_body_ref {
  uint64_t record_id;
  uint32_t direction;
  uint64_t offset;
  uint64_t length;
} pp_body_ref;

typedef struct pp_export_spec {
  uint32_t kind;
  const char* target_utf8;
  const char* options_utf8;
} pp_export_spec;

typedef struct pp_job_status {
  uint32_t state;
  uint32_t progress_permille;
  uint64_t processed_bytes;
} pp_job_status;

typedef struct pp_job_outcome {
  int32_t code;
  const char* path_utf8;
  uint64_t total_bytes;
} pp_job_outcome;

uint32_t pp_abi_version(void);
/** Always zero for the retired ABI, regardless of build feature flags. */
uint32_t pp_capabilities(void);
const char* pp_code_string(int32_t code);

/** Legacy operations return PP_E_ABI_RETIRED, clear outputs and perform no I/O.
 * Create/open/begin return NULL; read returns -12. Destroy/close/release are
 * no-ops. No handles can be created in ABI v2. Errors have static lifetime. */
pp_core* pp_core_create(const pp_core_options* opts, pp_error* err);
void pp_core_destroy(pp_core* core);
uint64_t pp_core_epoch(const pp_core* core);

pp_error pp_runtime_start(pp_core* core, const pp_runtime_config* cfg,
                          uint64_t* applied_version);
pp_error pp_runtime_reconfigure(pp_core* core, const pp_runtime_config* cfg,
                                uint64_t* applied_version);
pp_error pp_runtime_stop(pp_core* core, uint32_t drain_ms);
pp_runtime_state pp_runtime_state_get(const pp_core* core);

pp_error pp_rules_apply(pp_core* core, const pp_rules_blob* blob,
                        uint64_t* applied_version);
pp_error pp_breakpoint_decide(pp_core* core, const pp_pause_key* key,
                              const pp_decision* d);

pp_operation* pp_op_begin(pp_core* core, pp_op_kind kind, uint64_t deadline_ms,
                          pp_error* err);
pp_error pp_op_cancel(pp_operation* op);
pp_error pp_op_status(const pp_operation* op, pp_op_state* state,
                      uint64_t* applied_version);

pp_error pp_query_records(pp_core* core, const pp_query* q, pp_page* out);
pp_body_reader* pp_body_open(pp_core* core, const pp_body_ref* ref,
                             pp_error* err);
pp_ssize_t pp_body_read(pp_body_reader* reader, uint8_t* buf, size_t cap);
void pp_body_close(pp_body_reader* reader);

pp_error pp_export_start(pp_core* core, const pp_export_spec* spec,
                         pp_job** job);
pp_error pp_job_progress(pp_job* job, pp_job_status* out);
pp_error pp_job_cancel(pp_job* job);
pp_error pp_job_result(pp_job* job, pp_job_outcome* out);
void pp_job_release(pp_job* job);

#ifdef __cplusplus
}
#endif

#endif
