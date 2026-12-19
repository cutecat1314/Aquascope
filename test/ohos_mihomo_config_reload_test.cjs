const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const reloadMod = f.load('ConfigReload', path.join(ROOT, 'mihomo/app/ets/config'));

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

test('a successful reload promotes the candidate and keeps the previous config', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const reloaded = [];
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', 'new: 1\n',
    async p => { reloaded.push(p); return { ok: true, status: 204, error: '' }; });

  assert.deepEqual(outcome, { ok: true, status: 204, error: '', promoted: true });
  assert.deepEqual(reloaded, ['/h/config.candidate.yaml']);
  assert.equal(io.files.get('/h/config.min.yaml'), 'new: 1\n');
  assert.equal(io.files.get('/h/config.previous.yaml'), 'old: true\n');
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('a rejected reload keeps the running config and drops the candidate', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', 'broken: [\n',
    async () => ({ ok: false, status: 400, error: 'parse error' }));

  assert.equal(outcome.ok, false);
  assert.equal(outcome.status, 400);
  assert.equal(outcome.promoted, false);
  assert.equal(io.files.get('/h/config.min.yaml'), 'old: true\n');
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('a reload that throws is reported without touching the main config', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', 'new: 1\n',
    async () => { throw new Error('socket timeout'); });

  assert.equal(outcome.ok, false);
  assert.match(outcome.error, /socket timeout/);
  assert.equal(io.files.get('/h/config.min.yaml'), 'old: true\n');
  assert.equal(io.files.has('/h/config.candidate.yaml'), false);
});

test('a persistence failure after a successful reload is surfaced, not hidden', async () => {
  const io = memoryIo({ '/h/config.min.yaml': 'old: true\n' });
  const original = io.writeText.bind(io);
  io.writeText = (p, text) => {
    if (p === '/h/config.min.yaml') throw new Error('EIO');
    original(p, text);
  };
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', 'new: 1\n',
    async () => ({ ok: true, status: 204, error: '' }));

  assert.equal(outcome.ok, true);
  assert.equal(outcome.promoted, false);
  assert.match(outcome.error, /EIO/);
});

test('BOM is stripped and a missing trailing newline is added', () => {
  assert.equal(reloadMod.normalizeConfigText('\uFEFFmixed-port: 7890'), 'mixed-port: 7890\n');
  assert.equal(reloadMod.normalizeConfigText('a: 1\n'), 'a: 1\n');
  assert.equal(reloadMod.normalizeConfigText(''), '');
});

test('empty text is rejected before any file is written', async () => {
  const io = memoryIo();
  const outcome = await reloadMod.applyConfigText(io, '/h', 'config.min.yaml', ' \uFEFF ',
    async () => { throw new Error('must not be called'); });
  assert.equal(outcome.ok, false);
  assert.equal(outcome.error, '配置为空');
  assert.equal(io.files.size, 0);
});

test('rollback restores the previous file and reloads the main path', async () => {
  const io = memoryIo({
    '/h/config.min.yaml': 'broken: [\n',
    '/h/config.previous.yaml': 'good: true\n',
  });
  const reloaded = [];
  const outcome = await reloadMod.rollbackConfig(io, '/h', 'config.min.yaml',
    async p => { reloaded.push(p); return { ok: true, status: 204, error: '' }; });

  assert.deepEqual(outcome, { ok: true, status: 204, error: '', promoted: true });
  assert.deepEqual(reloaded, ['/h/config.min.yaml']);
  assert.equal(io.files.get('/h/config.min.yaml'), 'good: true\n');
});

test('rollback without a backup and a failed rollback reload are reported', async () => {
  const empty = memoryIo();
  const missing = await reloadMod.rollbackConfig(empty, '/h', 'config.min.yaml',
    async () => ({ ok: true, status: 204, error: '' }));
  assert.equal(missing.ok, false);
  assert.match(missing.error, /没有可回滚的配置备份/);

  const io = memoryIo({ '/h/config.min.yaml': 'x: 1\n', '/h/config.previous.yaml': 'good: true\n' });
  const failed = await reloadMod.rollbackConfig(io, '/h', 'config.min.yaml',
    async () => ({ ok: false, status: 400, error: 'parse error' }));
  assert.equal(failed.ok, false);
  assert.equal(failed.status, 400);
});
