//go:build cgo && !windows

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"unsafe"
)

var (
	currentProxy *Proxy
	lastMITMErr  string
)

func setErr(err error) C.int {
	if err == nil {
		lastMITMErr = ""
		return 0
	}
	lastMITMErr = err.Error()
	return 1
}

// mitm_start starts (or restarts) the loopback MITM proxy. jsonConfig is a
// Config document; the caller owns the string.
//
//export mitm_start
func mitm_start(jsonConfig *C.char) C.int {
	if jsonConfig == nil {
		return setErr(errorsNew("config is required"))
	}
	var cfg Config
	if err := json.Unmarshal([]byte(C.GoString(jsonConfig)), &cfg); err != nil {
		return setErr(err)
	}
	if currentProxy != nil {
		currentProxy.Stop()
		currentProxy = nil
	}
	p, err := Start(cfg)
	if err != nil {
		return setErr(err)
	}
	currentProxy = p
	return setErr(nil)
}

// mitm_stop stops the proxy and releases its listener.
//
//export mitm_stop
func mitm_stop() C.int {
	if currentProxy != nil {
		currentProxy.Stop()
		currentProxy = nil
	}
	return setErr(nil)
}

// mitm_status_json returns {"running":...} JSON; the caller frees it with
// mitm_free_string.
//
//export mitm_status_json
func mitm_status_json() *C.char {
	if currentProxy == nil {
		return C.CString(`{"running":false,"caPath":"","records":0}`)
	}
	return C.CString(currentProxy.StatusJSON())
}

// mitm_recent_json returns the newest captured records as a JSON array.
//
//export mitm_recent_json
func mitm_recent_json(limit C.int) *C.char {
	if currentProxy == nil {
		return C.CString("[]")
	}
	return C.CString(currentProxy.rec.recentJSON(int(limit)))
}

// mitm_ca_path returns the CA certificate path (empty until started).
//
//export mitm_ca_path
func mitm_ca_path() *C.char {
	if currentProxy == nil {
		return C.CString("")
	}
	return C.CString(currentProxy.CAPath())
}

// mitm_ensure_ca generates ca.crt and ca.key in caDir if missing (or replaces
// an incomplete pair) without binding any network port. An invalid existing
// pair is kept and reported for explicit reset. Returns the
// path to ca.crt on success, or "" on failure (details in mitm_last_error).
//
//export mitm_ensure_ca
func mitm_ensure_ca(caDir *C.char) *C.char {
	if caDir == nil {
		_ = setErr(errorsNew("caDir is required"))
		return C.CString("")
	}
	dir := strings.TrimSpace(C.GoString(caDir))
	if dir == "" {
		_ = setErr(errorsNew("caDir is required"))
		return C.CString("")
	}
	if _, err := loadOrCreateCA(dir); err != nil {
		_ = setErr(err)
		return C.CString("")
	}
	_ = setErr(nil)
	return C.CString(filepath.Join(dir, "ca.crt"))
}

// mitm_clean_bodies prunes captured body files to the newest keep entries.
//
//export mitm_clean_bodies
func mitm_clean_bodies(keep C.int) C.int {
	if currentProxy == nil {
		return 0
	}
	return C.int(currentProxy.rec.cleanBodies(int(keep)))
}

// mitm_body_preview_json turns one captured body file into a readable preview.
// jsonRequest is a bodyPreviewRequest document; the reply is a bodyPreviewResult
// document. The caller frees it with mitm_free_string.
//
//export mitm_body_preview_json
func mitm_body_preview_json(jsonRequest *C.char) *C.char {
	if jsonRequest == nil {
		return C.CString(`{"ok":false,"kind":"error","reason":"request is required"}`)
	}
	return C.CString(previewBodyJSON(C.GoString(jsonRequest)))
}

// mitm_last_error returns the last start/stop error (empty when clean).
//
//export mitm_last_error
func mitm_last_error() *C.char {
	return C.CString(lastMITMErr)
}

// mitm_free_string releases a string returned by this library.
//
//export mitm_free_string
func mitm_free_string(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func errorsNew(message string) error { return &simpleError{message} }

type simpleError struct{ message string }

func (e *simpleError) Error() string { return e.message }

func main() {}
