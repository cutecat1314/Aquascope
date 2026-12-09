#ifndef AQUASCOPE_PATH_H
#define AQUASCOPE_PATH_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct pp_path_roots {
  const char* support_root;
  const char* proxy_config_root;
} pp_path_roots;

typedef enum pp_path_status {
  PP_PATH_OK = 0,
  PP_PATH_UNKNOWN_LOGICAL = -1,
  PP_PATH_INVALID_ROOT = -2,
  PP_PATH_PLACEHOLDER_REQUIRED = -3,
  PP_PATH_TRAVERSAL = -4,
  PP_PATH_OUTSIDE_ROOT = -5,
  PP_PATH_BUFFER_TOO_SMALL = -6,
  PP_PATH_INVALID_PATH = -7
} pp_path_status;

typedef enum pp_path_root_kind {
  PP_PATH_ROOT_SUPPORT = 0,
  PP_PATH_ROOT_PROXY_CONFIG = 1
} pp_path_root_kind;

int pp_path_rule_count(void);
const char* pp_path_rule_name(int index);

pp_path_status pp_path_resolve(const pp_path_roots* roots, const char* logical,
                               const char* placeholder, char* out, size_t cap);

/* allow_absolute=0 keeps the legacy sidecar rule where a leading separator is
 * still relative to the base root. allow_absolute=1 requires the path to be
 * inside one of the two business roots. */
pp_path_status pp_path_resolve_stored(const pp_path_roots* roots,
                                      pp_path_root_kind base,
                                      const char* stored, int allow_absolute,
                                      char* out, size_t cap);

pp_path_status pp_path_resolve_history(const pp_path_roots* roots,
                                       const char* stored, char* out,
                                       size_t cap);

const char* pp_path_status_string(pp_path_status status);

#ifdef __cplusplus
}
#endif

#endif