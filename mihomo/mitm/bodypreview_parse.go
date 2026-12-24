package main

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"mime"
	"mime/multipart"
	"net/url"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

const (
	bodyKindMultipart = "multipart" // multipart/form-data fields & file parts
	bodyKindProtobuf  = "protobuf"  // protobuf / gRPC wire-format fields
	bodyKindXML       = "xml"       // XML document, indented

	multipartPartLimit    = 100
	multipartInlineBytes  = 512
	protobufMaxDepth      = 6
	protobufMaxFields     = 200
	protobufMaxStringShow = 240
)

// decodeMultipart parses a multipart/form-data body using the boundary in
// Content-Type and renders each part as a readable line (form value or file
// summary with inline preview for small textual uploads).
func decodeMultipart(raw []byte, contentType string) (string, int, bool) {
	mediaType, params, err := mime.ParseMediaType(contentType)
	if err != nil || !strings.HasPrefix(strings.ToLower(mediaType), "multipart/") {
		return "", 0, false
	}
	boundary := params["boundary"]
	if boundary == "" {
		return "", 0, false
	}
	reader := multipart.NewReader(bytes.NewReader(raw), boundary)
	var builder strings.Builder
	count := 0
	for {
		part, err := reader.NextPart()
		if err == io.EOF {
			break
		}
		if err != nil {
			if count == 0 {
				return "", 0, false
			}
			builder.WriteString("\n… (multipart 流不完整)")
			break
		}
		if count >= multipartPartLimit {
			_ = part.Close()
			builder.WriteString("\n… (更多分段已省略)")
			break
		}
		data, _ := io.ReadAll(io.LimitReader(part, 64<<10))
		name := part.FormName()
		if name == "" {
			name = fmt.Sprintf("part#%d", count+1)
		}
		filename := part.FileName()
		partCT := part.Header.Get("Content-Type")
		_ = part.Close()

		if count > 0 {
			builder.WriteByte('\n')
		}
		count++
		if filename != "" {
			if partCT == "" {
				partCT = "application/octet-stream"
			}
			fmt.Fprintf(&builder, "%s = [文件 %s · %s · %d B]", name, filename, partCT, len(data))
			if len(data) > 0 && len(data) <= multipartInlineBytes && utf8.Valid(data) && looksLikeText(data) {
				snippet := strings.TrimSpace(string(data))
				if snippet != "" {
					builder.WriteString("\n  ")
					builder.WriteString(strings.ReplaceAll(snippet, "\n", "\n  "))
				}
			}
			continue
		}
		if utf8.Valid(data) && (len(data) == 0 || looksLikeText(data)) {
			value := string(data)
			if len(value) > multipartInlineBytes {
				value = trimToRune(value, multipartInlineBytes) + "…"
			}
			fmt.Fprintf(&builder, "%s = %s", name, value)
		} else {
			fmt.Fprintf(&builder, "%s = [二进制 · %d B]", name, len(data))
		}
	}
	if count == 0 {
		return "", 0, false
	}
	return builder.String(), count, true
}

// isProtobufContentType reports whether Content-Type declares Protobuf or gRPC.
func isProtobufContentType(contentType string) bool {
	lower := strings.ToLower(contentType)
	return strings.Contains(lower, "protobuf") || strings.Contains(lower, "application/grpc")
}

// decodeProtobuf decodes a schema-less Protobuf or gRPC (length-prefixed)
// payload into indented `field N (wireType): value` lines. Returns ok=false if
// the bytes do not parse cleanly as wire-format fields so callers fall back to
// a hex dump instead of showing garbage.
func decodeProtobuf(raw []byte, contentType string) (string, int, bool) {
	payload := raw
	grpcHeader := ""
	if strings.Contains(strings.ToLower(contentType), "application/grpc") && len(raw) >= 5 {
		compressed := raw[0]
		frameLen := binary.BigEndian.Uint32(raw[1:5])
		if compressed <= 1 && int(frameLen) <= len(raw)-5 && frameLen > 0 {
			frame := raw[5 : 5+frameLen]
			if compressed == 1 {
				if zr, err := gzip.NewReader(bytes.NewReader(frame)); err == nil {
					if inflated, rerr := io.ReadAll(io.LimitReader(zr, bodyPreviewMaxBytes)); rerr == nil && len(inflated) > 0 {
						payload = inflated
						grpcHeader = fmt.Sprintf("# gRPC frame (gzip, %d B -> %d B)\n", frameLen, len(inflated))
					}
					_ = zr.Close()
				}
			} else {
				payload = frame
				grpcHeader = fmt.Sprintf("# gRPC frame (%d B)\n", frameLen)
			}
		}
	}
	var builder strings.Builder
	if grpcHeader != "" {
		builder.WriteString(grpcHeader)
	}
	fields := 0
	if !decodeProtobufMessage(&builder, payload, 0, &fields) || fields == 0 {
		return "", 0, false
	}
	return strings.TrimRight(builder.String(), "\n"), fields, true
}

func decodeProtobufMessage(builder *strings.Builder, data []byte, depth int, fields *int) bool {
	if len(data) == 0 || depth > protobufMaxDepth {
		return false
	}
	indent := strings.Repeat("  ", depth)
	pos := 0
	localFields := 0
	for pos < len(data) {
		if *fields >= protobufMaxFields {
			builder.WriteString(indent + "… (更多字段已省略)\n")
			return localFields > 0
		}
		tag, n := binary.Uvarint(data[pos:])
		if n <= 0 || tag == 0 {
			return false
		}
		pos += n
		fieldNum := tag >> 3
		wireType := tag & 0x7
		if fieldNum == 0 || fieldNum > (1<<29)-1 {
			return false
		}
		switch wireType {
		case 0: // varint
			val, vn := binary.Uvarint(data[pos:])
			if vn <= 0 {
				return false
			}
			pos += vn
			fmt.Fprintf(builder, "%sfield %d (varint): %d\n", indent, fieldNum, val)
		case 1: // 64-bit
			if pos+8 > len(data) {
				return false
			}
			bits := binary.LittleEndian.Uint64(data[pos : pos+8])
			pos += 8
			fval := math.Float64frombits(bits)
			if !math.IsNaN(fval) && !math.IsInf(fval, 0) && math.Abs(fval) > 1e-9 && math.Abs(fval) < 1e15 {
				fmt.Fprintf(builder, "%sfield %d (fixed64): 0x%016x (%g)\n", indent, fieldNum, bits, fval)
			} else {
				fmt.Fprintf(builder, "%sfield %d (fixed64): 0x%016x (%d)\n", indent, fieldNum, bits, bits)
			}
		case 2: // length-delimited
			length, ln := binary.Uvarint(data[pos:])
			if ln <= 0 || length > uint64(len(data)-pos-ln) {
				return false
			}
			pos += ln
			chunk := data[pos : pos+int(length)]
			pos += int(length)
			if len(chunk) == 0 {
				fmt.Fprintf(builder, "%sfield %d (bytes): \"\"\n", indent, fieldNum)
			} else if depth < protobufMaxDepth && looksLikeNestedProtobuf(chunk) {
				var nested strings.Builder
				nestedFields := *fields
				if decodeProtobufMessage(&nested, chunk, depth+1, &nestedFields) && nestedFields > *fields {
					fmt.Fprintf(builder, "%sfield %d (message, %d B) {\n", indent, fieldNum, len(chunk))
					builder.WriteString(nested.String())
					fmt.Fprintf(builder, "%s}\n", indent)
					*fields = nestedFields
					localFields++
					continue
				}
				fmt.Fprintf(builder, "%sfield %d (bytes, %d B): %s\n", indent, fieldNum, len(chunk), previewHexInline(chunk))
			} else if utf8.Valid(chunk) && looksLikeText(chunk) {
				text := string(chunk)
				if len(text) > protobufMaxStringShow {
					text = trimToRune(text, protobufMaxStringShow) + "…"
				}
				fmt.Fprintf(builder, "%sfield %d (string): %q\n", indent, fieldNum, text)
			} else {
				fmt.Fprintf(builder, "%sfield %d (bytes, %d B): %s\n", indent, fieldNum, len(chunk), previewHexInline(chunk))
			}
		case 5: // 32-bit
			if pos+4 > len(data) {
				return false
			}
			bits := binary.LittleEndian.Uint32(data[pos : pos+4])
			pos += 4
			fval := math.Float32frombits(bits)
			if !math.IsNaN(float64(fval)) && !math.IsInf(float64(fval), 0) && math.Abs(float64(fval)) > 1e-6 && math.Abs(float64(fval)) < 1e12 {
				fmt.Fprintf(builder, "%sfield %d (fixed32): 0x%08x (%g)\n", indent, fieldNum, bits, fval)
			} else {
				fmt.Fprintf(builder, "%sfield %d (fixed32): 0x%08x (%d)\n", indent, fieldNum, bits, bits)
			}
		default:
			// Wire types 3/4 (deprecated groups) or 6/7 (invalid) reject random binary.
			return false
		}
		*fields++
		localFields++
	}
	return localFields > 0
}

func looksLikeNestedProtobuf(chunk []byte) bool {
	if len(chunk) < 2 {
		return false
	}
	// Prefer rendering printable ASCII/UTF-8 text as strings rather than
	// accidentally interpreting English prose as varint tags.
	if utf8.Valid(chunk) && looksLikeText(chunk) {
		return false
	}
	tag, n := binary.Uvarint(chunk)
	if n <= 0 || tag == 0 {
		return false
	}
	wireType := tag & 0x7
	fieldNum := tag >> 3
	return fieldNum > 0 && fieldNum < 10000 && (wireType == 0 || wireType == 1 || wireType == 2 || wireType == 5)
}

func previewHexInline(chunk []byte) string {
	const limit = 32
	if len(chunk) <= limit {
		return hex.EncodeToString(chunk)
	}
	return hex.EncodeToString(chunk[:limit]) + "…"
}

// prettyJSONP unwraps common JSONP responses like `callback({...});` or
// `/**/jQuery123([...])` and pretty-prints the inner JSON while keeping the
// callback name visible.
func prettyJSONP(text string) (string, bool) {
	trimmed := strings.TrimSpace(text)
	// Strip optional leading `/**/` comment used as XSSI/JSONP prefix.
	trimmed = strings.TrimSpace(strings.TrimPrefix(trimmed, "/**/"))
	openIdx := strings.IndexByte(trimmed, '(')
	if openIdx <= 0 || openIdx > 128 {
		return text, false
	}
	callback := strings.TrimSpace(trimmed[:openIdx])
	if !isJSONPCallback(callback) {
		return text, false
	}
	rest := strings.TrimSpace(trimmed[openIdx+1:])
	rest = strings.TrimSuffix(rest, ";")
	rest = strings.TrimSpace(rest)
	if !strings.HasSuffix(rest, ")") {
		return text, false
	}
	inner := strings.TrimSpace(rest[:len(rest)-1])
	if !looksLikeJSON(inner) {
		return text, false
	}
	formatted, ok := prettyJSON(inner)
	if !ok {
		return text, false
	}
	return callback + "(\n" + formatted + "\n)", true
}

func isJSONPCallback(name string) bool {
	if name == "" {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		valid := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '$' || c == '.'
		if !valid {
			return false
		}
	}
	return true
}

// prettySSE formats Server-Sent Events (`text/event-stream`) by keeping event
// metadata lines intact and pretty-printing JSON payloads inside `data:` lines.
func prettySSE(text string) string {
	lines := strings.Split(text, "\n")
	var builder strings.Builder
	builder.Grow(len(text) + len(text)/4)
	for i, line := range lines {
		if i > 0 {
			builder.WriteByte('\n')
		}
		clean := strings.TrimRight(line, "\r")
		if strings.HasPrefix(clean, "data:") {
			payload := strings.TrimSpace(clean[len("data:"):])
			if looksLikeJSON(payload) {
				if formatted, ok := prettyJSON(payload); ok {
					builder.WriteString("data:\n  ")
					builder.WriteString(strings.ReplaceAll(formatted, "\n", "\n  "))
					continue
				}
			}
		}
		builder.WriteString(clean)
	}
	return builder.String()
}

// isXMLContent reports whether the body should be formatted as XML.
func isXMLContent(contentType, trimmed string) bool {
	lowerCT := strings.ToLower(contentType)
	if strings.Contains(lowerCT, "xml") {
		return strings.HasPrefix(trimmed, "<")
	}
	return strings.HasPrefix(trimmed, "<?xml")
}

// prettyXML indents single-line or compact XML documents without failing on
// truncated captures.
func prettyXML(text string) (string, bool) {
	trimmed := strings.TrimSpace(text)
	if !strings.HasPrefix(trimmed, "<") {
		return text, false
	}
	var builder strings.Builder
	builder.Grow(len(trimmed) + len(trimmed)/4)
	depth := 0
	n := len(trimmed)
	for i := 0; i < n; {
		if trimmed[i] == '<' {
			end := strings.IndexByte(trimmed[i:], '>')
			if end < 0 {
				builder.WriteString(trimmed[i:])
				break
			}
			tag := trimmed[i : i+end+1]
			i += end + 1
			isClosing := strings.HasPrefix(tag, "</")
			isDecl := strings.HasPrefix(tag, "<?") || strings.HasPrefix(tag, "<!")
			isSelfClosing := strings.HasSuffix(tag, "/>")
			if isClosing && depth > 0 {
				depth--
			}
			if builder.Len() > 0 {
				builder.WriteByte('\n')
				for d := 0; d < depth; d++ {
					builder.WriteString("  ")
				}
			}
			builder.WriteString(tag)
			if !isClosing && !isDecl && !isSelfClosing {
				// Inline short leaf text + immediate closing tag on one line: <k>v</k>.
				nextOpen := strings.IndexByte(trimmed[i:], '<')
				if nextOpen > 0 && nextOpen <= 120 {
					inner := strings.TrimSpace(trimmed[i : i+nextOpen])
					after := trimmed[i+nextOpen:]
					if strings.HasPrefix(after, "</") {
						closeEnd := strings.IndexByte(after, '>')
						if closeEnd > 0 && !strings.ContainsRune(inner, '\n') {
							builder.WriteString(inner)
							builder.WriteString(after[:closeEnd+1])
							i += nextOpen + closeEnd + 1
							continue
						}
					}
				}
				depth++
			}
			continue
		}
		nextOpen := strings.IndexByte(trimmed[i:], '<')
		var chunk string
		if nextOpen < 0 {
			chunk = strings.TrimSpace(trimmed[i:])
			i = n
		} else {
			chunk = strings.TrimSpace(trimmed[i : i+nextOpen])
			i += nextOpen
		}
		if chunk != "" {
			if builder.Len() > 0 {
				builder.WriteByte('\n')
				for d := 0; d < depth; d++ {
					builder.WriteString("  ")
				}
			}
			builder.WriteString(chunk)
		}
	}
	return builder.String(), true
}

// identifyBinaryFormat sniffs well-known binary file signatures (and image
// dimensions when present) so the UI shows a helpful description above the hex
// dump instead of a generic binary message. Returns "" for unknown payloads.
func identifyBinaryFormat(raw []byte) string {
	n := len(raw)
	switch {
	case n >= 8 && bytes.Equal(raw[:8], []byte{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a}):
		if n >= 24 && string(raw[12:16]) == "IHDR" {
			w := binary.BigEndian.Uint32(raw[16:20])
			h := binary.BigEndian.Uint32(raw[20:24])
			return fmt.Sprintf("PNG 图像 (%d×%d) · %d B，以下为十六进制预览", w, h, n)
		}
		return fmt.Sprintf("PNG 图像 · %d B，以下为十六进制预览", n)
	case n >= 3 && raw[0] == 0xff && raw[1] == 0xd8 && raw[2] == 0xff:
		if w, h, ok := jpegDimensions(raw); ok {
			return fmt.Sprintf("JPEG 图像 (%d×%d) · %d B，以下为十六进制预览", w, h, n)
		}
		return fmt.Sprintf("JPEG 图像 · %d B，以下为十六进制预览", n)
	case n >= 10 && (string(raw[:6]) == "GIF87a" || string(raw[:6]) == "GIF89a"):
		w := binary.LittleEndian.Uint16(raw[6:8])
		h := binary.LittleEndian.Uint16(raw[8:10])
		return fmt.Sprintf("GIF 图像 (%d×%d) · %d B，以下为十六进制预览", w, h, n)
	case n >= 12 && string(raw[:4]) == "RIFF" && string(raw[8:12]) == "WEBP":
		return fmt.Sprintf("WebP 图像 · %d B，以下为十六进制预览", n)
	case n >= 5 && string(raw[:5]) == "%PDF-":
		return fmt.Sprintf("PDF 文档 · %d B，以下为十六进制预览", n)
	case n >= 4 && raw[0] == 'P' && raw[1] == 'K' && (raw[2] == 0x03 || raw[2] == 0x05) && (raw[3] == 0x04 || raw[3] == 0x06):
		return fmt.Sprintf("ZIP/归档文件 · %d B，以下为十六进制预览", n)
	case n >= 4 && bytes.Equal(raw[:4], []byte{0x00, 'a', 's', 'm'}):
		return fmt.Sprintf("WebAssembly 模块 · %d B，以下为十六进制预览", n)
	case n >= 4 && string(raw[:4]) == "wOF2":
		return fmt.Sprintf("WOFF2 字体 · %d B，以下为十六进制预览", n)
	case n >= 12 && string(raw[4:8]) == "ftyp":
		return fmt.Sprintf("MP4/媒体流 (%s) · %d B，以下为十六进制预览", strings.TrimSpace(string(raw[8:12])), n)
	case n >= 16 && string(raw[:16]) == "SQLite format 3\x00":
		return fmt.Sprintf("SQLite 数据库 · %d B，以下为十六进制预览", n)
	}
	return ""
}

func jpegDimensions(raw []byte) (int, int, bool) {
	i := 2
	for i+4 < len(raw) {
		if raw[i] != 0xff {
			return 0, 0, false
		}
		for i < len(raw) && raw[i] == 0xff {
			i++
		}
		if i >= len(raw) {
			return 0, 0, false
		}
		marker := raw[i]
		i++
		if marker == 0xd9 || marker == 0xda {
			return 0, 0, false
		}
		if i+2 > len(raw) {
			return 0, 0, false
		}
		segLen := int(binary.BigEndian.Uint16(raw[i : i+2]))
		if segLen < 2 || i+segLen > len(raw) {
			return 0, 0, false
		}
		// SOF0..SOF3 / SOF5..SOF7 / SOF9..SOF11 / SOF13..SOF15
		if (marker >= 0xc0 && marker <= 0xc3) || (marker >= 0xc5 && marker <= 0xc7) ||
			(marker >= 0xc9 && marker <= 0xcb) || (marker >= 0xcd && marker <= 0xcf) {
			if segLen >= 7 {
				h := int(binary.BigEndian.Uint16(raw[i+3 : i+5]))
				w := int(binary.BigEndian.Uint16(raw[i+5 : i+7]))
				if w > 0 && h > 0 {
					return w, h, true
				}
			}
			return 0, 0, false
		}
		i += segLen
	}
	return 0, 0, false
}

// looksLikeFormEncoded detects form-urlencoded payloads even when the client
// mislabelled Content-Type (e.g. `Content-Type: application/json` with a body
// like `body=%7B%22event_info%22:...%7D`). Requires valid key=value structure
// plus either multiple pairs or a `%XX` escape so plain text is not misread.
func looksLikeFormEncoded(text string) bool {
	trimmed := strings.TrimSpace(text)
	if len(trimmed) < 3 || strings.ContainsAny(trimmed, "\r\n") {
		return false
	}
	first := trimmed[0]
	if first == '{' || first == '[' || first == '<' {
		return false
	}
	pairs := strings.Split(trimmed, "&")
	hasEscape := hasPercentHex(trimmed)
	if len(pairs) < 2 && !hasEscape {
		return false
	}
	for _, pair := range pairs {
		eq := strings.IndexByte(pair, '=')
		if eq <= 0 {
			return false
		}
		key := pair[:eq]
		if !isFormKeyToken(key) {
			return false
		}
	}
	return true
}

func isFormKeyToken(key string) bool {
	if len(key) == 0 || len(key) > 128 {
		return false
	}
	for i := 0; i < len(key); i++ {
		c := key[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' ||
			c == '[' || c == ']'
		if !ok {
			return false
		}
	}
	return true
}

func hasPercentHex(s string) bool {
	for i := 0; i+2 < len(s); i++ {
		if s[i] == '%' && isHexDigit(s[i+1]) && isHexDigit(s[i+2]) {
			return true
		}
	}
	return false
}

func isHexDigit(c byte) bool {
	return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

// decodeURLEncodedJSON handles whole-body URL-encoded JSON (`%7B%22...%7D`).
func decodeURLEncodedJSON(text string) (string, bool) {
	trimmed := strings.TrimSpace(text)
	if len(trimmed) < 6 {
		return text, false
	}
	prefix := strings.ToLower(trimmed[:3])
	if prefix != "%7b" && prefix != "%5b" {
		return text, false
	}
	decoded, err := url.QueryUnescape(trimmed)
	if err != nil {
		return text, false
	}
	return prettyJSON(decoded)
}

const (
	maxDecodedPayloads     = 8
	maxDecodedPayloadBytes = 4096
)

// extractDecodedPayloads scans formatted text for embedded JWTs and Base64 JSON
// values (including short-prefixed `eyJ...` strings common in mobile SDKs) and
// returns non-destructive pretty-printed blocks. Every candidate must validate
// as JSON so random tokens never produce false positives.
func extractDecodedPayloads(text string) []string {
	if len(text) < 16 {
		return nil
	}
	var out []string
	seen := map[string]struct{}{}
	add := func(label, body string) {
		if len(out) >= maxDecodedPayloads {
			return
		}
		if len(body) > maxDecodedPayloadBytes {
			body = trimToRune(body, maxDecodedPayloadBytes) + "\n… (truncated)"
		}
		entry := label + "\n" + body
		if _, dup := seen[entry]; dup {
			return
		}
		seen[entry] = struct{}{}
		out = append(out, entry)
	}

	n := len(text)
	for i := 0; i < n && len(out) < maxDecodedPayloads; {
		if !isBase64TokenChar(text[i]) {
			i++
			continue
		}
		start := i
		for i < n && isBase64TokenChar(text[i]) {
			i++
		}
		tok := text[start:i]
		if len(tok) < 16 {
			continue
		}
		if header, payload, ok := tryDecodeJWT(tok); ok {
			add("[JWT]", "Header:\n"+header+"\nPayload:\n"+payload)
			continue
		}
		if decoded, ok := tryDecodeBase64JSON(tok); ok {
			add("[Base64 JSON]", decoded)
			continue
		}
		if label, decoded, ok := tryDecodeBase64Compressed(tok, maxDecodedPayloadBytes); ok {
			add(label, decoded)
			continue
		}
		// Some mobile SDKs prepend a short tag/salt (e.g. 8 chars) before a
		// standard Base64 JSON object (`eyJ` = `{"`) or Base64 gzip (`H4sI`).
		if idx := strings.Index(tok, "eyJ"); idx > 0 && idx <= 16 && len(tok)-idx >= 16 {
			if decoded, ok := tryDecodeBase64JSON(tok[idx:]); ok {
				add("[Base64 JSON · 前缀 "+tok[:idx]+"]", decoded)
				continue
			}
		}
		if idx := strings.Index(tok, "H4sI"); idx > 0 && idx <= 16 && len(tok)-idx >= 16 {
			if label, decoded, ok := tryDecodeBase64Compressed(tok[idx:], maxDecodedPayloadBytes); ok {
				add(strings.TrimSuffix(label, "]")+" · 前缀 "+tok[:idx]+"]", decoded)
			}
		}
	}
	return out
}

func decodeBase64Any(tok string) ([]byte, bool) {
	if strings.ContainsRune(tok, '.') {
		return nil, false
	}
	encodings := []*base64.Encoding{
		base64.StdEncoding,
		base64.RawStdEncoding,
		base64.URLEncoding,
		base64.RawURLEncoding,
	}
	for _, enc := range encodings {
		raw, err := enc.DecodeString(tok)
		if err == nil && len(raw) > 0 {
			return raw, true
		}
	}
	return nil, false
}

// unwrapBase64Body detects a whole-body Base64 payload wrapping gzip (`H4sI`),
// zlib (`eJx`/`eJz`/`eJw`), zstd (`KLUv`), or a raw JSON/XML document.
func unwrapBase64Body(text string, maxBytes int) (out []byte, encName string, truncated, partial, ok bool) {
	trimmed := strings.TrimSpace(text)
	if len(trimmed) < 12 {
		return nil, "", false, false, false
	}
	// Strip surrounding whitespace/newlines (MIME-wrapped Base64) and tolerate
	// URL-escaped `%2B`/`%2F`/`%3D` when an SDK URL-encodes the Base64 string.
	if hasPercentHex(trimmed) {
		if unescaped, err := url.QueryUnescape(trimmed); err == nil {
			trimmed = strings.TrimSpace(unescaped)
		}
	}
	compact := strings.Map(func(r rune) rune {
		if r == '\r' || r == '\n' || r == ' ' || r == '\t' {
			return -1
		}
		return r
	}, trimmed)
	if len(compact) < 12 {
		return nil, "", false, false, false
	}
	for i := 0; i < len(compact); i++ {
		if !isBase64TokenChar(compact[i]) || compact[i] == '.' {
			return nil, "", false, false, false
		}
	}
	raw, decodedOK := decodeBase64Any(compact)
	if !decodedOK || len(raw) < 2 {
		return nil, "", false, false, false
	}
	if sniffed := sniffEncoding(raw); sniffed != "" {
		inflated, _, trunc, part, err := decompress(raw, []string{sniffed}, maxBytes)
		if err == nil && len(inflated) > 0 {
			return inflated, "base64+" + sniffed, trunc, part, true
		}
	}
	if looksLikeZlibHeader(raw) {
		inflated, _, trunc, part, err := decompress(raw, []string{"deflate"}, maxBytes)
		if err == nil && len(inflated) > 0 {
			return inflated, "base64+zlib", trunc, part, true
		}
	}
	bodyTrim := bytes.TrimSpace(raw)
	if len(bodyTrim) >= 2 && ((bodyTrim[0] == '{' || bodyTrim[0] == '[') && json.Valid(bodyTrim)) {
		return raw, "base64", false, false, true
	}
	if bytes.HasPrefix(bodyTrim, []byte("<?xml")) && utf8.Valid(raw) {
		return raw, "base64", false, false, true
	}
	return nil, "", false, false, false
}

// tryDecodeBase64Compressed decodes an embedded Base64 token carrying gzip,
// zlib, or zstd compressed text/JSON.
func tryDecodeBase64Compressed(tok string, limit int) (string, string, bool) {
	raw, ok := decodeBase64Any(tok)
	if !ok || len(raw) < 4 {
		return "", "", false
	}
	var enc string
	if sniffed := sniffEncoding(raw); sniffed != "" {
		enc = sniffed
	} else if looksLikeZlibHeader(raw) {
		enc = "deflate"
	} else {
		return "", "", false
	}
	inflated, _, _, _, err := decompress(raw, []string{enc}, limit)
	if err != nil || len(inflated) == 0 {
		return "", "", false
	}
	text, _, textOK := decodeText(inflated, "")
	if !textOK {
		return "", "", false
	}
	label := "[Base64+" + enc + "]"
	if enc == "deflate" {
		label = "[Base64+zlib]"
	}
	if pretty, isJSON := prettyJSON(text); isJSON {
		return label, pretty, true
	}
	return label, text, true
}

// prettyNDJSON formats newline-delimited JSON (JSON Lines) when a body contains
// two or more valid JSON objects/arrays separated by newlines.
func prettyNDJSON(trimmed string) (string, bool) {
	if !strings.ContainsRune(trimmed, '\n') {
		return "", false
	}
	lines := strings.Split(trimmed, "\n")
	var formatted []string
	for _, line := range lines {
		item := strings.TrimSpace(line)
		if item == "" {
			continue
		}
		if !looksLikeJSON(item) || !json.Valid([]byte(item)) {
			return "", false
		}
		var buf bytes.Buffer
		if err := json.Indent(&buf, []byte(item), "", "  "); err != nil {
			return "", false
		}
		formatted = append(formatted, unescapePrintableJSONUnicode(buf.String()))
	}
	if len(formatted) < 2 {
		return "", false
	}
	return strings.Join(formatted, "\n\n"), true
}

// unescapePrintableJSONUnicode replaces `\uXXXX` escapes inside JSON strings
// with their real printable runes (e.g. `\u6210\u529f` -> `成功`) while keeping
// control characters, quotes, backslashes and JS line separators escaped so the
// output remains 100% valid JSON.
func unescapePrintableJSONUnicode(s string) string {
	if !strings.Contains(s, `\u`) {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	n := len(s)
	for i := 0; i < n; {
		if s[i] == '\\' && i+1 < n {
			if s[i+1] != 'u' {
				b.WriteByte(s[i])
				b.WriteByte(s[i+1])
				i += 2
				continue
			}
			if i+6 <= n {
				if v1, err := strconv.ParseUint(s[i+2:i+6], 16, 16); err == nil {
					r := rune(v1)
					if utf16.IsSurrogate(r) && i+12 <= n && s[i+6] == '\\' && s[i+7] == 'u' {
						if v2, err2 := strconv.ParseUint(s[i+8:i+12], 16, 16); err2 == nil {
							decoded := utf16.DecodeRune(r, rune(v2))
							if decoded != unicode.ReplacementChar && unicode.IsPrint(decoded) {
								b.WriteRune(decoded)
								i += 12
								continue
							}
						}
					} else if !utf16.IsSurrogate(r) && r >= 0x80 && r != 0x2028 && r != 0x2029 && unicode.IsPrint(r) {
						b.WriteRune(r)
						i += 6
						continue
					}
				}
			}
		}
		b.WriteByte(s[i])
		i++
	}
	return b.String()
}

func isBase64TokenChar(c byte) bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') || c == '+' || c == '/' || c == '=' ||
		c == '_' || c == '-' || c == '.'
}

func tryDecodeJWT(tok string) (string, string, bool) {
	parts := strings.Split(tok, ".")
	if len(parts) != 3 || len(parts[0]) < 8 || len(parts[1]) < 8 || len(parts[2]) < 4 {
		return "", "", false
	}
	h, ok1 := tryDecodeBase64JSON(parts[0])
	if !ok1 {
		return "", "", false
	}
	p, ok2 := tryDecodeBase64JSON(parts[1])
	if !ok2 {
		return "", "", false
	}
	return h, p, true
}

func tryDecodeBase64JSON(tok string) (string, bool) {
	if strings.ContainsRune(tok, '.') {
		return "", false
	}
	encodings := []*base64.Encoding{
		base64.StdEncoding,
		base64.RawStdEncoding,
		base64.URLEncoding,
		base64.RawURLEncoding,
	}
	for _, enc := range encodings {
		raw, err := enc.DecodeString(tok)
		if err != nil || len(raw) < 2 {
			continue
		}
		trimmed := bytes.TrimSpace(raw)
		if (trimmed[0] != '{' && trimmed[0] != '[') || !json.Valid(trimmed) {
			continue
		}
		var buf bytes.Buffer
		if err := json.Indent(&buf, trimmed, "", "  "); err != nil {
			continue
		}
		return buf.String(), true
	}
	return "", false
}
