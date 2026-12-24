package main

// Body previews for the capture UI.
//
// A captured body is stored exactly as it crossed the wire: the proxy sets
// DisableCompression on the origin transport (serve.go), so a response keeps the
// Content-Encoding the origin chose (gzip, br, zstd, ...) and the body file holds
// compressed bytes. Reading such a file as text produces mojibake, which is what
// the pages used to do. This file turns those bytes into something a person can
// read: decompress by the recorded Content-Encoding, decode the charset, pretty
// print JSON, and fall back to a hex dump for genuinely binary payloads.
//
// Everything here is a pure function over bytes plus a thin file reader, so it is
// tested on the host (bodypreview_test.go) and shipped in the same c-shared
// library the rest of the proxy uses.

import (
	"bufio"
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"sort"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/andybalholm/brotli"
	"github.com/klauspost/compress/zstd"
	"golang.org/x/text/encoding/charmap"
	"golang.org/x/text/encoding/japanese"
	"golang.org/x/text/encoding/korean"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
	"golang.org/x/text/transform"
)

const (
	// bodyPreviewDefaultBytes is the byte budget when the caller asks for none.
	bodyPreviewDefaultBytes = 8192
	// bodyPreviewMaxBytes bounds what a page may ask for; the preview crosses
	// the N-API boundary as one JSON string, so it must stay small.
	bodyPreviewMaxBytes = 512 << 10
	// bodyPreviewReadCap bounds how much of a body file is read. Bodies are
	// already truncated to Config.MaxBodyBytes (1 MiB by default) by the proxy.
	bodyPreviewReadCap = 8 << 20
	// decompressedCap bounds the inflated size so a zip bomb cannot exhaust the
	// UI process; anything beyond it is reported as truncated.
	decompressedCap = 16 << 20
	// formFieldLimit bounds how many form fields a preview lists.
	formFieldLimit = 200
)

// bodyPreviewKind values, mirrored by the ArkTS BodyPreview class.
const (
	bodyKindEmpty  = "empty"  // no body file, or a zero-byte one
	bodyKindText   = "text"   // decoded text
	bodyKindJSON   = "json"   // decoded text, pretty printed
	bodyKindForm   = "form"   // application/x-www-form-urlencoded, one field per line
	bodyKindBinary = "binary" // hex dump
	bodyKindError  = "error"  // file missing/unreadable or undecodable
)

// errUnsupportedEncoding separates "this build cannot unwrap that wrapper" from
// "the wrapper is supported but these bytes are not that wrapper". The first is a
// real error; the second means the recorded header disagrees with the body, which
// is worth showing as text rather than refusing to preview it.
var errUnsupportedEncoding = errors.New("unsupported content-encoding")

// bodyPreviewRequest is the JSON document the ArkTS side sends.
type bodyPreviewRequest struct {
	Path        string `json:"path"`
	Encoding    string `json:"encoding"`
	ContentType string `json:"contentType"`
	MaxBytes    int    `json:"maxBytes"`
}

// bodyPreviewResult is the JSON document the ArkTS side receives. Reason is a
// technical detail (an error string or an unsupported encoding token); the page
// turns Kind/Reason into its own wording.
type bodyPreviewResult struct {
	OK        bool   `json:"ok"`
	Kind      string `json:"kind"`
	Encoding  string `json:"encoding"`
	Charset   string `json:"charset"`
	Text      string `json:"text"`
	Reason    string `json:"reason,omitempty"`
	BytesIn   int64  `json:"bytesIn"`
	BytesOut  int64  `json:"bytesOut"`
	Truncated bool   `json:"truncated"`
	Partial   bool   `json:"partial"`
	// EncodingMismatch means the body was shown as-is because it is not
	// actually wrapped in the Content-Encoding the headers claim.
	EncodingMismatch bool `json:"encodingMismatch,omitempty"`
	// Fields counts the form fields a bodyKindForm preview lists.
	Fields int `json:"fields,omitempty"`
	// Decoded holds non-destructive previews of embedded Base64 JSON or JWT
	// payloads discovered inside the formatted body.
	Decoded []string `json:"decoded,omitempty"`
}

// errPreviewLimit stops the copy once the caller's budget is spent. It is not a
// failure: the bytes already collected are the preview.
var errPreviewLimit = errors.New("preview limit reached")

// capWriter collects at most limit bytes and reports whether more were offered.
type capWriter struct {
	buf   []byte
	limit int
	hit   bool
}

func (w *capWriter) Write(p []byte) (int, error) {
	room := w.limit - len(w.buf)
	if room <= 0 {
		w.hit = true
		return 0, errPreviewLimit
	}
	if len(p) > room {
		w.buf = append(w.buf, p[:room]...)
		w.hit = true
		return room, errPreviewLimit
	}
	w.buf = append(w.buf, p...)
	return len(p), nil
}

// encodingChain splits a Content-Encoding header into its tokens, in the order
// they were applied. `gzip, br` means gzip first, then br.
func encodingChain(header string) []string {
	parts := strings.Split(header, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		token := strings.ToLower(strings.TrimSpace(part))
		if token == "" || token == "identity" || token == "none" {
			continue
		}
		out = append(out, token)
	}
	return out
}

// sniffEncoding recognises the framings that carry a magic number, so a body
// whose header went missing (or a record written before the header was kept)
// still decodes.
func sniffEncoding(raw []byte) string {
	switch {
	case len(raw) >= 2 && raw[0] == 0x1f && raw[1] == 0x8b:
		return "gzip"
	case len(raw) >= 4 && raw[0] == 0x28 && raw[1] == 0xb5 && raw[2] == 0x2f && raw[3] == 0xfd:
		return "zstd"
	}
	return ""
}

// looksLikeZlibHeader reports whether the two leading bytes are a zlib wrapper
// (RFC 1950: CMF/FLG with a 31-divisible check value) rather than a raw deflate
// stream.
func looksLikeZlibHeader(head []byte) bool {
	return len(head) >= 2 && head[0]&0x0f == 8 && (uint16(head[0])<<8|uint16(head[1]))%31 == 0
}

// decoderFor wraps src in the decoder for one Content-Encoding token.
func decoderFor(token string, src io.Reader) (io.Reader, func(), error) {
	switch token {
	case "gzip", "x-gzip":
		r, err := gzip.NewReader(src)
		if err != nil {
			return nil, func() {}, err
		}
		return r, func() { _ = r.Close() }, nil
	case "deflate":
		// `deflate` is zlib-wrapped by the spec but plenty of servers send the
		// raw stream, so pick by the zlib header checksum. Peek two bytes
		// instead of buffering the whole (possibly 16 MiB) payload.
		buffered := bufio.NewReader(src)
		head, err := buffered.Peek(2)
		if err != nil && len(head) == 0 {
			return nil, func() {}, err
		}
		if looksLikeZlibHeader(head) {
			r, zerr := zlib.NewReader(buffered)
			if zerr != nil {
				return nil, func() {}, zerr
			}
			return r, func() { _ = r.Close() }, nil
		}
		r := flate.NewReader(buffered)
		return r, func() { _ = r.Close() }, nil
	case "br":
		return brotli.NewReader(src), func() {}, nil
	case "zstd":
		r, err := zstd.NewReader(src, zstd.WithDecoderConcurrency(1))
		if err != nil {
			return nil, func() {}, err
		}
		return r, func() { r.Close() }, nil
	}
	return nil, func() {}, fmt.Errorf("%w: %s", errUnsupportedEncoding, token)
}

// decompress applies the recorded chain (last token first, because that is the
// order the origin applied them) and returns at most limit bytes.
//
// A stream cut short by the proxy's MaxBodyBytes is the normal case for large
// responses: whatever decoded before the error is kept and reported as partial,
// which is far more useful than an empty preview.
func decompress(raw []byte, chain []string, limit int) (out []byte, applied []string, truncated, partial bool, err error) {
	src := io.Reader(bytes.NewReader(raw))
	closers := make([]func(), 0, len(chain))
	defer func() {
		for i := len(closers) - 1; i >= 0; i-- {
			closers[i]()
		}
	}()
	for i := len(chain) - 1; i >= 0; i-- {
		token := chain[i]
		next, closeFn, decErr := decoderFor(token, src)
		if decErr != nil {
			if len(out) > 0 {
				return out, applied, truncated, true, nil
			}
			return nil, applied, false, false, decErr
		}
		src = next
		closers = append(closers, closeFn)
		applied = append(applied, token)
	}
	collector := &capWriter{limit: limit}
	_, copyErr := io.Copy(collector, src)
	out = collector.buf
	truncated = collector.hit
	if copyErr != nil && !errors.Is(copyErr, errPreviewLimit) {
		if len(out) == 0 {
			return nil, applied, truncated, false, copyErr
		}
		partial = true
	}
	return out, applied, truncated, partial, nil
}

// charsetOf reads the charset parameter of a Content-Type header.
func charsetOf(contentType string) string {
	lower := strings.ToLower(contentType)
	idx := strings.Index(lower, "charset=")
	if idx < 0 {
		return ""
	}
	value := strings.TrimSpace(contentType[idx+len("charset="):])
	if cut := strings.IndexAny(value, ";,"); cut >= 0 {
		value = value[:cut]
	}
	return strings.ToLower(strings.Trim(strings.TrimSpace(value), `"'`))
}

// charsetAliases maps the spellings servers actually send onto the decoders this
// build carries. Declared labels win: guessing a decoder for undeclared bytes can
// only ever be a heuristic, but a declared label is the origin telling us the
// answer.
var charsetAliases = map[string]string{
	"utf8":              "utf-8",
	"utf-8":             "utf-8",
	"utf16":             "utf-16le",
	"utf-16":            "utf-16le",
	"utf-16le":          "utf-16le",
	"utf-16be":          "utf-16be",
	"gbk":               "gb18030",
	"gb2312":            "gb18030",
	"gb_2312-80":        "gb18030",
	"gb18030":           "gb18030",
	"x-gbk":             "gb18030",
	"cp936":             "gb18030",
	"big5":              "big5",
	"big5-hkscs":        "big5",
	"cp950":             "big5",
	"shift_jis":         "shift_jis",
	"shift-jis":         "shift_jis",
	"sjis":              "shift_jis",
	"x-sjis":            "shift_jis",
	"cp932":             "shift_jis",
	"windows-31j":       "shift_jis",
	"euc-jp":            "euc-jp",
	"eucjp":             "euc-jp",
	"euc-kr":            "euc-kr",
	"euckr":             "euc-kr",
	"ks_c_5601-1987":    "euc-kr",
	"cp949":             "euc-kr",
	"iso-8859-1":        "iso-8859-1",
	"iso8859-1":         "iso-8859-1",
	"latin1":            "iso-8859-1",
	"latin-1":           "iso-8859-1",
	"windows-1252":      "windows-1252",
	"cp1252":            "windows-1252",
	"us-ascii":          "utf-8",
	"ascii":             "utf-8",
	"unicode-1-1-utf-8": "utf-8",
}

// decoderForCharset returns the transformer for one canonical charset name.
func decoderForCharset(name string) (transform.Transformer, bool) {
	switch name {
	case "gb18030":
		return simplifiedchinese.GB18030.NewDecoder(), true
	case "big5":
		return traditionalchinese.Big5.NewDecoder(), true
	case "shift_jis":
		return japanese.ShiftJIS.NewDecoder(), true
	case "euc-jp":
		return japanese.EUCJP.NewDecoder(), true
	case "euc-kr":
		return korean.EUCKR.NewDecoder(), true
	case "iso-8859-1":
		return charmap.ISO8859_1.NewDecoder(), true
	case "windows-1252":
		return charmap.Windows1252.NewDecoder(), true
	}
	return nil, false
}

// looksLikeUTF16 reports the byte order of a BOM-less UTF-16 payload. Text in
// UTF-16 has a NUL in every other byte for the whole ASCII range, which is what
// distinguishes it from UTF-8 and from binary data.
func looksLikeUTF16(raw []byte) (string, bool) {
	sample := raw
	if len(sample) > 512 {
		sample = sample[:512]
	}
	if len(sample) < 4 {
		return "", false
	}
	evenNul, oddNul := 0, 0
	for i := 0; i+1 < len(sample); i += 2 {
		if sample[i] == 0 {
			evenNul++
		}
		if sample[i+1] == 0 {
			oddNul++
		}
	}
	pairs := len(sample) / 2
	// Latin-heavy UTF-16LE puts the NUL in the high byte (odd index); BE puts it
	// in the low byte (even index). Require a clear majority so ordinary binary
	// data with a stray NUL is not mistaken for text.
	if oddNul*10 >= pairs*6 && evenNul*10 < pairs {
		return "utf-16le", true
	}
	if evenNul*10 >= pairs*6 && oddNul*10 < pairs {
		return "utf-16be", true
	}
	return "", false
}

// trimIncompleteUTF8Tail drops a UTF-8 sequence that the byte budget cut in half.
// Without it a body whose last rune straddles the limit fails utf8.Valid and the
// whole preview degrades to a hex dump — which is what a gzip response over 8 KiB
// used to do, since cutting a compressed stream almost always lands mid-rune.
func trimIncompleteUTF8Tail(raw []byte) ([]byte, bool) {
	if utf8.Valid(raw) {
		return raw, true
	}
	for drop := 1; drop <= utf8.UTFMax-1 && drop < len(raw); drop++ {
		candidate := raw[:len(raw)-drop]
		if utf8.Valid(candidate) {
			return candidate, true
		}
	}
	return raw, false
}

// decodeText turns body bytes into text when the payload is textual.
//
// It reports the charset it used and, when the bytes are not text at all, ok is
// false so the caller falls back to a hex dump.
func decodeText(raw []byte, contentType string) (text string, charset string, ok bool) {
	declared := charsetOf(contentType)
	// A BOM wins over the header: it is what the origin actually wrote.
	switch {
	case bytes.HasPrefix(raw, []byte{0xef, 0xbb, 0xbf}):
		raw = raw[3:]
		declared = "utf-8"
	case bytes.HasPrefix(raw, []byte{0xff, 0xfe}):
		return decodeUTF16(raw[2:], true), "utf-16le", true
	case bytes.HasPrefix(raw, []byte{0xfe, 0xff}):
		return decodeUTF16(raw[2:], false), "utf-16be", true
	}
	canonical := charsetAliases[declared]
	switch canonical {
	case "utf-16le":
		return decodeUTF16(raw, true), "utf-16le", true
	case "utf-16be":
		return decodeUTF16(raw, false), "utf-16be", true
	}
	if canonical != "" && canonical != "utf-8" {
		if decoder, found := decoderForCharset(canonical); found {
			if out, err := transcode(raw, decoder); err == nil {
				return out, canonical, true
			}
			// The declared charset does not fit the bytes. Fall through to
			// detection instead of showing a hex dump: a mislabelled body is
			// still far more readable as text.
		}
	}
	// BOM-less UTF-16 has to be recognised before the UTF-8 path: NUL is itself
	// valid UTF-8, so `utf8.Valid` accepts a UTF-16 body and would hand back text
	// with a NUL between every character. Every ASCII character leaves that NUL
	// in one byte lane, which is what makes the two orders distinguishable.
	if order, isUTF16 := looksLikeUTF16(raw); isUTF16 {
		return decodeUTF16(raw, order == "utf-16le"), order, true
	}
	if trimmed, valid := trimIncompleteUTF8Tail(raw); valid && looksLikeText(trimmed) {
		return string(trimmed), "utf-8", true
	}
	// Undeclared non-UTF-8: only trust a legacy decoder when the payload looks
	// like text (no control bytes) and the result is itself free of U+FFFD.
	if looksLikeText(raw) {
		if out, err := transcode(raw, simplifiedchinese.GB18030.NewDecoder()); err == nil && !strings.ContainsRune(out, '\uFFFD') {
			return out, "gb18030", true
		}
	}
	return "", "", false
}

// transcode runs raw through one legacy decoder and reports whether the payload
// was consumed. A trailing partial character — the proxy's MaxBodyBytes can cut
// a multi-byte sequence — is tolerated, because dropping the last character is
// much better than refusing the whole body.
func transcode(raw []byte, decoder transform.Transformer) (string, error) {
	out, n, err := transform.Bytes(decoder, raw)
	if err != nil {
		return "", err
	}
	if n < len(raw)-3 {
		return "", fmt.Errorf("incomplete %d of %d bytes", n, len(raw))
	}
	return string(out), nil
}

func decodeUTF16(raw []byte, littleEndian bool) string {
	units := make([]uint16, 0, len(raw)/2)
	for i := 0; i+1 < len(raw); i += 2 {
		if littleEndian {
			units = append(units, uint16(raw[i])|uint16(raw[i+1])<<8)
		} else {
			units = append(units, uint16(raw[i])<<8|uint16(raw[i+1]))
		}
	}
	return string(utf16.Decode(units))
}

// looksLikeText rejects payloads whose first bytes are mostly control codes,
// which is what compressed or binary data looks like.
func looksLikeText(raw []byte) bool {
	sample := raw
	if len(sample) > 512 {
		sample = sample[:512]
	}
	if len(sample) == 0 {
		return false
	}
	control := 0
	for _, b := range sample {
		if b == 0 {
			return false
		}
		if b < 0x09 || (b > 0x0d && b < 0x20) {
			control++
		}
	}
	return control*20 < len(sample)
}

// prettyJSON indents a JSON document. It returns the input unchanged when the
// payload is not JSON, so a JSON-looking Content-Type cannot break the preview.
func prettyJSON(text string) (string, bool) {
	trimmed := strings.TrimSpace(text)
	if !looksLikeJSON(trimmed) {
		return text, false
	}
	if json.Valid([]byte(trimmed)) {
		var out bytes.Buffer
		if err := json.Indent(&out, []byte(trimmed), "", "  "); err == nil {
			return unescapePrintableJSONUnicode(out.String()), true
		}
		return text, false
	}
	if ndjson, ok := prettyNDJSON(trimmed); ok {
		return ndjson, true
	}
	// A body cut by MaxBodyBytes or by the preview budget is no longer valid
	// JSON, but its structure is still what makes it readable. Indent it
	// leniently rather than collapsing the whole document onto one line.
	return unescapePrintableJSONUnicode(indentLooseJSON(trimmed)), true
}

// looksLikeJSON reports whether a document opens like a JSON object or array.
func looksLikeJSON(trimmed string) bool {
	return len(trimmed) > 0 && (trimmed[0] == '{' || trimmed[0] == '[')
}

// indentLooseJSON indents JSON without validating it: a truncated document keeps
// its line breaks and nesting, which is the point of the preview.
func indentLooseJSON(text string) string {
	var builder strings.Builder
	builder.Grow(len(text) + len(text)/4)
	depth := 0
	inString := false
	escaped := false
	pendingIndent := false
	flushIndent := func() {
		if !pendingIndent {
			return
		}
		builder.WriteByte('\n')
		for i := 0; i < depth; i++ {
			builder.WriteString("  ")
		}
		pendingIndent = false
	}
	for i := 0; i < len(text); i++ {
		c := text[i]
		if inString {
			builder.WriteByte(c)
			switch {
			case escaped:
				escaped = false
			case c == '\\':
				escaped = true
			case c == '"':
				inString = false
			}
			continue
		}
		switch c {
		case '"':
			flushIndent()
			inString = true
			builder.WriteByte(c)
		case '{', '[':
			builder.WriteByte(c)
			depth++
			pendingIndent = true
		case '}', ']':
			if depth > 0 {
				depth--
			}
			flushIndent()
			builder.WriteByte(c)
		case ',':
			builder.WriteByte(c)
			pendingIndent = true
		case ':':
			builder.WriteString(": ")
		case ' ', '\t', '\n', '\r':
			// Collapse the original whitespace; indentation is regenerated.
		default:
			flushIndent()
			builder.WriteByte(c)
		}
	}
	return builder.String()
}

// decodeForm renders an application/x-www-form-urlencoded body as one
// `key = value` line per field. Percent escapes and `+` are decoded, so a Chinese
// query string reads as text instead of as `%E5%BC%A0%E4%B8%89`.
func decodeForm(text string) (string, int, bool) {
	values, err := url.ParseQuery(strings.TrimSpace(text))
	if err != nil && len(values) == 0 {
		return "", 0, false
	}
	if len(values) == 0 {
		return "", 0, false
	}
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	var builder strings.Builder
	count := 0
	for _, key := range keys {
		for _, value := range values[key] {
			if count >= formFieldLimit {
				builder.WriteString("… (更多字段已省略)\n")
				return builder.String(), count, true
			}
			if count > 0 {
				builder.WriteByte('\n')
			}
			builder.WriteString(key)
			builder.WriteString(" = ")
			trimmedVal := strings.TrimSpace(value)
			if looksLikeJSON(trimmedVal) {
				if pretty, isJSON := prettyJSON(trimmedVal); isJSON {
					builder.WriteString(pretty)
					count++
					continue
				}
			}
			builder.WriteString(value)
			count++
		}
	}
	return builder.String(), count, true
}

// hexDump renders binary payloads as offset/hex/ascii lines, bounded by limit.
func hexDump(raw []byte, limit int) string {
	var builder strings.Builder
	perLine := 16
	lines := (len(raw) + perLine - 1) / perLine
	for line := 0; line < lines; line++ {
		start := line * perLine
		end := start + perLine
		if end > len(raw) {
			end = len(raw)
		}
		chunk := raw[start:end]
		fmt.Fprintf(&builder, "%08x  ", start)
		hexPart := make([]byte, 0, perLine*3)
		hexPart = hex.AppendEncode(hexPart, chunk)
		for i := 0; i < perLine; i++ {
			if i*2 < len(hexPart) {
				builder.WriteString(string(hexPart[i*2 : i*2+2]))
			} else {
				builder.WriteString("  ")
			}
			builder.WriteByte(' ')
		}
		builder.WriteString(" |")
		for _, b := range chunk {
			if b >= 0x20 && b < 0x7f {
				builder.WriteByte(b)
			} else {
				builder.WriteByte('.')
			}
		}
		builder.WriteString("|\n")
		if builder.Len() >= limit {
			break
		}
	}
	out := builder.String()
	if len(out) > limit {
		out = trimToRune(out, limit)
	}
	return out
}

// trimToRune cuts s to at most limit bytes without splitting a UTF-8 sequence.
func trimToRune(s string, limit int) string {
	if len(s) <= limit {
		return s
	}
	cut := limit
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut]
}

// previewBody is the whole pipeline over one body's bytes.
func previewBody(raw []byte, encoding, contentType string, maxBytes int) bodyPreviewResult {
	if maxBytes <= 0 {
		maxBytes = bodyPreviewDefaultBytes
	}
	if maxBytes > bodyPreviewMaxBytes {
		maxBytes = bodyPreviewMaxBytes
	}
	result := bodyPreviewResult{OK: true, BytesIn: int64(len(raw))}
	if len(raw) == 0 {
		result.Kind = bodyKindEmpty
		return result
	}

	chain := encodingChain(encoding)
	if len(chain) == 0 {
		if sniffed := sniffEncoding(raw); sniffed != "" {
			chain = []string{sniffed}
		}
	}
	body := raw
	if len(chain) > 0 {
		out, applied, truncated, partial, err := decompress(raw, chain, maxBytes)
		if err != nil {
			if errors.Is(err, errUnsupportedEncoding) {
				result.Kind = bodyKindError
				result.Encoding = strings.Join(chain, ",")
				result.Reason = err.Error()
				return result
			}
			// The wrapper is supported but these bytes are not wrapped in it:
			// a header/body disagreement. Preview the raw bytes instead of
			// failing, and say so.
			result.EncodingMismatch = true
		} else {
			body = out
			result.Encoding = strings.Join(applied, ",")
			result.Truncated = truncated
			result.Partial = partial
		}
	}
	result.BytesOut = int64(len(body))
	if len(body) == 0 {
		result.Kind = bodyKindEmpty
		return result
	}

	if decoded, count, ok := decodeMultipart(body, contentType); ok {
		result.Kind = bodyKindMultipart
		result.Charset = "utf-8"
		result.Fields = count
		result.Decoded = extractDecodedPayloads(decoded)
		if len(decoded) > maxBytes {
			decoded = trimToRune(decoded, maxBytes) + "\n… (truncated)"
			result.Truncated = true
		}
		result.Text = decoded
		return result
	}
	if isProtobufContentType(contentType) {
		if decoded, count, ok := decodeProtobuf(body, contentType); ok {
			result.Kind = bodyKindProtobuf
			result.Fields = count
			if len(decoded) > maxBytes {
				decoded = trimToRune(decoded, maxBytes) + "\n… (truncated)"
				result.Truncated = true
			}
			result.Text = decoded
			return result
		}
	}

	if binReason := identifyBinaryFormat(body); binReason != "" {
		result.Kind = bodyKindBinary
		result.Charset = ""
		result.Reason = binReason
		result.Text = hexDump(body, maxBytes)
		return result
	}

	text, charset, ok := decodeText(body, contentType)
	if !ok {
		result.Kind = bodyKindBinary
		result.Charset = ""
		result.Text = hexDump(body, maxBytes)
		return result
	}
	result.Charset = charset

	// Unwrap whole-body Base64 payloads carrying compressed streams (e.g.
	// `H4sI...` = Base64-encoded gzip, very common in mobile telemetry SDKs)
	// or raw JSON/XML before falling back to plain text.
	if unwrapped, b64Enc, truncated, partial, ok := unwrapBase64Body(text, maxBytes); ok {
		if result.Encoding == "" {
			result.Encoding = b64Enc
		} else {
			result.Encoding = result.Encoding + "," + b64Enc
		}
		result.BytesOut = int64(len(unwrapped))
		result.Truncated = result.Truncated || truncated
		result.Partial = result.Partial || partial
		if innerText, innerCharset, innerOK := decodeText(unwrapped, contentType); innerOK {
			text = innerText
			result.Charset = innerCharset
		} else if binReason := identifyBinaryFormat(unwrapped); binReason != "" {
			result.Kind = bodyKindBinary
			result.Charset = ""
			result.Reason = binReason
			result.Text = hexDump(unwrapped, maxBytes)
			return result
		}
	}

	lowerCT := strings.ToLower(contentType)
	if strings.Contains(lowerCT, "application/x-www-form-urlencoded") || looksLikeFormEncoded(text) {
		if decoded, count, isForm := decodeForm(text); isForm {
			result.Kind = bodyKindForm
			result.Fields = count
			result.Decoded = extractDecodedPayloads(decoded)
			text = decoded
			if len(text) > maxBytes {
				text = trimToRune(text, maxBytes) + "\n… (truncated)"
				result.Truncated = true
			}
			result.Text = text
			return result
		}
	}
	kind := bodyKindText
	if strings.Contains(lowerCT, "text/event-stream") {
		text = prettySSE(text)
	} else if pretty, isJSON := prettyJSON(text); isJSON {
		text = pretty
		kind = bodyKindJSON
	} else if pretty, isURLJSON := decodeURLEncodedJSON(text); isURLJSON {
		text = pretty
		kind = bodyKindJSON
	} else if pretty, isJSONP := prettyJSONP(text); isJSONP {
		text = pretty
		kind = bodyKindJSON
	} else if isXMLContent(contentType, strings.TrimSpace(text)) {
		if pretty, isXML := prettyXML(text); isXML {
			text = pretty
			kind = bodyKindXML
		}
	}
	result.Decoded = extractDecodedPayloads(text)
	if len(text) > maxBytes {
		text = trimToRune(text, maxBytes) + "\n… (truncated)"
		result.Truncated = true
	}
	result.Kind = kind
	result.Text = text
	return result
}

// previewBodyFile reads a captured body file and previews it. A missing file is
// an empty preview, because the retention policy may have pruned it.
func previewBodyFile(path, encoding, contentType string, maxBytes int) bodyPreviewResult {
	if strings.TrimSpace(path) == "" {
		return bodyPreviewResult{OK: true, Kind: bodyKindEmpty}
	}
	info, err := os.Stat(path)
	if err != nil {
		return bodyPreviewResult{OK: false, Kind: bodyKindError, Reason: "file unavailable"}
	}
	file, err := os.Open(path)
	if err != nil {
		return bodyPreviewResult{OK: false, Kind: bodyKindError, Reason: "file unreadable"}
	}
	defer func() { _ = file.Close() }()
	limit := info.Size()
	if limit > bodyPreviewReadCap {
		limit = bodyPreviewReadCap
	}
	raw, err := io.ReadAll(io.LimitReader(file, limit))
	if err != nil {
		return bodyPreviewResult{OK: false, Kind: bodyKindError, Reason: "read failed"}
	}
	result := previewBody(raw, encoding, contentType, maxBytes)
	if info.Size() > limit {
		result.Truncated = true
	}
	return result
}

// previewBodyJSON is the C entry point's body: a JSON request in, JSON out.
func previewBodyJSON(request string) string {
	var req bodyPreviewRequest
	if err := json.Unmarshal([]byte(request), &req); err != nil {
		payload, _ := json.Marshal(bodyPreviewResult{Kind: bodyKindError, Reason: "bad request: " + err.Error()})
		return string(payload)
	}
	result := previewBodyFile(req.Path, req.Encoding, req.ContentType, req.MaxBytes)
	payload, err := json.Marshal(result)
	if err != nil {
		return `{"ok":false,"kind":"error","reason":"encode failed"}`
	}
	return string(payload)
}
