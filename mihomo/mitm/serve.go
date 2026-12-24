package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	script "mihomo-hmos/core/bridge/script"
)

// Interception pipeline. One http.Handler answers the decrypted side of an
// intercepted connection for HTTP/1.1 and HTTP/2 alike: net/http selects HTTP/2
// when ALPN negotiated it and owns multiplexing, flow control, RST_STREAM and
// GOAWAY, so the order block -> map local -> rewrite -> request hooks ->
// origin -> response hooks -> capture is the same for both protocols by
// construction instead of by two implementations kept in sync.

// serverIdleTimeout closes a decrypted connection that has carried no request
// and no stream for this long; an HTTP/2 connection is sent a GOAWAY first.
// It is the bound that keeps cleared-deadline connections from living forever,
// and a variable only so tests can shorten it.
var serverIdleTimeout = 120 * time.Second

const (
	serverReadHeaderTimeout = 60 * time.Second
	upstreamDialTimeout     = 15 * time.Second
	upstreamHeaderTimeout   = 60 * time.Second
	upstreamIdleTimeout     = 60 * time.Second
	// Client-facing protocols, most preferred first. A client that does not
	// offer h2 keeps talking HTTP/1.1 on the same listener.
	alpnH2 = "h2"
)

// newServer serves the decrypted requests of intercepted connections. The
// timeouts bound a decrypted connection without cutting an active one: an
// idle connection is closed after serverIdleTimeout, a request head must
// arrive within serverReadHeaderTimeout, and a stream that keeps exchanging
// data is not subject to any absolute lifetime.
func (p *Proxy) newServer() *http.Server {
	return &http.Server{
		Handler:           http.HandlerFunc(p.serveExchange),
		ReadHeaderTimeout: serverReadHeaderTimeout,
		IdleTimeout:       serverIdleTimeout,
		MaxHeaderBytes:    1 << 20,
		ConnState:         p.connState,
	}
}

// connState releases the connection goroutine once the server is done with a
// decrypted connection: after the last HTTP/1.1 response, or after the
// HTTP/2 connection sent its GOAWAY or hit a read error. Hijacked connections
// (WebSocket) release themselves when serveWebSocket returns so handle() does
// not close the underlying socket early.
func (p *Proxy) connState(c net.Conn, state http.ConnState) {
	if state != http.StateClosed {
		return
	}
	p.releaseServed(c)
}

func (p *Proxy) releaseServed(c net.Conn) {
	if done, ok := p.serving.LoadAndDelete(c); ok {
		close(done.(chan struct{}))
	}
}

// newTransport is the origin leg. It negotiates HTTP/2 with origins that offer
// it and falls back to HTTP/1.1 otherwise; certificates are verified against
// the pool Start built (system roots plus upstreamCaPaths), never skipped.
func (p *Proxy) newTransport() *http.Transport {
	transport := &http.Transport{
		DialContext: (&net.Dialer{Timeout: upstreamDialTimeout, KeepAlive: 30 * time.Second}).DialContext,
		TLSClientConfig: &tls.Config{
			RootCAs:    p.roots,
			MinVersion: tls.VersionTLS12,
		},
		ForceAttemptHTTP2: true,
		// The client's own Accept-Encoding is forwarded untouched, so bodies
		// are captured and rewritten exactly as they travel.
		DisableCompression:     true,
		MaxIdleConns:           32,
		MaxIdleConnsPerHost:    8,
		IdleConnTimeout:        upstreamIdleTimeout,
		ResponseHeaderTimeout:  upstreamHeaderTimeout,
		MaxResponseHeaderBytes: 1 << 20,
	}
	if p.upstream != nil {
		// net/http speaks HTTP CONNECT and SOCKS5 to the upstream, sending the
		// host name for the upstream to resolve; user:pass in the URL is sent
		// as proxy credentials.
		transport.Proxy = http.ProxyURL(p.upstream)
	}
	return transport
}

// oneConnListener hands a single accepted connection to http.Server.Serve and
// then behaves like a closed listener.
type oneConnListener struct {
	conn net.Conn
	once sync.Once
	done chan struct{}
	// accepted reports whether the server took the connection (a server that
	// is already shutting down returns before the first Accept).
	accepted atomic.Bool
}

func (l *oneConnListener) Accept() (net.Conn, error) {
	select {
	case <-l.done:
		return nil, http.ErrServerClosed
	default:
	}
	l.once.Do(func() { close(l.done) })
	l.accepted.Store(true)
	return l.conn, nil
}

func (l *oneConnListener) Close() error {
	l.once.Do(func() { close(l.done) })
	return nil
}

func (l *oneConnListener) Addr() net.Addr { return l.conn.LocalAddr() }

// serve serves the decrypted requests of one intercepted TLS connection until
// the client closes it or the proxy stops. http.Server.Serve hands the
// connection to a goroutine of its own and returns as soon as the listener is
// exhausted, so this waits for the server to report the connection closed:
// returning earlier would close the socket under the running handler.
func (p *Proxy) serve(tlsConn *tls.Conn) {
	done := make(chan struct{})
	p.serving.Store(tlsConn, done)
	defer p.serving.Delete(tlsConn)
	ln := &oneConnListener{conn: tlsConn, done: make(chan struct{})}
	_ = p.srv.Serve(ln)
	if !ln.accepted.Load() {
		_ = tlsConn.Close()
		return
	}
	<-done
}

// serveExchange forwards one decrypted request, captures both sides and writes
// the response back to the client.
func (p *Proxy) serveExchange(w http.ResponseWriter, req *http.Request) {
	maxBody := p.cfg.MaxBodyBytes
	clock := newStageClock(time.Now())
	rec := sessionRecord{
		ID:             p.rec.newID(),
		StartedAt:      clock.start.UnixMilli(),
		Host:           req.Host,
		Method:         req.Method,
		Path:           req.URL.RequestURI(),
		ReqHeaders:     maskHeaderValues(req.Header),
		ClientProtocol: req.Proto,
		ClientTLS:      tlsSessionFromState(req.TLS),
		clock:          clock,
	}
	targetURL := "https://" + req.Host + req.URL.RequestURI()
	hooks := p.currentHooks()
	if hooks.Blocked(targetURL) {
		p.writeSynthetic(w, rec, script.Response{
			StatusCode: http.StatusForbidden,
			Headers:    map[string]string{"Content-Type": "text/plain"},
			Body:       "Blocked by Aquascope",
		})
		return
	}
	if mapped, ok := hooks.MatchMap(targetURL); ok {
		p.writeSynthetic(w, rec, script.Response{
			StatusCode: mapped.status,
			Headers:    mapped.headers,
			Body:       mapped.body,
		})
		return
	}
	if target, status, ok := hooks.RewriteRequest(targetURL); ok {
		if synth, isReject := rejectShortcutResponse(target); isReject {
			p.writeSynthetic(w, rec, synth)
			return
		}
		if status > 0 {
			// Like the plain http:// leg: the record keeps the requested
			// path and status, the target travels in the Location header.
			rec.Status = status
			w.Header().Set("Location", target)
			w.WriteHeader(status)
			p.finish(rec, nil, nil)
			return
		}
		if parsed, err := url.Parse(target); err == nil && parsed.Host != "" {
			req.URL = parsed
			req.Host = parsed.Host
			rec.Host = parsed.Host
			rec.Path = parsed.RequestURI()
		}
	}

	if hooks.ApplyHeaderRewrites("request", targetURL, req.Header) {
		rec.ReqHeaders = maskHeaderValues(req.Header)
	}

	if isWebSocketUpgrade(req) {
		p.serveWebSocket(w, req, rec)
		return
	}

	// Counters count what travels, capture buffers keep at most maxBody of it.
	bodyCounter := &countingReadCloser{rc: req.Body}
	bodyCapture := &cappedBuffer{limit: int(maxBody)}
	p.wrapBody(req, bodyCounter, bodyCapture)
	if hooks.HasRequest() {
		body, replay, truncated, err := readBodyPrefix(req.Body, maxBody)
		if err != nil {
			rec.Stage = stageRequest
			p.fail(w, rec, bodyCapture, "read request body: "+err.Error(), req.Context().Err())
			return
		}
		if truncated {
			// A body larger than the limit is not handed to scripts in part:
			// it travels on untouched and the record says why nothing ran.
			// The consumed prefix already passed the counter and capture
			// wrapper once; replaying it raw keeps both exact.
			req.Body = &boundReadCloser{Reader: replay, closer: bodyCounter.rc}
			rec.HookErrors = append(rec.HookErrors,
				fmt.Sprintf("request body exceeds %d bytes: request hooks skipped", maxBody))
			rec.Truncated = true
		} else {
			view := hookRequestView(req, "https", body)
			hookStart := time.Now()
			rewritten, synthetic, hookErrs := runRequestHooks(hooks, view, maxBody)
			clock.addHooks(time.Since(hookStart))
			for _, hookErr := range hookErrs {
				log.Printf("[mitm] request hook: %s", hookErr)
			}
			rec.HookErrors = append(rec.HookErrors, hookErrs...)
			if synthetic != nil {
				p.writeSynthetic(w, rec, *synthetic)
				return
			}
			if err := applyHookRequest(req, rewritten, maxBody); err != nil {
				rec.Stage = stageRequestHooks
				p.fail(w, rec, bodyCapture, "apply request hook: "+err.Error(), nil)
				return
			}
			rec.ReqHeaders = maskHeaderValues(req.Header)
			// applyHookRequest installed the rewritten body; count and capture that one.
			bodyCounter = &countingReadCloser{rc: req.Body}
			bodyCapture = &cappedBuffer{limit: int(maxBody)}
			p.wrapBody(req, bodyCounter, bodyCapture)
		}
	}

	// The client leg is plaintext after interception; the origin leg is
	// re-encrypted towards the host of the (possibly rewritten) request.
	out := req.Clone(req.Context())
	out.RequestURI = ""
	out.URL.Scheme = "https"
	out.URL.Host = req.Host
	out.URL.Opaque = ""
	out.URL.Fragment = ""
	out.URL.RawFragment = ""
	out.Host = req.Host
	removeHopByHopHeaders(out.Header)
	// The stage clock follows the origin leg only: net/http reports its own
	// connection reuse, DNS, connect, TLS, write and first-byte events.
	out = out.WithContext(httptrace.WithClientTrace(out.Context(), clock.trace()))

	resp, err := p.transport.RoundTrip(out)
	if out.Body != nil {
		_ = out.Body.Close()
	}
	if err != nil {
		if ctxErr := req.Context().Err(); ctxErr != nil {
			rec.Error = "client went away: " + ctxErr.Error()
			rec.Stage = stageClient
		} else {
			rec.Stage = stageForOriginClass(p.originErrorClass(err))
			rec.Error = p.describeOriginError(err)
		}
		p.fail(w, rec, bodyCapture, "", req.Context().Err())
		return
	}
	defer resp.Body.Close()
	rec.Status = resp.StatusCode
	rec.OriginProtocol = resp.Proto
	rec.OriginTLS = tlsSessionFromState(resp.TLS)
	streaming := isStreamingResponse(resp)
	hooks.ApplyHeaderRewrites("response", targetURL, resp.Header)
	respTruncated := false
	if !streaming && hooks.HasBodyRewrites("response", targetURL) {
		body, replay, truncated, err := readBodyPrefix(resp.Body, maxBody)
		if err != nil {
			rec.Stage = stageResponse
			p.fail(w, rec, bodyCapture, "read response body: "+err.Error(), req.Context().Err())
			return
		}
		if truncated {
			// Over the capture budget: forward the original stream untouched
			// and keep only its prefix in the record. The copy below caps the
			// captured bytes exactly once, so the prefix stays decodable.
			resp.Body = io.NopCloser(replay)
			rec.Truncated = true
			respTruncated = true
			if hooks.HasResponse() {
				rec.HookErrors = append(rec.HookErrors,
					fmt.Sprintf("response body exceeds %d bytes: response hooks skipped", maxBody))
			}
		} else {
			updated, _ := hooks.ApplyBodyRewrites("response", targetURL, body)
			resp.Body = io.NopCloser(bytes.NewReader(updated))
			resp.ContentLength = int64(len(updated))
			resp.Header.Set("Content-Length", strconv.Itoa(len(updated)))
		}
	}
	if hooks.HasResponse() && !streaming && !respTruncated {
		body, replay, truncated, err := readBodyPrefix(resp.Body, maxBody)
		if err != nil {
			rec.Stage = stageResponse
			p.fail(w, rec, bodyCapture, "read response body: "+err.Error(), req.Context().Err())
			return
		}
		if truncated {
			resp.Body = io.NopCloser(replay)
			rec.HookErrors = append(rec.HookErrors,
				fmt.Sprintf("response body exceeds %d bytes: response hooks skipped", maxBody))
			rec.Truncated = true
		} else {
			view := script.Response{StatusCode: resp.StatusCode, Headers: flattenHeaders(resp.Header), Body: string(body)}
			hookStart := time.Now()
			rewritten, hookErrs := runResponseHooks(hooks, hookRequestView(req, "https", nil), view, maxBody)
			clock.addHooks(time.Since(hookStart))
			for _, hookErr := range hookErrs {
				log.Printf("[mitm] response hook: %s", hookErr)
			}
			rec.HookErrors = append(rec.HookErrors, hookErrs...)
			if err := applyHookResponse(resp, rewritten, maxBody); err != nil {
				rec.Stage = stageResponseHooks
				p.fail(w, rec, bodyCapture, "apply response hook: "+err.Error(), nil)
				return
			}
		}
		rec.Truncated = rec.Truncated || truncated
	}
	rec.RespHeaders = maskHeaderValues(resp.Header)
	removeHopByHopHeaders(resp.Header)
	header := w.Header()
	for key, values := range resp.Header {
		header[key] = values
	}
	w.WriteHeader(resp.StatusCode)
	flusher, canFlush := w.(http.Flusher)
	if streaming && canFlush {
		flusher.Flush()
	}
	respCapture := &cappedBuffer{limit: int(maxBody)}
	respBytes := &countingWriter{}
	if resp.Body != nil && resp.Body != http.NoBody {
		dst := io.MultiWriter(w, respCapture, respBytes)
		var copyErr error
		if streaming && canFlush {
			copyErr = copyFlushing(dst, resp.Body, flusher)
		} else {
			_, copyErr = io.Copy(dst, resp.Body)
		}
		if copyErr != nil {
			rec.Error = "write response: " + copyErr.Error()
			rec.Stage = stageClient
		}
	}
	rec.ReqBytes = int64(requestHeaderSize(out)) + bodyCounter.n
	rec.RespBytes = int64(responseHeaderSize(resp)) + respBytes.n
	rec.Truncated = rec.Truncated || bodyCapture.truncated || respCapture.truncated
	p.finish(rec, bodyCapture, respCapture)
}

func isStreamingResponse(resp *http.Response) bool {
	ct := strings.ToLower(strings.TrimSpace(resp.Header.Get("Content-Type")))
	return strings.HasPrefix(ct, "text/event-stream")
}

func copyFlushing(dst io.Writer, src io.Reader, flusher http.Flusher) error {
	buf := make([]byte, 32*1024)
	for {
		n, rerr := src.Read(buf)
		if n > 0 {
			if _, werr := dst.Write(buf[:n]); werr != nil {
				return werr
			}
			flusher.Flush()
		}
		if rerr != nil {
			if rerr == io.EOF {
				return nil
			}
			return rerr
		}
	}
}

func isWebSocketUpgrade(req *http.Request) bool {
	if !strings.EqualFold(strings.TrimSpace(req.Header.Get("Upgrade")), "websocket") {
		return false
	}
	for _, token := range strings.Split(req.Header.Get("Connection"), ",") {
		if strings.EqualFold(strings.TrimSpace(token), "upgrade") {
			return true
		}
	}
	return false
}

// serveWebSocket tunnels a decrypted HTTP/1.1 WebSocket upgrade (wss://)
// directly to the origin over verified TLS and records the handshake + byte totals.
func (p *Proxy) serveWebSocket(w http.ResponseWriter, req *http.Request, rec sessionRecord) {
	hijacker, ok := w.(http.Hijacker)
	if !ok {
		rec.Stage = stageClient
		p.fail(w, rec, nil, "websocket upgrade unsupported on this protocol", nil)
		return
	}
	targetAddr := ensurePort(req.Host, "443")
	serverName := req.Host
	if h, _, err := net.SplitHostPort(targetAddr); err == nil {
		serverName = h
	}
	rawConn, err := (&net.Dialer{Timeout: upstreamDialTimeout, KeepAlive: 30 * time.Second}).DialContext(req.Context(), "tcp", targetAddr)
	if err != nil {
		rec.Stage = stageDial
		p.fail(w, rec, nil, "dial: "+err.Error(), req.Context().Err())
		return
	}
	originConn := tls.Client(rawConn, &tls.Config{
		ServerName: serverName,
		RootCAs:    p.roots,
		MinVersion: tls.VersionTLS12,
		NextProtos: []string{"http/1.1"},
	})
	if err := originConn.HandshakeContext(req.Context()); err != nil {
		_ = rawConn.Close()
		rec.Stage = stageTLS
		p.fail(w, rec, nil, "tls handshake: "+err.Error(), req.Context().Err())
		return
	}
	originState := originConn.ConnectionState()
	rec.OriginTLS = tlsSessionFromState(&originState)
	defer originConn.Close()

	outReq := req.Clone(req.Context())
	outReq.RequestURI = ""
	outReq.URL.Scheme = ""
	outReq.URL.Host = ""
	if err := outReq.Write(originConn); err != nil {
		rec.Stage = stageOrigin
		p.fail(w, rec, nil, "write websocket upgrade: "+err.Error(), req.Context().Err())
		return
	}
	originReader := bufio.NewReader(originConn)
	resp, err := http.ReadResponse(originReader, outReq)
	if err != nil {
		rec.Stage = stageOrigin
		p.fail(w, rec, nil, "read websocket upgrade: "+err.Error(), req.Context().Err())
		return
	}
	rec.Status = resp.StatusCode
	rec.OriginProtocol = resp.Proto
	rec.RespHeaders = maskHeaderValues(resp.Header)

	clientConn, clientRW, err := hijacker.Hijack()
	if err != nil {
		_ = resp.Body.Close()
		rec.Stage = stageClient
		rec.Error = "hijack websocket client: " + err.Error()
		p.finish(rec, nil, nil)
		return
	}
	defer func() {
		_ = clientConn.Close()
		p.releaseServed(clientConn)
	}()

	if err := resp.Write(clientConn); err != nil {
		rec.Stage = stageClient
		rec.Error = "write websocket response: " + err.Error()
		p.finish(rec, nil, nil)
		return
	}
	if resp.StatusCode != http.StatusSwitchingProtocols {
		p.finish(rec, nil, nil)
		return
	}
	var upBytes, downBytes int64
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		n, _ := io.Copy(originConn, clientRW)
		upBytes = n
		_ = originConn.CloseWrite()
	}()
	go func() {
		defer wg.Done()
		n, _ := io.Copy(clientConn, originReader)
		downBytes = n
	}()
	wg.Wait()
	rec.ReqBytes = upBytes
	rec.RespBytes = downBytes
	p.finish(rec, nil, nil)
}

// readBodyPrefix reads up to limit bytes from body without closing it and
// returns a reader that replays every consumed byte followed by the unread
// remainder. Unlike readBodyLimited it never drops the byte that revealed
// truncation, so the caller can forward the original stream untouched while
// the capture keeps only the prefix.
func readBodyPrefix(body io.ReadCloser, limit int64) (prefix []byte, replay io.Reader, truncated bool, err error) {
	if body == nil || body == http.NoBody {
		return nil, body, false, nil
	}
	data, err := io.ReadAll(io.LimitReader(body, limit+1))
	if err != nil {
		return nil, nil, false, err
	}
	if int64(len(data)) > limit {
		return data[:limit], io.MultiReader(bytes.NewReader(data), body), true, nil
	}
	return data, bytes.NewReader(data), false, nil
}

// wrapBody routes a request body through the byte counter and the capture buffer.
func (p *Proxy) wrapBody(req *http.Request, counter *countingReadCloser, capture *cappedBuffer) {
	if req.Body == nil || req.Body == http.NoBody {
		counter.rc = http.NoBody
		return
	}
	counter.rc = req.Body
	req.Body = &boundReadCloser{Reader: io.TeeReader(counter, capture), closer: req.Body}
}

// finish stores bodies (bounded) and appends the record.
func (p *Proxy) finish(rec sessionRecord, reqBody, respBody *cappedBuffer) {
	p.stampDuration(&rec)
	if p.cfg.CaptureDir != "" {
		if reqBody != nil && len(reqBody.buf) > 0 {
			rec.ReqBodyFile = p.rec.saveBody(rec.ID, "req", reqBody.buf)
		}
		if respBody != nil && len(respBody.buf) > 0 {
			rec.RespBodyFile = p.rec.saveBody(rec.ID, "resp", respBody.buf)
		}
	}
	p.rec.add(rec)
	if p.cfg.BodyKeep > 0 && (rec.ReqBodyFile != "" || rec.RespBodyFile != "") {
		p.rec.cleanBodies(p.cfg.BodyKeep)
	}
}

// stampDuration freezes the exchange total and renders the stage clock into the
// record. Every path that appends a record goes through it, so a record either
// carries a complete breakdown or none at all.
func (p *Proxy) stampDuration(rec *sessionRecord) {
	rec.DurationMs = time.Now().UnixMilli() - rec.StartedAt
	if rec.clock != nil {
		if rec.OriginTLS == nil {
			rec.OriginTLS = rec.clock.originTLS
		}
		rec.Timing = rec.clock.snapshot(time.Duration(rec.DurationMs) * time.Millisecond)
		rec.clock = nil
	}
}

// respondSynthetic writes a $done({response}), block or map-local result on
// the plaintext http:// leg, which is still forwarded on the raw connection.
func (p *Proxy) respondSynthetic(client net.Conn, rec sessionRecord, resp script.Response) {
	status := resp.StatusCode
	if status == 0 {
		status = http.StatusOK
	}
	body := []byte(resp.Body)
	header := headerFromMap(resp.Headers)
	header.Set("Content-Length", strconv.Itoa(len(body)))
	header.Set("Connection", "close")
	var buf bytes.Buffer
	fmt.Fprintf(&buf, "HTTP/1.1 %d %s\r\n", status, http.StatusText(status))
	for key, values := range header {
		for _, value := range values {
			fmt.Fprintf(&buf, "%s: %s\r\n", key, value)
		}
	}
	buf.WriteString("\r\n")
	buf.Write(body)
	_, _ = client.Write(buf.Bytes())
	rec.Status = status
	rec.RespBytes = int64(len(body))
	rec.RespHeaders = maskHeaderValues(header)
	p.stampDuration(&rec)
	p.rec.add(rec)
}

// fail records rec with message appended to any error already set and answers
// the client with a 502, unless the client is already gone.
func (p *Proxy) fail(w http.ResponseWriter, rec sessionRecord, bodyCapture *cappedBuffer, message string, clientErr error) {
	if message != "" {
		rec.Error = message
	}
	p.finish(rec, bodyCapture, nil)
	if clientErr != nil {
		return
	}
	writeProxyErrorResponse(w, http.StatusBadGateway, rec.Error)
}

// writeSynthetic answers a $done({response}), block or map-local result without
// touching the origin.
func (p *Proxy) writeSynthetic(w http.ResponseWriter, rec sessionRecord, resp script.Response) {
	status := resp.StatusCode
	if status == 0 {
		status = http.StatusOK
	}
	body := []byte(resp.Body)
	header := headerFromMap(resp.Headers)
	header.Set("Content-Length", strconv.Itoa(len(body)))
	rec.Status = status
	rec.RespBytes = int64(len(body))
	rec.RespHeaders = maskHeaderValues(header)
	p.stampDuration(&rec)
	out := w.Header()
	for key, values := range header {
		out[key] = values
	}
	w.WriteHeader(status)
	_, _ = w.Write(body)
	p.rec.add(rec)
}

var hopByHopHeaders = []string{
	"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade",
}

// removeHopByHopHeaders drops the headers that belong to one connection leg
// only, including those named in its Connection header.
func removeHopByHopHeaders(h http.Header) {
	for _, f := range h["Connection"] {
		for _, sf := range strings.Split(f, ",") {
			if sf = strings.TrimSpace(sf); sf != "" {
				h.Del(sf)
			}
		}
	}
	for _, f := range hopByHopHeaders {
		h.Del(f)
	}
}

// requestHeaderSize is the size of the request head in HTTP/1.1 wire form.
// Byte counters report header plus body; for an HTTP/2 origin leg the head is
// an equivalent, not a measurement of the frames.
func requestHeaderSize(r *http.Request) int {
	clone := r.Clone(context.Background())
	clone.URL.Scheme = ""
	clone.URL.Host = ""
	clone.Host = ""
	clone.Body = nil
	clone.ContentLength = 0
	var buf bytes.Buffer
	_ = clone.Write(&buf)
	return buf.Len() - len("Content-Length: 0\r\n")
}

// responseHeaderSize is the size of the response head in HTTP/1.1 wire form.
func responseHeaderSize(resp *http.Response) int {
	clone := *resp
	clone.Body = nil
	clone.ContentLength = 0
	var buf bytes.Buffer
	_ = clone.Write(&buf)
	return buf.Len() - len("Content-Length: 0\r\n")
}

func writeProxyErrorResponse(w http.ResponseWriter, status int, message string) {
	body := []byte(message)
	header := w.Header()
	header.Set("Content-Type", "text/plain; charset=utf-8")
	header.Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	_, _ = w.Write(body)
}

// countingReadCloser counts the bytes read through it.
type countingReadCloser struct {
	rc io.ReadCloser
	n  int64
}

func (c *countingReadCloser) Read(p []byte) (int, error) {
	if c.rc == nil || c.rc == http.NoBody {
		return 0, io.EOF
	}
	n, err := c.rc.Read(p)
	c.n += int64(n)
	return n, err
}

// boundReadCloser pairs a reader with the closer of the body it replaced.
type boundReadCloser struct {
	io.Reader
	closer io.Closer
}

func (b *boundReadCloser) Close() error {
	if b.closer == nil {
		return nil
	}
	return b.closer.Close()
}
