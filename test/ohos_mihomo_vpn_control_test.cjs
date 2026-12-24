// Host tests for the single VPN toggle implementation shared by the dashboard and the
// requests tab (mihomo/app/ets/data/VpnControl.ets). The SDK-facing modules are stubbed so
// the ordering guarantees of K22 (release the page MITM listener before asking for a
// tunnel) and the readiness polling can be pinned without a device.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture, deferred, tick } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA_DIR = path.join(ROOT, 'mihomo/app/ets/data');

function setup(options = {}) {
  const f = fixture();
  const state = {
    calls: [],
    own: options.own ?? { running: false },
    stopResult: options.stopResult ?? { ok: true },
    requestError: options.requestError ?? null,
    versionOk: options.versionOk ?? true,
    versionError: options.versionError ?? null,
    tunEnabled: options.tunEnabled ?? true,
  };
  f.stubs['./MihomoApi'] = {};
  f.stubs['./MitmApi'] = {
    proxyStatus: () => {
      state.calls.push('proxyStatus');
      return state.own;
    },
    stopProxy: () => {
      state.calls.push('stopProxy');
      return state.stopResult;
    },
  };
  f.stubs['../core/MihomoSession'] = {
    requestMihomo: async (ctx, on) => {
      state.calls.push(`requestMihomo:${on}:${ctx === CTX ? 'ctx' : 'other'}`);
      if (state.requestError) throw state.requestError;
    },
  };
  const m = f.load('VpnControl', DATA_DIR);
  const api = {
    getConfigs: async () => {
      state.calls.push('getConfigs');
      return { ok: true, data: { tun: { enable: state.tunEnabled } } };
    },
    getVersion: async () => {
      state.calls.push('getVersion');
      if (state.versionError) throw state.versionError;
      return state.versionOk ? { ok: true, value: { version: 'v1.19.35' } } : { ok: false, error: 'unreachable' };
    },
  };
  return { f, m, state, api };
}

const CTX = { tag: 'ui-ability-context' };

async function withInstantTimers(run) {
  const original = global.setTimeout;
  global.setTimeout = (fn) => {
    fn();
    return 0;
  };
  try {
    return await run();
  } finally {
    global.setTimeout = original;
  }
}

test('releases the page MITM listener before requesting the tunnel, then waits for the kernel', async () => {
  const { f, m, state, api } = setup({ own: { running: true } });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.deepEqual(state.calls, ['proxyStatus', 'stopProxy', 'requestMihomo:true:ctx', 'getVersion', 'getConfigs']);
  assert.equal(outcome.ok, true);
  assert.equal(outcome.state, '运行中');
  assert.match(outcome.detail, /^已释放页面 MITM 代理端口，/);
  assert.equal(f.storage.get('mihomoTunnelActive'), true);
});

test('keeps the page listener when nothing in the page owns it', async () => {
  for (const own of [{ running: false }, null]) {
    const { m, state, api } = setup({ own });
    const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
    assert.deepEqual(state.calls, ['proxyStatus', 'requestMihomo:true:ctx', 'getVersion', 'getConfigs']);
    assert.equal(outcome.ok, true);
    assert.equal(outcome.state, '运行中');
    assert.equal(outcome.detail.includes('已释放'), false);
  }
});

test('never requests a tunnel when the page listener cannot be released (K22)', async () => {
  const { f, m, state, api } = setup({
    own: { running: true },
    stopResult: { ok: false, error: 'port busy' },
  });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.deepEqual(state.calls, ['proxyStatus', 'stopProxy']);
  assert.equal(outcome.ok, false);
  assert.equal(outcome.state, '启动失败');
  assert.match(outcome.detail, /页面 MITM 代理停止失败：port busy/);
  assert.equal(f.storage.get('mihomoTunnelActive'), undefined);
});

test('reports a failed tunnel request and leaves the session flag untouched', async () => {
  const { f, m, state, api } = setup({ requestError: new Error('vpn_extension_unavailable') });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.deepEqual(state.calls, ['proxyStatus', 'requestMihomo:true:ctx']);
  assert.equal(outcome.ok, false);
  assert.equal(outcome.state, '启动失败');
  assert.equal(outcome.detail, 'vpn_extension_unavailable');
  assert.equal(f.storage.get('mihomoTunnelActive'), undefined);
});

test('timeout reports failure and stops the incomplete VPN to restore connectivity', async () => {
  const { f, m, state, api } = setup({ versionOk: false });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.equal(state.calls.filter(call => call === 'getVersion').length, 60);
  assert.equal(state.calls.at(-1), 'requestMihomo:false:ctx');
  assert.equal(outcome.ok, false);
  assert.equal(outcome.state, '启动失败');
  assert.match(outcome.detail, /控制端口或 TUN 未就绪/);
  assert.equal(f.storage.get('mihomoTunnelActive'), false);
});

test('a live controller with a disabled TUN never reports VPN success', async () => {
  const { f, m, state, api } = setup({ tunEnabled: false });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.equal(outcome.ok, false);
  assert.equal(state.calls.filter(call => call === 'getConfigs').length, 60);
  assert.equal(state.calls.at(-1), 'requestMihomo:false:ctx');
  assert.equal(f.storage.get('mihomoTunnelActive'), false);
});

test('stop during readiness polling prevents a late successful probe reviving the UI', async () => {
  const { f, m, api } = setup();
  const pending = deferred();
  api.getConfigs = () => pending.promise;
  await withInstantTimers(async () => {
    const starting = m.startMihomoVpn(CTX, api);
    await tick();
    assert.equal((await m.stopMihomoVpn(CTX)).ok, true);
    pending.resolve({ ok: true, data: { tun: { enable: true } } });
    assert.equal((await starting).state, '已取消');
  });
  assert.equal(f.storage.get('mihomoTunnelActive'), false);
});

test('a probe that throws is treated as a failed start and tears down its VPN', async () => {
  const { m, api, state, f } = setup({ versionError: new Error('socket closed') });
  const outcome = await withInstantTimers(() => m.startMihomoVpn(CTX, api));
  assert.equal(outcome.ok, false);
  assert.equal(outcome.state, '启动失败');
  assert.equal(outcome.detail, 'socket closed');
  assert.equal(state.calls.at(-1), 'requestMihomo:false:ctx');
  assert.equal(f.storage.get('mihomoTunnelActive'), false);
});

test('stop asks the extension to stop and clears the session flag', async () => {
  const { f, m, state } = setup();
  f.storage.setOrCreate('mihomoTunnelActive', true);
  const outcome = await m.stopMihomoVpn(CTX);
  assert.deepEqual(state.calls, ['requestMihomo:false:ctx']);
  assert.equal(outcome.ok, true);
  assert.equal(outcome.state, '已停止');
  assert.equal(f.storage.get('mihomoTunnelActive'), false);
});

test('a failed stop request is reported and keeps the flag as it was', async () => {
  const { f, m } = setup({ requestError: new Error('extension gone') });
  f.storage.setOrCreate('mihomoTunnelActive', true);
  const outcome = await m.stopMihomoVpn(CTX);
  assert.equal(outcome.ok, false);
  assert.equal(outcome.state, '停止失败');
  assert.equal(outcome.detail, 'extension gone');
  assert.equal(f.storage.get('mihomoTunnelActive'), true);
});
