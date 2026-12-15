#include "host.h"

#include "../storage/atomic_file.h"

#include <openssl/evp.h>

extern "C" {
#include "quickjs.h"
}

#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <exception>
#include <string>

namespace aquascope::script {
namespace {

struct HostState {
  std::string root;
  FetchHandler fetch;
  RequestFetchHandler request_fetch;
  std::vector<std::string> logs;
  std::chrono::steady_clock::time_point deadline;
  CancelCheck cancelled;
};

HostState* State(JSContext* context) {
  return static_cast<HostState*>(JS_GetContextOpaque(context));
}

std::string ToString(JSContext* context, JSValueConst value) {
  const char* text = JS_ToCString(context, value);
  if (text == nullptr) {
    return {};
  }
  std::string result(text);
  JS_FreeCString(context, text);
  return result;
}

bool ResolvePath(HostState* state, const std::string& path, std::string* out) {
  if (path.empty() || path[0] == '/' || path[0] == '\\' ||
      (path.size() > 1 && path[1] == ':') ||
      path.find("..") != std::string::npos) {
    return false;
  }
  std::string lowered = path;
  for (char& ch : lowered) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (ch == '\\') ch = '/';
  }
  while (lowered.rfind("./", 0) == 0) lowered.erase(0, 2);
  // Rules may execute on captured traffic. Never let a script read or modify
  // the runtime's own credentials/configuration through the convenience File
  // API, even though those files are under the support root.
  // Captured bodies and history archives are user traffic, not rule inputs:
  // a community Surge module must not be able to enumerate them behind the
  // user's back, so both stores are denied as well.
  static const char* kDeniedPrefixes[] = {
      "ca.key", "ca.pem", "ui_config.json", "mcp-audit.jsonl",
      "client_certificates/", ".aquascope/", ".native-transactions/",
      ".native-ownership", "bodies/", "history/"};
  for (const char* denied : kDeniedPrefixes) {
    const std::string prefix(denied);
    if (lowered == prefix ||
        (lowered.rfind(prefix, 0) == 0 && prefix.back() == '/')) {
      return false;
    }
  }
  *out = state->root + "/" + path;
  return true;
}

JSValue ConsoleWrite(JSContext* context, JSValueConst this_val, int argc,
                     JSValueConst* argv) {
  (void)this_val;
  HostState* state = State(context);
  std::string line;
  for (int index = 0; index < argc; ++index) {
    if (!line.empty()) {
      line.push_back(' ');
    }
    line += ToString(context, argv[index]);
  }
  state->logs.push_back(line);
  return JS_UNDEFINED;
}

std::string ThisPath(JSContext* context, JSValueConst this_val) {
  JSValue path = JS_GetPropertyStr(context, this_val, "path");
  const std::string result = ToString(context, path);
  JS_FreeValue(context, path);
  return result;
}

JSValue FileReadStringSync(JSContext* context, JSValueConst this_val, int argc,
                           JSValueConst* argv) {
  (void)argc;
  (void)argv;
  HostState* state = State(context);
  std::string resolved;
  if (!ResolvePath(state, ThisPath(context, this_val), &resolved)) {
    return JS_ThrowRangeError(context, "path outside sandbox");
  }
  std::string content;
  if (!storage::ReadFileBytes(resolved, &content)) {
    return JS_ThrowInternalError(context, "read_failed");
  }
  return JS_NewStringLen(context, content.data(), content.size());
}

JSValue FileExistsSync(JSContext* context, JSValueConst this_val, int argc,
                       JSValueConst* argv) {
  (void)argc;
  (void)argv;
  HostState* state = State(context);
  std::string resolved;
  if (!ResolvePath(state, ThisPath(context, this_val), &resolved)) {
    return JS_FALSE;
  }
  std::string content;
  return storage::ReadFileBytes(resolved, &content) ? JS_TRUE : JS_FALSE;
}

JSValue FileLengthSync(JSContext* context, JSValueConst this_val, int argc,
                       JSValueConst* argv) {
  (void)argc;
  (void)argv;
  HostState* state = State(context);
  std::string resolved;
  if (!ResolvePath(state, ThisPath(context, this_val), &resolved)) {
    return JS_NewInt32(context, -1);
  }
  std::string content;
  if (!storage::ReadFileBytes(resolved, &content)) {
    return JS_NewInt32(context, -1);
  }
  return JS_NewInt64(context, static_cast<int64_t>(content.size()));
}

JSValue FileWriteStringSync(JSContext* context, JSValueConst this_val, int argc,
                            JSValueConst* argv) {
  if (argc < 1) {
    return JS_FALSE;
  }
  HostState* state = State(context);
  std::string resolved;
  if (!ResolvePath(state, ThisPath(context, this_val), &resolved)) {
    return JS_ThrowRangeError(context, "path outside sandbox");
  }
  const std::string content = ToString(context, argv[0]);
  const bool append = argc > 1 && JS_ToBool(context, argv[1]) == 1;
  std::FILE* file = std::fopen(resolved.c_str(), append ? "ab" : "wb");
  if (file == nullptr) {
    return JS_FALSE;
  }
  std::fwrite(content.data(), 1, content.size(), file);
  std::fclose(file);
  return JS_TRUE;
}

JSValue FileConstructor(JSContext* context, JSValueConst this_val, int argc,
                        JSValueConst* argv) {
  (void)this_val;
  if (argc < 1) {
    return JS_ThrowTypeError(context, "File requires a path");
  }
  const std::string path = ToString(context, argv[0]);
  JSValue object = JS_NewObject(context);
  JS_SetPropertyStr(context, object, "path",
                    JS_NewStringLen(context, path.data(), path.size()));
  JS_SetPropertyStr(context, object, "readAsStringSync",
                    JS_NewCFunction(context, FileReadStringSync,
                                    "readAsStringSync", 0));
  JS_SetPropertyStr(context, object, "readAsString",
                    JS_NewCFunction(context, FileReadStringSync,
                                    "readAsString", 0));
  JS_SetPropertyStr(context, object, "writeAsStringSync",
                    JS_NewCFunction(context, FileWriteStringSync,
                                    "writeAsStringSync", 2));
  JS_SetPropertyStr(context, object, "writeAsString",
                    JS_NewCFunction(context, FileWriteStringSync,
                                    "writeAsString", 2));
  JS_SetPropertyStr(context, object, "existsSync",
                    JS_NewCFunction(context, FileExistsSync, "existsSync", 0));
  JS_SetPropertyStr(context, object, "lengthSync",
                    JS_NewCFunction(context, FileLengthSync, "lengthSync", 0));
  return object;
}

JSValue FetchText(JSContext* context, JSValueConst this_val, int argc,
                  JSValueConst* argv) {
  (void)argc;
  (void)argv;
  JSValue body = JS_GetPropertyStr(context, this_val, "__body");
  return body;
}

JSValue Fetch(JSContext* context, JSValueConst this_val, int argc,
              JSValueConst* argv) {
  (void)this_val;
  if (argc < 1) {
    return JS_ThrowTypeError(context, "fetch requires a url");
  }
  HostState* state = State(context);
  FetchRequest request;
  request.url = ToString(context, argv[0]);
  if (argc > 1 && JS_IsObject(argv[1])) {
    JSValue method = JS_GetPropertyStr(context, argv[1], "method");
    if (JS_IsString(method)) {
      const std::string text = ToString(context, method);
      if (!text.empty()) {
        request.method = text;
        for (char& ch : request.method) {
          ch = static_cast<char>(
              std::toupper(static_cast<unsigned char>(ch)));
        }
      }
    }
    JS_FreeValue(context, method);
    JSValue headers = JS_GetPropertyStr(context, argv[1], "headers");
    if (JS_IsObject(headers)) {
      JSPropertyEnum* properties = nullptr;
      uint32_t count = 0;
      if (JS_GetOwnPropertyNames(context, &properties, &count, headers,
                                 JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) == 0) {
        for (uint32_t index = 0; index < count; ++index) {
          JSValue value = JS_GetProperty(context, headers,
                                         properties[index].atom);
          if (JS_IsString(value)) {
            const char* name = JS_AtomToCString(context, properties[index].atom);
            if (name != nullptr) {
              request.headers.emplace_back(name, ToString(context, value));
              JS_FreeCString(context, name);
            }
          }
          JS_FreeValue(context, value);
        }
        for (uint32_t index = 0; index < count; ++index) {
          JS_FreeAtom(context, properties[index].atom);
        }
        js_free(context, properties);
      }
    }
    JS_FreeValue(context, headers);
    JSValue body = JS_GetPropertyStr(context, argv[1], "body");
    if (JS_IsString(body)) request.body = ToString(context, body);
    JS_FreeValue(context, body);
  }
  if (!state->request_fetch && !state->fetch) {
    return JS_ThrowInternalError(context, "fetch_unavailable");
  }
  if (state->cancelled && state->cancelled()) {
    return JS_ThrowInternalError(context, "cancelled");
  }
  FetchResponse response;
  std::string fetch_error;
  const auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
                             state->deadline -
                             std::chrono::steady_clock::now())
                             .count();
  if (remaining <= 0) {
    return JS_ThrowInternalError(context, "script_timeout");
  }
  try {
    if (state->request_fetch) {
      response = state->request_fetch(request, state->cancelled,
                                      static_cast<uint32_t>(remaining),
                                      &fetch_error);
    } else {
      response = state->fetch(request.url, state->cancelled,
                              static_cast<uint32_t>(remaining), &fetch_error);
    }
  } catch (const std::exception& error) {
    // QuickJS is C. An exception must not propagate through JS_Call back into
    // the rule engine; convert it into a script-visible stable message.
    fetch_error = "fetch_failed";
  } catch (...) {
    fetch_error = "fetch_failed";
  }
  if (!fetch_error.empty()) {
    return JS_ThrowInternalError(context, "%s", fetch_error.c_str());
  }
  JSValue object = JS_NewObject(context);
  JS_SetPropertyStr(context, object, "statusCode",
                    JS_NewInt32(context, response.status_code));
  JS_SetPropertyStr(context, object, "__body",
                    JS_NewStringLen(context, response.body.data(),
                                    response.body.size()));
  JS_SetPropertyStr(context, object, "body",
                    JS_NewStringLen(context, response.body.data(),
                                    response.body.size()));
  JSValue headers = JS_NewObject(context);
  for (const auto& header : response.headers) {
    JS_SetPropertyStr(context, headers,
                      header.first.c_str(),
                      JS_NewStringLen(context, header.second.data(),
                                      header.second.size()));
  }
  JS_SetPropertyStr(context, object, "headers", headers);
  JS_SetPropertyStr(context, object, "text",
                    JS_NewCFunction(context, FetchText, "text", 0));
  return object;
}

JSValue Md5(JSContext* context, JSValueConst this_val, int argc,
            JSValueConst* argv) {
  (void)this_val;
  if (argc < 1) {
    return JS_ThrowTypeError(context, "md5 requires a string");
  }
  std::string input = ToString(context, argv[0]);
  unsigned char digest[EVP_MAX_MD_SIZE];
  unsigned int length = 0;
  EVP_Digest(input.data(), input.size(), digest, &length, EVP_md5(), nullptr);
  static const char* kHex = "0123456789abcdef";
  std::string hex;
  for (unsigned int index = 0; index < length; ++index) {
    hex.push_back(kHex[(digest[index] >> 4) & 0xf]);
    hex.push_back(kHex[digest[index] & 0xf]);
  }
  return JS_NewStringLen(context, hex.data(), hex.size());
}

int InterruptHandler(JSRuntime* runtime, void* opaque) {
  (void)runtime;
  auto* state = static_cast<HostState*>(opaque);
  if (state->cancelled && state->cancelled()) {
    return 1;
  }
  return std::chrono::steady_clock::now() >= state->deadline ? 1 : 0;
}

void RegisterHost(JSContext* context) {
  JSValue global = JS_GetGlobalObject(context);
  JSValue console = JS_NewObject(context);
  JS_SetPropertyStr(context, console, "log",
                    JS_NewCFunction(context, ConsoleWrite, "log", 1));
  JS_SetPropertyStr(context, console, "info",
                    JS_NewCFunction(context, ConsoleWrite, "info", 1));
  JS_SetPropertyStr(context, console, "error",
                    JS_NewCFunction(context, ConsoleWrite, "error", 1));
  JS_SetPropertyStr(context, global, "console", console);
  JS_SetPropertyStr(context, global, "fetch",
                    JS_NewCFunction(context, Fetch, "fetch", 1));
  JS_SetPropertyStr(context, global, "File",
                    JS_NewCFunction(context, FileConstructor, "File", 1));
  JS_SetPropertyStr(context, global, "md5",
                    JS_NewCFunction(context, Md5, "md5", 1));
  JS_FreeValue(context, global);
}

std::string ExceptionText(JSContext* context) {
  JSValue exception = JS_GetException(context);
  const std::string text = ToString(context, exception);
  JS_FreeValue(context, exception);
  return text;
}

}  // namespace

ScriptHost::ScriptHost(std::string sandbox_root, ScriptLimits limits,
                       FetchHandler fetch)
    : sandbox_root_(std::move(sandbox_root)),
      limits_(limits),
      fetch_(std::move(fetch)) {}
ScriptResult ScriptHost::Run(const std::string& source,
                             const std::string& request_json,
                             const CancelCheck& cancelled) {
  ScriptResult result;
  JSRuntime* runtime = JS_NewRuntime();
  if (runtime == nullptr) {
    result.error = "runtime_create_failed";
    return result;
  }
  JS_SetMemoryLimit(runtime, limits_.memory_limit);
  JS_SetMaxStackSize(runtime, 512 * 1024);
  JSContext* context = JS_NewContext(runtime);
  if (context == nullptr) {
    JS_FreeRuntime(runtime);
    result.error = "context_create_failed";
    return result;
  }

  HostState state;
  state.root = sandbox_root_;
  state.fetch = fetch_;
  state.request_fetch = request_fetch_;
  state.deadline = std::chrono::steady_clock::now() +
                   std::chrono::milliseconds(limits_.timeout_ms);
  state.cancelled = cancelled;
  JS_SetContextOpaque(context, &state);
  JS_SetInterruptHandler(runtime, InterruptHandler, &state);
  RegisterHost(context);

  if (!request_json.empty()) {
    JSValue request = JS_ParseJSON(context, request_json.c_str(),
                                   request_json.size(), "<request>");
    if (!JS_IsException(request) && !JS_IsUndefined(request)) {
      JSValue global = JS_GetGlobalObject(context);
      JS_SetPropertyStr(context, global, "__request", request);
      JS_FreeValue(context, global);
    } else {
      JS_FreeValue(context, request);
      JS_GetException(context);
    }
  }

  const JSValue evaluated =
      JS_Eval(context, source.c_str(), source.size(), "<script>",
              JS_EVAL_TYPE_GLOBAL);
  const bool eval_exception = JS_IsException(evaluated);
  if (eval_exception) {
    result.error = ExceptionText(context);
  } else {
    const std::string text = ToString(context, evaluated);
    if (!text.empty()) {
      result.output = text;
    }
  }
  JS_FreeValue(context, evaluated);

  if (!eval_exception) {
    JSValue global = JS_GetGlobalObject(context);
    JSValue handler = JS_GetPropertyStr(context, global, "onRequest");
    if (JS_IsFunction(context, handler)) {
      JSValue returned = JS_Call(context, handler, JS_UNDEFINED, 0, nullptr);
      if (JS_IsException(returned)) {
        result.error = ExceptionText(context);
      }
      JS_FreeValue(context, returned);
    }
    JS_FreeValue(context, handler);
    JS_FreeValue(context, global);
  }

  int jobs = 0;
  while (jobs < static_cast<int>(limits_.max_pending_jobs)) {
    JSContext* job_context = nullptr;
    const int rc = JS_ExecutePendingJob(runtime, &job_context);
    if (rc == 0) {
      break;
    }
    if (rc < 0) {
      result.error = ExceptionText(context);
      break;
    }
    ++jobs;
  }

  // Surge-style scripts report their result through $done(), which stores the
  // JSON payload in __scriptResult. It must win over the legacy completion
  // value, and is read after pending jobs so async callbacks can call $done.
  if (!eval_exception) {
    JSValue global = JS_GetGlobalObject(context);
    JSValue script_result = JS_GetPropertyStr(context, global, "__scriptResult");
    if (JS_IsString(script_result)) {
      const std::string text = ToString(context, script_result);
      if (!text.empty()) result.output = text;
    }
    JS_FreeValue(context, script_result);
    JS_FreeValue(context, global);
  }

  result.logs = state.logs;
  result.timed_out =
      std::chrono::steady_clock::now() >= state.deadline &&
      !(state.cancelled && state.cancelled());
  if (state.cancelled && state.cancelled()) {
    result.cancelled = true;
    result.timed_out = false;
  }
  if (result.timed_out && result.error.empty()) {
    result.error = "script_timeout";
  }
  result.ok = result.error.empty();
  JS_FreeContext(context);
  JS_FreeRuntime(runtime);
  return result;
}

}  // namespace aquascope::script
