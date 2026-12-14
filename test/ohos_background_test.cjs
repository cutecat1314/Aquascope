const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick, deferred } = require('./support/ohos_runtime.cjs');

function background() {
  const f = fixture();
  const sdk = f.stubs['@kit.BackgroundTasksKit'].backgroundTaskManager;
  const calls = { starts: 0, stops: 0, cancelled: 0, listener: null };
  sdk.startBackgroundRunning = async () => { calls.starts++; };
  sdk.stopBackgroundRunning = async () => { calls.stops++; };
  sdk.on = (event, listener) => { calls.listener = listener; };
  sdk.off = (event, listener) => {
    assert.equal(listener, calls.listener);
    calls.listener = null;
  };
  const { OhosBackground } = f.load('../platform/OhosBackground');
  const task = new OhosBackground({ abilityInfo: { bundleName: 'com.aquascope.app' } },
    () => { calls.cancelled++; });
  return { task, sdk, calls };
}

test('background capture task starts once and releases its subscription on stop', async () => {
  const { task, calls } = background();
  await task.start();
  await task.start();
  assert.equal(calls.starts, 1);
  await task.stop();
  await task.stop();
  assert.equal(calls.stops, 1);
  assert.equal(calls.listener, null);
  assert.equal(calls.cancelled, 0);
});

test('system cancellation stops capture once without stopping an already cancelled task', async () => {
  const { task, calls } = background();
  await task.start();
  const cancelled = calls.listener;
  cancelled({ reason: 1 });
  cancelled({ reason: 1 });
  await task.stop();
  assert.equal(calls.cancelled, 1);
  assert.equal(calls.stops, 0);
  assert.equal(calls.listener, null);
  await task.start();
  assert.equal(calls.starts, 2);
});

test('background permission failure propagates without leaving an active task', async () => {
  const { task, sdk, calls } = background();
  sdk.startBackgroundRunning = async () => { throw new Error('permission denied'); };
  await assert.rejects(task.start(), /permission denied/);
  await task.stop();
  assert.equal(calls.stops, 0);
  assert.equal(calls.listener, null);
});

test('subscription failure releases the newly started background task', async () => {
  const { task, sdk, calls } = background();
  sdk.on = () => { throw new Error('subscription failed'); };
  sdk.off = () => {};
  await assert.rejects(task.start(), /subscription failed/);
  assert.equal(calls.stops, 1);
});

test('stopping while background startup is pending releases the eventual task', async () => {
  const { task, sdk, calls } = background();
  const creating = deferred();
  sdk.startBackgroundRunning = () => creating.promise;
  const start = task.start();
  await tick();
  const stop = task.stop();
  creating.resolve();
  await Promise.all([start, stop]);
  assert.equal(calls.stops, 1);
  assert.equal(calls.listener, null);
});

test('background shutdown failure remains retryable', async () => {
  const { task, sdk, calls } = background();
  await task.start();
  sdk.stopBackgroundRunning = async () => {
    if (++calls.stops === 1) throw new Error('temporary shutdown failure');
  };
  await assert.rejects(task.stop(), /temporary shutdown failure/);
  await task.stop();
  assert.equal(calls.stops, 2);
  assert.equal(calls.listener, null);
});

test('listener removal failure cannot skip native background task shutdown', async () => {
  const { task, sdk, calls } = background();
  await task.start();
  sdk.off = () => { throw new Error('listener already removed'); };
  await task.stop();
  assert.equal(calls.stops, 1);
});

test('queued cancellation from an old task cannot cancel the newly started task', async () => {
  const { task, calls } = background();
  await task.start();
  const oldCancel = calls.listener;
  await task.stop();
  await task.start();
  oldCancel({ reason: 1 });
  assert.equal(calls.cancelled, 0);
  assert.notEqual(calls.listener, null);
  await task.stop();
});

test('failed acquire removes only its owner and permits a clean retry', async () => {
  const { task, sdk, calls } = background();
  sdk.startBackgroundRunning = async () => { calls.starts++; throw new Error('temporary failure'); };
  await assert.rejects(task.acquire('mcp'), /temporary failure/);
  await task.release('mcp');
  assert.equal(calls.stops, 0);
  sdk.startBackgroundRunning = async () => { calls.starts++; };
  await task.acquire('mcp');
  assert.equal(calls.starts, 2);
  await task.release('mcp');
  assert.equal(calls.stops, 1);
});

test('release while acquire is pending stops the task instead of leaking an owner', async () => {
  const { task, sdk, calls } = background();
  const starting = deferred();
  sdk.startBackgroundRunning = () => { calls.starts++; return starting.promise; };
  const acquiring = task.acquire('mcp');
  await tick();
  const releasing = task.release('mcp');
  starting.resolve();
  await acquiring;
  await releasing;
  assert.equal(calls.starts, 1);
  assert.equal(calls.stops, 1);
  assert.equal(calls.listener, null);
});

test('MCP and VPN owner holds share one task until the last release', async () => {
  const { task, calls } = background();
  await task.acquire('vpn');
  await task.acquire('mcp');
  assert.equal(calls.starts, 1);
  await task.release('vpn');
  assert.equal(calls.stops, 0, 'MCP hold keeps the task alive');
  await task.release('vpn');
  assert.equal(calls.stops, 0, 'duplicate VPN release cannot drop MCP');
  await task.release('mcp');
  assert.equal(calls.stops, 1, 'last owner release stops the task');
  assert.equal(calls.listener, null);
});

test('system cancellation clears all owner holds so a later acquire restarts', async () => {
  const { task, calls } = background();
  await task.acquire('mcp');
  await task.acquire('vpn');
  calls.listener({ reason: 1 });
  assert.equal(calls.cancelled, 1);
  await task.release('mcp');
  assert.equal(calls.stops, 0);
  await task.acquire('mcp');
  assert.equal(calls.starts, 2);
  await task.release('mcp');
  await task.release('vpn');
});

test('normal background task shutdown does not trigger system-cancellation handling', async () => {
  const { task, sdk, calls } = background();
  await task.start();
  sdk.stopBackgroundRunning = async () => { calls.listener({ reason: 1 }); };
  await task.stop();
  assert.equal(calls.cancelled, 0);
  assert.equal(calls.listener, null);
});
