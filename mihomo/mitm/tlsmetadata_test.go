package main

// TLS decryption evidence on a captured record.
//
// A record used to say what crossed the proxy but not what was negotiated to
// get there, so "the client refused our certificate" and "the origin speaks a
// different protocol" both had to be guessed from the error text. These tests
// pin the evidence itself: the two legs are independent TLS connections and each
// one records its own protocol, version, cipher suite, ALPN and SNI, a refused
// client handshake keeps the ClientHello it sent, and a failure that happens
// after a successful origin handshake does not throw that handshake away.

import (
	"crypto/tls"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestDecryptedRecordCarriesBothLegs(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "ok")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/probe")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "ok" {
		t.Fatalf("body = %q", body)
	}
	client.CloseIdleConnections()

	rec := waitRecords(t, p, 1)[0]
	if rec.ClientProtocol != "HTTP/1.1" {
		t.Fatalf("client protocol = %q, want the version the client actually spoke", rec.ClientProtocol)
	}
	if !strings.HasPrefix(rec.OriginProtocol, "HTTP/") {
		t.Fatalf("origin protocol = %q, want the version the origin answered with", rec.OriginProtocol)
	}
	if rec.ClientTLS == nil {
		t.Fatalf("record has no client TLS state: %+v", rec)
	}
	if rec.ClientTLS.Version == "" || rec.ClientTLS.CipherSuite == "" {
		t.Fatalf("client TLS state is incomplete: %+v", rec.ClientTLS)
	}
	if rec.OriginTLS == nil {
		t.Fatalf("record has no origin TLS state: %+v", rec)
	}
	if rec.OriginTLS.Version == "" || rec.OriginTLS.CipherSuite == "" {
		t.Fatalf("origin TLS state is incomplete: %+v", rec.OriginTLS)
	}
	// The origin certificate is what an operator needs to explain a verification
	// failure; only its descriptive fields are stored, never key material.
	if rec.OriginTLS.PeerSubject == "" || rec.OriginTLS.PeerIssuer == "" {
		t.Fatalf("origin certificate identity missing: %+v", rec.OriginTLS)
	}
	if len(rec.OriginTLS.PeerSHA256) != 64 {
		t.Fatalf("origin certificate fingerprint = %q, want a SHA-256 hex digest", rec.OriginTLS.PeerSHA256)
	}
	if rec.ClientHello != nil {
		t.Fatalf("a completed handshake keeps no ClientHello diagnosis: %+v", rec.ClientHello)
	}
}

// The most common device failure is a client that does not trust the proxy CA.
// There is no HTTP request and therefore no negotiated state to show, so the
// record keeps what the client offered before it refused the certificate.
func TestRefusedClientHandshakeKeepsClientHello(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("origin must not be reached when the client refuses the proxy certificate")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	originPool := origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: originPool})
	if resp, err := client.Get(origin.URL + "/refused"); err == nil {
		resp.Body.Close()
		t.Fatalf("client accepted the proxy certificate without trusting the CA")
	}

	rec := waitRecords(t, p, 1)[0]
	if rec.Stage != stageClientTLS {
		t.Fatalf("stage = %q, want %q", rec.Stage, stageClientTLS)
	}
	if rec.ClientTLS != nil || rec.OriginTLS != nil {
		t.Fatalf("a refused handshake negotiated nothing: client=%+v origin=%+v", rec.ClientTLS, rec.OriginTLS)
	}
	if rec.ClientHello == nil {
		t.Fatalf("record has no ClientHello: %+v", rec)
	}
	if len(rec.ClientHello.Versions) == 0 {
		t.Fatalf("ClientHello lost the versions the client offered: %+v", rec.ClientHello)
	}
	for _, version := range rec.ClientHello.Versions {
		if !strings.HasPrefix(version, "TLS ") && !strings.HasPrefix(version, "SSL") {
			t.Fatalf("ClientHello version %q is not a TLS version name", version)
		}
	}
}

// An exchange can fail after the origin handshake already succeeded (the origin
// hangs up without answering). Dropping the handshake state would leave that
// record with nothing to explain which origin it had reached.
func TestOriginTLSIsKeptWhenTheResponseNeverArrives(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hijacker, ok := w.(http.Hijacker)
		if !ok {
			t.Errorf("origin cannot hijack the connection")
			return
		}
		conn, _, err := hijacker.Hijack()
		if err != nil {
			return
		}
		_ = conn.Close()
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := clientThrough(t, p, proxyURL, &tls.Config{RootCAs: p.ca.certPool()})
	resp, err := client.Get(origin.URL + "/cut")
	if err == nil {
		_, _ = io.ReadAll(resp.Body)
		resp.Body.Close()
	}
	client.CloseIdleConnections()

	rec := waitRecords(t, p, 1)[0]
	if rec.Error == "" {
		t.Fatalf("record should report the broken exchange: %+v", rec)
	}
	if rec.ClientTLS == nil {
		t.Fatalf("the decrypted client leg was established and must be recorded: %+v", rec)
	}
	if rec.OriginTLS == nil {
		t.Fatalf("the completed origin handshake must survive a later failure: %+v", rec)
	}
	if rec.OriginTLS.Version == "" || rec.OriginTLS.PeerSHA256 == "" {
		t.Fatalf("origin TLS state is incomplete: %+v", rec.OriginTLS)
	}
}

func TestTLSSnapshotsToleratesMissingState(t *testing.T) {
	if tlsSessionFromState(nil) != nil {
		t.Fatal("a leg without TLS state must not produce a snapshot")
	}
	if captureClientHello(nil) != nil {
		t.Fatal("a handshake without a ClientHello must not produce a snapshot")
	}
	hello := captureClientHello(&tls.ClientHelloInfo{
		ServerName:        "api.example.com",
		SupportedProtos:   []string{"h2", "http/1.1"},
		SupportedVersions: []uint16{tls.VersionTLS13, tls.VersionTLS12},
	})
	if hello == nil || hello.ServerName != "api.example.com" {
		t.Fatalf("ClientHello snapshot = %+v", hello)
	}
	if len(hello.ALPN) != 2 || hello.ALPN[0] != "h2" {
		t.Fatalf("ALPN = %v, want the offered protocols in order", hello.ALPN)
	}
	if len(hello.Versions) != 2 || hello.Versions[0] != "TLS 1.3" {
		t.Fatalf("versions = %v, want readable version names", hello.Versions)
	}
}
