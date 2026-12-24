// Session detail reads MITM records from the capture directory: the proxy may
// run in the VPN extension process, so only the files on disk are visible to
// both processes. These tests cover the pure parsing/matching helpers and the
// IO seam that reads the directory.
// Run with: node --test test/ohos_mihomo_session_detail_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const mod = f.load('MitmRecords', path.join(ROOT, 'mihomo/app/ets/data'));

function record(overrides) {
  return Object.assign({
    id: '1000-1',
    startedAt: 1000,
    durationMs: 12,
    host: 'example.com',
    method: 'GET',
    path: '/a',
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 10,
    respBytes: 20,
    reqHeaders: {},
    respHeaders: {},
    reqBodyFile: undefined,
    respBodyFile: undefined,
    error: undefined,
  }, overrides);
}

function doc(overrides) {
  const base = {
    id: '1000-1',
    startedAt: 1000,
    durationMs: 12,
    host: 'example.com',
    method: 'GET',
    path: '/a',
    status: 200,
    tunneled: false,
    truncated: false,
    reqBytes: 10,
    respBytes: 20,
    reqHeaders: { Host: ['example.com'] },
    respHeaders: { 'Content-Type': ['text/html'] },
  };
  return JSON.stringify(Object.assign(base, overrides));
}

test('normalizeHost drops port, trailing dot and case', () => {
  assert.equal(mod.normalizeHost('Example.COM:443'), 'example.com');
  assert.equal(mod.normalizeHost('example.com.'), 'example.com');
  assert.equal(mod.normalizeHost('  Example.com:8080 '), 'example.com');
  assert.equal(mod.normalizeHost('[::1]:443'), '::1');
  assert.equal(mod.normalizeHost('example.com'), 'example.com');
  assert.equal(mod.normalizeHost(''), '');
});

test('hostMatches compares hosts, not host:port pairs', () => {
  assert.equal(mod.hostMatches('example.com:443', 'EXAMPLE.com'), true);
  assert.equal(mod.hostMatches('other.com', 'example.com'), false);
  assert.equal(mod.hostMatches('', 'example.com'), false);
  assert.equal(mod.hostMatches('example.com', ''), false);
});

test('parseRecordDocument reads a full record', () => {
  const parsed = mod.parseRecordDocument(doc({
    reqBodyFile: '/data/1000-1.req',
    respBodyFile: '/data/1000-1.resp',
    error: 'origin reset',
    tunneled: true,
    truncated: true,
  }));
  assert.notEqual(parsed, null);
  assert.equal(parsed.id, '1000-1');
  assert.equal(parsed.startedAt, 1000);
  assert.equal(parsed.durationMs, 12);
  assert.equal(parsed.host, 'example.com');
  assert.equal(parsed.method, 'GET');
  assert.equal(parsed.path, '/a');
  assert.equal(parsed.status, 200);
  assert.equal(parsed.tunneled, true);
  assert.equal(parsed.truncated, true);
  assert.equal(parsed.reqBytes, 10);
  assert.equal(parsed.respBytes, 20);
  assert.deepEqual(parsed.reqHeaders, { Host: ['example.com'] });
  assert.deepEqual(parsed.respHeaders, { 'Content-Type': ['text/html'] });
  assert.equal(parsed.reqBodyFile, '/data/1000-1.req');
  assert.equal(parsed.respBodyFile, '/data/1000-1.resp');
  assert.equal(parsed.error, 'origin reset');
});

test('parseRecordDocument rejects unusable documents', () => {
  assert.equal(mod.parseRecordDocument(''), null);
  assert.equal(mod.parseRecordDocument('{not json'), null);
  assert.equal(mod.parseRecordDocument('null'), null);
  assert.equal(mod.parseRecordDocument('[]'), null);
  assert.equal(mod.parseRecordDocument(doc({ id: '' })), null);
  assert.equal(mod.parseRecordDocument(doc({ host: '' })), null);
});

test('parseRecordDocument tolerates missing and odd fields', () => {
  const parsed = mod.parseRecordDocument(JSON.stringify({
    id: '2000-1',
    host: 'example.com',
    reqHeaders: { Accept: 'text/plain', Cookie: ['a', 7, 'b'] },
    respHeaders: 'nope',
    startedAt: 'not a number',
  }));
  assert.notEqual(parsed, null);
  assert.equal(parsed.startedAt, 0);
  assert.equal(parsed.status, 0);
  assert.equal(parsed.tunneled, false);
  assert.deepEqual(parsed.reqHeaders, { Accept: ['text/plain'], Cookie: ['a', 'b'] });
  assert.deepEqual(parsed.respHeaders, {});
  assert.equal(parsed.reqBodyFile, undefined);
  assert.equal(parsed.error, undefined);
});

test('matchRecords keeps the host and sorts newest first', () => {
  const records = [
    record({ id: '1', startedAt: 100, host: 'example.com:443' }),
    record({ id: '2', startedAt: 300, host: 'EXAMPLE.com' }),
    record({ id: '3', startedAt: 200, host: 'other.com' }),
    record({ id: '4', startedAt: 400, host: 'example.com' }),
  ];
  const matched = mod.matchRecords(records, 'example.com');
  assert.deepEqual(matched.map(item => item.id), ['4', '2', '1']);
  assert.deepEqual(mod.matchRecords(records, ''), []);
  assert.deepEqual(mod.matchRecords([], 'example.com'), []);
});

test('headerLines flattens multi-value headers in name order', () => {
  assert.deepEqual(mod.headerLines({ 'Set-Cookie': ['a=1', 'b=2'], Accept: ['text/html'] }), [
    'Accept: text/html',
    'Set-Cookie: a=1, b=2',
  ]);
  assert.deepEqual(mod.headerLines({}), []);
});

test('recordLabel never invents a method or status for a tunnel', () => {
  assert.equal(mod.recordLabel(record({})), 'GET /a · 200');
  assert.equal(mod.recordLabel(record({ status: 0 })), 'GET /a');
  assert.equal(mod.recordLabel(record({ method: '', path: '' })), '— / · 200');
  assert.equal(mod.recordLabel(record({ method: '', path: '', status: 0 })), '— /');
  assert.equal(mod.recordLabel(record({ tunneled: true })), 'CONNECT example.com（隧道，未解密）');
  assert.equal(mod.recordLabel(record({ method: 'CONNECT', stage: 'client-tls', error: 'client tls handshake' })),
    'CONNECT example.com（客户端拒绝代理证书）');
  assert.equal(mod.recordFailureDetail(record({ method: 'CONNECT', stage: 'client-tls', error: 'client tls handshake' })),
    '失败于：客户端拒绝代理证书（client-tls）：client tls handshake');
});

test('bodyFile picks the requested side and tolerates absence', () => {
  const withBodies = record({ reqBodyFile: '/d/1.req', respBodyFile: '/d/1.resp' });
  assert.equal(mod.bodyFile(withBodies, 'request'), '/d/1.req');
  assert.equal(mod.bodyFile(withBodies, 'response'), '/d/1.resp');
  assert.equal(mod.bodyFile(record({}), 'request'), '');
  assert.equal(mod.bodyFile(record({}), 'response'), '');
});

test('formatClock renders local HH:mm:ss and dashes unknown times', () => {
  assert.equal(mod.formatClock(0), '—');
  assert.equal(mod.formatClock(-5), '—');
  const stamp = 1763370000123;
  const date = new Date(stamp);
  const pad = value => (value < 10 ? `0${value}` : `${value}`);
  assert.equal(
    mod.formatClock(stamp),
    `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`
  );
});

test('captureDir points at the directory the proxy writes to', () => {
  assert.equal(mod.captureDir('/data/files'), '/data/files/mihomo/mitm/capture');
});

test('parseQueryParams decodes URL query pairs and tolerates invalid escapes', () => {
  assert.deepEqual(mod.parseQueryParams('/search?q=hello+world&name=%E5%BC%A0%E4%B8%89&empty=&flag#frag'), [
    'q = hello world',
    'name = 张三',
    'empty = ',
    'flag = ',
  ]);
  assert.deepEqual(mod.parseQueryParams('/bad?k=%E0%A4%A'), ['k = %E0%A4%A']);
  assert.deepEqual(mod.parseQueryParams('/no-query'), []);
});

test('contentTypeBadge classifies response media types and stays silent on tunnels', () => {
  assert.equal(mod.contentTypeBadge(record({ respHeaders: { 'Content-Type': ['application/json; charset=utf-8'] } })), 'JSON');
  assert.equal(mod.contentTypeBadge(record({ respHeaders: { 'content-type': ['application/grpc+proto'] } })), 'PB');
  assert.equal(mod.contentTypeBadge(record({ respHeaders: { 'Content-Type': ['text/event-stream'] } })), 'SSE');
  assert.equal(mod.contentTypeBadge(record({ respHeaders: { 'Content-Type': ['image/webp'] } })), 'IMG');
  assert.equal(mod.contentTypeBadge(record({ tunneled: true, respHeaders: { 'Content-Type': ['application/json'] } })), '');
});

test('loadRecordsWith skips unusable files and returns newest first', () => {
  const files = {
    '1000-1.json': doc({ id: '1000-1', startedAt: 1000 }),
    '3000-1.json': doc({ id: '3000-1', startedAt: 3000 }),
    '2000-1.json': doc({ id: '2000-1', startedAt: 2000 }),
    'broken.json': '{not json',
    'no-id.json': doc({ id: '' }),
    '1000-1.req': 'body bytes are not a record',
  };
  const io = {
    list: dir => {
      assert.equal(dir, '/capture');
      return Object.keys(files);
    },
    readText: file => {
      const name = file.substring('/capture/'.length);
      if (name === '3000-1.json') {
        throw new Error('unreadable');
      }
      return files[name];
    },
  };
  const loaded = mod.loadRecordsWith(io, '/capture', 0);
  assert.deepEqual(loaded.map(item => item.id), ['2000-1', '1000-1']);
  assert.deepEqual(mod.loadRecordsWith(io, '/capture', 1).map(item => item.id), ['2000-1']);
});

test('loadRecordsWith treats a missing directory as no records', () => {
  const io = {
    list: () => { throw new Error('ENOENT'); },
    readText: () => { throw new Error('unreachable'); },
  };
  assert.deepEqual(mod.loadRecordsWith(io, '/missing', 200), []);
});
