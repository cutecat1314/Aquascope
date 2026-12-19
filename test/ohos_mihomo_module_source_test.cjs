const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const sha = f.load('Sha256', DATA);
const pkg = f.load('ModulePackage', DATA);
const store = f.load('ModuleStore', DATA);

const MODULES = '/data/mihomo/modules';

const WITH_SOURCE = [
  '#!name=SourceDemo',
  '#!version=1.0.0',
  '#!source=https://example.com/modules/source-demo.sgmodule',
  '#!pin=true',
  '[Rule]',
  'DOMAIN-SUFFIX,ads.example,REJECT',
  ''
].join('\n');

function memoryIo() {
  const files = new Map();
  return {
    files,
    readText(p) {
      return files.has(p) ? files.get(p) : null;
    },
    writeText(p, text) {
      files.set(p, text);
    },
    remove(p) {
      files.delete(p);
    }
  };
}

test('sha256Hex matches node:crypto across empty, ASCII, CJK, emoji and multi-block input', () => {
  const samples = [
    '',
    'abc',
    'a'.repeat(55),
    'a'.repeat(56),
    'a'.repeat(64),
    'AquaScope 模块 #!source=https://example.com/m.sgmodule',
    '中文来源地址',
    '🚀 emoji 测试',
    'x'.repeat(1000)
  ];
  for (const sample of samples) {
    const expected = crypto.createHash('sha256').update(sample, 'utf8').digest('hex');
    assert.equal(sha.sha256Hex(sample), expected, JSON.stringify(sample.slice(0, 16)));
  }
  assert.equal(sha.sha256Hex(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
  assert.equal(sha.sha256Hex('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
});

test('utf8Bytes encodes like TextEncoder, including lone surrogates', () => {
  assert.deepEqual(sha.utf8Bytes('A'), [0x41]);
  assert.deepEqual(sha.utf8Bytes('é'), [0xc3, 0xa9]);
  assert.deepEqual(sha.utf8Bytes('中'), [0xe4, 0xb8, 0xad]);
  assert.deepEqual(sha.utf8Bytes('🚀'), [0xf0, 0x9f, 0x9a, 0x80]);
  assert.deepEqual(sha.utf8Bytes('\ud83d'), [0xef, 0xbf, 0xbd]);
  assert.deepEqual(sha.utf8Bytes('\udc00'), [0xef, 0xbf, 0xbd]);
});

test('moduleSourceHash skips pasted and empty sources and trims whitespace', () => {
  const url = 'https://example.com/modules/source-demo.sgmodule';
  assert.equal(pkg.moduleSourceHash(''), '');
  assert.equal(pkg.moduleSourceHash('   '), '');
  assert.equal(pkg.moduleSourceHash('pasted'), '');
  assert.equal(pkg.moduleSourceHash(' pasted '), '');
  assert.equal(pkg.moduleSourceHash(url), sha.sha256Hex(url));
  assert.equal(pkg.moduleSourceHash(`  ${url}  `), sha.sha256Hex(url));
});

test('sourceChanged only fires when both sides hash differently', () => {
  const url = 'https://example.com/modules/source-demo.sgmodule';
  const recorded = sha.sha256Hex(url);
  assert.equal(pkg.sourceChanged('', url), false);
  assert.equal(pkg.sourceChanged(recorded, ''), false);
  assert.equal(pkg.sourceChanged(recorded, `  ${url} `), false);
  assert.equal(pkg.sourceChanged(recorded, 'https://other.example/modules/moved.sgmodule'), true);
  assert.equal(pkg.shortSourceHash(recorded), recorded.slice(0, 12));
  assert.equal(pkg.shortSourceHash(''), '');
});

test('parseModuleText records the declared #!source and #!pin', () => {
  const parsed = pkg.parseModuleText(WITH_SOURCE);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.meta.name, 'SourceDemo');
  assert.equal(parsed.declaredSource, 'https://example.com/modules/source-demo.sgmodule');
  assert.equal(parsed.declaredPin, true);

  const without = pkg.parseModuleText(WITH_SOURCE.replace('#!pin=true\n', ''));
  assert.equal(without.declaredPin, false);
  assert.equal(without.declaredSource, 'https://example.com/modules/source-demo.sgmodule');

  const lowercase = pkg.parseModuleText(WITH_SOURCE.replace('#!pin=true', '#!pin=TRUE'));
  assert.equal(lowercase.declaredPin, true);
  const off = pkg.parseModuleText(WITH_SOURCE.replace('#!pin=true', '#!pin=false'));
  assert.equal(off.declaredPin, false);
});

test('stored header carries the source hash and pin, and legacy headers still load', () => {
  const io = memoryIo();
  const url = 'https://example.com/modules/source-demo.sgmodule';
  const saved = store.saveModule(io, MODULES, WITH_SOURCE, url, true, 1, true);
  assert.equal(saved.ok, true);
  const id = saved.module.id;
  const pathOnDisk = `${MODULES}/${id}.mod`;
  const text = io.readText(pathOnDisk);
  const header = text.substring(0, text.indexOf('\n')).split('\t');
  assert.equal(header.length, 18);
  assert.equal(header[16], sha.sha256Hex(url));
  assert.equal(header[17], '1');

  const loaded = store.loadModule(io, MODULES, id);
  assert.equal(loaded.sourceHash, sha.sha256Hex(url));
  assert.equal(loaded.pinned, true);

  const rows = store.buildModuleRows(store.loadModules(io, MODULES));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].pinned, true);
  assert.equal(rows[0].sourceHash, sha.sha256Hex(url));

  assert.equal(store.setModulePinned(io, MODULES, id, false), true);
  assert.equal(store.loadModule(io, MODULES, id).pinned, false);
  assert.equal(store.setModulePinned(io, MODULES, 'missing', true), false);

  const legacyHeader = header.slice(0, 16).join('\t');
  const legacy = store.parseStoredModule(`${legacyHeader}\n${text.substring(text.indexOf('\n') + 1)}`);
  assert.equal(legacy.sourceHash, '');
  assert.equal(legacy.pinned, false);
  assert.equal(legacy.counts.arguments, 0);
});

test('pasted modules store no source hash and stay unpinned by default', () => {
  const io = memoryIo();
  const saved = store.saveModule(io, MODULES, WITH_SOURCE, 'pasted', true, 2);
  assert.equal(saved.ok, true);
  const loaded = store.loadModule(io, MODULES, saved.module.id);
  assert.equal(loaded.sourceHash, '');
  assert.equal(loaded.pinned, false);
});
