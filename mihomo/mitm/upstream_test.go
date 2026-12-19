package main

import (
	"bufio"
	"crypto/tls"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// connectRelay is a minimal HTTP CONNECT proxy for tests: it records every
// CONNECT target it is asked for and asks dial where to send the tunnel.
type connectRelay struct {
	listener net.Listener
	dial     func(target string) string
	// requireAuth, when set, is the Proxy-Authorization value the relay insists
	// on before it serves anything.
	requireAuth string
	// chain makes the relay a proxy chained to another proxy: it asks the
	// address dial returned for the target with a CONNECT of its own before
	// anything travels, which is what a kernel does with its MITM outbound.
	chain bool

	mu      sync.Mutex
	targets []string
	auth    []string
}

func startConnectRelay(t *testing.T, dial func(target string) string) *connectRelay {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen relay: %v", err)
	}
	relay := &connectRelay{listener: ln, dial: dial}
	go relay.serve()
	t.Cleanup(func() { _ = ln.Close() })
	return relay
}

func (r *connectRelay) url() string { return "http://" + r.listener.Addr().String() }

func (r *connectRelay) seen() ([]string, []string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]string(nil), r.targets...), append([]string(nil), r.auth...)
}

func (r *connectRelay) serve() {
	for {
		conn, err := r.listener.Accept()
		if err != nil {
			return
		}
		go r.handle(conn)
	}
}

func (r *connectRelay) handle(conn net.Conn) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
	reader := bufio.NewReader(conn)
	req, err := http.ReadRequest(reader)
	if err != nil {
		return
	}
	r.mu.Lock()
	r.targets = append(r.targets, req.RequestURI)
	r.auth = append(r.auth, req.Header.Get("Proxy-Authorization"))
	r.mu.Unlock()
	switch {
	case r.requireAuth != "" && req.Header.Get("Proxy-Authorization") != r.requireAuth:
		_, _ = io.WriteString(conn, "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"relay\"\r\nContent-Length: 0\r\n\r\n")
		return
	case r.dial == nil || r.dial(req.RequestURI) == "":
		_, _ = io.WriteString(conn, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
		return
	}
	target := req.RequestURI
	upstream, err := net.DialTimeout("tcp", r.dial(target), 5*time.Second)
	if err != nil {
		_, _ = io.WriteString(conn, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
		return
	}
	defer upstream.Close()
	if r.chain {
		upstreamReader := bufio.NewReader(upstream)
		if _, err := fmt.Fprintf(upstream, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n\r\n", target, target); err != nil {
			return
		}
		answer, err := http.ReadResponse(upstreamReader, nil)
		if err != nil || answer.StatusCode != http.StatusOK {
			_, _ = io.WriteString(conn, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
			return
		}
		if _, err := io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}
		go func() {
			_, _ = io.Copy(upstream, reader)
			_ = upstream.Close()
		}()
		_, _ = io.Copy(conn, upstreamReader)
		return
	}
	if _, err := io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	go func() {
		_, _ = io.Copy(upstream, reader)
		_ = upstream.Close()
	}()
	_, _ = io.Copy(conn, upstream)
}

// socks5Relay is a minimal SOCKS5 server (no authentication, CONNECT only).
type socks5Relay struct {
	listener net.Listener
	dial     func(host string, port uint16) string

	mu      sync.Mutex
	targets []string
}

func startSocks5Relay(t *testing.T, dial func(host string, port uint16) string) *socks5Relay {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen socks relay: %v", err)
	}
	relay := &socks5Relay{listener: ln, dial: dial}
	go relay.serve()
	t.Cleanup(func() { _ = ln.Close() })
	return relay
}

func (r *socks5Relay) url() string { return "socks5://" + r.listener.Addr().String() }

func (r *socks5Relay) seen() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]string(nil), r.targets...)
}

func (r *socks5Relay) serve() {
	for {
		conn, err := r.listener.Accept()
		if err != nil {
			return
		}
		go r.handle(conn)
	}
}

func (r *socks5Relay) handle(conn net.Conn) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(30 * time.Second))
	head := make([]byte, 2)
	if _, err := io.ReadFull(conn, head); err != nil || head[0] != 5 {
		return
	}
	methods := make([]byte, int(head[1]))
	if _, err := io.ReadFull(conn, methods); err != nil {
		return
	}
	if _, err := conn.Write([]byte{5, 0}); err != nil {
		return
	}
	request := make([]byte, 4)
	if _, err := io.ReadFull(conn, request); err != nil || request[1] != 1 {
		return
	}
	var host string
	switch request[3] {
	case 1:
		addr := make([]byte, 4)
		if _, err := io.ReadFull(conn, addr); err != nil {
			return
		}
		host = net.IP(addr).String()
	case 3:
		size := make([]byte, 1)
		if _, err := io.ReadFull(conn, size); err != nil {
			return
		}
		name := make([]byte, int(size[0]))
		if _, err := io.ReadFull(conn, name); err != nil {
			return
		}
		host = string(name)
	default:
		return
	}
	portBytes := make([]byte, 2)
	if _, err := io.ReadFull(conn, portBytes); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(portBytes)
	r.mu.Lock()
	r.targets = append(r.targets, net.JoinHostPort(host, strconv.Itoa(int(port))))
	r.mu.Unlock()
	upstream, err := net.DialTimeout("tcp", r.dial(host, port), 5*time.Second)
	if err != nil {
		_, _ = conn.Write([]byte{5, 5, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upstream.Close()
	if _, err := conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0}); err != nil {
		return
	}
	go func() {
		_, _ = io.Copy(upstream, conn)
		_ = upstream.Close()
	}()
	_, _ = io.Copy(conn, upstream)
}

// startProxyWith starts a proxy from cfg with the test defaults filled in.
func startProxyWith(t *testing.T, cfg Config) (*Proxy, *url.URL) {
	t.Helper()
	dir := t.TempDir()
	if cfg.Listen == "" {
		cfg.Listen = "127.0.0.1:0"
	}
	if cfg.CADir == "" {
		cfg.CADir = filepath.Join(dir, "ca")
	}
	if cfg.CaptureDir == "" {
		cfg.CaptureDir = filepath.Join(dir, "bodies")
	}
	if cfg.MaxBodyBytes == 0 {
		cfg.MaxBodyBytes = 1 << 20
	}
	if cfg.MaxRecords == 0 {
		cfg.MaxRecords = 50
	}
	p, err := Start(cfg)
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	return p, &url.URL{Scheme: "http", Host: p.Addr()}
}

// httpsGet performs one decrypted GET through the proxy and returns the status
// and body. A 502 carries the recorded error as its body.
func httpsGet(t *testing.T, p *Proxy, proxyURL *url.URL, roots *tls.Config, target string) (int, string) {
	t.Helper()
	resp, err := clientThrough(t, p, proxyURL, roots).Get(target)
	if err != nil {
		t.Fatalf("GET %s: %v", target, err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	return resp.StatusCode, string(body)
}

func countingOrigin(t *testing.T) (*httptest.Server, *atomic.Int32) {
	t.Helper()
	hits := &atomic.Int32{}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		fmt.Fprint(w, "origin-reached")
	}))
	t.Cleanup(srv.Close)
	return srv, hits
}

// freePort returns a loopback port that was listening a moment ago.
func freePort(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	_, port, _ := net.SplitHostPort(ln.Addr().String())
	_ = ln.Close()
	return port
}

// testRoots trusts the proxy CA, as a client that installed it would.
func testRoots(p *Proxy) *tls.Config {
	return &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: p.ca.certPool()}
}

func TestParseUpstreamValidatesSchemePortAndShape(t *testing.T) {
	for raw, wantErr := range map[string]bool{
		"":                                  false,
		"http://127.0.0.1:7890":             false,
		"https://127.0.0.1:7891":            false,
		"socks5://127.0.0.1:7892":           false,
		"socks5h://user:pass@10.0.0.2:1080": false,
		"  http://127.0.0.1:7890  ":         false,
		"ftp://127.0.0.1:21":                true,
		"http://127.0.0.1":                  true,
		"http://127.0.0.1:7890/path":        true,
		"http://127.0.0.1:7890?x=1":         true,
		"http://127.0.0.1:7890#f":           true,
		"127.0.0.1:7890":                    true,
		"127.0.0.1:7890/path":               true,
	} {
		u, err := parseUpstream(raw)
		if (err != nil) != wantErr {
			t.Errorf("parseUpstream(%q) err = %v, wantErr %v", raw, err, wantErr)
			continue
		}
		if !wantErr && raw != "" && (u == nil || u.Port() == "") {
			t.Errorf("parseUpstream(%q) lost the port: %+v", raw, u)
		}
	}
	if u, _ := parseUpstream(""); u != nil {
		t.Errorf("an empty upstream must mean direct, got %+v", u)
	}
}

func TestStartRejectsUpstreamThatIsTheOwnListener(t *testing.T) {
	port := freePort(t)
	for _, upstream := range []string{
		"http://127.0.0.1:" + port, "http://localhost:" + port, "socks5://LOCALHOST:" + port,
	} {
		_, err := Start(Config{Listen: "127.0.0.1:" + port, CADir: filepath.Join(t.TempDir(), "ca"), Upstream: upstream})
		if err == nil || !strings.Contains(err.Error(), "own listener") {
			t.Fatalf("upstream %s: err = %v, want the own-listener refusal", upstream, err)
		}
	}
	// The refusal must not leave the port taken.
	ln, err := net.Listen("tcp", "127.0.0.1:"+port)
	if err != nil {
		t.Fatalf("listener leaked after the refusal: %v", err)
	}
	_ = ln.Close()
}

func TestStartRejectsOriginTrustHoldingTheProxyCAWhenAnUpstreamIsSet(t *testing.T) {
	dir := t.TempDir()
	ca, err := loadOrCreateCA(filepath.Join(dir, "ca"))
	if err != nil {
		t.Fatalf("CA: %v", err)
	}
	ownCA := filepath.Join(dir, "trust", "store.pem")
	if err := os.MkdirAll(filepath.Dir(ownCA), 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(ownCA, ca.pemCert, 0o644); err != nil {
		t.Fatalf("write: %v", err)
	}
	relay := startConnectRelay(t, func(string) string { return "" })

	// A directory of trust anchors that holds this proxy's certificate.
	_, err = Start(Config{CADir: filepath.Join(dir, "ca"), Upstream: relay.url(), UpstreamCAPaths: []string{filepath.Dir(ownCA)}})
	if err == nil || !strings.Contains(err.Error(), "own CA") {
		t.Fatalf("err = %v, want the own-CA refusal", err)
	}
	// The same anchor as a bare file.
	_, err = Start(Config{CADir: filepath.Join(dir, "ca"), Upstream: relay.url(), UpstreamCAPaths: []string{ownCA}})
	if err == nil || !strings.Contains(err.Error(), "own CA") {
		t.Fatalf("file trust path: err = %v, want the own-CA refusal", err)
	}
	// The same trust path without an upstream keeps the previous behaviour.
	startProxyWith(t, Config{CADir: filepath.Join(dir, "ca"), UpstreamCAPaths: []string{ownCA}})
}

func TestDecryptedTrafficLeavesThroughTheConfiguredUpstream(t *testing.T) {
	origin, hits := countingOrigin(t)
	_, port, _ := net.SplitHostPort(origin.Listener.Addr().String())
	target := net.JoinHostPort("127.0.0.1", port)
	relay := startConnectRelay(t, func(requested string) string {
		if requested == target {
			return requested
		}
		return ""
	})

	p, proxyURL := startProxyWith(t, Config{
		Upstream:        relay.url(),
		UpstreamCAPaths: []string{originCAFile(t, origin)},
	})
	status, body := httpsGet(t, p, proxyURL, testRoots(p), origin.URL+"/via-upstream")
	if status != http.StatusOK || body != "origin-reached" || hits.Load() != 1 {
		t.Fatalf("status=%d body=%q origin hits=%d", status, body, hits.Load())
	}
	targets, _ := relay.seen()
	if len(targets) != 1 || targets[0] != target {
		t.Fatalf("the origin leg did not travel through the upstream: CONNECT %v", targets)
	}
	if !strings.Contains(p.StatusJSON(), `"upstream":"`+relay.url()+`"`) {
		t.Fatalf("status does not report the chain: %s", p.StatusJSON())
	}
	records := waitRecords(t, p, 1)
	if rec := records[len(records)-1]; rec.Status != http.StatusOK || rec.Error != "" || rec.Tunneled {
		t.Fatalf("record: %+v", rec)
	}
}

func TestUpstreamCredentialsReachTheUpstreamAndStayOutOfRecords(t *testing.T) {
	origin, hits := countingOrigin(t)
	relay := startConnectRelay(t, func(target string) string { return target })
	token := "Basic " + base64.StdEncoding.EncodeToString([]byte("alice:s3cret"))
	relay.requireAuth = token
	caFile := originCAFile(t, origin)

	// Without credentials the upstream answers 407: the exchange fails with a
	// recorded error instead of going anywhere else.
	bare, bareURL := startProxyWith(t, Config{Upstream: relay.url(), UpstreamCAPaths: []string{caFile}})
	if status, body := httpsGet(t, bare, bareURL, testRoots(bare), origin.URL); status != http.StatusBadGateway {
		t.Fatalf("without credentials status=%d body=%q, want 502", status, body)
	}
	// user:pass in the upstream URL is sent as Proxy-Authorization.
	withCreds := "http://alice:s3cret@" + relay.listener.Addr().String()
	sent, sentURL := startProxyWith(t, Config{Upstream: withCreds, UpstreamCAPaths: []string{caFile}})
	if status, body := httpsGet(t, sent, sentURL, testRoots(sent), origin.URL); status != http.StatusOK || hits.Load() != 1 {
		t.Fatalf("with credentials status=%d body=%q origin hits=%d", status, body, hits.Load())
	}
	_, auth := relay.seen()
	if len(auth) != 2 || auth[0] != "" || auth[1] != token {
		t.Fatalf("Proxy-Authorization seen by the upstream: %q", auth)
	}
	// The credential never reaches the status output or a record.
	if strings.Contains(sent.StatusJSON(), "s3cret") {
		t.Fatalf("status leaks the upstream credential: %s", sent.StatusJSON())
	}
	for _, rec := range append(sent.Recent(0), bare.Recent(0)...) {
		if strings.Contains(rec.Error, "s3cret") {
			t.Fatalf("record leaks the upstream credential: %q", rec.Error)
		}
	}
	if strings.Contains(bare.Recent(0)[0].Error, "s3cret") {
		t.Fatal("the 407 record leaks the upstream credential")
	}
}

func TestSocks5UpstreamCarriesTheOriginLeg(t *testing.T) {
	origin, hits := countingOrigin(t)
	target := origin.Listener.Addr().String()
	relay := startSocks5Relay(t, func(host string, port uint16) string {
		return net.JoinHostPort(host, strconv.Itoa(int(port)))
	})
	p, proxyURL := startProxyWith(t, Config{Upstream: relay.url(), UpstreamCAPaths: []string{originCAFile(t, origin)}})
	if status, body := httpsGet(t, p, proxyURL, testRoots(p), origin.URL+"/socks"); status != http.StatusOK || hits.Load() != 1 {
		t.Fatalf("status=%d body=%q origin hits=%d", status, body, hits.Load())
	}
	if targets := relay.seen(); len(targets) != 1 || targets[0] != target {
		t.Fatalf("the origin leg did not travel through the SOCKS5 upstream: %v", targets)
	}
}

func TestWithoutUpstreamTheOriginLegDialsDirectly(t *testing.T) {
	origin, hits := countingOrigin(t)
	relay := startConnectRelay(t, func(target string) string { return target })

	p, proxyURL := startProxyWith(t, Config{UpstreamCAPaths: []string{originCAFile(t, origin)}})
	if status, body := httpsGet(t, p, proxyURL, testRoots(p), origin.URL); status != http.StatusOK || hits.Load() != 1 {
		t.Fatalf("status=%d body=%q origin hits=%d", status, body, hits.Load())
	}
	// The default configuration never asks an upstream for anything.
	if targets, _ := relay.seen(); len(targets) != 0 {
		t.Fatalf("a proxy without an upstream used one: %v", targets)
	}
	if !strings.Contains(p.StatusJSON(), `"upstream":""`) {
		t.Fatalf("status must report no chain: %s", p.StatusJSON())
	}
}

func TestUpstreamFailureAnswers502AndIsRecordedWithoutDirectFallback(t *testing.T) {
	origin, hits := countingOrigin(t)
	dead := "http://127.0.0.1:" + freePort(t)

	p, proxyURL := startProxyWith(t, Config{Upstream: dead, UpstreamCAPaths: []string{originCAFile(t, origin)}})
	status, body := httpsGet(t, p, proxyURL, testRoots(p), origin.URL+"/unreachable-chain")
	if status != http.StatusBadGateway {
		t.Fatalf("status=%d body=%q, want 502: a dead upstream must not be bypassed", status, body)
	}
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if !strings.HasPrefix(rec.Error, "proxy chain dial:") || rec.Error != body {
		t.Fatalf("record error = %q, 502 body = %q: the client must see what was recorded", rec.Error, body)
	}
	if hits.Load() != 0 {
		t.Fatalf("the origin was reached %d time(s) although the upstream failed", hits.Load())
	}
}

func TestUpstreamRefusingTheTargetIsRecorded(t *testing.T) {
	origin, hits := countingOrigin(t)
	relay := startConnectRelay(t, func(string) string { return "" })

	p, proxyURL := startProxyWith(t, Config{Upstream: relay.url(), UpstreamCAPaths: []string{originCAFile(t, origin)}})
	if status, _ := httpsGet(t, p, proxyURL, testRoots(p), origin.URL); status != http.StatusBadGateway {
		t.Fatalf("status=%d, want 502", status)
	}
	records := waitRecords(t, p, 1)
	if err := records[len(records)-1].Error; !strings.Contains(err, "proxy chain") {
		t.Fatalf("record error = %q, it must name the chain", err)
	}
	if hits.Load() != 0 {
		t.Fatalf("the origin was reached although the upstream refused the target")
	}
}

func TestUpstreamRoutingBackToTheProxyFailsClosedAndStops(t *testing.T) {
	origin, hits := countingOrigin(t)
	// The relay stands in for a kernel that routes the proxy's own dial for an
	// intercepted host back to the MITM outbound: it tunnels to this proxy.
	var back string
	relay := startConnectRelay(t, func(string) string { return back })
	relay.chain = true

	p, proxyURL := startProxyWith(t, Config{Upstream: relay.url(), UpstreamCAPaths: []string{originCAFile(t, origin)}})
	back = p.Addr()
	status, body := httpsGet(t, p, proxyURL, testRoots(p), origin.URL+"/routed-back")
	if status != http.StatusBadGateway {
		t.Fatalf("status=%d body=%q, want 502", status, body)
	}
	// The connection that came back is intercepted again and refused at its
	// handshake (this proxy's certificate is not an origin's), which fails the
	// outer exchange: two records, and nothing beyond.
	records := waitRecords(t, p, 2)
	if len(records) != 2 {
		t.Fatalf("records = %d, want 2 (routed-back handshake + failed chain): %+v", len(records), records)
	}
	var refused, failed bool
	for _, rec := range records {
		if strings.HasPrefix(rec.Error, "client tls handshake:") {
			refused = true
		}
		if strings.HasPrefix(rec.Error, "proxy chain tls handshake:") {
			failed = true
		}
	}
	if !refused || !failed {
		t.Fatalf("records: %+v", records)
	}
	time.Sleep(300 * time.Millisecond)
	if grown := len(p.Recent(0)); grown != 2 {
		t.Fatalf("the routed-back dial recursed: %d records", grown)
	}
	if hits.Load() != 0 {
		t.Fatalf("the origin was reached although the chain leads back here")
	}
}

func TestBlindTunnelAndPlainHTTPBypassTheUpstream(t *testing.T) {
	dead := "http://127.0.0.1:" + freePort(t)

	// A host outside the allow list is tunnelled untouched, on a direct dial.
	tlsOrigin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "tunnelled")
	}))
	defer tlsOrigin.Close()
	originRoots := tlsOrigin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
	tunnel, tunnelURL := startProxyWith(t, Config{Upstream: dead, AllowHosts: []string{"*.unrelated.example"}})
	resp, err := clientThrough(t, tunnel, tunnelURL, &tls.Config{RootCAs: originRoots}).Get(tlsOrigin.URL + "/secret")
	if err != nil {
		t.Fatalf("tunnel: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "tunnelled" {
		t.Fatalf("tunnel body = %q", body)
	}

	// A plain http:// request is not decrypted traffic: it also dials directly.
	plainOrigin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, "plain:"+r.URL.Path)
	}))
	defer plainOrigin.Close()
	plain, plainURL := startProxyWith(t, Config{Upstream: dead})
	resp, err = clientThrough(t, plain, plainURL, nil).Get(plainOrigin.URL + "/plain")
	if err != nil {
		t.Fatalf("plain http: %v", err)
	}
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "plain:/plain" {
		t.Fatalf("plain body = %q", body)
	}
}

func TestOriginErrorWordingKeepsItsClassesAndNamesTheChain(t *testing.T) {
	verify := &tls.CertificateVerificationError{Err: errors.New("failed to verify certificate: x509: certificate signed by unknown authority")}
	dial := &net.OpError{Op: "dial", Err: errors.New("refused")}
	plain := errors.New("boom")
	direct := &Proxy{}
	chain := &Proxy{upstream: mustURL("http://127.0.0.1:7890")}
	for _, tc := range []struct {
		err           error
		direct, chain string
	}{
		{verify, "tls handshake: " + verify.Error(), "proxy chain tls handshake: " + verify.Error()},
		{dial, "dial: " + dial.Error(), "proxy chain dial: " + dial.Error()},
		{plain, "upstream: boom", "proxy chain upstream: boom"},
	} {
		if got := direct.describeOriginError(tc.err); got != tc.direct {
			t.Errorf("direct %T: %q, want %q", tc.err, got, tc.direct)
		}
		if got := chain.describeOriginError(tc.err); got != tc.chain {
			t.Errorf("chain %T: %q, want %q", tc.err, got, tc.chain)
		}
	}
}

func mustURL(raw string) *url.URL {
	u, err := url.Parse(raw)
	if err != nil {
		panic(err)
	}
	return u
}
