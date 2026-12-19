// Package main builds the on-demand Surge script engine as a standalone
// shared object (libmihomo_script.so). The kernel loads it with dlopen only
// after the ArkTS side downloaded and verified the file, so the released HAP
// does not carry the ~17MB goja runtime.
//
// Contract: two C symbols, no ABI coupling to the kernel.
//
//	MihomoScriptExecJSON(input *C.char) *C.char  // JSON in, JSON decision out
//	MihomoScriptFreeString(p *C.char)            // release the returned string
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	script "mihomo-hmos/core/bridge/script"
)

//export MihomoScriptExecJSON
func MihomoScriptExecJSON(input *C.char) *C.char {
	if input == nil {
		return C.CString(`{"kind":"error","error":"input is required"}`)
	}
	return C.CString(script.ExecuteJSON(C.GoString(input)))
}

//export MihomoScriptFreeString
func MihomoScriptFreeString(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func main() {}
