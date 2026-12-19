const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const engine = f.load('ScriptEngine', path.join(ROOT, 'mihomo/app/ets/script'));

const GOOD_SHA = '3a6b8a01e66b186d8be7832e7c6d2f36df640a4727a86372cb4650ecb63307bb';
const FILES = '/data/files';
const TARGET = '/data/files/engine/libmihomo_script.so';

function bytes(values) {
  return new Uint8Array(values).buffer;
}

function ioOf(overrides) {
  const calls = [];
  const base = {
    request: async (url) => {
      calls.push(['request', url]);
      return { ok: true, data: bytes([1, 2, 3]), error: '' };
    },
    write: (target, data) => {
      calls.push(['write', target, data.byteLength]);
      return true;
    },
    sha256: async () => GOOD_SHA,
    install: (target) => {
      calls.push(['install', target]);
      return { ok: true, error: '' };
    },
  };
  return { io: Object.assign(base, overrides || {}), calls };
}

test('enginePath joins filesDir and never escapes it', () => {
  assert.equal(engine.enginePath(FILES), TARGET);
});

test('engineUrlAllowed only accepts https', () => {
  assert.equal(engine.engineUrlAllowed('https://example.com/e.so'), true);
  assert.equal(engine.engineUrlAllowed('http://example.com/e.so'), false);
  assert.equal(engine.engineUrlAllowed('file:///data/e.so'), false);
  assert.equal(engine.engineUrlAllowed(''), false);
});

test('verifyEngineHash is case-insensitive and length-checked', () => {
  assert.equal(engine.verifyEngineHash(GOOD_SHA.toUpperCase(), GOOD_SHA), true);
  assert.equal(engine.verifyEngineHash('abc', GOOD_SHA), false);
  assert.equal(engine.verifyEngineHash(GOOD_SHA, GOOD_SHA.replace('3', '4')), false);
});

test('installEngine refuses non-https and missing sha before any IO', async () => {
  const { io, calls } = ioOf();
  const http = await engine.installEngine(io, 'http://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(http.ok, false);
  assert.match(http.error, /https/);
  const noSha = await engine.installEngine(io, 'https://example.com/e.so', '1234', FILES);
  assert.equal(noSha.ok, false);
  assert.equal(calls.length, 0);
});

test('installEngine rejects a hash mismatch without writing or loading', async () => {
  const { io, calls } = ioOf({ sha256: async () => 'f'.repeat(64) });
  const result = await engine.installEngine(io, 'https://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(result.ok, false);
  assert.match(result.error, /SHA-256 不匹配/);
  assert.equal(calls.filter(c => c[0] !== 'request').length, 0);
});

test('installEngine reports download failures', async () => {
  const { io } = ioOf({ request: async () => ({ ok: false, data: bytes([]), error: '下载失败：HTTP 404' }) });
  const result = await engine.installEngine(io, 'https://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(result.ok, false);
  assert.match(result.error, /404/);
});

test('installEngine writes then loads on the success path', async () => {
  const { io, calls } = ioOf();
  const result = await engine.installEngine(io, 'https://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(result.ok, true);
  assert.equal(result.path, TARGET);
  assert.deepEqual(calls.map(c => c[0]), ['request', 'write', 'install']);
  assert.equal(calls[1][1], TARGET);
  assert.equal(calls[2][1], TARGET);
});

test('installEngine surfaces write and load failures without faking success', async () => {
  const writeFail = ioOf({ write: () => false });
  const first = await engine.installEngine(writeFail.io, 'https://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(first.ok, false);
  assert.match(first.error, /写入/);
  assert.equal(writeFail.calls.filter(c => c[0] === 'install').length, 0);

  const loadFail = ioOf({ install: () => ({ ok: false, error: 'dlopen: not a shared object' }) });
  const second = await engine.installEngine(loadFail.io, 'https://example.com/e.so', GOOD_SHA, FILES);
  assert.equal(second.ok, false);
  assert.match(second.error, /dlopen/);
});

function bundledOf(overrides) {
  const calls = [];
  const base = {
    readBundled: async () => {
      calls.push(['readBundled']);
      return bytes([7, 8, 9]);
    },
    write: (target, data) => {
      calls.push(['write', target, data.byteLength]);
      return true;
    },
    install: (target) => {
      calls.push(['install', target]);
      return { ok: true, error: '' };
    },
  };
  return { io: Object.assign(base, overrides || {}), calls };
}

test('bundled engine path points at the shipped rawfile', () => {
  assert.equal(engine.BUNDLED_ENGINE_PATH, 'engine/libmihomo_script.so');
});

test('installBundledEngine reads, writes and loads without network or hash', async () => {
  const { io, calls } = bundledOf();
  const result = await engine.installBundledEngine(io, FILES);
  assert.equal(result.ok, true);
  assert.equal(result.path, TARGET);
  assert.deepEqual(calls.map(c => c[0]), ['readBundled', 'write', 'install']);
  assert.equal(calls[1][1], TARGET);
  assert.equal(calls[2][1], TARGET);
});

test('installBundledEngine reports empty, unreadable, write and load failures', async () => {
  const empty = await engine.installBundledEngine(bundledOf({ readBundled: async () => bytes([]) }).io, FILES);
  assert.equal(empty.ok, false);
  assert.match(empty.error, /为空/);

  const unreadable = await engine.installBundledEngine(
    bundledOf({ readBundled: async () => { throw new Error('rawfile missing'); } }).io, FILES);
  assert.equal(unreadable.ok, false);
  assert.match(unreadable.error, /rawfile missing/);

  const writeFail = bundledOf({ write: () => false });
  const first = await engine.installBundledEngine(writeFail.io, FILES);
  assert.equal(first.ok, false);
  assert.match(first.error, /写入/);
  assert.equal(writeFail.calls.filter(c => c[0] === 'install').length, 0);

  const loadFail = bundledOf({ install: () => ({ ok: false, error: 'dlopen: bad elf' }) });
  const second = await engine.installBundledEngine(loadFail.io, FILES);
  assert.equal(second.ok, false);
  assert.match(second.error, /dlopen/);
});
