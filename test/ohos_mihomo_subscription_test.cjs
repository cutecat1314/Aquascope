const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const sub = f.load('Subscription', path.join(ROOT, 'mihomo/app/ets/data'));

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

const yaml = 'mixed-port: 7890\nproxies: []\n';
const accept = async () => ({ ok: true, status: 204, error: '' });
const reject = async () => ({ ok: false, status: 400, error: 'parse error' });

test('a fetched subscription is promoted only after the kernel accepted it', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const reloaded = [];
  const outcome = await sub.updateFromSubscription(
    async url => ({ ok: true, status: 200, error: '', text: yaml }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub',
    async p => { reloaded.push(p); return accept(); });

  assert.equal(outcome.ok, true);
  assert.equal(outcome.promoted, true);
  assert.equal(outcome.bytes, yaml.length);
  assert.deepEqual(reloaded, ['/h/config.candidate.yaml']);
  assert.equal(io.files.get('/h/config.min.yaml'), yaml);
  assert.equal(io.files.get('/h/config.previous.yaml'), 'old: true\n');
});

test('a rejected reload keeps the old config and reports the kernel error', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const outcome = await sub.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: yaml }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub', reject);

  assert.equal(outcome.ok, false);
  assert.equal(outcome.status, 400);
  assert.equal(io.files.get('/h/config.min.yaml'), 'old: true\n');
  assert.equal(io.files.has('/h/config.previous.yaml'), false);
});

test('fetch failures and HTML error pages never reach the reload', async () => {
  const io = memoryIo();
  const noNetwork = await sub.updateFromSubscription(
    async () => ({ ok: false, status: 502, error: 'bad gateway' }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub', accept);
  assert.equal(noNetwork.ok, false);
  assert.equal(noNetwork.bytes, 0);

  const html = await sub.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: '<html>login</html>' }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub', accept);
  assert.equal(html.ok, false);
  assert.match(html.error, /不是 Clash YAML/);

  const empty = await sub.updateFromSubscription(
    async () => ({ ok: true, status: 200, error: '', text: '   ' }),
    io, '/h', 'config.min.yaml', 'https://example.test/sub', accept);
  assert.equal(empty.ok, false);

  const thrown = await sub.updateFromSubscription(
    async () => { throw new Error('dns failure'); },
    io, '/h', 'config.min.yaml', 'https://example.test/sub', accept);
  assert.equal(thrown.ok, false);
  assert.match(thrown.error, /dns failure/);

  assert.equal(io.files.size, 0);
});

test('the YAML guard accepts real content and rejects markup only', () => {
  assert.equal(sub.looksLikeClashYaml(yaml), true);
  assert.equal(sub.looksLikeClashYaml('\uFEFFmixed-port: 7890'), true);
  assert.equal(sub.looksLikeClashYaml('   <html>'), false);
  assert.equal(sub.looksLikeClashYaml(''), false);
});
