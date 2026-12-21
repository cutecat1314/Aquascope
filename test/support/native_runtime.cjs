// Execute actual ArkTS modules with the Harmony SDK's TypeScript compiler.
// Native APIs are supplied explicitly by each test; no UI engine is emulated.
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '../..');
const propertiesPath = path.join(root, 'ohos/local.properties');
// CI supplies the SDK explicitly; never read local.properties in that case.
const properties = !process.env.DEVECO_SDK_HOME && fs.existsSync(propertiesPath)
  ? fs.readFileSync(propertiesPath, 'utf8') : '';
const sdk = process.env.DEVECO_SDK_HOME || properties.match(/^hwsdk.dir=(.+)$/m)?.[1].trim().replace(/\\\\/g, '\\');
if (!sdk) throw new Error('Set DEVECO_SDK_HOME to run ArkTS SDK tests');
const ts = require(require.resolve('typescript', {
  paths: [path.join(root, 'ohos'), path.join(sdk, 'default/openharmony/ets/build-tools/ets-loader')],
}));
const tick = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
  const stubs = {
    // Compile-time annotated syscap suppressions only; no runtime behavior.
    '@kit.BasicServicesKit': {
      SuppressWarnings: () => () => undefined,
      SuppressWarningsType: { COMPATIBILITY: 'compatibility', SYSCAP: 'syscap', PERMISSION: 'permission' },
    },
    // EntryAbility restores the appearance preference on startup. Tests that
    // exercise that path replace preferences; everyone else gets an empty store.
    '@kit.ArkData': {
      preferences: {
        getPreferences: async () => ({
          get: async () => undefined, put: async () => {}, flush: async () => {},
        }),
      },
    },
  };
  const cache = new Map();
  const values = new Map();
  const storage = {
    setOrCreate(key, value) { values.set(key, value); return true; },
    set(key, value) { if (!values.has(key)) return false; values.set(key, value); return true; },
    get(key) { return values.get(key); },
  };
  function load(file, base = path.join(root, 'ohos/entry/src/main/ets/backend')) {
    const filename = path.resolve(base, file + '.ets');
    if (cache.has(filename)) return cache.get(filename);
    const exports = {};
    cache.set(filename, exports);
    const output = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 },
    }).outputText;
    new Function('require', 'exports', 'Observed', 'AppStorage', '$r', 'canIUse', output)(name => {
      if (Object.hasOwn(stubs, name)) return stubs[name];
      if (name.startsWith('.')) return load(name, path.dirname(filename));
      throw new Error(`Native SDK dependency requires an explicit stub: ${name}`);
    }, exports, target => target, storage, name => ({ id: name }), () => true);
    return exports;
  }
  return { stubs, load, storage };
}
module.exports = { fixture, tick };
