// Per-application split tunnelling for the mihomo VPN: the pure model that turns
// the persisted mode + bundle list into the single trusted/blocked list VpnConfig
// accepts. Pins the mutual exclusivity, the self-exclusion of Aquascope and the
// platform's 256-entry ceiling so a bad filter can never dead-lock the tunnel.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const model = f.load('VpnAppFilter', path.join(ROOT, 'ohos/entry/src/main/ets/mihomo/data'));

const SELF = 'com.aquascope.app';

test('off keeps only the self exclusion', () => {
  const selection = model.buildVpnAppSelection({ mode: 'off', bundles: ['com.example.browser'] }, SELF);
  assert.equal(selection.mode, 'off');
  assert.deepEqual(selection.blockedApplications, [SELF]);
  assert.deepEqual(selection.trustedApplications, []);
});

test('allow proxies only the selected bundles', () => {
  const selection = model.buildVpnAppSelection(
    { mode: 'allow', bundles: ['com.example.browser', 'com.example.music'] }, SELF);
  assert.equal(selection.mode, 'allow');
  assert.deepEqual(selection.trustedApplications, ['com.example.browser', 'com.example.music']);
  assert.deepEqual(selection.blockedApplications, []);
});

test('allow never trusts Aquascope itself', () => {
  const selection = model.buildVpnAppSelection(
    { mode: 'allow', bundles: ['com.example.browser', SELF] }, SELF);
  assert.deepEqual(selection.trustedApplications, ['com.example.browser']);
});

test('block adds the self exclusion without duplicating it', () => {
  const selection = model.buildVpnAppSelection(
    { mode: 'block', bundles: ['com.example.browser', SELF] }, SELF);
  assert.equal(selection.mode, 'block');
  assert.deepEqual(selection.trustedApplications, []);
  assert.deepEqual(selection.blockedApplications, ['com.example.browser', SELF]);
});

test('an empty allow filter falls back to off instead of proxying nothing', () => {
  const selection = model.buildVpnAppSelection({ mode: 'allow', bundles: [] }, SELF);
  assert.equal(selection.mode, 'off');
  assert.deepEqual(selection.blockedApplications, [SELF]);
});

test('invalid mode names normalize to off', () => {
  assert.equal(model.normalizeVpnAppMode('allow'), 'allow');
  assert.equal(model.normalizeVpnAppMode('block'), 'block');
  assert.equal(model.normalizeVpnAppMode('ALLOW'), 'off');
  assert.equal(model.normalizeVpnAppMode(''), 'off');
});

test('bundle names reject junk and accept real package shapes', () => {
  assert.equal(model.isBundleName('com.example.app'), true);
  assert.equal(model.isBundleName('com.example.app_2'), true);
  assert.equal(model.isBundleName(' com.example.app '), true);
  assert.equal(model.isBundleName('com.example app'), false);
  assert.equal(model.isBundleName('2com.example'), false);
  assert.equal(model.isBundleName('../etc/passwd'), false);
  assert.equal(model.isBundleName(''), false);
});

test('parseBundleList splits, de-duplicates and drops invalid entries', () => {
  assert.deepEqual(
    model.parseBundleList('com.a.one, com.a.two; com.a.one\n 1bad bad/name com.a.three'),
    ['com.a.one', 'com.a.two', 'com.a.three']);
});

test('sanitizeVpnAppFilter caps at the platform limit and keeps order', () => {
  const many = [];
  for (let i = 0; i < 300; i++) many.push(`com.example.app${i}`);
  const clean = model.sanitizeVpnAppFilter('block', many);
  assert.equal(clean.mode, 'block');
  assert.equal(clean.bundles.length, model.VPN_APP_FILTER_LIMIT);
  assert.equal(clean.bundles[0], 'com.example.app0');
});

test('block mode reserves one slot for the self exclusion', () => {
  const many = [];
  for (let i = 0; i < 300; i++) many.push(`com.example.app${i}`);
  const selection = model.buildVpnAppSelection({ mode: 'block', bundles: many }, SELF);
  assert.equal(selection.blockedApplications.length, model.VPN_APP_FILTER_LIMIT);
  assert.equal(selection.blockedApplications[selection.blockedApplications.length - 1], SELF);
});

test('formatBundleList round-trips through parseBundleList', () => {
  const bundles = ['com.example.browser', 'com.example.music'];
  assert.deepEqual(model.parseBundleList(model.formatBundleList(bundles)), bundles);
});

test('default filter is off with no selected bundles', () => {
  assert.deepEqual(model.defaultVpnAppFilter(), { mode: 'off', bundles: [] });
});

test('vpnAppFilterLimitForMode reserves one slot for self in block mode only', () => {
  assert.equal(model.vpnAppFilterLimitForMode('block', SELF), model.VPN_APP_FILTER_LIMIT - 1);
  assert.equal(model.vpnAppFilterLimitForMode('allow', SELF), model.VPN_APP_FILTER_LIMIT);
  assert.equal(model.vpnAppFilterLimitForMode('off', SELF), model.VPN_APP_FILTER_LIMIT);
  assert.equal(model.vpnAppFilterLimitForMode('block', ''), model.VPN_APP_FILTER_LIMIT);
});

test('VpnAppFilterStore round-trips saved filters and falls back on corrupted preferences', async () => {
  const kv = new Map();
  let flushed = 0;
  let shouldThrow = false;
  const storeFixture = fixture();
  storeFixture.stubs['@kit.ArkData'] = {
    preferences: {
      async getPreferences(_ctx, name) {
        assert.equal(name, 'aquascope.vpn.filter');
        if (shouldThrow) throw new Error('disk io error');
        return {
          async get(key, def) { return kv.has(key) ? kv.get(key) : def; },
          async put(key, val) { kv.set(key, val); },
          async flush() { flushed += 1; }
        };
      }
    }
  };
  const filterStore = storeFixture.load('VpnAppFilterStore', path.join(ROOT, 'ohos/entry/src/main/ets/mihomo/data'));

  assert.deepEqual(await filterStore.loadVpnAppFilter({}), { mode: 'off', bundles: [] });

  await filterStore.saveVpnAppFilter({}, {
    mode: 'allow',
    bundles: ['com.example.browser', 'bad/name', 'com.example.browser', 'com.example.music']
  });
  assert.equal(flushed, 1);
  assert.deepEqual(await filterStore.loadVpnAppFilter({}), {
    mode: 'allow',
    bundles: ['com.example.browser', 'com.example.music']
  });

  // Corrupted stored values normalize cleanly without crashing.
  kv.set('filter.mode', 'INVALID_MODE');
  kv.set('filter.bundles', '123bad com.ok.app ../evil');
  assert.deepEqual(await filterStore.loadVpnAppFilter({}), {
    mode: 'off',
    bundles: ['com.ok.app']
  });

  // Unreadable preferences store falls back to default filter.
  shouldThrow = true;
  assert.deepEqual(await filterStore.loadVpnAppFilter({}), { mode: 'off', bundles: [] });
});
