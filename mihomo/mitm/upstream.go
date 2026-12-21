package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/pem"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

// Upstream chain for the origin leg of decrypted traffic (Config.Upstream).
//
// The upstream is one fixed endpoint chosen in the app's configuration and a
// request never selects it, so the proxy cannot be made to relay through an
// arbitrary third party. Blind tunnels and plain http:// requests keep dialing
// directly. Whatever fails on the way answers 502 with the error recorded:
// there is no fallback to a direct connection, because that would send traffic
// out along a path the user did not choose.
//
// Two loops are guarded at Start: an upstream that is this proxy's own
// listener, and origin trust paths that hold this proxy's own CA (the origin
// leg then accepts certificates signed here, so a dial an upstream routes back
// to this proxy would be followed without end). A routed-back dial is also cut
// by certificate verification alone, which the tests pin.

// parseUpstream validates the configured upstream. Empty means "dial directly".
func parseUpstream(raw string) (*url.URL, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, nil
	}
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("upstream: %w", err)
	}
	switch u.Scheme {
	case "http", "https", "socks5", "socks5h":
	default:
		return nil, fmt.Errorf("upstream: scheme %q is not http, https or socks5", u.Scheme)
	}
	if u.Host == "" || u.Port() == "" {
		return nil, errors.New("upstream: must be scheme://host:port with an explicit port")
	}
	if (u.Path != "" && u.Path != "/") || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("upstream: must be scheme://host:port without a path, query or fragment")
	}
	return u, nil
}

// upstreamIsOwnListener reports whether the upstream is the proxy's own
// listener (`localhost`, `127.0.0.1` and `::1` all being this host): every
// origin dial would come straight back into this proxy.
func upstreamIsOwnListener(upstream *url.URL, listen net.Addr) bool {
	if upstream == nil || listen == nil {
		return false
	}
	_, ownPort, err := net.SplitHostPort(listen.String())
	if err != nil || upstream.Port() != ownPort {
		return false
	}
	ownIP := net.ParseIP(listen.(*net.TCPAddr).IP.String())
	return ownIP != nil && ownIP.IsLoopback() && isLoopbackHost(upstream.Hostname())
}

// upstreamLabel names the upstream without its credentials, for status output
// and error text.
func upstreamLabel(u *url.URL) string {
	if u == nil {
		return ""
	}
	return u.Scheme + "://" + u.Host
}

func isLoopbackHost(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// upstreamTrustsOwnCA reports whether any explicit upstream trust path (file
// or directory of PEM/DER certificates) holds the certificate ownDER.
func upstreamTrustsOwnCA(paths []string, ownDER []byte) (bool, error) {
	for _, raw := range paths {
		path := strings.TrimSpace(raw)
		if path == "" {
			continue
		}
		info, err := os.Stat(path)
		if err != nil {
			// loadUpstreamRoots reports a missing path with the same wording.
			return false, fmt.Errorf("upstream trust path %q: %w", path, err)
		}
		var files []string
		if info.IsDir() {
			entries, err := os.ReadDir(path)
			if err != nil {
				return false, fmt.Errorf("upstream trust directory %q: %w", path, err)
			}
			for _, entry := range entries {
				if !entry.IsDir() {
					files = append(files, filepath.Join(path, entry.Name()))
				}
			}
		} else {
			files = append(files, path)
		}
		for _, file := range files {
			data, err := os.ReadFile(file)
			if err != nil {
				continue
			}
			if holdsCertificate(data, ownDER) {
				return true, nil
			}
		}
	}
	return false, nil
}

// holdsCertificate reports whether data (PEM bundle or DER) contains ownDER.
func holdsCertificate(data, ownDER []byte) bool {
	if bytes.Equal(bytes.TrimSpace(data), ownDER) {
		return true
	}
	rest := data
	for {
		var block *pem.Block
		block, rest = pem.Decode(rest)
		if block == nil {
			return false
		}
		if block.Type == "CERTIFICATE" && bytes.Equal(block.Bytes, ownDER) {
			return true
		}
	}
}

// describeOriginError keeps the error classes the records and the 502 body
// have always used ("dial:", "tls handshake:"), whichever layer net/http
// reported them from, and names the configured chain when one is in use.
func (p *Proxy) describeOriginError(err error) string {
	class := p.originErrorClass(err)
	text := err.Error()
	if p.upstream != nil {
		// The origin leg travels through the configured upstream: say so, so
		// that a failing chain is never read as a failing origin.
		return "proxy chain " + class + ": " + text
	}
	return class + ": " + text
}

// originErrorClass names the failing leg of the origin exchange. It is the one
// place that classifies these errors: describeOriginError renders the class into
// the message, and the record's Stage says the same thing machine-readably.
func (p *Proxy) originErrorClass(err error) string {
	var verifyErr *tls.CertificateVerificationError
	var opErr *net.OpError
	text := err.Error()
	switch {
	case errors.As(err, &verifyErr):
		return "tls handshake"
	case errors.As(err, &opErr) && (opErr.Op == "dial" || opErr.Op == "proxyconnect"):
		return "dial"
	case strings.Contains(text, "proxyconnect"), strings.HasPrefix(text, "socks connect"):
		// net/http reports a SOCKS5 upstream that cannot be reached without
		// wrapping the error.
		return "dial"
	case p.upstream != nil && httpStatusPhrase(text) != "":
		// net/http reports an upstream that answered the CONNECT with an error
		// status as that status's reason phrase and nothing else.
		return "rejected"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	}
	return "upstream"
}

// httpStatusPhrase returns text when it is the reason phrase of an HTTP status
// net/http may answer a proxy CONNECT with.
func httpStatusPhrase(text string) string {
	for code := http.StatusBadRequest; code <= http.StatusNetworkAuthenticationRequired; code++ {
		if phrase := http.StatusText(code); phrase != "" && phrase == text {
			return text
		}
	}
	return ""
}
