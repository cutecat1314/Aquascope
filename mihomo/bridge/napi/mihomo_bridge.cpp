// NAPI bridge between ArkTS and the mihomo kernel.
//
// The kernel itself is a Go c-shared library (libmihomo.so) built by
// core/build_so.ps1. This module is the only place that knows how to call it:
// ArkTS sees a small, synchronous surface, and the kernel stays an unmodified
// upstream build.
//
// Build: tools/build_napi.ps1 (OHOS clang, aarch64-linux-ohos).

#include <node_api.h>

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <string>

namespace {

// --- kernel entry points, resolved once at module load ----------------------
using FnVersion = char* (*)();
using FnBuildInfo = char* (*)();
using FnFreeString = void (*)(char*);
using FnInit = int (*)(const char*);
using FnStart = int (*)(const char*, int);
using FnStop = int (*)();
using FnIsRunning = int (*)();
using FnLastError = char* (*)();
using FnSetLogLevel = int (*)(int);
// Optional: kernels before the P4 script engine do not export this symbol.
using FnScriptExec = char* (*)(const char*);
using FnScriptInstall = int (*)(const char*);

struct KernelApi {
    FnVersion version = nullptr;
    FnBuildInfo build_info = nullptr;
    FnFreeString free_string = nullptr;
    FnInit init = nullptr;
    FnStart start = nullptr;
    FnStop stop = nullptr;
    FnIsRunning is_running = nullptr;
	FnLastError last_error = nullptr;
	FnSetLogLevel set_log_level = nullptr;
	FnScriptExec script_exec = nullptr;
	FnScriptInstall script_install = nullptr;
	void* handle = nullptr;
    std::string load_error;
};

KernelApi g_api;

template <typename T>
bool Resolve(void* handle, const char* name, T* out) {
    *out = reinterpret_cast<T>(dlsym(handle, name));
    if (*out == nullptr) {
        g_api.load_error = std::string("missing symbol: ") + name;
        return false;
    }
    return true;
}

bool LoadKernel() {
    if (g_api.handle != nullptr) return true;
    // RTLD_NOW catches a broken kernel at load time instead of mid-flight.
    void* handle = dlopen("libmihomo.so", RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        const char* err = dlerror();
        g_api.load_error = std::string("dlopen libmihomo.so failed: ") + (err ? err : "unknown");
        return false;
    }
    bool ok = Resolve(handle, "mihomo_version", &g_api.version) &&
              Resolve(handle, "mihomo_build_info", &g_api.build_info) &&
              Resolve(handle, "mihomo_free_string", &g_api.free_string) &&
              Resolve(handle, "mihomo_init", &g_api.init) &&
              Resolve(handle, "mihomo_start", &g_api.start) &&
              Resolve(handle, "mihomo_stop", &g_api.stop) &&
              Resolve(handle, "mihomo_is_running", &g_api.is_running) &&
              Resolve(handle, "mihomo_last_error", &g_api.last_error) &&
              Resolve(handle, "mihomo_set_log_level", &g_api.set_log_level);
    if (!ok) {
        dlclose(handle);
        return false;
    }
    g_api.handle = handle;
    // Resolved without failing the load so an older libmihomo.so still works.
    g_api.script_exec = reinterpret_cast<FnScriptExec>(dlsym(handle, "mihomo_script_exec"));
    g_api.script_install = reinterpret_cast<FnScriptInstall>(dlsym(handle, "mihomo_script_install"));
    return true;
}

// Takes ownership of a kernel-allocated C string.
std::string TakeString(char* raw) {
    if (raw == nullptr) return std::string();
    std::string value(raw);
    g_api.free_string(raw);
    return value;
}

std::string LastKernelError() {
    if (g_api.last_error == nullptr) return g_api.load_error;
    return TakeString(g_api.last_error());
}

napi_value MakeResult(napi_env env, bool ok, const std::string& error, napi_value payload) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_value ok_value = nullptr;
    napi_get_boolean(env, ok, &ok_value);
    napi_set_named_property(env, obj, "ok", ok_value);
    napi_value err_value = nullptr;
    napi_create_string_utf8(env, error.c_str(), error.size(), &err_value);
    napi_set_named_property(env, obj, "error", err_value);
    if (payload != nullptr) napi_set_named_property(env, obj, "value", payload);
    return obj;
}

std::string GetStringArg(napi_env env, napi_value value) {
    size_t length = 0;
    napi_get_value_string_utf8(env, value, nullptr, 0, &length);
    std::string out(length, '\0');
    if (length > 0) napi_get_value_string_utf8(env, value, out.data(), length + 1, &length);
    return out;
}

std::string GetArgsOrEmpty(napi_env env, napi_callback_info info, napi_value* argv, size_t want) {
    size_t argc = want;
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc == 0) return std::string();
    return GetStringArg(env, argv[0]);
}

// --- exported ArkTS functions ----------------------------------------------

napi_value KernelVersion(napi_env env, napi_callback_info info) {
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    std::string version = TakeString(g_api.version());
    napi_value out = nullptr;
    napi_create_string_utf8(env, version.c_str(), version.size(), &out);
    return MakeResult(env, true, std::string(), out);
}

napi_value KernelBuildInfo(napi_env env, napi_callback_info info) {
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    std::string info_text = TakeString(g_api.build_info());
    napi_value out = nullptr;
    napi_create_string_utf8(env, info_text.c_str(), info_text.size(), &out);
    return MakeResult(env, true, std::string(), out);
}

napi_value KernelInit(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string home = GetArgsOrEmpty(env, info, argv, 1);
    if (home.empty()) return MakeResult(env, false, "home directory is required", nullptr);
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    int rc = g_api.init(home.c_str());
    if (rc != 0) return MakeResult(env, false, LastKernelError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value KernelStart(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string config = GetArgsOrEmpty(env, info, argv, 1);
    if (config.empty()) return MakeResult(env, false, "config payload is required", nullptr);
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    int rc = g_api.start(config.data(), static_cast<int>(config.size()));
    if (rc != 0) return MakeResult(env, false, LastKernelError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value KernelStop(napi_env env, napi_callback_info info) {
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    int rc = g_api.stop();
    if (rc != 0) return MakeResult(env, false, LastKernelError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value KernelIsRunning(napi_env env, napi_callback_info info) {
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    napi_value running = nullptr;
    napi_get_boolean(env, g_api.is_running() == 1, &running);
    return MakeResult(env, true, std::string(), running);
}

napi_value KernelSetLogLevel(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t level = 0;
    if (argc > 0) napi_get_value_int32(env, argv[0], &level);
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    if (g_api.set_log_level(level) != 0) return MakeResult(env, false, LastKernelError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value KernelScriptExec(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string input = GetArgsOrEmpty(env, info, argv, 1);
    if (input.empty()) return MakeResult(env, false, "script input is required", nullptr);
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    if (g_api.script_exec == nullptr) return MakeResult(env, false, "kernel does not export script runtime", nullptr);
    std::string decision = TakeString(g_api.script_exec(input.c_str()));
    napi_value out = nullptr;
    napi_create_string_utf8(env, decision.c_str(), decision.size(), &out);
    return MakeResult(env, true, std::string(), out);
}

napi_value KernelScriptInstall(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string path = GetArgsOrEmpty(env, info, argv, 1);
    if (path.empty()) return MakeResult(env, false, "script engine path is required", nullptr);
    if (!LoadKernel()) return MakeResult(env, false, g_api.load_error, nullptr);
    if (g_api.script_install == nullptr) return MakeResult(env, false, "kernel does not export script engine loader", nullptr);
    if (g_api.script_install(path.c_str()) != 0) return MakeResult(env, false, LastKernelError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value InitModule(napi_env env, napi_value exports) {
    // Failures are reported per call so ArkTS can show the real reason instead of
    // crashing at import time (for example a missing arm64 libmihomo.so).
    static const struct {
        const char* name;
        napi_callback callback;
    } kFunctions[] = {
        {"version", KernelVersion},
        {"buildInfo", KernelBuildInfo},
        {"init", KernelInit},
        {"start", KernelStart},
        {"stop", KernelStop},
        {"isRunning", KernelIsRunning},
        {"setLogLevel", KernelSetLogLevel},
        {"scriptExec", KernelScriptExec},
        {"scriptInstall", KernelScriptInstall},
    };
    for (const auto& entry : kFunctions) {
        napi_value fn = nullptr;
        napi_create_function(env, entry.name, NAPI_AUTO_LENGTH, entry.callback, nullptr, &fn);
        napi_set_named_property(env, exports, entry.name, fn);
    }
    return exports;
}

}  // namespace

NAPI_MODULE(NODE_GYP_MODULE_NAME, InitModule)
