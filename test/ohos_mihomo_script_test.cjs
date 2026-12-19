const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const decl = f.load('ScriptDecl', path.join(ROOT, 'mihomo/app/ets/script'));
const cron = f.load('CronExpr', path.join(ROOT, 'mihomo/app/ets/script'));
const scheduler = f.load('SurgeCron', path.join(ROOT, 'mihomo/app/ets/script'));

test('parses Surge http-response declaration with body flags', () => {
  const rule = decl.parseScriptLine('http-response https://api.example.com/v1/user script-path=scripts/rewrite.js requires-body=1 max-size=1048576');
  assert.equal(rule.kind, 'http-response');
  assert.equal(rule.urlPattern, 'https://api.example.com/v1/user');
  assert.equal(rule.scriptPath, 'scripts/rewrite.js');
  assert.equal(rule.requiresBody, true);
  assert.equal(rule.maxSize, 1048576);
});

test('parses cron declaration and rejects malformed lines', () => {
  const rule = decl.parseScriptLine('cron "0 8 * * *" script-path=scripts/morning.js');
  assert.equal(rule.kind, 'cron');
  assert.equal(rule.cron, '0 8 * * *');
  assert.equal(decl.parseScriptLine('http-request https://x'), null);
  assert.equal(decl.parseScriptLine('unrelated config'), null);
});

test('parseScriptConfig reports the offending line number', () => {
  const ok = decl.parseScriptConfig('# comment\n\nhttp-request https://a script-path=a.js\ncron "*/5 * * * *" script-path=b.js');
  assert.equal(ok.ok, true);
  assert.equal(ok.rules.length, 2);
  const bad = decl.parseScriptConfig('http-request https://a script-path=a.js\nnot a rule');
  assert.equal(bad.ok, false);
  assert.ok(bad.error.includes('第 2 行'));
});

test('cron parser supports lists, ranges and steps', () => {
  assert.deepEqual(cron.parseCron('*/15 * * * *').minutes, [0, 15, 30, 45]);
  assert.deepEqual(cron.parseCron('5,10,20 * * * *').minutes, [5, 10, 20]);
  assert.deepEqual(cron.parseCron('* 8-10 * * *').hours, [8, 9, 10]);
  assert.equal(cron.parseCron('60 * * * *'), null);
  assert.equal(cron.parseCron('* * * *'), null);
});

test('nextRun finds the next local minute, hour and weekday', () => {
  const from = new Date(2026, 11, 17, 7, 58, 12);
  const every5 = cron.nextRun(cron.parseCron('*/5 * * * *'), from);
  assert.equal(every5.getHours(), 8);
  assert.equal(every5.getMinutes(), 0);

  const morning = cron.nextRun(cron.parseCron('0 8 * * *'), from);
  assert.equal(morning.getDate(), 17);
  assert.equal(morning.getHours(), 8);

  const monday = cron.nextRun(cron.parseCron('0 9 * * 1'), from);
  assert.equal(monday.getDay(), 1);
  assert.ok(monday.getTime() > from.getTime());
});

test('nextDueCron returns the earliest upcoming rule', () => {
  const rules = [
    decl.parseScriptLine('cron "0 9 * * *" script-path=a.js'),
    decl.parseScriptLine('cron "30 8 * * *" script-path=b.js'),
  ];
  const slot = scheduler.nextDueCron(rules, new Date(2026, 11, 17, 8, 0, 0));
  assert.equal(slot.rule.scriptPath, 'b.js');
  assert.equal(slot.at.getHours(), 8);
  assert.equal(slot.at.getMinutes(), 30);
});

test('parses in-app task declarations event and generic', () => {
  const event = decl.parseScriptLine('event vpn-start script-path=scripts/tunnel.js');
  assert.equal(event.kind, 'event');
  assert.equal(event.eventName, 'vpn-start');
  assert.equal(event.scriptPath, 'scripts/tunnel.js');
  assert.equal(event.urlPattern, '');
  const generic = decl.parseScriptLine('generic script-path=scripts/manual.js max-size=2048');
  assert.equal(generic.kind, 'generic');
  assert.equal(generic.eventName, '');
  assert.equal(generic.maxSize, 2048);
  assert.equal(decl.parseScriptLine('event vpn-stop script-path=scripts/down.js').eventName, 'vpn-stop');
});

test('rejects unsupported event names and explains why', () => {
  assert.deepEqual(decl.SUPPORTED_EVENTS, ['vpn-start', 'vpn-stop', 'network-change']);
  assert.equal(decl.parseScriptLine('event wifi script-path=scripts/net.js'), null);
  assert.match(decl.describeScriptLineError('event wifi script-path=scripts/net.js'), /不受支持/);
  // network-change is approved (user 2026-12-18) and driven by NetConnection.
  const netChange = decl.parseScriptLine('event network-change script-path=scripts/net.js');
  assert.equal(netChange.kind, 'event');
  assert.equal(netChange.eventName, 'network-change');
  assert.equal(decl.describeScriptLineError('event network-change script-path=scripts/net.js'), '');
  assert.equal(decl.describeScriptLineError('unrelated config'), '');
  const bad = decl.parseScriptConfig('event wifi script-path=scripts/net.js');
  assert.equal(bad.ok, false);
  assert.ok(bad.error.includes('第 1 行'));
  assert.ok(bad.error.includes('不受支持'));
});

test('VPN extension task host watches network changes with NetConnection under the approved permission', () => {
  const fs = require('node:fs');
  const host = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/script/ScriptTaskHost.ets'), 'utf8');
  assert.match(host, /import \{ connection \} from '@kit.NetworkKit'/);
  assert.match(host, /connection\.createNetConnection\(\)/);
  for (const evt of ['netAvailable', 'netCapabilitiesChange', 'netLost']) {
    assert.ok(host.includes(`conn.on('${evt}'`), `missing ${evt} listener`);
  }
  assert.match(host, /conn\.register\(/);
  assert.match(host, /conn\.unregister\(/);
  assert.match(host, /this\.port\.watchNetwork\(/);
  // The UI page must not keep a second scheduler / event watcher alive.
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoScripts.ets'), 'utf8');
  assert.ok(!page.includes('createNetConnection'));
  assert.ok(!page.includes('new CronScheduler'));
  assert.ok(!page.includes('启动调度'));
  const moduleText = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/module.json5'), 'utf8');
  const names = (moduleText.match(/ohos\.permission\.[A-Z_]+/g) || []);
  assert.ok(names.includes('ohos.permission.GET_NETWORK_INFO'));
  assert.ok(names.includes('ohos.permission.INTERNET'));
});

test('task kinds are limited to cron, event and generic', () => {
  assert.equal(decl.isTaskKind('cron'), true);
  assert.equal(decl.isTaskKind('event'), true);
  assert.equal(decl.isTaskKind('generic'), true);
  assert.equal(decl.isTaskKind('http-request'), false);
  assert.equal(decl.isTaskKind('http-response'), false);
});
