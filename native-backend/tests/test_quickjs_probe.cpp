#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>

extern "C" {
#include "quickjs.h"
}

namespace {

int g_failures = 0;

void Check(bool cond, const char* what) {
  if (!cond) {
    std::fprintf(stderr, "FAIL: %s\n", what);
    ++g_failures;
  }
}

JSValue HostAdd(JSContext* ctx, JSValueConst this_val, int argc,
                JSValueConst* argv) {
  (void)this_val;
  int32_t a = 0;
  int32_t b = 0;
  if (argc < 2 || JS_ToInt32(ctx, &a, argv[0]) != 0 ||
      JS_ToInt32(ctx, &b, argv[1]) != 0) {
    return JS_UNDEFINED;
  }
  return JS_NewInt32(ctx, a + b);
}

int InterruptCallback(JSRuntime* rt, void* opaque) {
  (void)rt;
  auto* deadline = static_cast<std::chrono::steady_clock::time_point*>(opaque);
  return std::chrono::steady_clock::now() >= *deadline ? 1 : 0;
}

std::string EvalString(JSContext* ctx, const char* code, bool* ok) {
  JSValue value = JS_Eval(ctx, code, std::strlen(code), "<probe>",
                          JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(value)) {
    *ok = false;
    JSValue exception = JS_GetException(ctx);
    const char* text = JS_ToCString(ctx, exception);
    std::fprintf(stderr, "  js exception: %s\n", text != nullptr ? text : "?");
    JS_FreeCString(ctx, text);
    JS_FreeValue(ctx, exception);
    JS_FreeValue(ctx, value);
    return {};
  }
  *ok = true;
  const char* text = JS_ToCString(ctx, value);
  std::string out = text != nullptr ? text : "";
  JS_FreeCString(ctx, text);
  JS_FreeValue(ctx, value);
  return out;
}

int32_t EvalInt(JSContext* ctx, const char* code, bool* ok) {
  std::string text = EvalString(ctx, code, ok);
  if (!*ok) {
    return 0;
  }
  return std::atoi(text.c_str());
}

void InstallGlobals(JSContext* ctx) {
  JSValue global = JS_GetGlobalObject(ctx);
  JS_SetPropertyStr(ctx, global, "hostAdd",
                    JS_NewCFunction(ctx, HostAdd, "hostAdd", 2));
  JS_FreeValue(ctx, global);
}

void TestHostFunction(JSContext* ctx) {
  bool ok = false;
  const std::string result = EvalString(ctx, "hostAdd(20, 22)", &ok);
  Check(ok, "host function call succeeds");
  Check(result == "42", "host function returns sum");
}

void TestPromise(JSContext* ctx, JSRuntime* rt) {
  bool ok = false;
  EvalString(
      ctx,
      "globalThis.promiseResult = 0;"
      "Promise.resolve(41).then(v => { globalThis.promiseResult = v + 1; });",
      &ok);
  Check(ok, "promise scheduling succeeds");

  int jobs = 0;
  JSContext* job_ctx = nullptr;
  while (JS_ExecutePendingJob(rt, &job_ctx) > 0) {
    ++jobs;
  }
  Check(jobs > 0, "pending promise job executed");
  ok = false;
  const int32_t value = EvalInt(ctx, "globalThis.promiseResult", &ok);
  Check(ok && value == 42, "promise callback updated global state");
}

void TestTimeout(JSContext* ctx, JSRuntime* rt) {
  auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(100);
  JS_SetInterruptHandler(rt, InterruptCallback, &deadline);

  JSValue value = JS_Eval(ctx, "while (true) {}", 15, "<timeout>",
                          JS_EVAL_TYPE_GLOBAL);
  Check(JS_IsException(value), "infinite loop interrupted");
  JSValue exception = JS_GetException(ctx);
  const char* text = JS_ToCString(ctx, exception);
  Check(text != nullptr && std::strlen(text) > 0, "interrupt produces error");
  JS_FreeCString(ctx, text);
  JS_FreeValue(ctx, exception);
  JS_FreeValue(ctx, value);

  JS_SetInterruptHandler(rt, nullptr, nullptr);

  bool ok = false;
  const std::string after = EvalString(ctx, "hostAdd(1, 2)", &ok);
  Check(ok && after == "3", "context usable after timeout");
}

void TestExceptionHandling(JSContext* ctx) {
  bool ok = true;
  EvalString(ctx, "throw new Error('probe')", &ok);
  Check(!ok, "thrown exception reported");

  ok = false;
  const int32_t value = EvalInt(ctx, "1 + 1", &ok);
  Check(ok && value == 2, "context usable after exception");
}

void TestRecycleVm() {
  for (int i = 0; i < 20; ++i) {
    JSRuntime* rt = JS_NewRuntime();
    JS_SetMemoryLimit(rt, 64u * 1024u * 1024u);
    JS_SetMaxStackSize(rt, 512u * 1024u);
    JSContext* ctx = JS_NewContext(rt);
    InstallGlobals(ctx);
    bool ok = false;
    Check(EvalInt(ctx, "hostAdd(2, 3)", &ok) == 5 && ok,
          "vm cycle evaluates host function");
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
  }
}

}  // namespace

int main() {
  JSRuntime* rt = JS_NewRuntime();
  Check(rt != nullptr, "runtime created");
  if (rt == nullptr) {
    return 1;
  }
  JS_SetMemoryLimit(rt, 64u * 1024u * 1024u);
  JS_SetMaxStackSize(rt, 512u * 1024u);
  JSContext* ctx = JS_NewContext(rt);
  Check(ctx != nullptr, "context created");
  if (ctx != nullptr) {
    InstallGlobals(ctx);
    TestHostFunction(ctx);
    TestPromise(ctx, rt);
    TestExceptionHandling(ctx);
    TestTimeout(ctx, rt);
    JS_FreeContext(ctx);
  }
  JS_FreeRuntime(rt);

  TestRecycleVm();

  if (g_failures != 0) {
    std::fprintf(stderr, "%d QuickJS probe check(s) failed\n", g_failures);
    return 1;
  }
  std::printf("QuickJS probe checks passed\n");
  return 0;
}