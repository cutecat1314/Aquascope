//go:build !windows

package main

/*
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>

typedef char* (*engine_exec_fn)(char*);
typedef void (*engine_free_fn)(char*);

static char* call_engine_exec(engine_exec_fn fn, char* input) {
	return fn(input);
}
static void call_engine_free(engine_free_fn fn, char* p) {
	fn(p);
}
*/
import "C"

import (
	"errors"
	"fmt"
	"sync"
	"unsafe"
)

// The script engine (goja) ships as a separate shared object and is loaded on
// demand: the kernel build no longer links it, so the released HAP stays small.
// The ArkTS side downloads the .so, verifies its SHA-256, then calls
// mihomo_script_install with the absolute path. Until then every script call
// fails with a clear "engine not installed" error instead of a silent no-op.

var (
	engineMu       sync.Mutex
	engineHandle   unsafe.Pointer
	engineExec     C.engine_exec_fn
	engineFree     C.engine_free_fn
	enginePath     string
)

func installScriptEngine(path string) error {
	if path == "" {
		return errors.New("script engine path is required")
	}
	cPath := C.CString(path)
	defer C.free(unsafe.Pointer(cPath))

	engineMu.Lock()
	defer engineMu.Unlock()

	handle := C.dlopen(cPath, C.RTLD_NOW|C.RTLD_LOCAL)
	if handle == nil {
		reason := C.GoString(C.dlerror())
		if reason == "" {
			reason = "dlopen returned null"
		}
		return fmt.Errorf("load script engine %q: %s", path, reason)
	}

	exec := C.dlsym(handle, C.CString("MihomoScriptExecJSON"))
	if exec == nil {
		C.dlclose(handle)
		return fmt.Errorf("script engine %q does not export MihomoScriptExecJSON", path)
	}
	free := C.dlsym(handle, C.CString("MihomoScriptFreeString"))
	if free == nil {
		C.dlclose(handle)
		return fmt.Errorf("script engine %q does not export MihomoScriptFreeString", path)
	}

	if engineHandle != nil {
		C.dlclose(engineHandle)
	}
	engineHandle = handle
	engineExec = C.engine_exec_fn(exec)
	engineFree = C.engine_free_fn(free)
	enginePath = path
	return nil
}

// execScriptJSON routes one request to the on-demand engine. The error path is
// JSON so both the bridge and the pages get one shape.
func execScriptJSON(input string) string {
	engineMu.Lock()
	exec, free := engineExec, engineFree
	engineMu.Unlock()
	if exec == nil || free == nil {
		return `{"kind":"error","error":"script engine not installed (download it on demand)"}`
	}

	cInput := C.CString(input)
	defer C.free(unsafe.Pointer(cInput))
	out := C.call_engine_exec(exec, cInput)
	if out == nil {
		return `{"kind":"error","error":"script engine returned null"}`
	}
	result := C.GoString(out)
	C.call_engine_free(free, out)
	return result
}

// engineLoadedPath reports the currently loaded engine for diagnostics.
func engineLoadedPath() string {
	engineMu.Lock()
	defer engineMu.Unlock()
	return enginePath
}
