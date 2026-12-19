const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const m = f.load('ConnectionsModel', path.join(ROOT, 'mihomo/app/ets/data'));

const NOW = Date.parse('2026-12-17T09:00:00Z');

function conn(id, overrides) {
  return {
    id,
    metadata: {
      network: 'tcp',
      type: 'Tun',
      sourceIP: '172.19.0.2',
      destinationIP: '1.1.1.1',
      host: `example-${id}.com`,
      process: 'com.aquascope.app',
    },
    upload: 10,
    download: 20,
    start: '2026-12-17T08:59:00Z',
    chains: ['DIRECT'],
    rule: 'MATCH',
    ...overrides,
  };
}

function snapshot(list) {
  return JSON.stringify({ downloadTotal: 100, uploadTotal: 50, connections: list });
}

test('formats bytes and durations', () => {
  assert.equal(m.formatBytes(0, false), '0 B');
  assert.equal(m.formatBytes(1023, false), '1023 B');
  assert.equal(m.formatBytes(1536, true), '1.5 KB');
  assert.equal(m.formatBytes(5 * 1024 * 1024, false), '5 MB');
  assert.equal(m.formatDuration('2026-12-17T08:59:00Z', NOW), '1m0s');
  assert.equal(m.formatDuration('2026-12-17T07:00:00Z', NOW), '2h0m');
  assert.equal(m.formatDuration('garbage', NOW), '—');
});

test('process label falls back to processPath basename', () => {
  assert.equal(m.processLabel({ network: 'tcp', type: 'Tun', process: 'curl' }), 'curl');
  assert.equal(m.processLabel({ network: 'tcp', type: 'Tun', processPath: '/system/bin/nc' }), 'nc');
  assert.equal(m.processLabel({ network: 'tcp', type: 'Tun' }), '—');
});

test('snapshot frame builds newest-first rows capped at limit', () => {
  const newer = conn('b', { start: '2026-12-17T08:59:30Z' });
  const older = conn('a', { start: '2026-12-17T08:00:00Z' });
  const r = m.applyConnectionsFrame([], snapshot([older, newer]), NOW, 200);
  assert.equal(r.ok, true);
  assert.equal(r.frame.isSnapshot, true);
  assert.deepEqual(r.frame.rows.map(row => row.id), ['b', 'a']);
  assert.equal(r.frame.rows[0].duration, '30s');
  assert.equal(r.frame.rows[0].process, 'com.aquascope.app');
  assert.equal(r.frame.downloadTotal, 100);
  const capped = m.applyConnectionsFrame([], snapshot([older, newer]), NOW, 1);
  assert.equal(capped.frame.rows.length, 1);
});

test('single-connection delta upserts without dropping the rest', () => {
  const first = m.applyConnectionsFrame([], snapshot([conn('a')]), NOW, 200).frame.rows;
  const delta = JSON.stringify({ id: 'c', metadata: { network: 'udp', type: 'Tun', host: 'dns.test' }, start: '2026-12-17T08:59:45Z' });
  const r = m.applyConnectionsFrame(first, delta, NOW, 200);
  assert.equal(r.ok, true);
  assert.equal(r.frame.isSnapshot, false);
  assert.deepEqual(r.frame.rows.map(row => row.id), ['c', 'a']);
});

test('garbage or unknown frames keep the previous list untouched', () => {
  const bad = m.applyConnectionsFrame([], 'not json', NOW, 200);
  assert.equal(bad.ok, false);
  assert.equal(bad.frame, null);
  const unknown = m.applyConnectionsFrame([], JSON.stringify({ foo: 1 }), NOW, 200);
  assert.equal(unknown.ok, false);
  assert.match(unknown.error, /未知/);
});

test('maskSensitiveText hides tokens and cookies', () => {
  assert.equal(m.maskSensitiveText('Authorization: Bearer abc123'), 'Authorization: ***');
  assert.equal(m.maskSensitiveText('Cookie: a=1; b=2'), 'Cookie: ***');
  assert.equal(m.maskSensitiveText('GET /x?token=supersecret&a=1'), 'GET /x?token=***&a=1');
  assert.equal(m.maskSensitiveText('plain text'), 'plain text');
});

test('toRow masks credential material in display fields', () => {
  const rows = m.applyConnectionsFrame([], snapshot([
    conn('leak', { metadata: { network: 'tcp', type: 'Tun', sourceIP: '1.2.3.4', destinationIP: '5.6.7.8', host: 'x.com?token=supersecretvalue', process: 'app secret=abcdefgh1234' }, rule: 'Cookie: session=abc', chains: ['DIRECT', 'Authorization: Bearer leaked'] }),
  ]), NOW, 200).frame.rows;
  assert.ok(rows[0].host.includes('token=***'), 'host token masked: ' + rows[0].host);
  assert.ok(!rows[0].host.includes('supersecretvalue'), 'raw token absent from host');
  assert.ok(rows[0].process.includes('secret=***'), 'process secret masked: ' + rows[0].process);
  assert.ok(!rows[0].process.includes('abcdefgh1234'), 'raw secret absent from process');
  assert.equal(rows[0].rule, 'Cookie: ***');
  assert.ok(rows[0].chains.includes('Authorization: ***'), 'chain auth masked: ' + rows[0].chains);
  assert.ok(!rows[0].chains.includes('Bearer leaked'), 'raw bearer absent from chains');
});

test('removeConnection drops only the closed id', () => {
  const rows = [
    { id: 'a', network: 'tcp', type: 'Tun', host: 'a', sourceIp: '1', destinationIp: '2', process: 'x', upload: 0, download: 0, startedAt: '', duration: '—', chains: '—', rule: '—' },
    { id: 'b', network: 'tcp', type: 'Tun', host: 'b', sourceIp: '1', destinationIp: '2', process: 'x', upload: 0, download: 0, startedAt: '', duration: '—', chains: '—', rule: '—' },
  ];
  assert.deepEqual(m.removeConnection(rows, 'a').map(row => row.id), ['b']);
});

test('filters rows case-insensitively across display fields', () => {
  const rows = m.applyConnectionsFrame([], snapshot([
    conn('a'),
    conn('b', { metadata: { network: 'udp', type: 'Tun', sourceIP: '172.19.0.2', destinationIP: '9.9.9.9', host: '', process: 'com.tencent.mm' } }),
  ]), NOW, 200).frame.rows;
  assert.equal(m.filterRows(rows, '').length, 2);
  assert.equal(m.filterRows(rows, 'EXAMPLE-A').length, 1);
  assert.equal(m.filterRows(rows, 'tencent').length, 1);
  assert.equal(m.filterRows(rows, '9.9.9.9').length, 1);
  assert.equal(m.filterRows(rows, 'udp').length, 1);
  assert.equal(m.filterRows(rows, 'no-such-row').length, 0);
});

test('filterRows matches the connection type', () => {
  const rows = m.applyConnectionsFrame([], snapshot([
    conn('a'),
    conn('b', { metadata: { network: 'udp', type: 'HTTP', sourceIP: '172.19.0.2', destinationIP: '9.9.9.9', host: '', process: 'com.tencent.mm' } }),
  ]), NOW, 200).frame.rows;
  assert.deepEqual(m.filterRows(rows, 'tun').map(row => row.id), ['a']);
  assert.deepEqual(m.filterRows(rows, 'http').map(row => row.id), ['b']);
});

test('csv export quotes separators and doubles quotes', () => {
  assert.equal(m.connectionCsvHeader(), 'time,host,type,network,source,destination,process,rule,chain,upload,download');
  const rows = m.applyConnectionsFrame([], snapshot([
    conn('a', { metadata: { network: 'tcp', type: 'Tun', sourceIP: '1.2.3.4', destinationIP: '5.6.7.8', host: 'a,b"c.com', process: 'p' } }),
  ]), NOW, 200).frame.rows;
  const line = m.toCsvLine(rows[0]);
  assert.ok(line.startsWith('2026-12-17T08:59:00Z,'));
  assert.ok(line.includes('"a,b""c.com"'));
  assert.ok(line.includes(',DIRECT,'));
});

test('5000-connection snapshot stays bounded and fast across repeated frames', () => {
  const list = [];
  for (let i = 0; i < 5000; i++) {
    list.push(conn('id-' + i, { start: new Date(NOW - i * 1000).toISOString() }));
  }
  const started = performance.now();
  let result = m.applyConnectionsFrame([], snapshot(list), NOW, 200);
  const elapsed = performance.now() - started;
  assert.equal(result.ok, true);
  assert.equal(result.frame.rows.length, 200);
  assert.ok(elapsed < 1500, 'snapshot parse took ' + elapsed.toFixed(1) + 'ms');
  for (let round = 0; round < 20; round++) {
    result = m.applyConnectionsFrame(result.frame.rows, snapshot(list), NOW, 200);
  }
  assert.equal(result.frame.rows.length, 200);
  assert.equal(m.filterRows(result.frame.rows, 'EXAMPLE-ID-120.COM').length, 1);
  assert.equal(m.maskSensitiveText('Authorization: Bearer leaked'), 'Authorization: ***');
});

test('the idle kernel frame (connections: null) is an empty snapshot', () => {
  // Real v1.19.35 payload while no connection is open, seen in
  // mihomo/tools/verify-connections-reconnect-host.cjs.
  const idle = JSON.stringify({ downloadTotal: 0, uploadTotal: 0, connections: null, memory: 0 });
  const r = m.applyConnectionsFrame([{ id: 'stale' }], idle, NOW, 200);
  assert.equal(r.ok, true);
  assert.equal(r.error, '');
  assert.equal(r.frame.isSnapshot, true);
  assert.deepEqual(r.frame.rows, []);
  assert.equal(r.frame.downloadTotal, 0);
  assert.equal(r.frame.uploadTotal, 0);
  assert.equal(r.frame.memory, 0);
});

test('null totals and null row fields never throw', () => {
  const frame = JSON.stringify({
    downloadTotal: null,
    uploadTotal: null,
    memory: null,
    connections: [conn('a', {
      metadata: {
        network: null, type: null, sourceIP: null, destinationIP: null,
        host: null, process: null, processPath: null,
      },
      upload: null, download: null, start: null, chains: null, rule: null,
    })],
  });
  const r = m.applyConnectionsFrame([], frame, NOW, 200);
  assert.equal(r.ok, true);
  const row = r.frame.rows[0];
  assert.equal(r.frame.downloadTotal, 0);
  assert.equal(r.frame.uploadTotal, 0);
  assert.equal(r.frame.memory, 0);
  assert.equal(row.network, '—');
  assert.equal(row.type, '—');
  assert.equal(row.host, '—');
  assert.equal(row.sourceIp, '—');
  assert.equal(row.destinationIp, '—');
  assert.equal(row.process, '—');
  assert.equal(row.chains, '—');
  assert.equal(row.rule, '—');
  assert.equal(row.upload, 0);
  assert.equal(row.download, 0);
  assert.equal(row.startedAt, '');
  assert.equal(row.duration, '—');
});

test('a connection without metadata still renders', () => {
  const frame = JSON.stringify({
    connections: [{
      id: 'a', metadata: null, upload: 1, download: 2,
      start: '2026-12-17T08:59:00Z', chains: ['DIRECT'], rule: 'MATCH',
    }],
  });
  const r = m.applyConnectionsFrame([], frame, NOW, 200);
  assert.equal(r.ok, true);
  assert.equal(r.frame.rows.length, 1);
  assert.equal(r.frame.rows[0].network, '—');
  assert.equal(r.frame.rows[0].host, '—');
  assert.equal(r.frame.rows[0].process, '—');
  assert.equal(r.frame.rows[0].chains, 'DIRECT');
});

test('non-array connections and metadata-less deltas are rejected', () => {
  const previous = m.applyConnectionsFrame([], snapshot([conn('a')]), NOW, 200).frame.rows;
  for (const json of [
    JSON.stringify({ connections: {} }),
    JSON.stringify({ connections: 'x' }),
    JSON.stringify({ connections: 5 }),
    JSON.stringify({ id: 'a', metadata: null }),
    JSON.stringify({ id: null, metadata: { network: 'tcp', type: 'Tun' } }),
  ]) {
    let r;
    assert.doesNotThrow(() => {
      r = m.applyConnectionsFrame(previous, json, NOW, 200);
    }, json);
    assert.equal(r.ok, false, json);
    assert.equal(r.error, '未知帧结构', json);
    assert.equal(r.frame, null, json);
  }
  assert.equal(previous.length, 1, 'the previous list survives a rejected frame');
});

test('hostile snapshot elements never throw and never invent a row', () => {
  const previous = m.applyConnectionsFrame([], snapshot([conn('a')]), NOW, 200).frame.rows;
  for (const json of [
    JSON.stringify({ connections: [null] }),
    JSON.stringify({ connections: [1] }),
    JSON.stringify({ connections: ['x'] }),
    JSON.stringify({ connections: [[]] }),
  ]) {
    let r;
    assert.doesNotThrow(() => {
      r = m.applyConnectionsFrame(previous, json, NOW, 200);
    }, json);
    if (r.ok) {
      assert.deepEqual(r.frame.rows, [], json);
    } else {
      assert.equal(r.frame, null, json);
    }
  }
});

test('a row whose chains field is not an array fails the frame instead of throwing', () => {
  const previous = m.applyConnectionsFrame([], snapshot([conn('a')]), NOW, 200).frame.rows;
  const json = JSON.stringify({
    connections: [{ id: 'b', metadata: { network: 'tcp', type: 'Tun' }, chains: 'DIRECT' }],
  });
  let r;
  assert.doesNotThrow(() => {
    r = m.applyConnectionsFrame(previous, json, NOW, 200);
  });
  assert.equal(r.ok, false);
  assert.equal(r.error, '帧处理失败');
  assert.equal(r.frame, null);
});
