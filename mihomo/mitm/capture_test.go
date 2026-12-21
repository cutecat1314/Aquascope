package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func recordDocs(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read capture dir: %v", err)
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		if !e.IsDir() && filepath.Ext(e.Name()) == ".json" {
			names = append(names, e.Name())
		}
	}
	return names
}

// The proxy can live in the VPN extension while the UI page reads the capture
// directory, so every finished record must be readable from disk and the
// directory must stay bounded like the in-memory ring.
func TestRecorderPersistsNewestDocuments(t *testing.T) {
	dir := t.TempDir()
	rec := newRecorder(dir, 1<<20, 2)
	for i := 1; i <= 3; i++ {
		rec.add(sessionRecord{
			ID:        idFor(int64(1000 * i)),
			StartedAt: int64(i),
			Host:      "example.com",
			Method:    "GET",
			Path:      "/",
		})
	}
	docs := recordDocs(t, dir)
	if len(docs) != 2 {
		t.Fatalf("record documents = %v, want 2", docs)
	}
	for _, name := range docs {
		if name == "1000-1.json" {
			t.Fatalf("oldest document survived pruning: %v", docs)
		}
	}
	if got := rec.list(); len(got) != 2 {
		t.Fatalf("in-memory records = %d, want 2", len(got))
	}
	loaded := newRecorder(dir, 1<<20, 2).list()
	if len(loaded) != 2 || loaded[0].StartedAt != 2 || loaded[1].StartedAt != 3 {
		t.Fatalf("reloaded records = %+v, want startedAt 2 then 3", loaded)
	}
}

func TestRecorderPersistsBodyPaths(t *testing.T) {
	dir := t.TempDir()
	rec := newRecorder(dir, 1<<20, 10)
	body := filepath.Join(dir, "5000-1.req")
	rec.add(sessionRecord{ID: "5000-1", StartedAt: 5, Host: "example.com", ReqBodyFile: body})
	payload, err := os.ReadFile(filepath.Join(dir, "5000-1.json"))
	if err != nil {
		t.Fatalf("read record document: %v", err)
	}
	var got sessionRecord
	if err := json.Unmarshal(payload, &got); err != nil {
		t.Fatalf("decode record document: %v", err)
	}
	if got.ReqBodyFile != body || got.Host != "example.com" {
		t.Fatalf("record document = %+v, want body path %q", got, body)
	}
}

func TestRecorderPruningRemovesBodiesOfEvictedRecords(t *testing.T) {
	dir := t.TempDir()
	rec := newRecorder(dir, 1<<20, 2)
	for i := 1; i <= 3; i++ {
		id := idFor(int64(1000 * i))
		req := rec.saveBody(id, "req", []byte("request"))
		resp := rec.saveBody(id, "resp", []byte("response"))
		if req == "" || resp == "" {
			t.Fatalf("save bodies for %s: req=%q resp=%q", id, req, resp)
		}
		rec.add(sessionRecord{ID: id, StartedAt: int64(i), ReqBodyFile: req, RespBodyFile: resp})
	}
	if docs := recordDocs(t, dir); len(docs) != 2 {
		t.Fatalf("record documents = %v, want 2", docs)
	}
	for _, name := range []string{"1000-1.req", "1000-1.resp"} {
		if _, err := os.Stat(filepath.Join(dir, name)); !os.IsNotExist(err) {
			t.Fatalf("evicted body %s still exists (err=%v)", name, err)
		}
	}
	for _, name := range []string{"2000-1.req", "2000-1.resp", "3000-1.req", "3000-1.resp"} {
		if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
			t.Fatalf("retained body %s missing: %v", name, err)
		}
	}
}

func TestRecorderLoadSkipsMalformedDocuments(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "broken.json"), []byte("{not json"), 0o600); err != nil {
		t.Fatalf("write broken document: %v", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "empty.json"), []byte("{}"), 0o600); err != nil {
		t.Fatalf("write empty document: %v", err)
	}
	if got := newRecorder(dir, 1<<20, 10).list(); len(got) != 0 {
		t.Fatalf("records = %+v, want none", got)
	}
}

func idFor(millis int64) string {
	return itoa(millis) + "-1"
}

func itoa(value int64) string {
	if value == 0 {
		return "0"
	}
	digits := make([]byte, 0, 20)
	for value > 0 {
		digits = append([]byte{byte('0' + value%10)}, digits...)
		value /= 10
	}
	return string(digits)
}
