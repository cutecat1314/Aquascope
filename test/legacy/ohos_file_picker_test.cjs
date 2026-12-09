// Code-only tests of document URI import using the real HarmonyOS bridge.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL, fileURLToPath } = require('node:url');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

function filesFixture(t, names) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'aquascope-ohos-document-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const inputs = names.map((name, index) => {
    const folder = path.join(home, `source${index}`);
    fs.mkdirSync(folder);
    const file = path.join(folder, name);
    fs.writeFileSync(file, Buffer.from([index, 0, 255, 128]));
    return pathToFileURL(file).href;
  });
  const f = fixture();
  let selectedOptions;
  let opened = 0;
  let closed = 0;
  const io = f.fileIo;
  Object.assign(io, {
    OpenMode: { READ_ONLY: 0 },
    mkdirSync: (folder, recursive = false) => fs.mkdirSync(folder, { recursive }),
    openSync: uri => { opened++; return { fd: fs.openSync(fileURLToPath(uri), 'r') }; },
    closeSync: file => { closed++; fs.closeSync(file.fd); },
    copyFile: async (fd, destination) => fs.promises.writeFile(destination, fs.readFileSync(fd)),
    statSync: file => fs.statSync(file),
    rmdirSync: folder => {
      assert.ok(path.resolve(folder).startsWith(path.resolve(home) + path.sep));
      fs.rmSync(folder, { recursive: true });
    },
  });
  f.stubs['@kit.CoreFileKit'].picker = {
    DocumentSelectOptions: class {},
    DocumentViewPicker: class {
      async select(options) { selectedOptions = options; return inputs; }
    },
  };
  f.stubs['@kit.CoreFileKit'].fileUri = {
    FileUri: class { constructor(uri) { this.name = path.basename(fileURLToPath(uri)); } },
  };
  const { default: EntryAbility } = f.load('../entryability/EntryAbility');
  const ability = new EntryAbility();
  ability.context = { filesDir: home };
  async function pick(args = {}) {
    let result;
    let error;
    await ability.pickFiles({ argument: name => args[name] ?? null }, {
      success: value => { result = value; },
      error: (code, message) => { error = { code, message }; },
    });
    return { result, error };
  }
  return { home, f, io, pick, options: () => selectedOptions, counts: () => ({ opened, closed }) };
}

test('HarmonyOS imports binary document URIs into durable application files', async t => {
  const f = filesFixture(t, ['用户证书.P12']);
  const { result, error } = await f.pick({ multiple: false, allowedExtensions: ['p12', 'pfx'] });
  assert.equal(error, undefined);
  assert.equal(result[0].name, '用户证书.P12');
  assert.equal(result[0].size, 4);
  assert.ok(result[0].path.includes('/imports/'));
  assert.deepEqual(fs.readFileSync(result[0].path), Buffer.from([0, 0, 255, 128]));
  assert.deepEqual(f.counts(), { opened: 1, closed: 1 });
  assert.equal(f.options().maxSelectNumber, 1);
  assert.deepEqual(f.options().fileSuffixFilters, ['.p12,.pfx']);
});

test('HarmonyOS multi-select keeps files with the same name separate', async t => {
  const f = filesFixture(t, ['rules.json', 'rules.json']);
  const { result, error } = await f.pick({ multiple: true, allowedExtensions: ['json'] });
  assert.equal(error, undefined);
  assert.notEqual(result[0].path, result[1].path);
  assert.equal(fs.readFileSync(result[0].path)[0], 0);
  assert.equal(fs.readFileSync(result[1].path)[0], 1);
  assert.equal(f.options().maxSelectNumber, 100);
});

test('HarmonyOS cancelled document selection creates no imported files', async t => {
  const f = filesFixture(t, []);
  assert.deepEqual((await f.pick()).result, []);
  assert.equal(fs.existsSync(path.join(f.home, 'imports')), false);
  assert.deepEqual(f.counts(), { opened: 0, closed: 0 });
});

test('HarmonyOS copy failure closes the source and removes incomplete imports', async t => {
  const f = filesFixture(t, ['rules.json']);
  f.io.copyFile = async () => { throw new Error('disk full'); };
  const { result, error } = await f.pick();
  assert.equal(result, undefined);
  assert.equal(error.message, 'disk full');
  assert.deepEqual(f.counts(), { opened: 1, closed: 1 });
  assert.deepEqual(fs.readdirSync(path.join(f.home, 'imports')), []);
});

test('HarmonyOS enforces extension filters even if the system picker returns a mismatched file', async t => {
  const f = filesFixture(t, ['payload.exe']);
  const { error } = await f.pick({ allowedExtensions: ['p12'] });
  assert.match(error.message, /allowed extensions/);
  assert.deepEqual(f.counts(), { opened: 0, closed: 0 });
  assert.deepEqual(fs.readdirSync(path.join(f.home, 'imports')), []);
});
