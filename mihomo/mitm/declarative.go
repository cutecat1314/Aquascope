package main

import (
	"fmt"
	"net/http"
	"regexp"
	"strings"

	script "mihomo-hmos/core/bridge/script"
)

// Declarative rewrite extensions:
//   - Reject shortcuts in [URL Rewrite] (reject-200, reject-img, reject-dict, reject-array, reject)
//   - Header add / set / del / replace on request or response
//   - Body regex replace on request or response

const (
	maxHeaderRewrites = 64
	maxBodyRewrites   = 32
)

// 1x1 transparent GIF for reject-img.
var transparentGIF = string([]byte{
	0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
	0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x21, 0xf9, 0x04, 0x01, 0x00, 0x00, 0x00,
	0x00, 0x2c, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02,
	0x44, 0x01, 0x00, 0x3b,
})

type manifestHeaderRewrite struct {
	Phase   string `json:"phase"`
	Pattern string `json:"pattern"`
	Action  string `json:"action"` // add | set | del | replace
	Name    string `json:"name"`
	Value   string `json:"value,omitempty"`
	Match   string `json:"match,omitempty"`
}

type manifestBodyRewrite struct {
	Phase       string `json:"phase"`
	Pattern     string `json:"pattern"`
	Match       string `json:"match"`
	Replacement string `json:"replacement"`
}

type headerRewriteRule struct {
	phase   string
	pattern *regexp.Regexp
	action  string
	name    string
	value   string
	match   *regexp.Regexp
}

type bodyRewriteRule struct {
	phase       string
	pattern     *regexp.Regexp
	match       *regexp.Regexp
	replacement string
}

// rejectShortcutResponse returns a synthetic response when replacement is a
// Loon/Surge reject keyword (reject, reject-200, reject-img, reject-dict, reject-array).
func rejectShortcutResponse(replacement string) (script.Response, bool) {
	switch strings.ToLower(strings.TrimSpace(replacement)) {
	case "reject", "reject-403":
		return script.Response{
			StatusCode: http.StatusForbidden,
			Headers:    map[string]string{"Content-Type": "text/plain"},
			Body:       "Blocked by Aquascope",
		}, true
	case "reject-200":
		return script.Response{
			StatusCode: http.StatusOK,
			Headers:    map[string]string{"Content-Type": "text/plain"},
			Body:       "",
		}, true
	case "reject-img":
		return script.Response{
			StatusCode: http.StatusOK,
			Headers:    map[string]string{"Content-Type": "image/gif"},
			Body:       transparentGIF,
		}, true
	case "reject-dict":
		return script.Response{
			StatusCode: http.StatusOK,
			Headers:    map[string]string{"Content-Type": "application/json"},
			Body:       "{}",
		}, true
	case "reject-array":
		return script.Response{
			StatusCode: http.StatusOK,
			Headers:    map[string]string{"Content-Type": "application/json"},
			Body:       "[]",
		}, true
	default:
		return script.Response{}, false
	}
}

func loadHeaderRewrites(entries []manifestHeaderRewrite) ([]*headerRewriteRule, error) {
	if len(entries) > maxHeaderRewrites {
		return nil, fmt.Errorf("too many header rewrites: %d (max %d)", len(entries), maxHeaderRewrites)
	}
	out := make([]*headerRewriteRule, 0, len(entries))
	for _, entry := range entries {
		phase := strings.ToLower(strings.TrimSpace(entry.Phase))
		if phase != "request" && phase != "response" {
			return nil, fmt.Errorf("header rewrite unknown phase %q", entry.Phase)
		}
		action := strings.ToLower(strings.TrimSpace(entry.Action))
		if action != "add" && action != "set" && action != "del" && action != "replace" {
			return nil, fmt.Errorf("header rewrite unknown action %q", entry.Action)
		}
		name := strings.TrimSpace(entry.Name)
		if name == "" {
			return nil, fmt.Errorf("header rewrite requires non-empty name")
		}
		pat, err := compileURLPattern(entry.Pattern)
		if err != nil {
			return nil, err
		}
		var matchRE *regexp.Regexp
		if action == "replace" {
			if strings.TrimSpace(entry.Match) == "" {
				return nil, fmt.Errorf("header rewrite replace requires non-empty match")
			}
			matchRE, err = regexp.Compile(entry.Match)
			if err != nil {
				return nil, fmt.Errorf("header rewrite match %q: %w", entry.Match, err)
			}
		}
		out = append(out, &headerRewriteRule{
			phase:   phase,
			pattern: pat,
			action:  action,
			name:    name,
			value:   entry.Value,
			match:   matchRE,
		})
	}
	return out, nil
}

func loadBodyRewrites(entries []manifestBodyRewrite) ([]*bodyRewriteRule, error) {
	if len(entries) > maxBodyRewrites {
		return nil, fmt.Errorf("too many body rewrites: %d (max %d)", len(entries), maxBodyRewrites)
	}
	out := make([]*bodyRewriteRule, 0, len(entries))
	for _, entry := range entries {
		phase := strings.ToLower(strings.TrimSpace(entry.Phase))
		if phase != "request" && phase != "response" {
			return nil, fmt.Errorf("body rewrite unknown phase %q", entry.Phase)
		}
		pat, err := compileURLPattern(entry.Pattern)
		if err != nil {
			return nil, err
		}
		if strings.TrimSpace(entry.Match) == "" {
			return nil, fmt.Errorf("body rewrite requires non-empty match")
		}
		matchRE, err := regexp.Compile(entry.Match)
		if err != nil {
			return nil, fmt.Errorf("body rewrite match %q: %w", entry.Match, err)
		}
		out = append(out, &bodyRewriteRule{
			phase:       phase,
			pattern:     pat,
			match:       matchRE,
			replacement: entry.Replacement,
		})
	}
	return out, nil
}

func (s *scriptSet) ApplyHeaderRewrites(phase, targetURL string, header http.Header) bool {
	if s == nil || len(s.headerRewrites) == 0 {
		return false
	}
	changed := false
	for _, rule := range s.headerRewrites {
		if rule.phase != phase || !rule.pattern.MatchString(targetURL) {
			continue
		}
		switch rule.action {
		case "add":
			header.Add(rule.name, rule.value)
			changed = true
		case "set":
			header.Set(rule.name, rule.value)
			changed = true
		case "del":
			if header.Get(rule.name) != "" {
				header.Del(rule.name)
				changed = true
			}
		case "replace":
			vals := header.Values(rule.name)
			if len(vals) > 0 {
				next := make([]string, len(vals))
				for i, v := range vals {
					next[i] = rule.match.ReplaceAllString(v, rule.value)
				}
				header[http.CanonicalHeaderKey(rule.name)] = next
				changed = true
			}
		}
	}
	return changed
}

func (s *scriptSet) HasBodyRewrites(phase, targetURL string) bool {
	if s == nil {
		return false
	}
	for _, rule := range s.bodyRewrites {
		if rule.phase == phase && rule.pattern.MatchString(targetURL) {
			return true
		}
	}
	return false
}

func (s *scriptSet) ApplyBodyRewrites(phase, targetURL string, body []byte) ([]byte, bool) {
	if s == nil || len(s.bodyRewrites) == 0 {
		return body, false
	}
	changed := false
	current := body
	for _, rule := range s.bodyRewrites {
		if rule.phase != phase || !rule.pattern.MatchString(targetURL) {
			continue
		}
		updated := rule.match.ReplaceAll(current, []byte(rule.replacement))
		if string(updated) != string(current) {
			current = updated
			changed = true
		}
	}
	return current, changed
}
