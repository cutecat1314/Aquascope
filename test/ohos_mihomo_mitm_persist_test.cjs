// Persistent capture is opt-in: the page writes a regex rule, the Go proxy
// hot-reads it and appends matching exchanges to a bounded JSONL file. These
// tests pin the page-side contract without needing a device filesystem.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const persist = f.load('MitmPersist', path.join(ROOT, 'mihomo/app/ets/data'));

function memIo() {
  const files = new Map();
  const dirs = new Set();
  return {
    files,
    dirs,
    exists: p => files.has(p),
    readText: p => files.get(p) ?? '',
    readTail: (p, maxBytes) => (files.get(p) ?? '').slice(-maxBytes),
    ensureDir: p => { dirs.add(p); },
    writeAtomic: (p, text) => { files.set(p, text); },
    size: p => (files.get(p) ?? '').length,
    remove: p => files.delete(p)
  };
}

test('persist rule text defaults safely and clamps the archive bound', () => {
  const empty = persist.parsePersistRuleText('');
  assert.equal(empty.enabled, false);
  assert.equal(empty.pattern, '');
  assert.equal(empty.maxBytes, persist.PERSIST_DEFAULT_MAX_BYTES);

  const clamped = persist.parsePersistRuleText(JSON.stringify({ enabled: true, pattern: 'api', maxBytes: 999999999 }));
  assert.equal(clamped.enabled, true);
  assert.equal(clamped.maxBytes, persist.PERSIST_MAX_MAX_BYTES);

  const low = persist.parsePersistRuleText(JSON.stringify({ enabled: false, pattern: '', maxBytes: 0 }));
  assert.equal(low.maxBytes, persist.PERSIST_MIN_MAX_BYTES);

  const broken = persist.parsePersistRuleText('{not json');
  assert.equal(broken.enabled, false);
  assert.equal(broken.maxBytes, persist.PERSIST_DEFAULT_MAX_BYTES);
});

test('persist validation rejects empty, lookaround and backreference regexes', () => {
  assert.match(persist.validatePersistRule({
    enabled: true, pattern: '', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  }), /必须填写/);
  assert.match(persist.validatePersistRule({
    enabled: true, pattern: '(?=secret)', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  }), /前瞻/);
  assert.match(persist.validatePersistRule({
    enabled: true, pattern: '^(GET|POST) \\1$', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  }), /反向引用/);
  assert.match(persist.validatePersistRule({
    enabled: true, pattern: '^GET ', maxBytes: 0
  }), /归档上限/);
  assert.equal(persist.validatePersistRule({
    enabled: true, pattern: '^POST api\\.example\\.com/', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  }), '');
  assert.equal(persist.validatePersistRule({
    enabled: false, pattern: '', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  }), '', 'disabling with an empty pattern stays valid');
});

test('rule save round-trips through the private persist directory', () => {
  const io = memIo();
  const rule = { enabled: true, pattern: '  ^POST api\\.example\\.com/  ', maxBytes: 2 * 1024 * 1024 };
  const saved = persist.savePersistRuleWith(io, '/data/files', rule);
  assert.equal(saved.ok, true);
  assert.ok(persist.persistRulePath('/data/files').endsWith('/persist/rule.json'));
  assert.ok(io.dirs.has(persist.persistRoot('/data/files')));

  const stored = JSON.parse(io.files.get(persist.persistRulePath('/data/files')));
  assert.deepEqual(stored, {
    enabled: true,
    pattern: '^POST api\\.example\\.com/',
    maxBytes: 2 * 1024 * 1024
  });
  assert.deepEqual(persist.loadPersistRuleWith(io, '/data/files'), stored);

  const disabled = persist.savePersistRuleWith(io, '/data/files', {
    enabled: false, pattern: '^GET ', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  });
  assert.equal(disabled.ok, true, 'saving over the existing rule must replace it');
  assert.deepEqual(persist.loadPersistRuleWith(io, '/data/files'), {
    enabled: false, pattern: '^GET', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  });
});

test('an invalid enabled rule is rejected without writing', () => {
  const io = memIo();
  const saved = persist.savePersistRuleWith(io, '/data/files', {
    enabled: true, pattern: '(?!health)', maxBytes: persist.PERSIST_DEFAULT_MAX_BYTES
  });
  assert.equal(saved.ok, false);
  assert.match(saved.error, /前瞻/);
  assert.equal(io.files.size, 0);
});

test('archive size and clear only touch archive.jsonl', () => {
  const io = memIo();
  const archive = persist.persistArchivePath('/data/files');
  io.files.set(archive, '{"version":1}\n');
  assert.equal(persist.persistArchiveSizeWith(io, '/data/files'), 14);
  assert.equal(persist.clearPersistArchiveWith(io, '/data/files'), true);
  assert.equal(io.files.has(archive), false);
  assert.equal(persist.clearPersistArchiveWith(io, '/data/files'), true, 'clearing a missing archive is idempotent');
});

test('formatBytes keeps the page label bounded and readable', () => {
  assert.equal(persist.formatBytes(0), '0 B');
  assert.equal(persist.formatBytes(1536), '1.5 KiB');
  assert.equal(persist.formatBytes(32 * 1024 * 1024), '32.0 MiB');
});

function archiveLine(id, host, path, status, savedAt) {
  return JSON.stringify({
    version: 1,
    savedAt,
    record: {
      id, host, method: 'GET', path, status, durationMs: 12,
      reqBytes: 3, respBytes: 7, tunneled: false, truncated: false
    }
  });
}

test('archive preview reads newest complete records and ignores torn lines', () => {
  const io = memIo();
  const archive = persist.persistArchivePath('/data/files');
  const lines = [
    archiveLine('old', 'old.example', '/a', 200, 1000),
    '{not json',
    archiveLine('middle', 'api.example', '/b', 201, 2000),
    archiveLine('new', 'api.example', '/c', 404, 3000)
  ].join('\n') + '\n';
  io.files.set(archive, lines);

  const preview = persist.loadPersistArchivePreviewWith(io, '/data/files', 2);
  assert.equal(preview.fileBytes, lines.length);
  assert.equal(preview.truncated, false);
  assert.deepEqual(preview.records.map(row => row.id), ['new', 'middle']);
  assert.equal(preview.records[0].status, 404);
  assert.equal(preview.records[0].savedAt, 3000);
});

test('archive preview drops a partial first line and an incomplete last line', () => {
  const complete = archiveLine('kept', 'api.example', '/kept', 200, 4000);
  const text = `{"version":1,"savedAt":999,"record":{"id":"torn"\n${complete}\n` +
    '{"version":1,"savedAt":5000,"record":{"id":"cut"';
  const preview = persist.parsePersistArchiveText(text, 4096, 512, 10);
  assert.equal(preview.truncated, true);
  assert.deepEqual(preview.records.map(row => row.id), ['kept']);
});

test('archive browser page reads the tail and is reachable from settings', () => {
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoArchive.ets'), 'utf8');
  assert.match(page, /loadPersistArchivePreview\(/);
  assert.match(page, /PERSIST_ARCHIVE_TAIL_BYTES/);
  assert.match(page, /archive\.jsonl|aquascope-capture\.jsonl/);
  assert.match(page, /数据持久化/);

  const hub = fs.readFileSync(path.join(ROOT,
    'ohos/entry/src/main/ets/nativeui/NativeFeatureHub.ets'), 'utf8');
  assert.match(hub, /mihomo\/pages\/MihomoArchive/);
  const routes = JSON.parse(fs.readFileSync(path.join(ROOT,
    'ohos/entry/src/main/resources/base/profile/main_pages.json'), 'utf8'));
  assert.ok(routes.src.includes('mihomo/pages/MihomoArchive'));
});

test('the capture page keeps no persist surface', () => {
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.doesNotMatch(page, /from '\.\.\/data\/MitmPersist'/);
  assert.doesNotMatch(page, /loadPersistRule\(/);
  assert.doesNotMatch(page, /savePersistRule\(/);
  assert.doesNotMatch(page, /persistArchiveSize\(/);
  assert.doesNotMatch(page, /clearPersistArchive\(/);
  assert.doesNotMatch(page, /持久归档/);
});

test('the archive page owns the persist rule configuration', () => {
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoArchive.ets'), 'utf8');
  assert.match(page, /from '\.\.\/data\/MitmPersist'/);
  assert.match(page, /loadPersistRule\(/);
  assert.match(page, /savePersistRule\(/);
  assert.match(page, /persistArchiveSize\(/);
  assert.match(page, /clearPersistArchive\(/);
  assert.match(page, /归档规则/);
  assert.match(page, /保存规则/);
});

test('atomic replacement uses overwrite mode rather than fail-if-exists', () => {
  const source = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/data/MitmPersist.ets'), 'utf8');
  assert.match(source, /fs\.moveFileSync\(tmp, path, 0\)/);
  assert.doesNotMatch(source, /fs\.moveFileSync\(tmp, path, 1\)/);
});

test('the Go proxy owns the archive and hot-reloads the rule', () => {
  const go = fs.readFileSync(path.join(ROOT, 'mihomo/mitm/persist.go'), 'utf8');
  assert.match(go, /archive\.jsonl/);
  assert.match(go, /regexp\.Compile/);
  assert.match(go, /prunePersistArchive/);
  assert.doesNotMatch(go, /bodyEncoding|requestBody|responseBody|readBodyForArchive/);
});
