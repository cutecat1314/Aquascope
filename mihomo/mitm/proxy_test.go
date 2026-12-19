package main

import (
	"crypto/tls"
	"encoding/pem"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func startTestProxy(t *testing.T, allow []string, maxBody int64, upstreamCAPaths ...string) (*Proxy, *url.URL) {
	t.Helper()
	dir := t.TempDir()
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           filepath.Join(dir, "ca"),
		CaptureDir:      filepath.Join(dir, "bodies"),
		AllowHosts:      allow,
		MaxBodyBytes:    maxBody,
		MaxRecords:      50,
		BodyKeep:        20,
		UpstreamCAPaths: upstreamCAPaths,
	})
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	return p, &url.URL{Scheme: "http", Host: p.Addr()}
}

// originCAFile writes the self-signed certificate of an httptest TLS server to
// a PEM file so the proxy can trust that origin explicitly.
func originCAFile(t *testing.T, srv *httptest.Server) string {
	t.Helper()
	cert := srv.Certificate()
	if cert == nil {
		t.Fatal("origin has no certificate")
	}
	path := filepath.Join(t.TempDir(), "origin-ca.pem")
	data := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert.Raw})
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatalf("write origin CA: %v", err)
	}
	return path
}

func clientThrough(t *testing.T, p *Proxy, proxyURL *url.URL, rootCAs *tls.Config) *http.Client {
	t.Helper()
	cfg := &tls.Config{MinVersion: tls.VersionTLS12}
	if rootCAs != nil {
		cfg = rootCAs.Clone()
	}
	cfg.ServerName = ""
	tr := &http.Transport{
		Proxy:           http.ProxyURL(proxyURL),
		TLSClientConfig: cfg,
	}
	return &http.Client{Transport: tr, Timeout: 20 * time.Second}
}

func waitRecords(t *testing.T, p *Proxy, want int) []sessionRecord {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if records := p.Recent(10); len(records) >= want {
			return records
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %d record(s), got %d", want, len(p.Recent(10)))
	return nil
}

func TestInterceptCapturesDecryptedExchange(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "" {
			t.Errorf("origin did not receive Authorization header")
		}
		w.Header().Set("Set-Cookie", "sid=topsecret")
		_, _ = io.WriteString(w, "hello-from-origin")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	req, _ := http.NewRequest(http.MethodGet, origin.URL+"/api/data?x=1", nil)
	req.Header.Set("Authorization", "Bearer abc123")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "hello-from-origin" {
		t.Fatalf("body = %q", body)
	}

	records := waitRecords(t, p, 1)
	if len(records) != 1 {
		t.Fatalf("records = %d, want 1", len(records))
	}
	rec := records[0]
	if rec.Status != 200 || rec.Tunneled || rec.Path != "/api/data?x=1" {
		t.Fatalf("unexpected record: %+v", rec)
	}
	if got := rec.ReqHeaders["Authorization"]; len(got) != 1 || got[0] != "***" {
		t.Fatalf("request Authorization not masked: %v", got)
	}
	if got := rec.RespHeaders["Set-Cookie"]; len(got) != 1 || got[0] != "***" {
		t.Fatalf("response Set-Cookie not masked: %v", got)
	}
	if rec.RespBodyFile == "" {
		t.Fatalf("expected captured response body file")
	}
	captured, err := os.ReadFile(rec.RespBodyFile)
	if err != nil {
		t.Fatalf("read captured body: %v", err)
	}
	if string(captured) != "hello-from-origin" {
		t.Fatalf("captured body = %q", captured)
	}
}

func TestNonAllowlistedHostIsTunneled(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "should-not-be-decrypted")
	}))
	defer origin.Close()

	// Allow list does not include 127.0.0.1 => blind tunnel, so the client must
	// trust the origin certificate (not the proxy CA).
	p, proxyURL := startTestProxy(t, []string{"*.example.com"}, 1<<20)
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs})

	resp, err := client.Get(origin.URL + "/secret")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "should-not-be-decrypted" {
		t.Fatalf("body = %q", body)
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	if len(records) != 1 || !records[0].Tunneled {
		t.Fatalf("expected one tunneled record, got %+v", records)
	}
	if records[0].RespBodyFile != "" {
		t.Fatalf("tunneled connection must not store decrypted body")
	}
	if records[0].ReqBytes == 0 || records[0].RespBytes == 0 {
		t.Fatalf("tunneled bytes not counted: %+v", records[0])
	}
}

func TestBodyCaptureIsCapped(t *testing.T) {
	payload := strings.Repeat("a", 10000)
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, payload)
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1024, originCAFile(t, origin))
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/big")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if len(body) != len(payload) {
		t.Fatalf("client body truncated: %d != %d", len(body), len(payload))
	}
	client.CloseIdleConnections()
	rec := waitRecords(t, p, 1)[0]
	if !rec.Truncated {
		t.Fatalf("record should be marked truncated")
	}
	info, err := os.Stat(rec.RespBodyFile)
	if err != nil {
		t.Fatalf("stat body: %v", err)
	}
	if info.Size() != 1024 {
		t.Fatalf("captured body size = %d, want 1024", info.Size())
	}
}

func TestStopReleasesListener(t *testing.T) {
	p, _ := startTestProxy(t, nil, 1024)
	addr := p.Addr()
	p.Stop()
	conn, err := net.DialTimeout("tcp", addr, 500*time.Millisecond)
	if err == nil {
		conn.Close()
		t.Fatalf("listener still accepting after Stop")
	}
}

func TestInterceptHostMatching(t *testing.T) {
	p := &Proxy{cfg: Config{AllowHosts: []string{"*.example.com", "api.test.dev"}}}
	cases := map[string]bool{
		"a.example.com":  true,
		"example.com":    false,
		"api.test.dev":   true,
		"other.test.dev": false,
		"b.a.example.c":  false,
	}
	for host, want := range cases {
		if got := p.interceptHost(host); got != want {
			t.Errorf("interceptHost(%q) = %v, want %v", host, got, want)
		}
	}
	if (&Proxy{cfg: Config{}}).interceptHost("anything") != true {
		t.Errorf("empty allow list must intercept all")
	}
	if (&Proxy{cfg: Config{AllowHosts: []string{"*"}}}).interceptHost("anything") != true {
		t.Errorf("* must match everything")
	}
}

func TestOriginCertificateIsVerified(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "must-not-be-reached")
	}))
	defer origin.Close()

	// No extra trust anchor: the origin certificate is self-signed, so the
	// upstream leg must fail closed instead of silently skipping verification.
	p, proxyURL := startTestProxy(t, nil, 1<<20)
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/secret")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502 (body=%q)", resp.StatusCode, string(body))
	}
	if !strings.Contains(string(body), "tls handshake") || !strings.Contains(string(body), "x509") {
		t.Fatalf("502 body should carry the x509 verification error, got %q", string(body))
	}
	if strings.Contains(string(body), "must-not-be-reached") {
		t.Fatalf("untrusted origin response leaked: %q", string(body))
	}
	rec := waitRecords(t, p, 1)[0]
	if rec.Status != 0 || !strings.Contains(rec.Error, "tls handshake") {
		t.Fatalf("record should report TLS handshake failure, got %+v", rec)
	}
}

func TestUpstreamTrustDirectoryAddsAnchors(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "trusted-via-directory")
	}))
	defer origin.Close()

	cert := origin.Certificate()
	dir := t.TempDir()
	path := filepath.Join(dir, "origin.pem")
	if err := os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert.Raw}), 0600); err != nil {
		t.Fatalf("write origin cert: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "README"), []byte("not a certificate"), 0600); err != nil {
		t.Fatalf("write unrelated file: %v", err)
	}

	p, proxyURL := startTestProxy(t, nil, 1<<20, dir)
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/ok")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || string(body) != "trusted-via-directory" {
		t.Fatalf("status=%d body=%q", resp.StatusCode, string(body))
	}
}

func TestStartRejectsMissingOrEmptyTrustPath(t *testing.T) {
	dir := t.TempDir()
	base := Config{Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca")}

	missing := base
	missing.UpstreamCAPaths = []string{filepath.Join(dir, "no-such-ca.pem")}
	if _, err := Start(missing); err == nil {
		t.Fatal("Start should reject a missing upstream trust path")
	}

	empty := filepath.Join(dir, "empty-ca-dir")
	if err := os.Mkdir(empty, 0700); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	noCerts := base
	noCerts.UpstreamCAPaths = []string{empty}
	if _, err := Start(noCerts); err == nil {
		t.Fatal("Start should reject a trust directory without certificates")
	}
}

// A client that does not trust the proxy CA (user CA not installed, certificate
// pinning) aborts the handshake. That is the most common failure on a device, so
// it has to leave a record: without one the exchange looks like it never reached
// the proxy, and neither the page nor an acceptance run can tell "not
// intercepted" from "intercepted and refused".
func TestClientRejectingProxyCAIsRecorded(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("origin must not be reached when the client refuses the proxy certificate")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	// The client trusts the origin's own certificate only, so the leaf signed by
	// the proxy CA fails verification on the client side.
	originPool := origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: originPool})
	resp, err := client.Get(origin.URL + "/refused")
	if err == nil {
		resp.Body.Close()
		t.Fatalf("client accepted the proxy certificate without trusting the CA")
	}
	records := waitRecords(t, p, 1)
	if len(records) != 1 {
		t.Fatalf("records = %d, want exactly the refused handshake", len(records))
	}
	rec := records[0]
	if rec.Tunneled {
		t.Fatalf("a refused interception must not be reported as a blind tunnel: %+v", rec)
	}
	originURL, _ := url.Parse(origin.URL)
	if rec.Host != originURL.Hostname() {
		t.Fatalf("record host = %q, want the CONNECT target host %q", rec.Host, originURL.Hostname())
	}
	if !strings.Contains(rec.Error, "client tls handshake") {
		t.Fatalf("record should name the refused client handshake, got %+v", rec)
	}
	if rec.Status != 0 || rec.ReqBodyFile != "" || rec.RespBodyFile != "" {
		t.Fatalf("a refused handshake has no exchange to store: %+v", rec)
	}
	docs, err := os.ReadDir(p.cfg.CaptureDir)
	if err != nil {
		t.Fatalf("read capture dir: %v", err)
	}
	for _, doc := range docs {
		if strings.HasSuffix(doc.Name(), ".req") || strings.HasSuffix(doc.Name(), ".resp") {
			t.Fatalf("refused handshake must not leave body files: %s", doc.Name())
		}
	}
}
