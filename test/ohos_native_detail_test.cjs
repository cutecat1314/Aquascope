const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

function models() { return fixture().load('../nativeui/NativeDetailModels'); }
function packet(m, type, fields = {}) {
  return JSON.stringify(Object.assign(new m[type](), { id: 'live', side: 'response' }, fields));
}

test('detail codecs accept bounded duplicate headers, proxy errors and streaming pages', () => {
  const m = models();
  const query = Object.assign(new m.NativeDetailQuery(), { id: 'live' });
  const meta = m.NativeDetailCodec.meta(packet(m, 'NativeDetailMeta', {
    status: -4, reason: 'Connection aborted', headers: [
      { name: 'Set-Cookie', value: 'a=1', clipped: false },
      { name: 'Set-Cookie', value: 'b=2', clipped: false }
    ], headerTotal: 2, headerNext: 2, streaming: true
  }), query);
  assert.deepEqual(meta.headers.map(h => h.value), ['a=1', 'b=2']);
  assert.equal(meta.status, -4);
  assert.equal(meta.streaming, true);
  const body = m.NativeDetailCodec.body(packet(m, 'NativeBodyPage', {
    text: '中文🙂', next: 10, total: 10, sourceTotal: 20, clipped: true
  }), query);
  assert.equal(body.text, '中文🙂');
});

test('stale request identities, malformed pagination and oversized detail data are rejected', () => {
  const m = models();
  const q = Object.assign(new m.NativeDetailQuery(), { id: 'live' });
  for (const fields of [{ id: 'old' }, { side: 'request' }, { version: 2 },
    { headerNext: 1 }, { headerOffset: 2, headerNext: 1 },
    { headers: [{ name: 'x', value: 'y'.repeat(4098), clipped: false }] }, { headers: null }]) {
    assert.throws(() => m.NativeDetailCodec.meta(packet(m, 'NativeDetailMeta', fields), q));
  }
  for (const fields of [{ offset: -1 }, { offset: 2, next: 1, total: 2 },
    { next: 3, total: 2 }, { next: 0.5, total: 2 }, { mode: 'execute' }, { text: 'x'.repeat(128 * 1024 + 1) }]) {
    assert.throws(() => m.NativeDetailCodec.body(packet(m, 'NativeBodyPage', fields), q));
  }
  assert.throws(() => m.NativeDetailCodec.body('x'.repeat(1024 * 1024 + 1), q));
});

test('frame metadata preserves direction, opcode, FIN and validates payload bounds', () => {
  const m = models();
  const q = Object.assign(new m.NativeDetailQuery(), { id: 'live' });
  const frame = { index: 0, opcode: 2, fin: false, fromClient: true, time: '2026-11-14T00:00:00Z',
    bytes: 65536, text: '00000000  61 62', clipped: true };
  const value = { total: 1, next: 1, items: [frame] };
  assert.deepEqual(m.NativeDetailCodec.frames(packet(m, 'NativeFramePage', value), q).items[0], frame);
  for (const fields of [{ ...value, next: 2 }, { ...value, offset: 2 },
    { ...value, items: [{ ...frame, index: 1 }] }, { ...value, items: [{ ...frame, opcode: 16 }] },
    { ...value, items: [{ ...frame, bytes: -1 }] }, { ...value, items: [{ ...frame, fromClient: 1 }] }]) {
    assert.throws(() => m.NativeDetailCodec.frames(packet(m, 'NativeFramePage', fields), q));
  }
});

test('native configuration and toolbox parsers reject unknown states and mismatched operations', () => {
  const m = models();
  const config = Object.assign(new m.NativeConfigState(), {
    rules: ['block', 'rewrite', 'map', 'crypto', 'scripts', 'breakpoint'].map(id => ({ id, enabled: true, count: 3 }))
  });
  assert.equal(m.NativeDetailCodec.config(JSON.stringify(config)).rules.length, 6);
  for (const change of [{ port: -1 }, { theme: 'other' }, { rules: [{ id: 'unknown', enabled: true, count: 1 }] },
    { rules: [config.rules[0], config.rules[0]] }, { clearConfirm: 'yes' }]) {
    assert.throws(() => m.NativeDetailCodec.config(JSON.stringify({ ...config, ...change })));
  }
  const tool = JSON.stringify({ version: 1, operation: 'hex.decode', output: '中文' });
  assert.equal(m.NativeDetailCodec.tool(tool, 'hex.decode').output, '中文');
  assert.throws(() => m.NativeDetailCodec.tool(tool, 'hex.encode'));
});

test('native navigation retains list data and releases detail previews when leaving details', async () => {
  const f = fixture();
  const { NativeUiStore: ui } = f.load('../nativeui/NativeUiStore');
  const calls = [];
  ui.initialize();
  ui.bind({ setMethodCallHandler() {}, invokeMethod(method, args, reply) { calls.push(method); reply.success(true); } });
  ui.openDetails('live');
  assert.equal(f.storage.get('nativeUiScreen'), 'detail');
  assert.equal(f.storage.get('nativeUiDetailId'), 'live');
  assert.equal(ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'capture');
  await tick();
  ui.navigate('tools');
  ui.openTool('json');
  assert.equal(f.storage.get('nativeUiScreen'), 'tool');
  assert.equal(ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'tools');
  ui.backNative();
  assert.equal(ui.backNative(), false);
  assert.throws(() => ui.navigate('unknown'));
  assert.throws(() => ui.openTool('shell'));
  assert.throws(() => ui.openDetails(''));
  ui.dispose();
});

test('native feature editors share the duplicate-navigation guard', async () => {
  const f = fixture();
  const { NativeUiStore: ui } = f.load('../nativeui/NativeUiStore');
  ui.initialize();
  ui.perform('openFeature', 'http');
  // The first navigation is still in flight, so the next two are ignored.
  ui.perform('openFeature', 'websocket');
  ui.perform('openSection', 'settings');
  assert.equal(ui.navigating, true);
  await tick();
  assert.equal(ui.navigating, false, 'the guard releases once the first navigation settles');
  ui.perform('openFeature', 'websocket');
  assert.equal(ui.navigating, true);
  await tick();
  ui.dispose();
});

test('all native labels are present in English and Chinese resource sets', () => {
  const dir = 'ohos/entry/src/main/ets/nativeui';
  const required = new Set(fs.readdirSync(dir).filter(n => n.endsWith('.ets')).flatMap(name =>
    [...fs.readFileSync(`${dir}/${name}`, 'utf8').matchAll(/\$r\('app\.string\.(native_[^']+)'/g)].map(m => m[1])));
  for (const locale of ['base', 'en_US', 'zh_CN']) {
    const values = JSON.parse(fs.readFileSync(`ohos/entry/src/main/resources/${locale}/element/string.json`, 'utf8')).string;
    const names = new Set(values.map(v => v.name));
    assert.equal(names.size, values.length, `duplicate resource in ${locale}`);
    for (const name of required) assert(names.has(name), `${locale}: ${name}`);
  }
});
