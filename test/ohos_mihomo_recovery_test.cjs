const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const savedPath = '/module/files/mihomo/config.min.yaml';
const template = 'secret: __SECRET__\ntun:\n  file-descriptor: __TUN_FD__\n# saved policy\n';

function setup(saved) {
  const f = fixture();
  const files = new Map(saved === undefined ? [] : [[savedPath, saved]]);
  const handles = new Map();
  const writes = [];
  let next = 1;
  let rawReads = 0;
  const context = { filesDir: '/module/files', resourceManager: {
    async getRawFileContent() { rawReads++; return new TextEncoder().encode(template); },
  } };
  f.stubs['@ohos.util'] = { default: { TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) } } };
  f.stubs['@ohos.file.fs'] = { default: {
    OpenMode: { READ_WRITE: 2, CREATE: 64, TRUNC: 512 },
    accessSync: path => files.has(path),
    readTextSync: path => files.get(path),
    openSync(path) { const fd = next++; handles.set(fd, path); return { fd }; },
    writeSync(fd, text) { const path = handles.get(fd); writes.push(path); files.set(path, text); return text.length; },
    closeSync() {},
  } };
  f.stubs['@kit.ArkData'].preferences = { getPreferences: async () => ({ get: async () => 'x'.repeat(32) }) };
  f.stubs['libmihomo_napi.so'].default = { init: () => ({ ok: true }), start: () => ({ ok: true }) };
  f.stubs['../data/MihomoApi'] = { MihomoApi: class {
    async getVersion() { return { ok: true, data: { version: 'v1.19.35' } }; }
    async putStorage() { return { ok: true }; }
  } };
  return { ...f, files, writes, context, rawReads: () => rawReads };
}

test('recovery loads a saved policy without reading the packaged default', async () => {
  const f = setup(template);
  const config = await f.load('../mihomo/core/RawConfig').loadKernelConfig(f.context);
  assert.deepEqual(config, { text: template, source: 'persisted' });
  assert.equal(f.rawReads(), 0);
});

test('first startup reads the packaged default only when no saved file exists', async () => {
  const f = setup();
  const config = await f.load('../mihomo/core/RawConfig').loadKernelConfig(f.context);
  assert.equal(config.source, 'rawfile');
  assert.equal(config.text, template);
  assert.equal(f.rawReads(), 1);
});

test('an empty or rendered saved config fails without falling back or overwriting it', async () => {
  for (const saved of ['', 'secret: rendered-secret\ntun: { file-descriptor: 123 }']) {
    const f = setup(saved);
    await assert.rejects(f.load('../mihomo/core/RawConfig').loadKernelConfig(f.context), /saved mihomo config/);
    assert.equal(f.files.get(savedPath), saved);
    assert.equal(f.rawReads(), 0);
    assert.deepEqual(f.writes, []);
  }
});

test('controller startup preserves saved configuration bytes and records timing separately', async () => {
  const f = setup(template);
  const Controller = f.load('../mihomo/core/MihomoController').MihomoController;
  assert.equal((await new Controller(f.context).start('packaged replacement', 12)).ok, true);
  assert.equal(f.files.get(savedPath), template);
  assert.deepEqual(f.writes, ['/module/files/mihomo/p0-stages.json']);
});

test('first startup persists the unrendered template, excluding the credential and fd', async () => {
  const f = setup();
  const Controller = f.load('../mihomo/core/MihomoController').MihomoController;
  assert.equal((await new Controller(f.context).start(template, 12)).ok, true);
  assert.equal(f.files.get(savedPath), template);
  assert.equal(f.files.get(savedPath).includes('x'.repeat(32)), false);
});
