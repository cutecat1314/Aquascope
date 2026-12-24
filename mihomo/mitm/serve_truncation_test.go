package main

import (
	"bytes"
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// incompressibleJSON builds a JSON-ish payload whose compressed size stays
// proportional to its length, so a prefix of the gzip stream still carries
// decodable text for the previewer.
func incompressibleJSON(n int) string {
	var builder strings.Builder
	seed := uint32(2463534242)
	for builder.Len() < n {
		seed ^= seed << 13
		seed ^= seed >> 17
		seed ^= seed << 5
		builder.WriteString(`{"v":`)
		builder.WriteString(strconv.FormatUint(uint64(seed%1000000), 10))
		builder.WriteString("},")
	}
	return builder.String()
}

func gzipCompress(t *testing.T, text string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	if _, err := zw.Write([]byte(text)); err != nil {
		t.Fatalf("gzip write: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("gzip close: %v", err)
	}
	return buf.Bytes()
}

func TestTruncatedCompressedResponseKeepsClientStreamAndReadableCapture(t *testing.T) {
	const maxBody = 4096
	compressed := gzipCompress(t, incompressibleJSON(128<<10))
	if len(compressed) <= maxBody {
		t.Fatalf("test payload compressed to %d bytes, needs to exceed %d", len(compressed), maxBody)
	}
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Content-Length", strconv.Itoa(len(compressed)))
		_, _ = w.Write(compressed)
	}))
	defer origin.Close()

	manifests := map[string]string{
		"response-hook": `{"scripts":[{"name":"marker","phase":"response","requiresBody":true,"code":"$done({ body: $response.body + \"|marker\" });"}]}`,
		"body-rewrite-and-hook": `{"scripts":[{"name":"marker","phase":"response","requiresBody":true,"code":"$done({ body: $response.body + \"|marker\" });"}],` +
			`"bodyRewrites":[{"phase":"response","pattern":"/big","match":"v","replacement":"w"}]}`,
	}
	for name, manifest := range manifests {
		t.Run(name, func(t *testing.T) {
			scripts := t.TempDir()
			writeManifestText(t, scripts, manifest)
			dir := t.TempDir()
			p, err := Start(Config{
				Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca"), CaptureDir: filepath.Join(dir, "bodies"),
				MaxBodyBytes: maxBody, MaxRecords: 50, BodyKeep: 20, ScriptsDir: scripts,
				UpstreamCAPaths: []string{originCAFile(t, origin)},
			})
			if err != nil {
				t.Fatalf("start proxy: %v", err)
			}
			t.Cleanup(p.Stop)
			client := h2OnlyClient(t, p, &url.URL{Scheme: "http", Host: p.Addr()})
			req, _ := http.NewRequest(http.MethodGet, origin.URL+"/big", nil)
			// Asking for gzip explicitly keeps Go's transport from decoding the
			// body itself, so the client sees the exact bytes the origin sent.
			req.Header.Set("Accept-Encoding", "gzip")
			resp, err := client.Do(req)
			if err != nil {
				t.Fatalf("client: %v", err)
			}
			body, readErr := io.ReadAll(resp.Body)
			resp.Body.Close()
			if readErr != nil {
				t.Fatalf("read client body: %v", readErr)
			}
			if !bytes.Equal(body, compressed) {
				t.Fatalf("client stream changed: got %d bytes, want %d intact", len(body), len(compressed))
			}
			client.CloseIdleConnections()
			records := waitRecords(t, p, 1)
			rec := records[len(records)-1]
			if rec.Error != "" {
				t.Fatalf("unexpected proxy error: %s (stage %s)", rec.Error, rec.Stage)
			}
			if !rec.Truncated {
				t.Fatalf("record should be marked truncated: %+v", rec)
			}
			if rec.RespBytes < int64(len(compressed)) {
				t.Fatalf("respBytes=%d, want at least %d", rec.RespBytes, len(compressed))
			}
			if len(rec.HookErrors) == 0 {
				t.Fatalf("the skipped hook should be reported: %+v", rec)
			}
			captured, err := os.ReadFile(rec.RespBodyFile)
			if err != nil {
				t.Fatalf("read captured body: %v", err)
			}
			if len(captured) != maxBody || !bytes.Equal(captured, compressed[:maxBody]) {
				t.Fatalf("captured body is %d bytes, want the first %d bytes of the stream", len(captured), maxBody)
			}
			preview := previewBody(captured, "gzip", "application/json", 1<<20)
			if preview.Kind == bodyKindError || preview.EncodingMismatch || len(preview.Text) == 0 {
				t.Fatalf("captured prefix is not previewable: kind=%q mismatch=%v reason=%q",
					preview.Kind, preview.EncodingMismatch, preview.Reason)
			}
			if !preview.Partial {
				t.Fatalf("preview should report the partial stream: %+v", preview)
			}
		})
	}
}

func TestPlainHTTPTruncatedResponseWithHookReachesClientIntact(t *testing.T) {
	const maxBody = 4096
	compressed := gzipCompress(t, incompressibleJSON(128<<10))
	if len(compressed) <= maxBody {
		t.Fatalf("test payload compressed to %d bytes, needs to exceed %d", len(compressed), maxBody)
	}
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Content-Length", strconv.Itoa(len(compressed)))
		_, _ = w.Write(compressed)
	}))
	defer origin.Close()

	scripts := t.TempDir()
	writeManifestText(t, scripts, `{"scripts":[{"name":"marker","phase":"response","requiresBody":true,"code":"$done({ body: $response.body + \"|marker\" });"}]}`)
	dir := t.TempDir()
	p, err := Start(Config{
		Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca"), CaptureDir: filepath.Join(dir, "bodies"),
		MaxBodyBytes: maxBody, MaxRecords: 50, BodyKeep: 20, ScriptsDir: scripts,
	})
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	client := &http.Client{Transport: &http.Transport{
		Proxy: http.ProxyURL(&url.URL{Scheme: "http", Host: p.Addr()}),
	}}
	req, _ := http.NewRequest(http.MethodGet, origin.URL+"/big", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	body, readErr := io.ReadAll(resp.Body)
	resp.Body.Close()
	if readErr != nil {
		t.Fatalf("read client body: %v", readErr)
	}
	if !bytes.Equal(body, compressed) {
		t.Fatalf("client stream changed: got %d bytes, want %d intact", len(body), len(compressed))
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if rec.Error != "" || !rec.Truncated || len(rec.HookErrors) == 0 {
		t.Fatalf("unexpected plain HTTP truncation record: %+v", rec)
	}
	captured, err := os.ReadFile(rec.RespBodyFile)
	if err != nil {
		t.Fatalf("read captured body: %v", err)
	}
	if !bytes.Equal(captured, compressed[:maxBody]) {
		t.Fatalf("captured body is %d bytes, want the first %d bytes", len(captured), maxBody)
	}
	preview := previewBody(captured, "gzip", "application/json", 1<<20)
	if preview.Kind == bodyKindError || preview.EncodingMismatch || len(preview.Text) == 0 || !preview.Partial {
		t.Fatalf("captured prefix is not previewable: %+v", preview)
	}
}

func TestPlainHTTPTruncatedRequestBodyWithHookReachesOriginIntact(t *testing.T) {
	const maxBody = 64 * 1024
	payload := strings.Repeat("0123456789abcdef", 20*1024)
	var seen []byte
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen, _ = io.ReadAll(r.Body)
		_, _ = io.WriteString(w, "ok")
	}))
	defer origin.Close()

	scripts := t.TempDir()
	writeManifestText(t, scripts, `{"scripts":[{"name":"touch","phase":"request","requiresBody":true,"code":"$request.headers[\"X-Hook\"] = \"yes\"; $done($request);"}]}`)
	dir := t.TempDir()
	p, err := Start(Config{
		Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca"), CaptureDir: filepath.Join(dir, "bodies"),
		MaxBodyBytes: maxBody, MaxRecords: 50, BodyKeep: 20, ScriptsDir: scripts,
	})
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	client := &http.Client{Transport: &http.Transport{
		Proxy: http.ProxyURL(&url.URL{Scheme: "http", Host: p.Addr()}),
	}}
	resp, err := client.Post(origin.URL+"/upload", "text/plain", strings.NewReader(payload))
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	if string(seen) != payload {
		t.Fatalf("origin received %d bytes, want the %d byte body intact", len(seen), len(payload))
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if rec.Error != "" || !rec.Truncated || len(rec.HookErrors) == 0 {
		t.Fatalf("unexpected plain HTTP request record: %+v", rec)
	}
	captured, err := os.ReadFile(rec.ReqBodyFile)
	if err != nil {
		t.Fatalf("read captured request body: %v", err)
	}
	if len(captured) != maxBody || string(captured) != payload[:maxBody] {
		t.Fatalf("captured request body is %d bytes, want the first %d bytes", len(captured), maxBody)
	}
	if rec.ReqBytes < int64(len(payload)) {
		t.Fatalf("reqBytes=%d, want at least %d", rec.ReqBytes, len(payload))
	}
}

func TestTruncatedRequestBodyWithHookReachesOriginIntact(t *testing.T) {
	const maxBody = 64 * 1024
	payload := strings.Repeat("0123456789abcdef", 20*1024)
	var seen []byte
	origin := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen, _ = io.ReadAll(r.Body)
		_, _ = io.WriteString(w, "ok")
	}))
	defer origin.Close()

	scripts := t.TempDir()
	writeManifestText(t, scripts, `{"scripts":[{"name":"touch","phase":"request","requiresBody":true,"code":"$request.headers[\"X-Hook\"] = \"yes\"; $done($request);"}]}`)
	dir := t.TempDir()
	p, err := Start(Config{
		Listen: "127.0.0.1:0", CADir: filepath.Join(dir, "ca"), CaptureDir: filepath.Join(dir, "bodies"),
		MaxBodyBytes: maxBody, MaxRecords: 50, BodyKeep: 20, ScriptsDir: scripts,
		UpstreamCAPaths: []string{originCAFile(t, origin)},
	})
	if err != nil {
		t.Fatalf("start proxy: %v", err)
	}
	t.Cleanup(p.Stop)
	client := h2OnlyClient(t, p, &url.URL{Scheme: "http", Host: p.Addr()})
	resp, err := client.Post(origin.URL+"/upload", "text/plain", strings.NewReader(payload))
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()
	if string(seen) != payload {
		t.Fatalf("origin received %d bytes, want the %d byte body intact", len(seen), len(payload))
	}
	client.CloseIdleConnections()
	records := waitRecords(t, p, 1)
	rec := records[len(records)-1]
	if rec.Error != "" {
		t.Fatalf("unexpected proxy error: %s (stage %s)", rec.Error, rec.Stage)
	}
	if !rec.Truncated {
		t.Fatalf("record should be marked truncated: %+v", rec)
	}
	captured, err := os.ReadFile(rec.ReqBodyFile)
	if err != nil {
		t.Fatalf("read captured request body: %v", err)
	}
	if len(captured) != maxBody || string(captured) != payload[:maxBody] {
		t.Fatalf("captured request body is %d bytes, want the first %d bytes", len(captured), maxBody)
	}
	if rec.ReqBytes < int64(len(payload)) {
		t.Fatalf("reqBytes=%d, want at least %d", rec.ReqBytes, len(payload))
	}
}
