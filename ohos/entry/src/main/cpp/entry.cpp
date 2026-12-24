#include "napi/native_api.h"
#include "hilog/log.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x0001
#define LOG_TAG "CoreBridge"

namespace {

constexpr size_t kMaxStringArgBytes = 16 * 1024 * 1024; // 16 MiB safety cap

// --- Go libmeta.so C ABI function pointer types ------------------------------
using CoreEventCb = void (*)(const char* msg);
using ProtectFunc = void (*)(void* tun_interface, int fd);
using ResolveProcessFunc = const char* (*)(void* tun_interface, int protocol,
                                           const char* source, const char* target, int uid);
using ReleaseObjectFunc = void (*)(void* obj);

using FnRegisterEventCb = void (*)(CoreEventCb);
using FnClearEventCb = void (*)();
using FnRegisterCallbacks = void (*)(ProtectFunc, ResolveProcessFunc, ReleaseObjectFunc);
using FnAttachMessagePort = void (*)(long long);
using FnQuickStart = void (*)(const char*, const char*, const char*, long long);
using FnInvokeAction = void (*)(const char*, long long);
using FnInvokeActionBuffered = void (*)(const char*);
using FnPollEvents = char* (*)();
using FnSetRemoteMode = void (*)(int);
using FnStartListener = void (*)();
using FnStopListener = void (*)();
using FnGetConfig = char* (*)(const char*);
using FnGetTraffic = char* (*)();
using FnGetTotalTraffic = char* (*)();
using FnSetState = void (*)(const char*);
using FnGetRunTime = char* (*)();
using FnGetCurrentProfileName = char* (*)();
using FnGetAndroidVpnOptions = char* (*)();
using FnUpdateDns = void (*)(const char*);
using FnNetworkChanged = void (*)();
using FnStopTun = void (*)();
using FnListenTunBridge = int (*)(const char*);
using FnStartTun = bool (*)(int, void*);
using FnFreeCString = void (*)(char*);
using FnSuspend = void (*)(int);
using FnSetScreenState = void (*)(int);
using FnForceGc = void (*)();
using FnUpdateNetworkKey = void (*)(const char*);

struct MetaCoreApi {
    void* handle = nullptr;
    std::string load_error;

    FnRegisterEventCb register_event_cb = nullptr;
    FnClearEventCb clear_event_cb = nullptr;
    FnRegisterCallbacks register_callbacks = nullptr;
    FnAttachMessagePort attach_message_port = nullptr;
    FnQuickStart quick_start = nullptr;
    FnInvokeAction invoke_action = nullptr;
    FnInvokeActionBuffered invoke_action_buffered = nullptr;
    FnPollEvents poll_events = nullptr;
    FnSetRemoteMode set_remote_mode = nullptr;
    FnStartListener start_listener = nullptr;
    FnStopListener stop_listener = nullptr;
    FnGetConfig get_config = nullptr;
    FnGetTraffic get_traffic = nullptr;
    FnGetTotalTraffic get_total_traffic = nullptr;
    FnSetState set_state = nullptr;
    FnGetRunTime get_run_time = nullptr;
    FnGetCurrentProfileName get_current_profile_name = nullptr;
    FnGetAndroidVpnOptions get_android_vpn_options = nullptr;
    FnUpdateDns update_dns = nullptr;
    FnNetworkChanged network_changed = nullptr;
    FnStopTun stop_tun = nullptr;
    FnListenTunBridge listen_tun_bridge = nullptr;
    FnStartTun start_tun = nullptr;
    FnFreeCString free_c_string = nullptr;
    FnSuspend suspend = nullptr;
    FnSetScreenState set_screen_state = nullptr;
    FnForceGc force_gc = nullptr;
    FnUpdateNetworkKey update_network_key = nullptr;
};

std::mutex g_meta_mutex;
MetaCoreApi g_meta;

std::mutex g_tsfn_mutex;
napi_threadsafe_function g_event_tsfn = nullptr;
napi_threadsafe_function g_protect_tsfn = nullptr;

void OnProtectSocket(void* /*tun_interface*/, int fd) {
    std::lock_guard<std::mutex> lock(g_tsfn_mutex);
    if (g_protect_tsfn == nullptr || fd < 0) {
        return;
    }
    auto* payload = new int32_t(fd);
    napi_status st = napi_call_threadsafe_function(g_protect_tsfn, payload, napi_tsfn_nonblocking);
    if (st != napi_ok) {
        delete payload;
    }
}

void CallJsProtect(napi_env env, napi_value js_cb, void* /*context*/, void* data) {
    auto* payload = static_cast<int32_t*>(data);
    if (payload == nullptr) {
        return;
    }
    int32_t fd = *payload;
    delete payload;
    if (env == nullptr || js_cb == nullptr) {
        return;
    }
    napi_value arg = nullptr;
    napi_create_int32(env, fd, &arg);
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_value ignored = nullptr;
    napi_call_function(env, undefined, js_cb, 1, &arg, &ignored);
}

template <typename T>
bool ResolveSym(void* handle, const char* name, T* out) {
    *out = reinterpret_cast<T>(dlsym(handle, name));
    if (*out == nullptr) {
        g_meta.load_error = std::string("missing symbol in libmeta.so: ") + name;
        return false;
    }
    return true;
}

bool EnsureMetaLoaded() {
    std::lock_guard<std::mutex> lock(g_meta_mutex);
    if (g_meta.handle != nullptr) {
        return true;
    }
    void* handle = dlopen("libmeta.so", RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        const char* err = dlerror();
        g_meta.load_error = std::string("dlopen(libmeta.so) failed: ") + (err ? err : "unknown");
        OH_LOG_ERROR(LOG_APP, "%{public}s", g_meta.load_error.c_str());
        return false;
    }
    bool ok =
        ResolveSym(handle, "registerEventCallback", &g_meta.register_event_cb) &&
        ResolveSym(handle, "clearEventCallback", &g_meta.clear_event_cb) &&
        ResolveSym(handle, "quickStart", &g_meta.quick_start) &&
        ResolveSym(handle, "invokeAction", &g_meta.invoke_action) &&
        ResolveSym(handle, "invokeActionBuffered", &g_meta.invoke_action_buffered) &&
        ResolveSym(handle, "pollEvents", &g_meta.poll_events) &&
        ResolveSym(handle, "setRemoteMode", &g_meta.set_remote_mode) &&
        ResolveSym(handle, "startListener", &g_meta.start_listener) &&
        ResolveSym(handle, "stopListener", &g_meta.stop_listener) &&
        ResolveSym(handle, "getConfig", &g_meta.get_config) &&
        ResolveSym(handle, "getTraffic", &g_meta.get_traffic) &&
        ResolveSym(handle, "getTotalTraffic", &g_meta.get_total_traffic) &&
        ResolveSym(handle, "setState", &g_meta.set_state) &&
        ResolveSym(handle, "getRunTime", &g_meta.get_run_time) &&
        ResolveSym(handle, "getAndroidVpnOptions", &g_meta.get_android_vpn_options) &&
        ResolveSym(handle, "updateDns", &g_meta.update_dns) &&
        ResolveSym(handle, "networkChanged", &g_meta.network_changed) &&
        ResolveSym(handle, "stopTun", &g_meta.stop_tun) &&
        ResolveSym(handle, "listenTunBridge", &g_meta.listen_tun_bridge) &&
        ResolveSym(handle, "startTUN", &g_meta.start_tun) &&
        ResolveSym(handle, "freeCString", &g_meta.free_c_string);
    if (!ok) {
        OH_LOG_ERROR(LOG_APP, "%{public}s", g_meta.load_error.c_str());
        dlclose(handle);
        return false;
    }
    // Optional symbols
    g_meta.register_callbacks = reinterpret_cast<FnRegisterCallbacks>(dlsym(handle, "registerCallbacks"));
    g_meta.attach_message_port = reinterpret_cast<FnAttachMessagePort>(dlsym(handle, "attachMessagePort"));
    g_meta.get_current_profile_name =
        reinterpret_cast<FnGetCurrentProfileName>(dlsym(handle, "getCurrentProfileName"));
    g_meta.suspend = reinterpret_cast<FnSuspend>(dlsym(handle, "suspend"));
    g_meta.set_screen_state = reinterpret_cast<FnSetScreenState>(dlsym(handle, "setScreenState"));
    g_meta.force_gc = reinterpret_cast<FnForceGc>(dlsym(handle, "forceGc"));
    g_meta.update_network_key = reinterpret_cast<FnUpdateNetworkKey>(dlsym(handle, "updateNetworkKey"));

    if (g_meta.register_callbacks != nullptr) {
        g_meta.register_callbacks(&OnProtectSocket, nullptr, nullptr);
    }
    if (g_meta.attach_message_port != nullptr) {
        g_meta.attach_message_port(1);
    }
    g_meta.handle = handle;
    return true;
}

// --- NAPI value helpers with strict validation & immediate freeCString -------

napi_value MakeBool(napi_env env, bool value) {
    napi_value res = nullptr;
    napi_get_boolean(env, value, &res);
    return res;
}

napi_value MakeInt32(napi_env env, int32_t value) {
    napi_value res = nullptr;
    napi_create_int32(env, value, &res);
    return res;
}

napi_value MakeString(napi_env env, const std::string& text) {
    napi_value res = nullptr;
    napi_create_string_utf8(env, text.c_str(), text.size(), &res);
    return res;
}

/** Copies Go-allocated *C.char and immediately frees it via freeCString. */
napi_value ConsumeCString(napi_env env, char* raw) {
    if (raw == nullptr) {
        return MakeString(env, "");
    }
    std::string copy(raw);
    if (g_meta.free_c_string != nullptr) {
        g_meta.free_c_string(raw);
    }
    return MakeString(env, copy);
}

bool ReadValidatedString(napi_env env, napi_value val, std::string* out, bool allowEmpty = true) {
    if (val == nullptr || out == nullptr) {
        return false;
    }
    napi_valuetype type = napi_undefined;
    if (napi_typeof(env, val, &type) != napi_ok || type != napi_string) {
        return false;
    }
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    if (len > kMaxStringArgBytes || (!allowEmpty && len == 0)) {
        return false;
    }
    out->assign(len + 1, '\0');
    if (len > 0) {
        size_t written = 0;
        char* buffer = &(*out)[0];
        if (napi_get_value_string_utf8(env, val, buffer, len + 1, &written) != napi_ok) {
            return false;
        }
        out->resize(written);
    } else {
        out->clear();
    }
    return true;
}

// --- Threadsafe Event Bridge (Option A: napi_threadsafe_function) ------------

void OnNativeCoreEvent(const char* msg) {
    if (msg == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lock(g_tsfn_mutex);
    if (g_event_tsfn == nullptr) {
        return;
    }
    auto* payload = new std::string(msg);
    napi_status st = napi_call_threadsafe_function(g_event_tsfn, payload, napi_tsfn_nonblocking);
    if (st != napi_ok) {
        delete payload;
    }
}

void CallJsCoreEvent(napi_env env, napi_value js_cb, void* /*context*/, void* data) {
    auto* payload = static_cast<std::string*>(data);
    if (payload == nullptr) {
        return;
    }
    std::string message = std::move(*payload);
    delete payload;
    if (env == nullptr || js_cb == nullptr) {
        return;
    }
    napi_value arg = MakeString(env, message);
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    napi_value ignored = nullptr;
    napi_call_function(env, undefined, js_cb, 1, &arg, &ignored);
}

void ReleaseEventTsfnLocked() {
    if (g_meta.handle != nullptr && g_meta.clear_event_cb != nullptr) {
        g_meta.clear_event_cb();
    }
    if (g_event_tsfn != nullptr) {
        napi_release_threadsafe_function(g_event_tsfn, napi_tsfn_abort);
        g_event_tsfn = nullptr;
    }
    if (g_protect_tsfn != nullptr) {
        napi_release_threadsafe_function(g_protect_tsfn, napi_tsfn_abort);
        g_protect_tsfn = nullptr;
    }
}

void OnEnvCleanup(void* /*arg*/) {
    std::lock_guard<std::mutex> lock(g_tsfn_mutex);
    ReleaseEventTsfnLocked();
}

napi_value OnCoreEvent(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || argv[0] == nullptr) {
        return MakeBool(env, false);
    }
    napi_valuetype cb_type = napi_undefined;
    if (napi_typeof(env, argv[0], &cb_type) != napi_ok || cb_type != napi_function) {
        return MakeBool(env, false);
    }
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }

    std::lock_guard<std::mutex> lock(g_tsfn_mutex);
    if (g_event_tsfn != nullptr) {
        g_meta.clear_event_cb();
        napi_release_threadsafe_function(g_event_tsfn, napi_tsfn_abort);
        g_event_tsfn = nullptr;
    }

    napi_value resource_name = MakeString(env, "CoreEventBridge");
    napi_threadsafe_function tsfn = nullptr;
    napi_status st = napi_create_threadsafe_function(
        env, argv[0], nullptr, resource_name, 2048, 1, nullptr, nullptr, nullptr, CallJsCoreEvent, &tsfn);
    if (st != napi_ok || tsfn == nullptr) {
        return MakeBool(env, false);
    }
    // Unref so the event listener does not block graceful ability/process shutdown
    napi_unref_threadsafe_function(env, tsfn);
    g_event_tsfn = tsfn;
    g_meta.register_event_cb(&OnNativeCoreEvent);
    return MakeBool(env, true);
}

napi_value OffCoreEvent(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(g_tsfn_mutex);
    ReleaseEventTsfnLocked();
    return MakeBool(env, true);
}

// --- Linux Abstract Namespace Unix Socket TUN FD Handover (sendTunFd) --------

bool BuildUnixAddr(const char* path, struct sockaddr_un* addr, socklen_t* addrLen) {
    if (path == nullptr || addr == nullptr || addrLen == nullptr) {
        return false;
    }
    memset(addr, 0, sizeof(*addr));
    addr->sun_family = AF_UNIX;
    const size_t len = strlen(path);
    if (len == 0 || len >= sizeof(addr->sun_path)) {
        return false;
    }
    if (path[0] == '@') {
        addr->sun_path[0] = '\0';
        memcpy(addr->sun_path + 1, path + 1, len - 1);
        *addrLen = static_cast<socklen_t>(offsetof(struct sockaddr_un, sun_path) + len);
    } else {
        memcpy(addr->sun_path, path, len);
        *addrLen = static_cast<socklen_t>(offsetof(struct sockaddr_un, sun_path) + len + 1);
    }
    return true;
}

int ConnectUnix(const char* path, int timeoutMs) {
    struct sockaddr_un addr;
    socklen_t addrLen = 0;
    if (!BuildUnixAddr(path, &addr, &addrLen)) {
        return -EINVAL;
    }

    int sock = socket(AF_UNIX, SOCK_STREAM, 0);
    if (sock < 0) {
        return -errno;
    }

    const int flags = fcntl(sock, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(sock, F_SETFL, flags | O_NONBLOCK);
    }

    int ret = connect(sock, reinterpret_cast<struct sockaddr*>(&addr), addrLen);
    if (ret < 0 && errno == EINPROGRESS) {
        struct pollfd pfd;
        pfd.fd = sock;
        pfd.events = POLLOUT;
        pfd.revents = 0;
        const int polled = poll(&pfd, 1, timeoutMs);
        if (polled > 0) {
            int soError = 0;
            socklen_t errorLen = sizeof(soError);
            if (getsockopt(sock, SOL_SOCKET, SO_ERROR, &soError, &errorLen) == 0 && soError == 0) {
                ret = 0;
            } else {
                errno = soError != 0 ? soError : ECONNREFUSED;
                ret = -1;
            }
        } else if (polled == 0) {
            errno = ETIMEDOUT;
            ret = -1;
        }
    }

    if (ret < 0) {
        const int savedErrno = errno;
        close(sock);
        return -savedErrno;
    }

    if (flags >= 0) {
        fcntl(sock, F_SETFL, flags);
    }
    return sock;
}

napi_value SendTunFd(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) {
        return MakeInt32(env, -EINVAL);
    }

    std::string sockPath;
    if (!ReadValidatedString(env, args[0], &sockPath, false) || sockPath.size() >= sizeof(sockaddr_un::sun_path)) {
        OH_LOG_ERROR(LOG_APP, "SendTunFd: invalid sockPath argument");
        return MakeInt32(env, -EINVAL);
    }

    int32_t fd = -1;
    if (napi_get_value_int32(env, args[1], &fd) != napi_ok || fd <= 2) {
        OH_LOG_ERROR(LOG_APP, "SendTunFd: invalid fd %{public}d", fd);
        return MakeInt32(env, -EBADF);
    }

    int32_t timeoutMs = 2500;
    if (argc >= 3 && args[2] != nullptr) {
        napi_get_value_int32(env, args[2], &timeoutMs);
    }
    if (timeoutMs <= 0 || timeoutMs > 5000) {
        timeoutMs = 2500;
    }

    const int sock = ConnectUnix(sockPath.c_str(), timeoutMs);
    if (sock < 0) {
        OH_LOG_ERROR(LOG_APP, "connect(%{private}s) failed: %{public}d", sockPath.c_str(), sock);
        return MakeInt32(env, sock);
    }

    char dummy = 'T';
    struct iovec iov;
    iov.iov_base = &dummy;
    iov.iov_len = 1;

    char cmsgBuf[CMSG_SPACE(sizeof(int))];
    memset(cmsgBuf, 0, sizeof(cmsgBuf));

    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cmsgBuf;
    msg.msg_controllen = sizeof(cmsgBuf);

    struct cmsghdr* cmsg = CMSG_FIRSTHDR(&msg);
    cmsg->cmsg_level = SOL_SOCKET;
    cmsg->cmsg_type = SCM_RIGHTS;
    cmsg->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(cmsg), &fd, sizeof(int));

    const ssize_t sent = sendmsg(sock, &msg, 0);
    if (sent <= 0) {
        const int savedErrno = errno;
        OH_LOG_ERROR(LOG_APP, "sendmsg(SCM_RIGHTS) failed: %{public}d", savedErrno);
        close(sock);
        return MakeInt32(env, -savedErrno);
    }

    OH_LOG_INFO(LOG_APP, "SendTunFd ok: fd %{public}d -> %{private}s", fd, sockPath.c_str());
    close(sock);
    return MakeInt32(env, 0);
}

// --- Core Bridge NAPI Exports ------------------------------------------------

napi_value QuickStart(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value argv[4] = {nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    std::string initParams, params, stateParams;
    if (!ReadValidatedString(env, argv[0], &initParams, false) ||
        !ReadValidatedString(env, argv[1], &params, false) ||
        !ReadValidatedString(env, argv[2], &stateParams, true)) {
        return MakeBool(env, false);
    }
    int64_t port = 0;
    if (argc >= 4 && argv[3] != nullptr) {
        napi_get_value_int64(env, argv[3], &port);
    }
    g_meta.quick_start(initParams.c_str(), params.c_str(), stateParams.c_str(), static_cast<long long>(port));
    return MakeBool(env, true);
}

napi_value InvokeAction(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    std::string json;
    if (!ReadValidatedString(env, argv[0], &json, false)) {
        return MakeBool(env, false);
    }
    int64_t port = 0;
    if (argc >= 2 && argv[1] != nullptr) {
        napi_get_value_int64(env, argv[1], &port);
    }
    g_meta.invoke_action(json.c_str(), static_cast<long long>(port));
    return MakeBool(env, true);
}

napi_value InvokeActionBuffered(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    std::string json;
    if (!ReadValidatedString(env, argv[0], &json, false)) {
        return MakeBool(env, false);
    }
    g_meta.invoke_action_buffered(json.c_str());
    return MakeBool(env, true);
}

napi_value PollEvents(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeString(env, "[]");
    }
    return ConsumeCString(env, g_meta.poll_events());
}

napi_value SetRemoteMode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    int32_t on = 0;
    if (argc >= 1 && argv[0] != nullptr) {
        napi_valuetype t = napi_undefined;
        napi_typeof(env, argv[0], &t);
        if (t == napi_boolean) {
            bool b = false;
            napi_get_value_bool(env, argv[0], &b);
            on = b ? 1 : 0;
        } else {
            napi_get_value_int32(env, argv[0], &on);
        }
    }
    g_meta.set_remote_mode(on);
    return MakeBool(env, true);
}

napi_value StartListener(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    g_meta.start_listener();
    return MakeBool(env, true);
}

napi_value StopListener(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    g_meta.stop_listener();
    return MakeBool(env, true);
}

napi_value GetConfig(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeString(env, "");
    }
    std::string param;
    if (!ReadValidatedString(env, argv[0], &param, false)) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_config(param.c_str()));
}

napi_value GetTraffic(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_traffic());
}

napi_value GetTotalTraffic(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_total_traffic());
}

napi_value SetState(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    std::string stateJson;
    if (!ReadValidatedString(env, argv[0], &stateJson, false)) {
        return MakeBool(env, false);
    }
    g_meta.set_state(stateJson.c_str());
    return MakeBool(env, true);
}

napi_value GetRunTime(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_run_time());
}

napi_value GetCurrentProfileName(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded() || g_meta.get_current_profile_name == nullptr) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_current_profile_name());
}

napi_value GetAndroidVpnOptions(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeString(env, "");
    }
    return ConsumeCString(env, g_meta.get_android_vpn_options());
}

napi_value UpdateDns(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    std::string dns;
    if (!ReadValidatedString(env, argv[0], &dns, true)) {
        return MakeBool(env, false);
    }
    g_meta.update_dns(dns.c_str());
    return MakeBool(env, true);
}

napi_value NetworkChanged(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    g_meta.network_changed();
    return MakeBool(env, true);
}

napi_value Suspend(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (!EnsureMetaLoaded() || g_meta.suspend == nullptr) {
        return MakeBool(env, false);
    }
    int32_t suspended = 0;
    if (argc >= 1 && argv[0] != nullptr) {
        napi_valuetype type = napi_undefined;
        napi_typeof(env, argv[0], &type);
        if (type == napi_boolean) {
            bool flag = false;
            napi_get_value_bool(env, argv[0], &flag);
            suspended = flag ? 1 : 0;
        } else {
            napi_get_value_int32(env, argv[0], &suspended);
        }
    }
    g_meta.suspend(suspended != 0 ? 1 : 0);
    return MakeBool(env, true);
}

napi_value SetScreenState(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (!EnsureMetaLoaded() || g_meta.set_screen_state == nullptr) {
        return MakeBool(env, false);
    }
    int32_t on = 0;
    if (argc >= 1 && argv[0] != nullptr) {
        napi_valuetype type = napi_undefined;
        napi_typeof(env, argv[0], &type);
        if (type == napi_boolean) {
            bool flag = false;
            napi_get_value_bool(env, argv[0], &flag);
            on = flag ? 1 : 0;
        } else {
            napi_get_value_int32(env, argv[0], &on);
        }
    }
    g_meta.set_screen_state(on != 0 ? 1 : 0);
    return MakeBool(env, true);
}

napi_value ForceGc(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded() || g_meta.force_gc == nullptr) {
        return MakeBool(env, false);
    }
    g_meta.force_gc();
    return MakeBool(env, true);
}

napi_value UpdateNetworkKey(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded() || g_meta.update_network_key == nullptr) {
        return MakeBool(env, false);
    }
    std::string key;
    if (!ReadValidatedString(env, argv[0], &key, true)) {
        return MakeBool(env, false);
    }
    g_meta.update_network_key(key.c_str());
    return MakeBool(env, true);
}

napi_value StopTun(napi_env env, napi_callback_info /*info*/) {
    if (!EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    g_meta.stop_tun();
    return MakeBool(env, true);
}

napi_value ListenTunBridge(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeInt32(env, -1);
    }
    std::string sockPath;
    if (!ReadValidatedString(env, argv[0], &sockPath, false) || sockPath.size() >= sizeof(sockaddr_un::sun_path)) {
        return MakeInt32(env, -EINVAL);
    }
    return MakeInt32(env, g_meta.listen_tun_bridge(sockPath.c_str()));
}

napi_value StartTun(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1 || !EnsureMetaLoaded()) {
        return MakeBool(env, false);
    }
    int32_t fd = -1;
    if (napi_get_value_int32(env, argv[0], &fd) != napi_ok || fd <= 2) {
        return MakeBool(env, false);
    }

    void* cbToken = nullptr;
    if (argc >= 2 && argv[1] != nullptr) {
        napi_valuetype cbType = napi_undefined;
        if (napi_typeof(env, argv[1], &cbType) == napi_ok && cbType == napi_function) {
            std::lock_guard<std::mutex> lock(g_tsfn_mutex);
            if (g_protect_tsfn != nullptr) {
                napi_release_threadsafe_function(g_protect_tsfn, napi_tsfn_abort);
                g_protect_tsfn = nullptr;
            }
            napi_value resName = MakeString(env, "ProtectSocketCallback");
            napi_threadsafe_function tsfn = nullptr;
            if (napi_create_threadsafe_function(
                    env, argv[1], nullptr, resName, 256, 1, nullptr, nullptr, nullptr, CallJsProtect, &tsfn) ==
                    napi_ok &&
                tsfn != nullptr) {
                napi_unref_threadsafe_function(env, tsfn);
                g_protect_tsfn = tsfn;
                cbToken = reinterpret_cast<void*>(0x1);
            }
        }
    }
    bool ok = g_meta.start_tun(fd, cbToken);
    return MakeBool(env, ok);
}

napi_value FreeCString(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 1 && argv[0] != nullptr && EnsureMetaLoaded() && g_meta.free_c_string != nullptr) {
        int64_t ptr = 0;
        if (napi_get_value_int64(env, argv[0], &ptr) == napi_ok && ptr != 0) {
            g_meta.free_c_string(reinterpret_cast<char*>(static_cast<uintptr_t>(ptr)));
        }
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

// --- Optional Surge Script Engine (libmihomo_script.so) ----------------------

using FnScriptExecJson = char* (*)(const char*);
using FnScriptFreeString = void (*)(char*);

struct ScriptEngineApi {
    void* handle = nullptr;
    FnScriptExecJson exec_json = nullptr;
    FnScriptFreeString free_string = nullptr;
    std::string load_error;
};

std::mutex g_script_mutex;
ScriptEngineApi g_script;

napi_value MakeBridgeResult(napi_env env, bool ok, const std::string& error, napi_value payload) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "ok", MakeBool(env, ok));
    napi_set_named_property(env, obj, "error", MakeString(env, error));
    if (payload != nullptr) {
        napi_set_named_property(env, obj, "value", payload);
    }
    return obj;
}

bool LoadScriptEngineLocked(const std::string& path) {
    if (g_script.handle != nullptr && g_script.exec_json != nullptr && g_script.free_string != nullptr) {
        return true;
    }
    void* handle = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
    if (handle == nullptr) {
        const char* err = dlerror();
        g_script.load_error = std::string("dlopen script engine failed: ") + (err ? err : "unknown");
        return false;
    }
    auto execFn = reinterpret_cast<FnScriptExecJson>(dlsym(handle, "MihomoScriptExecJSON"));
    auto freeFn = reinterpret_cast<FnScriptFreeString>(dlsym(handle, "MihomoScriptFreeString"));
    if (execFn == nullptr || freeFn == nullptr) {
        g_script.load_error = "script engine missing MihomoScriptExecJSON or MihomoScriptFreeString";
        dlclose(handle);
        return false;
    }
    g_script.handle = handle;
    g_script.exec_json = execFn;
    g_script.free_string = freeFn;
    g_script.load_error.clear();
    return true;
}

napi_value ScriptInstall(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string path;
    if (argc < 1 || !ReadValidatedString(env, argv[0], &path, false)) {
        return MakeBridgeResult(env, false, "script engine path is required", nullptr);
    }
    std::lock_guard<std::mutex> lock(g_script_mutex);
    if (!LoadScriptEngineLocked(path)) {
        return MakeBridgeResult(env, false, g_script.load_error, nullptr);
    }
    return MakeBridgeResult(env, true, "", nullptr);
}

napi_value ScriptExec(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string input;
    if (argc < 1 || !ReadValidatedString(env, argv[0], &input, false)) {
        return MakeBridgeResult(env, false, "script input is required", nullptr);
    }
    FnScriptExecJson execFn = nullptr;
    FnScriptFreeString freeFn = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_script_mutex);
        if (g_script.handle == nullptr) {
            LoadScriptEngineLocked("libmihomo_script.so");
        }
        execFn = g_script.exec_json;
        freeFn = g_script.free_string;
        if (execFn == nullptr || freeFn == nullptr) {
            return MakeBridgeResult(
                env, false, g_script.load_error.empty() ? "script engine not installed" : g_script.load_error, nullptr);
        }
    }
    char* raw = execFn(input.c_str());
    std::string copy = raw != nullptr ? std::string(raw) : std::string();
    if (raw != nullptr) {
        freeFn(raw);
    }
    return MakeBridgeResult(env, true, "", MakeString(env, copy));
}

napi_value IsCoreAvailable(napi_env env, napi_callback_info /*info*/) {
    return MakeBool(env, EnsureMetaLoaded());
}

napi_value GetCoreLoadError(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(g_meta_mutex);
    return MakeString(env, g_meta.load_error);
}

} // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_add_env_cleanup_hook(env, OnEnvCleanup, nullptr);
    napi_property_descriptor desc[] = {
        {"sendTunFd", nullptr, SendTunFd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"quickStart", nullptr, QuickStart, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"invokeAction", nullptr, InvokeAction, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"invokeActionBuffered", nullptr, InvokeActionBuffered, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pollEvents", nullptr, PollEvents, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setRemoteMode", nullptr, SetRemoteMode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"startListener", nullptr, StartListener, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopListener", nullptr, StopListener, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getConfig", nullptr, GetConfig, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTraffic", nullptr, GetTraffic, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTotalTraffic", nullptr, GetTotalTraffic, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setState", nullptr, SetState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getRunTime", nullptr, GetRunTime, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getCurrentProfileName", nullptr, GetCurrentProfileName, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getAndroidVpnOptions", nullptr, GetAndroidVpnOptions, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateDns", nullptr, UpdateDns, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"networkChanged", nullptr, NetworkChanged, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"suspend", nullptr, Suspend, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setScreenState", nullptr, SetScreenState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"forceGc", nullptr, ForceGc, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"updateNetworkKey", nullptr, UpdateNetworkKey, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopTun", nullptr, StopTun, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"listenTunBridge", nullptr, ListenTunBridge, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"startTUN", nullptr, StartTun, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"freeCString", nullptr, FreeCString, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"onCoreEvent", nullptr, OnCoreEvent, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"offCoreEvent", nullptr, OffCoreEvent, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"scriptInstall", nullptr, ScriptInstall, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"scriptExec", nullptr, ScriptExec, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isCoreAvailable", nullptr, IsCoreAvailable, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getCoreLoadError", nullptr, GetCoreLoadError, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module entryModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "entry",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterEntryModule(void) {
    napi_module_register(&entryModule);
}
