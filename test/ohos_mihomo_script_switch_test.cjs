// Master script switch (`mitm.scriptsEnabled` in the MITM preferences store):
//   - only the exact string `false` turns scripts off, so a missing or
//     unreadable value cannot silently disable hooks and scheduled tasks;
//   - the switch lives on its own key, so toggling capture or editing the host
//     list (`saveMitmPrefs`) never rewrites it.
// Run with: node --test test/ohos_mihomo_script_switch_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const values = new Map();
f.stubs['@kit.ArkData'].preferences = {
  getPreferences: async () => ({
    get: async (key, defValue) => (values.has(key) ? values.get(key) : defValue ?? ''),
    put: async (key, value) => { values.set(key, value); },
    delete: async key => { values.delete(key); },
    flush: async () => {},
  }),
};
const mitmMod = f.load('MitmRoutes', path.join(ROOT, 'mihomo/app/ets/data'));
const ctx = { filesDir: '/tmp/aquascope-script-switch' };

test('parseScriptSwitch only turns off on the exact string false', () => {
  assert.equal(mitmMod.parseScriptSwitch('true'), true);
  assert.equal(mitmMod.parseScriptSwitch('false'), false);
  assert.equal(mitmMod.parseScriptSwitch(''), true);
  assert.equal(mitmMod.parseScriptSwitch('garbage'), true);
});

test('a fresh install keeps scripts on', async () => {
  const prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.scriptsEnabled, true);
  assert.equal(prefs.enabled, false);
  assert.deepEqual(prefs.hosts, []);
});

test('saveScriptSwitch persists and survives capture edits', async () => {
  await mitmMod.saveScriptSwitch(ctx, false);
  let prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.scriptsEnabled, false);

  await mitmMod.saveMitmPrefs(ctx, true, ['a.example.com']);
  prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.scriptsEnabled, false);
  assert.equal(prefs.enabled, true);
  assert.deepEqual(prefs.hosts, ['a.example.com']);

  await mitmMod.saveScriptSwitch(ctx, true);
  prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.scriptsEnabled, true);
  assert.deepEqual(prefs.hosts, ['a.example.com']);
  assert.equal(prefs.enabled, true);
});
