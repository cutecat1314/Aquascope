const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, deferred, tick } = require('./support/ohos_runtime.cjs');

test('one failed probe does not restart; two failures trigger one serialized recovery', async () => {
  const f = fixture();
  const { KernelRecovery } = f.load('../mihomo/core/KernelRecovery');
  const wait = deferred();
  let healthy = false;
  let recoveries = 0;
  const supervisor = new KernelRecovery({ healthy: async () => healthy,
    recover: async () => { recoveries++; await wait.promise; return true; }, exhausted() {} });
  await supervisor.poll();
  assert.equal(recoveries, 0);
  const recovering = supervisor.poll();
  await tick();
  await supervisor.poll();
  assert.equal(recoveries, 1);
  healthy = true;
  wait.resolve();
  await recovering;
  await supervisor.poll();
  assert.equal(recoveries, 1);
});

test('a good probe resets the failure streak; repeated failures exhaust after three rebuilds', async () => {
  const f = fixture();
  const { KernelRecovery } = f.load('../mihomo/core/KernelRecovery');
  let healthy = false;
  let attempts = 0;
  let exhausted = 0;
  const supervisor = new KernelRecovery({ healthy: async () => healthy,
    recover: async () => { attempts++; throw new Error('failed'); }, exhausted() { exhausted++; } });
  await supervisor.poll();
  healthy = true;
  await supervisor.poll();
  healthy = false;
  await supervisor.poll();
  assert.equal(attempts, 0);
  for (let i = 0; i < 12; i++) await supervisor.poll();
  assert.equal(attempts, 3);
  assert.equal(exhausted, 1);
});

test('stopping while a health probe is pending prevents recovery', async () => {
  const f = fixture();
  const { KernelRecovery } = f.load('../mihomo/core/KernelRecovery');
  const wait = deferred();
  let attempts = 0;
  const supervisor = new KernelRecovery({ healthy: () => wait.promise,
    recover: async () => { attempts++; return true; }, exhausted() {} });
  const polling = supervisor.poll();
  supervisor.cancel();
  wait.resolve(false);
  await polling;
  await supervisor.poll();
  assert.equal(attempts, 0);
});

function sessionSetup(value = 'false') {
  const f = fixture();
  const events = [];
  const values = new Map([['mihomo.run.requested', value]]);
  const prefs = { get: async (key, fallback) => values.get(key) ?? fallback,
    put: async (key, v) => { values.set(key, v); events.push('put:' + v); },
    flush: async () => events.push('flush') };
  f.stubs['@kit.ArkData'].preferences = { getPreferences: async () => prefs };
  f.stubs['@kit.NetworkKit'].vpnExtension.startVpnExtensionAbility = async () => events.push('start');
  f.stubs['@kit.NetworkKit'].vpnExtension.stopVpnExtensionAbility = async () => events.push('stop');
  return { ...f, events, values, prefs, context: { abilityInfo: { bundleName: 'com.aquascope.app' } } };
}

test('run intent is flushed before VPN IPC, and an ordinary launch resumes only a requested session', async () => {
  const f = sessionSetup();
  const session = f.load('../mihomo/core/MihomoSession');
  assert.equal(await session.restoreMihomo(f.context), false);
  await session.requestMihomo(f.context, true);
  assert.deepEqual(f.events, ['put:true', 'flush', 'start']);
  assert.equal(await session.restoreMihomo(f.context), true);
  await session.requestMihomo(f.context, false);
  assert.equal(await session.restoreMihomo(f.context), false);
  assert.equal(f.events.at(-1), 'stop');
});

test('an explicit stop cancels an in-flight launch recovery and persists even if stop IPC fails', async () => {
  const f = sessionSetup('true');
  const wait = deferred();
  f.prefs.get = () => wait.promise;
  f.stubs['@kit.NetworkKit'].vpnExtension.stopVpnExtensionAbility = async () => { throw new Error('IPC'); };
  const session = f.load('../mihomo/core/MihomoSession');
  const restoring = session.restoreMihomo(f.context);
  await tick();
  const stopping = session.requestMihomo(f.context, false);
  wait.resolve('true');
  assert.equal(await restoring, false);
  await assert.rejects(stopping, /IPC/);
  assert.equal(f.values.get('mihomo.run.requested'), 'false');
  assert.equal(f.events.includes('start'), false);
});

test('a rapid start followed by stop cannot start a superseded session', async () => {
  const f = sessionSetup();
  const session = f.load('../mihomo/core/MihomoSession');
  await Promise.all([session.requestMihomo(f.context, true), session.requestMihomo(f.context, false)]);
  assert.equal(f.events.includes('start'), false);
  assert.equal(f.events.at(-1), 'stop');
  assert.equal(f.values.get('mihomo.run.requested'), 'false');
});
