const fs = require('node:fs');
const assert = require('node:assert/strict');
const { fixture } = require('./ohos_runtime.cjs');
const f = fixture();
const { NativeUiStore } = f.load('../nativeui/NativeUiStore');
NativeUiStore.initialize();
NativeUiStore.apply(fs.readFileSync(process.argv[2], 'utf8'));
const rows = f.storage.get('nativeUiItems');
assert.equal(f.storage.get('nativeUiHome'), true);
assert.equal(f.storage.get('nativeUiRunning'), true);
assert.equal(rows.length, 1);
assert.equal(rows[0].status, 200);
assert.equal(rows[0].path, '/plain?index=0');
if (process.argv[3]) {
  const { NativeDetailCodec } = f.load('../nativeui/NativeDetailModels');
  const data = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
  const meta = NativeDetailCodec.meta(data.meta, data.query);
  assert.equal(meta.status, 200);
  assert.deepEqual(meta.headers.filter(h => h.name.toLowerCase() === 'set-cookie').map(h => h.value),
    ['session=one; Path=/', 'theme=two; Path=/']);
  const body = NativeDetailCodec.body(data.body, data.query);
  assert.equal(body.text, 'ohos-chain:/plain:');
  assert.equal(body.next, body.total);
  assert.equal(body.available, true);
  assert.equal(NativeDetailCodec.frames(data.frames, data.query).total, 0);
}
process.stdout.write(JSON.stringify({ count: rows.length, status: rows[0].status, path: rows[0].path }));
