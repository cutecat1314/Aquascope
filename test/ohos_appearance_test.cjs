// Behaviour tests for app-wide appearance and reduce-motion preferences.
// Covers parsing, round-trip persistence, synchronous cold-start read,
// AppStorage publication and corrupted-store fallback without needing a device.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const CONFIG_DIR = path.join(ROOT, 'ohos/entry/src/main/ets/mihomo/config');

function makeAppearanceFixture() {
  const kv = new Map();
  let flushed = 0;
  let failPrefs = false;
  let lastColorMode = null;
  let failColorMode = false;
  let lastLanguage = null;
  let failLanguage = false;

  const f = fixture();
  f.stubs['@kit.ArkData'] = {
    preferences: {
      async getPreferences(_ctx, name) {
        assert.equal(name, 'mihomo.appearance');
        if (failPrefs) throw new Error('prefs unavailable');
        return {
          async get(key, def) { return kv.has(key) ? kv.get(key) : def; },
          async put(key, val) { kv.set(key, val); },
          async flush() { flushed += 1; }
        };
      },
      getPreferencesSync(_ctx, opts) {
        assert.equal(opts.name, 'mihomo.appearance');
        if (failPrefs) throw new Error('prefs sync unavailable');
        return {
          getSync(key, def) { return kv.has(key) ? kv.get(key) : def; }
        };
      }
    }
  };
  f.stubs['@kit.AbilityKit'] = {
    ConfigurationConstant: {
      ColorMode: {
        COLOR_MODE_NOT_SET: -1,
        COLOR_MODE_DARK: 0,
        COLOR_MODE_LIGHT: 1
      }
    }
  };

  const mod = f.load('Appearance', CONFIG_DIR);
  const context = {
    getApplicationContext() {
      return {
        setColorMode(mode) {
          if (failColorMode) throw new Error('unsupported');
          lastColorMode = mode;
        },
        setLanguage(lang) {
          if (failLanguage) throw new Error('unsupported');
          lastLanguage = lang;
        }
      };
    }
  };

  return {
    mod,
    context,
    kv,
    appStorage: f.storage,
    getFlushed: () => flushed,
    getLastColorMode: () => lastColorMode,
    getLastLanguage: () => lastLanguage,
    setFailPrefs: (v) => { failPrefs = v; },
    setFailColorMode: (v) => { failColorMode = v; },
    setFailLanguage: (v) => { failLanguage = v; }
  };
}

test('parseAppearanceMode and appearanceLabel normalize unknown values to system', () => {
  const env = makeAppearanceFixture();
  assert.equal(env.mod.parseAppearanceMode('light'), 'light');
  assert.equal(env.mod.parseAppearanceMode('dark'), 'dark');
  assert.equal(env.mod.parseAppearanceMode('system'), 'system');
  assert.equal(env.mod.parseAppearanceMode('bogus'), 'system');
  assert.equal(env.mod.appearanceLabel('light'), '浅色');
  assert.equal(env.mod.appearanceLabel('dark'), '深色');
  assert.equal(env.mod.appearanceLabel('system'), '跟随系统');
});

test('appearance mode saves, restores and applies color mode safely', async () => {
  const env = makeAppearanceFixture();
  assert.equal(await env.mod.loadAppearanceMode(env.context), 'system');

  await env.mod.saveAppearanceMode(env.context, 'dark');
  assert.equal(env.getFlushed(), 1);
  assert.equal(await env.mod.loadAppearanceMode(env.context), 'dark');

  env.mod.applyAppearanceMode(env.context, 'dark');
  assert.equal(env.getLastColorMode(), 0);
  env.mod.applyAppearanceMode(env.context, 'light');
  assert.equal(env.getLastColorMode(), 1);
  env.mod.applyAppearanceMode(env.context, 'system');
  assert.equal(env.getLastColorMode(), -1);

  // Corrupted stored string falls back to system.
  env.kv.set('appearance.mode', 'unexpected');
  assert.equal(await env.mod.loadAppearanceMode(env.context), 'system');

  // Failing preferences store or unsupported setColorMode never throws.
  env.setFailPrefs(true);
  assert.equal(await env.mod.loadAppearanceMode(env.context), 'system');
  await env.mod.saveAppearanceMode(env.context, 'light');
  env.setFailColorMode(true);
  assert.doesNotThrow(() => env.mod.applyAppearanceMode(env.context, 'light'));
});

test('reduceMotion persists, reads synchronously for launch and publishes to AppStorage', async () => {
  const env = makeAppearanceFixture();
  assert.equal(env.mod.loadReduceMotionSync(env.context), false);
  assert.equal(await env.mod.loadReduceMotion(env.context), false);

  await env.mod.saveReduceMotion(env.context, true);
  assert.equal(env.mod.loadReduceMotionSync(env.context), true);
  assert.equal(await env.mod.restoreReduceMotion(env.context), true);
  assert.equal(env.appStorage.get(env.mod.MOTION_STORAGE_KEY), true);

  // Non-boolean corrupted values fall back to false (full motion).
  env.kv.set('appearance.motion.reduce', 'true');
  assert.equal(env.mod.loadReduceMotionSync(env.context), false);
  assert.equal(await env.mod.loadReduceMotion(env.context), false);

  // Store failure falls back to false without throwing.
  env.setFailPrefs(true);
  assert.equal(env.mod.loadReduceMotionSync(env.context), false);
  assert.equal(await env.mod.restoreReduceMotion(env.context), false);
  assert.equal(env.appStorage.get(env.mod.MOTION_STORAGE_KEY), false);
});

test('app language supports only zh-Hans and en-US with persistence and fallback', async () => {
  const env = makeAppearanceFixture();
  assert.deepEqual(env.mod.APP_LANGUAGES, ['zh-Hans', 'en-US']);
  assert.equal(env.mod.parseAppLanguage('zh-Hans'), 'zh-Hans');
  assert.equal(env.mod.parseAppLanguage('en-US'), 'en-US');
  assert.equal(env.mod.parseAppLanguage('en'), 'en-US');
  assert.equal(env.mod.parseAppLanguage('en_GB'), 'en-US');
  assert.equal(env.mod.parseAppLanguage('ja-JP'), 'zh-Hans');
  assert.equal(env.mod.languageLabel('zh-Hans'), '简体中文');
  assert.equal(env.mod.languageLabel('en-US'), 'English');
  assert.equal(env.mod.localize('zh-Hans', '设置', 'Settings'), '设置');
  assert.equal(env.mod.localize('en-US', '设置', 'Settings'), 'Settings');

  assert.equal(env.mod.loadAppLanguageSync(env.context), 'zh-Hans');
  assert.equal(await env.mod.loadAppLanguage(env.context), 'zh-Hans');

  await env.mod.saveAppLanguage(env.context, 'en-US');
  assert.equal(env.mod.loadAppLanguageSync(env.context), 'en-US');
  assert.equal(await env.mod.restoreAppLanguage(env.context), 'en-US');
  assert.equal(env.getLastLanguage(), 'en-US');
  assert.equal(env.appStorage.get(env.mod.LANGUAGE_STORAGE_KEY), 'en-US');

  // Failing setLanguage or preferences never throws.
  env.setFailLanguage(true);
  assert.doesNotThrow(() => env.mod.applyAppLanguage(env.context, 'zh-Hans'));
  assert.equal(env.appStorage.get(env.mod.LANGUAGE_STORAGE_KEY), 'zh-Hans');

  env.setFailPrefs(true);
  assert.equal(env.mod.loadAppLanguageSync(env.context), 'zh-Hans');
  assert.equal(await env.mod.loadAppLanguage(env.context), 'zh-Hans');
});
