const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const web = f.load('ScriptWeb', path.join(ROOT, 'mihomo/app/ets/script'));
const run = f.load('ScriptRun', path.join(ROOT, 'mihomo/app/ets/script'));

test('webRunScript injects the script as a JSON string literal', () => {
  const code = 'const a = "x\\ny";\nconsole.log(a);';
  const out = web.webRunScript(code, '{"k":"v"}', '{"name":"vpn-start"}');
  assert.ok(out.startsWith('window.__mihomoRun('));
  assert.ok(out.includes(JSON.stringify(code)));
  assert.ok(out.includes('"{\\"k\\":\\"v\\"}"'));
  assert.ok(out.includes('"{\\"name\\":\\"vpn-start\\"}"'));
  assert.ok(!out.includes('\nconsole.log'));
});

test('webResolveScript escapes token and payload', () => {
  const out = web.webResolveScript('3', '{"response":{"status":200},"body":"ok"}');
  assert.equal(out, `window.__mihomoResolve("3","{\\"response\\":{\\"status\\":200},\\"body\\":\\"ok\\"}");`);
});

test('webHttpPayload keeps status, headers, body and error', () => {
  const ok = web.webHttpPayload({ ok: true, error: '', status: 204, headers: '{"x":"1"}', body: '' });
  assert.deepEqual(JSON.parse(ok), { error: '', response: { status: 204, headers: { x: '1' } }, body: '' });
  const bad = web.webHttpPayload({ ok: false, error: 'boom', status: 0, headers: '{}', body: '' });
  assert.equal(JSON.parse(bad).error, 'boom');
});

test('webOutcomeJson reuses the goja outcome shape', () => {
  const done = run.parseScriptOutcome(web.webOutcomeJson(['a', 'b'], new Map([['k', 'v']]), ''));
  assert.equal(done.kind, 'done');
  assert.equal(done.error, '');
  assert.deepEqual(done.logs, ['a', 'b']);
  assert.equal(done.storeUpdates.get('k'), 'v');

  const failed = run.parseScriptOutcome(web.webOutcomeJson([], new Map(), '脚本抛错'));
  assert.equal(failed.kind, 'error');
  assert.equal(failed.error, '脚本抛错');
});

test('WebBridge forwards calls and hands out increasing tokens', () => {
  const calls = [];
  const bridge = new web.WebBridge();
  bridge.ports = {
    seed: json => calls.push(['seed', json]),
    storeRead: key => `{"ok":true,"value":"${key}-value"}`,
    storeWrite: (key, value) => calls.push(['write', key, value]),
    http: (method, payload, token) => calls.push(['http', method, payload, token]),
    notify: (title, subtitle, body) => calls.push(['notify', title, subtitle, body]),
    log: line => calls.push(['log', line]),
    done: payload => calls.push(['done', payload]),
    error: message => calls.push(['error', message])
  };
  assert.equal(bridge.read('a'), '{"ok":true,"value":"a-value"}');
  assert.equal(bridge.write('k', 'v'), '');
  assert.equal(bridge.http('GET', '{}'), '1');
  assert.equal(bridge.http('POST', '{"x":1}'), '2');
  assert.equal(bridge.notify('t', 's', 'b'), '');
  assert.equal(bridge.log('line'), '');
  assert.equal(bridge.done('{}'), '');
  assert.equal(bridge.error('bad'), '');
  assert.equal(bridge.seed('{"s":1}'), '');
  assert.deepEqual(calls.map(c => c[0]),
    ['write', 'http', 'http', 'notify', 'log', 'done', 'error', 'seed']);
  assert.deepEqual(calls[1], ['http', 'GET', '{}', '1']);
  assert.deepEqual(calls[2], ['http', 'POST', '{"x":1}', '2']);
});

test('WebBridge without ports stays inert instead of throwing', () => {
  const bridge = new web.WebBridge();
  assert.equal(bridge.read('k'), '{"ok":false}');
  assert.equal(bridge.write('k', 'v'), '');
  assert.equal(bridge.http('GET', '{}'), '1');
  assert.equal(bridge.done('{}'), '');
  assert.equal(bridge.error('x'), '');
});

test('rawfile runtime exposes the same global API and bridge methods', () => {
  const html = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/resources/rawfile/web_runtime.html'), 'utf8');
  for (const name of ['window.__mihomoRun', 'window.__mihomoResolve', 'window.$persistentStore',
    'window.$httpClient', 'window.$notification', 'window.$done', 'window.__mihomoWebBridge']) {
    assert.ok(html.includes(name), `missing ${name}`);
  }
  for (const method of web.WEB_BRIDGE_METHODS) {
    assert.ok(html.includes(`bridge().${method}(`), `missing bridge method ${method}`);
    assert.ok(web.WEB_BRIDGE_METHODS.includes(method));
  }
  for (const forbidden of ['new Function', 'eval(', 'import(']) {
    assert.ok(!html.includes(forbidden), `rawfile must not use ${forbidden}`);
  }
  assert.ok(html.includes("document.createElement('script')"), 'missing script element execution');
  assert.equal(web.WEB_BRIDGE_NAME, '__mihomoWebBridge');
  assert.equal(web.WEB_RUNTIME_PAGE, 'web_runtime.html');
});
