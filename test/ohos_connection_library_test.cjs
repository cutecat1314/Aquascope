// A2: history/favorites are mihomo connection snapshots, kept in bounded JSON.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const root = path.resolve(__dirname, '..');
const ets = path.join(root, 'ohos/entry/src/main/ets');

function fakeFs() {
  const files = new Map();
  let current = '';
  return {
    files,
    accessSync(p) { return files.has(p); },
    mkdirSync() {},
    readTextSync(p) { if (!files.has(p)) throw new Error('ENOENT'); return files.get(p); },
    openSync(p) { current = p; return { fd: 1 }; },
    writeSync(_fd, text) { files.set(current, text); return text.length; },
    closeSync() {},
    OpenMode: { READ_WRITE: 1, CREATE: 2, TRUNC: 4 },
  };
}

function setup() {
  const f = fixture();
  const fs = fakeFs();
  f.stubs['@ohos.file.fs'] = { default: fs };
  const lib = f.load('mihomo/data/ConnectionLibrary', ets);
  return { f, fs, lib };
}

function row(id, overrides = {}) {
  return {
    id,
    network: 'tcp',
    type: 'HTTP',
    host: `${id}.example`,
    sourceIp: '10.0.0.1',
    destinationIp: '93.184.216.34',
    process: 'browser',
    upload: 10,
    download: 20,
    startedAt: '2026-12-19T10:00:00.000Z',
    duration: '1s',
    chains: 'DIRECT',
    rule: 'DOMAIN-SUFFIX',
    ...overrides,
  };
}

test('mergeHistory opens, ends and re-opens rows without inventing data', () => {
  const { lib } = setup();
  const t0 = Date.parse('2026-12-19T10:00:00.000Z');
  const first = lib.mergeHistory(lib.emptyHistory(), [row('a'), row('b')], t0, 10);
  assert.equal(first.entries.length, 2);
  assert.equal(first.entries[0].endedAt, '');
  assert.equal(first.entries[0].firstSeenAt, new Date(t0).toISOString());

  const second = lib.mergeHistory(first, [row('b')], t0 + 15000, 10);
  const a = second.entries.find((entry) => entry.id === 'a');
  const b = second.entries.find((entry) => entry.id === 'b');
  assert.equal(a.endedAt, new Date(t0 + 15000).toISOString());
  assert.equal(a.lastSeenAt, new Date(t0).toISOString());
  assert.equal(b.endedAt, '');
  assert.equal(second.entries[0].id, 'b');

  const third = lib.mergeHistory(second, [row('a')], t0 + 30000, 10);
  assert.equal(third.entries.find((entry) => entry.id === 'a').endedAt, '');
  // b was still open in the second snapshot, so its end is the third snapshot.
  assert.equal(third.entries.find((entry) => entry.id === 'b').endedAt,
    new Date(t0 + 30000).toISOString());
});

test('mergeHistory caps the document and keeps active rows before ended ones', () => {
  const { lib } = setup();
  const t0 = Date.parse('2026-12-19T10:00:00.000Z');
  const state = lib.mergeHistory(lib.emptyHistory(), [row('old')], t0, 3);
  const next = lib.mergeHistory(state, [row('a'), row('b'), row('c')], t0 + 1000, 3);
  assert.equal(next.entries.length, 3);
  assert.deepEqual(next.entries.map((entry) => entry.id).sort(), ['a', 'b', 'c']);
  assert.ok(next.entries.every((entry) => entry.endedAt === ''));
});

test('toggleFavorite adds, removes and caps without changing other entries', () => {
  const { lib } = setup();
  const t0 = Date.parse('2026-12-19T10:00:00.000Z');
  let state = lib.emptyFavorites();
  state = lib.toggleFavorite(state, row('a'), t0, 2);
  assert.equal(lib.hasFavorite(state, 'a'), true);
  state = lib.toggleFavorite(state, row('b'), t0 + 1, 2);
  assert.deepEqual(state.entries.map((entry) => entry.id), ['b', 'a']);
  state = lib.toggleFavorite(state, row('a'), t0 + 2, 2);
  assert.equal(lib.hasFavorite(state, 'a'), false);
  assert.deepEqual(state.entries.map((entry) => entry.id), ['b']);
  state = lib.toggleFavorite(state, row('c'), t0 + 3, 1);
  assert.deepEqual(state.entries.map((entry) => entry.id), ['c']);
});

test('history and favorites round-trip through the sandbox and reject malformed rows', () => {
  const { lib, fs } = setup();
  const t0 = Date.parse('2026-12-19T10:00:00.000Z');
  const written = lib.recordHistorySnapshot('/files', [row('a')], t0);
  assert.equal(written.ok, true);
  const pathName = '/files/mihomo/connection-history.json';
  assert.ok(fs.files.has(pathName));
  const loaded = lib.loadHistory('/files');
  assert.equal(loaded.ok, true);
  assert.equal(loaded.state.entries.length, 1);
  assert.equal(loaded.state.entries[0].row.host, 'a.example');

  fs.files.set(pathName, JSON.stringify({ version: 1, entries: [
    { id: 'bad', firstSeenAt: '', lastSeenAt: '', endedAt: '', row: { id: 'bad' } },
    { id: 'good', firstSeenAt: '', lastSeenAt: '', endedAt: '', row: row('good') },
  ] }));
  const filtered = lib.loadHistory('/files');
  assert.equal(filtered.ok, true);
  assert.deepEqual(filtered.state.entries.map((entry) => entry.id), ['good']);

  fs.files.set(pathName, '{not json');
  const broken = lib.loadHistory('/files');
  assert.equal(broken.ok, false);
  assert.match(broken.error, /JSON/);
  const before = fs.files.get(pathName);
  const skipped = lib.recordHistorySnapshot('/files', [row('b')], t0 + 1);
  assert.equal(skipped.ok, false);
  assert.equal(fs.files.get(pathName), before);
});

test('favorites persist separately from history and filters match kernel fields', () => {
  const { lib, fs } = setup();
  const t0 = Date.parse('2026-12-19T10:00:00.000Z');
  const favorites = lib.toggleFavorite(lib.emptyFavorites(), row('a', { process: 'curl' }), t0,
    lib.CONNECTION_FAVORITES_LIMIT);
  assert.equal(lib.saveFavorites('/files', favorites).ok, true);
  assert.ok(fs.files.has('/files/mihomo/connection-favorites.json'));
  assert.equal(lib.loadFavorites('/files').state.entries[0].row.process, 'curl');
  assert.equal(lib.loadHistory('/files').state.entries.length, 0);

  const history = lib.mergeHistory(lib.emptyHistory(),
    [row('a', { process: 'curl' }), row('b', { host: 'other.test' })], t0, 10);
  assert.deepEqual(lib.filterHistory(history.entries, 'curl').map((entry) => entry.id), ['a']);
  assert.deepEqual(lib.filterHistory(history.entries, 'other.test').map((entry) => entry.id), ['b']);
  assert.equal(lib.filterHistory(history.entries, '   ').length, 2);
  assert.deepEqual(lib.filterFavorites(favorites.entries, 'curl').map((entry) => entry.id), ['a']);
});
