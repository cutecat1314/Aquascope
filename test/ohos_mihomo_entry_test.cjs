const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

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

function vpnSetup(startOk) {
  const f = fixture();
  const events = [];
  let config;
  f.stubs['../core/MihomoController'] = { MihomoController: class {
    async start() { return { ok: startOk, stage: 'start', error: 'fixture failure', elapsedMs: 1 }; }
    apiClient() { return null; }
  } };
  f.stubs['../core/RawConfig'] = { loadKernelConfig: async () => ({ text: 'fixture template', source: 'persisted' }) };
  f.stubs['../core/StartupMetrics'] = { recordStartup: () => {} };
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
