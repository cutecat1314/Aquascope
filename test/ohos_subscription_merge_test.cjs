// Subscription merge import: a subscription must not be able to tear the running
// TUN down or drop the placeholders a restart renders, so only the traffic
// sections are spliced into the main config when the main config needs protecting.
// Run with: node --test test/ohos_subscription_merge_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const sub = f.load('Subscription', path.join(ROOT, 'mihomo/app/ets/data'));
const merge = f.load('SubscriptionMerge', path.join(ROOT, 'mihomo/app/ets/data'));

const MAIN = [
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

const SUBSCRIPTION = [
  'mixed-port: 7890',
  'dns:',
  '  enable: true',
  '  nameserver:',
  '    - 1.1.1.1',
  'proxies:',
  '  - name: node-a',
  '    type: socks5',
  '    server: 127.0.0.1',
  '    port: 1080',
  'proxy-groups:',
  '  - name: PROXY',
  '    type: select',
  '    proxies:',
  '      - node-a',
  '      - DIRECT',
  'rules:',
  '  - DOMAIN-SUFFIX,example.com,PROXY',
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

const accept = async () => ({ ok: true, status: 204, error: '' });
const reject = async () => ({ ok: false, status: 400, error: 'parse error' });
const fetchOk = async () => ({ ok: true, status: 200, error: '', text: SUBSCRIPTION });
const render = text => text.replace('__SECRET__', 's3cret').replace('__TUN_FD__', '42');

function keysOf(text) {
  return merge.splitTopLevelBlocks(text).blocks.map(b => b.key);
}

test('merge is needed only when the main config carries runtime information', () => {
  assert.equal(merge.needsMerge(MAIN), true);
  assert.equal(merge.needsMerge('secret: "__SECRET__"\n'), true, 'placeholder alone is enough');
  assert.equal(merge.needsMerge('mixed-port: 7890\nproxies: []\n'), false);
  assert.equal(merge.needsMerge('  tun:\n    enable: true\n'), false, 'indented tun is not a section');
});

test('top-level splitting keeps comments and indented keys with their block', () => {
  const doc = merge.splitTopLevelBlocks([
    '# header comment',
    '---',
    'mixed-port: 7890',
    '# comment inside the block',
    'proxies:',
    '  - name: a',
    '    tun: not-a-section',
    'rules:',
    '  - MATCH,DIRECT',
    '',
  ].join('\n'));
  assert.deepEqual(doc.header, ['# header comment', '---']);
  assert.deepEqual(doc.blocks.map(b => b.key), ['mixed-port', 'proxies', 'rules']);
  assert.equal(doc.blocks[1].lines.length, 3, 'comment + item + indented tun stay with proxies');
  assert.equal(doc.blocks[2].lines.length, 3, 'the trailing newline stays with the last block');
});

test('merge replaces the traffic sections and keeps every device-only section', () => {
  const result = merge.mergeSubscriptionConfig(MAIN, SUBSCRIPTION);
  assert.equal(result.ok, true);
  assert.deepEqual(result.replaced, ['proxies', 'proxy-groups', 'rules']);
  assert.deepEqual(result.appended, []);

  const keys = keysOf(result.text);
  assert.deepEqual(keys, ['mixed-port', 'external-controller', 'secret', 'tun', 'proxies', 'proxy-groups',
    'rules'], 'main key order is preserved');
  assert.equal(result.text.includes('  file-descriptor: __TUN_FD__'), true, 'tun fd placeholder survives');
  assert.equal(result.text.includes('secret: "__SECRET__"'), true, 'secret placeholder survives');
  assert.equal(result.text.includes('name: node-a'), true, 'subscription proxy is spliced in');
  assert.equal(result.text.includes('DOMAIN-SUFFIX,example.com,PROXY'), true, 'subscription rule is spliced in');
  assert.equal(result.text.includes('  - MATCH,DIRECT'), true, 'subscription rules replace the old ones');
  assert.equal(result.text.includes('nameserver'), false, 'subscription dns is not imported');
  assert.equal(result.text.includes('    port: 1080'), true, 'indented keys stay inside their section');
  assert.equal(result.text.endsWith('\n'), true);
});

test('merge appends sections the main config does not have yet', () => {
  const main = 'mixed-port: 7890\ntun:\n  enable: true\n';
  const result = merge.mergeSubscriptionConfig(main, 'proxy-providers:\n  p1:\n    url: https://x\nrules:\n  - MATCH,DIRECT\n');
  assert.equal(result.ok, true);
  assert.deepEqual(result.replaced, []);
  assert.deepEqual(result.appended, ['proxy-providers', 'rules']);
  assert.deepEqual(keysOf(result.text), ['mixed-port', 'tun', 'proxy-providers', 'rules']);
});

test('merge ignores the subscription tun and secret sections', () => {
  const subscription = 'tun:\n  enable: false\nsecret: from-subscription\nproxies: []\n';
  const result = merge.mergeSubscriptionConfig(MAIN, subscription);
  assert.equal(result.ok, true);
  assert.equal(result.text.includes('enable: false'), false);
  assert.equal(result.text.includes('from-subscription'), false);
  assert.equal(result.text.includes('  enable: true'), true, 'main tun is untouched');
  assert.deepEqual(result.replaced, ['proxies']);
});

test('merge refuses a subscription without any traffic section', () => {
  const result = merge.mergeSubscriptionConfig(MAIN, 'mixed-port: 7890\ndns:\n  enable: true\n');
  assert.equal(result.ok, false);
  assert.equal(result.error, merge.NOTHING_TO_MERGE_ERROR);
  assert.equal(result.text, '');
});

test('merge replaces only the first occurrence of a duplicated key', () => {
  const main = 'proxies: []\nproxies:\n  - name: keep\nrules:\n  - MATCH,DIRECT\n';
  const result = merge.mergeSubscriptionConfig(main, 'proxies:\n  - name: new\nrules:\n  - MATCH,PROXY\n');
  assert.equal(result.ok, true);
  assert.deepEqual(result.replaced, ['proxies', 'rules']);
  assert.equal(result.text.includes('name: new'), true);
  assert.equal(result.text.includes('name: keep'), true, 'the duplicate block is left alone');
});

test('merge tolerates CRLF and a BOM in the subscription', () => {
  const result = merge.mergeSubscriptionConfig(MAIN, '\uFEFFproxies:\r\n  - name: crlf\r\nrules:\r\n  - MATCH,DIRECT\r\n');
  assert.equal(result.ok, true);
  assert.equal(result.text.includes('\r'), false, 'CR is normalised away');
  assert.equal(result.text.includes('name: crlf'), true);
});

test('a device main config is merged, rendered for the kernel and keeps its placeholders', async () => {
  const io = memoryIo({ '/h/config.min.yaml': MAIN });
  const seen = [];
  const outcome = await sub.updateFromSubscription(fetchOk, io, '/h', 'config.min.yaml',
    'https://example.test/sub', async p => { seen.push(io.files.get(p)); return accept(); },
    { render });

  assert.equal(outcome.ok, true);
  assert.equal(outcome.promoted, true);
  assert.equal(outcome.merged, true);
  assert.equal(outcome.bytes, SUBSCRIPTION.length);
  assert.equal(seen.length, 1);
  assert.equal(seen[0].includes('__TUN_FD__'), false, 'the kernel never sees a placeholder');
  assert.equal(seen[0].includes('file-descriptor: 42'), true);
  assert.equal(seen[0].includes('name: node-a'), true);

  const promoted = io.files.get('/h/config.min.yaml');
  assert.equal(promoted.includes('__TUN_FD__'), true, 'the persisted main keeps the placeholders');
  assert.equal(promoted.includes('__SECRET__'), true);
  assert.equal(promoted.includes('name: node-a'), true);
  assert.equal(promoted.includes('  - MATCH,DIRECT'), true);
  assert.equal(io.files.get('/h/config.previous.yaml'), MAIN);
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('a plain main config keeps the historical whole replacement', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const outcome = await sub.updateFromSubscription(fetchOk, io, '/h', 'config.min.yaml',
    'https://example.test/sub', accept);

  assert.equal(outcome.ok, true);
  assert.equal(outcome.merged, false);
  assert.equal(io.files.get('/h/config.min.yaml'), SUBSCRIPTION);
});

test('a subscription without traffic sections never reaches the kernel', async () => {
  const io = memoryIo({ '/h/config.min.yaml': MAIN });
  let reloads = 0;
  const outcome = await sub.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: 'mixed-port: 7890\n' }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub',
    async () => { reloads++; return accept(); }, { render });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.merged, false);
  assert.equal(outcome.error, merge.NOTHING_TO_MERGE_ERROR);
  assert.equal(reloads, 0);
  assert.equal(io.files.size, 1, 'nothing was written');
});

test('a rejected merged candidate leaves the main config untouched', async () => {
  const io = memoryIo({ '/h/config.min.yaml': MAIN });
  const outcome = await sub.updateFromSubscription(fetchOk, io, '/h', 'config.min.yaml',
    'https://example.test/sub', reject, { render });

  assert.equal(outcome.ok, false);
  assert.equal(outcome.status, 400);
  assert.equal(outcome.merged, true);
  assert.equal(io.files.get('/h/config.min.yaml'), MAIN);
  assert.equal(io.files.has('/h/config.previous.yaml'), false);
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('an unreadable main config falls back to whole replacement', async () => {
  const io = memoryIo({ '/h/config.min.yaml': MAIN });
  io.readText = p => { throw new Error(`EACCES ${p}`); };
  const outcome = await sub.updateFromSubscription(fetchOk, io, '/h', 'config.min.yaml',
    'https://example.test/sub', async () => accept());

  assert.equal(outcome.ok, true);
  assert.equal(outcome.merged, false);
});
