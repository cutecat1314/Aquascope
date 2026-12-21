// A captured exchange records a total duration and, since the timing work, the
// stage breakdown the proxy measured plus the leg that failed. The page has to
// turn those into one readable line: "slowest stage" for a finished exchange,
// "failed at" for a broken one, and nothing at all for the records older builds
// wrote, which carry neither field.
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const records = f.load('MitmRecords', path.join(ROOT, 'mihomo/app/ets/data'));

function doc(extra = {}) {
  return JSON.stringify(Object.assign({ id: '1-1', startedAt: 100, durationMs: 40, host: 'example.com', method: 'GET',
    path: '/', status: 200, tunneled: false, truncated: false, reqBytes: 1, respBytes: 1,
    reqHeaders: {}, respHeaders: {} }, extra));
}

function timing(extra = {}) {
  return Object.assign({ dnsMs: 0, connectMs: 0, tlsMs: 0, uploadMs: 0, waitMs: 0, downloadMs: 0, hooksMs: 0, totalMs: 40 }, extra);
}

test('a record document carries the stage breakdown and the failing leg', () => {
  const parsed = records.parseRecordDocument(doc({
    timing: timing({ dnsMs: 2, connectMs: 5, tlsMs: 9, uploadMs: 1, waitMs: 20, downloadMs: 3, hooksMs: 0, totalMs: 40, reused: true })
  }));
  assert.deepEqual(parsed.timing, { dnsMs: 2, connectMs: 5, tlsMs: 9, uploadMs: 1, waitMs: 20, downloadMs: 3, hooksMs: 0, totalMs: 40, reused: true });
  assert.equal(parsed.stage, undefined, 'a successful exchange has no stage');

  const failed = records.parseRecordDocument(doc({ status: 0, stage: 'tls', error: 'x509: certificate signed by unknown authority' }));
  assert.equal(failed.stage, 'tls');
  assert.equal(failed.timing, undefined, 'a connection that never reached the origin has no breakdown');
});

test('a record document without timing or stage still parses, so old captures stay readable', () => {
  const parsed = records.parseRecordDocument(doc());
  assert.equal(parsed.timing, undefined);
  assert.equal(parsed.stage, undefined);
  assert.equal(records.chainHint(parsed), '', 'no hint is invented for a record that carries none');
  assert.equal(records.timingSummary(parsed.timing), '');
  assert.deepEqual(records.timingSegments(parsed.timing), []);
  assert.equal(records.slowestSegment(parsed.timing), null);
});

test('a malformed timing object degrades to zeros instead of failing the whole document', () => {
  const parsed = records.parseRecordDocument(doc({ timing: { dnsMs: 'x', waitMs: 12 } }));
  assert.equal(parsed.durationMs, 40, 'the rest of the record still loads');
  assert.deepEqual(records.timingSegments(parsed.timing).map(s => [s.label, s.ms]), [['等待', 12]],
    'a non-numeric stage reads as zero and drops out of the breakdown');
  assert.equal(records.chainHint(parsed), '最慢：等待 12ms');
});

test('the breakdown lists only the stages that ran, in the order they ran', () => {
  // A reused connection has no connect or TLS stage; plain http has no TLS stage.
  // Printing them as 0ms would claim a step ran and took no time.
  const reused = timing({ connectMs: 0, tlsMs: 0, uploadMs: 1, waitMs: 30, downloadMs: 9 });
  assert.deepEqual(records.timingSegments(reused).map(s => s.label), ['上传', '等待', '下载']);
  assert.equal(records.timingSummary(reused), '上传 1ms · 等待 30ms · 下载 9ms');
  assert.deepEqual(records.timingSegments(timing({ dnsMs: 1, connectMs: 2, tlsMs: 3, uploadMs: 4, waitMs: 5, downloadMs: 6, hooksMs: 7 }))
    .map(s => s.label), ['DNS', '连接', 'TLS', '上传', '等待', '下载', '脚本']);
});

test('the slowest stage is what the list shows for a finished exchange', () => {
  assert.deepEqual(records.slowestSegment(timing({ connectMs: 3, waitMs: 25, downloadMs: 4 })), { label: '等待', ms: 25 });
  assert.equal(records.chainHint(records.parseRecordDocument(doc({ timing: timing({ connectMs: 30, waitMs: 5 }) }))),
    '最慢：连接 30ms');
  assert.equal(records.slowestSegment(timing()), null, 'an all-zero breakdown names no stage');
});

test('a failed exchange names the leg it broke on, in Chinese, with the raw stage kept', () => {
  const cases = [
    ['dial', '连接源站'], ['tls', '源站 TLS 握手'], ['timeout', '等待源站超时'], ['rejected', '上游拒绝连接'],
    ['origin', '源站读写'], ['response', '读取响应'], ['response-hooks', '应用响应改写'], ['request', '读取请求体'],
    ['request-hooks', '应用请求改写'], ['client', '写回客户端'], ['client-tls', '客户端拒绝代理证书']
  ];
  for (const [stage, label] of cases) {
    const parsed = records.parseRecordDocument(doc({ stage, status: 0 }));
    assert.equal(records.stageSummary(parsed), `失败于：${label}（${stage}）`, `stage ${stage}`);
    assert.equal(records.chainHint(parsed), `失败于：${label}（${stage}）`, 'a failure outranks the slowest-stage hint');
  }
  assert.equal(records.stageLabel('something-new'), '', 'an unknown stage gets no invented translation');
  assert.equal(records.stageSummary(records.parseRecordDocument(doc({ stage: 'something-new' }))), '失败于：something-new',
    'an unknown stage is still reported, untranslated, rather than hidden');
});

test('the page renders the hint, the verdict and the breakdown it is given', () => {
  const source = require('node:fs').readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.match(source, /chainHint\(record\)/, 'each list row shows the chain hint');
  assert.match(source, /this\.chainVerdict\(this\.selected\)/, 'the detail block shows the chain verdict');
  assert.match(source, /this\.detailSegments\(this\.selected\)/, 'the detail block shows the per-stage chips');
  assert.match(source, /无分段耗时/, 'a record without a breakdown says so instead of showing 0ms');
  assert.match(source, /复用连接/, 'a reused connection is labelled rather than shown as a zero-length handshake');
});
