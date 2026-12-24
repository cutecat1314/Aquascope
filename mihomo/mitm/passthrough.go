package main

import (
	"errors"
	"net"
	"strings"
	"sync"
	"time"
)

const (
	// maxHandshakeReplayBytes bounds ClientHello bytes buffered for same-connection
	// fail-open replay so a misbehaving peer cannot grow memory unboundedly.
	maxHandshakeReplayBytes = 128 * 1024
	// maxPassthroughHosts bounds the remembered certificate-rejection table.
	maxPassthroughHosts = 128
	// passthroughReasonAfterRejection mirrors Aquascope's fail-open reason when
	// a client rejects the forged leaf certificate or enforces SSL pinning.
	passthroughReasonAfterRejection = "tls_passthrough_after_certificate_rejection"
	// passthroughReasonClientHelloFallback is recorded when a handshake failed
	// before any server handshake bytes reached the client and the recorded
	// ClientHello was replayed raw to the origin.
	passthroughReasonClientHelloFallback = "tls_passthrough_client_hello_fallback"
)

// tlsPassthroughTTL is how long a host is bypassed after rejecting our forged
// certificate. Variable so tests can shorten it.
var tlsPassthroughTTL = 10 * time.Minute

// errPassthroughRequested aborts tls.Server inside GetConfigForClient before
// any ServerHello is written, allowing the recorded ClientHello to be replayed
// directly to the real origin on the same TCP connection.
var errPassthroughRequested = errors.New("tls passthrough requested")

// tlsFallbackSummary is surfaced in StatusJSON so callers can see how many
// hosts degraded to raw TLS passthrough instead of being decrypted.
type tlsFallbackSummary struct {
	Count       int64  `json:"count"`
	ActiveHosts int    `json:"activeHosts"`
	LastHost    string `json:"lastHost,omitempty"`
	LastReason  string `json:"lastReason,omitempty"`
	LastAt      int64  `json:"lastAt,omitempty"`
}

// tlsPassthroughTable remembers hosts that rejected our forged certificate so
// subsequent connections within tlsPassthroughTTL fail open to raw TLS tunnels
// instead of repeatedly breaking pinned apps under global capture-all.
type tlsPassthroughTable struct {
	mu      sync.Mutex
	entries map[string]time.Time
	count   int64
	last    tlsFallbackSummary
}

func newTLSPassthroughTable() *tlsPassthroughTable {
	return &tlsPassthroughTable{entries: map[string]time.Time{}}
}

func (t *tlsPassthroughTable) active(host string, now time.Time) bool {
	if t == nil {
		return false
	}
	key := normalizeLeafHost(host)
	if key == "" {
		return false
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	until, ok := t.entries[key]
	if !ok {
		return false
	}
	if now.After(until) {
		delete(t.entries, key)
		return false
	}
	return true
}

func (t *tlsPassthroughTable) remember(host, reason string, now time.Time) {
	if t == nil {
		return
	}
	key := normalizeLeafHost(host)
	t.mu.Lock()
	defer t.mu.Unlock()
	t.count++
	t.last.Count = t.count
	t.last.LastHost = key
	t.last.LastReason = reason
	t.last.LastAt = now.UnixMilli()
	if key == "" {
		return
	}
	if len(t.entries) >= maxPassthroughHosts {
		for k, until := range t.entries {
			if now.After(until) {
				delete(t.entries, k)
			}
		}
		if len(t.entries) >= maxPassthroughHosts {
			// Evict the entry expiring soonest so newly pinned hosts still fit.
			var oldestKey string
			var oldestUntil time.Time
			for k, until := range t.entries {
				if oldestKey == "" || until.Before(oldestUntil) {
					oldestKey = k
					oldestUntil = until
				}
			}
			if oldestKey != "" {
				delete(t.entries, oldestKey)
			}
		}
	}
	t.entries[key] = now.Add(tlsPassthroughTTL)
}

func (t *tlsPassthroughTable) recordFallback(host, reason string, now time.Time) {
	if t == nil {
		return
	}
	key := normalizeLeafHost(host)
	t.mu.Lock()
	defer t.mu.Unlock()
	t.count++
	t.last.Count = t.count
	t.last.LastHost = key
	t.last.LastReason = reason
	t.last.LastAt = now.UnixMilli()
}

func (t *tlsPassthroughTable) summary(now time.Time) tlsFallbackSummary {
	if t == nil {
		return tlsFallbackSummary{}
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	active := 0
	for k, until := range t.entries {
		if now.After(until) {
			delete(t.entries, k)
		} else {
			active++
		}
	}
	out := t.last
	out.ActiveHosts = active
	return out
}

// handshakeProbeConn wraps the client socket during tls.Server.Handshake():
//   - Records client bytes read (capped at maxHandshakeReplayBytes) so a
//     pre-ServerHello failure can replay the exact ClientHello to the origin.
//   - Suppresses TLS alert records (type 0x15) while no server handshake bytes
//     have reached the client, keeping the peer waiting for a real ServerHello.
//   - Tracks whether any server handshake record (type 0x16) was written; once
//     written, the peer holds forged-handshake state and cannot be replayed.
type handshakeProbeConn struct {
	net.Conn
	capturing            bool
	suppressAlerts       bool
	wroteServerHandshake bool
	overflowed           bool
	recorded             []byte
}

func newHandshakeProbeConn(conn net.Conn) *handshakeProbeConn {
	return &handshakeProbeConn{
		Conn:           conn,
		capturing:      true,
		suppressAlerts: true,
	}
}

func (c *handshakeProbeConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 && c.capturing {
		if len(c.recorded)+n > maxHandshakeReplayBytes {
			c.overflowed = true
			room := maxHandshakeReplayBytes - len(c.recorded)
			if room > 0 {
				c.recorded = append(c.recorded, p[:room]...)
			}
		} else {
			c.recorded = append(c.recorded, p[:n]...)
		}
	}
	return n, err
}

func (c *handshakeProbeConn) Write(p []byte) (int, error) {
	if len(p) > 0 {
		recordType := p[0]
		if c.suppressAlerts && !c.wroteServerHandshake && recordType == 0x15 {
			// Drop our pre-ServerHello TLS alert so the client keeps waiting
			// for the real origin's ServerHello on the fail-open replay leg.
			return len(p), nil
		}
		if recordType == 0x16 {
			c.wroteServerHandshake = true
		}
	}
	return c.Conn.Write(p)
}

// finishProbe disables capture and alert suppression once Handshake() returns.
func (c *handshakeProbeConn) finishProbe() {
	c.capturing = false
	c.suppressAlerts = false
}

// isHandshakeTimeoutOrEOF identifies a client that stalled or hung up before
// completing its ClientHello; replaying a truncated flight to the origin would
// be pointless.
func isHandshakeTimeoutOrEOF(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, net.ErrClosed) {
		return true
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return true
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "unexpected eof") || msg == "eof"
}

// passthroughKeyFor picks the safest key to remember after a certificate
// rejection: prefer SNI when present so one pinned domain behind a shared CDN
// IP does not bypass unrelated domains on that same IP.
func passthroughKeyFor(targetHost string, hello *clientHelloSnapshot) string {
	if hello != nil {
		if sni := normalizeLeafHost(hello.ServerName); sni != "" {
			return sni
		}
	}
	return normalizeLeafHost(targetHost)
}
