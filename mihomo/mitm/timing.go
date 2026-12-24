package main

// Stage breakdown of one exchange.
//
// A record already says how long an exchange took as a whole. That single number
// cannot tell a slow origin from a slow upload, a slow TLS handshake or a slow
// response body, and the capture page is read exactly to answer that question.
// This file turns net/http's httptrace events into the per-stage timings stored
// on the record (sessionTiming in capture.go).
//
// Only the origin leg is measured. The decrypted client leg is a plaintext
// loopback hop whose timing belongs to the client, not to the proxy, and mixing
// it in would make "wait" read as origin latency when it is client latency.

import (
	"crypto/tls"
	"net/http/httptrace"
	"time"
)

// stageClock collects the timestamps of one exchange. Every stage is optional:
// a reused connection fires no DNS, connect or TLS event, and a plain http://
// origin has no TLS stage at all, so a stage that did not happen stays zero
// instead of being reported as 0 ms.
type stageClock struct {
	start       time.Time
	dnsDone     time.Time
	connectDone time.Time
	tlsDone     time.Time
	wroteReq    time.Time
	firstByte   time.Time
	reused      bool
	hooks       time.Duration
	originTLS   *tlsSessionSnapshot
}

func newStageClock(start time.Time) *stageClock {
	return &stageClock{start: start}
}

// trace is the client trace of the origin request. It is attached to the
// outgoing request only; the client leg is served by net/http itself.
func (c *stageClock) trace() *httptrace.ClientTrace {
	return &httptrace.ClientTrace{
		DNSDone: func(httptrace.DNSDoneInfo) { c.dnsDone = time.Now() },
		ConnectDone: func(network, addr string, err error) {
			// A failed connect still ends the stage: the failure is recorded
			// separately and the time spent reaching it is real.
			c.connectDone = time.Now()
		},
		TLSHandshakeDone: func(state tls.ConnectionState, err error) {
			c.tlsDone = time.Now()
			if err == nil {
				// RoundTrip can still fail while reading the response. Preserve the
				// successful handshake so that failure record remains diagnosable.
				c.originTLS = tlsSessionFromState(&state)
			}
		},
		WroteRequest:         func(httptrace.WroteRequestInfo) { c.wroteReq = time.Now() },
		GotFirstResponseByte: func() { c.firstByte = time.Now() },
		GotConn:              func(info httptrace.GotConnInfo) { c.reused = info.Reused },
	}
}

// markConnect records a TCP handshake the caller performed itself (the tunnel
// and plain http:// legs dial without net/http, so no trace fires there).
func (c *stageClock) markConnect(at time.Time) { c.connectDone = at }

// markWrote records the request being fully written on a leg the caller
// forwards by hand.
func (c *stageClock) markWrote(at time.Time) { c.wroteReq = at }

// markFirstByte records the response head arriving on a leg the caller reads
// with http.ReadResponse.
func (c *stageClock) markFirstByte(at time.Time) { c.firstByte = at }

// addHooks accumulates script time of both phases.
func (c *stageClock) addHooks(d time.Duration) {
	if d > 0 {
		c.hooks += d
	}
}

// elapsed returns at-now when the timestamp is set, zero otherwise.
func elapsed(from, to time.Time) int64 {
	if from.IsZero() || to.IsZero() || to.Before(from) {
		return 0
	}
	return to.Sub(from).Milliseconds()
}

// snapshot renders the clock, given the exchange total. Stages never exceed the
// total and never go negative: a clock that ends slightly after the recorded
// total (the total is taken in finish) is clamped to the total.
func (c *stageClock) snapshot(total time.Duration) *sessionTiming {
	timing := &sessionTiming{
		DNSMs:     elapsed(c.start, c.dnsDone),
		ConnectMs: elapsed(c.start, c.connectDone),
		TLSMs:     elapsed(c.start, c.tlsDone),
		HooksMs:   c.hooks.Milliseconds(),
		Reused:    c.reused,
		TotalMs:   total.Milliseconds(),
	}
	// The request leaves once the connection is usable: after the TLS
	// handshake when there is one, else after the TCP handshake, else
	// immediately (a reused connection).
	ready := c.start
	if !c.connectDone.IsZero() {
		ready = c.connectDone
	}
	if !c.tlsDone.IsZero() {
		ready = c.tlsDone
	}
	timing.UploadMs = elapsed(ready, c.wroteReq)
	timing.WaitMs = elapsed(c.wroteReq, c.firstByte)
	timing.DownloadMs = elapsed(c.firstByte, c.start.Add(total))
	if timing.DNSMs > timing.TotalMs {
		timing.DNSMs = timing.TotalMs
	}
	return timing
}

// stageForOriginClass maps describeOriginError's class to the failure stage of
// the record, so the UI names the leg that broke without parsing the message.
func stageForOriginClass(class string) string {
	switch class {
	case "dial":
		return stageDial
	case "tls handshake":
		return stageTLS
	case "timeout":
		return stageTimeout
	case "rejected":
		return stageRejected
	}
	return stageOrigin
}
