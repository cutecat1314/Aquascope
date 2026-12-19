package main

import (
	"fmt"
	"log"
	"os"
	"strings"
	"time"
)

// Allow-list file (Config.AllowHostsFile).
//
// The proxy runs in whichever process started it (the VPN extension while a
// tunnel is up), and the page that edits the allow list lives in another
// process with its own library instance, so a call into the proxy is not an
// option. The allow list therefore also has a file form: the page writes the
// file (temp file, then rename) and the proxy picks the new list up within
// allowFilePollInterval. The window in which the kernel already routes a newly
// listed host here while the file has not been read yet is a blind tunnel
// (traffic flows, undecrypted); a removed host that is still listed here simply
// receives no traffic, because the kernel stopped routing it.
//
// Unlike an empty Config.AllowHosts ("every host"), an empty file means "no
// host": the list is then the only gate the kernel does not already enforce.
//
// Content that cannot be parsed leaves the previous list in place.

// allowFilePollInterval is how often the allow-list file is re-read.
const allowFilePollInterval = 500 * time.Millisecond

// allowMatcher answers whether a host is intercepted.
type allowMatcher struct {
	patterns []string
	// every is true for an empty Config.AllowHosts, which intercepts all hosts.
	every bool
}

func newAllowMatcher(patterns []string, every bool) *allowMatcher {
	cleaned := make([]string, 0, len(patterns))
	for _, pattern := range patterns {
		pattern = strings.ToLower(strings.TrimSpace(pattern))
		if pattern != "" {
			cleaned = append(cleaned, pattern)
		}
	}
	return &allowMatcher{patterns: cleaned, every: every}
}

func (m *allowMatcher) match(host string) bool {
	if m.every {
		return true
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	for _, pattern := range m.patterns {
		if pattern == "*" || pattern == host {
			return true
		}
		if strings.HasPrefix(pattern, "*.") && strings.HasSuffix(host, pattern[1:]) {
			return true
		}
	}
	return false
}

// parseAllowFileText splits an allow-list file into host patterns; the
// separators are the ones the app's own parser accepts.
func parseAllowFileText(text string) []string {
	var patterns []string
	for _, field := range strings.FieldsFunc(text, func(r rune) bool {
		return r == ' ' || r == '\t' || r == '\r' || r == '\n' || r == ',' || r == ';'
	}) {
		pattern := strings.ToLower(strings.TrimSpace(field))
		if pattern == "" {
			continue
		}
		known := false
		for _, existing := range patterns {
			if existing == pattern {
				known = true
				break
			}
		}
		if !known {
			patterns = append(patterns, pattern)
		}
	}
	return patterns
}

// loadAllowFile reads and parses the allow-list file.
func loadAllowFile(path string) (*allowMatcher, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("allow hosts file: %w", err)
	}
	return newAllowMatcher(parseAllowFileText(string(data)), false), nil
}

// watchAllowFile keeps the allow list in step with its file until Stop.
func (p *Proxy) watchAllowFile() {
	defer p.wg.Done()
	ticker := time.NewTicker(allowFilePollInterval)
	defer ticker.Stop()
	lastErr := ""
	for {
		select {
		case <-p.done:
			return
		case <-ticker.C:
		}
		next, err := loadAllowFile(p.cfg.AllowHostsFile)
		if err != nil {
			// One line per distinct error: a file that stays unreadable must
			// not flood the log twice a second.
			if err.Error() != lastErr {
				log.Printf("[mitm] allow hosts file: %v (previous list kept)", err)
				lastErr = err.Error()
			}
			continue
		}
		lastErr = ""
		current := p.hosts.Load()
		if current == nil || !samePatterns(current.patterns, next.patterns) {
			p.hosts.Store(next)
			log.Printf("[mitm] allow list updated from file: %d host pattern(s)", len(next.patterns))
		}
	}
}

func samePatterns(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// interceptHost reports whether the host of a CONNECT is decrypted.
func (p *Proxy) interceptHost(host string) bool {
	if matcher := p.hosts.Load(); matcher != nil {
		return matcher.match(host)
	}
	// A Proxy that did not go through Start (unit tests) answers from its config.
	return newAllowMatcher(p.cfg.AllowHosts, len(p.cfg.AllowHosts) == 0).match(host)
}
