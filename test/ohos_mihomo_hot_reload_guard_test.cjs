// Guards that keep a whole-config hot reload from breaking the running kernel:
//   - ConfigReload refuses unrendered placeholders and a missing tun block, and
//     renders only the kernel-facing candidate;
//   - RuntimeRecord carries the live tun fd from the VPN extension to the UI;
//   - HotReload turns the secret plus that record into a renderer, or a reason;
//   - MitmRoutes reconciles the injected MITM routes with the current preferences.
// Run with: node --test test/ohos_mihomo_hot_reload_guard_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const reloadMod = f.load('ConfigReload', path.join(ROOT, 'mihomo/app/ets/config'));
const hotMod = f.load('HotReload', path.join(ROOT, 'mihomo/app/ets/config'));
const recordMod = f.load('RuntimeRecord', path.join(ROOT, 'mihomo/app/ets/data'));
const mitmMod = f.load('MitmRoutes', path.join(ROOT, 'mihomo/app/ets/data'));

const TEMPLATE = [
  'mixed-port: 7890',
  'external-controller: 127.0.0.1:9090',
  'secret: "__SECRET__"',
  'tun:',
  '  enable: true',
  '  stack: gvisor',
  '  mtu: 1400',
  '  file-descriptor: __TUN_FD__',
  'proxies: []',
  'proxy-groups:',
  '  - name: PROXY',
  '    type: select',
  '    proxies:',
  '      - DIRECT',
  'rules:',
  '  - MATCH,DIRECT',
  '',
].join('\n');

function memoryIo(initial = {}) {
  const files = new Map(Object.entries(initial));
  return {
    files,
    writeText(p, text) { files.set(p, text); },
    readText(p) {
      if (!files.has(p)) throw new Error(`ENOENT ${p}`);
      return files.get(p);
    },
    removeFile(p) { files.delete(p); },
    exists(p) { return files.has(p); },
  };
}

const okReload = async () => ({ ok: true, status: 204, error: '' });

test('packaged alternate core cannot disable the extension TUN during hot reload', async () => {
  for (const hasRecord of [true, false]) {
    const g = fixture();
    g.stubs['libentry.so'].default.isCoreAvailable = () => true;
    g.stubs['../core/MihomoController'] = { loadControllerSecret: async () => 'test-secret' };
    g.stubs['@ohos.file.fs'].default = {
      accessSync: () => hasRecord,
      readTextSync: () => JSON.stringify({ tunFd: 42, writtenAt: 1 }),
    };
    const hot = g.load('HotReload', path.join(ROOT, 'mihomo/app/ets/config'));
    const result = await hot.loadHotReload({ filesDir: '/module/files' });
    assert.equal(result.ok, hasRecord);
    if (hasRecord) {
      const rendered = result.options.render(TEMPLATE);
      assert.match(rendered, /tun:\n  enable: true/);
      assert.match(rendered, /file-descriptor: 42/);
      assert.doesNotMatch(rendered, /__TUN_FD__|__SECRET__/);
    }
  }
});

test('placeholder and tun-section predicates', () => {
  assert.equal(reloadMod.hasUnrenderedPlaceholders(TEMPLATE), true);
  assert.equal(reloadMod.hasUnrenderedPlaceholders('secret: abc\n'), false);
  assert.equal(reloadMod.hasTunSection(TEMPLATE), true);
  assert.equal(reloadMod.hasTunSection('  tun:\n'), false, 'only a top-level key counts');
  assert.equal(reloadMod.hasTunSection('mixed-port: 7890\n'), false);
});

test('an unrendered candidate is refused before anything is written', async () => {
  const io = memoryIo({ '/h/config.min.yaml': TEMPLATE });
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', TEMPLATE,
    async () => { throw new Error('must not be called'); });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.status, 0);
  assert.equal(outcome.promoted, false);
  assert.equal(outcome.error, reloadMod.UNRENDERED_PLACEHOLDER_ERROR);
  assert.deepEqual([...io.files.keys()], ['/h/config.min.yaml']);
});

test('a candidate without the tun block is refused when the running config has one', async () => {
  const io = memoryIo({ '/h/config.min.yaml': TEMPLATE });
  const rendered = hotMod.renderCandidate(TEMPLATE, 's3cret', 42);
  const candidate = rendered.split('\n').filter(line =>
    !/^(tun:| {2}(enable|stack|mtu|file-descriptor):)/.test(line)).join('\n');
  assert.equal(reloadMod.hasUnrenderedPlaceholders(candidate), false);
  assert.equal(reloadMod.hasTunSection(candidate), false);
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', candidate,
    async () => { throw new Error('must not be called'); });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.error, reloadMod.MISSING_TUN_SECTION_ERROR);
  assert.deepEqual([...io.files.keys()], ['/h/config.min.yaml']);
});

test('the rendered candidate reaches the kernel while the persisted file keeps the placeholders', async () => {
  const io = memoryIo({ '/h/config.min.yaml': TEMPLATE });
  const reloaded = [];
  const next = TEMPLATE.replace('mixed-port: 7890', 'mixed-port: 7891');
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', next,
    async p => { reloaded.push(p); return { ok: true, status: 204, error: '' }; },
    { render: text => hotMod.renderCandidate(text, 's3cret', 42) });

  assert.deepEqual(outcome, { ok: true, status: 204, error: '', promoted: true });
  assert.deepEqual(reloaded, ['/h/config.candidate.yaml']);
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
  // The kernel never saw a placeholder...
  assert.equal(io.files.get('/h/config.previous.yaml'), TEMPLATE);
  // ...and the file a restart loads still renders a fresh secret and fd.
  assert.equal(io.files.get('/h/config.min.yaml'), next);
  assert.match(io.files.get('/h/config.min.yaml'), /__TUN_FD__/);
});

test('a renderer that leaves a placeholder behind is refused', async () => {
  const io = memoryIo({ '/h/config.min.yaml': TEMPLATE });
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', TEMPLATE,
    async () => { throw new Error('must not be called'); },
    { render: text => text.replaceAll('__SECRET__', 's3cret') });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.error, reloadMod.UNRENDERED_PLACEHOLDER_ERROR);
  assert.deepEqual([...io.files.keys()], ['/h/config.min.yaml']);
});

test('rollback renders a candidate first and only then restores the template', async () => {
  const io = memoryIo({
    '/h/config.min.yaml': 'broken: [\n',
    '/h/config.previous.yaml': TEMPLATE,
  });
  const seen = [];
  const outcome = await reloadMod.rollbackConfig(io, '/h', 'config.min.yaml',
    async p => { seen.push(io.files.get(p)); return { ok: true, status: 204, error: '' }; },
    { render: text => hotMod.renderCandidate(text, 's3cret', 7) });

  assert.deepEqual(outcome, { ok: true, status: 204, error: '', promoted: true });
  assert.equal(seen.length, 1);
  assert.doesNotMatch(seen[0], /__SECRET__|__TUN_FD__/);
  assert.match(seen[0], /file-descriptor: 7/);
  assert.equal(io.files.get('/h/config.min.yaml'), TEMPLATE);
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('a failed rendered rollback leaves both files untouched', async () => {
  const io = memoryIo({
    '/h/config.min.yaml': 'current: true\n',
    '/h/config.previous.yaml': TEMPLATE,
  });
  const outcome = await reloadMod.rollbackConfig(io, '/h', 'config.min.yaml',
    async () => ({ ok: false, status: 400, error: 'parse error' }),
    { render: text => hotMod.renderCandidate(text, 's3cret', 7) });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.status, 400);
  assert.equal(io.files.get('/h/config.min.yaml'), 'current: true\n');
  assert.equal(io.files.get('/h/config.previous.yaml'), TEMPLATE);
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('rollback without a renderer refuses a backup that still holds placeholders', async () => {
  const io = memoryIo({
    '/h/config.min.yaml': 'current: true\n',
    '/h/config.previous.yaml': TEMPLATE,
  });
  const outcome = await reloadMod.rollbackConfig(io, '/h', 'config.min.yaml',
    async () => { throw new Error('must not be called'); });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.error, reloadMod.UNRENDERED_PLACEHOLDER_ERROR);
  assert.equal(io.files.get('/h/config.min.yaml'), 'current: true\n');
});

test('runtime record round-trips and rejects anything that is not a positive fd', () => {
  const encoded = recordMod.encodeRuntimeRecord({ tunFd: 42, writtenAt: 1700000000000 });
  assert.deepEqual(recordMod.decodeRuntimeRecord(encoded), { tunFd: 42, writtenAt: 1700000000000 });

  assert.equal(recordMod.decodeRuntimeRecord('not json'), null);
  assert.equal(recordMod.decodeRuntimeRecord('null'), null);
  assert.equal(recordMod.decodeRuntimeRecord('{"tunFd":"42"}'), null);
  assert.equal(recordMod.decodeRuntimeRecord('{"tunFd":0}'), null);
  assert.equal(recordMod.decodeRuntimeRecord('{"tunFd":-1}'), null);
  assert.equal(recordMod.decodeRuntimeRecord('{"tunFd":4.5}'), null);
  assert.equal(recordMod.decodeRuntimeRecord('{}'), null);
  // A missing timestamp is tolerated; the fd is what the renderer needs.
  assert.deepEqual(recordMod.decodeRuntimeRecord('{"tunFd":9}'), { tunFd: 9, writtenAt: 0 });
});

test('runtime record write, read and clear go through the injected io', () => {
  const io = memoryIo();
  assert.equal(recordMod.runtimeRecordPath('/h'), '/h/runtime.json');
  assert.equal(recordMod.runtimeRecordPath('/h/'), '/h/runtime.json');
  assert.equal(recordMod.readRuntimeRecord(io, '/h'), null);

  assert.equal(recordMod.writeRuntimeRecord(io, '/h', { tunFd: 11, writtenAt: 5 }), true);
  assert.deepEqual(recordMod.readRuntimeRecord(io, '/h'), { tunFd: 11, writtenAt: 5 });

  recordMod.clearRuntimeRecord(io, '/h');
  assert.equal(recordMod.readRuntimeRecord(io, '/h'), null);
  // Clearing twice, or clearing a file that was never written, is not an error.
  recordMod.clearRuntimeRecord(io, '/h');

  const failing = memoryIo();
  failing.writeText = () => { throw new Error('EIO'); };
  assert.equal(recordMod.writeRuntimeRecord(failing, '/h', { tunFd: 1, writtenAt: 0 }), false);

  const unreadable = memoryIo({ '/h/runtime.json': 'garbage' });
  assert.equal(recordMod.readRuntimeRecord(unreadable, '/h'), null);
});

test('renderCandidate substitutes both placeholders', () => {
  const rendered = hotMod.renderCandidate(TEMPLATE, 's3cret', 42);
  assert.doesNotMatch(rendered, /__SECRET__|__TUN_FD__/);
  assert.match(rendered, /secret: "s3cret"/);
  assert.match(rendered, /file-descriptor: 42/);
});

test('hot reload needs both the secret and the runtime record', () => {
  const record = { tunFd: 42, writtenAt: 1 };

  const noSecret = hotMod.hotReloadOptions('', record);
  assert.equal(noSecret.ok, false);
  assert.match(noSecret.reason, /secret/);
  assert.deepEqual(noSecret.options, {});

  const noRecord = hotMod.hotReloadOptions('s3cret', null);
  assert.equal(noRecord.ok, false);
  assert.match(noRecord.reason, /tun fd/);
  assert.deepEqual(noRecord.options, {});

  const ready = hotMod.hotReloadOptions('s3cret', record);
  assert.equal(ready.ok, true);
  assert.equal(ready.reason, '');
  assert.equal(typeof ready.options.render, 'function');
  assert.match(ready.options.render('fd: __TUN_FD__'), /fd: 42/);
});

test('stripping removes the injected proxy and rules and restores proxies: []', () => {
  const injected = mitmMod.injectMitmRoutes(TEMPLATE, ['*.example.com', 'api.test'], 8899);
  assert.equal(injected.applied, true);
  assert.match(injected.text, /name: MITM/);

  const stripped = mitmMod.stripMitmRoutes(injected.text);
  assert.equal(stripped.removed, 3, 'one proxy entry plus two rules');
  assert.equal(stripped.text, TEMPLATE);
  // The proxy-group keeps its own list.
  assert.match(stripped.text, /    proxies:\n      - DIRECT/);
});

test('stripping an untouched document changes nothing', () => {
  const stripped = mitmMod.stripMitmRoutes(TEMPLATE);
  assert.equal(stripped.removed, 0);
  assert.equal(stripped.text, TEMPLATE);
  // A block-style proxy named MITM is not ours and stays.
  const foreign = TEMPLATE.replace('proxies: []', 'proxies:\n  - name: MITM\n    type: socks5');
  assert.equal(mitmMod.stripMitmRoutes(foreign).removed, 0);
});

test('applyMitmRoutes reconciles port and disable changes without a host list', () => {
  const first = mitmMod.applyMitmRoutes(TEMPLATE, true, ['a.example.com'], 8899);
  assert.equal(first.applied, true);
  assert.match(first.text, /port: 8899/);
  assert.match(first.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.match(first.text, /AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT/);
  assert.doesNotMatch(first.text, /DOMAIN-SUFFIX/);

  // A different port must not leave the old lines behind or duplicate rules.
  const second = mitmMod.applyMitmRoutes(first.text, true, ['b.example.com', '*.wild.test'], 9010);
  assert.equal(second.applied, true);
  assert.doesNotMatch(second.text, /port: 8899/);
  assert.match(second.text, /port: 9010/);
  assert.equal(second.text.split('name: MITM').length - 1, 1, 'exactly one proxy entry');
  assert.equal(second.text.split('NETWORK,TCP').length - 1, 1, 'exactly one capture-all rule');

  // Disabling capture strips everything and injects nothing.
  const off = mitmMod.applyMitmRoutes(second.text, false, ['b.example.com'], 9010);
  assert.equal(off.applied, false);
  assert.match(off.reason, /disabled/);
  assert.equal(off.text, TEMPLATE);

  // Enabled with an empty legacy host list is still capture-all.
  const empty = mitmMod.applyMitmRoutes(second.text, true, [], 9010);
  assert.equal(empty.applied, true);
  assert.equal(empty.text, second.text);
});

test('a configuration that defines its own MITM proxy is left intact', () => {
  const foreign = TEMPLATE
    .replace('proxies: []', 'proxies:\n  - name: MITM\n    type: socks5\n    server: 127.0.0.1\n    port: 1080')
    .replace('  - MATCH,DIRECT', '  - DOMAIN-SUFFIX,old.example,MITM\n  - MATCH,DIRECT');

  // Nothing in it is ours, so nothing is removed...
  assert.equal(mitmMod.stripMitmRoutes(foreign).removed, 0);
  // ...and injection is refused instead of corrupting the document.
  const result = mitmMod.applyMitmRoutes(foreign, true, ['new.example'], 8899);
  assert.equal(result.applied, false);
  assert.match(result.reason, /already injected/);
  assert.equal(result.text, foreign);
  assert.match(result.text, /old\.example/);

  // A subscription that defines unrelated proxies in block style is extended,
  // not refused: a merged subscription config must keep capture working.
  const subscription = TEMPLATE.replace('proxies: []',
    'proxies:\n  - {name: HK-01, type: ss, server: 1.2.3.4, port: 8388}');
  const extended = mitmMod.applyMitmRoutes(subscription, true, ['new.example'], 8899);
  assert.equal(extended.applied, true);
  assert.match(extended.text, /\{name: MITM, type: http, server: 127\.0\.0\.1, port: 8899\}/);
  assert.match(extended.text, /HK-01/, 'the subscription proxy stays');
  assert.match(extended.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.equal(extended.text.split('name: MITM').length - 1, 1, 'exactly one proxy entry');

  // Stripping takes back only what this app wrote: proxy plus two global rules.
  const back = mitmMod.stripMitmRoutes(extended.text);
  assert.equal(back.removed, 3);
  assert.equal(back.text, subscription);

  // An inline non-empty list cannot be extended without rewriting it, so it is
  // still refused instead of being corrupted.
  const inline = TEMPLATE.replace('proxies: []',
    'proxies: [{name: HK-02, type: ss, server: 5.6.7.8, port: 8388}]');
  const refused = mitmMod.applyMitmRoutes(inline, true, ['new.example'], 8899);
  assert.equal(refused.applied, false);
  assert.match(refused.reason, /inline proxies list/);
  assert.equal(refused.text, inline);

  // A configuration without a top-level proxies key is refused as well.
  const noProxies = TEMPLATE.replace('proxies: []\n', '');
  const missing = mitmMod.applyMitmRoutes(noProxies, true, ['new.example'], 8899);
  assert.equal(missing.applied, false);
  assert.match(missing.reason, /no proxies section/);
  assert.equal(missing.text, noProxies);
});

test('a stale injection from an earlier preference set is replaced, not duplicated', () => {
  const stale = TEMPLATE
    .replace('proxies: []', 'proxies:\n  - {name: MITM, type: http, server: 127.0.0.1, port: 8899}')
    .replace('  - MATCH,DIRECT', '  - DOMAIN-SUFFIX,old.example,MITM\n  - MATCH,DIRECT');

  const result = mitmMod.applyMitmRoutes(stale, true, ['new.example'], 9010);
  assert.equal(result.applied, true);
  assert.match(result.reason, /stripped=2/);
  assert.doesNotMatch(result.text, /old\.example/);
  assert.doesNotMatch(result.text, /port: 8899/);
  assert.match(result.text, /port: 9010/);
  assert.match(result.text, /AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM/);
  assert.equal(result.text.split('name: MITM').length - 1, 1, 'exactly one proxy entry');
});
