package main

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/andybalholm/brotli"
	"github.com/klauspost/compress/zstd"
)

func gzipBytes(t *testing.T, text string) []byte {
	t.Helper()
	var buf bytes.Buffer
	writer := gzip.NewWriter(&buf)
	if _, err := writer.Write([]byte(text)); err != nil {
		t.Fatalf("gzip write: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("gzip close: %v", err)
	}
	return buf.Bytes()
}

func brotliBytes(t *testing.T, text string) []byte {
	t.Helper()
	var buf bytes.Buffer
	writer := brotli.NewWriter(&buf)
	if _, err := writer.Write([]byte(text)); err != nil {
		t.Fatalf("brotli write: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("brotli close: %v", err)
	}
	return buf.Bytes()
}

func zstdBytes(t *testing.T, text string) []byte {
	t.Helper()
	encoder, err := zstd.NewWriter(nil)
	if err != nil {
		t.Fatalf("zstd writer: %v", err)
	}
	defer encoder.Close()
	return encoder.EncodeAll([]byte(text), nil)
}

func TestEncodingChainOrdersAndDropsIdentity(t *testing.T) {
	cases := map[string][]string{
		"":                  nil,
		"identity":          nil,
		"gzip":              {"gzip"},
		" GZip ":            {"gzip"},
		"gzip, br":          {"gzip", "br"},
		"deflate, identity": {"deflate"},
		"identity, zstd":    {"zstd"},
		"br,,gzip":          {"br", "gzip"},
	}
	for header, want := range cases {
		got := encodingChain(header)
		if len(got) != len(want) {
			t.Fatalf("encodingChain(%q) = %v, want %v", header, got, want)
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("encodingChain(%q) = %v, want %v", header, got, want)
			}
		}
	}
}

func TestPreviewBodyDecodesEachContentEncoding(t *testing.T) {
	const text = `{"hello":"world"}`
	cases := []struct {
		name     string
		encoding string
		body     []byte
	}{
		{"gzip", "gzip", gzipBytes(t, text)},
		{"x-gzip", "x-gzip", gzipBytes(t, text)},
		{"brotli", "br", brotliBytes(t, text)},
		{"zstd", "zstd", zstdBytes(t, text)},
		{"identity", "", []byte(text)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			result := previewBody(tc.body, tc.encoding, "application/json", 8192)
			if !result.OK {
				t.Fatalf("ok = false, reason %q", result.Reason)
			}
			if result.Kind != bodyKindJSON {
				t.Fatalf("kind = %q, want json (text %q)", result.Kind, result.Text)
			}
			if !strings.Contains(result.Text, `"hello": "world"`) {
				t.Fatalf("pretty JSON missing expected key: %q", result.Text)
			}
		})
	}
}

func TestPreviewBodyDeflateAcceptsZlibAndRaw(t *testing.T) {
	const text = "deflate payload"
	var zlibBuf bytes.Buffer
	zw := zlib.NewWriter(&zlibBuf)
	if _, err := zw.Write([]byte(text)); err != nil {
		t.Fatalf("zlib write: %v", err)
	}
	if err := zw.Close(); err != nil {
		t.Fatalf("zlib close: %v", err)
	}
	var rawBuf bytes.Buffer
	fw, err := flate.NewWriter(&rawBuf, flate.DefaultCompression)
	if err != nil {
		t.Fatalf("flate writer: %v", err)
	}
	if _, err := fw.Write([]byte(text)); err != nil {
		t.Fatalf("flate write: %v", err)
	}
	if err := fw.Close(); err != nil {
		t.Fatalf("flate close: %v", err)
	}
	for name, body := range map[string][]byte{"zlib": zlibBuf.Bytes(), "raw": rawBuf.Bytes()} {
		result := previewBody(body, "deflate", "text/plain", 8192)
		if result.Kind != bodyKindText || result.Text != text {
			t.Fatalf("%s: kind=%q text=%q reason=%q", name, result.Kind, result.Text, result.Reason)
		}
	}
}

func TestPreviewBodySniffsMagicWithoutHeader(t *testing.T) {
	raw := gzipBytes(t, "sniffed")
	result := previewBody(raw, "", "text/plain", 8192)
	if result.Kind != bodyKindText || result.Text != "sniffed" {
		t.Fatalf("kind=%q text=%q reason=%q", result.Kind, result.Text, result.Reason)
	}
	if result.Encoding != "gzip" {
		t.Fatalf("encoding = %q, want gzip", result.Encoding)
	}
}

func TestPreviewBodyMultiTokenChainAppliesInReverse(t *testing.T) {
	// The origin gzipped first, then brotli'd: `Content-Encoding: gzip, br`.
	inner := gzipBytes(t, "double wrapped")
	raw := brotliBytes(t, string(inner))
	result := previewBody(raw, "gzip, br", "text/plain", 8192)
	if result.Kind != bodyKindText || result.Text != "double wrapped" {
		t.Fatalf("kind=%q text=%q reason=%q", result.Kind, result.Text, result.Reason)
	}
	if result.Encoding != "br,gzip" {
		t.Fatalf("applied chain = %q, want br,gzip", result.Encoding)
	}
}

func TestPreviewBodyTruncatedStreamKeepsPartialText(t *testing.T) {
	// A response cut by MaxBodyBytes: the gzip stream has no trailer. The
	// payload must be poorly compressible, otherwise half of the stream decodes
	// to nothing at all and there is no partial text to keep.
	var builder strings.Builder
	seed := uint32(2463534242)
	for builder.Len() < 64<<10 {
		seed ^= seed << 13
		seed ^= seed >> 17
		seed ^= seed << 5
		builder.WriteString(strconv.FormatUint(uint64(seed%1000000), 10))
		builder.WriteByte(' ')
	}
	full := gzipBytes(t, builder.String())
	cut := full[:len(full)/2]
	result := previewBody(cut, "gzip", "text/plain", 1<<20)
	if result.Kind != bodyKindText {
		t.Fatalf("kind = %q, want text (reason %q)", result.Kind, result.Reason)
	}
	if len(result.Text) == 0 {
		t.Fatal("partial decode produced no text")
	}
	if !result.Partial {
		t.Fatal("partial flag not set for a truncated stream")
	}
}

func TestReadBodyPrefixReplaysEveryByteAndKeepsThePrefix(t *testing.T) {
	// A truncated capture must not cost the client one byte of its stream, and
	// the kept prefix must stay decodable by the previewer.
	full := gzipBytes(t, `{"message":"readable-prefix"}`)
	limit := int64(len(full) - 8)
	prefix, replay, truncated, err := readBodyPrefix(io.NopCloser(bytes.NewReader(full)), limit)
	if err != nil || !truncated {
		t.Fatalf("prefix read: truncated=%v err=%v", truncated, err)
	}
	if len(prefix) != int(limit) || !bytes.Equal(prefix, full[:limit]) {
		t.Fatalf("prefix = %d bytes, want the first %d bytes", len(prefix), limit)
	}
	replayed, err := io.ReadAll(replay)
	if err != nil {
		t.Fatalf("replay: %v", err)
	}
	if !bytes.Equal(replayed, full) {
		t.Fatalf("replay changed the stream: got %d bytes, want %d", len(replayed), len(full))
	}
	result := previewBody(prefix, "gzip", "application/json", 1<<20)
	if !result.OK || len(result.Text) == 0 {
		t.Fatalf("preview is not readable: ok=%v kind=%q reason=%q", result.OK, result.Kind, result.Reason)
	}
}

func TestPreviewBodyUnsupportedEncodingReportsReason(t *testing.T) {
	result := previewBody([]byte("payload"), "compress", "text/plain", 8192)
	if result.Kind != bodyKindError {
		t.Fatalf("kind = %q, want error", result.Kind)
	}
	if !strings.Contains(result.Reason, "unsupported content-encoding") {
		t.Fatalf("reason = %q", result.Reason)
	}
}

func TestPreviewBodyBinaryFallsBackToHexDump(t *testing.T) {
	raw := []byte{0x00, 0x01, 0x02, 0xff, 'h', 'i', 0x00}
	result := previewBody(raw, "", "application/octet-stream", 8192)
	if result.Kind != bodyKindBinary {
		t.Fatalf("kind = %q, want binary", result.Kind)
	}
	if !strings.Contains(result.Text, "00000000") {
		t.Fatalf("hex dump missing offset: %q", result.Text)
	}
	if !strings.Contains(result.Text, "|..") {
		t.Fatalf("hex dump missing ascii column: %q", result.Text)
	}
}

func TestPreviewBodyDecodesGBKWhenDeclared(t *testing.T) {
	// 你好 in GB18030.
	raw := []byte{0xc4, 0xe3, 0xba, 0xc3}
	result := previewBody(raw, "", "text/plain; charset=gbk", 8192)
	if result.Kind != bodyKindText {
		t.Fatalf("kind = %q, reason %q", result.Kind, result.Reason)
	}
	if result.Text != "你好" {
		t.Fatalf("text = %q, want 你好", result.Text)
	}
	if result.Charset != "gb18030" {
		t.Fatalf("charset = %q", result.Charset)
	}
}

func TestPreviewBodyUTF8BOMIsStripped(t *testing.T) {
	raw := append([]byte{0xef, 0xbb, 0xbf}, []byte("bom text")...)
	result := previewBody(raw, "", "text/plain", 8192)
	if result.Text != "bom text" {
		t.Fatalf("text = %q", result.Text)
	}
}

func TestPreviewBodyEmptyAndLimit(t *testing.T) {
	if result := previewBody(nil, "gzip", "", 8192); result.Kind != bodyKindEmpty {
		t.Fatalf("empty kind = %q", result.Kind)
	}
	long := strings.Repeat("x", 4000)
	result := previewBody([]byte(long), "", "text/plain", 100)
	if !result.Truncated {
		t.Fatal("truncated flag not set")
	}
	if !strings.HasSuffix(result.Text, "(truncated)") {
		t.Fatalf("tail = %q", result.Text[len(result.Text)-20:])
	}
	if len(result.Text) > 200 {
		t.Fatalf("preview kept %d bytes, limit was 100", len(result.Text))
	}
}

func TestPreviewBodyDefaultAndClamp(t *testing.T) {
	long := strings.Repeat("y", bodyPreviewDefaultBytes+100)
	result := previewBody([]byte(long), "", "text/plain", 0)
	if !result.Truncated {
		t.Fatal("default budget did not truncate")
	}
	huge := previewBody([]byte("small"), "", "text/plain", 1<<30)
	if huge.Kind != bodyKindText {
		t.Fatalf("kind = %q", huge.Kind)
	}
}

func TestPreviewBodyFileReadsAndReportsMissing(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "1.resp")
	if err := os.WriteFile(path, gzipBytes(t, "from disk"), 0o600); err != nil {
		t.Fatalf("write fixture: %v", err)
	}
	result := previewBodyFile(path, "gzip", "text/plain", 8192)
	if result.Text != "from disk" {
		t.Fatalf("text = %q, reason %q", result.Text, result.Reason)
	}
	missing := previewBodyFile(filepath.Join(dir, "nope.resp"), "gzip", "text/plain", 8192)
	if missing.OK || missing.Kind != bodyKindError {
		t.Fatalf("missing file: ok=%v kind=%q", missing.OK, missing.Kind)
	}
	blank := previewBodyFile("", "gzip", "text/plain", 8192)
	if !blank.OK || blank.Kind != bodyKindEmpty {
		t.Fatalf("blank path: ok=%v kind=%q", blank.OK, blank.Kind)
	}
}

func TestPreviewBodyJSONRoundTrip(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "1.req")
	if err := os.WriteFile(path, []byte(`{"a":1}`), 0o600); err != nil {
		t.Fatalf("write fixture: %v", err)
	}
	request, err := json.Marshal(bodyPreviewRequest{
		Path:        path,
		ContentType: "application/json",
		MaxBytes:    4096,
	})
	if err != nil {
		t.Fatalf("marshal request: %v", err)
	}
	var result bodyPreviewResult
	if err := json.Unmarshal([]byte(previewBodyJSON(string(request))), &result); err != nil {
		t.Fatalf("unmarshal result: %v", err)
	}
	if result.Kind != bodyKindJSON || !strings.Contains(result.Text, `"a": 1`) {
		t.Fatalf("kind=%q text=%q", result.Kind, result.Text)
	}

	bad := previewBodyJSON("{not json")
	if !strings.Contains(bad, `"kind":"error"`) {
		t.Fatalf("bad request result = %q", bad)
	}
}

func TestTrimToRuneKeepsValidUTF8(t *testing.T) {
	text := "中文内容"
	cut := trimToRune(text, 4)
	if !utf8Valid(cut) {
		t.Fatalf("trimToRune split a rune: %q", cut)
	}
	if cut != "中" {
		t.Fatalf("trimToRune = %q, want 中", cut)
	}
	if trimToRune("abc", 10) != "abc" {
		t.Fatal("trimToRune shortened a string under the limit")
	}
}

func utf8Valid(s string) bool {
	for _, r := range s {
		if r == '\uFFFD' {
			return false
		}
	}
	return true
}
