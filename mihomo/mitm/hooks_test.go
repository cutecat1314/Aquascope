package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	script "mihomo-hmos/core/bridge/script"
)

func writeManifest(t *testing.T, dir string, scripts []manifestScript) {
	t.Helper()
	data, err := json.Marshal(map[string]any{"scripts": scripts})
	if err != nil {
		t.Fatalf("marshal manifest: %v", err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), data, 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
}

func TestLoadScriptsEmptyDirIsNoop(t *testing.T) {
	set, err := loadScripts(filepath.Join(t.TempDir(), "missing"))
	if err != nil {
		t.Fatalf("missing dir must be a no-op: %v", err)
	}
	if set.HasRequest() || set.HasResponse() {
		t.Fatalf("expected empty script set, got %v", set.Names())
	}
}

func TestLoadScriptsRejectsUnknownPhase(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{Name: "bad", Phase: "mitm", Code: "$done({})"}})
	if _, err := loadScripts(dir); err == nil {
		t.Fatalf("unknown phase must fail")
	}
}

func TestRequestHookRewritesHeaders(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:  "inject",
		Phase: "request",
		Code:  `$request.headers["X-Hook"] = "yes"; $done($request);`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	req := script.Request{URL: "https://api.example.com/v1", Method: "GET", Headers: map[string]string{"Accept": "*/*"}}
	rewritten, synthetic, errs := runRequestHooks(set, req, 1<<20)
	if synthetic != nil {
		t.Fatalf("unexpected synthetic response")
	}
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if rewritten.Headers["X-Hook"] != "yes" {
		t.Fatalf("header rewrite lost: %v", rewritten.Headers)
	}
}

func TestRequestHookSyntheticResponse(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:  "block",
		Phase: "request",
		Code:  `$done({response: {status: 403, body: "blocked"}});`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	_, synthetic, errs := runRequestHooks(set, script.Request{URL: "https://blocked.example.com/", Method: "GET"}, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if synthetic == nil || synthetic.StatusCode != 403 || synthetic.Body != "blocked" {
		t.Fatalf("synthetic response not applied: %+v", synthetic)
	}
}

func TestResponseHookRewritesBody(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:         "rewrite",
		Phase:        "response",
		RequiresBody: true,
		Code:         `$done({body: "rewritten by hook"});`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	resp, errs := runResponseHooks(set, script.Request{URL: "https://example.com/", Method: "GET"},
		script.Response{StatusCode: 200, Headers: map[string]string{"Content-Type": "text/html"}, Body: "original"}, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if resp.Body != "rewritten by hook" {
		t.Fatalf("body not rewritten: %q", resp.Body)
	}
}

func TestResponseHookRequiresBodySkipsEmptyBody(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:         "needs-body",
		Phase:        "response",
		RequiresBody: true,
		Code:         `$done({body: "x"});`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	resp, errs := runResponseHooks(set, script.Request{URL: "https://example.com/"}, script.Response{StatusCode: 204}, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if resp.Body != "" {
		t.Fatalf("requires-body must skip empty bodies, got %q", resp.Body)
	}
}

func TestHookHostDisablesHTTPClient(t *testing.T) {
	host := newHookHost()
	if _, err := host.HTTP(script.Request{URL: "https://example.com"}); err == nil {
		t.Fatalf("HTTP must stay disabled inside MITM hooks")
	}
}

// Without requires-body, Surge hides the body from the script. The proxy must
// follow that contract instead of leaking whatever it happened to buffer.
func TestRequestHookBodyHiddenWithoutRequiresBody(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:  "echo-body",
		Phase: "request",
		Code:  `$request.url = $request.url + "?b=" + encodeURIComponent($request.body || ""); $done($request);`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	req := script.Request{URL: "https://api.example.com/v1", Method: "POST", Body: "secret"}
	rewritten, _, errs := runRequestHooks(set, req, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if rewritten.URL != "https://api.example.com/v1?b=" {
		t.Fatalf("body must be hidden without requires-body, got %q", rewritten.URL)
	}
}

// requires-body=true exposes the body, which is what response-rewriting and
// inspection scripts declare in their [Script] section.
func TestRequestHookBodyVisibleWithRequiresBody(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:         "echo-body",
		Phase:        "request",
		RequiresBody: true,
		Code:         `$request.url = $request.url + "?b=" + encodeURIComponent($request.body || ""); $done($request);`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	req := script.Request{URL: "https://api.example.com/v1", Method: "POST", Body: "secret"}
	rewritten, _, errs := runRequestHooks(set, req, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if rewritten.URL != "https://api.example.com/v1?b=secret" {
		t.Fatalf("requires-body must expose the body, got %q", rewritten.URL)
	}
}

// A header-only request hook returns $request whose body is hidden. The proxy
// must keep the real body instead of forwarding an empty one.
func TestRequestHookWithoutRequiresBodyKeepsOriginalBody(t *testing.T) {
	dir := t.TempDir()
	writeManifest(t, dir, []manifestScript{{
		Name:  "add-header",
		Phase: "request",
		Code:  `$request.headers["X-Hook"] = "yes"; $done($request);`,
	}})
	set, err := loadScripts(dir)
	if err != nil {
		t.Fatalf("load scripts: %v", err)
	}
	req := script.Request{URL: "https://api.example.com/v1", Method: "POST", Body: "name=alice"}
	rewritten, _, errs := runRequestHooks(set, req, 1<<20)
	if len(errs) != 0 {
		t.Fatalf("unexpected hook errors: %v", errs)
	}
	if rewritten.Body != "name=alice" {
		t.Fatalf("body must be preserved, got %q", rewritten.Body)
	}
	if rewritten.Headers["X-Hook"] != "yes" {
		t.Fatalf("header rewrite lost: %v", rewritten.Headers)
	}
}
