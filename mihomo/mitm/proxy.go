package main

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	neturl "net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	script "mihomo-hmos/core/bridge/script"
)

// Config controls one proxy instance. Zero values are normalized by Start.
type Config struct {
	Listen     string   `json:"listen"`
	CADir      string   `json:"caDir"`
	CaptureDir string   `json:"captureDir"`
	AllowHosts []string `json:"allowHosts"`
	// AllowHostsFile takes the allow list from a file instead (see allowfile.go):
	// the page edits the file and a proxy owned by another process picks the
	// change up. An empty file intercepts no host. Exclusive with AllowHosts.
	AllowHostsFile string `json:"allowHostsFile"`
	MaxBodyBytes   int64  `json:"maxBodyBytes"`
	MaxRecords     int    `json:"maxRecords"`
	BodyKeep       int    `json:"bodyKeep"`
	// ScriptsDir points at the app-exported hook snapshot (manifest.json).
	// Empty means "no hooks"; a missing manifest is also treated as empty.
	ScriptsDir string `json:"scriptsDir"`
	// UpstreamCAPaths adds trust anchors for the origin-facing TLS leg on top
	// of the Go system pool. Each entry is a PEM/DER file or a directory of
	// such files (e.g. the HarmonyOS CA store path returned by
	// certificateManager.getCertificateStorePath).
	UpstreamCAPaths []string `json:"upstreamCaPaths"`
	// Upstream routes the origin leg of decrypted traffic through one HTTP
	// (CONNECT) or SOCKS5 proxy, `scheme://[user:pass@]host:port`, instead of
	// dialing origins directly. Empty (the default) dials directly. Blind
	// tunnels and plain http:// requests are not affected. A failing upstream
	// answers 502 and is recorded; nothing falls back to a direct connection.
	Upstream string `json:"upstream"`
	// AdminListen / AdminSecret enable an optional loopback-only read-only HTTP
	// API for MCP inspection (`/mitm/status`, `/mitm/records`, `/mitm/records/{id}`).
	AdminListen string `json:"adminListen,omitempty"`
	AdminSecret string `json:"adminSecret,omitempty"`
}

// Proxy is the loopback MITM proxy.
type Proxy struct {
	cfg  Config
	ca   *certificateAuthority
	rec  *recorder
	hook atomic.Pointer[scriptSet]
	// roots verifies origin certificates; nil is never allowed (Start builds
	// it, and a pool without any anchor is rejected).
	roots *x509.CertPool
	// srv serves the decrypted client leg (HTTP/1.1 and HTTP/2), transport is
	// the origin leg; both are shared by every intercepted connection.
	srv       *http.Server
	transport *http.Transport
	// upstream is the parsed Config.Upstream; nil means the origin leg dials
	// directly.
	upstream *neturl.URL
	// hosts is the allow list in use; replaced in place when it comes from a
	// file.
	hosts atomic.Pointer[allowMatcher]
	// passthrough tracks hosts that rejected our forged certificate or failed
	// pre-ServerHello so later connections fail open to raw TLS passthrough.
	passthrough *tlsPassthroughTable
	// done is closed by Stop; the allow-list watcher exits on it.
	done chan struct{}
	// serving maps each decrypted connection handed to srv to a channel the
	// ConnState hook closes once the server is done with it.
	serving     sync.Map
	ln          net.Listener
	adminLn     net.Listener
	adminSrv    *http.Server
	adminSecret string
	mu          sync.Mutex
	conn        map[net.Conn]struct{}
	wg          sync.WaitGroup

	startedAt time.Time
	closed    bool
}

// Start normalizes cfg and begins accepting connections. It is safe to call
// only once per Proxy; Stop must be called to release the port.
func Start(cfg Config) (*Proxy, error) {
	if cfg.Listen == "" {
		cfg.Listen = "127.0.0.1:8899"
	}
	host, _, err := net.SplitHostPort(cfg.Listen)
	if err != nil {
		return nil, fmt.Errorf("listen address: %w", err)
	}
	if host != "127.0.0.1" && host != "localhost" && host != "::1" {
		return nil, fmt.Errorf("MITM listener must bind to loopback, got %q", host)
	}
	if cfg.CADir == "" {
		return nil, errors.New("ca dir is required")
	}
	if cfg.MaxBodyBytes <= 0 {
		cfg.MaxBodyBytes = 1 << 20
	}
	if cfg.MaxRecords <= 0 {
		cfg.MaxRecords = 200
	}
	if cfg.BodyKeep <= 0 {
		cfg.BodyKeep = 100
	}
	ca, err := loadOrCreateCA(cfg.CADir)
	if err != nil {
		return nil, err
	}
	upstream, err := parseUpstream(cfg.Upstream)
	if err != nil {
		return nil, err
	}
	if upstream != nil {
		// The origin leg must not trust certificates this proxy signs: an
		// upstream that routes a dial back here would then be followed without
		// end instead of failing verification.
		trusted, err := upstreamTrustsOwnCA(cfg.UpstreamCAPaths, ca.cert.Raw)
		if err != nil {
			return nil, fmt.Errorf("upstream: %w", err)
		}
		if trusted {
			return nil, errors.New("upstream: an upstream trust path holds this proxy's own CA; the origin leg would trust certificates signed here and a dial routed back to this proxy would loop")
		}
	}
	if cfg.AllowHostsFile != "" && len(cfg.AllowHosts) > 0 {
		return nil, errors.New("allowHosts and allowHostsFile are alternatives")
	}
	matcher := newAllowMatcher(cfg.AllowHosts, len(cfg.AllowHosts) == 0 && cfg.AllowHostsFile == "")
	if cfg.AllowHostsFile != "" {
		matcher, err = loadAllowFile(cfg.AllowHostsFile)
		if err != nil {
			return nil, err
		}
	}
	hooks, err := loadScripts(cfg.ScriptsDir)
	if err != nil {
		return nil, err
	}
	roots, err := loadUpstreamRoots(cfg.UpstreamCAPaths)
	if err != nil {
		return nil, err
	}
	ln, err := net.Listen("tcp", cfg.Listen)
	if err != nil {
		return nil, fmt.Errorf("listen %s: %w", cfg.Listen, err)
	}
	if upstreamIsOwnListener(upstream, ln.Addr()) {
		_ = ln.Close()
		return nil, fmt.Errorf("upstream %s is this proxy's own listener: every origin dial would come straight back", upstreamLabel(upstream))
	}
	p := &Proxy{
		cfg:         cfg,
		ca:          ca,
		rec:         newRecorder(cfg.CaptureDir, int(cfg.MaxBodyBytes), cfg.MaxRecords),
		roots:       roots,
		upstream:    upstream,
		passthrough: newTLSPassthroughTable(),
		ln:          ln,
		conn:        map[net.Conn]struct{}{},
		done:        make(chan struct{}),
		startedAt:   time.Now(),
	}
	p.hook.Store(hooks)
	p.hosts.Store(matcher)
	p.transport = p.newTransport()
	p.srv = p.newServer()
	if cfg.AllowHostsFile != "" {
		p.wg.Add(1)
		go p.watchAllowFile()
	}
	if cfg.ScriptsDir != "" {
		p.wg.Add(1)
		go p.watchScriptsDir()
	}
	if err := p.startAdmin(cfg.AdminListen, cfg.AdminSecret); err != nil {
		p.Stop()
		return nil, err
	}
	p.wg.Add(1)
	go p.acceptLoop()
	return p, nil
}

// Addr returns the bound address (useful when Listen used :0).
func (p *Proxy) Addr() string { return p.ln.Addr().String() }

// Stop closes the listener and all live connections and waits for handlers.
func (p *Proxy) Stop() {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.closed = true
	if p.done != nil {
		select {
		case <-p.done:
		default:
			close(p.done)
		}
	}
	_ = p.ln.Close()
	for c := range p.conn {
		_ = c.Close()
	}
	p.mu.Unlock()
	// In-flight streams see their connections close; their handlers exit
	// through the cancelled request context.
	if p.srv != nil {
		_ = p.srv.Close()
	}
	if p.adminSrv != nil {
		_ = p.adminSrv.Close()
	}
	if p.adminLn != nil {
		_ = p.adminLn.Close()
	}
	if p.transport != nil {
		p.transport.CloseIdleConnections()
	}
	p.wg.Wait()
}

// CAPath returns the CA certificate path (empty when CA is not loaded).
func (p *Proxy) CAPath() string {
	if p.ca == nil {
		return ""
	}
	return strings.TrimRight(p.cfg.CADir, "/\\") + "/ca.crt"
}

// Recent returns the newest captured records.
func (p *Proxy) Recent(limit int) []sessionRecord { return p.rec.list() }

// currentHooks returns the active hook/rewrite snapshot (nil when none loaded).
func (p *Proxy) currentHooks() *scriptSet {
	return p.hook.Load()
}

// watchScriptsDir polls ScriptsDir/manifest.json and atomically swaps the
// compiled hooks/rewrites/blocks/maps on change, keeping the previous set on error.
func (p *Proxy) watchScriptsDir() {
	defer p.wg.Done()
	manifestPath := filepath.Join(p.cfg.ScriptsDir, "manifest.json")
	lastRaw, _ := os.ReadFile(manifestPath)
	ticker := time.NewTicker(allowFilePollInterval)
	defer ticker.Stop()
	lastErr := ""
	for {
		select {
		case <-p.done:
			return
		case <-ticker.C:
		}
		raw, err := os.ReadFile(manifestPath)
		if err != nil {
			if os.IsNotExist(err) {
				if len(lastRaw) > 0 {
					lastRaw = nil
					p.hook.Store(&scriptSet{})
					log.Printf("[mitm] manifest removed; hooks cleared")
				}
				lastErr = ""
				continue
			}
			if err.Error() != lastErr {
				log.Printf("[mitm] scripts manifest read: %v (previous hooks kept)", err)
				lastErr = err.Error()
			}
			continue
		}
		if bytes.Equal(raw, lastRaw) {
			continue
		}
		next, err := loadScripts(p.cfg.ScriptsDir)
		if err != nil {
			if err.Error() != lastErr {
				log.Printf("[mitm] scripts manifest reload: %v (previous hooks kept)", err)
				lastErr = err.Error()
			}
			continue
		}
		lastRaw = raw
		lastErr = ""
		p.hook.Store(next)
		log.Printf("[mitm] hooks manifest reloaded: %d script(s), %d rewrite(s), %d block(s), %d map(s)",
			len(next.Names()), len(next.rewrites), len(next.blocks), len(next.maps))
	}
}

// StatusJSON describes the running proxy for the ArkTS/NAPI layer.
func (p *Proxy) StatusJSON() string {
	status := map[string]any{
		"running":   true,
		"addr":      p.Addr(),
		"caPath":    p.CAPath(),
		"startedAt": p.startedAt.UnixMilli(),
		"records":   len(p.rec.list()),
		"hooks":     p.currentHooks().Names(),
		// The upstream without its credentials; empty while the origin leg
		// dials directly.
		"upstream": upstreamLabel(p.upstream),
	}
	if fallback := p.passthrough.summary(time.Now()); fallback.Count > 0 || fallback.ActiveHosts > 0 {
		status["tlsFallback"] = fallback
	}
	payload, _ := json.Marshal(status)
	return string(payload)
}

func (p *Proxy) track(c net.Conn) {
	p.mu.Lock()
	p.conn[c] = struct{}{}
	p.mu.Unlock()
}

func (p *Proxy) untrack(c net.Conn) {
	p.mu.Lock()
	delete(p.conn, c)
	p.mu.Unlock()
}

func (p *Proxy) acceptLoop() {
	defer p.wg.Done()
	for {
		conn, err := p.ln.Accept()
		if err != nil {
			return
		}
		p.track(conn)
		p.wg.Add(1)
		go func() {
			defer p.wg.Done()
			defer p.untrack(conn)
			p.handle(conn)
		}()
	}
}

// initialReadDeadline bounds reading the initial HTTP proxy request line/headers.
var initialReadDeadline = 120 * time.Second

func (p *Proxy) handle(conn net.Conn) {
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(initialReadDeadline))
	reader := bufio.NewReader(conn)
	req, err := http.ReadRequest(reader)
	if err != nil {
		return
	}
	if req.Method == http.MethodConnect {
		p.handleConnect(conn, reader, req)
		return
	}
	p.forwardPlainHTTP(conn, reader, req)
}

// nonTLSProbeTimeout bounds the wait for the first client byte after a CONNECT
// tunnel is established. A server-speaks-first protocol (SMTP, FTP control, SSH)
// sends nothing until the server greets, so a timeout falls back to a blind
// relay instead of failing the connection. Local TLS clients send ClientHello
// immediately after 200 Connection Established, so 2s is ample without stalling
// non-TLS protocols.
var nonTLSProbeTimeout = 2 * time.Second

// tlsHandshakeTimeout bounds the client-side TLS handshake after the first
// 0x16 record byte arrives, so a stalled client cannot hold a goroutine forever.
var tlsHandshakeTimeout = 15 * time.Second

// handleConnect decides between TLS interception and a blind tunnel.
func (p *Proxy) handleConnect(conn net.Conn, reader *bufio.Reader, req *http.Request) {
	startedAt := time.Now()
	target := req.Host
	if target == "" {
		target = req.RequestURI
	}
	host := target
	if h, _, err := net.SplitHostPort(target); err == nil {
		host = h
	}
	if !p.interceptHost(host) {
		p.tunnelWithReason(conn, reader, target, host, "")
		return
	}
	if p.passthrough.active(host, time.Now()) {
		p.tunnelWithReason(conn, reader, target, host, passthroughReasonAfterRejection)
		return
	}

	if _, err := io.WriteString(conn, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	// A CONNECT tunnel is not always TLS: capture-all routes every TCP
	// connection here, so a protocol that does not start with a TLS ClientHello
	// (record type 0x16) is relayed as a blind tunnel instead of being cut off
	// by a failed TLS handshake. Peeked bytes stay in the reader for the relay.
	_ = conn.SetReadDeadline(time.Now().Add(nonTLSProbeTimeout))
	first, peekErr := reader.Peek(1)
	_ = conn.SetReadDeadline(time.Time{})
	if peekErr != nil {
		if timeout, ok := peekErr.(net.Error); !ok || !timeout.Timeout() {
			return
		}
		p.tunnelEstablishedWithPrefix(conn, reader, target, host, startedAt, nil, "")
		return
	}
	if first[0] != 0x16 {
		p.tunnelEstablishedWithPrefix(conn, reader, target, host, startedAt, nil, "")
		return
	}
	// http.ReadRequest may have buffered bytes beyond the CONNECT headers
	// (the TLS ClientHello); hand them to the TLS server via a reader-backed
	// conn instead of reading the raw socket separately. handshakeProbeConn
	// records the ClientHello and suppresses pre-ServerHello alerts so an
	// early handshake failure or SNI passthrough hit can replay raw to origin.
	wrapped := &bufferedConn{Conn: conn, reader: reader}
	probe := newHandshakeProbeConn(wrapped)
	var helloSnapshot *clientHelloSnapshot
	tlsConn := tls.Server(probe, &tls.Config{
		MinVersion: tls.VersionTLS12,
		// Keep the client's advertised TLS capabilities even when it later
		// rejects our certificate. When SNI matches a host already remembered
		// for passthrough (e.g. a CONNECT carrying a raw IP), abort before any
		// ServerHello so the recorded ClientHello replays to the real origin.
		GetConfigForClient: func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
			helloSnapshot = captureClientHello(hello)
			if hello.ServerName != "" && p.passthrough.active(hello.ServerName, time.Now()) {
				return nil, errPassthroughRequested
			}
			return nil, nil
		},
		// Offer HTTP/2 next to HTTP/1.1: a client that negotiates h2 gets the
		// same pipeline served over multiplexed streams.
		NextProtos: []string{alpnH2, "http/1.1"},
		GetCertificate: func(hello *tls.ClientHelloInfo) (*tls.Certificate, error) {
			name := hello.ServerName
			if name == "" {
				name = host
			}
			return p.ca.leafFor(name)
		},
	})
	_ = conn.SetDeadline(time.Now().Add(tlsHandshakeTimeout))
	err := tlsConn.Handshake()
	probe.finishProbe()
	if err != nil {
		// Tier 1 fail-open: no server handshake bytes reached the client, so
		// it is still waiting for ServerHello. Replay the recorded ClientHello
		// over a raw TCP tunnel to the real origin on this same connection.
		if !probe.wroteServerHandshake && len(probe.recorded) > 0 && !probe.overflowed &&
			(errors.Is(err, errPassthroughRequested) || !isHandshakeTimeoutOrEOF(err)) {
			reason := passthroughReasonClientHelloFallback
			if errors.Is(err, errPassthroughRequested) {
				reason = passthroughReasonAfterRejection
			} else {
				p.passthrough.recordFallback(passthroughKeyFor(host, helloSnapshot), reason, time.Now())
			}
			recordHost := host
			if helloSnapshot != nil && helloSnapshot.ServerName != "" {
				recordHost = helloSnapshot.ServerName
			}
			p.tunnelEstablishedWithPrefix(conn, reader, target, recordHost, startedAt, probe.recorded, reason)
			return
		}
		// Tier 2 fail-open: the client saw our forged certificate and rejected
		// it (unknown CA / SSL pinning). That connection holds forged state and
		// must close, but remember the host for tlsPassthroughTTL so retries
		// succeed over raw TLS passthrough instead of breaking the app.
		if probe.wroteServerHandshake {
			p.passthrough.remember(passthroughKeyFor(host, helloSnapshot), "client tls handshake: "+err.Error(), time.Now())
		}
		// Record the failure honestly: no record at all would make the exchange
		// look like it never reached the proxy.
		p.rec.add(sessionRecord{
			ID:          p.rec.newID(),
			StartedAt:   startedAt.UnixMilli(),
			DurationMs:  time.Since(startedAt).Milliseconds(),
			Host:        host,
			Method:      http.MethodConnect,
			ClientHello: helloSnapshot,
			Stage:       stageClientTLS,
			Error:       "client tls handshake: " + err.Error(),
		})
		return
	}
	// The deadline set when the connection arrived has bounded reading
	// the CONNECT and the TLS handshake. The decrypted phase is governed
	// by the http.Server timeouts instead, so a long download or an
	// HTTP/2 connection carrying streams for hours is not cut off.
	_ = conn.SetDeadline(time.Time{})
	p.serve(tlsConn)
}

// tunnelWithReason copies bytes without decryption (non-intercepted host or
// remembered TLS passthrough after certificate rejection).
func (p *Proxy) tunnelWithReason(client net.Conn, reader *bufio.Reader, target, host, reason string) {
	clock := newStageClock(time.Now())
	rec := sessionRecord{
		ID:                p.rec.newID(),
		StartedAt:         clock.start.UnixMilli(),
		Host:              host,
		Method:            "CONNECT",
		Tunneled:          true,
		PassthroughReason: reason,
		clock:             clock,
	}
	upstream, err := net.DialTimeout("tcp", ensurePort(target, "443"), 15*time.Second)
	clock.markConnect(time.Now())
	if err != nil {
		rec.Stage = stageDial
		rec.Error = "dial: " + err.Error()
		p.stampDuration(&rec)
		p.rec.add(rec)
		writeProxyError(client, http.StatusBadGateway, rec.Error)
		return
	}
	defer upstream.Close()
	if _, err := io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		rec.Stage = stageClient
		rec.Error = "write response: " + err.Error()
		p.stampDuration(&rec)
		p.rec.add(rec)
		return
	}
	p.relayTunnel(client, reader, upstream, nil, &rec)
}

// tunnelEstablishedWithPrefix relays a CONNECT tunnel whose 200 response was
// already written: either the protocol is not TLS, or a pre-ServerHello TLS
// fallback is replaying the recorded ClientHello prefix to the real origin.
func (p *Proxy) tunnelEstablishedWithPrefix(client net.Conn, reader *bufio.Reader, target, host string, startedAt time.Time, prefix []byte, reason string) {
	clock := newStageClock(startedAt)
	rec := sessionRecord{
		ID:                p.rec.newID(),
		StartedAt:         startedAt.UnixMilli(),
		Host:              host,
		Method:            "CONNECT",
		Tunneled:          true,
		PassthroughReason: reason,
		clock:             clock,
	}
	upstream, err := net.DialTimeout("tcp", ensurePort(target, "443"), 15*time.Second)
	clock.markConnect(time.Now())
	if err != nil {
		rec.Stage = stageDial
		rec.Error = "dial: " + err.Error()
		p.stampDuration(&rec)
		p.rec.add(rec)
		return
	}
	defer upstream.Close()
	p.relayTunnel(client, reader, upstream, prefix, &rec)
}

// relayTunnel copies bytes in both directions and records the byte totals.
// Each direction half-closes its destination when the source ends, so a peer
// that waits for EOF before closing (an echo server, a plain request/response
// protocol) lets the other direction finish and the record be written.
func (p *Proxy) relayTunnel(client net.Conn, reader *bufio.Reader, upstream net.Conn, prefix []byte, rec *sessionRecord) {
	// Clear the initial request deadline from handle() so long-lived blind
	// tunnels (SSH, IM push sockets, non-intercepted streams) are not cut off.
	_ = client.SetDeadline(time.Time{})
	var prefixWritten int64
	if len(prefix) > 0 {
		n, err := upstream.Write(prefix)
		prefixWritten = int64(n)
		if err != nil {
			rec.ReqBytes = prefixWritten
			rec.Stage = stageOrigin
			rec.Error = "replay client hello: " + err.Error()
			p.stampDuration(rec)
			p.rec.add(*rec)
			return
		}
	}
	upBytes := &countingWriter{}
	downBytes := &countingWriter{}
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		_, _ = io.Copy(upstream, io.TeeReader(reader, upBytes))
		closeWrite(upstream)
	}()
	go func() {
		defer wg.Done()
		_, _ = io.Copy(client, io.TeeReader(upstream, downBytes))
		closeWrite(client)
	}()
	wg.Wait()
	rec.ReqBytes = prefixWritten + upBytes.n
	rec.RespBytes = downBytes.n
	p.stampDuration(rec)
	p.rec.add(*rec)
}

// closeWrite half-closes a TCP connection; other net.Conn types are left alone.
func closeWrite(conn net.Conn) {
	if tcp, ok := conn.(*net.TCPConn); ok {
		_ = tcp.CloseWrite()
	}
}

// forwardPlainHTTP handles absolute-form http:// requests (no CONNECT).
func (p *Proxy) forwardPlainHTTP(client net.Conn, reader *bufio.Reader, req *http.Request) {
	_ = reader
	clock := newStageClock(time.Now())
	rec := sessionRecord{
		ID:             p.rec.newID(),
		StartedAt:      clock.start.UnixMilli(),
		Host:           req.Host,
		Method:         req.Method,
		Path:           req.URL.RequestURI(),
		ReqHeaders:     maskHeaderValues(req.Header),
		ClientProtocol: req.Proto,
		clock:          clock,
	}
	targetURL := req.URL.String()
	hooks := p.currentHooks()
	if hooks.Blocked(targetURL) {
		p.stampDuration(&rec)
		p.respondSynthetic(client, rec, script.Response{
			StatusCode: http.StatusForbidden,
			Headers:    map[string]string{"Content-Type": "text/plain"},
			Body:       "Blocked by Aquascope",
		})
		return
	}
	if mapped, ok := hooks.MatchMap(targetURL); ok {
		p.stampDuration(&rec)
		p.respondSynthetic(client, rec, script.Response{
			StatusCode: mapped.status,
			Headers:    mapped.headers,
			Body:       mapped.body,
		})
		return
	}
	if target, status, ok := hooks.RewriteRequest(targetURL); ok {
		if status > 0 {
			rec.Status = status
			fmt.Fprintf(client, "HTTP/1.1 %d %s\r\nLocation: %s\r\nContent-Length: 0\r\n\r\n",
				status, http.StatusText(status), target)
			p.finish(rec, nil, nil)
			return
		}
		if parsed, err := neturl.Parse(target); err == nil && parsed.Host != "" {
			req.URL = parsed
			req.Host = parsed.Host
			rec.Host = parsed.Host
			rec.Path = parsed.RequestURI()
		}
	}
	if hooks.HasRequest() {
		body, replay, truncated, err := readBodyPrefix(req.Body, p.cfg.MaxBodyBytes)
		if err != nil {
			if req.Body != nil {
				_ = req.Body.Close()
			}
			rec.Error = "read request body: " + err.Error()
			rec.Stage = stageRequest
			p.stampDuration(&rec)
			p.rec.add(rec)
			writeProxyError(client, http.StatusBadGateway, rec.Error)
			return
		}
		if truncated {
			// Match the decrypted HTTPS leg: an over-budget body is not handed
			// to scripts in part. Replay every byte already consumed and keep
			// streaming the remainder so the origin receives the intact body.
			req.Body = &boundReadCloser{Reader: replay, closer: req.Body}
			defer req.Body.Close()
			rec.HookErrors = append(rec.HookErrors,
				fmt.Sprintf("request body exceeds %d bytes: request hooks skipped", p.cfg.MaxBodyBytes))
			rec.Truncated = true
		} else {
			if req.Body != nil {
				_ = req.Body.Close()
			}
			view := hookRequestView(req, "http", body)
			hookStart := time.Now()
			rewritten, synthetic, hookErrs := runRequestHooks(hooks, view, p.cfg.MaxBodyBytes)
			clock.addHooks(time.Since(hookStart))
			for _, hookErr := range hookErrs {
				log.Printf("[mitm] request hook: %s", hookErr)
			}
			rec.HookErrors = append(rec.HookErrors, hookErrs...)
			if synthetic != nil {
				p.respondSynthetic(client, rec, *synthetic)
				return
			}
			if err := applyHookRequest(req, rewritten, p.cfg.MaxBodyBytes); err != nil {
				rec.Error = "apply request hook: " + err.Error()
				rec.Stage = stageRequestHooks
				p.stampDuration(&rec)
				p.rec.add(rec)
				writeProxyError(client, http.StatusBadGateway, rec.Error)
				return
			}
			rec.ReqHeaders = maskHeaderValues(req.Header)
		}
	}
	host := req.URL.Hostname()
	if req.URL.Port() == "" {
		req.URL.Host = net.JoinHostPort(host, "80")
	}
	upstream, err := net.DialTimeout("tcp", req.URL.Host, 15*time.Second)
	clock.markConnect(time.Now())
	if err != nil {
		rec.Error = "dial: " + err.Error()
		rec.Stage = stageDial
		p.stampDuration(&rec)
		p.rec.add(rec)
		writeProxyError(client, http.StatusBadGateway, rec.Error)
		return
	}
	defer upstream.Close()
	req.RequestURI = ""
	req.URL.Scheme = ""
	req.URL.Host = ""
	reqBytes := &countingWriter{}
	bodyCapture := &cappedBuffer{limit: int(p.cfg.MaxBodyBytes)}
	if req.Body != nil && req.Body != http.NoBody {
		req.Body = io.NopCloser(io.TeeReader(req.Body, bodyCapture))
	}
	if err := req.Write(io.MultiWriter(upstream, reqBytes)); err != nil {
		rec.Error = "write request: " + err.Error()
		rec.Stage = stageOrigin
	} else {
		clock.markWrote(time.Now())
		upReader := bufio.NewReader(upstream)
		if resp, err := http.ReadResponse(upReader, req); err != nil {
			rec.Error = "read response: " + err.Error()
			rec.Stage = stageOrigin
		} else {
			defer resp.Body.Close()
			clock.markFirstByte(time.Now())
			rec.Status = resp.StatusCode
			if hooks.HasResponse() {
				body, replay, truncated, readErr := readBodyPrefix(resp.Body, p.cfg.MaxBodyBytes)
				if readErr != nil {
					rec.Error = "read response body: " + readErr.Error()
					rec.Stage = stageResponse
					rec.ReqBytes = reqBytes.n
					p.finish(rec, bodyCapture, nil)
					return
				}
				if truncated {
					// Keep the original Content-Length and the complete stream for
					// the client; only the capture buffer below retains a prefix.
					resp.Body = &boundReadCloser{Reader: replay, closer: resp.Body}
					rec.HookErrors = append(rec.HookErrors,
						fmt.Sprintf("response body exceeds %d bytes: response hooks skipped", p.cfg.MaxBodyBytes))
					rec.Truncated = true
				} else {
					view := script.Response{StatusCode: resp.StatusCode, Headers: flattenHeaders(resp.Header), Body: string(body)}
					hookStart := time.Now()
					rewritten, hookErrs := runResponseHooks(hooks, hookRequestView(req, "http", nil), view, p.cfg.MaxBodyBytes)
					clock.addHooks(time.Since(hookStart))
					for _, hookErr := range hookErrs {
						log.Printf("[mitm] response hook: %s", hookErr)
					}
					rec.HookErrors = append(rec.HookErrors, hookErrs...)
					if err := applyHookResponse(resp, rewritten, p.cfg.MaxBodyBytes); err != nil {
						rec.Error = "apply response hook: " + err.Error()
						rec.Stage = stageResponseHooks
					}
				}
			}
			rec.RespHeaders = maskHeaderValues(resp.Header)
			respCapture := &cappedBuffer{limit: int(p.cfg.MaxBodyBytes)}
			if resp.Body != nil && resp.Body != http.NoBody {
				resp.Body = io.NopCloser(io.TeeReader(resp.Body, respCapture))
			}
			respBytes := &countingWriter{}
			if err := resp.Write(io.MultiWriter(client, respBytes)); err != nil {
				rec.Error = "write response: " + err.Error()
				rec.Stage = stageClient
			}
			rec.RespBytes = respBytes.n
			rec.Truncated = rec.Truncated || bodyCapture.truncated || respCapture.truncated
			rec.ReqBytes = reqBytes.n
			p.finish(rec, bodyCapture, respCapture)
			return
		}
	}
	rec.ReqBytes = reqBytes.n
	p.finish(rec, bodyCapture, nil)
}

func ensurePort(hostport, port string) string {
	if _, _, err := net.SplitHostPort(hostport); err == nil {
		return hostport
	}
	return net.JoinHostPort(hostport, port)
}

func writeProxyError(w io.Writer, status int, message string) {
	body := []byte(message)
	_, _ = fmt.Fprintf(w, "HTTP/1.1 %d %s\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		status, http.StatusText(status), len(body), body)
}

// countingWriter counts bytes written through it.
type countingWriter struct{ n int64 }

// bufferedConn is a net.Conn that consumes already-buffered bytes first.
type bufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (b *bufferedConn) Read(p []byte) (int, error) { return b.reader.Read(p) }

func (c *countingWriter) Write(p []byte) (int, error) {
	c.n += int64(len(p))
	return len(p), nil
}

// cappedBuffer keeps at most limit bytes and records whether more arrived.
type cappedBuffer struct {
	limit     int
	buf       []byte
	truncated bool
}

func (c *cappedBuffer) Write(p []byte) (int, error) {
	remaining := c.limit - len(c.buf)
	if remaining <= 0 {
		if len(p) > 0 {
			c.truncated = true
		}
		return len(p), nil
	}
	if len(p) > remaining {
		c.buf = append(c.buf, p[:remaining]...)
		c.truncated = true
		return len(p), nil
	}
	c.buf = append(c.buf, p...)
	return len(p), nil
}

// parseListenPort is used by tests to read a port from an address.
func parseListenPort(addr string) int {
	_, port, _ := net.SplitHostPort(addr)
	n, _ := strconv.Atoi(port)
	return n
}

// loadUpstreamRoots builds the trust pool for the origin-facing TLS leg: the
// Go system pool plus any configured extra paths. Unlike the client-facing
// side (where this proxy is the CA), the origin certificate is verified like
// any other TLS client would verify it; only explicitly configured anchors are
// added, so a self-signed origin must be listed in upstreamCaPaths.
func loadUpstreamRoots(paths []string) (*x509.CertPool, error) {
	pool, sysErr := x509.SystemCertPool()
	if sysErr != nil {
		log.Printf("[mitm] system certificate pool unavailable: %v", sysErr)
	}
	if pool == nil {
		pool = x509.NewCertPool()
	}
	systemCerts := 0
	if sysErr == nil {
		systemCerts = len(pool.Subjects())
	}
	added := 0
	for _, raw := range paths {
		path := strings.TrimSpace(raw)
		if path == "" {
			continue
		}
		info, err := os.Stat(path)
		if err != nil {
			return nil, fmt.Errorf("upstream trust path %q: %w", path, err)
		}
		if !info.IsDir() {
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, fmt.Errorf("upstream trust path %q: %w", path, err)
			}
			n := addTrustAnchors(pool, data)
			if n == 0 {
				return nil, fmt.Errorf("upstream trust path %q: no certificate found", path)
			}
			added += n
			continue
		}
		entries, err := os.ReadDir(path)
		if err != nil {
			return nil, fmt.Errorf("upstream trust directory %q: %w", path, err)
		}
		dirAdded := 0
		for _, entry := range entries {
			if entry.IsDir() {
				continue
			}
			data, err := os.ReadFile(filepath.Join(path, entry.Name()))
			if err != nil {
				log.Printf("[mitm] upstream trust file %s unreadable: %v", entry.Name(), err)
				continue
			}
			dirAdded += addTrustAnchors(pool, data)
		}
		if dirAdded == 0 {
			return nil, fmt.Errorf("upstream trust directory %q: no certificate found", path)
		}
		added += dirAdded
	}
	if systemCerts == 0 && added == 0 {
		// Fail closed at handshake time rather than refusing to start: a
		// missed trust-store path makes every intercepted TLS request fail
		// with "x509: certificate signed by unknown authority" and the error
		// is visible in the captured record.
		log.Printf("[mitm] WARNING: no upstream trust anchors loaded (system pool empty, upstreamCaPaths gave no certificate); intercepted TLS origins will fail verification")
	}
	return pool, nil
}

// addTrustAnchors adds every certificate found in data (PEM bundle or DER
// certificates) to pool and reports how many were added (0 = not a certificate).
func addTrustAnchors(pool *x509.CertPool, data []byte) int {
	if bytes.Contains(data, []byte("-----BEGIN CERTIFICATE-----")) {
		count := bytes.Count(data, []byte("-----BEGIN CERTIFICATE-----"))
		if !pool.AppendCertsFromPEM(data) {
			return 0
		}
		return count
	}
	certs, err := x509.ParseCertificates(data)
	if err != nil {
		return 0
	}
	for _, cert := range certs {
		pool.AddCert(cert)
	}
	return len(certs)
}
