//go:build windows

package main

import (
	"errors"
	"fmt"
	"sync"
	"syscall"
	"unsafe"
)

// Windows twin of engine_loader.go. The shipped targets are HarmonyOS (arm64)
// and the Windows host check; the latter only needs the C ABI lifecycle, but
// the package still has to compile, so the on-demand engine loader uses
// LoadLibrary/GetProcAddress here instead of dlfcn.

var (
	engineMu   sync.Mutex
	engineDLL  *syscall.LazyDLL
	engineExec *syscall.LazyProc
	engineFree *syscall.LazyProc
	enginePath string
)

func installScriptEngine(path string) error {
	if path == "" {
		return errors.New("script engine path is required")
	}
	dll := syscall.NewLazyDLL(path)
	if err := dll.Load(); err != nil {
		return fmt.Errorf("load script engine %q: %w", path, err)
	}
	exec := dll.NewProc("MihomoScriptExecJSON")
	if err := exec.Find(); err != nil {
		return fmt.Errorf("script engine %q does not export MihomoScriptExecJSON", path)
	}
	free := dll.NewProc("MihomoScriptFreeString")
	if err := free.Find(); err != nil {
		return fmt.Errorf("script engine %q does not export MihomoScriptFreeString", path)
	}

	engineMu.Lock()
	defer engineMu.Unlock()
	engineDLL = dll
	engineExec = exec
	engineFree = free
	enginePath = path
	return nil
}

func execScriptJSON(input string) string {
	engineMu.Lock()
	exec, free := engineExec, engineFree
	engineMu.Unlock()
	if exec == nil || free == nil {
		return `{"kind":"error","error":"script engine not installed (download it on demand)"}`
	}

	cInput, err := syscall.BytePtrFromString(input)
	if err != nil {
		return `{"kind":"error","error":"script input is not valid for the C ABI"}`
	}
	ret, _, _ := exec.Call(uintptr(unsafe.Pointer(cInput)))
	if ret == 0 {
		return `{"kind":"error","error":"script engine returned null"}`
	}
	// The engine hands back a NUL-terminated C string it owns. Rebuild the
	// pointer once, then walk it with unsafe.Add: converting ret+offset back
	// into a pointer on every byte is what vet's unsafeptr check rejects, and
	// it would also defeat the check that keeps a real address from being
	// mistaken for an integer.
	var cstr unsafe.Pointer
	*(*uintptr)(unsafe.Pointer(&cstr)) = ret
	n := 0
	for *(*byte)(unsafe.Add(cstr, n)) != 0 {
		n++
	}
	// string() copies the bytes, so the buffer can be released right after.
	result := string(unsafe.Slice((*byte)(cstr), n))
	free.Call(ret)
	return result
}

func engineLoadedPath() string {
	engineMu.Lock()
	defer engineMu.Unlock()
	return enginePath
}
