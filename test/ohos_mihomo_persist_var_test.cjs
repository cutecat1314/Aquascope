// Literal variable persistence contract: named-group extraction, exact JSON,
// and the one-line format error. No cookie validity or transformation is tested
// because the feature deliberately does neither.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const store = f.load('PersistVarStore', path.join(ROOT, 'mihomo/app/ets/data'));

function memIo() {
  const files = new Map();
  const dirs = new Set();
  return {
    files,
    dirs,
    exists: p => files.has(p),
    ensureDir: p => { dirs.add(p); },
    writeText: (p, text) => { files.set(p, text); },
    readText: p => files.get(p) ?? '',
    list: p => {
      const prefix = `${p}/`;
      const names = [];
      for (const key of files.keys()) {
        if (!key.startsWith(prefix)) {
          continue;
        }
        const rest = key.slice(prefix.length);
        if (!rest.includes('/')) {
          names.push(rest);
        }
      }
      return names;
    }
  };
}

test('persist-variable expression is the literal requested named-group regex', () => {
  assert.equal(store.PERSIST_VAR_PATTERN,
    '^(?<name>\\w+)=(?<value>pt_key=[^;]+;pt_pin=[^;]+;)$');
  assert.equal(store.PERSIST_VAR_FORMAT_ERROR,
    '格式错误，要求：变量名=pt_key=xxx;pt_pin=xxx;');
});

test('persist-variable parses only the requested name=pt_key;pt_pin form', () => {
  const parsed = store.parsePersistVar('jd=pt_key=abc;pt_pin=def;');
  assert.equal(parsed.ok, true);
  assert.deepEqual(parsed.value, { varName: 'jd', varValue: 'pt_key=abc;pt_pin=def;' });
  assert.equal(parsed.text, '{"varName":"jd","varValue":"pt_key=abc;pt_pin=def;"}');

  // The parser does not validate cookie content: an equals sign is just data.
  const unusual = store.parsePersistVar('acct_1=pt_key=a=b;pt_pin=c=d;');
  assert.equal(unusual.ok, true);
  assert.equal(unusual.value.varValue, 'pt_key=a=b;pt_pin=c=d;');
});

test('persist-variable returns the exact format error without touching storage', () => {
  const invalid = [
    '',
    'pt_key=abc;pt_pin=def;',
    'jd=pt_key=abc;',
    'jd=pt_pin=def;pt_key=abc;',
    'jd=pt_key=;pt_pin=def;',
    'jd=pt_key=abc;pt_pin=;',
    'jd=pt_key=abc;pt_pin=def;extra',
    ' jd=pt_key=abc;pt_pin=def;',
    'jd=pt_key=abc;pt_pin=def'
  ];
  for (const input of invalid) {
    const io = memIo();
    const result = store.savePersistVarWith(io, '/files', input);
    assert.equal(result.ok, false, input);
    assert.equal(result.text, store.PERSIST_VAR_FORMAT_ERROR, input);
    assert.equal(result.path, '', input);
    assert.equal(io.files.size, 0, input);
  }
});

test('persist-variable writes exactly one requested JSON document per name', () => {
  const io = memIo();
  const first = store.savePersistVarWith(io, '/files', 'jd=pt_key=abc;pt_pin=def;');
  assert.equal(first.ok, true);
  assert.equal(first.path,
    '/files/mihomo/mitm/capture/persist/vars/jd.json');
  assert.equal(io.files.get(first.path),
    '{"varName":"jd","varValue":"pt_key=abc;pt_pin=def;"}');
  assert.equal(io.files.size, 1);

  const second = store.savePersistVarWith(io, '/files', 'jd=pt_key=new;pt_pin=newpin;');
  assert.equal(second.ok, true);
  assert.equal(io.files.get(first.path),
    '{"varName":"jd","varValue":"pt_key=new;pt_pin=newpin;"}');
  assert.equal(io.files.size, 1);
});

test('persist-variable lists valid documents and ignores malformed and non-json files', () => {
  const io = memIo();
  store.savePersistVarWith(io, '/files', 'zeta=pt_key=z;pt_pin=pz;');
  store.savePersistVarWith(io, '/files', 'alpha=pt_key=a;pt_pin=pa;');
  const root = store.persistVarRoot('/files');
  io.files.set(`${root}/broken.json`, '{bad json');
  io.files.set(`${root}/notes.txt`, 'ignored');

  const rows = store.loadPersistVarsWith(io, '/files');
  assert.deepEqual(rows.map(row => row.varName), ['alpha', 'zeta']);
  assert.deepEqual(rows[0], { varName: 'alpha', varValue: 'pt_key=a;pt_pin=pa;' });
  assert.deepEqual(rows[1], { varName: 'zeta', varValue: 'pt_key=z;pt_pin=pz;' });
});

test('data persistence is merged into the archive page and settings entry', () => {
  const page = fs.readFileSync(
    path.join(ROOT, 'mihomo/app/ets/pages/MihomoArchive.ets'), 'utf8');
  assert.match(page, /TextInput/);
  assert.match(page, /savePersistVar\(ctx\.filesDir, this\.input\)/);
  assert.match(page, /只做正则提取/);
  assert.match(page, /抓包归档/);

  const routes = JSON.parse(fs.readFileSync(
    path.join(ROOT, 'ohos/entry/src/main/resources/base/profile/main_pages.json'), 'utf8'));
  assert.ok(routes.src.includes('mihomo/pages/MihomoArchive'));
  assert.equal(routes.src.includes('mihomo/pages/MihomoDataVars'), false);

  const home = fs.readFileSync(
    path.join(ROOT, 'mihomo/app/ets/pages/MihomoConfigHome.ets'), 'utf8');
  assert.doesNotMatch(home, /数据持久化|MihomoDataVars/);

  const hub = fs.readFileSync(
    path.join(ROOT, 'ohos/entry/src/main/ets/nativeui/NativeFeatureHub.ets'), 'utf8');
  assert.match(hub, /数据持久化/);
  assert.match(hub, /mihomo\/pages\/MihomoArchive/);
});
