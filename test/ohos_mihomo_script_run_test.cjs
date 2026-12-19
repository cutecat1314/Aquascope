const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const run = f.load('ScriptRun', path.join(ROOT, 'mihomo/app/ets/script'));

function mapOf(pairs) {
  const map = new Map();
  for (const [key, value] of pairs) map.set(key, value);
  return map;
}

test('buildScriptInput serializes type, script and persistent store', () => {
  const input = JSON.parse(run.buildScriptInput('cron', 'morning.js', 'console.log("a\\nb")', mapOf([['k', 'v"1']])));
  assert.equal(input.type, 'cron');
  assert.equal(input.scriptName, 'morning.js');
  assert.equal(input.script, 'console.log("a\\nb")');
  assert.deepEqual(input.store, { k: 'v"1' });
  assert.equal(input.controllerPort, undefined);
  assert.equal(input.secret, undefined);
});

test('buildScriptInput passes controller access only when port and secret are present', () => {
  const withController = JSON.parse(run.buildScriptInput('cron', 'switch.js', '$done()', new Map(),
    { port: 9090, secret: 'sekret' }));
  assert.equal(withController.controllerPort, 9090);
  assert.equal(withController.secret, 'sekret');
  const noSecret = JSON.parse(run.buildScriptInput('cron', 'switch.js', '$done()', new Map(),
    { port: 9090, secret: '' }));
  assert.equal(noSecret.controllerPort, undefined);
});

test('parseStoreJson and mergeStoreJson keep unrelated keys', () => {
  const parsed = run.parseStoreJson('{"a":"1","b":2}');
  assert.equal(parsed.get('a'), '1');
  assert.equal(parsed.get('b'), '2');
  const merged = JSON.parse(run.mergeStoreJson('{"a":"1"}', mapOf([['a', '2'], ['c', '3']])));
  assert.deepEqual(merged, { a: '2', c: '3' });
  assert.equal(run.parseStoreJson('not json').size, 0);
});

test('parseScriptOutcome reads kind, logs and store updates', () => {
  const outcome = run.parseScriptOutcome('{"kind":"cron","logs":["tick","done"],"storeUpdates":{"n":"7"}}');
  assert.equal(outcome.kind, 'cron');
  assert.deepEqual(outcome.logs, ['tick', 'done']);
  assert.equal(outcome.storeUpdates.get('n'), '7');
  assert.equal(outcome.error, '');
});

test('parseScriptOutcome rejects empty and malformed payloads', () => {
  assert.equal(run.parseScriptOutcome('').error, '引擎返回为空');
  assert.equal(run.parseScriptOutcome('<html>').error, '引擎返回不是合法 JSON');
  const failed = run.parseScriptOutcome('{"kind":"error","error":"boom"}');
  assert.equal(failed.kind, 'error');
  assert.equal(failed.error, 'boom');
});

test('resolveScriptPath joins relative paths under kernel home', () => {
  assert.equal(run.resolveScriptPath('/data/files', 'scripts/a.js'), '/data/files/mihomo/scripts/a.js');
  assert.equal(run.resolveScriptPath('/data/files', '/abs/a.js'), '/abs/a.js');
  assert.equal(run.resolveScriptPath('/data/files', 'https://example.com/a.js'), '');
  assert.equal(run.resolveScriptPath('/data/files', '  '), '');
});

test('runScript executes a local cron script and parses the outcome', () => {
  const io = { readText: (p) => ({ ok: true, text: p.endsWith('morning.js') ? 'console.log("hi")' : '', reason: '' }) };
  let captured = '';
  const executor = (input) => {
    captured = input;
    return { ok: true, value: '{"kind":"cron","logs":["hi"],"storeUpdates":{"k":"v"}}', error: '' };
  };
  const result = run.runScript(io, 'cron', 'morning.js', 'scripts/morning.js', '/data/files', mapOf([['seed', '1']]), executor);
  assert.equal(result.ok, true);
  assert.equal(result.outcome.kind, 'cron');
  assert.deepEqual(result.outcome.logs, ['hi']);
  assert.equal(result.outcome.storeUpdates.get('k'), 'v');
  const parsed = JSON.parse(captured);
  assert.equal(parsed.type, 'cron');
  assert.equal(parsed.store.seed, '1');
});

test('runScript reports unreadable files and remote script-path', () => {
  const missing = run.runScript({ readText: () => ({ ok: false, text: '', reason: '读取脚本失败：no such file' }) },
    'cron', 'x.js', 'scripts/x.js', '/data/files', new Map());
  assert.equal(missing.ok, false);
  assert.match(missing.outcome.error, /no such file/);
  const remote = run.runScript({ readText: () => ({ ok: true, text: '', reason: '' }) },
    'cron', 'x.js', 'https://example.com/x.js', '/data/files', new Map());
  assert.equal(remote.ok, false);
  assert.match(remote.outcome.error, /远程 script-path/);
});

test('runScript surfaces executor failures without faking success', () => {
  const result = run.runScript({ readText: () => ({ ok: true, text: '1', reason: '' }) },
    'cron', 'x.js', 'scripts/x.js', '/data/files', new Map(),
    () => ({ ok: false, error: 'napi down' }));
  assert.equal(result.ok, false);
  assert.equal(result.outcome.error, 'napi down');
});

test('runScript treats engine error decisions as failures', () => {
  const result = run.runScript({ readText: () => ({ ok: true, text: '1', reason: '' }) },
    'cron', 'x.js', 'scripts/x.js', '/data/files', new Map(),
    () => ({ ok: true, value: '{"kind":"error","error":"script error: boom"}', error: '' }));
  assert.equal(result.ok, false);
  assert.equal(result.outcome.kind, 'error');
  assert.match(result.outcome.error, /boom/);
});

test('buildScriptInput carries the event trigger only when supplied', () => {
  const without = JSON.parse(run.buildScriptInput('event', 'net.js', 'console.log($event.name)', new Map()));
  assert.equal(without.event, undefined);
  const withEvent = JSON.parse(run.buildScriptInput('event', 'net.js', 'console.log($event.name)', new Map(),
    { port: 9090, secret: 'sekret' }, mapOf([['name', 'network-change'], ['detail', 'netLost:7']])));
  assert.deepEqual(withEvent.event, { name: 'network-change', detail: 'netLost:7' });
  assert.equal(withEvent.controllerPort, 9090);
  assert.equal(withEvent.secret, 'sekret');
});

test('runScript forwards the event payload for task scripts', () => {
  let captured = '';
  const executor = (input) => {
    captured = input;
    return { ok: true, value: '{"kind":"event","logs":["fired"]}', error: '' };
  };
  const result = run.runScript({ readText: () => ({ ok: true, text: 'console.log($event.name)', reason: '' }) },
    'event', 'net.js', 'scripts/net.js', '/data/files', new Map(), executor, undefined,
    mapOf([['name', 'vpn-start']]));
  assert.equal(result.ok, true);
  assert.equal(result.outcome.kind, 'event');
  const parsed = JSON.parse(captured);
  assert.equal(parsed.type, 'event');
  assert.deepEqual(parsed.event, { name: 'vpn-start' });
});

test('buildScriptInput carries $argument only when the module declares values', () => {
  const without = JSON.parse(run.buildScriptInput('cron', 'sign-in.js', '$done()', new Map()));
  assert.equal(without.argument, undefined);
  const withArgument = JSON.parse(run.buildScriptInput('cron', 'sign-in.js', '$done()', new Map(),
    undefined, undefined, mapOf([['mode', 'auto'], ['retries', '3']])));
  assert.deepEqual(withArgument.argument, { mode: 'auto', retries: '3' });
});

test('argumentForScriptPath maps declared values and ignores manual declarations', () => {
  const table = { 'modules/m1/scripts/sign-in.js': { mode: 'auto', retries: '3' } };
  const argument = run.argumentForScriptPath(table, 'modules/m1/scripts/sign-in.js');
  assert.equal(argument.get('mode'), 'auto');
  assert.equal(argument.get('retries'), '3');
  assert.equal(run.argumentForScriptPath(table, 'scripts/manual.js'), undefined);
  assert.equal(run.argumentForScriptPath({}, 'modules/m1/scripts/sign-in.js'), undefined);
});

test('runScript passes the module argument into the engine input', () => {
  let captured = '';
  const executor = (input) => {
    captured = input;
    return { ok: true, value: '{"kind":"cron","logs":[]}', error: '' };
  };
  const result = run.runScript({ readText: () => ({ ok: true, text: 'console.log($argument.mode)', reason: '' }) },
    'cron', 'sign-in.js', 'modules/m1/scripts/sign-in.js', '/data/files', new Map(), executor, undefined,
    undefined, mapOf([['mode', 'auto']]));
  assert.equal(result.ok, true);
  assert.deepEqual(JSON.parse(captured).argument, { mode: 'auto' });
});

function memScriptIo(files = new Map()) {
  return {
    files,
    readText: (p) => files.has(p) ? { ok: true, text: files.get(p), reason: '' } : { ok: false, text: '', reason: '读取脚本失败：no such file' },
    writeText: (p, t) => { files.set(p, t); return { ok: true, text: '', reason: '' }; }
  };
}

test('remote script paths are detected and cached under a hash name', () => {
  assert.equal(run.isRemoteScriptPath('https://example.com/a.js'), true);
  assert.equal(run.isRemoteScriptPath('http://example.com/a.js'), true);
  assert.equal(run.isRemoteScriptPath('scripts/a.js'), false);
  const a = run.remoteScriptCachePath('/data/files', 'https://example.com/a.js?token=SECRET');
  const b = run.remoteScriptCachePath('/data/files', 'https://example.com/a.js?token=SECRET');
  assert.equal(a, b);
  assert.equal(a.endsWith('.js'), true);
  assert.equal(a.includes('SECRET'), false);
  assert.ok(a.startsWith('/data/files/mihomo/scripts/remote/remote-'));
  assert.notEqual(a, run.remoteScriptCachePath('/data/files', 'https://example.com/b.js'));
});

test('stageRemoteScript downloads, writes cache and reuses it when offline', async () => {
  const io = memScriptIo();
  let fetches = 0;
  const fetcher = { fetch: async (url) => { fetches++; return { ok: true, text: 'console.log("remote")', error: '' }; } };
  const staged = await run.stageRemoteScript(io, '/data/files', 'https://example.com/a.js', fetcher);
  assert.equal(staged.ok, true);
  assert.equal(staged.fromCache, false);
  assert.equal(io.files.get(staged.path), 'console.log("remote")');
  const offline = { fetch: async () => ({ ok: false, text: '', error: 'network down' }) };
  const cached = await run.stageRemoteScript(io, '/data/files', 'https://example.com/a.js', offline);
  assert.equal(cached.ok, true);
  assert.equal(cached.fromCache, true);
  assert.equal(cached.path, staged.path);
  assert.equal(fetches, 1);
});

test('stageRemoteScript rejects http, empty, oversize and reports missing cache', async () => {
  const io = memScriptIo();
  const ok = { fetch: async () => ({ ok: true, text: 'x', error: '' }) };
  assert.match((await run.stageRemoteScript(io, '/d', 'http://example.com/a.js', ok)).error, /https/);
  assert.match((await run.stageRemoteScript(io, '/d', 'https://example.com/e.js',
    { fetch: async () => ({ ok: true, text: '   ', error: '' }) })).error, /为空/);
  assert.match((await run.stageRemoteScript(io, '/d', 'https://example.com/big.js',
    { fetch: async () => ({ ok: true, text: 'x'.repeat(run.REMOTE_SCRIPT_MAX_BYTES + 1), error: '' }) })).error, /上限/);
  const missing = await run.stageRemoteScript(io, '/d', 'https://example.com/none.js',
    { fetch: async () => ({ ok: false, text: '', error: 'boom' }) });
  assert.equal(missing.ok, false);
  assert.match(missing.error, /boom/);
  assert.equal(io.files.size, 0);
});

test('runScriptFetched downloads a remote script then executes the cached copy', async () => {
  const io = memScriptIo();
  const fetcher = { fetch: async (url) => ({ ok: true, text: `$done({url:${JSON.stringify(url)}})`, error: '' }) };
  let captured = '';
  const executor = (input) => { captured = input; return { ok: true, value: '{"kind":"cron","logs":["remote-ok"]}', error: '' }; };
  const result = await run.runScriptFetched(io, 'cron', 'a.js', 'https://example.com/a.js', '/data/files', new Map(), fetcher, executor);
  assert.equal(result.ok, true);
  assert.equal(result.outcome.logs[0], 'remote-ok');
  assert.ok(JSON.parse(captured).script.includes('$done'));
  const failed = await run.runScriptFetched(memScriptIo(), 'cron', 'a.js', 'https://example.com/a.js', '/data/files', new Map(),
    { fetch: async () => ({ ok: false, text: '', error: 'offline' }) }, executor);
  assert.equal(failed.ok, false);
  assert.match(failed.outcome.error, /offline/);
});

test('prefetchRemoteScripts downloads each remote path once and records failures', async () => {
  const io = memScriptIo();
  const seen = [];
  const fetcher = { fetch: async (url) => { seen.push(url); return url.includes('bad') ? { ok: false, text: '', error: 'nope' } : { ok: true, text: 'ok', error: '' }; } };
  const failures = await run.prefetchRemoteScripts(io, '/data/files',
    ['https://x.test/good.js', 'https://x.test/good.js', 'scripts/local.js', 'https://x.test/bad.js'], fetcher);
  assert.deepEqual(seen, ['https://x.test/good.js', 'https://x.test/bad.js']);
  assert.equal(failures.size, 1);
  assert.equal(failures.has('https://x.test/bad.js'), true);
});
