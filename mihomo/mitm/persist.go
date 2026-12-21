package main

// Persistent capture archive.
//
// The ordinary capture documents are a bounded ring: the newest 200 exchanges
// replace older ones and their bodies are removed with them. A user sometimes
// needs a longer, deliberate record of selected traffic (for example one API
// host and path). This file adds an opt-in archive next to those documents:
//
//   capture/persist/rule.json     written by the UI (enabled, Go RE2 pattern)
//   capture/persist/archive.jsonl one JSON object per matching exchange
//
// The rule is read for every finished exchange, so a change from the capture
// page takes effect without restarting the listener. The archive is bounded by
// rule.maxBytes; when it grows past the limit the oldest complete lines are
// removed. Only the masked request/response metadata is stored; request and
// response bodies are deliberately never read into the archive.

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const (
	persistSubdir       = "persist"
	persistRuleName     = "rule.json"
	persistArchiveName  = "archive.jsonl"
	persistDefaultBytes = int64(32 << 20)
	persistMaxBytes     = int64(128 << 20)
	persistRuleMaxBytes = 64 << 10
)

type persistRule struct {
	Enabled  bool   `json:"enabled"`
	Pattern  string `json:"pattern"`
	MaxBytes int64  `json:"maxBytes"`
}

// persistedExchange is one JSONL line. The record keeps only its metadata:
// headers are masked and the body file references are cleared.
type persistedExchange struct {
	Version int           `json:"version"`
	SavedAt int64         `json:"savedAt"`
	Record  sessionRecord `json:"record"`
}

func (r *recorder) persistRoot() string {
	return filepath.Join(r.dir, persistSubdir)
}

// loadPersistRuleLocked reads the UI-owned rule. It is called with r.mu held,
// so the regexp cache has one writer. A missing, malformed, disabled or empty
// rule means "no persistent capture"; it never breaks ordinary capture.
func (r *recorder) loadPersistRuleLocked() (persistRule, *regexp.Regexp) {
	var rule persistRule
	if r.dir == "" {
		return rule, nil
	}
	payload, err := os.ReadFile(filepath.Join(r.persistRoot(), persistRuleName))
	if err != nil || len(payload) == 0 || len(payload) > persistRuleMaxBytes {
		return rule, nil
	}
	if err := json.Unmarshal(payload, &rule); err != nil {
		return rule, nil
	}
	if !rule.Enabled || strings.TrimSpace(rule.Pattern) == "" {
		return rule, nil
	}
	if rule.MaxBytes <= 0 {
		rule.MaxBytes = persistDefaultBytes
	}
	if rule.MaxBytes > persistMaxBytes {
		rule.MaxBytes = persistMaxBytes
	}
	if rule.Pattern != r.persistRule || rule.MaxBytes != r.persistMax || r.persistRE == nil {
		re, err := regexp.Compile(rule.Pattern)
		if err != nil {
			return rule, nil
		}
		r.persistRule = rule.Pattern
		r.persistMax = rule.MaxBytes
		r.persistRE = re
	}
	return rule, r.persistRE
}

// persistMatched appends one archive line when the rule matches. The caller
// holds r.mu; write failures are silent because ordinary capture is primary.
func (r *recorder) persistMatched(rec sessionRecord) {
	if r.dir == "" {
		return
	}
	rule, re := r.loadPersistRuleLocked()
	if re == nil {
		return
	}
	target := rec.Method + " " + rec.Host + rec.Path
	if !re.MatchString(target) {
		return
	}
	stored := rec
	stored.ReqBodyFile = ""
	stored.RespBodyFile = ""
	entry := persistedExchange{
		Version: 1,
		SavedAt: time.Now().UnixMilli(),
		Record:  stored,
	}
	line, err := json.Marshal(entry)
	if err != nil {
		return
	}
	line = append(line, '\n')
	// A single exchange larger than the configured archive cannot be retained
	// without immediately deleting itself; skip it instead of churning the file.
	if int64(len(line)) > rule.MaxBytes {
		return
	}
	if err := os.MkdirAll(r.persistRoot(), 0o700); err != nil {
		return
	}
	path := filepath.Join(r.persistRoot(), persistArchiveName)
	file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return
	}
	_, writeErr := file.Write(line)
	closeErr := file.Close()
	if writeErr != nil || closeErr != nil {
		return
	}
	if info, err := os.Stat(path); err == nil && info.Size() > rule.MaxBytes {
		r.prunePersistArchive(path, rule.MaxBytes)
	}
}

// prunePersistArchive rewrites the archive without its oldest complete lines.
// Splitting after '\n' means a malformed/partial line is kept at most as one
// line and can never be joined with the next append.
func (r *recorder) prunePersistArchive(path string, limit int64) {
	data, err := os.ReadFile(path)
	if err != nil || int64(len(data)) <= limit {
		return
	}
	lines := bytes.SplitAfter(data, []byte("\n"))
	start := len(lines)
	total := int64(0)
	for i := len(lines) - 1; i >= 0; i-- {
		if len(lines[i]) == 0 {
			continue
		}
		if total+int64(len(lines[i])) > limit {
			break
		}
		total += int64(len(lines[i]))
		start = i
	}
	var kept []byte
	if start < len(lines) {
		kept = bytes.Join(lines[start:], nil)
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, kept, 0o600); err != nil {
		return
	}
	_ = os.Rename(tmp, path)
}
