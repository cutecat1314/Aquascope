const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const mod = f.load('ScriptTaskHost', path.join(ROOT, 'mihomo/app/ets/script'));

function makePort(options) {
  const opts = options || {};
  const calls = { execute: [], logs: [], merged: [], engineLoads: 0, watches: 0, unregistered: 0 };
  let fire = null;
  const port = {
    loadDeclarations: async () => opts.declarations || '',
    moduleAdditions: () => ({
      rewrites: [],
      hosts: [],
      declarations: opts.additions || '',
      scriptArguments: opts.arguments || {}
    }),
    engineReady: () => opts.engineReady !== false,
    loadEngine: () => { calls.engineLoads++; },
    loadSecret: async () => 'secret',
    loadStore: async () => new Map([['k', 'v']]),
    mergeStore: async updates => { calls.merged.push(updates); },
    execute: (kind, rule, event, store, secret, argument) => {
      calls.execute.push({ kind, rule, event, store, secret, argument });
      return {
        ok: true,
        outcome: { kind, error: '', logs: ['x'.repeat(3)], storeUpdates: new Map([['a', 'b']]) }
      };
    },
    watchNetwork: cb => {
      calls.watches++;
      fire = cb;
      return () => { calls.unregistered++; fire = null; };
    },
    log: line => calls.logs.push(line)
  };
  return { port, calls, trigger: (name, detail) => { assert.ok(fire); fire(name, detail); } };
}

const tick = () => new Promise(resolve => setImmediate(resolve));

test('mergeTaskDeclarations keeps manual lines and only task lines from module additions', () => {
  const base = '# manual\ncron "0 8 * * *" script-path=scripts/hourly.js';
  const additions = [
    'http-request https://x.test/path script-path=hooks/h.js',
    'cron "30 8 * * *" script-path=modules/m1/scripts/script-0.js',
    'event vpn-start script-path=modules/m1/scripts/script-1.js',
    'generic script-path=modules/m1/scripts/script-2.js'
  ].join('\n');
  const merged = mod.mergeTaskDeclarations(base, additions);
  assert.ok(merged.includes('cron "0 8 * * *" script-path=scripts/hourly.js'));
  assert.ok(merged.includes('cron "30 8 * * *" script-path=modules/m1/scripts/script-0.js'));
  assert.ok(merged.includes('event vpn-start script-path=modules/m1/scripts/script-1.js'));
  assert.ok(merged.includes('generic script-path=modules/m1/scripts/script-2.js'));
  assert.ok(!merged.includes('http-request'));
  assert.equal(mod.mergeTaskDeclarations(base, ''), base);
});

test('start loads the engine, fires vpn-start, and stop fires vpn-stop once', async () => {
  const h = makePort({
    declarations: [
      'event vpn-start script-path=scripts/start.js',
      'event vpn-stop script-path=scripts/stop.js',
      'cron "0 8 * * *" script-path=scripts/hourly.js'
    ].join('\n'),
    additions: 'cron "30 8 * * *" script-path=modules/m1/scripts/script-0.js\nhttp-request https://x.test script-path=h.js'
  });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(host.isRunning(), true);
  assert.equal(h.calls.engineLoads, 1);
  assert.equal(h.calls.watches, 1);
  assert.equal(h.calls.execute.length, 1);
  const fired = h.calls.execute[0];
  assert.equal(fired.kind, 'event');
  assert.equal(fired.rule.scriptPath, 'scripts/start.js');
  assert.equal(fired.event.get('name'), 'vpn-start');
  assert.equal(fired.event.get('detail'), 'started');
  assert.equal(fired.store.get('k'), 'v');
  assert.equal(fired.secret, 'secret');
  assert.equal(h.calls.merged.length, 1);
  assert.equal(h.calls.merged[0].get('a'), 'b');
  assert.ok(host.lastStatus().includes('logs=1'));

  host.stop();
  await tick();
  assert.equal(host.isRunning(), false);
  assert.equal(h.calls.unregistered, 1);
  assert.equal(h.calls.execute.length, 2);
  assert.equal(h.calls.execute[1].rule.scriptPath, 'scripts/stop.js');
  assert.equal(h.calls.execute[1].event.get('name'), 'vpn-stop');
  host.stop();
  assert.equal(h.calls.unregistered, 1);
});

test('invalid declarations do not start the host or watch events', async () => {
  const h = makePort({ declarations: 'not a rule' });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(host.isRunning(), false);
  assert.equal(h.calls.watches, 0);
  assert.equal(h.calls.execute.length, 0);
  assert.equal(h.calls.engineLoads, 0);
  assert.ok(host.lastStatus().includes('脚本声明无效'));
});

test('a missing engine skips execution and reports why', async () => {
  const h = makePort({
    declarations: 'event vpn-start script-path=scripts/start.js',
    engineReady: false
  });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(host.isRunning(), true);
  assert.equal(h.calls.engineLoads, 0);
  assert.equal(h.calls.execute.length, 0);
  assert.ok(host.lastStatus().includes('脚本引擎未安装'));
  host.stop();
  await tick();
  assert.equal(h.calls.execute.length, 0);
});

test('network-change events fire every matching declaration with the event payload', async () => {
  const h = makePort({
    declarations: [
      'event network-change script-path=scripts/net-a.js',
      'event network-change script-path=scripts/net-b.js',
      'event vpn-start script-path=scripts/start.js'
    ].join('\n')
  });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  h.calls.execute.length = 0;
  h.trigger('network-change', 'netLost:7');
  await tick();
  assert.equal(h.calls.execute.length, 2);
  assert.equal(h.calls.execute[0].rule.scriptPath, 'scripts/net-a.js');
  assert.equal(h.calls.execute[1].rule.scriptPath, 'scripts/net-b.js');
  assert.equal(h.calls.execute[0].event.get('name'), 'network-change');
  assert.equal(h.calls.execute[0].event.get('detail'), 'netLost:7');
  assert.ok(host.lastEvent().includes('network-change'));
  host.stop();
  await tick();
});

test('module cron declarations are parsed into the host rule set', async () => {
  const h = makePort({
    declarations: '',
    additions: 'event vpn-start script-path=modules/m1/scripts/script-0.js\ncron "*/5 * * * *" script-path=modules/m1/scripts/script-1.js'
  });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(h.calls.execute.length, 1);
  assert.equal(h.calls.execute[0].rule.scriptPath, 'modules/m1/scripts/script-0.js');
  assert.equal(host.isRunning(), true);
  host.stop();
  await tick();
});

test('module task scripts receive their [Argument] values; manual ones receive none', async () => {
  const h = makePort({
    declarations: 'event vpn-start script-path=scripts/start.js',
    additions: 'cron "30 8 * * *" script-path=modules/m1/scripts/sign-in.js',
    arguments: { 'modules/m1/scripts/sign-in.js': { mode: 'auto', retries: '3' } }
  });
  const host = new mod.ScriptTaskHost(h.port);
  await host.start();
  assert.equal(h.calls.execute.length, 1);
  const manual = h.calls.execute[0];
  assert.equal(manual.rule.scriptPath, 'scripts/start.js');
  assert.equal(manual.argument, undefined);
  host.onCron({ kind: 'cron', cron: '30 8 * * *', scriptPath: 'modules/m1/scripts/sign-in.js' });
  await tick();
  assert.equal(h.calls.execute.length, 2);
  const module = h.calls.execute[1];
  assert.equal(module.kind, 'cron');
  assert.equal(module.rule.scriptPath, 'modules/m1/scripts/sign-in.js');
  assert.equal(module.argument.get('mode'), 'auto');
  assert.equal(module.argument.get('retries'), '3');
  host.stop();
  await tick();
});
