const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const net = f.load('NetworkChange', path.join(ROOT, 'mihomo/app/ets/script'));
const decl = f.load('ScriptDecl', path.join(ROOT, 'mihomo/app/ets/script'));
const hostMod = f.load('ScriptTaskHost', path.join(ROOT, 'mihomo/app/ets/script'));
const hooks = f.load('MitmHooks', path.join(ROOT, 'mihomo/app/ets/data'));

const tick = () => new Promise(resolve => setImmediate(resolve));

function state(type, connected, netId, vpn) {
  return { netId, type, connected, vpn: vpn === true };
}

function fakeTimer() {
  const queue = [];
  return {
    timer: (fn, delay) => { queue.push({ fn, delay }); },
    run: () => {
      const items = queue.splice(0, queue.length);
      for (const item of items) {
        item.fn();
      }
    },
    pending: () => queue.length,
    delays: () => queue.map(item => item.delay)
  };
}

function gateWithTimer() {
  const fired = [];
  const t = fakeTimer();
  const gate = new net.NetworkChangeGate(net.NETWORK_DEBOUNCE_MS, change => fired.push(change), t.timer);
  return { gate, fired, t };
}

function makePort(options) {
  const opts = options || {};
  const calls = { execute: [], logs: [], watches: 0, unregistered: 0 };
  let fire = null;
  const port = {
    loadDeclarations: async () => opts.declarations || '',
    moduleAdditions: () => ({ rewrites: [], hosts: [], declarations: opts.additions || '', scriptArguments: {} }),
    engineReady: () => opts.engineReady !== false,
    loadEngine: () => {},
    loadSecret: async () => 'secret',
    loadStore: async () => new Map(),
    mergeStore: async () => {},
    execute: (kind, rule, event, store, secret, argument) => {
      calls.execute.push({ kind, rule, event, store, secret, argument });
      return { ok: true, outcome: { kind, error: '', logs: [], storeUpdates: new Map() } };
    },
    watchNetwork: cb => {
      calls.watches++;
      fire = cb;
      return () => { calls.unregistered++; fire = null; };
    },
    log: line => calls.logs.push(line)
  };
  return {
    port,
    calls,
    trigger: (name, detail, extra) => {
      assert.ok(fire, 'network watcher not registered');
      fire(name, detail, extra);
    }
  };
}

test('networkTypeName maps bearer types with a stable priority', () => {
  assert.equal(net.networkTypeName([]), 'none');
  assert.equal(net.networkTypeName([1]), 'wifi');
  assert.equal(net.networkTypeName([0]), 'cellular');
  assert.equal(net.networkTypeName([3]), 'ethernet');
  assert.equal(net.networkTypeName([2]), 'bluetooth');
  assert.equal(net.networkTypeName([4]), 'vpn');
  assert.equal(net.networkTypeName([9]), 'other');
  // wifi wins over a cellular bearer reported alongside it
  assert.equal(net.networkTypeName([0, 1]), 'wifi');
  assert.equal(net.networkTypeName([3, 0]), 'cellular');
});

test('gate reports the first change, dedupes repeats and coalesces a burst', () => {
  const { gate, fired, t } = gateWithTimer();
  gate.seed(state('wifi', true, 10));
  assert.equal(gate.observe(state('wifi', true, 10), 'netCapabilitiesChange:10'), false);
  assert.equal(gate.hasPending(), false);

  assert.equal(gate.observe(state('cellular', true, 20), 'netAvailable:20'), true);
  // the same state arriving again while pending is not a second report
  assert.equal(gate.observe(state('cellular', true, 20), 'netCapabilitiesChange:20'), true);
  assert.equal(t.pending(), 1);
  assert.deepEqual(t.delays(), [net.NETWORK_DEBOUNCE_MS]);

  t.run();
  assert.equal(fired.length, 1);
  assert.equal(fired[0].detail, 'cellular:connected:20');
  assert.equal(fired[0].source, 'netAvailable:20');
  assert.equal(fired[0].state.type, 'cellular');
  assert.equal(gate.fireCount(), 1);
  assert.equal(gate.hasPending(), false);

  // already reported: no repeat, and no timer is queued
  assert.equal(gate.observe(state('cellular', true, 20), 'netCapabilitiesChange:20'), false);
  assert.equal(t.pending(), 0);

  // losing the default network is a change too
  assert.equal(gate.observe(state('none', false, 0), 'netLost:20'), true);
  t.run();
  assert.equal(fired.length, 2);
  assert.equal(fired[1].detail, 'none:disconnected:0');
});

test('gate drops VPN states so the app tunnel cannot retrigger scripts', () => {
  const { gate, fired, t } = gateWithTimer();
  gate.seed(state('wifi', true, 10));
  assert.equal(gate.observe(state('vpn', true, 31, true), 'netAvailable:31'), false);
  assert.equal(gate.observe(state('wifi', true, 31, true), 'netCapabilitiesChange:31'), false);
  assert.equal(gate.hasPending(), false);
  assert.equal(t.pending(), 0);
  t.run();
  assert.equal(fired.length, 0);
  assert.equal(net.isReportableNetworkState(state('vpn', true, 31, true)), false);
  assert.equal(net.isReportableNetworkState(state('wifi', true, 10)), true);
  // the physical network is unchanged after the tunnel comes and goes
  assert.equal(gate.observe(state('wifi', true, 10), 'netAvailable:10'), false);
});

test('a stale timer callback cannot fire after a newer observation', () => {
  const { gate, fired, t } = gateWithTimer();
  assert.equal(gate.observe(state('wifi', true, 10), 'netAvailable:10'), true);
  assert.equal(gate.observe(state('wifi', true, 11), 'netAvailable:11'), true);
  assert.equal(t.pending(), 2);
  t.run();
  assert.equal(fired.length, 1);
  assert.equal(fired[0].detail, 'wifi:connected:11');
});

test('dispose cancels a pending report', () => {
  const { gate, fired, t } = gateWithTimer();
  assert.equal(gate.observe(state('wifi', true, 10), 'netAvailable:10'), true);
  gate.dispose();
  assert.equal(gate.hasPending(), false);
  t.run();
  assert.equal(fired.length, 0);
  // the gate stays usable after dispose
  assert.equal(gate.observe(state('cellular', true, 20), 'netAvailable:20'), true);
  t.run();
  assert.equal(fired.length, 1);
});

test('Loon network-changed lines parse as event network-change with comma options', () => {
  const rule = decl.parseScriptLine(
    'network-changed script-path=network.js,tag=Network changed,timeout=300,argument="1234",enable=true');
  assert.equal(rule.kind, 'event');
  assert.equal(rule.eventName, 'network-change');
  assert.equal(rule.scriptPath, 'network.js');
  assert.equal(rule.enabled, true);

  assert.equal(decl.parseScriptLine('network-changed script-path=net.js,enable=false').enabled, false);
  assert.equal(decl.parseScriptLine('network-changed script-path=net.js,enabled = false').enabled, false);
  assert.equal(decl.parseScriptLine('network-changed script-path=net.js').enabled, true);
  assert.equal(decl.parseScriptLine('event vpn-start script-path=a.js').enabled, true);
  assert.equal(decl.parseScriptLine('cron "0 8 * * *" script-path=a.js,enable=false').enabled, false);

  // no script-path is still a rejected line, with an explanation
  assert.equal(decl.parseScriptLine('network-changed'), null);
  assert.match(decl.describeScriptLineError('network-changed'), /script-path/);

  // comma-separated hook options are read as well
  const hook = decl.parseScriptLine('http-request https://a/* script-path=a.js,requires-body=true,max-size=1024');
  assert.equal(hook.scriptPath, 'a.js');
  assert.equal(hook.requiresBody, true);
  assert.equal(hook.maxSize, 1024);
  assert.equal(decl.parseScriptLine('http-request https://a/* script-path=a.js,requires-body=0').requiresBody, false);
});

test('module declarations keep enable=false when rebuilt', () => {
  const disabled = {
    kind: 'event', urlPattern: '', scriptPath: 'x.js', cron: '', eventName: 'network-change',
    requiresBody: false, maxSize: 0, enabled: false
  };
  assert.equal(
    hooks.moduleScriptDeclaration(disabled, 'modules/m/scripts/script-0.js'),
    'event network-change script-path=modules/m/scripts/script-0.js enable=false'
  );
  const enabled = Object.assign({}, disabled, { enabled: true });
  assert.equal(
    hooks.moduleScriptDeclaration(enabled, 'modules/m/scripts/script-0.js'),
    'event network-change script-path=modules/m/scripts/script-0.js'
  );
});

test('mergeTaskDeclarations keeps network-changed lines from module additions', () => {
  const merged = hostMod.mergeTaskDeclarations('', [
    'http-request https://x.test script-path=hooks/h.js',
    'network-changed script-path=modules/m1/scripts/script-0.js'
  ].join('\n'));
  assert.equal(merged.trim(), 'network-changed script-path=modules/m1/scripts/script-0.js');
});

test('host skips disabled declarations and passes the network payload to scripts', async () => {
  const h = makePort({
    declarations: [
      'network-changed script-path=scripts/net.js',
      'event vpn-start script-path=scripts/off.js enable=false',
      'cron "0 8 * * *" script-path=scripts/off-cron.js enable=false'
    ].join('\n')
  });
  const host = new hostMod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(host.isRunning(), true);
  // vpn-start is disabled, so nothing ran at start
  assert.equal(h.calls.execute.length, 0);
  assert.ok(h.calls.logs.some(line => line.includes('rules=1 disabled=2')));

  const extra = new Map([
    ['network', 'wifi'],
    ['connected', 'true'],
    ['netId', '11'],
    ['source', 'netAvailable:11']
  ]);
  h.trigger('network-change', 'wifi:connected:11', extra);
  await tick();
  assert.equal(h.calls.execute.length, 1);
  const call = h.calls.execute[0];
  assert.equal(call.kind, 'event');
  assert.equal(call.rule.scriptPath, 'scripts/net.js');
  assert.equal(call.event.get('name'), 'network-change');
  assert.equal(call.event.get('detail'), 'wifi:connected:11');
  assert.equal(call.event.get('network'), 'wifi');
  assert.equal(call.event.get('connected'), 'true');
  assert.equal(call.event.get('netId'), '11');
  assert.equal(call.event.get('source'), 'netAvailable:11');
  assert.ok(host.lastEvent().includes('network-change'));

  // the payload can never overwrite the event identity
  h.trigger('network-change', 'wifi:connected:12', new Map([['name', 'spoofed'], ['detail', 'spoofed']]));
  await tick();
  assert.equal(h.calls.execute.length, 2);
  assert.equal(h.calls.execute[1].event.get('name'), 'network-change');
  assert.equal(h.calls.execute[1].event.get('detail'), 'wifi:connected:12');

  host.stop();
  await tick();
  assert.equal(h.calls.unregistered, 1);
});

test('device watcher reads the default network through the gate', () => {
  const host = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/script/ScriptTaskHost.ets'), 'utf8');
  assert.match(host, /connection\.hasDefaultNetSync\(\)/);
  assert.match(host, /connection\.getDefaultNetSync\(\)/);
  assert.match(host, /connection\.getNetCapabilitiesSync\(handle\)/);
  assert.match(host, /connection\.NetBearType\.BEARER_VPN/);
  assert.match(host, /connection\.NetCap\.NET_CAPABILITY_NOT_VPN/);
  assert.match(host, /new NetworkChangeGate\(NETWORK_DEBOUNCE_MS/);
  assert.match(host, /active\.seed\(readDefaultNetworkState\(\)\)/);
  assert.match(host, /fire\('network-change', change\.detail, extra\)/);
  // the old behaviour fired on every raw callback
  assert.ok(!host.includes("fire('network-change', `netAvailable"));
  assert.ok(!host.includes("fire('network-change', `netLost"));
});
