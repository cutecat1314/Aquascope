const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

const params = {
  proxyHost: '127.0.0.1', proxyPort: 9123, allowApps: [], disallowApps: [], proxyPassDomains: [],
};

function lifecycle() {
  const f = fixture();
  const { default: EntryAbility } = f.load('../entryability/EntryAbility');
  const ability = new EntryAbility();
  ability.context = {
    abilityInfo: { bundleName: 'com.aquascope.app' }, cacheDir: 'cache', filesDir: 'files',
    getApplicationContext() { return this; },
  };
  const sdk = f.stubs['@kit.NetworkKit'].vpnExtension;
  sdk.stopVpnExtensionAbility = async () => {};
  return { f, ability, sdk };
}

test('API26 VPN denial reaches the current start result and unregisters observer', async () => {
  const { f, ability, sdk } = lifecycle();
  let authorization;
  let unregistrations = 0;
  sdk.createVpnObserver = () => ({
    onAuthorizationResult(callback) { authorization = callback; },
    offAuthorizationResult() { unregistrations++; authorization = null; },
  });
  sdk.startVpnExtensionAbility = async want => {
    assert.equal(f.state.starting, true);
    const token = JSON.parse(want.parameters.vpnParams).startToken;
    authorization(false);
    assert.equal(f.state.token, token);
  };
  await assert.rejects(ability.startVpn(params),
    error => error.message === 'vpn_authorization_denied');
  assert.equal(f.state.running, false);
  assert.equal(f.state.starting, false);
  assert.equal(unregistrations, 1);
});

test('denial before extension launch prevents launch and preserves the error', async () => {
  const { f, ability, sdk } = lifecycle();
  let deny;
  const registered = deferred();
  let extensionStarts = 0;
  sdk.createVpnObserver = () => ({
    onAuthorizationResult(callback) { deny = callback; registered.resolve(); },
    offAuthorizationResult() {},
  });
  sdk.startVpnExtensionAbility = async () => { extensionStarts++; };
  ability.publishVpnError = () => {};

  const token = f.state.token + 1;
  const starting = ability.startVpn(params);
  await registered.promise;
  deny(false);
  await assert.rejects(starting, error => error.message === 'vpn_authorization_denied');
  assert.equal(extensionStarts, 0);
  assert.equal(f.state.token, token);
  assert.equal(f.state.starting, false);
  assert.equal(f.state.error, 'vpn_authorization_denied');
});

test('startup timeout publishes the error under the original token', async () => {
  const { f, ability, sdk } = lifecycle();
  let now = 0;
  const originalNow = Date.now;
  Date.now = () => now;
  const token = f.state.token + 1;
  sdk.startVpnExtensionAbility = async () => {};
  const refresh = f.state.refresh;
  f.state.refresh = () => { now = 30001; };
  try {
    const starting = ability.startVpn(params);
    await assert.rejects(starting, error => /Timed out waiting/.test(error.message));
    assert.equal(f.state.token, token);
    assert.equal(f.state.starting, false);
    assert.match(f.state.error, /Timed out waiting/);
  } finally {
    f.state.refresh = refresh;
    Date.now = originalNow;
  }
});

test('running state observed at the deadline wins over timeout', async () => {
  const { f, ability, sdk } = lifecycle();
  let now = 0;
  const originalNow = Date.now;
  Date.now = () => now;
  const token = f.state.token + 1;
  sdk.startVpnExtensionAbility = async () => {};
  const refresh = f.state.refresh;
  f.state.refresh = () => { now = 30001; f.state.started(token); };
  try {
    assert.equal(await ability.startVpn(params), true);
    assert.equal(f.state.running, true);
    assert.equal(f.state.error, '');
  } finally {
    f.state.refresh = refresh;
    Date.now = originalNow;
  }
});

test('stop during lazy authorization load cannot start the extension afterwards', async () => {
  const { ability, sdk } = lifecycle();
  let releaseLoad;
  const loaded = new Promise(resolve => { releaseLoad = resolve; });
  let startCalls = 0;
  let stopCalls = 0;
  let extensionStarts = 0;
  ability.vpnAuthorization.start = () => { startCalls++; return loaded; };
  ability.vpnAuthorization.stop = () => { stopCalls++; };
  sdk.startVpnExtensionAbility = async () => { extensionStarts++; };

  const starting = ability.startVpn(params);
  await tick();
  assert.equal(startCalls, 1);
  const stopping = ability.stopVpn();
  releaseLoad(false);
  assert.equal(await starting, false);
  assert.equal(await stopping, true);
  await ability.vpnOperation;
  assert.equal(extensionStarts, 0);
  assert.equal(stopCalls >= 1, true);
});

test('restarting the VPN reuses the retained authorization observer', async () => {
  const { f, ability, sdk } = lifecycle();
  let created = 0;
  let registrations = 0;
  sdk.createVpnObserver = () => {
    created++;
    return {
      onAuthorizationResult() { registrations++; },
      offAuthorizationResult() {},
    };
  };
  sdk.startVpnExtensionAbility = async want => {
    f.state.started(JSON.parse(want.parameters.vpnParams).startToken);
  };
  assert.equal(await ability.startVpn(params), true);
  assert.equal(await ability.stopVpn(), true);
  assert.equal(await ability.startVpn(params), true);
  // A second native observer would only add another finalizer that can block
  // the UI thread in EventManager::DeleteAllListener().
  assert.equal(created, 1);
  assert.equal(registrations, 2);
});

test('MCP background acquire failure rolls back UI state and retries the same running target', async () => {
  const { f, ability } = lifecycle();
  const { NativeUiStore } = f.load('../nativeui/NativeUiStore');
  const sdk = f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager;
  let failures = 1;
  let starts = 0;
  sdk.startBackgroundRunning = async () => {
    starts++;
    if (failures-- > 0) throw new Error('temporary background failure');
  };
  const changed = [];
  NativeUiStore.platform = { onMcpRunningChanged: running => changed.push(running) };
  NativeUiStore.mcpBackgroundState = true;
  await assert.rejects(ability.setMcpBackground(true), /temporary background failure/);
  assert.equal(ability.mcpBackgroundHeld, false);
  assert.equal(NativeUiStore.mcpBackgroundState, false);
  await ability.setMcpBackground(true);
  assert.equal(starts, 2);
  assert.equal(ability.mcpBackgroundHeld, true);
  await ability.setMcpBackground(true);
  assert.equal(starts, 2, 'duplicate successful state does not restart the task');
  await ability.setMcpBackground(false);
  assert.equal(ability.mcpBackgroundHeld, false);
  NativeUiStore.platform = null;
});

test('queued MCP background changes reflect the latest target without stale success', async () => {
  const { f, ability } = lifecycle();
  const sdk = f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager;
  const starting = deferred();
  let starts = 0;
  let stops = 0;
  sdk.startBackgroundRunning = () => { starts++; return starting.promise; };
  sdk.stopBackgroundRunning = async () => { stops++; };

  const enabling = ability.setMcpBackground(true);
  await tick();
  const disabling = ability.setMcpBackground(false);
  starting.resolve();
  await enabling;
  await disabling;
  assert.equal(starts, 1);
  assert.equal(stops, 1);
  assert.equal(ability.mcpBackgroundHeld, false);
  await ability.setMcpBackground(true);
  assert.equal(starts, 2, 'a later enable is not merged into the stale first request');
  await ability.setMcpBackground(false);
});

test('background cancellation during authorization load detaches and ignores late denial', async () => {
  const { f, ability, sdk } = lifecycle();
  let cancelled;
  f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager.on = (_, listener) => { cancelled = listener; };
  let releaseLoad;
  const loaded = new Promise(resolve => { releaseLoad = resolve; });
  let denied;
  let stopCalls = 0;
  let extensionStarts = 0;
  ability.vpnAuthorization.start = (_token, callback) => { denied = callback; return loaded; };
  ability.vpnAuthorization.stop = () => { stopCalls++; };
  sdk.startVpnExtensionAbility = async () => { extensionStarts++; };

  const starting = ability.startVpn(params);
  await tick();
  assert.equal(typeof denied, 'function');
  cancelled({ reason: 1 });
  denied();
  assert.notEqual(f.state.error, 'vpn_authorization_denied');
  releaseLoad(false);
  assert.equal(await starting, false);
  await ability.vpnOperation;
  assert.equal(extensionStarts, 0);
  assert.equal(stopCalls >= 1, true);
});
