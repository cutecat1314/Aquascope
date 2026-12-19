package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// h2OnlyClient returns a client whose requests travel through the proxy and
// must come out as HTTP/2: the CONNECT tunnel is TLS with ALPN h2 and the
// proxy's certificate has to be trusted for the handshake to complete.
func h2OnlyClient(t *testing.T, p *Proxy, proxyURL *url.URL) *http.Client {
	t.Helper()
	cfg := &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: p.ca.certPool(), NextProtos: []string{"h2"}}
	return &http.Client{
		Transport: &http.Transport{
			Proxy:             http.ProxyURL(proxyURL),
			TLSClientConfig:   cfg,
			ForceAttemptHTTP2: true,
		},
		Timeout: 20 * time.Second,
	}
}

// originWithoutH2 is an httptest TLS server that only speaks HTTP/1.1.
func originWithoutH2(t *testing.T, handler http.Handler) *httptest.Server {
	t.Helper()
	srv := httptest.NewUnstartedServer(handler)
	srv.EnableHTTP2 = false
	srv.StartTLS()
	return srv
}

func TestInterceptSpeaksHTTP2WhenTheClientOffersIt(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		proto := r.ProtoMajor
		if r.Header.Get("Authorization") == "" {
			t.Errorf("origin did not receive Authorization header")
		}
		w.Header().Set("Set-Cookie", "sid=h2secret")
		fmt.Fprintf(w, "h2-origin-proto=%d path=%s", proto, r.URL.Path)
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := h2OnlyClient(t, p, proxyURL)
	req, _ := http.NewRequest(http.MethodGet, origin.URL+"/api/h2?x=1", nil)
	req.Header.Set("Authorization", "Bearer abc123")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.ProtoMajor != 2 {
		t.Fatalf("client protocol = %s, want HTTP/2: the proxy did not negotiate h2", resp.Proto)
	}
	if !strings.HasPrefix(string(body), "h2-origin-proto=") {
		t.Fatalf("body = %q", body)
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if rec.Status != 200 || rec.Tunneled || rec.Path != "/api/h2?x=1" {
		t.Fatalf("unexpected record: %+v", rec)
	}
	if got := rec.ReqHeaders["Authorization"]; len(got) != 1 || got[0] != "***" {
		t.Fatalf("request Authorization not masked: %v", got)
	}
	if got := rec.RespHeaders["Set-Cookie"]; len(got) != 1 || got[0] != "***" {
		t.Fatalf("response Set-Cookie not masked: %v", got)
	}
	captured, err := os.ReadFile(rec.RespBodyFile)
	if err != nil {
		t.Fatalf("read captured body: %v", err)
	}
	if string(captured) != string(body) {
		t.Fatalf("captured body %q != client body %q", captured, body)
	}
	if rec.ReqBytes <= 0 || rec.RespBytes <= int64(len(body)) {
		t.Fatalf("byte counters not filled: %+v", rec)
	}
}

func TestHTTP2MultiplexesStreamsOnOneConnection(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(30 * time.Millisecond)
		fmt.Fprint(w, "stream-"+r.URL.Query().Get("n"))
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	served := watchServedConnections(p)
	client := h2OnlyClient(t, p, proxyURL)
	const streams = 12
	// One request first: once the HTTP/2 connection exists the client reuses
	// it for every stream below instead of racing to dial several.
	warm, err := client.Get(origin.URL + "/warm")
	if err != nil {
		t.Fatalf("warm-up: %v", err)
	}
	io.Copy(io.Discard, warm.Body)
	warm.Body.Close()
	var wg sync.WaitGroup
	results := make([]string, streams)
	for i := 0; i < streams; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			resp, err := client.Get(fmt.Sprintf("%s/s?n=%d", origin.URL, i))
			if err != nil {
				results[i] = "error: " + err.Error()
				return
			}
			body, _ := io.ReadAll(resp.Body)
			resp.Body.Close()
			results[i] = string(body)
		}(i)
	}
	wg.Wait()
	for i, got := range results {
		if got != fmt.Sprintf("stream-%d", i) {
			t.Fatalf("stream %d = %q", i, got)
		}
	}
	client.CloseIdleConnections()
	if connections := len(served.taken); connections != 1 {
		t.Fatalf("the proxy took %d decrypted connections for %d streams, want 1", connections, streams)
	}
	records := waitRecords(t, p, streams+1)
	streamRecords := records[len(records)-streams:]
	if len(streamRecords) != streams {
		t.Fatalf("records = %d, want one per stream (%d)", len(streamRecords), streams)
	}
	ids := map[string]bool{}
	for _, rec := range streamRecords {
		if ids[rec.ID] {
			t.Fatalf("duplicate record id %s", rec.ID)
		}
		ids[rec.ID] = true
		if rec.Status != 200 || rec.Tunneled || !strings.HasPrefix(rec.Path, "/s?n=") {
			t.Fatalf("stream record not intercepted: %+v", rec)
		}
	}
}

// servedConnections reports, through the server's own ConnState hook, every
// decrypted connection the proxy's server takes (taken) and finishes (closed).
// Call it before the first request: the hook is swapped on a server nothing
// reads yet.
type servedConnections struct {
	taken  chan struct{}
	closed chan struct{}
}

func watchServedConnections(p *Proxy) servedConnections {
	watched := servedConnections{taken: make(chan struct{}, 16), closed: make(chan struct{}, 16)}
	inner := p.srv.ConnState
	p.srv.ConnState = func(c net.Conn, state http.ConnState) {
		switch state {
		case http.StateNew:
			watched.taken <- struct{}{}
		case http.StateClosed:
			watched.closed <- struct{}{}
		}
		inner(c, state)
	}
	return watched
}

func TestHTTP2IdleConnectionGetsGoAwayAndTheClientReconnects(t *testing.T) {
	idle := serverIdleTimeout
	serverIdleTimeout = 300 * time.Millisecond
	t.Cleanup(func() { serverIdleTimeout = idle })

	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, "idle-ok")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	served := watchServedConnections(p)
	client := h2OnlyClient(t, p, proxyURL)
	get := func(step string) string {
		resp, err := client.Get(origin.URL + "/idle")
		if err != nil {
			t.Fatalf("%s: %v", step, err)
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.ProtoMajor != 2 {
			t.Fatalf("%s: protocol %s", step, resp.Proto)
		}
		return string(body)
	}
	if got := get("first request"); got != "idle-ok" {
		t.Fatalf("first body = %q", got)
	}
	<-served.taken // the connection of the first request
	// Nothing is exchanged now. The connection must be retired after the idle
	// timeout (GOAWAY, then close), not kept forever.
	awaitState(t, served.closed, "the idle HTTP/2 connection was not closed after the idle timeout")
	// The client needs a new connection, and gets one that works.
	if got := get("request after the idle timeout"); got != "idle-ok" {
		t.Fatalf("second body = %q", got)
	}
	awaitState(t, served.taken, "the request after the idle timeout reused the old connection: it was never closed")
}

func awaitState(t *testing.T, ch <-chan struct{}, message string) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(5 * time.Second):
		t.Fatalf("%s", message)
	}
}

func TestHTTP11IdleConnectionIsClosedAfterTheIdleTimeout(t *testing.T) {
	idle := serverIdleTimeout
	serverIdleTimeout = 300 * time.Millisecond
	t.Cleanup(func() { serverIdleTimeout = idle })

	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, "idle-h1")
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	served := watchServedConnections(p)
	client := &http.Client{Transport: &http.Transport{
		Proxy:           http.ProxyURL(proxyURL),
		TLSClientConfig: &tls.Config{RootCAs: p.ca.certPool()},
	}}
	resp, err := client.Get(origin.URL + "/idle")
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.ProtoMajor != 1 || string(body) != "idle-h1" {
		t.Fatalf("proto=%s body=%q", resp.Proto, body)
	}
	<-served.taken
	// The keep-alive connection is idle; with the accept-time deadline cleared
	// the server's idle timeout is what closes it.
	awaitState(t, served.closed, "the idle HTTP/1.1 connection was not closed after the idle timeout")
}

func TestHTTP2OriginGoAwayIsHandledWithoutLosingTheNextExchange(t *testing.T) {
	var originConns, originProto atomic.Int32
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		originProto.Store(int32(r.ProtoMajor))
		// "Connection: close" makes an HTTP/2 origin send GOAWAY once this
		// response is done, as servers do before going away.
		w.Header().Set("Connection", "close")
		fmt.Fprint(w, "after-goaway")
	})
	srv := httptest.NewUnstartedServer(handler)
	srv.EnableHTTP2 = true
	srv.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			originConns.Add(1)
		}
	}
	srv.StartTLS()
	defer srv.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, srv))
	client := h2OnlyClient(t, p, proxyURL)
	for i := 1; i <= 3; i++ {
		resp, err := client.Get(srv.URL + "/goaway")
		if err != nil {
			t.Fatalf("request %d: %v", i, err)
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK || string(body) != "after-goaway" {
			t.Fatalf("request %d: status=%d body=%q", i, resp.StatusCode, body)
		}
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 3)
	for _, rec := range records {
		if rec.Status != http.StatusOK || rec.Tunneled || rec.Error != "" {
			t.Fatalf("exchange lost to the origin's GOAWAY: %+v", rec)
		}
	}
	if originProto.Load() != 2 {
		t.Fatalf("origin leg protocol major = %d, the test needs an HTTP/2 origin", originProto.Load())
	}
	// Each GOAWAY retires the origin connection; the next exchange must have
	// opened a new one rather than failing on the one that is going away.
	if originConns.Load() < 3 {
		t.Fatalf("origin connections = %d for 3 exchanges after GOAWAY", originConns.Load())
	}
}

func TestHTTP2RunsTheSamePipelineAsHTTP11(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		w.Header().Set("X-Origin", "yes")
		fmt.Fprintf(w, "origin saw %s %s body=%q", r.Method, r.URL.Path, body)
	}))
	defer origin.Close()

	scripts := t.TempDir()
	writeManifestText(t, scripts, `{
	  "scripts": [
	    {"name":"add-header","phase":"request","code":"$request.headers[\"X-Hook\"] = \"yes\"; $done($request);"},
	    {"name":"rewrite-body","phase":"request","requiresBody":true,"code":"$request.body = $request.body + \"&extra=1\"; $done($request);"},
	    {"name":"append-marker","phase":"response","requiresBody":true,"code":"$done({ body: $response.body + \"|marker\" });"}
	  ],
	  "rewrites": ["^https://[^/]+/redirect/(.*)$ https://redirect.invalid/$1 302"],
	  "blocks": ["^https://[^/]+/blocked"],
	  "maps": [{"pattern":"^https://[^/]+/local", "status":201, "headers":["Content-Type: text/plain"], "body":"mapped"}]
	}`)
	dir := t.TempDir()
	p, err := Start(Config{
		Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca"), CaptureDir: filepath.Join(dir, "bodies"),
		MaxBodyBytes: 1 << 20, MaxRecords: 50, BodyKeep: 20, ScriptsDir: scripts,
		UpstreamCAPaths: []string{originCAFile(t, origin)},
	})
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	proxyURL := &url.URL{Scheme: "http", Host: p.Addr()}
	client := h2OnlyClient(t, p, proxyURL)
	// The rewritten Location is handed back as-is; following it would send the
	// test to a host that does not exist.
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

	// hooks: header added, request body rewritten, response body rewritten
	post, _ := http.NewRequest(http.MethodPost, origin.URL+"/form", strings.NewReader("name=alice"))
	post.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := client.Do(post)
	if err != nil {
		t.Fatalf("post: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.ProtoMajor != 2 || resp.StatusCode != 200 {
		t.Fatalf("post status=%d proto=%s", resp.StatusCode, resp.Proto)
	}
	if string(body) != `origin saw POST /form body="name=alice&extra=1"|marker` {
		t.Fatalf("hooks did not run in the h2 pipeline: %q", body)
	}
	// block -> 403 before the origin
	blocked, err := client.Get(origin.URL + "/blocked")
	if err != nil {
		t.Fatalf("blocked: %v", err)
	}
	io.Copy(io.Discard, blocked.Body)
	blocked.Body.Close()
	if blocked.StatusCode != http.StatusForbidden {
		t.Fatalf("block under h2 = %d, want 403", blocked.StatusCode)
	}
	// map local -> 201 with headers and body
	mapped, err := client.Get(origin.URL + "/local/data")
	if err != nil {
		t.Fatalf("mapped: %v", err)
	}
	mappedBody, _ := io.ReadAll(mapped.Body)
	mapped.Body.Close()
	if mapped.StatusCode != 201 || string(mappedBody) != "mapped" || mapped.Header.Get("Content-Type") != "text/plain" {
		t.Fatalf("map under h2: status=%d type=%q body=%q", mapped.StatusCode, mapped.Header.Get("Content-Type"), mappedBody)
	}
	// rewrite 302 -> Location, no origin contact
	redirect, err := client.Get(origin.URL + "/redirect/abc")
	if err != nil {
		t.Fatalf("redirect: %v", err)
	}
	io.Copy(io.Discard, redirect.Body)
	redirect.Body.Close()
	if redirect.StatusCode != http.StatusFound || redirect.Header.Get("Location") != "https://redirect.invalid/abc" {
		t.Fatalf("rewrite under h2: status=%d location=%q", redirect.StatusCode, redirect.Header.Get("Location"))
	}
	client.CloseIdleConnections()
	// The response may reach the client a moment before its record is stored.
	records := waitRecords(t, p, 4)
	byPath := map[string]sessionRecord{}
	for _, rec := range records {
		byPath[rec.Path] = rec
	}
	if rec := byPath["/form"]; rec.ID == "" || len(rec.ReqHeaders["X-Hook"]) != 1 || rec.ReqHeaders["X-Hook"][0] != "yes" {
		t.Fatalf("request hook header not recorded under h2: %+v", rec)
	}
	if rec := byPath["/blocked"]; rec.Status != http.StatusForbidden {
		t.Fatalf("block record: %+v", rec)
	}
	if rec := byPath["/local/data"]; rec.Status != 201 {
		t.Fatalf("map record: %+v", rec)
	}
	if rec := byPath["/redirect/abc"]; rec.Status != http.StatusFound {
		t.Fatalf("rewrite record: %+v", rec)
	}
}

func TestHTTP2FallsBackToHTTP11TowardsAnHTTPOriginWithoutH2(t *testing.T) {
	origin := originWithoutH2(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "origin-proto=%s", r.Proto)
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := h2OnlyClient(t, p, proxyURL)
	resp, err := client.Get(origin.URL + "/legacy")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.ProtoMajor != 2 || !strings.HasSuffix(string(body), "origin-proto=HTTP/1.1") {
		t.Fatalf("client proto=%s body=%q: the origin leg must fall back to HTTP/1.1", resp.Proto, body)
	}
}

func TestHTTP2ClientResettingAStreamLeavesTheOthersAlive(t *testing.T) {
	release := make(chan struct{})
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/slow" {
			select {
			case <-release:
			case <-r.Context().Done():
				return
			}
		}
		fmt.Fprint(w, "done "+r.URL.Path)
	}))
	defer origin.Close()
	defer close(release)

	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := h2OnlyClient(t, p, proxyURL)
	ctx, cancel := context.WithCancel(context.Background())
	slow, _ := http.NewRequestWithContext(ctx, http.MethodGet, origin.URL+"/slow", nil)
	slowDone := make(chan error, 1)
	go func() {
		resp, err := client.Do(slow)
		if err == nil {
			io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}
		slowDone <- err
	}()
	time.Sleep(150 * time.Millisecond)
	cancel() // the client resets the slow stream
	if err := <-slowDone; err == nil {
		t.Fatalf("the cancelled stream should not have completed")
	}
	// The connection and its other streams must keep working.
	quick, err := client.Get(origin.URL + "/quick")
	if err != nil {
		t.Fatalf("stream after reset: %v", err)
	}
	body, _ := io.ReadAll(quick.Body)
	quick.Body.Close()
	if string(body) != "done /quick" {
		t.Fatalf("body after reset = %q", body)
	}
	client.CloseIdleConnections()
}

func TestHTTP2LargeBodiesAreCapturedUpToTheLimitOnly(t *testing.T) {
	payload := strings.Repeat("b", 300000)
	incoming := strings.Repeat("c", 300000)
	var seen int
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		seen = len(body)
		io.WriteString(w, payload)
	}))
	defer origin.Close()

	p, proxyURL := startTestProxy(t, nil, 64*1024, originCAFile(t, origin))
	client := h2OnlyClient(t, p, proxyURL)
	resp, err := client.Post(origin.URL+"/upload", "text/plain", strings.NewReader(incoming))
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if len(body) != len(payload) || seen != len(incoming) {
		t.Fatalf("bodies were cut: client got %d of %d, origin got %d of %d", len(body), len(payload), seen, len(incoming))
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if !rec.Truncated {
		t.Fatalf("record should be marked truncated")
	}
	for _, file := range []string{rec.ReqBodyFile, rec.RespBodyFile} {
		info, err := os.Stat(file)
		if err != nil {
			t.Fatalf("stat %s: %v", file, err)
		}
		if info.Size() != 64*1024 {
			t.Fatalf("captured body %s is %d bytes, want the 64 KiB limit", file, info.Size())
		}
	}
	if rec.ReqBytes < int64(len(incoming)) || rec.RespBytes < int64(len(payload)) {
		t.Fatalf("byte counters should count what was transferred, not what was kept: %+v", rec)
	}
}

func TestHTTP2RefusedHandshakeIsRecorded(t *testing.T) {
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("origin must not be reached")
	}))
	defer origin.Close()
	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	// h2 offered, but the proxy CA is not trusted: the client must refuse.
	client := h2OnlyClientWithRoots(t, p, proxyURL, origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs)
	_, err := client.Get(origin.URL + "/refused")
	if err == nil {
		t.Fatalf("client accepted the proxy certificate without trusting the CA")
	}
	records := waitRecords(t, p, 1)
	if len(records) != 1 || !strings.Contains(records[0].Error, "client tls handshake") {
		t.Fatalf("expected one refused handshake record, got %+v", records)
	}
}

func h2OnlyClientWithRoots(t *testing.T, p *Proxy, proxyURL *url.URL, roots *x509.CertPool) *http.Client {
	t.Helper()
	cfg := &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: roots, NextProtos: []string{"h2"}}
	return &http.Client{
		Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL), TLSClientConfig: cfg, ForceAttemptHTTP2: true},
		Timeout:   20 * time.Second,
	}
}

// originWithH2 is an httptest TLS server that offers HTTP/2 through ALPN.
func originWithH2(t *testing.T, handler http.Handler) *httptest.Server {
	t.Helper()
	srv := httptest.NewUnstartedServer(handler)
	srv.EnableHTTP2 = true
	srv.StartTLS()
	return srv
}

func TestNonAllowlistedHostIsTunneledForHTTP2Clients(t *testing.T) {
	origin := originWithH2(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "tunneled-proto=%d", r.ProtoMajor)
	}))
	defer origin.Close()
	p, proxyURL := startTestProxy(t, []string{"*.unrelated.example"}, 1<<20)
	cfg := &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: origin.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs, NextProtos: []string{"h2"}}
	client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL), TLSClientConfig: cfg, ForceAttemptHTTP2: true}, Timeout: 20 * time.Second}
	resp, err := client.Get(origin.URL + "/secret")
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "tunneled-proto=2" {
		t.Fatalf("body = %q: a tunnelled h2 client must reach the origin's own h2", body)
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	if len(records) != 1 || !records[0].Tunneled || records[0].RespBodyFile != "" {
		t.Fatalf("expected one tunneled record without body, got %+v", records)
	}
}

func TestStopClosesAnInFlightHTTP2Stream(t *testing.T) {
	release := make(chan struct{})
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-release
	}))
	t.Cleanup(origin.Close)
	t.Cleanup(func() { close(release) }) // runs before origin.Close, which waits for /hang
	p, proxyURL := startTestProxy(t, nil, 1<<20, originCAFile(t, origin))
	client := h2OnlyClient(t, p, proxyURL)
	done := make(chan error, 1)
	go func() {
		resp, err := client.Get(origin.URL + "/hang")
		if err == nil {
			resp.Body.Close()
		}
		done <- err
	}()
	time.Sleep(200 * time.Millisecond)
	stopped := make(chan struct{})
	go func() {
		p.Stop()
		close(stopped)
	}()
	select {
	case <-stopped:
	case <-time.After(5 * time.Second):
		t.Fatalf("Stop did not return while an h2 stream was in flight")
	}
	select {
	case err := <-done:
		if err == nil {
			t.Fatalf("the in-flight stream should have failed once the proxy stopped")
		}
	case <-time.After(5 * time.Second):
		t.Fatalf("the in-flight stream was not released by Stop")
	}
}

// The -Http2 host scenario drives the harness as -h2client. Go's flag package
// only knows flags defined before flag.Parse(), so a flag defined after the
// first Parse exits with "flag provided but not defined" (regression fixed on
// 2026-12-19: h2client flags had been moved below the main Parse while adding
// the upstream origin/relay modes).
func TestH2ClientFlagsAreRegisteredBeforeTheSingleParse(t *testing.T) {
	data, err := os.ReadFile("main_windows.go")
	if err != nil {
		t.Fatalf("read main_windows.go: %v", err)
	}
	text := string(data)
	defined := strings.Index(text, `flag.Bool("h2client"`)
	if defined < 0 {
		t.Fatalf("main_windows.go does not register the h2client flag")
	}
	firstParse := strings.Index(text, "flag.Parse()")
	if firstParse < 0 {
		t.Fatalf("main_windows.go never calls flag.Parse()")
	}
	if defined > firstParse {
		t.Fatalf("h2client is registered after flag.Parse(): -h2client would be rejected")
	}
	if count := strings.Count(text, "flag.Parse()"); count != 1 {
		t.Fatalf("expected exactly one flag.Parse() call, found %d", count)
	}
	for _, flag := range []string{`"proxy"`, `"cafile"`, `"outdir"`, `"parallel"`} {
		at := strings.Index(text, "flag.String("+flag)
		if at < 0 {
			at = strings.Index(text, "flag.Int("+flag)
		}
		if at < 0 || at > firstParse {
			t.Fatalf("h2client flag %s is not registered before flag.Parse()", flag)
		}
	}
}
