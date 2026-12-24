// Developer entries for the MITM device acceptance (DevMihomoEntry.ets
// `mitm-*` modes). They run in the UI process, so they must work on the files
// the VPN extension's proxy writes: a mode that only asked this process's
// proxy would report nothing while the tunnel is up.
const assert = require('node:assert/strict');
const test = require('node:test');
const { fixture, tick } = require('./support/ohos_runtime.cjs');

const FILES_DIR = '/data/storage/el2/base/haps/entry/files';
const CAPTURE = `${FILES_DIR}/mihomo/mitm/capture`;

function record(id, startedAt, extra = {}) {
  return JSON.stringify(Object.assign({ id, startedAt, durationMs: 5, host: 'example.com', method: 'GET', path: '/',
    status: 200, tunneled: false, truncated: false, reqBytes: 10, respBytes: 20,
    reqHeaders: { Authorization: ['***'] }, respHeaders: {} }, extra));
}

function setup(debug = true) {
  const f = fixture();
  const logs = [];
  const files = new Map();
  const prefs = new Map();
  const requests = [];
  const handles = new Map();
  let httpOutcome = async () => ({ responseCode: 200, result: 'ok' });
  f.stubs.BuildProfile.default.DEBUG = debug;
  f.stubs['@kit.ArkData'].preferences = { getPreferences: async () => ({
    get: async (key, fallback) => (prefs.has(key) ? prefs.get(key) : fallback),
    put: async (key, value) => { prefs.set(key, value); },
    flush: async () => {},
  }) };
  f.stubs['@ohos.net.http'].default = {
    RequestMethod: { GET: 'GET' }, HttpDataType: { STRING: 0 },
    createHttp: () => ({
      request: async (url, options) => { requests.push({ url, options }); return httpOutcome(); },
      destroy() {},
    }),
  };
  f.stubs['@ohos.file.fs'] = { default: {
    OpenMode: { READ_ONLY: 0, WRITE_ONLY: 1, READ_WRITE: 2, CREATE: 8, TRUNC: 4 },
    accessSync: (p) => files.has(p),
    readTextSync: (p) => { if (!files.has(p)) throw new Error(`missing ${p}`); return files.get(p); },
    listFileSync: (dir) => [...files.keys()].filter((k) => k.startsWith(`${dir}/`)).map((k) => k.slice(dir.length + 1)),
    openSync: (p) => { const fd = handles.size + 1; handles.set(fd, p); files.set(p, ''); return { fd }; },
    writeSync: (fd, text) => { files.set(handles.get(fd), text); return text.length; },
    closeSync: () => {},
    unlinkSync: (p) => { if (!files.has(p)) throw new Error('13900002 No such file'); files.delete(p); },
  } };
  const Ability = f.load('../entryability/EntryAbility').default;
  const ability = new Ability();
  ability.context = { abilityInfo: { bundleName: 'com.aquascope.app' }, filesDir: FILES_DIR };
  const original = { info: console.info, error: console.error };
  console.info = (line) => logs.push(String(line));
  console.error = (line) => logs.push(String(line));
  const dev = async (mode, extra = {}) => {
    ability.onNewWant({ parameters: Object.assign({ mihomoDev: mode }, extra) }, {});
    for (let i = 0; i < 4; i++) await tick();
  };
  const lines = (prefix) => logs.filter((line) => line.includes(`mihomo-dev ${prefix}`));
  return { f, logs, files, prefs, requests, dev, lines, restore: () => { console.info = original.info; console.error = original.error; },
    setHttp: (outcome) => { httpOutcome = outcome; } };
}

test('a release build answers none of the MITM developer modes', async () => {
  const s = setup(false);
  try {
    await s.dev('mitm-on', { mitmHosts: 'example.com' });
    await s.dev('mitm-state');
    await s.dev('mitm-ca');
    await s.dev('mitm-probe', { mitmUrl: 'https://example.com/' });
    assert.deepEqual(s.logs, []);
    assert.equal(s.prefs.size, 0);
    assert.equal(s.requests.length, 0);
  } finally { s.restore(); }
});

test('mitm-on persists the switch and the allow-list; mitm-off keeps the hosts it is given', async () => {
  const s = setup(true);
  try {
    await s.dev('mitm-on', { mitmHosts: 'Example.com, *.api.example.org' });
    assert.equal(s.prefs.get('mitm.enabled'), 'true');
    assert.equal(s.prefs.get('mitm.allowHosts'), 'example.com, *.api.example.org');
    assert.deepEqual(s.lines('mitm-prefs enabled='), ['mihomo-dev mitm-prefs enabled=true hosts=example.com,*.api.example.org scripts=true nonce=']);
    await s.dev('mitm-off', { mitmHosts: 'example.com, *.api.example.org' });
    assert.equal(s.prefs.get('mitm.enabled'), 'false');
    assert.equal(s.prefs.get('mitm.allowHosts'), 'example.com, *.api.example.org');
  } finally { s.restore(); }
});

test('mitm-on enables capture even without a legacy host list', async () => {
  const s = setup(true);
  try {
    await s.dev('mitm-on', { mitmHosts: ' , ' });
    assert.equal(s.prefs.get('mitm.enabled'), 'true');
    assert.equal(s.prefs.get('mitm.allowHosts'), '');
    assert.deepEqual(s.lines('mitm-prefs enabled='), ['mihomo-dev mitm-prefs enabled=true hosts=none scripts=true nonce=']);
  } finally { s.restore(); }
});

test('mitm-state reports the capture directory the extension wrote and masks in its newest record', async () => {
  const s = setup(true);
  try {
    s.files.set(`${FILES_DIR}/mihomo/mitm/ca/ca.crt`, '-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n');
    s.files.set(`${CAPTURE}/1-1.json`, record('1-1', 100, { reqBodyFile: `${CAPTURE}/1-1.req`, respBodyFile: `${CAPTURE}/1-1.resp` }));
    s.files.set(`${CAPTURE}/1-1.req`, 'a=1');
    s.files.set(`${CAPTURE}/1-1.resp`, 'hello');
    s.files.set(`${CAPTURE}/2-1.json`, record('2-1', 200, { method: 'CONNECT', status: 0, error: 'client tls handshake: refused',
      reqHeaders: {}, respHeaders: {} }));
    // A legacy refusal without a stage still is not a decrypted exchange.
    s.files.set(`${CAPTURE}/3-1.json`, record('3-1', 300, { method: 'CONNECT', status: 0, tunneled: true, reqHeaders: {} }));
    await s.dev('mitm-state', { mitmHost: 'example.com' });
    const [summary] = s.lines('mitm-state ');
    assert.equal(summary, `mihomo-dev mitm-state dir=${CAPTURE} records=3 decrypted=1 refused=1 bodies=2 caExists=true nonce=`);
    const newest = s.lines('mitm-record ').join('\n');
    // The refused handshake is newer than the decrypted exchange; the record line names the newest one as it is.
    assert.match(newest, /mihomo-dev mitm-record id=2-1 host=example\.com method=CONNECT status=0 /);
    assert.match(newest, /authMasked=none/);
    assert.match(newest, /error=client tls handshake: refused/);
    await s.dev('mitm-state', { mitmHost: 'other.example' });
    assert.equal(s.lines('mitm-record ').at(-1), 'mihomo-dev mitm-record none host=other.example nonce=');
  } finally { s.restore(); }
});

test('mitm-export writes the page export document for the newest decrypted record of the host', async () => {
  const s = setup(true);
  try {
    s.files.set(`${CAPTURE}/1-1.json`, record('1-1', 100, { reqBodyFile: `${CAPTURE}/1-1.req`, respBodyFile: `${CAPTURE}/1-1.resp` }));
    s.files.set(`${CAPTURE}/1-1.req`, 'a=1');
    s.files.set(`${CAPTURE}/1-1.resp`, 'hello');
    s.files.set(`${CAPTURE}/2-1.json`, record('2-1', 200, { status: 0, error: 'client tls handshake: refused' }));
    await s.dev('mitm-export', { mitmHost: 'example.com' });
    const [line] = s.lines('mitm-export ');
    assert.match(line, /mitm-export ok=true path=.*\/mihomo\/mitm\/exports\/1-1\.json bytes=\d+ parts=\d+ error= nonce=$/);
    const parts = Number(/parts=(\d+)/.exec(line)[1]);
    assert.ok(parts > 0, 'the export document is streamed in chunks');
    const chunks = {};
    for (const raw of s.logs) {
      const m = /mihomo-dev mitm-export-part=(\d+) data=([^ ]+)/.exec(raw);
      if (m) chunks[Number(m[1])] = m[2];
    }
    let b64 = '';
    for (let i = 0; i < parts; i++) b64 += chunks[i];
    const pulled = Buffer.from(b64, 'base64').toString('utf8');
    assert.equal(pulled, s.files.get(`${FILES_DIR}/mihomo/mitm/exports/1-1.json`));
    const exported = JSON.parse(pulled);
    assert.equal(exported.record.id, '1-1');
    assert.equal(exported.requestBody, 'a=1');
    assert.equal(exported.responseBody, 'hello');
    assert.deepEqual(Object.keys(exported).sort(), ['exportedAt', 'record', 'requestBody', 'responseBody']);
  } finally { s.restore(); }
});

test('mitm-clean keeps the newest body files and reports how many it removed', async () => {
  const s = setup(true);
  try {
    for (const name of ['100-1.req', '100-1.resp', '200-1.req', '300-1.resp', '400-1.json']) s.files.set(`${CAPTURE}/${name}`, 'x');
    await s.dev('mitm-clean', { mitmKeep: '2' });
    assert.deepEqual(s.lines('mitm-clean '), ['mihomo-dev mitm-clean removed=2 keep=2 nonce=']);
    assert.equal(s.files.has(`${CAPTURE}/200-1.req`), true);
    assert.equal(s.files.has(`${CAPTURE}/300-1.resp`), true);
    assert.equal(s.files.has(`${CAPTURE}/400-1.json`), true);
    assert.equal(s.files.has(`${CAPTURE}/100-1.req`), false);
  } finally { s.restore(); }
});

test('mitm-probe issues one https GET from the app and reports the outcome without judging it', async () => {
  const s = setup(true);
  try {
    await s.dev('mitm-probe', { mitmUrl: 'https://example.com/' });
    assert.deepEqual(s.requests.map((r) => r.url), ['https://example.com/']);
    assert.equal(s.requests[0].options.method, 'GET');
    // ms is wall-clock and can be 0 or 1 under load; the log shape and the
    // non-timing fields are what the probe promises.
    assert.match(s.lines('mitm-probe ')[0], /^mihomo-dev mitm-probe url=https:\/\/example\.com\/ status=200 ms=\d+ bytes=2 error= nonce=$/);
    s.setHttp(async () => { throw new Error('CurlCode: 60, certificate verify failed'); });
    await s.dev('mitm-probe', { mitmUrl: 'https://example.com/' });
    assert.match(s.lines('mitm-probe ')[1], /status=0 .*error=CurlCode: 60, certificate verify failed/);
    const before = s.requests.length;
    await s.dev('mitm-probe', { mitmUrl: 'http://127.0.0.1:9090/version' });
    assert.equal(s.requests.length, before, 'plain http is never probed');
    assert.match(s.lines('mitm-probe ')[2], /error=only a plain https:\/\/ URL can be probed/);
  } finally { s.restore(); }
});

test('every mitm-* answer carries the nonce the caller supplied, so a stale log line cannot be mistaken for it', async () => {
  const s = setup(true);
  try {
    await s.dev('mitm-prefs', { mitmNonce: 'ab12cd34' });
    assert.equal(s.lines('mitm-prefs ').at(-1), 'mihomo-dev mitm-prefs enabled=false hosts=none scripts=true nonce=ab12cd34');
    await s.dev('mitm-prefs', { mitmNonce: 'zz99' });
    assert.equal(s.lines('mitm-prefs ').at(-1), 'mihomo-dev mitm-prefs enabled=false hosts=none scripts=true nonce=zz99');
  } finally { s.restore(); }
});

test('mitm-ca reports the missing certificate honestly and never invents a PEM', async () => {
  const s = setup(true);
  try {
    await s.dev('mitm-ca');
    assert.deepEqual(s.lines('mitm-ca '), ['mihomo-dev mitm-ca done=true parts=0 exists=false bytes=0 nonce=']);
  } finally { s.restore(); }
});

test('mitm-ca streams the sandbox ca.crt body in chunks that reassemble to the certificate', async () => {
  const s = setup(true);
  try {
    const body = 'A'.repeat(600) + 'B';
    const pem = '-----BEGIN CERTIFICATE-----\n' + body + '\n-----END CERTIFICATE-----\n';
    s.files.set(`${FILES_DIR}/mihomo/mitm/ca/ca.crt`, pem);
    await s.dev('mitm-ca');
    const final = s.lines('mitm-ca ').at(-1);
    const parts = Number(/parts=(\d+)/.exec(final)[1]);
    assert.equal(final, `mihomo-dev mitm-ca done=true parts=${parts} exists=true bytes=${body.length} nonce=`);
    assert.ok(parts >= 4, `expected chunked output, got ${parts} part(s)`);
    const chunks = {};
    for (const line of s.logs) {
      const m = /mihomo-dev mitm-ca-part=(\d+) data=([^ ]+)/.exec(line);
      if (m) chunks[Number(m[1])] = m[2];
    }
    let got = '';
    for (let i = 0; i < parts; i++) got += chunks[i];
    assert.equal(got, body);
    assert.equal(got.includes('PRIVATE KEY'), false);
  } finally { s.restore(); }
});
