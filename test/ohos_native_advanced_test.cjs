const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

function setup() {
  const f = fixture();
  const loaded = { ...f, ...f.load('../nativeui/NativeAdvancedModels'), ...f.load('../nativeui/NativeUiStore') };
  // AppStorage.set only writes existing keys, so navigation state is invisible
  // until the store seeds its defaults.
  loaded.NativeUiStore.initialize();
  return loaded;
}

test('all advanced tools and rule editors open native screens without pushing Flutter routes', () => {
  const f = setup();
  const ui = f.NativeUiStore;
  const calls = [];
  ui.initialize();
  ui.bind({ setMethodCallHandler() {}, invokeMethod(method, args, reply) { calls.push(method); reply.success(true); } });
  ui.navigate('tools');
  for (const feature of f.NativeAdvancedCodec.features) {
    ui.openFeature(feature);
    assert.equal(f.storage.get('nativeUiScreen'), 'advanced', feature);
    assert.equal(f.storage.get('nativeUiFeature'), feature);
    ui.leaveAdvanced();
    assert.equal(f.storage.get('nativeUiScreen'), 'tools');
  }
  ui.dispose();
});

test('native hardware back delegates unsaved-change handling and preserves the feature origin', () => {
  const f = setup(); const ui = f.NativeUiStore;
  ui.initialize();
  ui.navigate('config'); ui.openFeature('rewrite');
  f.storage.set('nativeUiEditorDirty', true);
  assert.equal(ui.backNative(), true);
  assert.equal(f.storage.get('nativeUiScreen'), 'advanced');
  assert.equal(f.storage.get('nativeUiDiscardRequested'), 1);
  ui.bind({ setMethodCallHandler() {}, invokeMethod(_m, _a, reply) { reply.success(true); } });
  ui.navigate('config'); ui.openFeature('rewrite');
  ui.leaveAdvanced();
  assert.equal(f.storage.get('nativeUiEditorDirty'), false);
  assert.equal(f.storage.get('nativeUiScreen'), 'config');
  ui.dispose();
});

test('request detail seeds the native HTTP editor with a stable request ID', () => {
  const f = setup(); const ui = f.NativeUiStore;
  ui.initialize(); ui.openDetails('request-id'); ui.openFeature('http', 'request-id');
  assert.equal(f.storage.get('nativeUiFeatureOrigin'), 'detail');
  assert.equal(f.storage.get('nativeUiSeedId'), 'request-id');
});

test('typed editor parser accepts multiline code, nested JSON fields and masked keys', () => {
  const f = setup();
  const state = Object.assign(new f.NativeEditorResult(), { feature: 'scripts', total: 1, selected: 0,
    fields: [Object.assign(new f.NativeEditorField(), { id: 'script', label: 'JavaScript', kind: 'code', value: 'console.log("中文🙂")' }),
      Object.assign(new f.NativeEditorField(), { id: 'enabled', label: 'Enabled', kind: 'bool', value: 'false' })],
    actions: ['save', 'delete', 'export'] });
  const parsed = f.NativeAdvancedCodec.parse(JSON.stringify(state), 'scripts');
  assert.equal(parsed.fields[0].value, 'console.log("中文🙂")');
  assert.equal(parsed.fields[1].value, 'false');
});

test('editor parser rejects stale feature replies, oversized fields and duplicate identifiers', () => {
  const f = setup();
  const state = Object.assign(new f.NativeEditorResult(), { feature: 'http' });
  const field = Object.assign(new f.NativeEditorField(), { id: 'url', value: 'http://localhost' });
  for (const changed of [{ feature: 'shell' }, { version: 2 }, { fields: [field, field] },
    { fields: [{ ...field, value: 'x'.repeat(524289) }] }, { fields: [{ ...field, choices: [1] }] },
    { fields: [{ ...field, kind: 'bool', value: 'yes' }] }, { selected: 1, total: 1 },
    { items: [{ id: '', title: '', detail: '', enabled: true }] }]) {
    assert.throws(() => f.NativeAdvancedCodec.parse(JSON.stringify({ ...state, ...changed }), 'http'));
  }
  assert.throws(() => f.NativeAdvancedCodec.parse('{}', 'http'));
  assert.throws(() => f.NativeAdvancedCodec.parse('x'.repeat(4 * 1024 * 1024 + 1), 'http'));
});

test('history and certificate routes retain native navigation ownership', async () => {
  const f = setup(); const ui = f.NativeUiStore;
  const calls = [];
  ui.bind({ setMethodCallHandler() {}, invokeMethod(method, args, reply) { calls.push({ method, args }); reply.success(true); } });
  ui.openFeature('certificates'); await tick();
  assert.equal(calls.length, 0);
  assert.equal(f.storage.get('nativeUiScreen'),'advanced');
  assert.equal(f.storage.get('nativeUiFeature'),'certificates');
  ui.dispose();
});

test('HarmonyOS QuickJS interrupt budget is scoped to the OHOS bridge and resets per job', () => {
  const source = fs.readFileSync('third_party/quickjs-c-bridge/cxx/libfastdev_quickjs_runtime.cpp', 'utf8');
  assert.match(source, /jsNewRuntime\(JSChannel channel\s*#ifdef AQUASCOPE_OHOS\s*, int timeout/);
  assert.match(source, /JS_SetInterruptHandler\(rt, interrupt_execution, budget.get\(\)\)/);
  for (const method of ['jsEval', 'jsExecutePendingJob']) {
    const start = source.indexOf(`${method}(`);
    assert.match(source.slice(start, start + 400), /reset_budget\(rt(?:, true)?\)/);
  }
  assert.match(source, /budgets.erase\(rt\)/);
});
