package main

import (
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func writeAllowFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatalf("write allow file: %v", err)
	}
}

// intercepted performs one CONNECT through the proxy and reports whether the
// host was taken to the decryption pipeline (the name does not resolve, so the
// exchange fails afterwards; the record still says which path it took).
func intercepted(t *testing.T, p *Proxy, proxyURL *url.URL, host string) bool {
	t.Helper()
	before := len(p.Recent(0))
	client := clientThrough(t, p, proxyURL, testRoots(p))
	resp, err := client.Get("https://" + host + "/probe")
	if err == nil {
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		records := p.Recent(0)
		if len(records) > before {
			return !records[len(records)-1].Tunneled
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("no record for %s", host)
	return false
}

func startFileProxy(t *testing.T, allowFile string) (*Proxy, *url.URL) {
	t.Helper()
	return startProxyWith(t, Config{AllowHostsFile: allowFile})
}

func awaitIntercept(t *testing.T, p *Proxy, host string, want bool, what string) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if p.interceptHost(host) == want {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("%s: interceptHost(%q) = %v, want %v", what, host, !want, want)
}

func TestParseAllowFileTextAcceptsTheAppSeparatorsAndDeduplicates(t *testing.T) {
	got := parseAllowFileText(" A.Test,\nb.test;c.test\n\na.test  *.Example.ORG\t")
	want := []string{"a.test", "b.test", "c.test", "*.example.org"}
	if len(got) != len(want) {
		t.Fatalf("patterns = %q, want %q", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("patterns = %q, want %q", got, want)
		}
	}
	if len(parseAllowFileText(" \n\t,;")) != 0 {
		t.Fatalf("an empty document must give no pattern: %q", parseAllowFileText(" \n\t,;"))
	}
}

func TestAllowFileModeInterceptsOnlyListedHostsAndFollowsTheFile(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	p, proxyURL := startFileProxy(t, file)

	if !intercepted(t, p, proxyURL, "a.test") {
		t.Fatal("a.test is listed and must be intercepted")
	}
	if intercepted(t, p, proxyURL, "b.test") {
		t.Fatal("b.test is not listed and must be tunnelled")
	}

	// The page writes the new list; no restart.
	writeAllowFile(t, file, "b.test\n*.wild.example\n")
	awaitIntercept(t, p, "b.test", true, "the new list must be picked up from the file")
	awaitIntercept(t, p, "a.test", false, "the removed host must stop being intercepted")
	if !intercepted(t, p, proxyURL, "b.test") {
		t.Fatal("b.test is listed now and must be intercepted")
	}
	if intercepted(t, p, proxyURL, "a.test") {
		t.Fatal("a.test was removed and must be tunnelled now")
	}
	if p.interceptHost("deep.wild.example") == false || p.interceptHost("wild.example") {
		t.Fatalf("wildcard pattern from the file: deep.wild.example=%v wild.example=%v",
			p.interceptHost("deep.wild.example"), p.interceptHost("wild.example"))
	}
}

func TestAllowFileEmptyMeansNoHost(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	p, proxyURL := startFileProxy(t, file)

	// Unlike an empty Config.AllowHosts, an empty file is not "every host".
	writeAllowFile(t, file, "")
	awaitIntercept(t, p, "a.test", false, "an emptied list must intercept nothing")
	for _, host := range []string{"a.test", "anything.example", "127.0.0.1"} {
		if intercepted(t, p, proxyURL, host) {
			t.Fatalf("%s was intercepted with an empty allow file", host)
		}
	}
}

func TestAllowFileUnreadableKeepsThePreviousList(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	p, proxyURL := startFileProxy(t, file)

	if err := os.Remove(file); err != nil {
		t.Fatalf("remove allow file: %v", err)
	}
	time.Sleep(2 * allowFilePollInterval)
	if !p.interceptHost("a.test") || p.interceptHost("b.test") {
		t.Fatal("an unreadable allow file must leave the previous list in place")
	}
	if !intercepted(t, p, proxyURL, "a.test") {
		t.Fatal("the previous list must still be in force")
	}
	// A file that cannot be read at start is a configuration error instead.
	_, err := Start(Config{CADir: t.TempDir(), AllowHostsFile: file})
	if err == nil || !strings.Contains(err.Error(), "allow hosts file") {
		t.Fatalf("missing allow file at start: err = %v", err)
	}
}

func TestAllowHostsAndAllowHostsFileAreAlternatives(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	_, err := Start(Config{CADir: t.TempDir(), AllowHosts: []string{"x.test"}, AllowHostsFile: file})
	if err == nil || !strings.Contains(err.Error(), "alternatives") {
		t.Fatalf("err = %v, want the alternatives refusal", err)
	}
	// The list form keeps its meaning: empty intercepts every host.
	if (&Proxy{}).interceptHost("anything.example") != true {
		t.Fatal("an empty Config.AllowHosts must still intercept every host")
	}
}

func TestStopEndsTheAllowFileWatcher(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	p, _ := startFileProxy(t, file)
	done := make(chan struct{})
	go func() {
		p.Stop()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("Stop did not return: the allow-list watcher kept it waiting")
	}
	// Nothing is read any more after Stop.
	writeAllowFile(t, file, "b.test\n")
	time.Sleep(2 * allowFilePollInterval)
	if p.interceptHost("b.test") {
		t.Fatal("the allow list changed after Stop")
	}
}

func TestAllowFileWithHTTP2Client(t *testing.T) {
	file := filepath.Join(t.TempDir(), "allow.txt")
	writeAllowFile(t, file, "a.test\n")
	p, proxyURL := startFileProxy(t, file)

	before := len(p.Recent(0))
	client := h2OnlyClient(t, p, proxyURL)
	resp, err := client.Get("https://a.test/h2")
	if err == nil {
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		records := p.Recent(0)
		if len(records) > before {
			if records[len(records)-1].Tunneled {
				t.Fatal("the h2 client's listed host was tunnelled instead of intercepted")
			}
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("no record for the h2 probe")
}
