// The MITM proxy runs in whichever process started it (the VPN extension while
// the tunnel is up, the UI page otherwise) and each process holds its own
// library instance, so the page's in-memory records are empty exactly when
// capture matters. The page therefore reads the record documents the proxy
// persists, and "clean bodies" has to work on those files too (KNOWN-ISSUES K22).
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const records = f.load('MitmRecords', path.join(ROOT, 'mihomo/app/ets/data'));

function doc(id, startedAt, host, extra = {}) {
  return JSON.stringify(Object.assign({ id, startedAt, durationMs: 1, host, method: 'GET', path: '/', status: 200,
    tunneled: false, truncated: false, reqBytes: 1, respBytes: 1, reqHeaders: {}, respHeaders: {} }, extra));
}

// Files are keyed by their bare name, which is what fs.listFileSync returns.
function io(files) {
  return {
    list: (dir) => { if (!Object.hasOwn(directories, dir)) throw new Error('no such directory'); return Object.keys(files); },
    readText: (p) => {
      const name = p.split('/').pop();
      if (!Object.hasOwn(files, name)) throw new Error('missing');
      return files[name];
    },
    remove: (p) => {
      const name = p.split('/').pop();
      if (!Object.hasOwn(files, name)) return false;
      delete files[name];
      return true;
    }
  };
}

const directories = { '/cap': true };

test('mergeRecords unions in-memory and on-disk records by id, oldest first, without duplicates', () => {
  const memory = [records.parseRecordDocument(doc('a-1', 10, 'a.example')), records.parseRecordDocument(doc('a-2', 12, 'a.example'))];
  const disk = [records.parseRecordDocument(doc('b-1', 11, 'b.example')), records.parseRecordDocument(doc('a-2', 12, 'a.example')),
    records.parseRecordDocument(doc('b-2', 13, 'b.example'))];
  const merged = records.mergeRecords(memory, disk, 50);
  assert.deepEqual(merged.map(r => r.id), ['a-1', 'b-1', 'a-2', 'b-2'], 'ascending by start time, the list order the page shows');
  assert.deepEqual(records.mergeRecords([], [], 50), []);
  assert.deepEqual(records.mergeRecords(memory, [], 50).map(r => r.id), ['a-1', 'a-2']);
  assert.deepEqual(records.mergeRecords([], disk, 50).map(r => r.id), ['b-1', 'a-2', 'b-2']);
});

test('mergeRecords keeps only the newest records when the limit is smaller than the union', () => {
  const memory = [records.parseRecordDocument(doc('m', 1, 'm.example'))];
  const disk = [1, 2, 3, 4, 5].map(n => records.parseRecordDocument(doc(`d-${n}`, n, 'd.example')));
  const merged = records.mergeRecords(memory, disk, 3);
  assert.deepEqual(merged.map(r => r.id), ['d-3', 'd-4', 'd-5']);
  assert.deepEqual(records.mergeRecords(memory, disk, 0).map(r => r.id), ['m', 'd-1', 'd-2', 'd-3', 'd-4', 'd-5'],
    'a limit of 0 or less means unlimited');
});

test('loadRecordsFromDisk reads what the extension wrote, which the in-memory list never sees', () => {
  const files = {
    '1-1.json': doc('1-1', 100, 'example.com', { reqHeaders: { Authorization: ['***'] }, reqBodyFile: '/cap/1-1.req' }),
    '1-1.req': 'body',
    'broken.json': '{not json',
    'nohost.json': '{"id":"x"}'
  };
  const loaded = records.loadRecordsWith(io(files), '/cap', 50);
  assert.equal(loaded.length, 1);
  assert.equal(loaded[0].host, 'example.com');
  assert.deepEqual(loaded[0].reqHeaders.Authorization, ['***']);
  assert.deepEqual(records.loadRecordsWith(io(files), '/missing', 50), []);
});

test('cleanBodiesWith keeps the newest body files by the timestamp in their name and reports the removals', () => {
  const files = { '100-1.req': 'a', '100-1.resp': 'a', '200-1.req': 'b', '300-1.resp': 'c',
    '400-1.req': 'd', '400-1.json': '{}', 'export.json': '{}' };
  const removed = records.cleanBodiesWith(io(files), '/cap', 3);
  assert.equal(removed, 2);
  assert.deepEqual(Object.keys(files).sort(), ['200-1.req', '300-1.resp', '400-1.json', '400-1.req', 'export.json'],
    'the three newest body files stay; record documents are never body files');
  // A body written later for an older exchange sorts by name timestamp, so the listing order cannot reshuffle it.
  const late = { '900-1.req': 'new', '100-9.req': 'old', '500-1.req': 'mid' };
  assert.equal(records.cleanBodiesWith(io(late), '/cap', 1), 2);
  assert.deepEqual(Object.keys(late), ['900-1.req']);
  assert.equal(records.cleanBodiesWith(io({ '1.req': 'x' }), '/cap', 0), 1);
  assert.equal(records.cleanBodiesWith(io({ '1.req': 'x' }), '/cap', -1), 0, 'a negative keep is refused');
  assert.equal(records.cleanBodiesWith(io({ '1.req': 'x' }), '/cap', 100), 0);
});

test('cleanBodiesWith counts a body as removed only when the file is really gone', () => {
  const stubborn = { list: () => ['1.req', '2.req'], remove: () => false };
  assert.equal(records.cleanBodiesWith(stubborn, '/cap', 0), 0);
});

test('the capture directory helper matches the proxy configuration', () => {
  assert.equal(records.captureDir('/data/files'), '/data/files/mihomo/mitm/capture');
});

test('the MITM page lists, exports and cleans through the on-disk records, not only through this process', () => {
  // The in-memory list is empty while the VPN extension owns the listener, which
  // is the whole point of capture: a page that only calls recentRecords() shows
  // "0 条" for every decrypted exchange and has nothing to export.
  const source = require('node:fs').readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.match(source, /loadRecordsFromDisk\(/, 'the page reads record documents from disk');
  assert.match(source, /mergeRecords\(recentRecords\(/, 'in-memory and on-disk records are merged');
  assert.match(source, /cleanBodiesOnDisk\(/, 'body cleanup also runs on the files the extension wrote');
});
