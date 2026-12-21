package main

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"fmt"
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

func TestLeafCertIncludesCAChainAndBoundedCache(t *testing.T) {
	ca, err := loadOrCreateCA(t.TempDir())
	if err != nil {
		t.Fatalf("loadOrCreateCA: %v", err)
	}
	cert, err := ca.leafFor("chain.example")
	if err != nil {
		t.Fatalf("leafFor: %v", err)
	}
	if len(cert.Certificate) != 2 {
		t.Fatalf("expected leaf + CA chain (len 2), got %d", len(cert.Certificate))
	}
	if !bytes.Equal(cert.Certificate[1], ca.cert.Raw) {
		t.Fatalf("second certificate in chain is not the CA cert")
	}
	for i := 0; i < maxLeafCacheEntries+40; i++ {
		if _, err := ca.leafFor(fmt.Sprintf("h%d.example", i)); err != nil {
			t.Fatalf("leafFor(%d): %v", i, err)
		}
	}
	ca.mu.Lock()
	count := len(ca.cache)
	ca.mu.Unlock()
	if count > maxLeafCacheEntries {
		t.Fatalf("leaf cache grew beyond bound: %d > %d", count, maxLeafCacheEntries)
	}
}

func writeOriginCertPEM(t *testing.T, srv *httptest.Server) string {
	t.Helper()
	pemBytes := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: srv.Certificate().Raw})
	p := filepath.Join(t.TempDir(), "origin-ca.pem")
	if err := os.WriteFile(p, pemBytes, 0o600); err != nil {
		t.Fatalf("write origin CA: %v", err)
	}
	return p
}

func TestSSEResponseFlushesBeforeStreamCloses(t *testing.T) {
	release := make(chan struct{})
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		w.WriteHeader(http.StatusOK)
		flusher := w.(http.Flusher)
		_, _ = io.WriteString(w, "data: first-event\n\n")
		flusher.Flush()
		select {
		case <-release:
		case <-time.After(5 * time.Second):
		}
		_, _ = io.WriteString(w, "data: second-event\n\n")
		flusher.Flush()
	}))
	defer origin.Close()

	originCA := writeOriginCertPEM(t, origin)
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           t.TempDir(),
		CaptureDir:      t.TempDir(),
		UpstreamCAPaths: []string{originCA},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	proxyURL, _ := url.Parse("http://" + p.Addr())
	client := &http.Client{
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{RootCAs: p.ca.certPool()},
		},
		Timeout: 5 * time.Second,
	}
	resp, err := client.Get(origin.URL + "/events")
	if err != nil {
		t.Fatalf("GET /events: %v", err)
	}
	defer resp.Body.Close()

	reader := bufio.NewReader(resp.Body)
	firstDone := make(chan string, 1)
	go func() {
		line, _ := reader.ReadString('\n')
		firstDone <- line
	}()
	select {
	case line := <-firstDone:
		if !strings.Contains(line, "first-event") {
			t.Fatalf("unexpected first SSE line: %q", line)
		}
	case <-time.After(2 * time.Second):
		close(release)
		t.Fatalf("SSE first event was buffered until stream close")
	}
	close(release)
	rest, _ := io.ReadAll(reader)
	if !strings.Contains(string(rest), "second-event") {
		t.Fatalf("missing second SSE event: %q", string(rest))
	}
}

func TestWebSocketUpgradePassthrough(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		hj := w.(http.Hijacker)
		conn, rw, err := hj.Hijack()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = io.WriteString(rw, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
		_ = rw.Flush()
		buf := make([]byte, 4)
		if _, err := io.ReadFull(rw, buf); err == nil {
			_, _ = rw.Write([]byte("pong"))
			_ = rw.Flush()
		}
	}))
	defer origin.Close()

	originCA := writeOriginCertPEM(t, origin)
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           t.TempDir(),
		CaptureDir:      t.TempDir(),
		UpstreamCAPaths: []string{originCA},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	u, _ := url.Parse(origin.URL)
	conn, err := net.DialTimeout("tcp", p.Addr(), 3*time.Second)
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer conn.Close()
	_, _ = fmt.Fprintf(conn, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", u.Host, u.Host)
	br := bufio.NewReader(conn)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("CONNECT failed: resp=%v err=%v", resp, err)
	}
	tlsConn := tls.Client(&bufferedConn{Conn: conn, reader: br}, &tls.Config{
		ServerName: u.Hostname(),
		RootCAs:    p.ca.certPool(),
		NextProtos: []string{"http/1.1"},
	})
	if err := tlsConn.Handshake(); err != nil {
		t.Fatalf("client TLS handshake: %v", err)
	}
	_, _ = fmt.Fprintf(tlsConn, "GET /ws HTTP/1.1\r\nHost: %s\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", u.Host)
	wsReader := bufio.NewReader(tlsConn)
	wsResp, err := http.ReadResponse(wsReader, &http.Request{Method: http.MethodGet})
	if err != nil {
		t.Fatalf("read WS response: %v", err)
	}
	if wsResp.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("expected 101 Switching Protocols, got %d", wsResp.StatusCode)
	}
	_, _ = tlsConn.Write([]byte("ping"))
	reply := make([]byte, 4)
	if _, err := io.ReadFull(wsReader, reply); err != nil {
		t.Fatalf("read WS echo: %v", err)
	}
	if string(reply) != "pong" {
		t.Fatalf("expected pong, got %q", string(reply))
	}
}

func TestManifestHotReloadUpdatesHooksWithoutRestart(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, "origin-ok")
	}))
	defer origin.Close()

	scriptsDir := t.TempDir()
	manifestPath := filepath.Join(scriptsDir, "manifest.json")
	if err := os.WriteFile(manifestPath, []byte(`{"scripts":[],"rewrites":[],"blocks":[],"maps":[]}`), 0o600); err != nil {
		t.Fatalf("write initial manifest: %v", err)
	}
	originCA := writeOriginCertPEM(t, origin)
	p, err := Start(Config{
		Listen:          "127.0.0.1:0",
		CADir:           t.TempDir(),
		CaptureDir:      t.TempDir(),
		ScriptsDir:      scriptsDir,
		UpstreamCAPaths: []string{originCA},
	})
	if err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	proxyURL, _ := url.Parse("http://" + p.Addr())
	client := &http.Client{
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(proxyURL),
			TLSClientConfig: &tls.Config{RootCAs: p.ca.certPool()},
		},
		Timeout: 5 * time.Second,
	}
	resp, err := client.Get(origin.URL + "/blocked-later")
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("initial GET failed: resp=%v err=%v", resp, err)
	}
	_ = resp.Body.Close()

	if err := os.WriteFile(manifestPath, []byte(`{"scripts":[],"rewrites":[],"blocks":["/blocked-later$"],"maps":[]}`), 0o600); err != nil {
		t.Fatalf("update manifest: %v", err)
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		r, err := client.Get(origin.URL + "/blocked-later")
		if err == nil {
			code := r.StatusCode
			_ = r.Body.Close()
			if code == http.StatusForbidden {
				return
			}
		}
		time.Sleep(150 * time.Millisecond)
	}
	t.Fatalf("hot-reloaded block rule did not take effect within 3s")
}

// Keep unused x509 import satisfied if needed in future tests.
var _ = x509.NewCertPool
