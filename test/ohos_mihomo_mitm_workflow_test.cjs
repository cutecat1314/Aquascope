// Unit tests for Stage 1 QUIC fallback rules and Stage 2 MITM developer workflow
// helpers (facet filtering, cURL export, HAR 1.2 export).
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA_DIR = path.join(ROOT, 'ohos/entry/src/main/ets/mihomo/data');
const f = fixture();
const routes = f.load('MitmRoutes', DATA_DIR);
const records = f.load('MitmRecords', DATA_DIR);

test('injectMitmRoutes optionally adds QUIC UDP/443 REJECT rules and stripMitmRoutes removes them cleanly', () => {
  const base = 'proxies: []\nrules:\n  - MATCH,DIRECT\n';
  const injected = routes.injectMitmRoutes(base, ['example.com', '*.api.test'], 8899, true);
  assert.equal(injected.applied, true);
  assert.match(injected.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\),\(DOMAIN-SUFFIX,example\.com\)\),REJECT/);
  assert.match(injected.text, /DOMAIN-SUFFIX,example\.com,MITM/);
  assert.match(injected.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\),\(DOMAIN-SUFFIX,api\.test\)\),REJECT/);
  assert.match(injected.text, /DOMAIN-SUFFIX,api\.test,MITM/);

  const stripped = routes.stripMitmRoutes(injected.text);
  assert.equal(stripped.removed, 5);
  assert.equal(stripped.text, base);
});

test('filterRecordsByFacet separates decrypted, error and POST records', () => {
  const sample = [
    { id: '1', startedAt: 1, durationMs: 10, host: 'a.com', method: 'GET', path: '/ok', status: 200, tunneled: false, truncated: false, reqBytes: 10, respBytes: 20, reqHeaders: {}, respHeaders: {} },
    { id: '2', startedAt: 2, durationMs: 12, host: 'b.com', method: 'POST', path: '/api', status: 500, tunneled: false, truncated: false, reqBytes: 30, respBytes: 40, reqHeaders: {}, respHeaders: {} },
    { id: '3', startedAt: 3, durationMs: 5, host: 'c.com', method: 'CONNECT', path: '', status: 0, tunneled: true, truncated: false, reqBytes: 0, respBytes: 0, reqHeaders: {}, respHeaders: {}, error: 'client tls handshake' },
  ];
  assert.equal(records.filterRecordsByFacet(sample, '', 'all').length, 3);
  assert.deepEqual(records.filterRecordsByFacet(sample, '', 'decrypted').map(r => r.id), ['1', '2']);
  assert.deepEqual(records.filterRecordsByFacet(sample, '', 'errors').map(r => r.id), ['2', '3']);
  assert.deepEqual(records.filterRecordsByFacet(sample, '', 'post').map(r => r.id), ['2']);
});

test('recordToCurl builds a shell-safe curl command preserving masked headers', () => {
  const rec = {
    id: '10',
    startedAt: 1700000000000,
    durationMs: 25,
    host: 'api.example.com',
    method: 'POST',
    path: "/v1/items?q=a'b",
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 12,
    respBytes: 24,
    reqHeaders: {
      Host: ['api.example.com'],
      Authorization: ['***'],
      'Content-Type': ['application/json']
    },
    respHeaders: {}
  };
  const cmd = records.recordToCurl(rec, '{"ok":true}');
  assert.match(cmd, /^curl -X POST 'https:\/\/api\.example\.com\/v1\/items\?q=a'\\''b'/);
  assert.match(cmd, /-H 'Authorization: \*\*\*'/);
  assert.match(cmd, /-H 'Content-Type: application\/json'/);
  assert.doesNotMatch(cmd, /-H 'Host:/);
  assert.match(cmd, /--data-raw '\{"ok":true\}'/);
});

test('recordsToHar emits a valid HAR 1.2 document with timings', () => {
  const harText = records.recordsToHar([{
    id: '11',
    startedAt: 1700000000000,
    durationMs: 42,
    host: 'api.example.com',
    method: 'GET',
    path: '/health',
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 50,
    respBytes: 100,
    reqHeaders: { Accept: ['application/json'] },
    respHeaders: { 'Content-Type': ['application/json'] },
    timing: { dnsMs: 2, connectMs: 5, tlsMs: 10, uploadMs: 1, waitMs: 20, downloadMs: 4, hooksMs: 0, totalMs: 42 }
  }]);
  const har = JSON.parse(harText);
  assert.equal(har.log.version, '1.2');
  assert.equal(har.log.entries.length, 1);
  assert.equal(har.log.entries[0].request.url, 'https://api.example.com/health');
  assert.equal(har.log.entries[0].response.status, 200);
  assert.equal(har.log.entries[0].timings.ssl, 10);
});
