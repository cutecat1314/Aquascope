const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();

function createFakeFs(initialFiles) {
  const files = new Map(initialFiles || []);
  const writes = new Map();
  const removed = [];
  const fake = {
    OpenMode: { READ_WRITE: 2, CREATE: 1, TRUNC: 4 },
    accessSync: (p) => files.has(p) || [...files.keys()].some((k) => k.startsWith(p + '/')),
    mkdirSync: () => {},
    listFileSync: (dir) => [...files.keys()]
      .filter((k) => k.startsWith(dir + '/'))
      .map((k) => k.slice(dir.length + 1)),
    unlinkSync: (p) => {
      if (!files.delete(p)) {
        throw new Error('no such file: ' + p);
      }
      removed.push(p);
    },
    openSync: (p) => {
      files.set(p, '');
      writes.set(p, []);
      return { fd: p };
    },
    writeSync: (fd, text) => {
      if (!writes.has(fd)) {
        throw new Error('bad fd');
      }
      writes.get(fd).push(text);
      return text.length;
    },
    closeSync: () => {},
  };
  return { fake, files, writes, removed };
}

const EX = path.join(ROOT, 'mihomo/app/ets/data');
f.stubs['@ohos.file.fs'] = { default: createFakeFs().fake };
const ex = f.load('ConnectionsExport', EX);

function nameAt(year, month, day, hour, minute, second) {
  const pad = (v) => (v < 10 ? '0' + v : '' + v);
  return 'connections-' + year + pad(month) + pad(day) + '-' + pad(hour) + pad(minute) + pad(second) + '.csv';
}

test('export file name and timestamp round-trip', () => {
  assert.equal(ex.exportFileName(new Date(2026, 11, 17, 9, 8, 7)), 'connections-20261217-090807.csv');
  assert.equal(ex.parseExportFileTime('connections-20261217-090807.csv'),
    new Date(2026, 11, 17, 9, 8, 7).getTime());
  assert.equal(ex.parseExportFileTime('not-an-export.csv'), 0);
});

test('retention keeps the newest RETAIN_EXPORTS files', () => {
  assert.equal(ex.RETAIN_EXPORTS, 20);
  const files = new Map();
  for (let i = 0; i < 22; i++) {
    // 22 consecutive seconds, newest is i=21
    const d = new Date(2026, 11, 17, 10, 0, i);
    const n = ex.exportFileName(d);
    files.set('/files/exports/' + n, '');
  }
  const fake = createFakeFs(files);
  f.stubs['@ohos.file.fs'].default = fake.fake;
  const now = new Date(2026, 11, 17, 10, 0, 21).getTime();
  const result = ex.cleanupOldExports('/files', now);
  assert.equal(result.error, '');
  assert.equal(result.removed, 2);
  assert.equal(result.kept, 20);
  assert.equal(fake.files.has('/files/exports/' + ex.exportFileName(new Date(2026, 11, 17, 10, 0, 0))), false);
  assert.equal(fake.files.has('/files/exports/' + ex.exportFileName(new Date(2026, 11, 17, 10, 0, 1))), false);
  assert.equal(fake.files.has('/files/exports/' + ex.exportFileName(new Date(2026, 11, 17, 10, 0, 21))), true);
});

test('retention removes exports older than RETAIN_DAYS', () => {
  assert.equal(ex.RETAIN_DAYS, 7);
  const old = new Date(2026, 11, 1, 8, 0, 0);
  const fresh = new Date(2026, 11, 17, 8, 0, 0);
  const files = new Map([
    ['/files/exports/' + ex.exportFileName(old), ''],
    ['/files/exports/' + ex.exportFileName(fresh), ''],
  ]);
  const fake = createFakeFs(files);
  f.stubs['@ohos.file.fs'].default = fake.fake;
  const result = ex.cleanupOldExports('/files', fresh.getTime() + 1000);
  assert.equal(result.error, '');
  assert.equal(result.removed, 1);
  assert.equal(result.kept, 1);
  assert.equal(fake.files.has('/files/exports/' + ex.exportFileName(old)), false);
});

test('retention on a missing export directory is a no-op, not an error', () => {
  const fake = createFakeFs(new Map());
  f.stubs['@ohos.file.fs'].default = fake.fake;
  const result = ex.cleanupOldExports('/files', Date.now());
  assert.equal(result.error, '');
  assert.equal(result.removed, 0);
  assert.equal(result.kept, 0);
});

test('export writes header plus rows and then enforces retention', () => {
  const baseMs = Math.floor((Date.now() - 3600 * 1000) / 1000) * 1000;
  const oldestName = ex.exportFileName(new Date(baseMs));
  const files = new Map();
  for (let i = 0; i < 20; i++) {
    files.set('/files/exports/' + ex.exportFileName(new Date(baseMs + i * 1000)), '');
  }
  const fake = createFakeFs(files);
  f.stubs['@ohos.file.fs'].default = fake.fake;
  const rows = [{
    id: 'r1', network: 'tcp', type: 'Tun', host: 'example.com', sourceIp: '1.2.3.4',
    destinationIp: '5.6.7.8', process: 'app', upload: 10, download: 20,
    startedAt: '2026-12-17T09:00:00Z', duration: '1m0s', chains: 'DIRECT', rule: 'MATCH',
  }];
  const fileName = ex.exportFileName(new Date(baseMs + 30 * 60 * 1000));
  const result = ex.writeConnectionsCsv(rows, '/files', fileName);
  assert.equal(result.ok, true);
  assert.equal(result.path, '/files/exports/' + fileName);
  const lines = fake.writes.get('/files/exports/' + fileName);
  assert.ok(lines[0].startsWith('time,host,type,network,'));
  assert.ok(lines[1].includes('example.com'));
  // 21 files existed after the write (20 old + new); the oldest one is pruned.
  assert.equal(fake.removed.length, 1);
  assert.equal(fake.removed[0], '/files/exports/' + oldestName);
});

