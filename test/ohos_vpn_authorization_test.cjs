// API 26 VPN authorization observer with lazy API 20-25 fallback.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

async function observerFixture() {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  let registered = null;
  let registrations = 0;
  let unregistrations = 0;
  const observer = {
    onAuthorizationResult(callback) { registrations++; registered = callback; },
    offAuthorizationResult(callback) {
      unregistrations++;
      if (callback) assert.equal(callback, registered);
      registered = null;
    },
  };
  network.createVpnObserver = () => observer;
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  return {
    f, authorization,
    emit(granted) { assert.equal(typeof registered, 'function'); registered(granted); },
    get registered() { return registered; },
    get registrations() { return registrations; },
    get unregistrations() { return unregistrations; },
  };
}

test('denial is reported once for the active token and unregisters on stop', async () => {
  const s = await observerFixture();
  const denials = [];
  const started = await s.authorization.start(7, () => denials.push(7));
  assert.equal(started, true);
  const callback = s.registered;
  s.emit(false);
  callback(false);
  assert.deepEqual(denials, [7]);
  s.authorization.stop();
  assert.equal(s.unregistrations, 1);
});

test('synchronous denial during registration is delivered and unregistered once', async () => {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  let offCalls = 0;
  network.createVpnObserver = () => ({
    onAuthorizationResult(callback) { callback(false); },
    offAuthorizationResult() { offCalls++; },
  });
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  let denials = 0;
  assert.equal(await authorization.start(9, () => { denials++; }), false);
  assert.equal(denials, 1);
  assert.equal(offCalls, 1);
  authorization.stop();
  assert.equal(offCalls, 1);
});

test('authorization granted does not report denial or mark tunnel running', async () => {
  const s = await observerFixture();
  let denied = 0;
  assert.equal(await s.authorization.start(8, () => denied++), true);
  s.emit(true);
  assert.equal(denied, 0);
  assert.equal(s.f.state.running, false);
  assert.equal(s.f.state.starting, false);
});

test('starting a new session replaces the previous observer and ignores stale token', async () => {
  const s = await observerFixture();
  const denied = [];
  await s.authorization.start(1, () => denied.push(1));
  const firstCallback = s.registered;
  await s.authorization.start(2, () => denied.push(2));
  assert.equal(s.unregistrations, 1);
  assert.equal(s.registrations, 2);
  firstCallback(false);
  assert.deepEqual(denied, []);
  s.emit(false);
  assert.deepEqual(denied, [2]);
});

test('missing API 26 observer uses the legacy path without throwing', async () => {
  const f = fixture();
  delete f.stubs['@kit.NetworkKit'].vpnExtension.createVpnObserver;
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  assert.equal(await authorization.start(1, () => assert.fail('must not deny')), false);
  assert.doesNotThrow(() => authorization.stop());
});

test('observer factory and registration failures are non-fatal and idempotent', async () => {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  network.createVpnObserver = () => { throw new Error('unavailable'); };
  assert.equal(await authorization.start(1, () => {}), false);

  let offCalls = 0;
  network.createVpnObserver = () => ({
    onAuthorizationResult() { throw new Error('registration failed'); },
    offAuthorizationResult() { offCalls++; },
  });
  assert.equal(await authorization.start(2, () => {}), false);
  assert.equal(offCalls, 1);
  assert.doesNotThrow(() => authorization.stop());
  assert.equal(offCalls, 1);
});

test('stop while dynamic import is pending prevents observer creation', async () => {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  let createCalls = 0;
  network.createVpnObserver = () => { createCalls++; return {
    onAuthorizationResult() {}, offAuthorizationResult() {},
  }; };
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  const pending = authorization.start(4, () => {});
  authorization.stop();
  assert.equal(await pending, false);
  assert.equal(createCalls, 0);
  assert.doesNotThrow(() => authorization.stop());
});

test('observer is created once and reused after stop and by a new ability instance', async () => {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  let created = 0;
  let registrations = 0;
  let unregistrations = 0;
  const observer = {
    onAuthorizationResult() { registrations++; },
    offAuthorizationResult() { unregistrations++; },
  };
  network.createVpnObserver = () => { created++; return observer; };
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const first = new VpnAuthorization();
  assert.equal(await first.start(1, () => {}), true);
  first.stop();
  const second = new VpnAuthorization();
  assert.equal(await second.start(2, () => {}), true);
  second.stop();
  // Releasing the observer would let the NAPI finalizer freeze the UI thread.
  assert.equal(created, 1);
  assert.equal(registrations, 2);
  assert.equal(unregistrations, 2);
});

test('overlapping starts share one process observer', async () => {
  const f = fixture();
  const network = f.stubs['@kit.NetworkKit'].vpnExtension;
  let created = 0;
  network.createVpnObserver = () => {
    created++;
    return { onAuthorizationResult() {}, offAuthorizationResult() {} };
  };
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  const first = authorization.start(1, () => {});
  const second = authorization.start(2, () => {});
  assert.deepEqual(await Promise.all([first, second]), [false, true]);
  assert.equal(created, 1);
});

test('off failure during teardown does not escape the lifecycle method', async () => {
  const f = fixture();
  f.stubs['@kit.NetworkKit'].vpnExtension.createVpnObserver = () => ({
    onAuthorizationResult() {},
    offAuthorizationResult() { throw new Error('already released'); },
  });
  const { VpnAuthorization } = f.load('VpnAuthorization');
  const authorization = new VpnAuthorization();
  assert.equal(await authorization.start(3, () => {}), true);
  assert.doesNotThrow(() => authorization.stop());
});
