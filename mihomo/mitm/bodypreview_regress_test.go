package main

// Regression tests for the decoding gaps the probe run found. Each test names the
// behaviour that used to be wrong, so a future refactor cannot quietly undo it.

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"strings"
	"testing"

	"golang.org/x/text/encoding/charmap"
	"golang.org/x/text/encoding/japanese"
	"golang.org/x/text/encoding/korean"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
	"golang.org/x/text/transform"
)

// encodeWith runs text through an encoder so the fixture is real bytes in that
// charset rather than a hand-copied literal.
func encodeWith(t *testing.T, text string, tr transform.Transformer) []byte {
	t.Helper()
	out, _, err := transform.Bytes(tr, []byte(text))
	if err != nil {
		t.Fatalf("encode fixture: %v", err)
	}
	return out
}

// gzipOf compresses raw so a test can exercise the compressed path.
func gzipOf(t *testing.T, raw []byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	writer := gzip.NewWriter(&buf)
	if _, err := writer.Write(raw); err != nil {
		t.Fatalf("gzip fixture: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("gzip fixture close: %v", err)
	}
	return buf.Bytes()
}

// TestPreviewBodyUTF8CutMidRuneStaysText is the defect that made every gzip
// response over the 8 KiB budget render as a hex dump: the budget cut the last
// rune in half, utf8.Valid then failed, and the preview gave up on the whole body.
func TestPreviewBodyUTF8CutMidRuneStaysText(t *testing.T) {
	// 中文测试 is 3 bytes per rune, so any budget that is not a multiple of 3
	// lands mid-rune.
	raw := []byte(strings.Repeat("中文测试", 2000))
	result := previewBody(raw, "", "text/plain", 8192)
	if result.Kind != bodyKindText {
		t.Fatalf("kind = %q, want text (reason %q)", result.Kind, result.Reason)
	}
	if !strings.HasPrefix(result.Text, "中文测试") {
		t.Fatalf("text lost its content: %q", headRunes(result.Text, 12))
	}
	if strings.ContainsRune(result.Text, '\uFFFD') {
		t.Fatal("preview contains a replacement character")
	}
	if !result.Truncated {
		t.Fatal("truncated flag not set for a body over the budget")
	}
}

// TestPreviewBodyGzipUTF8CutMidRuneStaysText covers the same defect behind a
// Content-Encoding, which is how it showed up on the device.
func TestPreviewBodyGzipUTF8CutMidRuneStaysText(t *testing.T) {
	raw := gzipOf(t, []byte(strings.Repeat("中文测试", 2000)))
	result := previewBody(raw, "gzip", "application/json", 8192)
	if result.Kind != bodyKindJSON && result.Kind != bodyKindText {
		t.Fatalf("kind = %q, want text or json", result.Kind)
	}
	if !strings.HasPrefix(result.Text, "中文") {
		t.Fatalf("text = %q", headRunes(result.Text, 12))
	}
	if result.Encoding != "gzip" {
		t.Fatalf("encoding = %q, want gzip", result.Encoding)
	}
}

// TestPreviewBodyTruncatedJSONKeepsStructure covers a body cut by MaxBodyBytes or
// by the preview budget: json.Valid fails on the tail, but the document is still
// readable and must not collapse onto one line.
func TestPreviewBodyTruncatedJSONKeepsStructure(t *testing.T) {
	full := `{"items":[` + strings.Repeat(`{"id":1,"name":"x"},`, 900) + `{"id":2}]}`
	cut := []byte(full[:len(full)/2])
	result := previewBody(cut, "", "application/json", 1<<20)
	if result.Kind != bodyKindJSON {
		t.Fatalf("kind = %q, want json", result.Kind)
	}
	if !strings.Contains(result.Text, "\n") {
		t.Fatalf("truncated JSON was not indented: %q", headRunes(result.Text, 60))
	}
	if !strings.Contains(result.Text, `"items": [`) {
		t.Fatalf("indented output lost the key/value shape: %q", headRunes(result.Text, 60))
	}
}

// TestPreviewBodyMislabeledEncodingFallsBackToText covers a header that claims a
// wrapper the body does not have. Refusing the preview hid the payload; showing
// it as text with a flag is what a person debugging a proxy needs.
func TestPreviewBodyMislabeledEncodingFallsBackToText(t *testing.T) {
	result := previewBody([]byte(`{"hello":"world"}`), "gzip", "application/json", 8192)
	if result.Kind == bodyKindError {
		t.Fatalf("mislabeled body was refused: %q", result.Reason)
	}
	if !result.EncodingMismatch {
		t.Fatal("encodingMismatch flag not set")
	}
	if !strings.Contains(result.Text, "hello") {
		t.Fatalf("payload not previewed: %q", result.Text)
	}
}

// TestPreviewBodyUnsupportedEncodingStillErrors keeps the real error case apart:
// a wrapper this build cannot unwrap must stay an error, not become a text preview
// of compressed bytes.
func TestPreviewBodyUnsupportedEncodingStillErrors(t *testing.T) {
	result := previewBody([]byte("payload"), "compress", "text/plain", 8192)
	if result.Kind != bodyKindError {
		t.Fatalf("kind = %q, want error", result.Kind)
	}
	if !strings.Contains(result.Reason, "unsupported content-encoding") {
		t.Fatalf("reason = %q", result.Reason)
	}
}

// TestPreviewBodyDeclaredLegacyCharsets covers the declared charsets that used to
// be decoded with GB18030 regardless of the label, producing mojibake.
func TestPreviewBodyDeclaredLegacyCharsets(t *testing.T) {
	cases := []struct {
		name        string
		text        string
		encoder     transform.Transformer
		charset     string
		contentType string
	}{
		{
			name:        "shift_jis",
			text:        "日本語のテキストです",
			encoder:     japanese.ShiftJIS.NewEncoder(),
			charset:     "shift_jis",
			contentType: "text/html; charset=shift_jis",
		},
		{
			name:        "euc-jp",
			text:        "日本語のテキストです",
			encoder:     japanese.EUCJP.NewEncoder(),
			charset:     "euc-jp",
			contentType: "text/html; charset=euc-jp",
		},
		{
			name:        "euc-kr",
			text:        "한국어 텍스트입니다",
			encoder:     korean.EUCKR.NewEncoder(),
			charset:     "euc-kr",
			contentType: "text/html; charset=euc-kr",
		},
		{
			name:        "big5",
			text:        "繁體中文測試文字",
			encoder:     traditionalchinese.Big5.NewEncoder(),
			charset:     "big5",
			contentType: "text/html; charset=big5",
		},
		{
			name:        "latin-1",
			text:        "café naïve résumé",
			encoder:     charmap.ISO8859_1.NewEncoder(),
			charset:     "iso-8859-1",
			contentType: "text/plain; charset=iso-8859-1",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			raw := encodeWith(t, tc.text, tc.encoder)
			result := previewBody(raw, "", tc.contentType, 8192)
			if result.Kind != bodyKindText {
				t.Fatalf("kind = %q, reason %q", result.Kind, result.Reason)
			}
			if result.Charset != tc.charset {
				t.Fatalf("charset = %q, want %q", result.Charset, tc.charset)
			}
			if result.Text != tc.text {
				t.Fatalf("text = %q, want %q", result.Text, tc.text)
			}
		})
	}
}

// TestPreviewBodyDeclaredCharsetCutMidRune tolerates the proxy's MaxBodyBytes
// cutting a multi-byte character: the body is still text, just one character short.
func TestPreviewBodyDeclaredCharsetCutMidRune(t *testing.T) {
	raw := encodeWith(t, strings.Repeat("简体中文测试文本", 200), simplifiedchinese.GBK.NewEncoder())
	result := previewBody(raw[:len(raw)-1], "", "text/html; charset=gbk", 8192)
	if result.Kind != bodyKindText {
		t.Fatalf("kind = %q, want text", result.Kind)
	}
	if !strings.HasPrefix(result.Text, "简体中文测试文本") {
		t.Fatalf("text = %q", headRunes(result.Text, 12))
	}
}

// TestPreviewBodyUTF16WithoutBOM covers UTF-16 text that carries no BOM and no
// charset parameter. NUL bytes are valid UTF-8, so this used to come back as text
// with a NUL between every character.
func TestPreviewBodyUTF16WithoutBOM(t *testing.T) {
	le := []byte{0x48, 0x00, 0x65, 0x00, 0x6c, 0x00, 0x6c, 0x00, 0x6f, 0x00}
	result := previewBody(le, "", "text/plain", 8192)
	if result.Charset != "utf-16le" {
		t.Fatalf("charset = %q, want utf-16le", result.Charset)
	}
	if result.Text != "Hello" {
		t.Fatalf("text = %q, want Hello", result.Text)
	}

	be := []byte{0x00, 0x48, 0x00, 0x65, 0x00, 0x6c, 0x00, 0x6c, 0x00, 0x6f}
	result = previewBody(be, "", "text/plain", 8192)
	if result.Charset != "utf-16be" {
		t.Fatalf("charset = %q, want utf-16be", result.Charset)
	}
	if result.Text != "Hello" {
		t.Fatalf("text = %q, want Hello", result.Text)
	}
}

// TestPreviewBodyFormDecoded covers the request body every login form sends: it
// used to be shown percent-encoded, which is unreadable for a Chinese value.
func TestPreviewBodyFormDecoded(t *testing.T) {
	raw := []byte("user=%E5%BC%A0%E4%B8%89&pass=a%26b&note=hello+world")
	result := previewBody(raw, "", "application/x-www-form-urlencoded", 8192)
	if result.Kind != bodyKindForm {
		t.Fatalf("kind = %q, want form", result.Kind)
	}
	if result.Fields != 3 {
		t.Fatalf("fields = %d, want 3", result.Fields)
	}
	for _, want := range []string{"user = 张三", "pass = a&b", "note = hello world"} {
		if !strings.Contains(result.Text, want) {
			t.Fatalf("form text %q is missing %q", result.Text, want)
		}
	}
}

// TestPreviewBodyFormLeavesJSONAlone guards the ordering: only a form content type
// takes the form path.
func TestPreviewBodyFormLeavesJSONAlone(t *testing.T) {
	result := previewBody([]byte(`{"a":"b%20c"}`), "", "application/json", 8192)
	if result.Kind != bodyKindJSON {
		t.Fatalf("kind = %q, want json", result.Kind)
	}
	if !strings.Contains(result.Text, "b%20c") {
		t.Fatalf("JSON value was percent-decoded: %q", result.Text)
	}
}

// TestPreviewBodyDeflatePeekDoesNotBufferAll pins the deflate fix: detecting the
// zlib wrapper must not read the whole stream into memory first.
func TestPreviewBodyDeflatePeekDoesNotBufferAll(t *testing.T) {
	// A raw deflate stream of a payload larger than the preview budget must still
	// decode to exactly the budget.
	payload := []byte(strings.Repeat("deflate payload ", 4000))
	var raw bytes.Buffer
	writer, err := flate.NewWriter(&raw, flate.DefaultCompression)
	if err != nil {
		t.Fatalf("raw deflate writer: %v", err)
	}
	if _, err := writer.Write(payload); err != nil {
		t.Fatalf("write: %v", err)
	}
	if err := writer.Close(); err != nil {
		t.Fatalf("close: %v", err)
	}
	result := previewBody(raw.Bytes(), "deflate", "text/plain", 1024)
	if result.Kind != bodyKindText {
		t.Fatalf("kind = %q, reason %q", result.Kind, result.Reason)
	}
	if len(result.Text) > 1024+len("\n… (truncated)") {
		t.Fatalf("preview kept %d bytes for a 1024 budget", len(result.Text))
	}
	if !strings.HasPrefix(result.Text, "deflate payload") {
		t.Fatalf("text = %q", headRunes(result.Text, 20))
	}
}

// headRunes returns at most n runes, so a failure message never splits a character.
func headRunes(s string, n int) string {
	runes := []rune(s)
	if len(runes) <= n {
		return s
	}
	return string(runes[:n])
}
