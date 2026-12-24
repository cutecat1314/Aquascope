const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const ROOT = path.resolve(__dirname, '..');
const OHOS = path.join(ROOT, 'ohos/entry/src/main');
const APP = path.join(ROOT, 'mihomo/app/ets');

function read(file) {
  return fs.readFileSync(file, 'utf8');
}

test('mihomo hub keeps lower sections reachable through a scrolling body', () => {
  const src = read(path.join(OHOS, 'ets/mihomo/pages/MihomoIndex.ets'));
  assert.match(src, /build\(\)\s*\{\s*(?:\/\/[^\n]*\n\s*)*Column\(\)\s*\{\s*this\.pageHeader\(\)\s*List\(\)\s*\{/);
  assert.match(src, /\.scrollBar\(BarState\.Auto\)/);
});

test('capture page keeps its configuration and records in one scroll body', () => {
  const src = read(path.join(APP, 'pages/MihomoMitm.ets'));
  assert.match(src, /build\(\)\s*\{\s*Scroll\(\)\s*\{\s*Column\(/);
  assert.match(src, /\.scrollBar\(BarState\.Auto\)/);
  assert.doesNotMatch(src, /List\(\{ space: 8 \}\)/);
});

test('mihomo hub no longer offers the removed advanced panel', () => {
  for (const dir of [path.join(OHOS, 'ets/mihomo'), APP]) {
    const hub = read(path.join(dir, 'pages/MihomoIndex.ets'));
    assert.doesNotMatch(hub, /高级面板/);
    assert.doesNotMatch(hub, /MihomoPanel/);
    assert.match(hub, /NativeUiStore\.switchTab\('requests'\)/);
    assert.match(hub, /pushUrl\(\{ url: 'mihomo\/pages\/MihomoMitm' \}\)/);
    assert.match(hub, /pushUrl\(\{ url: 'mihomo\/pages\/MihomoScripts' \}\)/);
    assert.match(hub, /pushUrl\(\{ url: 'mihomo\/pages\/MihomoModules' \}\)/);
  }
});

test('mihomo hub delegates VPN control and keeps only its read-only/navigation actions', () => {
  for (const dir of [path.join(OHOS, 'ets/mihomo'), APP]) {
    const hub = read(path.join(dir, 'pages/MihomoIndex.ets'));
    assert.doesNotMatch(hub, /\b(?:startVpn|stopVpn)\b/);
    assert.doesNotMatch(hub, /\b(?:requestMihomo|proxyStatus|stopProxy|releaseBeforeVpnStart|mihomoTunnelActive)\b/);
    assert.doesNotMatch(hub, /启动 VPN|停止 VPN/);
    assert.match(hub, /读取端点/);
  }
  const control = read(path.join(OHOS, 'ets/mihomo/data/VpnControl.ets'));
  assert.match(control, /export async function startMihomoVpn\(/);
  assert.match(control, /export async function stopMihomoVpn\(/);
  const dashboard = read(path.join(OHOS, 'ets/mihomo/pages/MihomoDashboard.ets'));
  assert.match(dashboard, /import \{ startMihomoVpn, stopMihomoVpn \} from '\.\.\/data\/VpnControl';/);
  assert.match(dashboard, /\bstartMihomoVpn\(/);
  assert.match(dashboard, /\bstopMihomoVpn\(/);
  const requests = read(path.join(OHOS, 'ets/mihomo/pages/MihomoRequests.ets'));
  assert.doesNotMatch(requests, /\b(?:startMihomoVpn|stopMihomoVpn|startVpn|stopVpn|controlCard)\b/);
});

test('advanced panel page, bridge, assets and route are gone', () => {
  const removed = [
    path.join(OHOS, 'ets/mihomo/pages/MihomoPanel.ets'),
    path.join(APP, 'pages/MihomoPanel.ets'),
    path.join(OHOS, 'ets/mihomo/data/PanelBridge.ets'),
    path.join(APP, 'data/PanelBridge.ets'),
    path.join(OHOS, 'resources/rawfile/mihomo_panel'),
  ];
  for (const target of removed) {
    assert.equal(fs.existsSync(target), false, `${path.relative(ROOT, target)} must be deleted`);
  }
  const pages = JSON.parse(read(path.join(OHOS, 'resources/base/profile/main_pages.json')));
  assert.deepEqual(pages.src, [
    'pages/Index',
    'mihomo/pages/MihomoIndex',
    'mihomo/pages/MihomoMitm',
    'mihomo/pages/MihomoArchive',
    'mihomo/pages/MihomoScripts',
    'mihomo/pages/MihomoModules',
    'mihomo/pages/MihomoSessionDetail',
  ]);
  const hub = read(path.join(OHOS, 'ets/nativeui/NativeFeatureHub.ets'));
  assert.doesNotMatch(hub, /高级面板/);
  for (const locale of ['base', 'zh_CN', 'en_US']) {
    const strings = read(path.join(OHOS, `resources/${locale}/element/string.json`));
    assert.doesNotMatch(strings, /高级面板|Advanced panel/);
  }
  for (const dir of [path.join(OHOS, 'ets/mihomo'), APP]) {
    const api = read(path.join(dir, 'data/MihomoApi.ets'));
    assert.doesNotMatch(api, /PanelBridge|getText\(|patchBody\(/);
  }
});

test('the capture home and connections pages are replaced by the five tab shell', () => {
  const removed = [
    path.join(OHOS, 'ets/mihomo/pages/MihomoCaptureHome.ets'),
    path.join(APP, 'pages/MihomoCaptureHome.ets'),
    path.join(OHOS, 'ets/mihomo/pages/MihomoConnections.ets'),
    path.join(APP, 'pages/MihomoConnections.ets'),
  ];
  for (const target of removed) {
    assert.equal(fs.existsSync(target), false, `${path.relative(ROOT, target)} must be deleted`);
  }
  for (const dir of [path.join(OHOS, 'ets/mihomo'), APP]) {
    for (const page of ['MihomoDashboard', 'MihomoPolicy', 'MihomoRequests', 'MihomoConfigHome']) {
      assert.equal(fs.existsSync(path.join(dir, `pages/${page}.ets`)), true, `${page} must exist`);
    }
    assert.equal(fs.existsSync(path.join(dir, 'data/VpnControl.ets')), true, 'VpnControl must exist');
  }
  const workspace = read(path.join(OHOS, 'ets/nativeui/NativeWorkspace.ets'));
  assert.match(workspace, /const TAB_IDS: string\[\] = \['capture', 'tools', 'requests', 'config', 'settings'\]/);
  for (const page of ['MihomoDashboard', 'MihomoPolicy', 'MihomoRequests', 'MihomoConfigHome']) {
    assert.match(workspace, new RegExp(`TabContent\\(\\) \\{ ${page}\\(\\) \\}`));
  }
  assert.doesNotMatch(workspace, /MihomoCaptureHome/);
  const navigation = read(path.join(OHOS, 'ets/nativeui/NativeNavigation.ets'));
  for (const tab of ['capture', 'tools', 'requests', 'config', 'settings']) {
    assert.match(navigation, new RegExp(`this\\.destination\\('${tab}'`));
  }
  const hub = read(path.join(OHOS, 'ets/nativeui/NativeFeatureHub.ets'));
  assert.doesNotMatch(hub, /openToolbox|openTool|openNativeConfig/, 'legacy C++ toolbox/config entries were retired');
  for (const target of ['MihomoIndex', 'MihomoArchive', 'MihomoMitm', 'MihomoModules', 'MihomoScripts', 'appFilter', 'history', 'favorites', 'about']) {
    assert.match(hub, new RegExp(target), `${target} stays reachable from the settings hub`);
  }
});
