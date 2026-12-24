package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestCertificateRejectionAutoPassthroughOnRetry verifies Tier 2 fail-open:
// a client with SSL pinning (trusting only the origin cert, not the proxy CA)
// fails on connection #1 (recorded honestly as client-tls), then succeeds via
// raw TLS passthrough on retry without breaking the app.
func TestCertificateRejectionAutoPassthroughOnRetry(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "pinned-secret-ok")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	originRoots := origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs

	// Attempt 1: client only trusts origin's cert -> rejects forged MITM leaf.
	pinnedClient1 := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: originRoots})
	if _, err := pinnedClient1.Get(origin.URL + "/pin-1"); err == nil {
		t.Fatal("first attempt by pinned client should fail against forged CA")
	}
	records := waitRecords(t, p, 1)
	if records[0].Stage != stageClientTLS || records[0].Tunneled {
		t.Fatalf("first attempt should record honest client-tls failure, got %+v", records[0])
	}

	var status struct {
		TLSFallback *tlsFallbackSummary `json:"tlsFallback"`
	}
	if err := json.Unmarshal([]byte(p.StatusJSON()), &status); err != nil {
		t.Fatalf("parse StatusJSON: %v", err)
	}
	if status.TLSFallback == nil || status.TLSFallback.Count < 1 || status.TLSFallback.ActiveHosts != 1 {
		t.Fatalf("expected active tlsFallback summary, got %+v", status.TLSFallback)
	}

	// Attempt 2: proxy remembered the host -> raw TLS passthrough succeeds.
	pinnedClient2 := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: originRoots})
	resp, err := pinnedClient2.Get(origin.URL + "/pin-2")
	if err != nil {
		t.Fatalf("retry after certificate rejection should fail open to raw TLS passthrough: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "pinned-secret-ok" {
		t.Fatalf("body = %q, want pinned-secret-ok", string(body))
	}
	pinnedClient2.CloseIdleConnections()

	records = waitRecords(t, p, 2)
	rec := records[len(records)-1]
	if !rec.Tunneled || rec.PassthroughReason != passthroughReasonAfterRejection {
		t.Fatalf("retry should be recorded as passthrough tunnel, got %+v", rec)
	}
	if rec.RespBodyFile != "" {
		t.Fatalf("passthrough tunnel must not store decrypted body: %+v", rec)
	}
}

// TestSNIPassthroughOnIPConnectReplaysClientHelloWithoutBreakingOtherDomain
// proves that remembering by SNI (not shared IP) lets a CONNECT-by-IP request
// for a pinned domain replay its ClientHello on the same connection while an
// unrelated domain on the exact same IP still decrypts normally.
func TestSNIPassthroughOnIPConnectReplaysClientHelloWithoutBreakingOtherDomain(t *testing.T) {
	// Mint a self-signed origin cert valid for both domains + 127.0.0.1.
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tpl := &x509.Certificate{
		SerialNumber: big.NewInt(100),
		Subject:      pkix.Name{CommonName: "pinned.test"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{"pinned.test", "normal.test"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tpl, tpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	originCert := tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}
	originPool := x509.NewCertPool()
	parsedOrigin, _ := x509.ParseCertificate(der)
	originPool.AddCert(parsedOrigin)

	originCA := filepath.Join(t.TempDir(), "origin.pem")
	if err := os.WriteFile(originCA, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}

	origin := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "origin-ok:"+r.Host)
	}))
	origin.TLS = &tls.Config{Certificates: []tls.Certificate{originCert}}
	origin.StartTLS()
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCA)

	// 1. Pinned client connects to IP with SNI=pinned.test -> rejects forged cert.
	pinned1 := &http.Client{
		Transport: &http.Transport{
			Proxy: http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{
				RootCAs:    originPool,
				ServerName: "pinned.test",
			},
		},
		Timeout: 10 * time.Second,
	}
	if _, err := pinned1.Get(origin.URL + "/first"); err == nil {
		t.Fatal("first pinned request should fail against forged cert")
	}
	waitRecords(t, p, 1)
	if p.passthrough.active("127.0.0.1", time.Now()) {
		t.Fatal("remembering an SNI host must not bypass the shared IP itself")
	}
	if !p.passthrough.active("pinned.test", time.Now()) {
		t.Fatal("expected pinned.test to be remembered in passthrough table")
	}

	// 2. Retry to same IP with SNI=pinned.test -> GetConfigForClient triggers
	// Tier 1 ClientHello replay on the same connection.
	pinned2 := &http.Client{
		Transport: &http.Transport{
			Proxy: http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{
				RootCAs:    originPool,
				ServerName: "pinned.test",
			},
		},
		Timeout: 10 * time.Second,
	}
	resp, err := pinned2.Get(origin.URL + "/retry")
	if err != nil {
		t.Fatalf("SNI passthrough replay over IP CONNECT failed: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !strings.HasPrefix(string(body), "origin-ok:") {
		t.Fatalf("unexpected passthrough body: %q", string(body))
	}
	pinned2.CloseIdleConnections()

	// 3. Another domain (normal.test) on the SAME IP still decrypts cleanly.
	normalClient := &http.Client{
		Transport: &http.Transport{
			Proxy: http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{
				RootCAs:    p.ca.certPool(),
				ServerName: "normal.test",
			},
		},
		Timeout: 10 * time.Second,
	}
	resp2, err := normalClient.Get(origin.URL + "/decrypt-me")
	if err != nil {
		t.Fatalf("unrelated domain on same IP should still decrypt: %v", err)
	}
	body2, _ := io.ReadAll(resp2.Body)
	resp2.Body.Close()
	if !strings.HasPrefix(string(body2), "origin-ok:") {
		t.Fatalf("unexpected decrypted body: %q", string(body2))
	}
	normalClient.CloseIdleConnections()

	records := waitRecords(t, p, 3)
	var sawPassthrough, sawDecrypted bool
	for _, rec := range records {
		if rec.Tunneled && rec.Host == "pinned.test" && rec.PassthroughReason == passthroughReasonAfterRejection {
			sawPassthrough = true
		}
		if !rec.Tunneled && rec.Status == 200 && rec.Path == "/decrypt-me" {
			sawDecrypted = true
		}
	}
	if !sawPassthrough {
		t.Fatalf("expected SNI passthrough record for pinned.test, got %+v", records)
	}
	if !sawDecrypted {
		t.Fatalf("expected decrypted record for normal.test on same IP, got %+v", records)
	}
}

// TestPreServerHelloIncompatibleTLSReplaysOnSameConnection verifies Tier 1
// fail-open when a client offers TLS 1.1 (below proxy MinVersion TLS 1.2):
// the proxy suppresses its alert and replays the recorded ClientHello to the
// real origin so the very first connection succeeds.
func TestPreServerHelloIncompatibleTLSReplaysOnSameConnection(t *testing.T) {
	origin := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "tls11-origin-ok")
	}))
	origin.TLS = &tls.Config{MinVersion: tls.VersionTLS10}
	origin.StartTLS()
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	originRoots := origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs

	legacyClient := clientThrough(t, p, proxyURL, &tls.Config{
		RootCAs:    originRoots,
		MinVersion: tls.VersionTLS10,
		MaxVersion: tls.VersionTLS11,
	})
	resp, err := legacyClient.Get(origin.URL + "/legacy")
	if err != nil {
		t.Fatalf("pre-ServerHello incompatible TLS should replay on the same connection: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "tls11-origin-ok" {
		t.Fatalf("body = %q, want tls11-origin-ok", string(body))
	}
	legacyClient.CloseIdleConnections()

	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if !rec.Tunneled || rec.PassthroughReason != passthroughReasonClientHelloFallback {
		t.Fatalf("expected client-hello fallback tunnel record, got %+v", rec)
	}
}

func TestPassthroughExpiresAfterTTL(t *testing.T) {
	saved := tlsPassthroughTTL
	tlsPassthroughTTL = 80 * time.Millisecond
	t.Cleanup(func() { tlsPassthroughTTL = saved })

	tbl := newTLSPassthroughTable()
	now := time.Now()
	tbl.remember("Pinned.Example.COM.", "unknown cert", now)
	if !tbl.active("pinned.example.com", now.Add(20*time.Millisecond)) {
		t.Fatal("host should be active before TTL")
	}
	if tbl.active("pinned.example.com", now.Add(120*time.Millisecond)) {
		t.Fatal("host should expire after TTL")
	}
	if summary := tbl.summary(now.Add(120 * time.Millisecond)); summary.ActiveHosts != 0 || summary.Count != 1 {
		t.Fatalf("unexpected summary after expiry: %+v", summary)
	}
}
