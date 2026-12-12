// Startup contract of the real VpnTunnel.ets: transient create failures must be
// retried on a fresh VpnConnection, the extension process must be excluded from
// its own tunnel, and idle TUN polling must back off instead of spinning.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

function setup(createResults) {
  const f = fixture();
  const tunnelClass = f.tunnel.constructor;
  // Keep the retry schedule short enough for a unit test while preserving the
  // real growth between attempts.
  tunnelClass.CREATE_RETRY_DELAYS[1] = 5;
  tunnelClass.CREATE_RETRY_DELAYS[2] = 5;
  const handles = [];
  const attempts = [];
  const events = [];
  f.stubs['@kit.NetworkKit'].vpnExtension.createVpnConnection = () => {
    const handle = {
      id: handles.length,
      async create() {
        attempts.push(handle.id);
        events.push(['create', handle.id]);
        const outcome = createResults[attempts.length - 1] ?? 'ok';
        if (outcome === 'ok') return 21;
        const error = new Error('System internal error');
        error.code = outcome;
        throw error;
      },
      async destroy() { events.push(['destroy', handle.id]); },
      async protectProcessNet() { events.push(['protect', handle.id]); },
    };
    handles.push(handle);
    return handle;
  };
  return { f, handles, attempts, events };
}

test('a transient 2200003 retries on a fresh VpnConnection and then starts', async () => {
  const s = setup([2200003, 2200003, 'ok']);
  await s.f.tunnel.start();
  assert.equal(s.attempts.length, 3);
  assert.equal(new Set(s.attempts).size, 3, 'every attempt needs its own VpnConnection');
  assert.equal(s.f.state.running, true);
  assert.equal(s.f.state.error, '');
  s.f.tunnel.stop();
});

test('a failed create is cleaned up before the retry attempt runs', async () => {
  const s = setup([2203002, 'ok']);
  await s.f.tunnel.start();
  assert.equal(s.attempts.length, 2);
  const firstCreate = s.events.findIndex(e => e[0] === 'create' && e[1] === s.attempts[0]);
  const secondCreate = s.events.findIndex(e => e[0] === 'create' && e[1] === s.attempts[1]);
  const cleanup = s.events.findIndex((e, index) => e[0] === 'destroy' && index > firstCreate);
  assert.ok(cleanup > firstCreate, 'the failed attempt must be destroyed');
  assert.ok(cleanup < secondCreate, 'cleanup must happen before the retry');
  s.f.tunnel.stop();
});

test('own traffic is excluded from the tunnel right after create', async () => {
  const s = setup(['ok']);
  await s.f.tunnel.start();
  assert.equal(s.events.filter(e => e[0] === 'protect').length, 1);
  assert.equal(s.f.state.running, true);
  s.f.tunnel.stop();
});

test('a protectProcessNet failure never tears down a running tunnel', async () => {
  const f = fixture();
  f.stubs['@kit.NetworkKit'].vpnExtension.createVpnConnection = () => ({
    async create() { return 21; },
    async destroy() {},
    async protectProcessNet() { throw new Error('not supported'); },
  });
  await f.tunnel.start();
  assert.equal(f.state.running, true);
  assert.equal(f.state.error, '');
  f.tunnel.stop();
});

test('missing protectProcessNet on API20-21 keeps the tunnel running with app-filter fallback', async () => {
  const f = fixture();
  f.tunnel.params.ownBundleName = 'com.aquascope.app';
  f.stubs['@kit.NetworkKit'].vpnExtension.createVpnConnection = () => ({
    async create() { return 22; },
    async destroy() {},
  });
  await f.tunnel.start();
  assert.equal(f.state.running, true);
  assert.equal(f.state.error, '');
  assert.deepEqual(f.tunnel.buildVpnConfigForTest().blockedApplications, ['com.aquascope.app']);
  f.tunnel.stop();
});

test('a non-retryable create error is reported without extra attempts', async () => {
  const s = setup([2200001]);
  await s.f.tunnel.start();
  assert.equal(s.attempts.length, 1);
  assert.equal(s.f.state.running, false);
  assert.match(s.f.state.error, /vpn create failed/);
});

test('VPN application filters never route Aquascope itself through its own tunnel', () => {
  const f = fixture();
  f.tunnel.params.ownBundleName = 'com.aquascope.app';
  f.tunnel.params.disallowApps = ['com.example.blocked', 'com.aquascope.app'];
  const blocked = f.tunnel.buildVpnConfigForTest();
  assert.deepEqual(blocked.blockedApplications,
    ['com.aquascope.app', 'com.example.blocked']);
  assert.equal(blocked.trustedApplications, undefined);

  f.tunnel.params.disallowApps = [];
  f.tunnel.params.allowApps = ['com.example.browser', 'com.aquascope.app'];
  const trusted = f.tunnel.buildVpnConfigForTest();
  assert.deepEqual(trusted.trustedApplications, ['com.example.browser']);
  assert.equal(trusted.blockedApplications, undefined);

  f.tunnel.params.allowApps = ['com.aquascope.app'];
  assert.throws(() => f.tunnel.buildVpnConfigForTest(), /whitelist must include/);
});

test('idle TUN polling backs off geometrically and is capped', () => {
  const tunnelClass = fixture().tunnel.constructor;
  assert.equal(tunnelClass.eagainDelayMs(1), 5);
  assert.equal(tunnelClass.eagainDelayMs(2), 10);
  assert.ok(tunnelClass.eagainDelayMs(4) > tunnelClass.eagainDelayMs(2));
  assert.equal(tunnelClass.eagainDelayMs(50), 120);
  assert.equal(tunnelClass.eagainDelayMs(1000), 120);
});
