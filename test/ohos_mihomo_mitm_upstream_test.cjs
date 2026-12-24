// Upstream chain of the decrypted origin leg (`mitm.upstream` in the MITM
// preferences store, `Config.Upstream` of the Go proxy):
//   - the default is unchanged: an empty setting leaves the key out of the
//     config document, so the proxy dials origins directly;
//   - the page-side validation mirrors the proxy's first checks, and refuses
//     the proxy's own listener under every loopback spelling;
//   - the setting lives on its own key, so capture edits never rewrite it.
// Run with: node --test test/ohos_mihomo_mitm_upstream_test.cjs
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
const api = f.load('MitmApi', path.join(ROOT, 'mihomo/app/ets/data'));
const ctx = { filesDir: '/tmp/aquascope-mitm-upstream' };

test('buildConfig leaves the upstream key out while the setting is empty (default unchanged)', () => {
  const cfg = api.buildConfig('C:/files', true);
  assert.equal(Object.prototype.hasOwnProperty.call(cfg, 'upstream'), false);
  assert.equal(Object.prototype.hasOwnProperty.call(JSON.parse(JSON.stringify(cfg)), 'upstream'), false);
  // The two-argument form callers used before the setting existed is the same default.
  assert.deepEqual(api.buildConfig('C:/files', true, ''), cfg);
  assert.deepEqual(cfg.allowHosts, [], 'capture-all: the proxy intercepts every host');
});

test('buildConfig carries a trimmed upstream into the config document', () => {
  const cfg = api.buildConfig('C:/files', true, '  socks5://127.0.0.1:1080 ');
  assert.equal(cfg.upstream, 'socks5://127.0.0.1:1080');
  assert.equal(JSON.parse(JSON.stringify(cfg)).upstream, 'socks5://127.0.0.1:1080');
  // The rest of the document is not disturbed by the chain.
  const plain = api.buildConfig('C:/files', true);
  const copy = Object.assign({}, cfg);
  delete copy.upstream;
  assert.deepEqual(copy, plain);
});

test('validateUpstreamSetting accepts what the proxy accepts and reports the rest', () => {
  const check = text => mitmMod.validateUpstreamSetting(text, 8899);
  for (const ok of ['', '   ', 'http://127.0.0.1:7890', 'https://10.0.0.2:443',
    'https://user:pass@10.0.0.2:443', 'socks5://127.0.0.1:1080', 'socks5h://[::1]:1080',
    'HTTP://127.0.0.1:7890']) {
    assert.equal(check(ok), '', ok);
  }
  for (const [bad, why] of [
    ['ftp://127.0.0.1:21', /格式/],
    ['http://127.0.0.1:7890/path', /格式/],
    ['http://127.0.0.1:7890?x=1', /格式/],
    ['http://127.0.0.1:7890#f', /格式/],
    ['127.0.0.1:7890', /格式/],
    ['http://127.0.0.1', /端口/],
    ['socks5://127.0.0.1:abc', /端口/],
    ['http://', /格式/],
  ]) {
    assert.match(check(bad), why, bad);
  }
});

test('validateUpstreamSetting refuses the proxy own listener under every loopback spelling', () => {
  const check = text => mitmMod.validateUpstreamSetting(text, 8899);
  for (const bad of ['http://127.0.0.1:8899', 'http://localhost:8899', 'socks5://LOCALHOST:8899',
    'http://[::1]:8899', 'http://u:p@localhost:8899', 'socks5://127.0.0.1:8899']) {
    assert.match(check(bad), /自己的监听地址/, bad);
  }
  // The same address on another port is a different proxy, and another port on
  // this host is not this listener.
  assert.equal(check('http://127.0.0.1:7890'), '');
  assert.equal(mitmMod.validateUpstreamSetting('http://127.0.0.1:8899', 7890), '');
});

test('the upstream setting defaults to empty and survives capture edits', async () => {
  let prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.upstream, '');
  assert.equal(Object.prototype.hasOwnProperty.call(prefs, 'upstream'), true);

  await mitmMod.saveUpstreamSetting(ctx, '  http://127.0.0.1:7890 ');
  prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.upstream, 'http://127.0.0.1:7890');

  await mitmMod.saveMitmPrefs(ctx, true, ['a.example.com']);
  await mitmMod.saveScriptSwitch(ctx, false);
  prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.upstream, 'http://127.0.0.1:7890');
  assert.deepEqual(prefs.hosts, ['a.example.com']);
  assert.equal(prefs.scriptsEnabled, false);

  // An empty string turns the chain off again.
  await mitmMod.saveUpstreamSetting(ctx, '');
  prefs = await mitmMod.loadMitmPrefs(ctx);
  assert.equal(prefs.upstream, '');
});
