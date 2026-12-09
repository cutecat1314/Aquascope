#include <napi/native_api.h>

#include "aquascope_core.h"

namespace {

napi_value AbiVersion(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value result = nullptr;
  napi_create_uint32(env, pp_abi_version(), &result);
  return result;
}

napi_value Capabilities(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value result = nullptr;
  napi_create_uint32(env, pp_capabilities(), &result);
  return result;
}

napi_value CoreEpoch(napi_env env, napi_callback_info info) {
  (void)info;
  napi_value result = nullptr;
  napi_create_uint32(env, PP_ABI_MAJOR, &result);
  return result;
}

napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor properties[] = {
      {"abiVersion", nullptr, AbiVersion, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"capabilities", nullptr, Capabilities, nullptr, nullptr, nullptr,
       napi_default, nullptr},
      {"abiMajor", nullptr, CoreEpoch, nullptr, nullptr, nullptr, napi_default,
       nullptr},
  };
  napi_define_properties(env, exports,
                         sizeof(properties) / sizeof(properties[0]),
                         properties);
  return exports;
}

napi_module probe_module = {
    1,
    0,
    nullptr,
    Init,
    "aquascope_probe",
    nullptr,
    {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterProbeModule(void) {
  napi_module_register(&probe_module);
}