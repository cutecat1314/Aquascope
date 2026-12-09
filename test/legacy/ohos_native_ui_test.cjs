const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

function nativeUi() {
  const f = fixture();
  const { NativeUiStore } = f.load('../nativeui/NativeUiStore');
  NativeUiStore.initialize();
  return { ...f, ui: NativeUiStore };
}
function row(id = 'one') {
  return { id, method: 'GET', host: 'example.com', path: '/test', url: 'https://example.com/test',
    status: 0, reason: '', time: '12:00:00', type: '', bytes: 0, duration: '' };
}
function state(items = [row()]) {
  return { version: 1, ready: true, fallback: false, running: true, busy: false,
    port: 9099, total: items.length, confirmClear: true, error: '', items };
}

test('native homepage waits for a real Dart snapshot and uses confirmed capture state', () => {
  const { ui, storage } = nativeUi();
  assert.equal(storage.get('nativeUiHome'), false);
  ui.apply(JSON.stringify(state()));
  assert.equal(storage.get('nativeUiHome'), true);
  assert.equal(storage.get('nativeUiRunning'), true);
  assert.equal(storage.get('nativeUiItems')[0].host, 'example.com');
});

test('native response updates reuse observable rows while removals prune the summary window', () => {
  const { ui, storage } = nativeUi();
  ui.apply(JSON.stringify(state()));
  const first = storage.get('nativeUiItems')[0];
  const updated = { ...row(), status: 200, bytes: 1024, type: 'JSON' };
  ui.apply(JSON.stringify(state([updated, row('two')])));
  assert.equal(storage.get('nativeUiItems')[0], first);
  assert.equal(first.status, 200);
  assert.equal(first.bytes, 1024);
  ui.apply(JSON.stringify(state([row('two')])));
  assert.deepEqual(storage.get('nativeUiItems').map(item => item.id), ['two']);
});

test('malformed snapshots are rejected before any displayed traffic is mutated', () => {
  const { ui, storage } = nativeUi();
  ui.apply(JSON.stringify(state()));
  const first = storage.get('nativeUiItems')[0];
  for (const invalid of [null, {}, { ...state(), version: 2 }, { ...state(), total: -1 },
    { ...state(), running: 'yes' }, state([row(), row()]),
    state([{ ...row(), status: -1000 }]), state([{ ...row(), bytes: -1 }]),
    state([{ ...row(), status: 200 }, { ...row('two'), host: null }]),
    state(Array.from({ length: 201 }, (_, i) => row(String(i))))]) {
    assert.throws(() => ui.apply(JSON.stringify(invalid)));
    assert.equal(storage.get('nativeUiItems')[0], first);
    assert.equal(first.status, 0);
  }
});

test('proxy error statuses remain visible instead of invalidating the entire native request list', () => {
  const { ui, storage } = nativeUi();
  for (const status of [-1, -3, -4]) {
    ui.apply(JSON.stringify(state([{ ...row(), status, reason: 'Connection aborted' }])));
    assert.equal(storage.get('nativeUiItems')[0].status, status);
    assert.equal(storage.get('nativeUiItems')[0].reason, 'Connection aborted');
  }
});

test('Flutter dialogs and detail routes take over the surface and restore native home on return', () => {
  const { ui, storage } = nativeUi();
  ui.apply(JSON.stringify({ ...state(), fallback: true }));
  assert.equal(storage.get('nativeUiHome'), false);
  assert.equal(ui.returnHome(), false, 'native back must leave modal handling to Flutter');
  ui.apply(JSON.stringify(state()));
  assert.equal(storage.get('nativeUiHome'), true);
});

test('all-features is a native route and survives incoming capture updates', () => {
  const { ui, storage } = nativeUi();
  ui.apply(JSON.stringify(state()));
  ui.showAllFeatures();
  ui.apply(JSON.stringify(state([row('two')])));
  assert.equal(storage.get('nativeUiHome'), true);
  assert.equal(storage.get('nativeUiScreen'), 'advanced');
  assert.equal(storage.get('nativeUiFeature'), 'features');
  ui.navigate('capture');
  assert.equal(ui.returnHome(), true);
  assert.equal(storage.get('nativeUiHome'), true);
});

test('native commands use SDK MethodResult callbacks and ignore duplicate completion', async () => {
  const { ui } = nativeUi();
  const calls = [];
  ui.bind({ setMethodCallHandler() {}, invokeMethod(method, args, reply) {
    calls.push({ method, args });
    reply.success(true);
    reply.error('late', 'must be ignored', null);
  } });
  assert.equal(await ui.invoke('setCapture', true), true);
  assert.deepEqual(calls, [{ method: 'setCapture', args: true }]);
  ui.dispose();
});

test('destroying an engine rejects pending navigation without changing a replacement UI', async () => {
  const { ui, storage } = nativeUi();
  let oldReply;
  ui.bind({ setMethodCallHandler() {}, invokeMethod(_method, _args, reply) { oldReply = reply; } });
  ui.perform('openRequest', 'one');
  ui.bind({ setMethodCallHandler() {}, invokeMethod() {} });
  ui.apply(JSON.stringify(state()));
  oldReply.error('late', 'old engine failed', null);
  await tick();
  assert.equal(storage.get('nativeUiHome'), true);
  assert.equal(storage.get('nativeUiError'), '');
  ui.dispose();
});

test('native command failures remain visible and clear the local busy guard', async () => {
  const { ui, storage } = nativeUi();
  ui.bind({ setMethodCallHandler() {}, invokeMethod(_method, _args, reply) { reply.error('denied', 'VPN rejected', null); } });
  ui.perform('setCapture', true);
  await tick();
  assert.match(storage.get('nativeUiError'), /VPN rejected/);
  assert.equal(storage.get('nativeUiBusy'), false);
  ui.dispose();
});

test('rapid native row taps open only one fallback route until it returns', async () => {
  const { ui } = nativeUi();
  const replies = [];
  ui.bind({ setMethodCallHandler() {}, invokeMethod(_method, _args, reply) { replies.push(reply); } });
  ui.perform('openRequest', 'one');
  ui.perform('openRequest', 'two');
  ui.perform('openSection', 'settings');
  assert.equal(replies.length, 1);
  replies[0].success(true);
  await tick();
  ui.perform('openRequest', 'two');
  assert.equal(replies.length, 2);
  ui.dispose();
  await tick();
});

test('native transport handles unknown methods and bad payloads with exactly one result', () => {
  const { ui } = nativeUi();
  const handler = new ui();
  const counts = { success: 0, error: 0, missing: 0 };
  const reply = { success() { counts.success++; }, error() { counts.error++; }, notImplemented() { counts.missing++; } };
  handler.onMethodCall({ method: 'snapshot', args: JSON.stringify(state()) }, reply);
  handler.onMethodCall({ method: 'snapshot', args: 'bad-json' }, reply);
  handler.onMethodCall({ method: 'unknown' }, reply);
  assert.deepEqual(counts, { success: 1, error: 1, missing: 1 });
});

test('migration keeps one hidden engine surface and all visible pages in ArkUI', () => {
  const source = fs.readFileSync('ohos/entry/src/main/ets/pages/Index.ets', 'utf8');
  assert.equal((source.match(/FlutterPage\(\{/g) || []).length, 1);
  assert.match(source, /shouldPauseWhenInvisible:\s*false/);
  assert.match(source, /NativeWorkspace\(\)/);
  assert.match(source, /visibility\(Visibility.Hidden\)/);
  assert.doesNotMatch(source, /EVENT_BACK_PRESS|nativeHome/);
  const workspace = fs.readFileSync('ohos/entry/src/main/ets/nativeui/NativeWorkspace.ets', 'utf8');
  assert.match(workspace, /NativeCaptureHome\(\)\.visibility/);
});
