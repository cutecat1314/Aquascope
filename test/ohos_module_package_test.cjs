const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const mod = f.load('ModulePackage', path.join(ROOT, 'mihomo/app/ets/data'));
const store = f.load('ModuleStore', path.join(ROOT, 'mihomo/app/ets/data'));

const SAMPLE = [
  '#!name=AdBlock',
  '#!desc=block ads',
  '#!author=tester',
  '#!version=1.2.3',
  '[Script]',
  'http-request ^https?://ad\\.example\\.com script-path=https://cdn.example/ad.js, requires-body=1, max-size=1024',
  'cron "0 8 * * *" script-path=https://cdn.example/daily.js',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  '',
  '# comment',
  '[URL Rewrite]',
  '^https?://a\\.example/ https://b.example/ 302',
  '[MITM]',
  'hostname = %APPEND% ad.example, cdn.example',
  '[Host]',
  'pinned.example = 203.0.113.9',
  'multi.example = 198.51.100.1, 198.51.100.2',
  '[General]',
  'foo=bar',
].join('\n');

test('parses metadata, sections and counts', () => {
  const parsed = mod.parseModuleText(SAMPLE);
  assert.equal(parsed.ok, true, parsed.error);
  assert.equal(parsed.meta.name, 'AdBlock');
  assert.equal(parsed.meta.version, '1.2.3');
  assert.equal(parsed.scripts.length, 2);
  assert.equal(parsed.scripts[0].kind, 'http-request');
  assert.equal(parsed.scripts[0].requiresBody, true);
  assert.equal(parsed.scripts[1].cron, '0 8 * * *');
  assert.deepEqual(parsed.rules, ['DOMAIN-SUFFIX,ads.example,REJECT']);
  assert.deepEqual(parsed.rewrites, ['^https?://a\\.example/ https://b.example/ 302']);
  assert.deepEqual(parsed.mitmHosts, ['ad.example', 'cdn.example']);
  assert.deepEqual(parsed.hosts, [
    'pinned.example: 203.0.113.9',
    'multi.example: 198.51.100.1, 198.51.100.2'
  ]);
  assert.equal(parsed.counts.scripts, 2);
  assert.equal(parsed.counts.rules, 1);
  assert.equal(parsed.counts.hosts, 2);
  assert.equal(parsed.counts.rewrites, 1);
  assert.equal(parsed.counts.mitmHosts, 2);
  assert.equal(parsed.counts.otherLines, 1);
});

test('rejects a module without #!name', () => {
  const parsed = mod.parseModuleText('[Rule]\nDOMAIN,x,REJECT\n');
  assert.equal(parsed.ok, false);
  assert.match(parsed.error, /#!name/);
});

test('rejects an invalid script line with its line number', () => {
  const parsed = mod.parseModuleText('#!name=X\n[Script]\nfetch the thing\n');
  assert.equal(parsed.ok, false);
  assert.match(parsed.error, /第 3 行/);
});

test('module task scripts parse but carry an explicit warning', () => {
  const text = [
    '#!name=T',
    '[Script]',
    'event vpn-start script-path=scripts/tunnel.js',
    'generic script-path=scripts/manual.js',
    'http-request https://a script-path=a.js',
  ].join('\n');
  const parsed = mod.parseModuleText(text);
  assert.equal(parsed.ok, true, parsed.error);
  assert.equal(parsed.scripts.length, 3);
  assert.equal(parsed.warnings.length, 2);
  assert.match(parsed.warnings[0], /第 3 行.*event/);
  assert.match(parsed.warnings[1], /第 4 行.*generic/);
  assert.match(parsed.warnings[0], /脚本页.*调度/);
  // network-change is a known event now: it imports like other task scripts
  // (with the same "scheduled by the scripts page" warning).
  const netChange = mod.parseModuleText('#!name=T\n[Script]\nevent network-change script-path=scripts/net.js\n');
  assert.equal(netChange.ok, true, netChange.error);
  assert.equal(netChange.warnings.length, 1);
  assert.match(netChange.warnings[0], /第 3 行.*event/);
  // An unsupported event name fails the import and says why.
  const unknown = mod.parseModuleText('#!name=T\n[Script]\nevent wifi script-path=scripts/net.js\n');
  assert.equal(unknown.ok, false);
  assert.match(unknown.error, /第 3 行.*不受支持/);
  assert.deepEqual(mod.parseModuleText('#!name=X\n[Script]\nhttp-request https://a script-path=a.js\n').warnings, []);
  assert.deepEqual(mod.parseModuleText('[Rule]\nDOMAIN,x,REJECT\n').warnings, []);
});

test('rejects lines outside any section and empty/oversized bodies', () => {
  assert.match(mod.parseModuleText('#!name=X\nloose line\n').error, /不在任何 \[section\]/);
  assert.match(mod.parseModuleText('   \n').error, /为空/);
  assert.match(mod.parseModuleText('#!name=X\n' + 'a'.repeat(mod.MODULE_MAX_CHARS)).error, /512 KiB/);
});

test('MITM hostname parsing handles append/insert markers', () => {
  assert.deepEqual(mod.parseMitmHosts('hostname = %APPEND% a.com, b.com'), ['a.com', 'b.com']);
  assert.deepEqual(mod.parseMitmHosts('hostname = %INSERT% "c.com"'), ['c.com']);
  assert.deepEqual(mod.parseMitmHosts('hostname = a.com, a.com'), ['a.com']);
  assert.deepEqual(mod.parseMitmHosts('no equals sign'), []);
});

test('source validation only accepts public https URLs', () => {
  assert.equal(mod.validateModuleSource('https://example.com/m.sgmodule'), '');
  assert.match(mod.validateModuleSource('http://example.com/m.sgmodule'), /https/);
  assert.match(mod.validateModuleSource('https://localhost/m'), /回环/);
  assert.match(mod.validateModuleSource('https://127.0.0.1/m'), /私网/);
  assert.match(mod.validateModuleSource('https://192.168.1.2/m'), /私网/);
  assert.match(mod.validateModuleSource('https://[::1]/m'), /回环/);
  assert.match(mod.validateModuleSource('https://user:pw@example.com/m'), /凭据/);
  assert.match(mod.validateModuleSource(''), /为空/);
});

test('moduleId is stable for identical input and changes with the body', () => {
  const meta = { name: 'AdBlock', desc: '', author: '', version: '1.2.3' };
  assert.equal(mod.moduleId(meta, SAMPLE), mod.moduleId(meta, SAMPLE));
  assert.notEqual(mod.moduleId(meta, SAMPLE), mod.moduleId(meta, SAMPLE + '\n'));
  assert.match(mod.moduleId(meta, SAMPLE), /^[0-9a-f]{8}$/);
});

function memoryIo() {
  const files = new Map();
  return {
    files,
    readText(p) { return files.has(p) ? files.get(p) : null; },
    writeText(p, text) { files.set(p, text); },
    remove(p) { files.delete(p); },
  };
}

test('save/load keeps metadata, counts, enabled flag and raw body', () => {
  const io = memoryIo();
  const dir = '/h/mihomo/modules';
  const saved = store.saveModule(io, dir, SAMPLE, 'https://example.com/m.sgmodule', true, 1700000000);
  assert.equal(saved.ok, true, saved.error);
  assert.equal(saved.module.enabled, true);
  const loaded = store.loadModules(io, dir);
  assert.equal(loaded.length, 1);
  assert.equal(loaded[0].meta.name, 'AdBlock');
  assert.equal(loaded[0].counts.mitmHosts, 2);
  assert.equal(loaded[0].counts.hosts, 2);
  assert.equal(loaded[0].raw, SAMPLE);
  assert.deepEqual(io.readText(dir + '/index.txt'), saved.module.id + '\n');
});

test('toggle and update keep a single row; remove drops it', () => {
  const io = memoryIo();
  const dir = '/h/mihomo/modules';
  const saved = store.saveModule(io, dir, SAMPLE, 'https://example.com/m.sgmodule', false, 1);
  const id = saved.module.id;
  assert.equal(store.setModuleEnabled(io, dir, id, true), true);
  assert.equal(store.loadModule(io, dir, id).enabled, true);
  const updated = store.saveModule(io, dir, SAMPLE, 'https://example.com/m.sgmodule', true, 2);
  assert.equal(updated.module.id, id);
  assert.equal(store.loadModules(io, dir).length, 1);
  const rows = store.buildModuleRows(store.loadModules(io, dir));
  assert.equal(rows[0].detail, '脚本 2 / 规则 1 / Host 2 / 改写 1 / MITM 2');
  store.removeModule(io, dir, id);
  assert.equal(store.loadModules(io, dir).length, 0);
  assert.equal(io.readText(dir + '/index.txt'), '');
});

test('invalid body is not persisted', () => {
  const io = memoryIo();
  const result = store.saveModule(io, '/h/mihomo/modules', 'no metadata', 'https://x/y', true, 0);
  assert.equal(result.ok, false);
  assert.equal(io.files.size, 0);
});
