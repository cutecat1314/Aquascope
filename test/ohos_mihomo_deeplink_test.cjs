const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { fixture } = require('./support/ohos_runtime.cjs');

const ROOT = path.resolve(__dirname, '..');
const DATA = path.join(ROOT, 'mihomo/app/ets/data');
const f = fixture();
const link = f.load('MihomoDeepLink', DATA);

function refuse(uri) {
  const target = link.parseDeepLink(uri);
  assert.equal(target.ok, false, `expected refusal for ${uri}`);
  assert.equal(target.kind, '');
  assert.equal(target.tab, '');
  assert.equal(target.page, '');
  assert.equal(target.focus, '');
  assert.ok(target.reason.length > 0, 'a refused link must explain why');
  return target;
}

test('tab links map to the five shell tabs', () => {
  const expected = {
    dashboard: 'capture',
    policy: 'tools',
    requests: 'requests',
    config: 'config',
    settings: 'settings'
  };
  for (const [host, tab] of Object.entries(expected)) {
    const target = link.parseDeepLink(`aquascope://${host}`);
    assert.equal(target.ok, true, host);
    assert.equal(target.kind, 'tab');
    assert.equal(target.tab, tab);
    assert.equal(target.page, '');
    assert.equal(target.focus, '');
    assert.equal(target.reason, '');
  }
});

test('page links map to the mihomo router pages', () => {
  const expected = {
    modules: 'mihomo/pages/MihomoModules',
    scripts: 'mihomo/pages/MihomoScripts',
    mitm: 'mihomo/pages/MihomoMitm',
    console: 'mihomo/pages/MihomoIndex'
  };
  for (const [host, page] of Object.entries(expected)) {
    const target = link.parseDeepLink(`aquascope://${host}`);
    assert.equal(target.ok, true, host);
    assert.equal(target.kind, 'page');
    assert.equal(target.page, page);
    assert.equal(target.tab, '');
    assert.equal(target.focus, '');
  }
});

test('scheme and host are case-insensitive, whitespace and one trailing slash are tolerated', () => {
  const target = link.parseDeepLink('  AQUASCOPE://DashBoard/  ');
  assert.equal(target.ok, true);
  assert.equal(target.tab, 'capture');
  assert.equal(link.parseDeepLink('AquaScope://MODULES').page, 'mihomo/pages/MihomoModules');
});

test('console accepts only the known focus sections', () => {
  for (const focus of ['subscription', 'rules', 'dns', 'settings']) {
    const target = link.parseDeepLink(`aquascope://console?focus=${focus}`);
    assert.equal(target.ok, true, focus);
    assert.equal(target.kind, 'page');
    assert.equal(target.page, 'mihomo/pages/MihomoIndex');
    assert.equal(target.focus, focus);
  }
  assert.equal(link.parseDeepLink('aquascope://console?FOCUS=DNS').focus, 'dns');
  refuse('aquascope://console?focus=unknown');
  refuse('aquascope://console?focus=');
  refuse('aquascope://console?section=rules');
  refuse('aquascope://console?focus=rules&focus=dns');
  refuse('aquascope://console?');
  refuse('aquascope://modules?focus=rules');
});

test('state-changing hosts are refused with an explicit reason', () => {
  for (const host of ['import', 'update', 'enable', 'disable', 'remove', 'delete', 'run',
    'start', 'stop', 'mode', 'vpn', 'select', 'reload', 'proxy']) {
    const target = refuse(`aquascope://${host}`);
    assert.match(target.reason, /不支持远程执行操作/);
  }
  refuse('aquascope://import?url=https://example.com/m.sgmodule');
});

test('malformed links are refused instead of guessing', () => {
  assert.equal(refuse('').reason, '链接为空');
  assert.equal(refuse('   ').reason, '链接为空');
  assert.equal(refuse('https://example.com/dashboard').reason, '不是 aquascope:// 链接');
  assert.equal(refuse('aquascope:dashboard').reason, '不是 aquascope:// 链接');
  assert.equal(refuse('aquascope://').reason, '缺少目标');
  assert.equal(refuse('aquascope://nowhere').reason, '未知的目标');
  assert.equal(refuse('aquascope://dashboard/rules').reason, '不支持的路径');
  assert.equal(refuse('aquascope://dashboard#top').reason, '不支持的片段');
  assert.equal(refuse('aquascope://' + 'a'.repeat(300)).reason, '链接过长');
  assert.equal(link.parseDeepLink(undefined).ok, false);
  assert.equal(link.parseDeepLink(null).ok, false);
  assert.equal(link.parseDeepLink(42).ok, false);
});

test('the queue hands one link to one consumer and bumps the sequence', () => {
  assert.equal(link.takeDeepLink(), null);
  const first = link.parseDeepLink('aquascope://dashboard');
  const second = link.parseDeepLink('aquascope://modules');
  const seq1 = link.queueDeepLink(first);
  const seq2 = link.queueDeepLink(second);
  assert.equal(seq2, seq1 + 1);
  const taken = link.takeDeepLink();
  assert.deepEqual(taken, second);
  assert.equal(link.takeDeepLink(), null);
  const refused = link.parseDeepLink('aquascope://run');
  link.queueDeepLink(refused);
  assert.equal(link.takeDeepLink().ok, false);
  assert.equal(link.takeDeepLink(), null);
});

test('the manifest declares the scheme and the ability hands the want to the queue', () => {
  const manifest = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/module.json5'), 'utf8');
  assert.match(manifest, /"scheme": "aquascope"/);
  assert.match(manifest, /ohos\.want\.action\.viewData/);
  assert.match(manifest, /entity\.system\.browsable/);

  const ability = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/ets/entryability/EntryAbility.ets'), 'utf8');
  assert.match(ability, /acceptDeepLink\(want\)/);
  assert.equal((ability.match(/this\.acceptDeepLink\(want\);/g) || []).length, 2);
  assert.match(ability, /queueDeepLink\(parseDeepLink\(uri\)\)/);

  const workspace = fs.readFileSync(path.join(ROOT, 'ohos/entry/src/main/ets/nativeui/NativeWorkspace.ets'), 'utf8');
  assert.match(workspace, /@StorageLink\('mihomoDeepLinkSeq'\) @Watch\('onDeepLink'\)/);
  assert.match(workspace, /takeDeepLink\(\)/);
  assert.match(workspace, /NativeUiStore\.switchTab\(target\.tab\)/);
  assert.match(workspace, /router\.pushUrl\(\{ url: target\.page, params: params \}\)/);
});
