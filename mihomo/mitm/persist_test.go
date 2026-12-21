package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writePersistRule(t *testing.T, dir string, rule persistRule) {
	t.Helper()
	root := filepath.Join(dir, persistSubdir)
	if err := os.MkdirAll(root, 0o700); err != nil {
		t.Fatalf("make persist dir: %v", err)
	}
	payload, err := json.Marshal(rule)
	if err != nil {
		t.Fatalf("encode persist rule: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, persistRuleName), payload, 0o600); err != nil {
		t.Fatalf("write persist rule: %v", err)
	}
}

func readPersisted(t *testing.T, dir string) []persistedExchange {
	t.Helper()
	payload, err := os.ReadFile(filepath.Join(dir, persistSubdir, persistArchiveName))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatalf("read archive: %v", err)
	}
	text := strings.TrimSpace(string(payload))
	if text == "" {
		return nil
	}
	lines := strings.Split(text, "\n")
	out := make([]persistedExchange, 0, len(lines))
	for _, line := range lines {
		var entry persistedExchange
		if err := json.Unmarshal([]byte(line), &entry); err != nil {
			t.Fatalf("decode archive line %q: %v", line, err)
		}
		out = append(out, entry)
	}
	return out
}

func TestPersistMatchesRegexAndStoresMetadataOnly(t *testing.T) {
	dir := t.TempDir()
	writePersistRule(t, dir, persistRule{
		Enabled:  true,
		Pattern:  `^POST api\.example\.com/v1/`,
		MaxBytes: 1 << 20,
	})
	rec := newRecorder(dir, 1<<20, 10)
	req := rec.saveBody("1000-1", "req", []byte(`{"hello":"world"}`))
	resp := rec.saveBody("1000-1", "resp", []byte{0x00, 0xff, 0x01})
	if req == "" || resp == "" {
		t.Fatalf("save bodies: req=%q resp=%q", req, resp)
	}
	rec.add(sessionRecord{
		ID: "1000-1", StartedAt: 1, Host: "api.example.com", Method: "POST", Path: "/v1/items",
		Status: 201, ReqHeaders: map[string][]string{"Authorization": {"***"}},
		ReqBodyFile: req, RespBodyFile: resp,
	})
	rec.add(sessionRecord{ID: "2000-1", StartedAt: 2, Host: "api.example.com", Method: "GET", Path: "/v1/items"})
	rec.add(sessionRecord{ID: "3000-1", StartedAt: 3, Host: "other.example.com", Method: "POST", Path: "/v1/items"})

	entries := readPersisted(t, dir)
	if len(entries) != 1 {
		t.Fatalf("archive entries = %d, want 1", len(entries))
	}
	entry := entries[0]
	if entry.Version != 1 || entry.Record.ID != "1000-1" {
		t.Fatalf("archive entry = %+v", entry)
	}
	if entry.Record.ReqBodyFile != "" || entry.Record.RespBodyFile != "" {
		t.Fatalf("archive must not point at prunable body files: %+v", entry.Record)
	}
	if got := entry.Record.ReqHeaders["Authorization"]; len(got) != 1 || got[0] != "***" {
		t.Fatalf("masked header = %v", got)
	}
	payload, err := os.ReadFile(filepath.Join(dir, persistSubdir, persistArchiveName))
	if err != nil {
		t.Fatalf("read archive: %v", err)
	}
	for _, forbidden := range []string{"hello", "bodyEncoding", "requestBody", "responseBody"} {
		if strings.Contains(string(payload), forbidden) {
			t.Fatalf("archive leaked body field %q: %s", forbidden, payload)
		}
	}
	// The persist directory is a subdirectory, so ordinary ring scanning must
	// still see only the three record documents.
	if docs := recordDocs(t, dir); len(docs) != 3 {
		t.Fatalf("ordinary documents = %v, want 3", docs)
	}
}

func TestPersistRuleReloadsAndRejectsInvalidConfig(t *testing.T) {
	dir := t.TempDir()
	rec := newRecorder(dir, 1<<20, 10)
	add := func(id string, host string) {
		rec.add(sessionRecord{ID: id, StartedAt: int64(len(id)), Host: host, Method: "GET", Path: "/"})
	}

	writePersistRule(t, dir, persistRule{Enabled: false, Pattern: `example`, MaxBytes: 1 << 20})
	add("1000-1", "example.com")
	if got := readPersisted(t, dir); len(got) != 0 {
		t.Fatalf("disabled archive entries = %d, want 0", len(got))
	}

	writePersistRule(t, dir, persistRule{Enabled: true, Pattern: `[`, MaxBytes: 1 << 20})
	add("2000-1", "example.com")
	if got := readPersisted(t, dir); len(got) != 0 {
		t.Fatalf("invalid-regex archive entries = %d, want 0", len(got))
	}

	writePersistRule(t, dir, persistRule{Enabled: true, Pattern: `   `, MaxBytes: 1 << 20})
	add("3000-1", "example.com")
	if got := readPersisted(t, dir); len(got) != 0 {
		t.Fatalf("empty-regex archive entries = %d, want 0", len(got))
	}

	writePersistRule(t, dir, persistRule{Enabled: true, Pattern: `example`, MaxBytes: 1 << 20})
	add("4000-1", "example.com")
	writePersistRule(t, dir, persistRule{Enabled: true, Pattern: `changed`, MaxBytes: 1 << 20})
	add("5000-1", "changed.example")
	add("6000-1", "example.com")
	got := readPersisted(t, dir)
	if len(got) != 2 || got[0].Record.ID != "4000-1" || got[1].Record.ID != "5000-1" {
		t.Fatalf("reloaded archive = %+v, want 4000-1 then 5000-1", got)
	}
}

func TestPersistPrunesOldestLinesToByteLimit(t *testing.T) {
	dir := t.TempDir()
	writePersistRule(t, dir, persistRule{Enabled: true, Pattern: `.*`, MaxBytes: 900})
	rec := newRecorder(dir, 1<<20, 10)
	for i := 1; i <= 6; i++ {
		id := idFor(int64(1000 * i))
		rec.add(sessionRecord{ID: id, StartedAt: int64(i), Host: "example.com", Method: "GET", Path: "/"})
	}
	entries := readPersisted(t, dir)
	if len(entries) == 0 {
		t.Fatal("archive is empty after matching records")
	}
	if entries[len(entries)-1].Record.ID != "6000-1" {
		t.Fatalf("newest archive record = %q, want 6000-1", entries[len(entries)-1].Record.ID)
	}
	if entries[0].Record.ID == "1000-1" {
		t.Fatalf("oldest record survived archive pruning: %+v", entries)
	}
	payload, err := os.ReadFile(filepath.Join(dir, persistSubdir, persistArchiveName))
	if err != nil {
		t.Fatalf("read archive size: %v", err)
	}
	if int64(len(payload)) > 900 {
		t.Fatalf("archive size = %d, want <= 900", len(payload))
	}
}
