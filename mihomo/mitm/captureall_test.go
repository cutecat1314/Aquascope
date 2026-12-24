package main

import (
	"bufio"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// capture-all routes every TCP connection to the MITM proxy. A CONNECT tunnel
// that does not start with a TLS ClientHello must keep working as a blind
// relay instead of dying in a failed TLS handshake.
func TestConnectNonTLSIsRelayedAsBlindTunnel(t *testing.T) {
	origin, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("origin listen: %v", err)
	}
	defer origin.Close()
	go func() {
		conn, err := origin.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = io.Copy(conn, conn) // echo
	}()

	// Empty AllowHosts = every host, the capture-all mode the app runs.
	p, _ := startTestProxy(t, nil, 1<<20)
	conn, err := net.DialTimeout("tcp", p.Addr(), 5*time.Second)
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	target := origin.Addr().String()
	if _, err := io.WriteString(conn, "CONNECT "+target+" HTTP/1.1\r\nHost: "+target+"\r\n\r\n"); err != nil {
		t.Fatalf("write CONNECT: %v", err)
	}
	reader := bufio.NewReader(conn)
	status, err := reader.ReadString('\n')
	if err != nil {
		t.Fatalf("read CONNECT status: %v", err)
	}
	if !strings.Contains(status, "200") {
		t.Fatalf("CONNECT status line = %q, want 200", status)
	}
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatalf("read CONNECT headers: %v", err)
		}
		if strings.TrimSpace(line) == "" {
			break
		}
	}
	payload := "PING-non-tls"
	if _, err := io.WriteString(conn, payload); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	echo := make([]byte, len(payload))
	if _, err := io.ReadFull(reader, echo); err != nil {
		t.Fatalf("read echo: %v", err)
	}
	if string(echo) != payload {
		t.Fatalf("echo = %q, want %q", echo, payload)
	}
	_ = conn.Close()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if !rec.Tunneled || rec.Method != http.MethodConnect || rec.Host != "127.0.0.1" {
		t.Fatalf("non-TLS CONNECT should be recorded as a blind tunnel: %+v", rec)
	}
	if rec.ReqBytes < int64(len(payload)) || rec.RespBytes < int64(len(payload)) {
		t.Fatalf("tunnel byte counters not filled: %+v", rec)
	}
}

// A client that sends the TLS record type byte (0x16) and then stops must be
// timed out by tlsHandshakeTimeout instead of hanging the connection goroutine.
func TestStalledClientHelloTimesOutAndRecordsFailure(t *testing.T) {
	saved := tlsHandshakeTimeout
	tlsHandshakeTimeout = 200 * time.Millisecond
	t.Cleanup(func() { tlsHandshakeTimeout = saved })

	p, _ := startTestProxy(t, nil, 1<<20)
	conn, err := net.DialTimeout("tcp", p.Addr(), 5*time.Second)
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer conn.Close()
	if _, err := io.WriteString(conn, "CONNECT stalled.example:443 HTTP/1.1\r\nHost: stalled.example:443\r\n\r\n"); err != nil {
		t.Fatalf("write CONNECT: %v", err)
	}
	reader := bufio.NewReader(conn)
	if _, err := reader.ReadString('\n'); err != nil {
		t.Fatalf("read CONNECT status: %v", err)
	}
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatalf("read CONNECT headers: %v", err)
		}
		if strings.TrimSpace(line) == "" {
			break
		}
	}
	// Trigger TLS interception (0x16) and send an incomplete record header.
	if _, err := conn.Write([]byte{0x16, 0x03, 0x01}); err != nil {
		t.Fatalf("write partial ClientHello: %v", err)
	}
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if rec.Stage != stageClientTLS || !strings.Contains(rec.Error, "client tls handshake:") {
		t.Fatalf("expected client-tls timeout record, got %+v", rec)
	}
}

// Blind tunnels (non-TLS protocols under capture-all) must clear the initial
// handle() deadline so long-lived TCP streams are not cut off after 120s.
func TestBlindTunnelClearsInitialDeadline(t *testing.T) {
	saved := initialReadDeadline
	initialReadDeadline = 150 * time.Millisecond
	t.Cleanup(func() { initialReadDeadline = saved })

	origin, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("origin listen: %v", err)
	}
	defer origin.Close()
	go func() {
		conn, err := origin.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = io.Copy(conn, conn)
	}()

	p, _ := startTestProxy(t, nil, 1<<20)
	conn, err := net.DialTimeout("tcp", p.Addr(), 5*time.Second)
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer conn.Close()
	target := origin.Addr().String()
	if _, err := io.WriteString(conn, "CONNECT "+target+" HTTP/1.1\r\nHost: "+target+"\r\n\r\n"); err != nil {
		t.Fatalf("write CONNECT: %v", err)
	}
	reader := bufio.NewReader(conn)
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatalf("read CONNECT response: %v", err)
		}
		if strings.TrimSpace(line) == "" {
			break
		}
	}
	if _, err := io.WriteString(conn, "FIRST"); err != nil {
		t.Fatalf("write first: %v", err)
	}
	buf := make([]byte, 5)
	if _, err := io.ReadFull(reader, buf); err != nil {
		t.Fatalf("read first: %v", err)
	}
	// Wait past initialReadDeadline (150ms) and verify the tunnel is still alive.
	time.Sleep(250 * time.Millisecond)
	if _, err := io.WriteString(conn, "ALIVE"); err != nil {
		t.Fatalf("write after initial deadline: %v", err)
	}
	if _, err := io.ReadFull(reader, buf); err != nil {
		t.Fatalf("read after initial deadline (tunnel deadline leaked): %v", err)
	}
	if string(buf) != "ALIVE" {
		t.Fatalf("got %q, want ALIVE", buf)
	}
}

// cleanBodies must order files by the timestamp encoded in their IDs (matching
// ArkTS cleanBodiesWith) even when filesystem mtimes are identical or inverted.
func TestCleanBodiesOrdersByEncodedTimestamp(t *testing.T) {
	dir := t.TempDir()
	rec := newRecorder(dir, 1024, 10)
	names := []string{"1000-1.resp", "2000-2.resp", "3000-3.resp"}
	now := time.Now()
	for i, name := range names {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(name), 0o600); err != nil {
			t.Fatal(err)
		}
		// Give the oldest ID the newest mtime to prove ID timestamp wins.
		ts := now.Add(time.Duration(len(names)-i) * time.Minute)
		_ = os.Chtimes(p, ts, ts)
	}
	removed := rec.cleanBodies(1)
	if removed != 2 {
		t.Fatalf("removed = %d, want 2", removed)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 || entries[0].Name() != "3000-3.resp" {
		t.Fatalf("remaining entries = %v, want only 3000-3.resp", entries)
	}
}
