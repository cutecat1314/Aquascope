// Certificate wizard for the MITM proxy (task book P3 #6): export -> trust check
// -> install guide -> remove guide -> reset. The pure logic lives in
// mihomo/app/ets/data/MitmCertState.ets; this suite pins the decisions and the
// wording, above all that nothing ever claims "trusted" without evidence.
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const state = f.load('MitmCertState', path.join(ROOT, 'mihomo/app/ets/data'));

const TEST_CA_PEM = fs.readFileSync(path.join(ROOT, 'test/fixtures/mitm-wizard-test-ca.pem'), 'utf8');
// openssl x509 -noout -fingerprint -sha256 and node:crypto agree on this value.
const TEST_CA_FP = '21d27964e68f7efe9e738d16bc5a7feacc5f8c8741b3ad5ad8fadc0503d4253f';
const OTHER_FP = 'ab'.repeat(32);

/** Digest seam backed by node:crypto, so PEM parsing is exercised for real. */
const nodeDigest = {
  base64Decode: (text) => new Uint8Array(Buffer.from(text, 'base64')),
  sha256Hex: async (bytes) => crypto.createHash('sha256').update(Buffer.from(bytes)).digest('hex')
};

/** A user certificate store whose entries and failures the test controls. */
function store(entries, { listError = null, unreadable = [] } = {}) {
  return {
    listed: 0,
    async listUserCaUris() {
      this.listed++;
      if (listError) throw listError;
      return Object.keys(entries);
    },
    async readUserCa(uri) {
      if (unreadable.includes(uri)) throw new Error('17500002');
      return entries[uri];
    }
  };
}

function entry(fingerprintSha256, stateFlag = true) {
  return { fingerprintSha256, state: stateFlag };
}

test('normalizeFingerprint lowercases and drops separators so any system format compares equal', () => {
  assert.equal(state.normalizeFingerprint('21:D2:79:64:E6:8F'), '21d27964e6 8f'.replace(' ', ''));
  assert.equal(state.normalizeFingerprint('  AB CD\nEF '), 'abcdef');
  assert.equal(state.normalizeFingerprint(''), '');
});

test('certificatePemBody returns the base64 body of a certificate and refuses keys or garbage', () => {
  const body = state.certificatePemBody(TEST_CA_PEM);
  assert.ok(body.length > 300);
  assert.doesNotMatch(body, /[^A-Za-z0-9+/=]/);
  assert.equal(state.certificatePemBody('-----BEGIN EC PRIVATE KEY-----\nMHcCAQEE\n-----END EC PRIVATE KEY-----\n'), '',
    'a private key is never treated as certificate material');
  assert.equal(state.certificatePemBody('not a pem'), '');
  assert.equal(state.certificatePemBody(TEST_CA_PEM.replace('-----BEGIN CERTIFICATE-----', 'BEGIN CERTIFICATE')), '',
    'without the PEM armor the text is not trusted');
  assert.equal(state.certificatePemBody('-----BEGIN CERTIFICATE-----\nAAAA\n-----END PRIVATE KEY-----'), '',
    'mixed armor that mentions a key is rejected');
});

test('pemFingerprint is the SHA-256 over the DER, the value the system shows for the same certificate', async () => {
  assert.equal(await state.pemFingerprint(TEST_CA_PEM, nodeDigest), TEST_CA_FP);
  assert.equal(await state.pemFingerprint('-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----', nodeDigest), '');
  assert.equal(await state.pemFingerprint('', nodeDigest), '');
});

test('checkCaTrust without a CA says so instead of reporting "not trusted"', async () => {
  const io = store({});
  const trust = await state.checkCaTrust(io, '');
  assert.equal(trust.state, state.CA_TRUST_UNKNOWN);
  assert.match(trust.reason, /尚未生成/);
  assert.equal(io.listed, 0, 'the store is not even read before a CA exists');
});

test('checkCaTrust reports unknown, never absent, when the store cannot be read', async () => {
  const denied = await state.checkCaTrust(store({}, { listError: new Error('201 Permission verification failed') }), TEST_CA_FP);
  assert.equal(denied.state, state.CA_TRUST_UNKNOWN);
  assert.match(denied.reason, /无法读取用户证书库.*201/);
  assert.equal(state.trustHeadline(denied), '无法检测证书信任状态');
});

test('checkCaTrust reports absent only when the store was read in full and holds no such CA', async () => {
  const empty = await state.checkCaTrust(store({}), TEST_CA_FP);
  assert.equal(empty.state, state.CA_TRUST_ABSENT);
  assert.equal(empty.storeSize, 0);
  const others = await state.checkCaTrust(store({ 'a': entry(OTHER_FP), 'b': entry('AB:CD') }), TEST_CA_FP);
  assert.equal(others.state, state.CA_TRUST_ABSENT);
  assert.equal(others.storeSize, 2);
});

test('checkCaTrust reports present when the fingerprint matches in any separator style', async () => {
  const colonSeparated = TEST_CA_FP.toUpperCase().match(/../g).join(':');
  const io = store({ 'user-ca-1': entry(OTHER_FP), 'user-ca-2': entry(colonSeparated) });
  const trust = await state.checkCaTrust(io, TEST_CA_FP);
  assert.equal(trust.state, state.CA_TRUST_PRESENT);
  assert.equal(trust.reason, '');
  assert.equal(state.trustHeadline(trust), '系统用户证书库中已有本 CA');
  assert.match(state.trustDetail(trust), /是否信任用户 CA 由各自决定/);
});

test('checkCaTrust reports a matching CA the system flags as disabled as its own state', async () => {
  const trust = await state.checkCaTrust(store({ 'x': entry(TEST_CA_FP, false) }), TEST_CA_FP);
  assert.equal(trust.state, state.CA_TRUST_DISABLED);
  assert.match(state.trustHeadline(trust), /未启用/);
});

test('checkCaTrust does not conclude absent while some entry could not be read', async () => {
  const io = store({ 'ok': entry(OTHER_FP), 'broken': entry(TEST_CA_FP) }, { unreadable: ['broken'] });
  const trust = await state.checkCaTrust(io, TEST_CA_FP);
  assert.equal(trust.state, state.CA_TRUST_UNKNOWN);
  assert.match(trust.reason, /1 项无法读取/);
  // ...but a match that was read is still a match.
  const found = await state.checkCaTrust(store({ 'a': entry(TEST_CA_FP), 'b': entry(OTHER_FP) }, { unreadable: ['b'] }), TEST_CA_FP);
  assert.equal(found.state, state.CA_TRUST_PRESENT);
});

test('the unknown wording never claims or denies trust', async () => {
  const trust = await state.checkCaTrust(store({}, { listError: new Error('boom') }), TEST_CA_FP);
  const text = `${state.trustHeadline(trust)} ${state.trustDetail(trust)}`;
  assert.match(text, /无法检测/);
  assert.match(text, /自行确认/);
  assert.match(text, /不会替你判定/);
  for (const word of ['已信任', '未信任', '没有本 CA']) {
    assert.ok(!text.includes(word), `unknown wording must not contain "${word}"`);
  }
});

test('install and remove guides route through system settings and say what the app cannot do', () => {
  const install = state.installGuideSteps().join('\n');
  assert.match(install, /导出 CA/);
  assert.match(install, /系统设置/);
  assert.match(install, /从存储设备安装/);
  assert.match(install, /重新检查/);
  assert.match(install, /搜索「证书」/, 'the settings path differs between system versions');
  const remove = state.removeGuideSteps().join('\n');
  assert.match(remove, /系统设置/);
  assert.match(remove, /Aquascope MITM CA/);
  assert.match(remove, /没有系统级权限/, 'the removal API needs a system_core permission');
  assert.match(remove, /重新检查/);
  for (const text of [install, remove, state.PINNING_NOTE]) {
    assert.doesNotMatch(text, /可以绕过|能够绕过|支持绕过|帮你绕过|破解|强制信任/,
      'no wording may promise to defeat certificate pinning');
  }
  assert.match(state.PINNING_NOTE, /不绕过 SSL Pinning/);
});

function memoryFiles(existing) {
  const files = new Map(existing.map((p) => [p, 'x']));
  return {
    files,
    exists: (p) => files.has(p),
    remove: (p) => { files.delete(p); }
  };
}

test('resetCaFiles deletes the private key and the certificate and reports both', () => {
  const io = memoryFiles(['/ca/ca.crt', '/ca/ca.key', '/ca/other']);
  const result = state.resetCaFiles(io, '/ca');
  assert.equal(result.ok, true);
  assert.equal(result.removedKey, true);
  assert.equal(result.removedCert, true);
  assert.deepEqual([...io.files.keys()], ['/ca/other'], 'only the CA pair is touched');
});

test('resetCaFiles with nothing to delete is a clean no-op', () => {
  const result = state.resetCaFiles(memoryFiles(['/ca/other']), '/ca');
  assert.equal(result.ok, true);
  assert.equal(result.removedKey, false);
  assert.equal(result.removedCert, false);
  assert.equal(result.error, '');
});

test('resetCaFiles stops on a failed key removal and leaves the pair intact', () => {
  const io = memoryFiles(['/ca/ca.crt', '/ca/ca.key']);
  io.remove = () => { throw new Error('13900013 permission denied'); };
  const result = state.resetCaFiles(io, '/ca');
  assert.equal(result.ok, false);
  assert.equal(result.removedKey, false);
  assert.equal(result.removedCert, false);
  assert.match(result.error, /私钥.*13900013/);
  assert.equal(io.files.size, 2);
});

test('resetCaFiles reports a half-finished reset instead of success', () => {
  const io = memoryFiles(['/ca/ca.crt', '/ca/ca.key']);
  let calls = 0;
  io.remove = (p) => {
    calls++;
    if (p.endsWith('ca.crt')) throw new Error('EIO');
    io.files.delete(p);
  };
  const result = state.resetCaFiles(io, '/ca');
  assert.equal(result.ok, false);
  assert.equal(result.removedKey, true);
  assert.equal(result.removedCert, false);
  assert.match(result.error, /证书.*EIO/);
});

test('resetCaFiles does not trust a remove that left the file behind', () => {
  const io = memoryFiles(['/ca/ca.crt', '/ca/ca.key']);
  io.remove = () => {};
  const result = state.resetCaFiles(io, '/ca');
  assert.equal(result.ok, false);
  assert.match(result.error, /仍然存在/);
});

test('resetWarning explains the consequences for the running tunnel and the installed certificate', () => {
  const running = state.resetWarning(true, true);
  assert.match(running, /私钥/);
  assert.match(running, /重启 VPN/);
  assert.match(running, /不会自动移除/);
  assert.match(running, /作废/);
  const pageOwned = state.resetWarning(false, true);
  assert.match(pageOwned, /本页启动的代理会被停止/);
  const idle = state.resetWarning(false, false);
  assert.match(idle, /下次启动抓包代理/);
  assert.doesNotMatch(idle, /重启 VPN/);
  assert.doesNotMatch(idle, /会被停止/);
});

test('caRotated tells a regenerated CA from one that was not reset', () => {
  assert.match(state.caRotated(TEST_CA_FP, OTHER_FP), /已重置/);
  assert.match(state.caRotated(TEST_CA_FP, ''), /尚未生成/);
  assert.match(state.caRotated(TEST_CA_FP, TEST_CA_FP), /相同/);
  assert.match(state.caRotated('', TEST_CA_FP), /指纹/);
});

test('caPathFor falls back to the sandbox path when no proxy is running (K22)', () => {
  assert.equal(state.caPathFor('/data/files', 'mitm/ca', '/running/ca/ca.crt'), '/running/ca/ca.crt');
  assert.equal(state.caPathFor('/data/files', 'mitm/ca', ''), '/data/files/mihomo/mitm/ca/ca.crt');
});

// ---------------------------------------------------------------------------
// The platform adapters (MitmCertStore.ets) run against SDK stubs. The module
// captures the stub objects when it is first loaded, so the stub state lives in
// closures the tests mutate instead of replacing the stub entries.
// ---------------------------------------------------------------------------
const device = (() => {
  const sdk = { uris: [], info: {}, listError: null };
  const files = new Map();
  const reads = [];
  f.stubs['@ohos.security.certManager'] = { default: {
    CertType: { CA_CERT_SYSTEM: 0 },
    CertScope: { CURRENT_USER: 1 },
    getCertificateStorePath: () => '/system/test-ca',
    getAllUserTrustedCertificates: async (scope) => {
      assert.equal(scope, 1, 'the wizard lists the current user scope');
      if (sdk.listError) throw sdk.listError;
      return { certList: sdk.uris.map(uri => ({ uri, certAlias: uri, state: true })) };
    },
    getUserTrustedCertificate: async (uri) => {
      if (!Object.hasOwn(sdk.info, uri)) throw new Error('17500002');
      return { certInfo: sdk.info[uri] };
    },
  } };
  f.stubs['@ohos.security.cryptoFramework'] = { default: {
    createMd: () => {
      const hash = crypto.createHash('sha256');
      return {
        update: async ({ data }) => { hash.update(Buffer.from(data)); },
        digest: async () => ({ data: new Uint8Array(hash.digest()) })
      };
    },
  } };
  f.stubs['@ohos.util'] = { default: { Base64Helper: class {
    decodeSync(text) { return new Uint8Array(Buffer.from(text, 'base64')); }
  } } };
  f.stubs['@ohos.file.fs'] = { default: {
    OpenMode: { READ_WRITE: 2, TRUNC: 4 },
    accessSync: (p) => files.has(p),
    readTextSync: (p) => { reads.push(p); return files.get(p); },
    unlinkSync: (p) => { if (!files.has(p)) throw new Error('13900002 No such file'); files.delete(p); },
    openSync: (p) => { const fd = handles.size + 1; handles.set(fd, p); return { fd }; },
    writeSync: (fd, text) => { written.set(handles.get(fd), text); return text.length; },
    closeSync: () => {},
  } };
  const handles = new Map();
  const written = new Map();
  const picker = {
    uris: ['file://docs/aquascope-mitm-ca.pem'],
    saves: 0,
    names: [],
  };
  f.stubs['@ohos.file.picker'] = { default: {
    DocumentSaveOptions: class { },
    DocumentViewPicker: class {
      async save(options) { picker.saves++; picker.names.push(options.newFileNames[0]); return picker.uris; }
    },
  } };
  const mod = f.load('MitmCertStore', path.join(ROOT, 'mihomo/app/ets/data'));
  const certExport = f.load('MitmCertExport', path.join(ROOT, 'mihomo/app/ets/data'));
  return { mod, certExport, sdk, files, reads, picker, written };
})();

test('DeviceCaStoreIo finds the CA in the user store through the certificate manager', async () => {
  const shown = TEST_CA_FP.toUpperCase().match(/../g).join(':');
  device.sdk.uris = ['user:/ca/0', 'user:/ca/1'];
  device.sdk.info = { 'user:/ca/0': { fingerprintSha256: OTHER_FP, state: true, uri: 'user:/ca/0' },
    'user:/ca/1': { fingerprintSha256: shown, state: true, uri: 'user:/ca/1' } };
  const trust = await state.checkCaTrust(new device.mod.DeviceCaStoreIo(), TEST_CA_FP);
  assert.equal(trust.state, state.CA_TRUST_PRESENT);
  assert.equal(trust.storeSize, 2);
});

test('DeviceCaStoreIo surfaces a permission rejection as unknown, with the error code', async () => {
  device.sdk.listError = Object.assign(new Error('BusinessError 201: Permission verification failed'), { code: 201 });
  const trust = await state.checkCaTrust(new device.mod.DeviceCaStoreIo(), TEST_CA_FP);
  device.sdk.listError = null;
  assert.equal(trust.state, state.CA_TRUST_UNKNOWN);
  assert.match(trust.reason, /201/);
});

test('an entry without details is an unreadable entry, not a silent skip', async () => {
  device.sdk.uris = ['user:/ca/only'];
  device.sdk.info = {};
  const trust = await state.checkCaTrust(new device.mod.DeviceCaStoreIo(), TEST_CA_FP);
  assert.equal(trust.state, state.CA_TRUST_UNKNOWN);
});

test('a system without the certificate listing answers unknown instead of crashing', async () => {
  const manager = f.stubs['@ohos.security.certManager'].default;
  const saved = manager.getAllUserTrustedCertificates;
  delete manager.getAllUserTrustedCertificates;
  try {
    const trust = await state.checkCaTrust(new device.mod.DeviceCaStoreIo(), TEST_CA_FP);
    assert.equal(trust.state, state.CA_TRUST_UNKNOWN);
    assert.match(trust.reason, /不支持读取用户证书库/);
  } finally {
    manager.getAllUserTrustedCertificates = saved;
  }
});

test('the platform digest reproduces the certificate fingerprint from the PEM on disk', async () => {
  device.files.set('/data/files/mihomo/mitm/ca/ca.crt', TEST_CA_PEM);
  const digest = new device.mod.PlatformCaDigestIo();
  assert.equal(await state.pemFingerprint(device.mod.readCaPem('/data/files/mihomo/mitm/ca/ca.crt'), digest), TEST_CA_FP);
  assert.equal(device.mod.readCaPem('/data/files/mihomo/mitm/ca/missing.crt'), '');
});

test('the wizard never opens the private key file', async () => {
  const dir = '/data/files/mihomo/mitm/ca';
  device.files.set(`${dir}/ca.key`, '-----BEGIN EC PRIVATE KEY-----\nSECRET\n-----END EC PRIVATE KEY-----');
  device.files.set(`${dir}/ca.crt`, TEST_CA_PEM);
  device.reads.length = 0;
  const io = new device.mod.DeviceCaFilesIo();
  assert.equal(io.exists(`${dir}/ca.key`), true, 'existence is checked without reading');
  const fingerprint = await state.pemFingerprint(device.mod.readCaPem(`${dir}/ca.crt`), new device.mod.PlatformCaDigestIo());
  const result = state.resetCaFiles(io, dir);
  assert.equal(result.ok, true);
  assert.deepEqual(device.reads, [`${dir}/ca.crt`], 'only the certificate is ever read');
  assert.equal(device.files.has(`${dir}/ca.key`), false);
  assert.equal(fingerprint, TEST_CA_FP);
});

test('exportCaToPicker hands the certificate to the picker and writes exactly the PEM', async () => {
  device.files.set('/ca/ca.crt', TEST_CA_PEM);
  const exported = await device.certExport.exportCaToPicker('/ca/ca.crt', 'aquascope-mitm-ca.pem');
  assert.equal(exported.ok, true, exported.error);
  assert.equal(exported.uri, 'file://docs/aquascope-mitm-ca.pem');
  assert.equal(device.written.get('file://docs/aquascope-mitm-ca.pem'), TEST_CA_PEM);
  assert.deepEqual(device.picker.names, ['aquascope-mitm-ca.pem']);
});

test('exportCaToPicker refuses a key, an empty file and a missing path before the picker opens (red line R3)', async () => {
  device.files.set('/ca/ca.key', '-----BEGIN EC PRIVATE KEY-----\nMHcCAQEE\n-----END EC PRIVATE KEY-----\n');
  device.files.set('/ca/empty.crt', '');
  const savesBefore = device.picker.saves;
  const key = await device.certExport.exportCaToPicker('/ca/ca.key', 'x.pem');
  assert.equal(key.ok, false);
  assert.match(key.error, /不是 CA 证书/);
  const empty = await device.certExport.exportCaToPicker('/ca/empty.crt', 'x.pem');
  assert.equal(empty.ok, false);
  const missing = await device.certExport.exportCaToPicker('', 'x.pem');
  assert.equal(missing.ok, false);
  assert.match(missing.error, /尚未生成/);
  assert.equal(device.picker.saves, savesBefore, 'the picker must not open for refused content');
  for (const uri of device.written.keys()) {
    assert.doesNotMatch(device.written.get(uri), /PRIVATE KEY/);
  }
});

test('exportCaToPicker reports a cancelled picker as not exported', async () => {
  device.picker.uris = [];
  const cancelled = await device.certExport.exportCaToPicker('/ca/ca.crt', 'aquascope-mitm-ca.pem');
  device.picker.uris = ['file://docs/aquascope-mitm-ca.pem'];
  assert.equal(cancelled.ok, false);
  assert.equal(cancelled.error, '已取消保存');
});
