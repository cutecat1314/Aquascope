// Allow-list file and live host-list update (`MitmAllowFile.ets`, MITM T3.3):
//   - the proxy follows the file, so it is written as a temporary file and moved
//     into place, never left half-written;
//   - with a tunnel running the order is file -> kernel routes -> stored list, and
//     a failure after the file puts the previous list back (routes included);
//   - without a tunnel only the file and the stored list change;
//   - the proxy starts in file mode when the file can be written, and with the
//     plain list otherwise.
// Run with: node --test test/ohos_mihomo_mitm_allow_file_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const files = new Map();
const handles = [];
let failOpen = false;
let failMove = false;
f.stubs['@ohos.file.fs'].default = {
  OpenMode: { READ_WRITE: 2, CREATE: 8, TRUNC: 16 },
  accessSync: p => files.has(p),
  readTextSync: p => files.get(p),
  openSync: p => {
    if (failOpen) throw new Error('disk full');
    const file = { fd: handles.length + 3, path: p };
    handles.push(file);
    if (!files.has(p)) files.set(p, '');
    return file;
  },
  writeSync: (fd, text) => {
    const file = handles.find(h => h.fd === fd);
    files.set(file.path, text);
    return text.length;
  },
  closeSync: () => {},
  moveFileSync: (from, to) => {
    if (failMove) throw new Error('rename failed');
    if (!files.has(from)) throw new Error('ENOENT');
    files.set(to, files.get(from));
    files.delete(from);
  },
};
const mod = f.load('MitmAllowFile', path.join(ROOT, 'mihomo/app/ets/data'));
const api = f.load('MitmApi', path.join(ROOT, 'mihomo/app/ets/data'));

function harness(opts = {}) {
  const log = [];
  const deps = {
    io: {
      readText: () => '',
      writeText: (_p, text) => {
        if (opts.writeFails) throw new Error('disk full');
        log.push(['file', text.trim().split('\n').filter(Boolean)]);
      },
      replace: () => log.push(['replace']),
    },
    path: '/app/files/mihomo/mitm/allow.txt',
    tunnelRunning: !!opts.tunnel,
    applyRoutes: async hosts => {
      log.push(['routes', hosts]);
      if (opts.routesThrow) throw new Error('controller gone');
      return { ok: !opts.routesFail, error: opts.routesFail ? 'HTTP 400 unsupported rule type' : '' };
    },
    persist: async hosts => {
      log.push(['persist', hosts]);
      if (opts.persistFails) throw new Error('prefs locked');
    },
  };
  return { log, deps };
}

test('allowListText and readAllowList round-trip through the page parser', () => {
  assert.equal(mod.allowListText([]), '');
  assert.equal(mod.allowListText(['a.example']), 'a.example\n');
  assert.equal(mod.allowListText(['a.example', '*.b.example']), 'a.example\n*.b.example\n');
  const io = { readText: () => ' A.Example,\n*.b.example;C.example  a.example\n', writeText() {}, replace() {} };
  assert.deepEqual(mod.readAllowList(io, '/x'), ['a.example', '*.b.example', 'c.example']);
  assert.deepEqual(mod.readAllowList({ readText: () => '' }, '/x'), []);
  assert.deepEqual(mod.readAllowList({ readText: () => '  \n\t' }, '/x'), []);
});

test('writeAllowList writes the temporary file first and then moves it into place', () => {
  files.clear();
  const io = new mod.DeviceAllowListIo();
  const target = '/app/files/mihomo/mitm/allow.txt';
  assert.equal(io.readText(target), '');
  mod.writeAllowList(io, target, ['a.example', 'b.example']);
  assert.equal(files.get(target), 'a.example\nb.example\n');
  assert.equal(files.has(`${target}.tmp`), false, 'the temporary file must be gone after the move');
  assert.deepEqual(mod.readAllowList(io, target), ['a.example', 'b.example']);

  // An emptied list is an empty file, which the proxy reads as "no host".
  mod.writeAllowList(io, target, []);
  assert.equal(files.get(target), '');
});

test('a failed move leaves the previous list in place and reports the error', () => {
  files.clear();
  const target = '/app/files/mihomo/mitm/allow.txt';
  files.set(target, 'old.example\n');
  failMove = true;
  try {
    assert.throws(() => mod.writeAllowList(new mod.DeviceAllowListIo(), target, ['new.example']), /rename failed/);
  } finally {
    failMove = false;
  }
  assert.equal(files.get(target), 'old.example\n');
});

test('buildConfig takes the list from the file and startProxyWithAllowList writes it', () => {
  const allowFile = api.allowListPath('C:/files');
  assert.equal(allowFile, 'C:/files/mihomo/mitm/allow.txt');
  const cfg = api.buildConfig('C:/files', [], true, '', allowFile);
  assert.deepEqual(cfg.allowHosts, []);
  assert.equal(cfg.allowHostsFile, allowFile);

  files.clear();
  const napi = f.stubs['libmihomo_mitm_napi.so'].default;
  const saved = napi.start;
  const sent = [];
  napi.start = text => { sent.push(JSON.parse(text)); return { ok: true, value: '{"running":true}' }; };
  try {
    const result = api.startProxyWithAllowList('C:/files', ['a.example'], true, 'http://127.0.0.1:7890');
    assert.equal(result.ok, true);
    assert.equal(sent.length, 1);
    assert.deepEqual(sent[0].allowHosts, []);
    assert.equal(sent[0].allowHostsFile, allowFile);
    assert.equal(sent[0].upstream, 'http://127.0.0.1:7890');
    assert.equal(files.get(allowFile), 'a.example\n');

    // Without a writable file the proxy still starts, with the plain list.
    failOpen = true;
    api.startProxyWithAllowList('C:/files', ['b.example'], true, '');
    assert.deepEqual(sent[1].allowHosts, ['b.example']);
    assert.equal(Object.prototype.hasOwnProperty.call(sent[1], 'allowHostsFile'), false);
  } finally {
    failOpen = false;
    napi.start = saved;
  }
});

test('without a tunnel the file and the stored list change, routes are not touched', async () => {
  const { log, deps } = harness({});
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.deepEqual(log, [
    ['file', ['new.example']], ['replace'], ['persist', ['new.example']],
  ]);
  assert.equal(result.ok, true);
  assert.equal(result.deferred, true);
  assert.equal(result.routesApplied, false);
  assert.equal(result.rolledBack, false);
});

test('with a tunnel the order is file, kernel routes, stored list', async () => {
  const { log, deps } = harness({ tunnel: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example', '*.wild.example']);
  assert.deepEqual(log, [
    ['file', ['new.example', '*.wild.example']], ['replace'],
    ['routes', ['new.example', '*.wild.example']],
    ['persist', ['new.example', '*.wild.example']],
  ]);
  assert.equal(result.ok, true);
  assert.equal(result.routesApplied, true);
  assert.equal(result.deferred, false);
});

test('a rejected kernel candidate rolls the file back and stores nothing', async () => {
  const { log, deps } = harness({ tunnel: true, routesFail: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.deepEqual(log, [
    ['file', ['new.example']], ['replace'],
    ['routes', ['new.example']],
    ['file', ['old.example']], ['replace'],
  ]);
  assert.equal(result.ok, false);
  assert.equal(result.routesApplied, false);
  assert.equal(result.rolledBack, true);
  assert.match(result.error, /HTTP 400/);
  assert.match(mod.describeAllowListUpdate(result, ['new.example']), /已恢复原名单/);
});

test('a routes call that throws is a failure with a rollback, not a crash', async () => {
  const { log, deps } = harness({ tunnel: true, routesThrow: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.equal(result.ok, false);
  assert.equal(result.rolledBack, true);
  assert.match(result.error, /controller gone/);
  assert.deepEqual(log[log.length - 2], ['file', ['old.example']]);
  assert.equal(log.some(entry => entry[0] === 'persist'), false);
});

test('a failed store after the routes were applied puts routes and file back', async () => {
  const { log, deps } = harness({ tunnel: true, persistFails: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.deepEqual(log, [
    ['file', ['new.example']], ['replace'],
    ['routes', ['new.example']],
    ['persist', ['new.example']],
    ['routes', ['old.example']],
    ['file', ['old.example']], ['replace'],
  ]);
  assert.equal(result.ok, false);
  assert.equal(result.rolledBack, true);
  assert.match(result.error, /prefs locked/);
});

test('a failed store without a tunnel only restores the file', async () => {
  const { log, deps } = harness({ persistFails: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.deepEqual(log, [
    ['file', ['new.example']], ['replace'],
    ['persist', ['new.example']],
    ['file', ['old.example']], ['replace'],
  ]);
  assert.equal(result.ok, false);
  assert.equal(result.rolledBack, true);
});

test('a file that cannot be written changes nothing else', async () => {
  const { log, deps } = harness({ tunnel: true, writeFails: true });
  const result = await mod.updateAllowList(deps, ['old.example'], ['new.example']);
  assert.deepEqual(log, []);
  assert.equal(result.ok, false);
  assert.equal(result.rolledBack, false);
  assert.match(result.error, /disk full/);
  const text = mod.describeAllowListUpdate(result, ['new.example']);
  assert.match(text, /名单未更新/);
  assert.doesNotMatch(text, /未能恢复/, 'nothing was changed, so nothing had to be restored');
});

test('describeAllowListUpdate names the two successful shapes', async () => {
  const live = await mod.updateAllowList(harness({ tunnel: true }).deps, ['a.example'], ['b.example']);
  assert.match(mod.describeAllowListUpdate(live, ['b.example']), /热更新.*无需重启 VPN/);
  const stored = await mod.updateAllowList(harness({}).deps, ['a.example'], ['b.example']);
  assert.match(mod.describeAllowListUpdate(stored, ['b.example']), /已保存.*下次启动 VPN 生效/);
});

test('sameHosts is order sensitive and element wise', () => {
  assert.equal(mod.sameHosts([], []), true);
  assert.equal(mod.sameHosts(['a', 'b'], ['a', 'b']), true);
  assert.equal(mod.sameHosts(['a'], ['a', 'a']), false);
  assert.equal(mod.sameHosts(['a', 'b'], ['b', 'a']), false);
});
