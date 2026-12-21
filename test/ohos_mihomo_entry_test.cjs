const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture, tick, deferred, ts } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');

function deprecatedContextCalls(source, name) {
  // AST traversal ignores comments and strings; ArkUI decorators can produce
  // parse diagnostics, but the actual call nodes are still visible.
  const ast = ts.createSourceFile(name, source, ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const calls = [];
  function visit(node) {
    if (ts.isCallExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === 'getContext') {
      calls.push(ast.getLineAndCharacterOfPosition(node.getStart(ast)).line + 1);
    }
    ts.forEachChild(node, visit);
  }
  visit(ast);
  return calls;
}

function arktsFiles(root) {
  return fs.readdirSync(root, { withFileTypes: true }).flatMap(entry => {
    const filename = path.join(root, entry.name);
    return entry.isDirectory() ? arktsFiles(filename) : (entry.isFile() && filename.endsWith('.ets') ? [filename] : []);
  });
}

test('production ArkTS trees reject deprecated context calls without flagging comments or strings', () => {
  assert.deepEqual(deprecatedContextCalls('// getContext(this)\nconst s = "getContext(this)";\n', 'fixture.ets'), []);
  assert.deepEqual(deprecatedContextCalls('function f() { getContext /* spacer */ (this); }', 'fixture.ets'), [1]);
  for (const dir of ['mihomo/app/ets', 'ohos/entry/src/main/ets',
    'ohos/entry/src/ohosTest/ets', 'test/native_probe/ohos/entry/src/main/ets']) {
    for (const file of arktsFiles(path.join(ROOT, dir))) {
      const hits = deprecatedContextCalls(fs.readFileSync(file, 'utf8'), file);
      assert.deepEqual(hits, [], `${path.relative(ROOT, file)}: ${hits.join(',')}`);
    }
  }
});

function setup(debug) {
  const f = fixture();
  const calls = [];
  let requests = 0;
  f.stubs.BuildProfile.default.DEBUG = debug;
  f.stubs['@kit.ArkData'].preferences = { getPreferences: async () => ({
    get: async () => 'x'.repeat(32),
    put: async () => {}, flush: async () => {},
  }) };
  f.stubs['@ohos.net.http'].default = {
    RequestMethod: { GET: 'GET' }, HttpDataType: { STRING: 0 },
    createHttp: () => ({
      request: async () => { requests++; return { responseCode: 200, result: '{"version":"v1.19.35","meta":true}' }; },
      destroy() {},
    }),
  };
  const vpn = f.stubs['@kit.NetworkKit'].vpnExtension;
  vpn.startVpnExtensionAbility = async want => calls.push(['start', want]);
  vpn.stopVpnExtensionAbility = async want => calls.push(['stop', want]);
  const Ability = f.load('../entryability/EntryAbility').default;
  const ability = new Ability();
  ability.context = { abilityInfo: { bundleName: 'com.aquascope.app' } };
  return { ability, calls, requests: () => requests };
}

test('release EntryAbility ignores developer VPN commands on warm launch', async () => {
  const f = setup(false);
  f.ability.onNewWant({ parameters: { mihomoDev: 'start' } }, {});
  await tick();
  assert.deepEqual(f.calls, []);
  assert.equal(f.requests(), 0);
});

test('debug EntryAbility dispatches repeated warm-launch commands to the declared extension', async () => {
  const f = setup(true);
  f.ability.onNewWant({ parameters: { mihomoDev: 'start' } }, {});
  await tick();
  f.ability.onNewWant({ parameters: { mihomoDev: 'stop' } }, {});
  await tick();
  assert.deepEqual(f.calls.map(call => call[0]), ['start', 'stop']);
  for (const [, want] of f.calls) {
    assert.equal(want.abilityName, 'MihomoVpnAbility');
    assert.equal(want.bundleName, 'com.aquascope.app');
  }
  assert.equal(f.requests(), 1);
});

function vpnSetup(startOk, filter) {
  const f = fixture();
  const events = [];
  let config;
  f.stubs['../core/MihomoController'] = { MihomoController: class {
    async start() { return { ok: startOk, stage: 'start', error: 'fixture failure', elapsedMs: 1 }; }
    apiClient() { return null; }
  } };
  f.stubs['../core/RawConfig'] = { loadKernelConfig: async () => ({ text: 'fixture template', source: 'persisted' }) };
  f.stubs['../core/StartupMetrics'] = { recordStartup: () => {} };
  if (filter) {
    f.stubs['../data/VpnAppFilterStore'] = { loadVpnAppFilter: async () => filter };
  }
  f.stubs['libmihomo_napi.so'].default = {
    setLogLevel: () => ({ ok: true }),
    stop: () => { events.push('stop'); return { ok: true }; },
  };
  f.connection.create = async value => { config = value; return 12; };
  f.connection.destroy = () => { events.push('destroy'); return new Promise(() => {}); };
  const Ability = f.load('../mihomo/vpn/MihomoVpnAbility').default;
  const ability = new Ability();
  ability.context = { filesDir: '/module/files', applicationInfo: { name: 'com.aquascope.app' } };
  return { ability, events, config: () => config };
}

test('failed kernel startup destroys its TUN and excludes its own outbound sockets', async () => {
  const f = vpnSetup(false);
  await f.ability.onCreate({ bundleName: 'com.aquascope.app' });
  assert.deepEqual(f.config().blockedApplications, ['com.aquascope.app']);
  assert.deepEqual(f.events, ['stop', 'destroy']);
});

test('an allow filter hands VpnConfig only a trusted list without Aquascope', async () => {
  const f = vpnSetup(true, { mode: 'allow', bundles: ['com.example.browser', 'com.aquascope.app'] });
  await f.ability.onCreate({ bundleName: 'com.aquascope.app' });
  assert.deepEqual(f.config().trustedApplications, ['com.example.browser']);
  assert.equal(f.config().blockedApplications, undefined);
  f.ability.onDestroy();
});

test('a block filter keeps Aquascope excluded alongside the selected bundles', async () => {
  const f = vpnSetup(true, { mode: 'block', bundles: ['com.example.browser'] });
  await f.ability.onCreate({ bundleName: 'com.aquascope.app' });
  assert.deepEqual(f.config().blockedApplications, ['com.example.browser', 'com.aquascope.app']);
  assert.equal(f.config().trustedApplications, undefined);
  f.ability.onDestroy();
});

test('ability destruction stops the kernel and submits TUN cleanup synchronously', async () => {
  const f = vpnSetup(true);
  await f.ability.onCreate({ bundleName: 'com.aquascope.app' });
  assert.equal(f.ability.onDestroy(), undefined);
  assert.deepEqual(f.events, ['stop', 'destroy']);
  f.ability.onDestroy();
  assert.deepEqual(f.events, ['stop', 'destroy', 'stop']);
});

test('destroying an ability during TUN creation cannot resurrect its kernel', async () => {
  const wait = deferred();
  let starts = 0;
  // Interpose the asynchronous system call; shutdown occurs before it resolves.
  const g = fixture();
  g.stubs['../core/MihomoController'] = { MihomoController: class {
    async start() { starts++; return { ok: true }; }
    apiClient() { return null; }
  } };
  g.stubs['../core/RawConfig'] = { loadKernelConfig: async () => ({ text: 'template', source: 'persisted' }) };
  g.stubs['libmihomo_napi.so'].default = { setLogLevel: () => ({}), stop: () => ({ ok: true }) };
  g.connection.create = () => wait.promise;
  const Ability = g.load('../mihomo/vpn/MihomoVpnAbility').default;
  const ability = new Ability();
  ability.context = { applicationInfo: { name: 'com.aquascope.app' } };
  const starting = ability.onCreate({ bundleName: 'com.aquascope.app' });
  await tick();
  ability.onDestroy();
  wait.resolve(12);
  await starting;
  assert.equal(starts, 0);
  assert.equal(g.counters.destroyed, 1);
});
