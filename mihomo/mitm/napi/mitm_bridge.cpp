// NAPI bridge between ArkTS and the Aquascope MITM proxy.
//
// The proxy is a Go c-shared library (libmihomo_mitm.so) built from
// mihomo/mitm by tools/build_mitm_napi.ps1. This module dlopen()s it at
// runtime, so a proxy rebuild never needs the bridge relinked and a missing
// library produces a readable ArkTS error instead of a loader crash.
//
// Build: tools/build_mitm_napi.ps1 (OHOS clang, aarch64-linux-ohos).

#include <node_api.h>

#include <dlfcn.h>
#include <stdint.h>
#include <string.h>

#include <string>

namespace {

// --- proxy entry points, resolved once at module load -----------------------
using FnStart = int (*)(const char*);
using FnStop = int (*)();
using FnStatusJson = char* (*)();
using FnRecentJson = char* (*)(int);
using FnCaPath = char* (*)();
using FnEnsureCa = char* (*)(const char*);
using FnCleanBodies = int (*)(int);
using FnBodyPreviewJson = char* (*)(const char*);
using FnLastError = char* (*)();
using FnFreeString = void (*)(char*);

struct MitmApi {
    FnStart start = nullptr;
    FnStop stop = nullptr;
    FnStatusJson status_json = nullptr;
    FnRecentJson recent_json = nullptr;
    FnCaPath ca_path = nullptr;
    FnEnsureCa ensure_ca = nullptr;
    FnCleanBodies clean_bodies = nullptr;
    FnBodyPreviewJson body_preview_json = nullptr;
    FnLastError last_error = nullptr;
    FnFreeString free_string = nullptr;
    void* handle = nullptr;
    std::string load_error;
};

MitmApi g_api;

template <typename T>
bool Resolve(void* handle, const char* name, T* out) {
    *out = reinterpret_cast<T>(dlsym(handle, name));
    if (*out == nullptr) {
        g_api.load_error = std::string("missing symbol: ") + name;
        return false;
    }
    return true;
}

bool LoadMitm() {
    if (g_api.handle != nullptr) return true;
    void* handle = dlopen("libmihomo_mitm.so", RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        const char* err = dlerror();
        g_api.load_error = std::string("dlopen libmihomo_mitm.so failed: ") + (err ? err : "unknown");
        return false;
    }
    bool ok = Resolve(handle, "mitm_start", &g_api.start) &&
              Resolve(handle, "mitm_stop", &g_api.stop) &&
              Resolve(handle, "mitm_status_json", &g_api.status_json) &&
              Resolve(handle, "mitm_recent_json", &g_api.recent_json) &&
              Resolve(handle, "mitm_ca_path", &g_api.ca_path) &&
              Resolve(handle, "mitm_ensure_ca", &g_api.ensure_ca) &&
              Resolve(handle, "mitm_clean_bodies", &g_api.clean_bodies) &&
              Resolve(handle, "mitm_body_preview_json", &g_api.body_preview_json) &&
              Resolve(handle, "mitm_last_error", &g_api.last_error) &&
              Resolve(handle, "mitm_free_string", &g_api.free_string);
    if (!ok) {
        dlclose(handle);
        return false;
    }
    g_api.handle = handle;
    return true;
}

std::string TakeString(char* raw) {
    if (raw == nullptr) return std::string();
    std::string value(raw);
    g_api.free_string(raw);
    return value;
}

std::string LastMitmError() {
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

napi_value MakeString(napi_env env, const std::string& text) {
    napi_value out = nullptr;
    napi_create_string_utf8(env, text.c_str(), text.size(), &out);
    return out;
}

napi_value MakeNumber(napi_env env, double value) {
    napi_value out = nullptr;
    napi_create_double(env, value, &out);
    return out;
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

int GetIntArg(napi_env env, napi_callback_info info, int fallback) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc == 0) return fallback;
    int32_t value = fallback;
    if (napi_get_value_int32(env, argv[0], &value) != napi_ok) return fallback;
    return value;
}

// --- exported ArkTS functions ----------------------------------------------

napi_value MitmStart(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string config = GetArgsOrEmpty(env, info, argv, 1);
    if (config.empty()) return MakeResult(env, false, "config payload is required", nullptr);
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    if (g_api.start(config.c_str()) != 0) return MakeResult(env, false, LastMitmError(), nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, TakeString(g_api.status_json())));
}

napi_value MitmStop(napi_env env, napi_callback_info info) {
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    if (g_api.stop() != 0) return MakeResult(env, false, LastMitmError(), nullptr);
    return MakeResult(env, true, std::string(), nullptr);
}

napi_value MitmStatusJson(napi_env env, napi_callback_info info) {
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, TakeString(g_api.status_json())));
}

napi_value MitmRecentJson(napi_env env, napi_callback_info info) {
    int limit = GetIntArg(env, info, 50);
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, TakeString(g_api.recent_json(limit))));
}

napi_value MitmCaPath(napi_env env, napi_callback_info info) {
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, TakeString(g_api.ca_path())));
}

napi_value MitmEnsureCa(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string ca_dir = GetArgsOrEmpty(env, info, argv, 1);
    if (ca_dir.empty()) return MakeResult(env, false, "caDir is required", nullptr);
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    std::string path = TakeString(g_api.ensure_ca(ca_dir.c_str()));
    if (path.empty()) return MakeResult(env, false, LastMitmError(), nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, path));
}

napi_value MitmCleanBodies(napi_env env, napi_callback_info info) {
    int keep = GetIntArg(env, info, 100);
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeNumber(env, static_cast<double>(g_api.clean_bodies(keep))));
}

napi_value MitmLastError(napi_env env, napi_callback_info info) {
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, LastMitmError()));
}

napi_value MitmBodyPreviewJson(napi_env env, napi_callback_info info) {
    napi_value argv[1];
    std::string request = GetArgsOrEmpty(env, info, argv, 1);
    if (request.empty()) return MakeResult(env, false, "preview request is required", nullptr);
    if (!LoadMitm()) return MakeResult(env, false, g_api.load_error, nullptr);
    return MakeResult(env, true, std::string(), MakeString(env, TakeString(g_api.body_preview_json(request.c_str()))));
}

napi_value InitModule(napi_env env, napi_value exports) {
    static const struct {
        const char* name;
        napi_callback callback;
    } kFunctions[] = {
        {"start", MitmStart},
        {"stop", MitmStop},
        {"statusJson", MitmStatusJson},
        {"recentJson", MitmRecentJson},
        {"caPath", MitmCaPath},
        {"ensureCa", MitmEnsureCa},
        {"cleanBodies", MitmCleanBodies},
        {"bodyPreviewJson", MitmBodyPreviewJson},
        {"lastError", MitmLastError},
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
