package main

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func writeManifestText(t *testing.T, dir, content string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), []byte(content), 0o644); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
}

func TestParseRewriteLineAndApply(t *testing.T) {
	line, err := parseRewriteLine(`^https://a\.example/(.*)$ https://b.example/$1 302`)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if line.status != 302 {
		t.Fatalf("status = %d", line.status)
	}
	set := &scriptSet{rewrites: []*rewriteRule{line}}
	target, status, ok := set.RewriteRequest("https://a.example/path?q=1")
	if !ok || status != 302 || target != "https://b.example/path?q=1" {
		t.Fatalf("rewrite = %q status=%d ok=%v", target, status, ok)
	}
	target, status, ok = set.RewriteRequest("https://other.example/")
	if ok || status != 0 || target != "https://other.example/" {
		t.Fatalf("unexpected match: %q %d %v", target, status, ok)
	}
}

func TestParseRewriteLineRejectsBadInput(t *testing.T) {
	if _, err := parseRewriteLine("only-pattern"); err == nil {
		t.Fatal("expected pattern+replacement error")
	}
	if _, err := parseRewriteLine("^a b 200"); err == nil {
		t.Fatal("expected status range error")
	}
	if _, err := parseRewriteLine("([ b"); err == nil {
		t.Fatal("expected regex error")
	}
}

func TestRewriteRedirectAnswersWithoutOrigin(t *testing.T) {
	dir := t.TempDir()
	writeManifestText(t, dir, `{"scripts":[],"rewrites":["^http://old\\.example/(.*)$ https://new.example/moved/$1 302"]}`)
	p, err := Start(Config{
		Listen:       "127.0.0.1:0",
		CADir:        filepath.Join(dir, "ca"),
		CaptureDir:   filepath.Join(dir, "bodies"),
		ScriptsDir:   dir,
		MaxBodyBytes: 1 << 20,
		MaxRecords:   10,
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	defer p.Stop()

	conn, err := net.Dial("tcp", p.Addr())
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer conn.Close()
	if _, err := fmt.Fprintf(conn, "GET http://old.example/from?a=1 HTTP/1.1\r\nHost: old.example\r\nConnection: close\r\n\r\n"); err != nil {
		t.Fatalf("write: %v", err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatalf("read response: %v", err)
	}
	if resp.StatusCode != http.StatusFound {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	if loc := resp.Header.Get("Location"); loc != "https://new.example/moved/from?a=1" {
		t.Fatalf("location = %q", loc)
	}
}

func TestRewriteWithoutStatusForwardsToNewURL(t *testing.T) {
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "path="+r.URL.Path)
	}))
	defer origin.Close()
	port := origin.Listener.Addr().(*net.TCPAddr).Port

	dir := t.TempDir()
	manifest := fmt.Sprintf(`{"scripts":[],"rewrites":["^http://127\\.0\\.0\\.1:%d/old$ http://127.0.0.1:%d/new"]}`, port, port)
	writeManifestText(t, dir, manifest)
	p, err := Start(Config{
		Listen:       "127.0.0.1:0",
		CADir:        filepath.Join(dir, "ca"),
		CaptureDir:   filepath.Join(dir, "bodies"),
		ScriptsDir:   dir,
		MaxBodyBytes: 1 << 20,
		MaxRecords:   10,
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	defer p.Stop()

	conn, err := net.Dial("tcp", p.Addr())
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	defer conn.Close()
	url := fmt.Sprintf("http://127.0.0.1:%d/old", port)
	if _, err := fmt.Fprintf(conn, "GET %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nConnection: close\r\n\r\n", url, port); err != nil {
		t.Fatalf("write: %v", err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatalf("read response: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	if string(body) != "path=/new" {
		t.Fatalf("body = %q", string(body))
	}
}

func startRuleProxy(t *testing.T, dir string) *Proxy {
	t.Helper()
	p, err := Start(Config{
		Listen:       "127.0.0.1:0",
		CADir:        filepath.Join(dir, "ca"),
		CaptureDir:   filepath.Join(dir, "bodies"),
		ScriptsDir:   dir,
		MaxBodyBytes: 1 << 20,
		MaxRecords:   10,
	})
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	return p
}

func roundTrip(t *testing.T, p *Proxy, rawURL, host string) *http.Response {
	t.Helper()
	conn, err := net.Dial("tcp", p.Addr())
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	if _, err := fmt.Fprintf(conn, "GET %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", rawURL, host); err != nil {
		t.Fatalf("write: %v", err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatalf("read response: %v", err)
	}
	t.Cleanup(func() { _ = resp.Body.Close() })
	return resp
}

// A URL-level block rule must answer before any origin connection is attempted.
func TestBlockAnswersForbiddenWithoutOrigin(t *testing.T) {
	dir := t.TempDir()
	writeManifestText(t, dir, `{"scripts":[],"blocks":["^http://blocked\\.example/.*$"]}`)
	p := startRuleProxy(t, dir)
	defer p.Stop()

	resp := roundTrip(t, p, "http://blocked.example/ads.js", "blocked.example")
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	body, _ := io.ReadAll(resp.Body)
	if string(body) != "Blocked by Aquascope" {
		t.Fatalf("body = %q", string(body))
	}
}

// A Map Local rule answers with the configured status, headers and body.
func TestMapServesLocalResponse(t *testing.T) {
	dir := t.TempDir()
	writeManifestText(t, dir, `{"scripts":[],"maps":[{"pattern":"^http://mapped\\.example/v1/.*$",`+
		`"status":201,"headers":["X-Map: local"],"headersJson":"{\"Content-Type\":\"application/json\"}",`+
		`"body":"{\"ok\":true}"}]}`)
	p := startRuleProxy(t, dir)
	defer p.Stop()

	resp := roundTrip(t, p, "http://mapped.example/v1/users", "mapped.example")
	if resp.StatusCode != 201 {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	if got := resp.Header.Get("X-Map"); got != "local" {
		t.Fatalf("X-Map = %q", got)
	}
	if got := resp.Header.Get("Content-Type"); got != "application/json" {
		t.Fatalf("Content-Type = %q", got)
	}
	body, _ := io.ReadAll(resp.Body)
	if string(body) != `{"ok":true}` {
		t.Fatalf("body = %q", string(body))
	}
}

func TestLoadScriptsRejectsInvalidBlockAndMapEntries(t *testing.T) {
	dir := t.TempDir()
	writeManifestText(t, dir, `{"scripts":[],"blocks":["([ bad"]}`)
	if _, err := loadScripts(dir); err == nil {
		t.Fatal("expected block regex error")
	}
	writeManifestText(t, dir, `{"scripts":[],"maps":[{"pattern":"^http://x/","status":99,"body":"b"}]}`)
	if _, err := loadScripts(dir); err == nil {
		t.Fatal("expected map status error")
	}
	writeManifestText(t, dir, `{"scripts":[],"maps":[{"pattern":"^http://x/","headers":["broken"],"body":"b"}]}`)
	if _, err := loadScripts(dir); err == nil {
		t.Fatal("expected map header error")
	}
}
