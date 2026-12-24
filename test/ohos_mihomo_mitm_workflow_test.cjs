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
const rewriteStore = f.load('MitmRewriteStore', DATA_DIR);
const replay = f.load('MitmReplay', DATA_DIR);
const hooks = f.load('MitmHooks', DATA_DIR);

test('injectMitmRoutes adds global QUIC fallback and capture-all rules and stripMitmRoutes removes them cleanly', () => {
  const base = 'proxies: []\nrules:\n  - MATCH,DIRECT\n';
  // The host list is legacy and ignored: capture covers every host.
  const injected = routes.injectMitmRoutes(base, ['example.com', '*.api.test'], 8899, true);
  assert.equal(injected.applied, true);
  assert.match(injected.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT/);
  assert.match(injected.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.doesNotMatch(injected.text, /DOMAIN-SUFFIX|DOMAIN-WILDCARD/, 'no per-host allow-list rules remain');

  const stripped = routes.stripMitmRoutes(injected.text);
  assert.equal(stripped.removed, 3, 'one proxy entry plus two global rules');
  assert.equal(stripped.text, base);
});

test('applyMitmRoutes captures every host even when the legacy host list is empty', () => {
  const base = 'proxies: []\nrules:\n  - MATCH,DIRECT\n';
  const injected = routes.applyMitmRoutes(base, true, [], 8899);
  assert.equal(injected.applied, true);
  assert.match(injected.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.match(injected.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT/);
  const noQuic = routes.applyMitmRoutes(base, true, [], 8899, false);
  assert.equal(noQuic.applied, true);
  assert.doesNotMatch(noQuic.text, /DST-PORT,443/);
  assert.match(noQuic.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
});

test('filterRecordsByFacet separates decrypted, error and POST records', () => {
  const sample = [
    { id: '1', startedAt: 1, durationMs: 10, host: 'a.com', method: 'GET', path: '/ok', status: 200, tunneled: false, truncated: false, reqBytes: 10, respBytes: 20, reqHeaders: {}, respHeaders: {} },
    { id: '2', startedAt: 2, durationMs: 12, host: 'b.com', method: 'POST', path: '/api', status: 500, tunneled: false, truncated: false, reqBytes: 30, respBytes: 40, reqHeaders: {}, respHeaders: {} },
    { id: '3', startedAt: 3, durationMs: 5, host: 'c.com', method: 'CONNECT', path: '', status: 0, tunneled: false, truncated: false, reqBytes: 0, respBytes: 0, reqHeaders: {}, respHeaders: {}, stage: 'client-tls', error: 'client tls handshake' },
  ];
  assert.equal(records.filterRecordsByFacet(sample, '', 'all').length, 3);
  assert.deepEqual(records.filterRecordsByFacet(sample, '', 'decrypted').map(r => r.id), ['1', '2'],
    'a CONNECT that never reached plaintext HTTP is not a decrypted exchange');
  assert.equal(records.captureStateLabel(sample[0]), '解密');
  assert.equal(records.captureStateLabel(sample[2]), '解密失败');
  assert.equal(records.recordLabel(sample[2]), 'CONNECT c.com（客户端拒绝代理证书）');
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

test('injectMitmRoutes with chainKernel adds mitm-out bypass listener and guards rules cleanly', () => {
  const base = 'proxies: []\nrules:\n  - MATCH,DIRECT\n';
  const injected = routes.injectMitmRoutes(base, ['api.example.com'], 8899, true, true);
  assert.equal(injected.applied, true);
  assert.match(injected.text, /listeners:\n  - \{name: mitm-out, type: http, port: 7892, listen: 127\.0\.0\.1\}/);
  assert.match(injected.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.match(injected.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT/);

  const stripped = routes.stripMitmRoutes(injected.text);
  assert.equal(stripped.removed, 4, 'proxy, listener and two global rules');
  assert.equal(stripped.text, base);
});

test('MitmRewriteStore validates and compiles reject, redirect, header and body rules into manifest', () => {
  const rules = [
    { id: '1', enabled: true, kind: 'reject', pattern: '^https://ads\\.test/', phase: 'response', action: 'reject-dict', target: '', value: '' },
    { id: '2', enabled: true, kind: 'redirect', pattern: '^https://old\\.test/(.*)', phase: 'request', action: '302', target: 'https://new.test/$1', value: '' },
    { id: '3', enabled: true, kind: 'header', pattern: '^https://api\\.test/', phase: 'response', action: 'set', target: 'X-Debug', value: '1' },
    { id: '4', enabled: true, kind: 'body', pattern: '^https://api\\.test/profile', phase: 'response', action: 'replace', target: '"vip":false', value: '"vip":true' },
    { id: '5', enabled: false, kind: 'reject', pattern: '^https://ignored\\.test/', phase: 'response', action: 'reject-200', target: '', value: '' },
  ];
  for (const r of rules) {
    assert.equal(rewriteStore.validateUserRewrite(r), '');
  }
  assert.notEqual(rewriteStore.validateUserRewrite({ ...rules[0], pattern: '[' }), '');

  const compiled = rewriteStore.compileUserRewrites(rules);
  assert.deepEqual(compiled.rewrites, [
    '^https://ads\\.test/ reject-dict 302',
    '^https://old\\.test/(.*) https://new.test/$1 302',
  ]);
  assert.equal(compiled.headerRewrites.length, 1);
  assert.equal(compiled.headerRewrites[0].name, 'X-Debug');
  assert.equal(compiled.bodyRewrites.length, 1);
  assert.equal(compiled.bodyRewrites[0].replacement, '"vip":true');

  const snap = hooks.buildHookManifest('', 'C:/tmp', { readText: () => ({ ok: false, text: '', reason: 'none' }) }, compiled.rewrites, undefined, null, {
    headerRewrites: compiled.headerRewrites,
    bodyRewrites: compiled.bodyRewrites,
  });
  assert.equal(snap.ok, true);
  const parsed = JSON.parse(snap.json);
  assert.equal(parsed.rewrites.length, 2);
  assert.equal(parsed.headerRewrites.length, 1);
  assert.equal(parsed.bodyRewrites.length, 1);
});

test('MitmReplay.buildReplayRequest strips hop-by-hop headers and preserves body', () => {
  const plan = replay.buildReplayRequest({
    id: '20',
    startedAt: 1700000000000,
    durationMs: 12,
    host: 'api.example.com',
    method: 'post',
    path: '/v1/echo',
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 11,
    respBytes: 11,
    reqHeaders: {
      Host: ['api.example.com'],
      'Content-Length': ['11'],
      Connection: ['keep-alive'],
      'Content-Type': ['application/json'],
      'X-Trace': ['abc'],
    },
    respHeaders: {},
  }, '{"ping":1}');
  assert.equal(plan.url, 'https://api.example.com/v1/echo');
  assert.equal(plan.method, 'POST');
  assert.deepEqual(plan.headers, [
    { name: 'Content-Type', value: 'application/json' },
    { name: 'X-Trace', value: 'abc' },
  ]);
  assert.equal(plan.body, '{"ping":1}');
});
