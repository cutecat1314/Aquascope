const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { fixture } = require('./support/ohos_runtime.cjs');

function processes(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'aquascope-vpn-ipc-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  function process() {
    // Each fixture has a separate module cache and therefore separate static
    // fields, like EntryAbility and the real device's :vpn process.
    const f = fixture();
    Object.assign(f.fileIo, {
      OpenMode: { CREATE: 1, READ_WRITE: 2, TRUNC: 4 },
      readTextSync: name => fs.readFileSync(name, 'utf8'),
      openSync: name => ({ fd: fs.openSync(name, 'w') }),
      closeSync: file => fs.closeSync(file.fd),
      writeSync: (fd, data) => fs.writeSync(fd, Buffer.from(data)),
      renameSync: (from, to) => fs.renameSync(from, to),
    });
    f.state.initialize(directory);
    return f;
  }
  return { directory, process };
}

test('HarmonyOS separate UI and VPN processes exchange confirmed TUN state', t => {
  const p = processes(t);
  const ui = p.process();
  const token = ui.state.beginStart();
  const vpn = p.process();
  assert.equal(vpn.state.adoptStart(token), true);
  assert.equal(vpn.state.started(token), true);
  assert.equal(ui.state.running, false, 'static fields must not be assumed shared');
  ui.state.refresh();
  assert.equal(ui.state.running, true);
  vpn.state.stopped(token, 'TUN read failed');
  ui.state.refresh();
  assert.equal(ui.state.running, false);
  assert.equal(ui.state.error, 'TUN read failed');
});

test('HarmonyOS cancellation is authoritative across process boundaries', t => {
  const p = processes(t);
  const ui = p.process();
  const token = ui.state.beginStart();
  const vpn = p.process();
  vpn.state.adoptStart(token);
  ui.state.cancelStart();
  assert.equal(vpn.state.started(token), false);
  vpn.state.stopped(token, 'old request cancelled');
  ui.state.refresh();
  assert.equal(ui.state.running, false);
  assert.equal(ui.state.error, '');
  assert.notEqual(ui.state.token, token);
});

test('HarmonyOS old status writes cannot overwrite a newer command or running state', t => {
  const p = processes(t);
  const ui = p.process();
  const oldToken = ui.state.beginStart();
  const oldVpn = p.process();
  oldVpn.state.adoptStart(oldToken);
  const token = ui.state.beginStart();
  const vpn = p.process();
  vpn.state.adoptStart(token);
  vpn.state.started(token);
  oldVpn.state.stopped(oldToken, 'late old process teardown');
  ui.state.refresh();
  assert.equal(ui.state.token, token);
  assert.equal(ui.state.running, true);
});

test('HarmonyOS a recreated UI process reads the existing extension state and allocates a fresh token', t => {
  const p = processes(t);
  const ui = p.process();
  const token = ui.state.beginStart();
  const vpn = p.process();
  vpn.state.adoptStart(token);
  vpn.state.started(token);
  const newUi = p.process();
  assert.equal(newUi.state.running, true);
  assert.ok(newUi.state.beginStart() > token);
});

test('HarmonyOS status files handle partial writes, Unicode errors and malformed records', t => {
  const p = processes(t);
  const ui = p.process();
  const token = ui.state.beginStart();
  const vpn = p.process();
  vpn.fileIo.writeSync = (fd, data) => fs.writeSync(fd, Buffer.from(data).subarray(0, 3));
  vpn.state.adoptStart(token);
  vpn.state.stopped(token, '用户拒绝授权');
  ui.state.refresh();
  assert.equal(ui.state.error, '用户拒绝授权');
  fs.writeFileSync(path.join(p.directory, `vpn-state-${token}.json`), '{');
  assert.doesNotThrow(() => ui.state.refresh());
  assert.equal(ui.state.running, false);
});
