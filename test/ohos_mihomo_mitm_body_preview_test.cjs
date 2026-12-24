// The MITM pages used to read a captured body as text, which turned every
// gzip/br response into mojibake. The native side now unwraps Content-Encoding,
// decodes the charset, pretty prints JSON and hex dumps binary payloads; these
// tests pin the ArkTS half of that contract: what the page sends to the bridge,
// and how it words the result.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const api = f.load('MitmApi', path.join(ROOT, 'mihomo/app/ets/data'));

/** One captured record; `extra` overrides the fields a case cares about. */
function record(extra = {}) {
  return Object.assign({
    id: '1-1',
    startedAt: 100,
    durationMs: 40,
    host: 'example.com',
    method: 'GET',
    path: '/',
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 10,
    respBytes: 20,
    reqHeaders: {},
    respHeaders: {},
    reqBodyFile: '/data/1-1.req',
    respBodyFile: '/data/1-1.resp',
  }, extra);
}

/** Scripts the bridge answer and returns the parsed request it received. */
function stubPreview(result) {
  f.mitmStub.requests.length = 0;
  f.mitmStub.bodyPreviewJson = () => JSON.stringify(result);
  return () => JSON.parse(f.mitmStub.requests[f.mitmStub.requests.length - 1]);
}

test('the request carries the encoding and content type of the side being read', () => {
  const sent = stubPreview({ ok: true, kind: 'json', encoding: 'br', charset: 'utf-8', text: '{}', bytesIn: 20, bytesOut: 2 });
  const target = record({
    respHeaders: { 'Content-Encoding': ['br'], 'Content-Type': ['application/json; charset=utf-8'] },
    reqHeaders: { 'Content-Type': ['text/plain'] },
  });

  const response = api.recordBodyPreview(target, 'response');
  const request = sent();
  assert.equal(request.path, '/data/1-1.resp');
  assert.equal(request.encoding, 'br');
  assert.equal(request.contentType, 'application/json; charset=utf-8');
  assert.equal(request.maxBytes, api.MITM_BODY_PREVIEW_LIMIT);
  assert.equal(response.kind, 'json');
  assert.equal(response.text, '{}');
  assert.equal(response.encoding, 'br');
});

test('the request side reads the request headers, not the response ones', () => {
  const sent = stubPreview({ ok: true, kind: 'text', text: 'a=1' });
  const target = record({
    reqHeaders: { 'Content-Type': ['application/x-www-form-urlencoded'] },
    respHeaders: { 'Content-Encoding': ['gzip'], 'Content-Type': ['text/html'] },
  });

  api.recordBodyPreview(target, 'request');
  const request = sent();
  assert.equal(request.path, '/data/1-1.req');
  assert.equal(request.encoding, '', 'a request body is not content-encoded here');
  assert.equal(request.contentType, 'application/x-www-form-urlencoded');
});

test('a record without a body file never reaches the bridge', () => {
  const sent = stubPreview({ ok: true, kind: 'text', text: 'should not be used' });
  const target = record({ respBodyFile: undefined });

  const preview = api.recordBodyPreview(target, 'response');
  assert.equal(preview.kind, api.BODY_KIND_EMPTY);
  assert.equal(preview.text, '');
  assert.equal(f.mitmStub.requests.length, 0, 'no file means nothing to decode');
  assert.equal(typeof sent, 'function');
});

test('header lookup is case-insensitive and joins repeated values', () => {
  const headers = { 'content-encoding': ['gzip', 'br'] };
  assert.equal(api.headerValue(headers, 'Content-Encoding'), 'gzip, br');
  assert.equal(api.headerValue(headers, 'content-type'), '');
  assert.equal(api.headerValue({}, 'Content-Encoding'), '');
});

test('a bridge failure becomes an error preview instead of an exception', () => {
  f.mitmStub.bodyPreviewJson = () => JSON.stringify({ ok: false, kind: 'error', reason: 'open body: no such file' });
  const preview = api.recordBodyPreview(record(), 'response');
  // `ok` stays false in the document; the page renders `reason` through bodyNotice.
  assert.equal(preview.kind, 'error');
  assert.equal(preview.reason, 'open body: no such file');
  assert.equal(api.bodyNotice(preview, '（空）'), 'open body: no such file');
});

test('a thrown bridge call is reported, not propagated', () => {
  f.mitmStub.bodyPreviewJson = () => { throw new Error('bridge unavailable'); };
  const preview = api.recordBodyPreview(record(), 'request');
  assert.equal(preview.kind, 'error');
  assert.match(preview.reason, /bridge unavailable/);
  assert.match(api.bodyNotice(preview, '（空）'), /bridge unavailable/);
});

test('malformed bridge JSON is reported as a parse failure', () => {
  f.mitmStub.bodyPreviewJson = () => 'not json';
  const preview = api.recordBodyPreview(record(), 'response');
  assert.equal(preview.kind, 'error');
  assert.equal(preview.reason, '预览解析失败');
});

test('the caption states what the decoder did and stays silent for a plain body', () => {
  const plain = Object.assign(new api.MitmBodyPreview(), { kind: 'text', text: 'ok', bytesIn: 2, bytesOut: 2 });
  assert.equal(api.bodyCaption(plain), '2 B → 2 B');

  const compressed = Object.assign(new api.MitmBodyPreview(),
    { kind: 'json', encoding: 'br,gzip', charset: 'utf-8', bytesIn: 4096, bytesOut: 900, truncated: true });
  assert.equal(api.bodyCaption(compressed), '已解压 br,gzip · utf-8 · 4096 B → 900 B · 仅显示前段');

  const partial = Object.assign(new api.MitmBodyPreview(), { kind: 'text', text: 'abc', partial: true });
  assert.equal(api.bodyCaption(partial), '原始报文被截断');

  assert.equal(api.bodyCaption(new api.MitmBodyPreview()), '', 'an empty body has nothing to explain');
});

test('the notice explains an empty, binary or failed preview and stays silent otherwise', () => {
  assert.equal(api.bodyNotice(new api.MitmBodyPreview(), '（空）'), '（空）');

  const binary = Object.assign(new api.MitmBodyPreview(), { kind: 'binary', reason: 'gzip 解压失败，以下为原始字节' });
  assert.equal(api.bodyNotice(binary, '（空）'), 'gzip 解压失败，以下为原始字节');

  const bareBinary = Object.assign(new api.MitmBodyPreview(), { kind: 'binary' });
  assert.equal(api.bodyNotice(bareBinary, '（空）'), '二进制内容，以下为十六进制预览');

  const text = Object.assign(new api.MitmBodyPreview(), { kind: 'text', text: 'hello' });
  assert.equal(api.bodyNotice(text, '（空）'), '', 'a readable body needs no notice');
});

test('a decoded preview keeps every field the bridge sent', () => {
  stubPreview({
    ok: true, kind: 'text', encoding: 'zstd', charset: 'gb18030', text: '你好',
    bytesIn: 24, bytesOut: 6, truncated: false, partial: true,
  });
  const preview = api.recordBodyPreview(record(), 'response');
  assert.equal(preview.kind, 'text');
  assert.equal(preview.encoding, 'zstd');
  assert.equal(preview.charset, 'gb18030');
  assert.equal(preview.text, '你好');
  assert.equal(preview.bytesIn, 24);
  assert.equal(preview.bytesOut, 6);
  assert.equal(preview.truncated, false);
  assert.equal(preview.partial, true);
  assert.equal(api.bodyCaption(preview), '已解压 zstd · gb18030 · 24 B → 6 B · 原始报文被截断');
});

test('a document without a kind reads as text so the page still shows the body', () => {
  stubPreview({ ok: true, text: 'raw' });
  const preview = api.recordBodyPreview(record(), 'response');
  assert.equal(preview.kind, 'text');
  assert.equal(preview.text, 'raw');
});

test('bodyKindBadge and nextPreviewBudget cover new parsed formats and progressive expansion', () => {
  assert.equal(api.bodyKindBadge(api.BODY_KIND_JSON), 'JSON');
  assert.equal(api.bodyKindBadge(api.BODY_KIND_MULTIPART), 'MULTIPART');
  assert.equal(api.bodyKindBadge(api.BODY_KIND_PROTOBUF), 'PROTOBUF');
  assert.equal(api.bodyKindBadge(api.BODY_KIND_XML), 'XML');
  assert.equal(api.bodyKindBadge(api.BODY_KIND_BINARY), 'HEX');
  assert.equal(api.bodyKindBadge(api.BODY_KIND_EMPTY), '');

  const first = api.nextPreviewBudget(api.MITM_BODY_PREVIEW_LIMIT);
  assert.equal(first, api.MITM_BODY_PREVIEW_EXPANDED_LIMIT);
  assert.equal(api.nextPreviewBudget(first), api.MITM_EXPORT_BODY_LIMIT);

  const sent = stubPreview({
    ok: true,
    kind: 'protobuf',
    text: 'field 1 (varint): 42',
    fields: 1,
    decoded: ['[Base64 JSON]\n{"ok": true}']
  });
  const preview = api.recordBodyPreview(record(), 'response', first);
  assert.equal(sent().maxBytes, first);
  assert.equal(preview.kind, 'protobuf');
  assert.equal(preview.fields, 1);
  assert.deepEqual(preview.decoded, ['[Base64 JSON]\n{"ok": true}']);
});
