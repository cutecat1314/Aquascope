// Run with: node --test test/ohos_vpn_test.cjs
// Uses the TypeScript compiler bundled with the project's HarmonyOS SDK.
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '../..');
const properties = fs.readFileSync(path.join(root, 'ohos/local.properties'), 'utf8');
const sdk = properties.match(/^hwsdk.dir=(.+)$/m)?.[1].trim().replace(/\\\\/g, '\\');
const ts = require(require.resolve('typescript', {
  paths: [path.join(root, 'ohos'), path.join(sdk, 'default/openharmony/ets/build-tools/ets-loader')],
}));
const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

function fixture() {
  const packets = [];
  const sent = [];
  const pendingRead = deferred();
  const counters = { destroyed: 0, reads: 0 };
  const connection = {
    create: async () => 10,
    destroy: async () => { counters.destroyed++; },
  };
  const tcp = {
    handlers: {},
    on(event, handler) { this.handlers[event] = handler; },
    off(event) { delete this.handlers[event]; },
    close: async () => {}, connect: async () => {},
    async send(options) {
      const bytes = Buffer.from(options.data);
      sent.push(bytes);
      if (bytes.toString().startsWith('CONNECT ')) {
        const response = Uint8Array.from(Buffer.from('HTTP/1.1 200 Connection established\r\n\r\n'));
        queueMicrotask(() => this.handlers.message?.({ message: response.buffer }));
      }
    },
  };
  const fileIo = {
    read: () => { counters.reads++; return pendingRead.promise; },
    write: async (_fd, buffer) => { packets.push(new Uint8Array(buffer)); return buffer.byteLength; },
  };
  const stubs = {
    'BuildProfile': { default: { DEBUG: false } },
    '@ohos.net.http': { default: {} },
    '@ohos.net.socket': { default: { constructTCPSocketInstance: () => ({
      connect: async () => {},
      send: async () => {},
      close: async () => {},
      on: () => {},
    }) } },
    '@ohos.base': { BusinessError: class extends Error {} },
    'libmihomo_napi.so': { default: {} },
    'libmihomo_mitm_napi.so': { default: {
      start: () => ({ ok: true, value: true }),
      stop: () => ({ ok: true, value: true }),
      status: () => ({ ok: true, value: '{"running":false}' }),
      recent: () => ({ ok: true, value: '[]' }),
      caPath: () => ({ ok: true, value: '' }),
      cleanBodies: () => ({ ok: true, value: 0 }),
    } },
    '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {}, error() {}, debug() {} } },
    '@kit.CoreFileKit': { fileIo },
    '@kit.NetworkKit': { socket: { constructTCPSocketInstance: () => tcp },
      vpnExtension: { createVpnConnection: () => connection },
      VpnExtensionAbility: class {} },
    '@ohos/flutter_ohos': { FlutterAbility: class {} },
    '@kit.AbilityKit': { UIAbility: class {}, AbilityConstant: {}, common: {},
      wantAgent: {
        getWantAgent: async info => info, OperationType: { START_ABILITY: 1 }, WantAgentFlags: { UPDATE_PRESENT_FLAG: 1 },
      } },
    '@kit.BackgroundTasksKit': { backgroundTaskManager: {
      BackgroundMode: { DATA_TRANSFER: 1 }, startBackgroundRunning: async () => {}, stopBackgroundRunning: async () => {},
      on() {}, off() {},
    } },
    '@kit.ArkData': { preferences: { getPreferences: async () => ({
      get: async (_key, defValue) => defValue ?? '',
      put: async () => {},
      delete: async () => {},
      flush: async () => {},
    }) } },
    '@kit.ArkTS': { util: { TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } } } },
    '@kit.BasicServicesKit': {
      // Decorators are compile-time only on device; the Node harness runs plain TS output.
      SuppressWarnings: () => () => undefined,
      SuppressWarningsType: { COMPATIBILITY: 'compatibility', SYSCAP: 'syscap', PERMISSION: 'permission' },
    },
    '@kit.ShareKit': { systemShare: {
      SharedData: class { constructor(record) { this.records = [record]; } getRecords() { return this.records; } },
      ShareController: class { constructor(data) { this.data = data; } on() {} off() {} async show() {} },
      SharePreviewMode: { DEFAULT: 0, DETAIL: 1 },
      SelectionMode: { SINGLE: 0, BATCH: 1 },
    } },
    '@ohos.file.fileuri': { default: { getUriFromPath: (p) => `file://${p}` } },
    '@kit.ScanKit': {},
    '../plugins/GeneratedPluginRegistrant': {},
    // NativeCore imports the N-API module at module scope, so any test that
    // loads a page or ability needs a stub even when it never dispatches.
    // Tests that assert native traffic replace this entry before loading.
    'libaquascope_core.so': { default: {
      initialize: () => JSON.stringify({ ok: true, output: '', error: '' }),
      dispatch: () => JSON.stringify({ ok: true, output: '', error: '' }),
      dispatchAsync: async () => JSON.stringify({ ok: true, output: '', error: '' }),
      shutdown: () => {},
    } },
    '@ohos.security.certManager': { default: {
      CertType: { CA_CERT_SYSTEM: 0 },
      getCertificateStorePath: () => '/system/test-ca',
    } },
    '@ohos.security.cryptoFramework': { default: {
      createRandom: () => ({
        generateRandomSync: len => ({ data: new Uint8Array(len).fill(7) }),
      }),
    } },
    '@kit.AssetStoreKit': { asset: {
      Tag: { SECRET: 0x01, ALIAS: 0x02, ACCESSIBILITY: 0x03, RETURN_TYPE: 0x40 },
      Accessibility: { DEVICE_POWERED_ON: 0, DEVICE_FIRST_UNLOCKED: 1, DEVICE_UNLOCKED: 2 },
      ReturnType: { ALL: 0, ATTRIBUTES: 1 },
      add: async () => {},
      query: async () => [],
      remove: async () => {},
    } },
    '@ohos.pasteboard': { default: {
      MIMETYPE_TEXT_PLAIN: 'text/plain',
      createData: (mimeType, data) => ({ mimeType, data }),
      getSystemPasteboard: () => ({ setData: async () => {} }),
    } },
    '@ohos.util': { default: {
      TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
      Base64Helper: class {
        encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64'); }
        decodeSync(text) { return Uint8Array.from(Buffer.from(text, 'base64')); }
      },
    } },
    '@ohos.buffer': { default: Buffer },
    '@ohos.file.fs': {},
    '@ohos.data.preferences': { default: { getPreferences: async () => ({ get: async () => '{}', put: async () => {}, flush: async () => {} }) } },
    '@kit.ArkUI': { window: {}, LengthMetrics: class {}, WithEnv: class {} },
    '@kit.LocalizationKit': { i18n: {} },
    '@kit.ImageKit': { image: {} },
  };
  stubs['@ohos.net.vpnExtension'] = stubs['@kit.NetworkKit'];
  const cache = new Map();
  const values = new Map();
  const storage = {
    setOrCreate(key, value) { values.set(key, value); return true; },
    set(key, value) { if (!values.has(key)) return false; values.set(key, value); return true; },
    get(key) { return values.get(key); },
  };
  const unsupportedSyscaps = new Set();
  const canIUse = capability => !unsupportedSyscaps.has(capability);
  function load(file, base = path.join(root, 'ohos/entry/src/main/ets/vpn')) {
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
      throw new Error(`Unexpected SDK dependency: ${name}`);
    }, exports, target => target, storage, name => ({ id: name }), canIUse);
    return exports;
  }
  return { connection, counters, fileIo, tcp, packets, sent, stubs, load, storage, unsupportedSyscaps };
}


module.exports = { fixture, tick, deferred };
