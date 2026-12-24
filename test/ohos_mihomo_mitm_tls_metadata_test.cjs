// Decryption evidence on a captured record.
//
// A record used to say what crossed the proxy but not what was negotiated to
// get there, so "the client refused our certificate" and "the origin speaks a
// different protocol" both had to be guessed from the error text. The record
// now carries the two legs separately (they are independent TLS connections),
// keeps the ClientHello of a refused handshake, and stays readable for the
// documents older builds wrote.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const records = f.load('MitmRecords', path.join(ROOT, 'mihomo/app/ets/data'));

function doc(extra = {}) {
  return JSON.stringify(Object.assign({ id: '1-1', startedAt: 100, durationMs: 40, host: 'example.com', method: 'GET',
    path: '/', status: 200, tunneled: false, truncated: false, reqBytes: 1, respBytes: 1,
    reqHeaders: {}, respHeaders: {} }, extra));
}

const clientTls = { version: 'TLS 1.3', cipherSuite: 'TLS_AES_128_GCM_SHA256', alpn: 'h2',
  serverName: 'example.com', peerSubject: '', peerIssuer: '', peerSha256: '' };
const originTls = { version: 'TLS 1.2', cipherSuite: 'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256', alpn: 'http/1.1',
  serverName: 'example.com', peerSubject: 'CN=example.com', peerIssuer: 'CN=Example CA', peerSha256: 'A'.repeat(64) };
const clientHello = { serverName: 'example.com', alpn: ['h2', 'http/1.1'], versions: ['TLS 1.3', 'TLS 1.2'] };

test('a record document carries the protocol and TLS state of both legs', () => {
  const parsed = records.parseRecordDocument(doc({
    clientProtocol: 'HTTP/2.0', originProtocol: 'HTTP/1.1', clientTls, originTls
  }));
  assert.equal(parsed.clientProtocol, 'HTTP/2.0');
  assert.equal(parsed.originProtocol, 'HTTP/1.1');
  assert.deepEqual(parsed.clientTls, clientTls);
  assert.deepEqual(parsed.originTls, originTls);
  assert.equal(parsed.clientHello, undefined, 'a completed handshake keeps no ClientHello diagnosis');
});

test('a refused client handshake keeps what the client offered before it gave up', () => {
  const parsed = records.parseRecordDocument(doc({
    method: 'CONNECT', status: 0, stage: 'client-tls', error: 'client tls handshake: remote error: tls: bad certificate',
    clientHello
  }));
  assert.deepEqual(parsed.clientHello, clientHello);
  assert.equal(parsed.clientTls, undefined, 'nothing was negotiated, so nothing may be reported as negotiated');
  assert.equal(parsed.originTls, undefined);
});

test('records written by older builds still parse and invent no protocol or TLS facts', () => {
  const parsed = records.parseRecordDocument(doc());
  assert.equal(parsed.clientProtocol, undefined);
  assert.equal(parsed.originProtocol, undefined);
  assert.equal(parsed.clientTls, undefined);
  assert.equal(parsed.originTls, undefined);
  assert.equal(parsed.clientHello, undefined);
  assert.equal(records.protocolSummary(parsed), '', 'a record that says nothing about protocols gets no protocol line');
  assert.deepEqual(records.tlsMetadataLines(parsed), []);
});

test('malformed TLS documents degrade to empty fields instead of failing the record', () => {
  const parsed = records.parseRecordDocument(doc({
    clientTls: { version: 7, cipherSuite: 'TLS_AES_128_GCM_SHA256' },
    clientHello: { serverName: 'example.com', alpn: 'h2', versions: [13] }
  }));
  assert.equal(parsed.clientTls.version, '', 'a non-string version reads as unknown, not as a number');
  assert.equal(parsed.clientTls.cipherSuite, 'TLS_AES_128_GCM_SHA256');
  assert.deepEqual(parsed.clientHello.alpn, [], 'a string is not a list of offered protocols');
  assert.deepEqual(parsed.clientHello.versions, []);
});

test('protocolSummary names the legs it knows and never guesses the missing one', () => {
  assert.equal(records.protocolSummary(records.parseRecordDocument(doc({ clientProtocol: 'HTTP/2.0', originProtocol: 'HTTP/1.1' }))),
    'HTTP/2.0 → HTTP/1.1');
  assert.equal(records.protocolSummary(records.parseRecordDocument(doc({ clientProtocol: 'HTTP/1.1' }))), '客户端 HTTP/1.1');
  assert.equal(records.protocolSummary(records.parseRecordDocument(doc({ originProtocol: 'HTTP/2.0' }))), '源站 HTTP/2.0');
});

test('tlsMetadataLines reports each leg separately and keeps a refused ClientHello', () => {
  const lines = records.tlsMetadataLines(records.parseRecordDocument(doc({
    clientProtocol: 'HTTP/2.0', originProtocol: 'HTTP/1.1', clientTls, originTls
  })));
  assert.ok(lines.some(line => line === 'HTTP 协议：客户端 HTTP/2.0 · 源站 HTTP/1.1'), lines.join('\n'));
  assert.ok(lines.some(line => line === '客户端 TLS：TLS 1.3 · TLS_AES_128_GCM_SHA256 · ALPN h2'), lines.join('\n'));
  assert.ok(lines.some(line => line === '源站 TLS：TLS 1.2 · TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256 · ALPN http/1.1'), lines.join('\n'));
  assert.ok(lines.some(line => line === `源站 TLS证书 SHA-256：${'A'.repeat(64)}`), lines.join('\n'));
  assert.ok(!lines.some(line => line.startsWith('ClientHello')), 'a completed handshake shows results, not offers');

  const refused = records.tlsMetadataLines(records.parseRecordDocument(doc({
    method: 'CONNECT', status: 0, stage: 'client-tls', clientHello: { serverName: '', alpn: [], versions: ['TLS 1.3'] }
  })));
  assert.deepEqual(refused, [
    'ClientHello SNI：（未发送）',
    'ClientHello ALPN：（未声明）',
    'ClientHello 版本：TLS 1.3'
  ], 'an empty offer is stated as empty rather than filled in');
});

test('the HAR export keeps the real client HTTP version and the TLS metadata as extensions', () => {
  const parsed = records.parseRecordDocument(doc({
    clientProtocol: 'HTTP/2.0', originProtocol: 'HTTP/1.1', clientTls, originTls, clientHello
  }));
  const entry = JSON.parse(records.recordsToHar([parsed])).log.entries[0];
  assert.equal(entry.request.httpVersion, 'HTTP/2.0', 'the client leg version is what the client actually spoke');
  assert.equal(entry._originHttpVersion, 'HTTP/1.1', 'HAR 1.2 has no origin-leg field, so it travels as an extension');
  assert.equal(entry._clientTls.cipherSuite, 'TLS_AES_128_GCM_SHA256');
  assert.equal(entry._originTls.peerSha256, 'A'.repeat(64));
  assert.deepEqual(entry._clientHello.alpn, ['h2', 'http/1.1']);

  const plain = JSON.parse(records.recordsToHar([records.parseRecordDocument(doc())])).log.entries[0];
  assert.equal(plain.request.httpVersion, 'HTTP/1.1', 'a record without a version keeps the previous default');
  assert.equal(plain._originHttpVersion, undefined);
  assert.equal(plain._clientTls, undefined);
  assert.equal(plain._originTls, undefined);
  assert.equal(plain._clientHello, undefined);
});

test('the capture page and the session detail show the decryption evidence', () => {
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.match(page, /tlsMetadataLines/, 'the capture page imports the evidence lines');
  assert.match(page, /this\.detailTlsLines\(\)/, 'the detail block lists the evidence of the selected record');
  assert.match(page, /protocolSummary\(record\)/, 'each list row names the protocols that were negotiated');

  const detail = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoSessionDetail.ets'), 'utf8');
  assert.match(detail, /tlsMetadataLines/);
  assert.match(detail, /this\.tlsLines\(\)/, 'the session detail shows the evidence of the selected record');

  // The ArkTS mirror must stay identical, or the shipped page loses the evidence.
  for (const relative of ['pages/MihomoMitm.ets', 'pages/MihomoSessionDetail.ets', 'data/MitmRecords.ets', 'data/MitmApi.ets']) {
    const source = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets', relative), 'utf8');
    const mirror = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/ets/mihomo', relative), 'utf8');
    assert.equal(mirror, source, `${relative} mirror is out of sync`);
  }
});

test('auto-passthrough tunnel records stay non-decrypted and render their downgrade reason', () => {
  const parsed = records.parseRecordDocument(doc({
    method: 'CONNECT',
    path: '',
    status: 0,
    tunneled: true,
    passthroughReason: 'tls_passthrough_after_certificate_rejection'
  }));
  assert.equal(parsed.passthroughReason, 'tls_passthrough_after_certificate_rejection');
  assert.equal(records.isDecryptedRecord(parsed), false, 'passthrough traffic must never count as decrypted');
  assert.equal(records.captureStateLabel(parsed), '自动直通');
  assert.match(records.recordLabel(parsed), /自动直通，未解密/);
  const lines = records.tlsMetadataLines(parsed);
  assert.ok(lines.some((line) => line.includes('Pinning') && line.includes('自动直通 10 分钟')), lines.join('\n'));
  const entry = JSON.parse(records.recordsToHar([parsed])).log.entries[0];
  assert.equal(entry._passthroughReason, 'tls_passthrough_after_certificate_rejection');

  const fallback = records.parseRecordDocument(doc({
    method: 'CONNECT',
    path: '',
    status: 0,
    tunneled: true,
    passthroughReason: 'tls_passthrough_client_hello_fallback'
  }));
  const fallbackLines = records.tlsMetadataLines(fallback);
  assert.ok(fallbackLines.some((line) => line.includes('回放 ClientHello')), fallbackLines.join('\n'));
});
