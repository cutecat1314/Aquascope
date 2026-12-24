const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const api = f.load('MitmApi', path.join(ROOT, 'mihomo/app/ets/data'));

function fakeIo(files, result) {
  const written = {};
  return {
    written,
    readText(p, maxBytes) {
      const text = files[p];
      if (text === undefined) return '';
      return text.length > maxBytes ? text.substring(0, maxBytes) : text;
    },
    writeText(p, text) {
      if (result && result.fail) throw new Error('disk full');
      written[p] = text;
      return true;
    },
    ensureDir() {}
  };
}

const RECORD = {
  id: 'r-1/../x',
  startedAt: 1,
  durationMs: 12,
  host: 'api.example.com',
  method: 'GET',
  path: '/v1',
  status: 200,
  tunneled: false,
  truncated: false,
  reqBytes: 3,
  respBytes: 5,
  reqHeaders: {},
  respHeaders: {},
  reqBodyFile: 'C:/files/mitm/capture/1.req',
  respBodyFile: 'C:/files/mitm/capture/1.resp'
};

test('exportFileName strips path separators and dot segments', () => {
  assert.equal(api.exportFileName(RECORD), 'r-1_.._x.json');
  assert.equal(api.exportFileName({ id: '' }), 'record.json');
});

test('exportRecordWith writes record plus both bodies under filesDir/mihomo/mitm/exports', () => {
  const io = fakeIo({ 'C:/files/mitm/capture/1.req': 'abc', 'C:/files/mitm/capture/1.resp': 'hello' });
  const result = api.exportRecordWith(io, 'C:/files', RECORD);
  assert.equal(result.ok, true, result.error);
  assert.equal(result.path, 'C:/files/mihomo/mitm/exports/r-1_.._x.json');
  const doc = JSON.parse(io.written[result.path]);
  assert.equal(doc.record.host, 'api.example.com');
  assert.equal(doc.requestBody, 'abc');
  assert.equal(doc.responseBody, 'hello');
  assert.ok(doc.exportedAt > 0);
});

test('exportRecordWith truncates bodies at the export limit', () => {
  const big = 'x'.repeat(api.MITM_EXPORT_BODY_LIMIT + 10);
  const io = fakeIo({ 'C:/files/mitm/capture/1.req': big, 'C:/files/mitm/capture/1.resp': big });
  const result = api.exportRecordWith(io, 'C:/files', RECORD);
  assert.equal(result.ok, true, result.error);
  const doc = JSON.parse(io.written[result.path]);
  assert.equal(doc.requestBody.length, api.MITM_EXPORT_BODY_LIMIT);
  assert.equal(doc.responseBody.length, api.MITM_EXPORT_BODY_LIMIT);
});

test('exportRecordWith reports a write failure instead of pretending success', () => {
  const io = fakeIo({}, { fail: true });
  const result = api.exportRecordWith(io, 'C:/files', RECORD);
  assert.equal(result.ok, false);
  assert.match(result.error, /disk full/);
});

test('buildExportDocument prefers readBody with Content-Encoding and Content-Type per side', () => {
  const calls = [];
  const io = fakeIo({ 'C:/files/mitm/capture/1.req': 'raw-req', 'C:/files/mitm/capture/1.resp': 'raw-resp' });
  io.readBody = (filePath, encoding, contentType, maxBytes) => {
    calls.push({ filePath, encoding, contentType, maxBytes });
    return `decoded:${encoding}:${contentType}`;
  };
  const compressedRecord = {
    ...RECORD,
    reqHeaders: { 'Content-Encoding': ['br'], 'Content-Type': ['application/json'] },
    respHeaders: { 'Content-Encoding': ['gzip'], 'Content-Type': ['application/json; charset=utf-8'] }
  };
  const doc = JSON.parse(api.buildExportDocument(compressedRecord, io));
  assert.equal(doc.requestBody, 'decoded:br:application/json');
  assert.equal(doc.responseBody, 'decoded:gzip:application/json; charset=utf-8');
  assert.equal(calls.length, 2);
  assert.equal(calls[0].maxBytes, api.MITM_EXPORT_BODY_LIMIT);
  assert.equal(calls[1].maxBytes, api.MITM_EXPORT_BODY_LIMIT);
});

test('buildConfig passes the system CA store path for upstream verification', () => {
  const cfg = api.buildConfig('C:/files', true);
  assert.equal(cfg.caDir, 'C:/files/mihomo/mitm/ca');
  assert.deepEqual(cfg.allowHosts, [], 'capture-all mode: every host is intercepted');
  assert.deepEqual(cfg.upstreamCaPaths, ['/system/test-ca']);
});

test('upstreamTrustPaths stays empty when the CA store API throws', () => {
  const cm = f.stubs['@ohos.security.certManager'].default;
  const saved = cm.getCertificateStorePath;
  try {
    cm.getCertificateStorePath = () => { throw new Error('no cert manager'); };
    assert.deepEqual(api.upstreamTrustPaths(), []);
  } finally {
    cm.getCertificateStorePath = saved;
  }
  assert.deepEqual(api.upstreamTrustPaths(), ['/system/test-ca']);
});

const share = f.load('MitmShare', path.join(ROOT, 'mihomo/app/ets/data'));

function exported(path = 'C:/files/mihomo/mitm/exports/r-1.json') {
  const out = new api.MitmExportResult();
  out.ok = true;
  out.path = path;
  out.bytes = 42;
  return out;
}

test('a completed system share reports success and keeps the private export path', async () => {
  const panel = { show: async (_ctx, p, title) => { assert.equal(p, 'C:/files/mihomo/mitm/exports/r-1.json'); assert.equal(title, 'r-1.json'); return share.MITM_SHARE_SHARED; } };
  const result = await share.shareExportedRecordWith(panel, {}, exported(), 'r-1.json');
  assert.equal(result.ok, true);
  assert.equal(result.outcome, share.MITM_SHARE_SHARED);
  assert.equal(result.via, share.MITM_SHARE_VIA_SYSTEM);
  assert.equal(result.path, 'C:/files/mihomo/mitm/exports/r-1.json');
  assert.match(result.message, /已分享/);
  assert.match(result.message, /r-1\.json/);
});

test('a cancelled share keeps the private export and says so', async () => {
  const panel = { show: async () => share.MITM_SHARE_CANCELLED };
  const result = await share.shareExportedRecordWith(panel, {}, exported(), 'r-1.json');
  assert.equal(result.ok, false);
  assert.equal(result.outcome, share.MITM_SHARE_CANCELLED);
  assert.equal(result.via, share.MITM_SHARE_VIA_SYSTEM);
  assert.equal(result.path, 'C:/files/mihomo/mitm/exports/r-1.json');
  assert.match(result.message, /已取消分享/);
  assert.match(result.message, /r-1\.json/);
});

test('an unavailable share panel falls back to the private export path', async () => {
  const panel = { show: async () => { throw new Error('share service missing'); } };
  const result = await share.shareExportedRecordWith(panel, {}, exported(), 'r-1.json');
  assert.equal(result.ok, false);
  assert.equal(result.outcome, share.MITM_SHARE_UNAVAILABLE);
  assert.equal(result.via, share.MITM_SHARE_VIA_PRIVATE);
  assert.equal(result.path, 'C:/files/mihomo/mitm/exports/r-1.json');
  assert.match(result.message, /系统分享不可用/);
  assert.match(result.message, /share service missing/);
  assert.match(result.message, /r-1\.json/);
});

test('an export failure is reported before the share panel is ever opened', async () => {
  let opened = 0;
  const panel = { show: async () => { opened++; return share.MITM_SHARE_SHARED; } };
  const failed = new api.MitmExportResult();
  failed.error = 'export failed: disk full';
  const result = await share.shareExportedRecordWith(panel, {}, failed, 'r-1.json');
  assert.equal(opened, 0);
  assert.equal(result.ok, false);
  assert.equal(result.via, share.MITM_SHARE_VIA_PRIVATE);
  assert.match(result.message, /disk full/);
});

test('share failure leaves the private export file exactly where exportRecordWith put it', async () => {
  const io = {
    written: {},
    readText(p) { return p.endsWith('.req') ? 'abc' : 'hello'; },
    writeText(p, text) { this.written[p] = text; return true; },
    ensureDir() {}
  };
  const file = api.exportRecordWith(io, 'C:/files', RECORD);
  assert.equal(file.ok, true);
  const panel = { show: async () => { throw new Error('no panel'); } };
  const result = await share.shareExportedRecordWith(panel, {}, file, api.exportFileName(RECORD));
  assert.equal(result.path, 'C:/files/mihomo/mitm/exports/r-1_.._x.json');
  assert.equal(io.written[result.path], io.written[file.path]);
  assert.ok(JSON.parse(io.written[result.path]).exportedAt > 0);
});

test('the system panel shares a sandbox file URI through ShareKit and the page uses it', () => {
  const fs = require('node:fs');
  const source = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/data/MitmShare.ets'), 'utf8');
  assert.match(source, /import \{ systemShare \} from '@kit\.ShareKit';/);
  assert.match(source, /import fileUri from '@ohos\.file\.fileuri';/);
  assert.match(source, /new systemShare\.ShareController\(new systemShare\.SharedData\(record\)\)/);
  assert.match(source, /utd: 'general\.file'/);
  assert.match(source, /uri: fileUri\.getUriFromPath\(path\)/);
  assert.match(source, /new Promise<string>\(\(resolve/); // finishes via the shareCompleted/dismiss events
  assert.match(source, /controller\.on\('shareCompleted'/);
  assert.match(source, /controller\.on\('dismiss'/);
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.match(page, /const result = exportRecord\(ctx\.filesDir, record\);/);
  assert.match(page, /await shareExportedRecordWith\(new SystemSharePanel\(\), ctx, result,/);
});
