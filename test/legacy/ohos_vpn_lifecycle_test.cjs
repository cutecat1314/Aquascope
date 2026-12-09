const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

function lifecycle() {
  const f = fixture();
  const { default: EntryAbility } = f.load('../entryability/EntryAbility');
  const ability = new EntryAbility();
  ability.context = { abilityInfo: { bundleName: 'com.aquascope.app' }, cacheDir: 'cache' };
  const sdk = f.stubs['@kit.NetworkKit'].vpnExtension;
  sdk.stopVpnExtensionAbility = async () => {};
  function call(method) {
    return new Promise((resolve, reject) => {
      const result = { success: resolve, error: (code, message) => reject(Object.assign(new Error(message), { code })) };
      if (method === 'stopVpn') ability.stopVpn(result);
      else ability.startVpn({ argument: () => null }, result);
    });
  }
  return { ...f, ability, sdk, call };
}

test('HarmonyOS startup does not report success until native TUN creation is confirmed', async () => {
  const f = lifecycle();
  let token;
  f.sdk.startVpnExtensionAbility = async want => { token = JSON.parse(want.parameters.vpnParams).startToken; };
  let complete = false;
  const start = f.call('startVpn').then(value => { complete = true; return value; });
  await tick();
  assert.equal(complete, false);
  assert.equal(f.state.running, false);
  f.state.started(token);
  assert.equal(await start, true);
});

test('HarmonyOS background permission failure prevents an unserviceable VPN from starting', async () => {
  const f = lifecycle();
  let starts = 0;
  f.sdk.startVpnExtensionAbility = async () => { starts++; };
  f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager.startBackgroundRunning = async () => {
    throw new Error('background permission denied');
  };
  await assert.rejects(f.call('startVpn'), /background permission denied/);
  assert.equal(starts, 0);
  assert.equal(f.state.running, false);
  assert.equal(f.state.starting, false);
});

test('HarmonyOS system background cancellation closes the live VPN and publishes its reason', async () => {
  const f = lifecycle();
  let cancelled;
  let stops = 0;
  f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager.on = (_, listener) => { cancelled = listener; };
  f.sdk.startVpnExtensionAbility = async want => {
    f.state.started(JSON.parse(want.parameters.vpnParams).startToken);
  };
  f.sdk.stopVpnExtensionAbility = async () => { stops++; };
  assert.equal(await f.call('startVpn'), true);
  cancelled({ reason: 1 });
  await f.ability.vpnOperation;
  assert.equal(stops, 2);
  assert.equal(f.state.running, false);
  assert.match(f.state.error, /cancelled by the system/);
});

test('HarmonyOS a queued background cancellation cannot overwrite a subsequent VPN restart', async () => {
  const f = lifecycle();
  let cancelled;
  f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager.on = (_, listener) => { cancelled = listener; };
  f.sdk.startVpnExtensionAbility = async want => {
    assert.equal(f.state.starting, true, 'a fresh startup must still be waiting for native confirmation');
    f.state.started(JSON.parse(want.parameters.vpnParams).startToken);
  };
  assert.equal(await f.call('startVpn'), true);
  cancelled({ reason: 1 });
  assert.equal(await f.call('startVpn'), true);
  assert.equal(f.state.running, true);
  assert.equal(f.state.error, '');
});

test('destroying the UI during background startup cancels VPN creation and releases the task', async () => {
  const f = lifecycle();
  f.stubs['@ohos/flutter_ohos'].FlutterAbility.prototype.onDestroy = () => {};
  const creating = deferred();
  let starts = 0;
  let releases = 0;
  const background = f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager;
  background.startBackgroundRunning = () => creating.promise;
  background.stopBackgroundRunning = async () => { releases++; };
  f.sdk.startVpnExtensionAbility = async () => { starts++; };
  const start = f.call('startVpn');
  await tick();
  f.ability.onDestroy();
  creating.resolve();
  assert.equal(await start, false);
  await f.ability.vpnOperation;
  assert.equal(starts, 0);
  assert.equal(releases, 1);
});

test('HarmonyOS tunnel creation failure reaches the Flutter method result', async () => {
  const f = lifecycle();
  f.sdk.startVpnExtensionAbility = async want => {
    f.state.stopped(JSON.parse(want.parameters.vpnParams).startToken, 'TUN permission rejected');
  };
  await assert.rejects(f.call('startVpn'), { code: 'vpn_start_failed', message: 'TUN permission rejected' });
  assert.equal(f.state.running, false);
  assert.equal(f.state.starting, false);
});

test('HarmonyOS stop cancels a pending TUN confirmation without waiting for the timeout', async () => {
  const f = lifecycle();
  let token;
  f.sdk.startVpnExtensionAbility = async want => { token = JSON.parse(want.parameters.vpnParams).startToken; };
  const start = f.call('startVpn');
  await tick();
  const stop = f.call('stopVpn');
  assert.equal(await start, false);
  assert.equal(await stop, true);
  assert.equal(f.state.started(token), false, 'late creation cannot revive the cancelled tunnel');
  assert.equal(f.state.running, false);
});

test('HarmonyOS stale tunnel stop cannot overwrite the state of a newer running tunnel', () => {
  const f = lifecycle();
  const old = f.state.beginStart();
  const latest = f.state.beginStart();
  assert.equal(f.state.started(latest), true);
  f.state.stopped(old, 'old tunnel closed');
  assert.equal(f.state.running, true);
  assert.equal(f.state.error, '');
});

test('HarmonyOS TUN confirmation timeout stops the incomplete extension and reports a failure', async () => {
  const f = lifecycle();
  let stops = 0;
  f.sdk.stopVpnExtensionAbility = async () => { stops++; };
  f.sdk.startVpnExtensionAbility = async () => {};
  const previous = Date.now;
  let now = previous();
  Date.now = () => { now += 31000; return now; };
  try {
    await assert.rejects(f.call('startVpn'), { code: 'vpn_start_failed', message: 'Timed out waiting for the VPN tunnel' });
    assert.equal(stops, 2);
    assert.equal(f.state.running, false);
    assert.equal(f.state.starting, false);
  } finally {
    Date.now = previous;
  }
});

test('HarmonyOS actual create failure publishes the native failure instead of only logging it', async () => {
  const f = fixture();
  f.connection.create = async () => { throw { code: 201, message: 'native create failed' }; };
  f.tunnel.params.startToken = f.state.beginStart();
  await f.tunnel.start();
  assert.equal(f.state.running, false);
  assert.equal(f.state.starting, false);
  assert.match(f.state.error, /native create failed/);
});

test('HarmonyOS native state changes broadcast TUN failures and suppress old-generation events', () => {
  const f = lifecycle();
  const updates = [];
  const listener = () => updates.push({ token: f.state.token, running: f.state.running, error: f.state.error });
  f.state.addListener(listener);
  const token = f.state.beginStart();
  f.state.started(token);
  f.state.stopped(token, 'TUN read failed');
  f.state.stopped(token - 1, 'stale failure');
  assert.deepEqual(updates.map(update => update.running), [false, true, false]);
  assert.equal(updates.at(-1).error, 'TUN read failed');
  f.state.removeListener(listener);
  f.state.beginStart();
  assert.equal(updates.length, 3);
});

test('HarmonyOS cancellation during create destroys the late TUN and keeps the new generation intact', async () => {
  const f = fixture();
  const create = deferred();
  f.connection.create = () => create.promise;
  f.tunnel.params.startToken = f.state.beginStart();
  const start = f.tunnel.start();
  await tick();
  f.state.cancelStart();
  create.resolve(12);
  await start;
  assert.equal(f.tunnel.running, false);
  assert.equal(f.state.running, false);
  assert.equal(f.tunnel.tunFd, -1);
});

test('HarmonyOS rejects a self-only whitelist rather than opening an unfiltered VPN route', async () => {
  const f = fixture();
  f.tunnel.params.startToken = f.state.beginStart();
  f.tunnel.params.ownBundleName = 'com.aquascope.app';
  f.tunnel.params.allowApps = ['com.aquascope.app'];
  await f.tunnel.start();
  assert.equal(f.state.running, false);
  assert.match(f.state.error, /whitelist must include an application other than Aquascope/);
  assert.equal(f.tunnel.tunFd, -1);
});

test('HarmonyOS ability forwards native state over the VPN channel and detaches its listener on destruction', () => {
  const f = fixture();
  f.stubs['@kit.NetworkKit'].vpnExtension.stopVpnExtensionAbility = async () => {};
  const calls = [];
  Object.assign(f.stubs['@ohos/flutter_ohos'], {
    FlutterAbility: class { configureFlutterEngine() {} onDestroy() {} },
    MethodChannel: class {
      constructor(_messenger, name) { this.name = name; }
      setMethodCallHandler() {}
      invokeMethod(method, args) { calls.push({ channel: this.name, method, args }); }
    },
  });
  f.stubs['../plugins/GeneratedPluginRegistrant'] = { GeneratedPluginRegistrant: { registerWith() {} } };
  const { default: EntryAbility } = f.load('../entryability/EntryAbility');
  const ability = new EntryAbility();
  ability.context = { abilityInfo: { bundleName: 'com.aquascope.app' } };
  ability.configureFlutterEngine({ dartExecutor: { getBinaryMessenger: () => ({}) } });
  const token = f.state.beginStart();
  f.state.started(token);
  assert.equal(calls.length, 2);
  assert.equal(calls[1].channel, 'com.proxy/proxyVpn');
  assert.equal(calls[1].method, 'vpnStateChanged');
  assert.equal(calls[1].args.get('running'), true);
  assert.equal(calls[1].args.get('token'), token);
  ability.onDestroy();
  f.state.stopped(token);
  assert.equal(calls.length, 2);
});
