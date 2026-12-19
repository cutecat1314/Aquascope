// Package main is the c-shared entry point for the mihomo kernel on HarmonyOS.
//
// It is deliberately thin (see docs/BUILD.md): every exported function is a
// small wrapper over the upstream mihomo APIs, so a mihomo upgrade only needs
// this adapter re-checked instead of any client code.
//
// Build (see core/build_so.ps1):
//
//	GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1 CC=<ohos-ndk-clang> \
//	go build -buildmode=c-shared -tags "with_gvisor" -o libmihomo.so .
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"errors"
	"fmt"
	"path/filepath"
	"sync"
	"unsafe"

	"github.com/metacubex/mihomo/config"
	C2 "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/log"
	logrus "github.com/sirupsen/logrus"
)

// Upstream ApplyConfig logs listener failures instead of returning them. Keep
// its synchronous error so a ready REST controller cannot hide a failed TUN.
type runtimeErrors struct {
	mu      sync.Mutex
	message string
}

var listenerErrors = &runtimeErrors{}

func (h *runtimeErrors) Levels() []logrus.Level { return []logrus.Level{logrus.ErrorLevel} }
func (h *runtimeErrors) Fire(entry *logrus.Entry) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.message = entry.Message
	return nil
}
func (h *runtimeErrors) take() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	message := h.message
	h.message = ""
	return message
}
func init() { logrus.AddHook(listenerErrors) }

var (
	mu       sync.Mutex
	homeDir  string
	inited   bool
	running  bool
	lastErr  string
	buildTag = "" // filled by CI for diagnostics only
)

func setErr(err error) C.int {
	if err == nil {
		lastErr = ""
		return 0
	}
	lastErr = err.Error()
	return 1
}

// mihomo_version returns the kernel version string. The caller owns the memory
// and must release it with mihomo_free_string.
//
//export mihomo_version
func mihomo_version() *C.char {
	return C.CString(fmt.Sprintf("%s meta=%v", C2.Version, C2.Meta))
}

// mihomo_build_info returns version/build time/host info for logs and the
// /version comparison in docs/INTERFACE_DEVIATIONS.md.
//
//export mihomo_build_info
func mihomo_build_info() *C.char {
	return C.CString(fmt.Sprintf("mihomo=%s buildTime=%s tag=%s", C2.Version, C2.BuildTime, buildTag))
}

// mihomo_free_string releases a string returned by this library.
//
//export mihomo_free_string
func mihomo_free_string(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

// mihomo_last_error returns the most recent error message (empty when the last
// call succeeded). The caller owns the memory.
//
//export mihomo_last_error
func mihomo_last_error() *C.char {
	mu.Lock()
	defer mu.Unlock()
	return C.CString(lastErr)
}

// mihomo_init prepares the home directory (config.yaml and friends live there)
// and must be called once before mihomo_start. It is idempotent.
//
//export mihomo_init
func mihomo_init(dir *C.char) C.int {
	mu.Lock()
	defer mu.Unlock()

	if dir == nil {
		return setErr(errors.New("home directory is required"))
	}
	path := C.GoString(dir)
	if path == "" {
		return setErr(errors.New("home directory is empty"))
	}
	if inited && path == homeDir {
		return 0
	}

	C2.SetHomeDir(path)
	C2.SetConfig(filepath.Join(path, "config.yaml"))
	if err := config.Init(C2.Path.HomeDir()); err != nil {
		return setErr(fmt.Errorf("config init failed: %w", err))
	}
	homeDir = path
	inited = true
	return 0
}

// mihomo_start parses the YAML payload and applies it. The payload is the whole
// config document, so the caller decides whether it came from a subscription,
// the UI, or the minimal template. Re-entrant: calling it again hot-reloads.
//
//export mihomo_start
func mihomo_start(yamlData *C.char, length C.int) C.int {
	mu.Lock()
	defer mu.Unlock()

	if !inited {
		return setErr(errors.New("mihomo_init must be called first"))
	}
	if yamlData == nil || length <= 0 {
		return setErr(errors.New("config payload is empty"))
	}

	buf := C.GoBytes(unsafe.Pointer(yamlData), length)
	cfg, err := executor.ParseWithBytes(buf)
	if err != nil {
		return setErr(fmt.Errorf("config parse failed: %w", err))
	}

	listenerErrors.take()
	hub.ApplyConfig(cfg)
	running = true
	if cfg.General.Tun.Enable && !listener.GetTunConf().Enable {
		reason := listenerErrors.take()
		if reason == "" {
			reason = "TUN listener did not become active"
		}
		stopKernel()
		return setErr(errors.New(reason))
	}
	lastErr = ""
	return 0
}

// mihomo_stop shuts the kernel down (listeners, TUN, providers). Safe to call
// when not running; after it returns the caller may start again.
//
//export mihomo_stop
func mihomo_stop() C.int {
	mu.Lock()
	defer mu.Unlock()

	return setErr(stopKernel())
}

func stopKernel() error {
	if !running {
		return nil
	}
	// Upstream Shutdown only closes TUN (the CLI then exits). A c-shared
	// runtime must also disable its REST, DNS and proxy listeners before reuse.
	idle, err := executor.ParseWithBytes([]byte("mode: direct\nmixed-port: 0\nallow-lan: false\nipv6: false\ndns:\n  enable: false\ntun:\n  enable: false\n"))
	if err != nil {
		return fmt.Errorf("stop config: %w", err)
	}
	hub.ApplyConfig(idle)
	executor.Shutdown()
	running = false
	return nil
}

// mihomo_is_running reports 1 while a config is applied.
//
//export mihomo_is_running
func mihomo_is_running() C.int {
	mu.Lock()
	defer mu.Unlock()
	if running {
		return 1
	}
	return 0
}

// mihomo_set_log_level maps 0=info 1=warning 2=error 3=debug 4=silent.
//
//export mihomo_set_log_level
func mihomo_set_log_level(level C.int) C.int {
	switch int(level) {
	case 0:
		log.SetLevel(log.INFO)
	case 1:
		log.SetLevel(log.WARNING)
	case 2:
		log.SetLevel(log.ERROR)
	case 3:
		log.SetLevel(log.DEBUG)
	case 4:
		log.SetLevel(log.SILENT)
	default:
		return setErr(fmt.Errorf("unknown log level %d", int(level)))
	}
	return 0
}

// mihomo_script_exec runs one Surge-compatible script against a request or
// response model and returns a JSON decision. The engine itself is an
// on-demand shared object (see engine_loader.go); this export only routes.
//
//export mihomo_script_exec
func mihomo_script_exec(input *C.char) *C.char {
	if input == nil {
		return C.CString(`{"kind":"error","error":"input is required"}`)
	}
	return C.CString(execScriptJSON(C.GoString(input)))
}

// mihomo_script_install loads the on-demand script engine from an absolute
// path (the ArkTS side verifies the SHA-256 before calling it). Idempotent for
// the same path; switching paths closes the previous handle.
//
//export mihomo_script_install
func mihomo_script_install(path *C.char) C.int {
	mu.Lock()
	defer mu.Unlock()
	if path == nil {
		return setErr(errors.New("script engine path is required"))
	}
	err := installScriptEngine(C.GoString(path))
	if err != nil {
		lastErr = err.Error()
		return 1
	}
	lastErr = ""
	return 0
}

func main() {}
