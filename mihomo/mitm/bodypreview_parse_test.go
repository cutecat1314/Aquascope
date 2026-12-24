package main

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"strings"
	"testing"
)

func TestPreviewBodyDecodesMultipartFormData(t *testing.T) {
	raw := strings.Join([]string{
		"--bound123",
		"Content-Disposition: form-data; name=\"user\"",
		"",
		"张三",
		"--bound123",
		"Content-Disposition: form-data; name=\"meta\"; filename=\"info.json\"",
		"Content-Type: application/json",
		"",
		`{"ok":true}`,
		"--bound123--",
		"",
	}, "\r\n")
	res := previewBody([]byte(raw), "", "multipart/form-data; boundary=bound123", 8192)
	if !res.OK || res.Kind != bodyKindMultipart || res.Fields != 2 {
		t.Fatalf("unexpected multipart preview: %+v", res)
	}
	if !strings.Contains(res.Text, "user = 张三") || !strings.Contains(res.Text, "meta = [文件 info.json · application/json · 11 B]") || !strings.Contains(res.Text, `{"ok":true}`) {
		t.Fatalf("unexpected multipart text:\n%s", res.Text)
	}
}

func TestPreviewBodyDecodesProtobufAndGRPC(t *testing.T) {
	// Field 1 (varint) = 42, Field 2 (string) = "hello", Field 3 (nested message: field 1 varint = 7).
	var nested []byte
	nested = binary.AppendUvarint(nested, (1<<3)|0)
	nested = binary.AppendUvarint(nested, 7)

	var msg []byte
	msg = binary.AppendUvarint(msg, (1<<3)|0)
	msg = binary.AppendUvarint(msg, 42)
	msg = binary.AppendUvarint(msg, (2<<3)|2)
	msg = binary.AppendUvarint(msg, uint64(len("hello")))
	msg = append(msg, []byte("hello")...)
	msg = binary.AppendUvarint(msg, (3<<3)|2)
	msg = binary.AppendUvarint(msg, uint64(len(nested)))
	msg = append(msg, nested...)

	res := previewBody(msg, "", "application/x-protobuf", 8192)
	if !res.OK || res.Kind != bodyKindProtobuf || res.Fields < 3 {
		t.Fatalf("unexpected protobuf preview: %+v", res)
	}
	for _, want := range []string{"field 1 (varint): 42", `field 2 (string): "hello"`, "field 3 (message, 2 B) {", "field 1 (varint): 7"} {
		if !strings.Contains(res.Text, want) {
			t.Fatalf("protobuf preview missing %q:\n%s", want, res.Text)
		}
	}

	// Wrap the same message in a 5-byte gzip-compressed gRPC frame.
	gz := gzipBytes(t, string(msg))
	var grpcFrame bytes.Buffer
	grpcFrame.WriteByte(1) // compressed=1
	_ = binary.Write(&grpcFrame, binary.BigEndian, uint32(len(gz)))
	grpcFrame.Write(gz)

	grpcRes := previewBody(grpcFrame.Bytes(), "", "application/grpc+proto", 8192)
	if !grpcRes.OK || grpcRes.Kind != bodyKindProtobuf {
		t.Fatalf("unexpected gRPC preview: %+v", grpcRes)
	}
	if !strings.Contains(grpcRes.Text, "# gRPC frame (gzip") || !strings.Contains(grpcRes.Text, "field 1 (varint): 42") {
		t.Fatalf("gRPC preview missing decoded fields:\n%s", grpcRes.Text)
	}
}

func TestPreviewBodyDecodesJSONPXMLAndSSE(t *testing.T) {
	jsonp := previewBody([]byte(`/**/cb_1({"a":1,"b":[2,3]});`), "", "application/javascript", 8192)
	if jsonp.Kind != bodyKindJSON || !strings.Contains(jsonp.Text, "cb_1(\n{") || !strings.Contains(jsonp.Text, `"a": 1`) {
		t.Fatalf("unexpected JSONP preview: %+v", jsonp)
	}

	xmlRes := previewBody([]byte(`<?xml version="1.0"?><root><item id="1"><name>aqua</name></item></root>`), "", "application/xml", 8192)
	if xmlRes.Kind != bodyKindXML || !strings.Contains(xmlRes.Text, "\n  <item id=\"1\">\n    <name>aqua</name>") {
		t.Fatalf("unexpected XML preview: %+v", xmlRes)
	}

	sse := previewBody([]byte("event: msg\ndata: {\"delta\":\"hi\"}\n\n"), "", "text/event-stream", 8192)
	if sse.Kind != bodyKindText || !strings.Contains(sse.Text, "event: msg") || !strings.Contains(sse.Text, `"delta": "hi"`) {
		t.Fatalf("unexpected SSE preview: %+v", sse)
	}
}

func TestPreviewBodyIdentifiesBinaryMagicAndImageDimensions(t *testing.T) {
	// Minimal PNG header + IHDR chunk (320x240).
	png := make([]byte, 24)
	copy(png[0:8], []byte{0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a})
	copy(png[12:16], []byte("IHDR"))
	binary.BigEndian.PutUint32(png[16:20], 320)
	binary.BigEndian.PutUint32(png[20:24], 240)

	pngRes := previewBody(png, "", "image/png", 8192)
	if pngRes.Kind != bodyKindBinary || !strings.Contains(pngRes.Reason, "PNG 图像 (320×240)") {
		t.Fatalf("unexpected PNG preview: %+v", pngRes)
	}

	// Minimal GIF89a (64x32).
	gif := []byte{'G', 'I', 'F', '8', '9', 'a', 64, 0, 32, 0, 0x00, 0x00}
	gifRes := previewBody(gif, "", "image/gif", 8192)
	if gifRes.Kind != bodyKindBinary || !strings.Contains(gifRes.Reason, "GIF 图像 (64×32)") {
		t.Fatalf("unexpected GIF preview: %+v", gifRes)
	}

	pdfRes := previewBody([]byte("%PDF-1.7\x00\xff"), "", "application/pdf", 8192)
	if pdfRes.Kind != bodyKindBinary || !strings.Contains(pdfRes.Reason, "PDF 文档") {
		t.Fatalf("unexpected PDF preview: %+v", pdfRes)
	}
}

func TestPreviewBodyAutoDecodesMislabelledFormAndEmbeddedBase64AndJWT(t *testing.T) {
	// Mislabelled Content-Type: application/json carrying URL-encoded form with
	// nested JSON + short-prefixed Base64 JSON (real-world mobile SDK shape).
	raw := `body=%7B%22event_info%22:%22jidwhzqaleyJyZWZlciI6IiIsImV2ZW50aWQiOiJhcHBGb3JlVG9CYWNrZ3JvdW5kIiwiY2xpZW50IjoiaGFybW9ueSIsImNsaWVudHZlcnNpb24iOiI0NTE5MyIsImV4dGtleSI6ImFhN2VmOGY1ODFmNTQ4MmJiYjhkZmJlZDJkZTZlNjE3In0=%22%7D`
	res := previewBody([]byte(raw), "", "application/json", 8192)
	if !res.OK || res.Kind != bodyKindForm || res.Fields != 1 {
		t.Fatalf("mislabelled form should auto-decode: %+v", res)
	}
	if !strings.Contains(res.Text, "body = {\n  \"event_info\": \"jidwhzqa") {
		t.Fatalf("expected URL-decoded pretty JSON inside form value:\n%s", res.Text)
	}
	if len(res.Decoded) != 1 || !strings.Contains(res.Decoded[0], "前缀 jidwhzqa") || !strings.Contains(res.Decoded[0], `"eventid": "appForeToBackground"`) {
		t.Fatalf("expected decoded Base64 JSON hint, got %+v", res.Decoded)
	}

	// Whole-body URL-encoded JSON.
	urlJSON := previewBody([]byte(`%7B%22ok%22%3Atrue%2C%22n%22%3A3%7D`), "", "text/plain", 8192)
	if urlJSON.Kind != bodyKindJSON || !strings.Contains(urlJSON.Text, `"ok": true`) {
		t.Fatalf("URL-encoded JSON failed: %+v", urlJSON)
	}

	// Embedded JWT inside JSON body.
	jwt := "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkFxdWFzY29wZSJ9.signature1234"
	jwtRes := previewBody([]byte(`{"token":"`+jwt+`"}`), "", "application/json", 8192)
	if jwtRes.Kind != bodyKindJSON || len(jwtRes.Decoded) != 1 || !strings.Contains(jwtRes.Decoded[0], "[JWT]") || !strings.Contains(jwtRes.Decoded[0], `"name": "Aquascope"`) {
		t.Fatalf("expected JWT decoded block, got %+v", jwtRes.Decoded)
	}
}

func TestPreviewBodyUnwrapsBase64CompressedNDJSONAndUnicode(t *testing.T) {
	// 1. Whole-body Base64-wrapped gzip (`H4sI...`) with no Content-Encoding header.
	jsonPayload := `{"site_id":"JA2015_311210","os_plant":"HARMONY","msg":"\u6210\u529f"}`
	b64Gzip := base64.StdEncoding.EncodeToString(gzipBytes(t, jsonPayload))
	res := previewBody([]byte(b64Gzip), "", "application/json", 8192)
	if !res.OK || res.Kind != bodyKindJSON || res.Encoding != "base64+gzip" {
		t.Fatalf("expected base64+gzip JSON unwrap, got %+v", res)
	}
	if !strings.Contains(res.Text, `"os_plant": "HARMONY"`) || !strings.Contains(res.Text, `"msg": "成功"`) {
		t.Fatalf("unexpected base64+gzip text:\n%s", res.Text)
	}
	if !json.Valid([]byte(res.Text)) {
		t.Fatalf("unescaped JSON must remain valid JSON:\n%s", res.Text)
	}

	// 2. Whole-body Base64-wrapped zlib.
	var zbuf bytes.Buffer
	zw := zlib.NewWriter(&zbuf)
	_, _ = zw.Write([]byte(`{"from":"zlib"}`))
	_ = zw.Close()
	b64Zlib := base64.StdEncoding.EncodeToString(zbuf.Bytes())
	zRes := previewBody([]byte(b64Zlib), "", "text/plain", 8192)
	if zRes.Kind != bodyKindJSON || zRes.Encoding != "base64+zlib" || !strings.Contains(zRes.Text, `"from": "zlib"`) {
		t.Fatalf("expected base64+zlib unwrap, got %+v", zRes)
	}

	// 3. Whole-body Base64-wrapped zstd.
	b64Zstd := base64.StdEncoding.EncodeToString(zstdBytes(t, `{"from":"zstd"}`))
	zsRes := previewBody([]byte(b64Zstd), "", "application/octet-stream", 8192)
	if zsRes.Kind != bodyKindJSON || zsRes.Encoding != "base64+zstd" || !strings.Contains(zsRes.Text, `"from": "zstd"`) {
		t.Fatalf("expected base64+zstd unwrap, got %+v", zsRes)
	}

	// 4. Embedded Base64+gzip inside a JSON field.
	nested := previewBody([]byte(`{"payload":"`+b64Gzip+`"}`), "", "application/json", 8192)
	if nested.Kind != bodyKindJSON || len(nested.Decoded) != 1 || !strings.Contains(nested.Decoded[0], "[Base64+gzip]") || !strings.Contains(nested.Decoded[0], `"msg": "成功"`) {
		t.Fatalf("expected embedded Base64+gzip decoded block, got %+v", nested.Decoded)
	}

	// 5. NDJSON (JSON Lines) with Unicode escapes.
	ndjson := "{\"id\":1,\"name\":\"\\u5317\\u4eac\"}\n{\"id\":2,\"name\":\"\\u4e0a\\u6d77\"}\n"
	ndRes := previewBody([]byte(ndjson), "", "application/x-ndjson", 8192)
	if ndRes.Kind != bodyKindJSON || !strings.Contains(ndRes.Text, `"name": "北京"`) || !strings.Contains(ndRes.Text, `"name": "上海"`) {
		t.Fatalf("unexpected NDJSON preview: %+v", ndRes)
	}
}
