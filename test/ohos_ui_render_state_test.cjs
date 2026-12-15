const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { fixture } = require('./support/native_runtime.cjs');

const root = path.resolve(__dirname, '..');

function setupStore() {
  const f = fixture();
  f.stubs['libaquascope_core.so'] = { default: {
    initialize: () => JSON.stringify({ ok: true, output: '', error: '' }),
    dispatch: () => JSON.stringify({ ok: true, output: '', error: '' }),
    dispatchAsync: async () => JSON.stringify({ ok: true, output: '', error: '' }),
    shutdown: () => {},
  } };
  f.stubs['@ohos.security.certManager'] = { default: {
    CertType: { CA_CERT_SYSTEM: 0 }, getCertificateStorePath: () => '/system/test-ca',
  } };
  const { NativeUiStore: ui } = f.load('../nativeui/NativeUiStore');
  ui.initialize();
  return { f, ui };
}

function snapshot() {
  return {
    version: 1, ready: true, fallback: false, running: false, busy: false, port: 9099,
    total: 1, confirmClear: true, error: '',
    presentation: { theme: 'dark', locale: 'zh_CN', accent: '#FF4A6CF7', bottomNavigation: true, pausedCount: 2 },
    items: [{
      id: '1', method: 'GET', host: 'example.test', path: '/', url: 'http://example.test/',
      status: 200, reason: 'OK', protocol: 'HTTP/1.1', time: '', type: '', bytes: 10, duration: '',
    }],
  };
}

function recordWrites(f) {
  const writes = [];
  const original = f.storage.set;
  f.storage.set = (key, value) => { writes.push(key); return original(key, value); };
  return { writes, restore: () => { f.storage.set = original; } };
}

test('an identical snapshot does not republish any UI state', () => {
  const { f, ui } = setupStore();
  const payload = JSON.stringify(snapshot());
  ui.apply(payload);
  const recorder = recordWrites(f);
  try {
    ui.apply(payload);
    assert.deepEqual(recorder.writes, [], 'idle polls must not notify linked components');
  } finally {
    recorder.restore();
  }
});

test('a snapshot writes only the keys that actually changed', () => {
  const { f, ui } = setupStore();
  ui.apply(JSON.stringify(snapshot()));
  const next = snapshot();
  next.running = true;
  next.total = 4;
  const recorder = recordWrites(f);
  try {
    ui.apply(JSON.stringify(next));
    assert.deepEqual(recorder.writes.sort(), ['nativeUiRunning', 'nativeUiTotal']);
  } finally {
    recorder.restore();
  }
});

test('the accent palette is recomputed only when its inputs change', () => {
  const { f, ui } = setupStore();
  const first = snapshot();
  ui.apply(JSON.stringify(first));
  const themed = snapshot();
  themed.presentation.accent = '#FFB30000';
  let recorder = recordWrites(f);
  try {
    ui.apply(JSON.stringify(themed));
    assert.ok(recorder.writes.includes('nativeUiConfiguredAccent'));
    assert.ok(recorder.writes.includes('nativeUiAppearance'));
    assert.ok(recorder.writes.includes('nativeUiAccent'), 'a new accent must repaint the palette');
    assert.equal(recorder.writes.includes('nativeUiPausedCount'), false, 'an unchanged breakpoint count must not be rewritten');
  } finally {
    recorder.restore();
  }
  recorder = recordWrites(f);
  try {
    ui.apply(JSON.stringify(themed));
    assert.deepEqual(recorder.writes, [], 'a repeated accent snapshot must not rerun the contrast search');
  } finally {
    recorder.restore();
  }
  recorder = recordWrites(f);
  try {
    ui.setSurfaceColor(0xFF000000);
    assert.ok(recorder.writes.includes('nativeUiDarkSurface'));
    assert.ok(recorder.writes.includes('nativeUiAccent'), 'switching the surface theme must repaint the palette');
  } finally {
    recorder.restore();
  }
});

test('editor state copies keep the document arrays instead of serializing them', () => {
  const f = fixture();
  const { NativeEditorResult } = f.load('../nativeui/NativeAdvancedModels');
  const { NativeEditorState } = f.load('../nativeui/NativeEditorState');
  const data = new NativeEditorResult();
  data.feature = 'javascript';
  data.fields = [{
    id: 'script', label: '', value: 'x'.repeat(200 * 1024), kind: 'code', choices: [], choiceLabels: [],
  }];
  data.actions = ['run'];
  data.items = [{ id: 'a', title: 't', detail: 'd', enabled: true }];
  data.output = 'out'; data.token = 'token'; data.target = 'target'; data.route = 'detail';
  data.routeTarget = 'record'; data.selected = 0; data.offset = 1; data.total = 2; data.connected = true;
  const copy = NativeEditorState.copy(data);
  assert.notEqual(copy, data, 'the form screen needs a new state identity');
  assert.equal(copy.fields, data.fields, 'field objects are edited in place, so they stay shared');
  assert.equal(copy.fields[0].value.length, 200 * 1024);
  assert.equal(copy.actions, data.actions);
  assert.equal(copy.items, data.items);
  assert.equal(copy.output, data.output);
  assert.equal(copy.feature, 'javascript');
  assert.equal(copy.token, 'token');
  assert.equal(copy.routeTarget, 'record');
  assert.equal(copy.selected, 0);
  assert.equal(copy.offset, 1);
  assert.equal(copy.total, 2);
  assert.equal(copy.connected, true);
  copy.fields[0].value = 'edited';
  assert.equal(data.fields[0].value, 'edited');
});

test('an unchanged detail page is not rebound on every poll', () => {
  const f = fixture();
  const { NativeDetailCodec } = f.load('../nativeui/NativeDetailModels');
  const meta = (overrides = {}) => ({
    version: 1, id: '7', side: 'response', available: true, method: 'GET', url: 'http://example.test/',
    protocol: 'HTTP/1.1', connection: '12:00 · ↑10 B · ↓3 B', status: 200, reason: 'OK', time: '12:00',
    headers: [{ name: 'content-type', value: 'text/plain', clipped: false }],
    headerOffset: 0, headerNext: 1, headerTotal: 1, bodyBytes: 3, frames: 0, streaming: false,
    signature: '7:3:0:200',
    ...overrides,
  });
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta()), true);
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({ status: 500 })), false);
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({ reason: 'Created' })), false);
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({
    headers: [{ name: 'content-type', value: 'application/json', clipped: false }],
  })), false, 'late headers with a stable signature must still reach the page');
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({
    headers: [{ name: 'content-type', value: 'text/plain', clipped: true }],
  })), false);
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({ headers: [] })), false);
  assert.equal(NativeDetailCodec.sameMeta(meta(), meta({ signature: '7:4:0:200' })), false);
});

test('no ArkUI screen copies editor state through a JSON round-trip', () => {
  const dir = path.join(root, 'ohos/entry/src/main/ets/nativeui');
  const offenders = fs.readdirSync(dir)
    .filter((name) => name.endsWith('.ets'))
    .filter((name) => /JSON\.parse\(JSON\.stringify\(this\.data\)\)/.test(fs.readFileSync(path.join(dir, name), 'utf8')));
  assert.deepEqual(offenders, [], 'per-keystroke document serialization came back: ' + offenders.join(', '));
});
