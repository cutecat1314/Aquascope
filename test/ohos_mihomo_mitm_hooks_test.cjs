const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const hooks = f.load('MitmHooks', path.join(ROOT, 'mihomo/app/ets/data'));

const DECLARATIONS = [
  'http-request https://api.example.com/* script-path=scripts/req.js requires-body=1 max-size=1048576',
  'http-response https://api.example.com/* script-path=scripts/resp.js requires-body=1',
  'cron "30 8 * * *" script-path=scripts/cron.js'
].join('\n');

function fakeIo(files) {
  return {
    readText(p) {
      if (Object.prototype.hasOwnProperty.call(files, p)) {
        return { ok: true, text: files[p], reason: '' };
      }
      return { ok: false, text: '', reason: 'missing' };
    }
  };
}

test('buildHookManifest keeps request/response rules and skips cron', () => {
  const dir = 'C:/app/files';
  const snapshot = hooks.buildHookManifest(DECLARATIONS, dir, fakeIo({
    [`${dir}/mihomo/scripts/req.js`]: '$request.headers["X"]="1"; $done($request);',
    [`${dir}/mihomo/scripts/resp.js`]: '$done({body:"ok"});'
  }), ['^https://old\\.example/(.*)$ https://new.example/$1 302']);
  assert.equal(snapshot.ok, true, snapshot.error);
  assert.equal(snapshot.scripts, 2);
  const manifest = JSON.parse(snapshot.json);
  assert.equal(manifest.scripts.length, 2);
  assert.equal(manifest.scripts[0].phase, 'request');
  assert.equal(manifest.scripts[0].name, 'scripts/req.js');
  assert.match(manifest.scripts[0].code, /X/);
  assert.equal(manifest.scripts[1].phase, 'response');
  assert.equal(manifest.scripts[0].requiresBody, true);
  assert.equal(manifest.rewrites.length, 1);
  assert.match(manifest.rewrites[0], /old/);
});

test('buildHookManifest reports unreadable scripts instead of dropping them', () => {
  const dir = 'C:/app/files';
  const snapshot = hooks.buildHookManifest(DECLARATIONS, dir, fakeIo({
    [`${dir}/mihomo/scripts/req.js`]: '$done($request);'
  }), []);
  assert.equal(snapshot.ok, false);
  assert.match(snapshot.error, /resp\.js/);
  assert.equal(snapshot.scripts, 1);
});

test('buildHookManifest rejects malformed declarations', () => {
  const snapshot = hooks.buildHookManifest('not-a-rule', 'C:/app/files', fakeIo({}), []);
  assert.equal(snapshot.ok, false);
  assert.ok(snapshot.error.length > 0);
  assert.equal(snapshot.scripts, 0);
});

test('buildHookManifest accepts an empty declaration set', () => {
  const snapshot = hooks.buildHookManifest('', 'C:/app/files', fakeIo({}), []);
  assert.equal(snapshot.ok, true);
  assert.equal(snapshot.scripts, 0);
  assert.deepEqual(JSON.parse(snapshot.json), { scripts: [], rewrites: [], blocks: [], maps: [] });
});

test('buildHookManifest merges module-derived script declarations', () => {
  const dir = 'C:/app/files';
  const moduleDeclaration =
    'http-request https://ads.example/* script-path=modules/abc123/scripts/script-0.js requires-body=1 max-size=262144';
  const merged = hooks.mergeHookDeclarations(
    'http-response https://api.example.com/* script-path=scripts/resp.js',
    moduleDeclaration
  );
  assert.equal(merged.split('\n').length, 2);
  const snapshot = hooks.buildHookManifest(merged, dir, fakeIo({
    [`${dir}/mihomo/scripts/resp.js`]: '$done({body:"ok"});',
    [`${dir}/mihomo/modules/abc123/scripts/script-0.js`]: '$done({body:"ad-free"});'
  }), []);
  assert.equal(snapshot.ok, true, snapshot.error);
  assert.equal(snapshot.scripts, 2);
  const manifest = JSON.parse(snapshot.json);
  const names = manifest.scripts.map((entry) => entry.name);
  assert.ok(names.includes('modules/abc123/scripts/script-0.js'));
  assert.equal(manifest.scripts[1].requiresBody, true);
  assert.equal(manifest.scripts[1].phase, 'request');
});

test('collectModuleAdditions emits task declarations with local script paths', () => {
  const raw = [
    '#!name=Tasks',
    '[Script]',
    'cron "0 8 * * *" script-path=tasks/morning.js',
    'event vpn-start script-path=tasks/onvpn.js',
    'generic script-path=tasks/manual.js',
    'http-request https://api.example.com/* script-path=hooks/req.js requires-body=1 max-size=1024',
    '[MITM]',
    'hostname = ad.example'
  ].join('\n');
  const modules = [
    { id: 'm1', enabled: true, raw },
    { id: 'm2', enabled: false, raw }
  ];
  const files = new Set([
    'modules/m1/scripts/script-0.js',
    'modules/m1/scripts/script-1.js',
    'modules/m1/scripts/script-3.js'
  ]);
  const additions = hooks.collectModuleAdditions(modules, (rel) => files.has(rel));
  const lines = additions.declarations.split('\n');
  assert.ok(lines.includes('cron "0 8 * * *" script-path=modules/m1/scripts/script-0.js'));
  assert.ok(lines.includes('event vpn-start script-path=modules/m1/scripts/script-1.js'));
  assert.ok(lines.includes('http-request https://api.example.com/* script-path=modules/m1/scripts/script-3.js requires-body=1 max-size=1024'));
  // script-2 was not downloaded, and the disabled module contributes nothing.
  assert.ok(!lines.some((line) => line.includes('script-2.js')));
  assert.ok(!lines.some((line) => line.includes('modules/m2/')));
  assert.deepEqual(additions.hosts, ['ad.example']);
});

test('buildHookManifest still ignores task declarations from modules', () => {
  const declarations = [
    'cron "0 8 * * *" script-path=modules/m1/scripts/script-0.js',
    'event vpn-start script-path=modules/m1/scripts/script-1.js',
    'generic script-path=modules/m1/scripts/script-2.js',
    'http-request https://api.example.com/* script-path=modules/m1/scripts/script-3.js'
  ].join('\n');
  const snapshot = hooks.buildHookManifest(declarations, 'C:/app/files', fakeIo({
    'C:/app/files/mihomo/modules/m1/scripts/script-3.js': '$done({body:"ok"});'
  }), []);
  assert.equal(snapshot.ok, true, snapshot.error);
  assert.equal(snapshot.scripts, 1);
  assert.equal(JSON.parse(snapshot.json).scripts[0].name, 'modules/m1/scripts/script-3.js');
});

test('moduleScriptDeclaration keeps hook flags and drops them for task kinds', () => {
  assert.equal(
    hooks.moduleScriptDeclaration({
      kind: 'http-response', urlPattern: 'https://a/*', scriptPath: 'x.js', cron: '', eventName: '',
      requiresBody: true, maxSize: 2048
    }, 'modules/m/scripts/script-0.js'),
    'http-response https://a/* script-path=modules/m/scripts/script-0.js requires-body=1 max-size=2048'
  );
  assert.equal(
    hooks.moduleScriptDeclaration({
      kind: 'cron', urlPattern: '', scriptPath: 'x.js', cron: '0 8 * * *', eventName: '',
      requiresBody: true, maxSize: 2048
    }, 'modules/m/scripts/script-1.js'),
    'cron "0 8 * * *" script-path=modules/m/scripts/script-1.js'
  );
});

test('buildHookManifest reads remote hook scripts from the URL cache', () => {
  const dir = 'C:/app/files';
  const url = 'https://cdn.example.com/hook.js';
  const run = f.load('ScriptRun', path.join(ROOT, 'mihomo/app/ets/script'));
  const cachePath = run.remoteScriptCachePath(dir, url);
  const missing = hooks.buildHookManifest(`http-request https://api.example.com/* script-path=${url} requires-body=1`, dir, fakeIo({}), []);
  assert.equal(missing.ok, false);
  assert.match(missing.error, /远程脚本未下载成功/);
  const snapshot = hooks.buildHookManifest(`http-request https://api.example.com/* script-path=${url} requires-body=1`, dir, fakeIo({
    [cachePath]: '$done({body:"remote-hook"});'
  }), []);
  assert.equal(snapshot.ok, true, snapshot.error);
  assert.equal(snapshot.scripts, 1);
  const manifest = JSON.parse(snapshot.json);
  assert.equal(manifest.scripts[0].name, url);
  assert.equal(manifest.scripts[0].phase, 'request');
  assert.match(manifest.scripts[0].code, /remote-hook/);
});
