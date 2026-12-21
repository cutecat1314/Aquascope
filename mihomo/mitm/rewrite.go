package main

import (
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

// URL Rewrite rules come from enabled Surge modules ([URL Rewrite] section):
//
//	^https?://old\.example/path/ https://new.example/path/ [302]
//
// A rule without a status silently rewrites the request URL (the proxy keeps
// talking to the new host). A rule with a 3xx status answers the client with a
// redirect instead of contacting the origin, matching Surge's behaviour.
const (
	maxRewriteRules = 64
	maxRewriteLen   = 2048
	maxBlockRules   = 128
	maxMapRules     = 64
	maxMapBody      = 256 * 1024
)

type rewriteRule struct {
	pattern     *regexp.Regexp
	replacement string
	status      int
}

// parseRewriteLine turns one [URL Rewrite] line into a rule.
func parseRewriteLine(line string) (*rewriteRule, error) {
	text := strings.TrimSpace(line)
	if text == "" {
		return nil, fmt.Errorf("empty rewrite line")
	}
	if len(text) > maxRewriteLen {
		return nil, fmt.Errorf("rewrite line too long: %d bytes", len(text))
	}
	fields := strings.Fields(text)
	if len(fields) < 2 {
		return nil, fmt.Errorf("rewrite needs pattern and replacement: %q", text)
	}
	status := 0
	if len(fields) >= 3 {
		if parsed, err := strconv.Atoi(fields[2]); err == nil {
			if parsed < 300 || parsed > 399 {
				return nil, fmt.Errorf("rewrite status must be 300-399, got %d", parsed)
			}
			status = parsed
		}
	}
	pattern, err := regexp.Compile(fields[0])
	if err != nil {
		return nil, fmt.Errorf("rewrite pattern %q: %w", fields[0], err)
	}
	return &rewriteRule{pattern: pattern, replacement: fields[1], status: status}, nil
}

// RewriteRequest returns the rewritten URL and redirect status for one request.
// matched is false when no rule applies; status 0 means "forward to new URL".
func (s *scriptSet) RewriteRequest(target string) (string, int, bool) {
	if s == nil {
		return target, 0, false
	}
	for _, rule := range s.rewrites {
		if !rule.pattern.MatchString(target) {
			continue
		}
		if _, isReject := rejectShortcutResponse(rule.replacement); isReject {
			return rule.replacement, 0, true
		}
		rewritten := rule.pattern.ReplaceAllString(target, rule.replacement)
		return rewritten, rule.status, true
	}
	return target, 0, false
}

// loadRewrites compiles the manifest's rewrite list; a malformed rule fails the
// whole snapshot so the app can show one clear error instead of half-applying.
func loadRewrites(lines []string) ([]*rewriteRule, error) {
	if len(lines) > maxRewriteRules {
		return nil, fmt.Errorf("too many rewrite rules: %d (max %d)", len(lines), maxRewriteRules)
	}
	out := make([]*rewriteRule, 0, len(lines))
	for _, line := range lines {
		rule, err := parseRewriteLine(line)
		if err != nil {
			return nil, err
		}
		out = append(out, rule)
	}
	return out, nil
}

// ---------------------------------------------------------------------------
// URL-level block and Map Local rules, migrated from the legacy rule documents.
//
// Both are regex matched against the absolute URL after TLS interception. They
// only apply to hosts in the MITM allow-list; a tunnelled CONNECT never reaches
// this code, which matches the legacy engine's "decrypted traffic only" scope.
// ---------------------------------------------------------------------------

type blockRule struct {
	pattern *regexp.Regexp
}

// mapRule answers a request locally instead of contacting the origin.
type mapRule struct {
	pattern *regexp.Regexp
	status  int
	headers map[string]string
	body    string
}

func compileURLPattern(text string) (*regexp.Regexp, error) {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return nil, fmt.Errorf("empty URL pattern")
	}
	if len(trimmed) > maxRewriteLen {
		return nil, fmt.Errorf("URL pattern too long: %d bytes", len(trimmed))
	}
	pattern, err := regexp.Compile(trimmed)
	if err != nil {
		return nil, fmt.Errorf("URL pattern %q: %w", trimmed, err)
	}
	return pattern, nil
}

func loadBlocks(patterns []string) ([]*blockRule, error) {
	if len(patterns) > maxBlockRules {
		return nil, fmt.Errorf("too many block rules: %d (max %d)", len(patterns), maxBlockRules)
	}
	out := make([]*blockRule, 0, len(patterns))
	for _, text := range patterns {
		pattern, err := compileURLPattern(text)
		if err != nil {
			return nil, err
		}
		out = append(out, &blockRule{pattern: pattern})
	}
	return out, nil
}

// loadMaps compiles the manifest's map entries. Header lines use "Name: value".
func loadMaps(entries []manifestMap) ([]*mapRule, error) {
	if len(entries) > maxMapRules {
		return nil, fmt.Errorf("too many map rules: %d (max %d)", len(entries), maxMapRules)
	}
	out := make([]*mapRule, 0, len(entries))
	for _, entry := range entries {
		pattern, err := compileURLPattern(entry.Pattern)
		if err != nil {
			return nil, err
		}
		if len(entry.Body) > maxMapBody {
			return nil, fmt.Errorf("map body too large: %d bytes (max %d)", len(entry.Body), maxMapBody)
		}
		status := entry.Status
		if status == 0 {
			status = 200
		}
		if status < 100 || status > 599 {
			return nil, fmt.Errorf("map status must be 100-599, got %d", status)
		}
		headers := make(map[string]string, len(entry.Headers))
		for _, line := range entry.Headers {
			name, value, ok := strings.Cut(line, ":")
			if !ok || strings.TrimSpace(name) == "" {
				return nil, fmt.Errorf("map header must be \"Name: value\", got %q", line)
			}
			headers[strings.TrimSpace(name)] = strings.TrimSpace(value)
		}
		if strings.TrimSpace(entry.HeadersJSON) != "" {
			var decoded map[string]string
			if err := json.Unmarshal([]byte(entry.HeadersJSON), &decoded); err != nil {
				return nil, fmt.Errorf("map headersJson: %w", err)
			}
			for name, value := range decoded {
				if strings.TrimSpace(name) == "" {
					return nil, fmt.Errorf("map headersJson has an empty header name")
				}
				headers[name] = value
			}
		}
		out = append(out, &mapRule{pattern: pattern, status: status, headers: headers, body: entry.Body})
	}
	return out, nil
}

// Blocked reports whether a URL-level block rule matches.
func (s *scriptSet) Blocked(target string) bool {
	if s == nil {
		return false
	}
	for _, rule := range s.blocks {
		if rule.pattern.MatchString(target) {
			return true
		}
	}
	return false
}

// MatchMap returns the first Map Local rule that matches the URL.
func (s *scriptSet) MatchMap(target string) (*mapRule, bool) {
	if s == nil {
		return nil, false
	}
	for _, rule := range s.maps {
		if rule.pattern.MatchString(target) {
			return rule, true
		}
	}
	return nil, false
}
