const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture, tick, ts } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');

function deprecatedContextCalls(source, name) {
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

function setupEntryAbility(debug) {
  const f = fixture();
  const calls = [];
  let requests = 0;
  let shutdownCalled = 0;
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
  const coreStub = {
    CoreManager: {
      getInstance: () => ({
        startVpn: async (ctx) => { calls.push(['start', ctx.abilityInfo.bundleName]); return 12; },
        stopVpn: async (ctx) => { calls.push(['stop', ctx.abilityInfo.bundleName]); },
        shutdown: () => { shutdownCalled++; },
      }),
    },
  };
  f.stubs['../mihomo/core/CoreManager'] = coreStub;
  f.stubs['./CoreManager'] = coreStub;
  const vpn = f.stubs['@kit.NetworkKit'].vpnExtension;
  vpn.startVpnExtensionAbility = async () => {};
  vpn.stopVpnExtensionAbility = async () => {};
  const Ability = f.load('../entryability/EntryAbility').default;
  const ability = new Ability();
  ability.context = { abilityInfo: { bundleName: 'com.aquascope.app' } };
  return { ability, calls, requests: () => requests, shutdownCalled: () => shutdownCalled };
}

test('release EntryAbility ignores developer VPN commands on warm launch', async () => {
  const f = setupEntryAbility(false);
  f.ability.onNewWant({ parameters: { mihomoDev: 'start' } }, {});
  await tick();
  assert.deepEqual(f.calls, []);
  assert.equal(f.requests(), 0);
});

test('debug EntryAbility dispatches start/stop through CoreManager and shuts down on destroy', async () => {
  const f = setupEntryAbility(true);
  f.ability.onNewWant({ parameters: { mihomoDev: 'start' } }, {});
  await tick();
  f.ability.onNewWant({ parameters: { mihomoDev: 'stop' } }, {});
  await tick();
  assert.deepEqual(f.calls, [['start', 'com.aquascope.app'], ['stop', 'com.aquascope.app']]);
  assert.equal(f.requests(), 1);
  f.ability.onDestroy();
  assert.equal(f.shutdownCalled(), 1);
});

function setupAquascopeVpn(opts = {}) {
  const f = fixture();
  const events = [];
  const published = [];
  let createdConfig = null;
  let sendCalls = 0;

  f.stubs['@kit.BasicServicesKit'].commonEventManager = {
    publish: (event, options, cb) => {
      published.push({ event, options });
      if (cb) cb(null);
    },
  };
  f.stubs['libentry.so'].default.sendTunFd = (sockPath, fd, timeoutMs) => {
    sendCalls++;
    events.push(['sendTunFd', sockPath, fd, timeoutMs]);
    return opts.sendResult ?? 0;
  };
  f.connection.protectProcessNet = async () => {
    events.push('protectProcessNet');
    if (opts.protectError) throw new Error('protect unavailable');
  };
  f.connection.create = async (cfg) => {
    createdConfig = cfg;
    events.push('create');
    return opts.tunFd ?? 18;
  };
  f.connection.destroy = async () => {
    events.push('destroy');
    f.counters.destroyed++;
  };

  const Ability = f.load('../vpnability/AquascopeVpnAbility').default;
  const ability = new Ability();
  ability.context = { applicationInfo: { name: 'com.aquascope.app' } };
  return { f, ability, events, published, createdConfig: () => createdConfig, sendCalls: () => sendCalls };
}

test('AquascopeVpnAbility protects process, creates vNIC, hands off fd via abstract socket and publishes TUN_CREATED', async () => {
  const t = setupAquascopeVpn();
  const sockPath = '@aquascope_tun_0123456789abcdef0123456789abcdef';
  await t.ability.onCreate({
    parameters: {
      vpnConfig: JSON.stringify({ mtu: 1400, dnsServerAddress: '198.51.100.2' }),
      sockPath,
    },
  });
  assert.deepEqual(t.events, [
    'protectProcessNet',
    'create',
    ['sendTunFd', sockPath, 18, 2500],
  ]);
  assert.equal(t.createdConfig().mtu, 1400);
  assert.deepEqual(t.createdConfig().blockedApplications, ['com.aquascope.app']);
  assert.equal(t.published.length, 1);
  assert.equal(t.published[0].event, 'com.aquascope.app.VPN_TUN_CREATED');
  assert.equal(t.published[0].options.bundleName, 'com.aquascope.app');
  assert.equal(t.published[0].options.code, 18);

  t.ability.onDestroy();
  assert.equal(t.published[1].event, 'com.aquascope.app.VPN_STOPPED');
  assert.equal(t.published[1].options.bundleName, 'com.aquascope.app');
});

test('AquascopeVpnAbility rejects invalid tunFd <= 2 or non-integer and destroys vNIC', async () => {
  for (const tunFd of [-1, 0, 1, 2, 3.5]) {
    const t = setupAquascopeVpn({ tunFd });
    await t.ability.onCreate({
      parameters: {
        vpnConfig: JSON.stringify({}),
        sockPath: '@aquascope_tun_0123456789abcdef0123456789abcdef',
      },
    });
    assert.equal(t.sendCalls(), 0);
    assert.equal(t.f.counters.destroyed, 1);
    assert.equal(t.published[0].event, 'com.aquascope.app.VPN_START_FAILED');
    assert.equal(t.published[0].options.bundleName, 'com.aquascope.app');
  }
});

test('AquascopeVpnAbility rejects non-abstract sockPath before creating vNIC', async () => {
  const t = setupAquascopeVpn();
  await t.ability.onCreate({
    parameters: {
      vpnConfig: JSON.stringify({}),
      sockPath: '/data/storage/el2/base/tun.sock',
    },
  });
  assert.equal(t.createdConfig(), null);
  assert.equal(t.published[0].event, 'com.aquascope.app.VPN_START_FAILED');
});
