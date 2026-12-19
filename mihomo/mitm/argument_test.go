package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	script "mihomo-hmos/core/bridge/script"
)

func writeArgumentManifest(t *testing.T, entries []map[string]interface{}) string {
	t.Helper()
	dir := t.TempDir()
	data, err := json.Marshal(map[string]interface{}{"scripts": entries})
	if err != nil {
		t.Fatalf("marshal manifest: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), data, 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	return dir
}

func runArgumentHook(t *testing.T, set *scriptSet) script.Request {
	t.Helper()
	req := script.Request{URL: "http://example.com/a", Method: "GET", Headers: map[string]string{}}
	out, synthetic, errs := runRequestHooks(set, req, 1024)
	if len(errs) > 0 {
		t.Fatalf("hook errors: %v", errs)
	}
	if synthetic != nil {
		t.Fatalf("unexpected synthetic response: %+v", synthetic)
	}
	return out
}

// TestHookSeesManifestArgument proves a module's [Argument] values survive the
// manifest → compiled hook → engine payload path.
func TestHookSeesManifestArgument(t *testing.T) {
	dir := writeArgumentManifest(t, []map[string]interface{}{{
		"name":  "arg",
		"phase": "request",
		"code":  `$request.headers["X-Arg"] = $argument.marker; $done({headers: $request.headers});`,
		"argument": map[string]string{
			"marker": "from-module",
		},
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("loadScripts: %v", err)
	}
	out := runArgumentHook(t, set)
	if got := out.Headers["X-Arg"]; got != "from-module" {
		t.Fatalf("X-Arg=%q, want from-module", got)
	}
}

// TestHookWithoutArgumentSeesEmptyObject keeps `$argument.key` from throwing
// for hooks that do not belong to a module.
func TestHookWithoutArgumentSeesEmptyObject(t *testing.T) {
	dir := writeArgumentManifest(t, []map[string]interface{}{{
		"name":  "plain",
		"phase": "request",
		"code":  `$done({headers: {"X-Type": typeof $argument, "X-Keys": String(Object.keys($argument).length)}});`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("loadScripts: %v", err)
	}
	out := runArgumentHook(t, set)
	if got := out.Headers["X-Type"]; got != "object" {
		t.Fatalf("typeof $argument=%q, want object", got)
	}
	if got := out.Headers["X-Keys"]; got != "0" {
		t.Fatalf("Object.keys($argument).length=%q, want 0", got)
	}
}

// TestManifestArgumentRejectedWhenOversized refuses to start a proxy whose
// manifest carries an argument a script should never receive.
func TestManifestArgumentRejectedWhenOversized(t *testing.T) {
	dir := writeArgumentManifest(t, []map[string]interface{}{{
		"name":  "big",
		"phase": "request",
		"code":  `$done({});`,
		"argument": map[string]string{
			"k": strings.Repeat("v", script.MaxArgumentValueLen+1),
		},
	}})
	if _, err := loadScripts(dir); err == nil || !strings.Contains(err.Error(), "big") {
		t.Fatalf("loadScripts must reject the oversized argument, got %v", err)
	}
}
