#ifndef AQUASCOPE_PREFS_H
#define AQUASCOPE_PREFS_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum pp_prefs_status {
  PP_PREFS_OK = 0,
  PP_PREFS_INVALID = -1,
  PP_PREFS_BUFFER_TOO_SMALL = -2,
  PP_PREFS_NOT_LIST = -3,
  PP_PREFS_JSON_ERROR = -4
} pp_prefs_status;

const char* pp_prefs_list_identifier(void);
int pp_prefs_is_string_list(const char* encoded);
int pp_prefs_is_reserved_string(const char* value);

pp_prefs_status pp_prefs_encode_list(const char* const* items, size_t count,
                                     char* out, size_t cap);
pp_prefs_status pp_prefs_decode_list(const char* encoded, char* out_json,
                                     size_t cap);

pp_prefs_status pp_prefs_physical_key(const char* logical, char* out,
                                      size_t cap);
pp_prefs_status pp_prefs_logical_key(const char* physical, char* out,
                                     size_t cap);

int pp_prefs_rule_count(void);
const char* pp_prefs_rule_name(int index);
const char* pp_prefs_rule_physical_key(int index);

const char* pp_prefs_status_string(pp_prefs_status status);

#ifdef __cplusplus
}
#endif

#endif