//go:build cgo

package native_bridge

/*
#include <stdlib.h>

typedef void (*core_event_cb)(const char* msg);

static void invoke_event_cb(core_event_cb fn, const char* msg) {
  if (fn != NULL) {
    fn(msg);
  }
}
*/
import "C"
import (
	"sync"
	"unsafe"
)

const remoteEventLimit = 2048

var (
	callbackMu    sync.RWMutex
	eventCallback C.core_event_cb

	remoteMode   bool
	remoteMutex  sync.Mutex
	remoteEvents []string
)

// SetEventCallback registers or clears (when fn == nil) the C callback used by
// the NAPI bridge's napi_threadsafe_function to push JSON frames to ArkTS.
func SetEventCallback(fn unsafe.Pointer) {
	callbackMu.Lock()
	eventCallback = C.core_event_cb(fn)
	callbackMu.Unlock()
}

// ClearEventCallback detaches the native event callback and clears buffered events.
func ClearEventCallback() {
	SetEventCallback(nil)
	SetRemoteMode(false)
}

// HasEventCallback reports whether a native C callback is currently attached.
func HasEventCallback() bool {
	callbackMu.RLock()
	ok := eventCallback != nil
	callbackMu.RUnlock()
	return ok
}

// HasReceiver reports whether either the NAPI threadsafe callback or the
// buffered remote queue is active to receive core events.
func HasReceiver() bool {
	return HasEventCallback() || IsRemoteMode()
}

func SetRemoteMode(on bool) {
	remoteMutex.Lock()
	defer remoteMutex.Unlock()
	remoteMode = on
	if !on {
		remoteEvents = nil
	}
}

func IsRemoteMode() bool {
	remoteMutex.Lock()
	defer remoteMutex.Unlock()
	return remoteMode
}

func appendRemoteEvent(msg string) {
	remoteMutex.Lock()
	defer remoteMutex.Unlock()
	if len(remoteEvents) >= remoteEventLimit {
		remoteEvents = remoteEvents[1:]
	}
	remoteEvents = append(remoteEvents, msg)
}

// PollEvents drains and returns buffered JSON event frames.
func PollEvents() []string {
	remoteMutex.Lock()
	defer remoteMutex.Unlock()
	if len(remoteEvents) == 0 {
		return nil
	}
	events := remoteEvents
	remoteEvents = nil
	return events
}

// SendToPort delivers an ActionResult/Message frame to the registered NAPI C
// callback (napi_threadsafe_function) and/or the remote ring buffer. Zero Dart
// symbols or Dart VM dependencies remain.
func SendToPort(_ int64, msg string) bool {
	delivered := false

	// Copy callback under lock and invoke after releasing it. This prevents an
	// ABBA deadlock with ClearEventCallback/ClearEventCallbackLocked while a
	// Go goroutine is delivering an event to the NAPI threadsafe function.
	callbackMu.RLock()
	cb := eventCallback
	callbackMu.RUnlock()

	if cb != nil {
		cstr := C.CString(msg)
		C.invoke_event_cb(cb, cstr)
		C.free(unsafe.Pointer(cstr))
		delivered = true
	}

	if IsRemoteMode() {
		appendRemoteEvent(msg)
		delivered = true
	}

	return delivered
}
