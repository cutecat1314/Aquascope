// MITM listener ownership (KNOWN-ISSUES K22): the page must not hold the port the VPN
// extension needs, and a toggle while a tunnel is running only persists the preference.
// Run with: node --test test/ohos_mitm_ownership_test.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const f = fixture();
const own = f.load('MitmOwnership', path.join(ROOT, 'mihomo/app/ets/data'));

test('turning capture on without a tunnel starts the page listener', () => {
  assert.equal(own.pageToggleAction(true, false), own.MITM_ACTION_START);
});

test('turning capture on while the kernel answers defers to the extension', () => {
  assert.equal(own.pageToggleAction(true, true), own.MITM_ACTION_DEFER);
});

test('turning capture off always stops the page listener', () => {
  assert.equal(own.pageToggleAction(false, false), own.MITM_ACTION_STOP);
  assert.equal(own.pageToggleAction(false, true), own.MITM_ACTION_STOP);
});

test('the start message still promises the next VPN restart', () => {
  assert.match(own.toggleActionMessage(own.MITM_ACTION_START, false), /下一次重启 VPN/);
});

test('the deferred message says the extension owns the listener', () => {
  const text = own.toggleActionMessage(own.MITM_ACTION_DEFER, true);
  assert.match(text, /VPN 扩展托管/);
  assert.match(text, /重启 VPN 后生效/);
});

test('the stop message differs while a tunnel is running', () => {
  const idle = own.toggleActionMessage(own.MITM_ACTION_STOP, false);
  const running = own.toggleActionMessage(own.MITM_ACTION_STOP, true);
  assert.equal(idle, '代理已停止');
  assert.match(running, /重启 VPN 后停止解密/);
});

test('an unknown action falls back to the stop wording', () => {
  assert.equal(own.toggleActionMessage('nonsense', false), '代理已停止');
});

test('a page listener is released before a VPN session is requested', () => {
  assert.equal(own.releaseBeforeVpnStart(true), true);
  assert.equal(own.releaseBeforeVpnStart(false), false);
});

test('the defer hint only appears while the page still holds the port', () => {
  assert.equal(own.deferHint(false), '');
  assert.match(own.deferHint(true), /释放端口/);
});

test('a leftover page listener is released only while a tunnel is running', () => {
  assert.equal(own.shouldReleaseForKernel(true, true), true);
  assert.equal(own.shouldReleaseForKernel(true, false), false);
  assert.equal(own.shouldReleaseForKernel(false, true), false);
  assert.equal(own.shouldReleaseForKernel(false, false), false);
});

test('the reconcile notice names the extension as the new owner', () => {
  assert.match(own.reconcileMessage(), /已释放页面代理端口/);
  assert.match(own.reconcileMessage(), /VPN 扩展托管/);
});

test('listenerOwner distinguishes none, page, extension and conflict', () => {
  assert.equal(own.listenerOwner(false, false, false), own.MITM_OWNER_NONE);
  assert.equal(own.listenerOwner(false, false, true), own.MITM_OWNER_NONE);
  assert.equal(own.listenerOwner(false, true, false), own.MITM_OWNER_PAGE);
  assert.equal(own.listenerOwner(false, true, true), own.MITM_OWNER_PAGE);
  assert.equal(own.listenerOwner(true, false, true), own.MITM_OWNER_EXTENSION);
  assert.equal(own.listenerOwner(true, false, false), own.MITM_OWNER_NONE);
  assert.equal(own.listenerOwner(true, true, true), own.MITM_OWNER_CONFLICT);
  assert.equal(own.listenerOwner(true, true, false), own.MITM_OWNER_CONFLICT);
});

test('the owner constants are four distinct states', () => {
  const values = [own.MITM_OWNER_NONE, own.MITM_OWNER_PAGE, own.MITM_OWNER_EXTENSION, own.MITM_OWNER_CONFLICT];
  assert.deepEqual(values, ['none', 'page', 'extension', 'conflict']);
  assert.equal(new Set(values).size, 4);
});

test('the extension-owned notice is a read-only degrade that names how to stop capture', () => {
  const text = own.ownershipNotice(own.MITM_OWNER_EXTENSION);
  assert.match(text, /VPN 扩展进程托管/);
  assert.match(text, /不能启停/);
  assert.match(text, /停止 VPN/);
  assert.match(text, /热更新/);
});

test('the conflict notice says the page proxy is being released', () => {
  assert.match(own.ownershipNotice(own.MITM_OWNER_CONFLICT), /释放页面代理/);
});

test('no standing notice when nobody or the page owns the listener', () => {
  assert.equal(own.ownershipNotice(own.MITM_OWNER_NONE), '');
  assert.equal(own.ownershipNotice(own.MITM_OWNER_PAGE), '');
});

test('the owned status line names the loopback port only for the extension owner', () => {
  assert.equal(own.ownedStatusLine(own.MITM_OWNER_EXTENSION, 18899), '运行中 127.0.0.1:18899（VPN 扩展进程托管）');
  assert.equal(own.ownedStatusLine(own.MITM_OWNER_PAGE, 18899), '');
  assert.equal(own.ownedStatusLine(own.MITM_OWNER_NONE, 18899), '');
  assert.equal(own.ownedStatusLine(own.MITM_OWNER_CONFLICT, 18899), '');
});

test('the page renders the ownership notice and refreshes ownership on load, save and toggle', () => {
  const fs = require('node:fs');
  const page = fs.readFileSync(path.join(ROOT, 'mihomo/app/ets/pages/MihomoMitm.ets'), 'utf8');
  assert.match(page, /if \(this\.ownershipNote\.length > 0\) \{\s*Text\(this\.ownershipNote\)/);
  assert.match(page, /this\.ownershipNote = ownershipNotice\(owner\)/);
  // reload(), saveHosts() and toggle() each end with refresh() + refreshOwnership().
  const calls = page.match(/await this\.refreshOwnership\(\);/g) || [];
  assert.ok(calls.length >= 4, `expected at least 4 refreshOwnership calls, got ${calls.length}`);
});
