const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const media = path.join(root, 'ohos/entry/src/main/resources/base/media');
const appMedia = path.join(root, 'ohos/AppScope/resources/base/media');
const ets = path.join(root, 'ohos/entry/src/main/ets');

function read(file) {
  return fs.readFileSync(file, 'utf8');
}

function pngSize(file) {
  const bytes = fs.readFileSync(file);
  assert.deepEqual([...bytes.subarray(0, 8)], [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], `${file} is not a PNG`);
  return {
    width: bytes.readUInt32BE(16),
    height: bytes.readUInt32BE(20),
    colorType: bytes[25],
  };
}

test('launcher icon uses a complete layered-image pair', () => {
  const app = read(path.join(root, 'ohos/AppScope/app.json5'));
  assert.match(app, /"icon":\s*"\$media:layered_image"/);
  const layered = JSON.parse(read(path.join(appMedia, 'layered_image.json')));
  assert.equal(layered['layered-image'].background, '$media:background');
  assert.equal(layered['layered-image'].foreground, '$media:foreground');
  for (const name of ['background.png', 'foreground.png', 'app_icon.png']) {
    const size = pngSize(path.join(appMedia, name));
    assert.equal(size.width, 512, `${name} width`);
    assert.equal(size.height, 512, `${name} height`);
    assert.equal(size.colorType, 6, `${name} must keep an alpha channel`);
  }
  // The layered foreground is generated at 0.72 scale, so its 345-wide wave spans
  // ~248 px: inside the 66 % (~338 px) safe zone even without a per-pixel scan.
  const generator = read(path.join(root, 'tool/gen_brand_assets.py'));
  assert.match(generator, /foreground = wave_layer\(512, 0\.72, 22\.0/);
});

test('legacy raster icon and navigation SVGs are readable and tint-ready', () => {
  const icon = pngSize(path.join(media, 'icon.png'));
  assert.deepEqual([icon.width, icon.height], [512, 512]);
  for (const name of ['native_nav_dashboard', 'native_nav_policy', 'native_nav_requests',
    'native_nav_config', 'native_nav_settings']) {
    const svg = read(path.join(media, `${name}.svg`));
    assert.match(svg, /^<svg [^>]*width="24" height="24" viewBox="0 0 24 24"/, `${name} keeps the 24 grid`);
    assert.match(svg, /fill="#000000"/, `${name} stays monochrome for Image.fillColor`);
    assert.ok(svg.includes('</svg>'), `${name} is complete`);
  }
});

test('the brand wave loops only while connecting and honours reduce-motion', () => {
  const wave = read(path.join(ets, 'nativeui/NativeBrandWave.ets'));
  assert.match(wave, /BRAND_WAVE_PATH/);
  // §4.6 allows a pulse or progress stroke while a connection is being
  // established; a connected tunnel must not keep an animation running.
  const loops = [...wave.matchAll(/(\w+)\.start\(([\s\S]*?),\s*(true|false)\);/g)]
    .filter((match) => match[3] === 'true')
    .map((match) => match[0]);
  assert.equal(loops.length, 1, 'exactly one looping tween');
  assert.match(loops[0], /scanTween\.start/);
  assert.match(loops[0], /MOTION_SCAN/);
  assert.match(wave, /const still: boolean = this\.reduceMotion \|\| !animate;/);
  assert.match(wave, /nativeReduceMotion/);
  assert.match(wave, /MOTION_CONNECT/);
  const tween = read(path.join(ets, 'nativeui/NativeMotionTween.ets'));
  assert.match(tween, /iterations: loop \? -1 : 1/);
  const theme = read(path.join(ets, 'nativeui/NativeUiTheme.ets'));
  assert.match(theme, /static duration\(reduceMotion: boolean, value: number\): number/);
});

test('connection copy follows the design document status table', () => {
  const copy = read(path.join(ets, 'mihomo/data/VpnStateCopy.ets'));
  for (const pair of [
    ["'检查中'", '正在检查配置'],
    ["'运行中'", '已连接'],
    ["'已停止'", '未连接'],
    ["'启动中'", '正在连接'],
    ["'启动失败'", '连接失败'],
    ["'停止失败'", '断开失败'],
  ]) {
    assert.ok(copy.includes(pair[0]), `state ${pair[0]} is mapped`);
    assert.ok(copy.includes(pair[1]), `copy ${pair[1]} exists`);
  }
  const dashboard = read(path.join(ets, 'mihomo/pages/MihomoDashboard.ets'));
  assert.match(dashboard, /Text\('观澜'\)/);
  assert.match(dashboard, /让每一次网络连接清晰可控。/);
  assert.doesNotMatch(dashboard, /Text\('仪表'\)/);
  assert.match(dashboard, /vpnStatusLabel\(this\.vpnState\)/);
});

test('the start window paints no static icon before the brand launch motion', () => {
  const manifest = read(path.join(root, 'ohos/entry/src/main/module.json5'));
  assert.match(manifest, /"startWindowIcon":\s*"\$media:start_window_blank"/);
  const blank = pngSize(path.join(media, 'start_window_blank.png'));
  assert.deepEqual([blank.width, blank.height, blank.colorType], [512, 512, 6]);
  for (const folder of ['base', 'dark']) {
    const colors = JSON.parse(read(path.join(root, `ohos/entry/src/main/resources/${folder}/element/color.json`)));
    const value = (colors.color.find((entry) => entry.name === 'start_window_background') ?? {}).value;
    assert.equal(value, '#00000000', `${folder} start window is transparent`);
  }
  const generator = read(path.join(root, 'tool/gen_brand_assets.py'));
  assert.match(generator, /start_window_blank\.png/);
});

test('reduce-motion preference is persisted and shared through AppStorage', () => {
  const appearance = read(path.join(ets, 'mihomo/config/Appearance.ets'));
  assert.match(appearance, /appearance\.motion\.reduce/);
  assert.match(appearance, /MOTION_STORAGE_KEY: string = 'nativeReduceMotion'/);
  assert.match(appearance, /export function applyReduceMotion/);
  assert.match(appearance, /export function loadReduceMotionSync\(context: common\.Context\): boolean/);
  assert.match(appearance, /preferences\.getPreferencesSync\(context, \{ name: APPEARANCE_STORE \}\)/, 'the first frame reads it synchronously');
  assert.match(appearance, /store\.getSync\(KEY_REDUCE_MOTION, false\) === true/);
  const hub = read(path.join(ets, 'mihomo/pages/MihomoIndex.ets'));
  assert.match(hub, /Toggle\(\{ type: ToggleType\.Switch, isOn: this\.reduceMotion \}\)/);
  assert.match(hub, /chooseReduceMotion/);
  const navigation = read(path.join(ets, 'nativeui/NativeNavigation.ets'));
  assert.match(navigation, /NativeUiTheme\.MOTION_NAV/);
});

test('Chinese navigation uses the documented 首页 label', () => {
  const zh = JSON.parse(read(path.join(root, 'ohos/entry/src/main/resources/zh_CN/element/string.json')));
  const entry = zh.string.find((item) => item.name === 'native_nav_dashboard');
  assert.equal(entry.value, '首页');
  for (const locale of ['base', 'zh_CN', 'en_US']) {
    const data = JSON.parse(read(path.join(root, `ohos/entry/src/main/resources/${locale}/element/string.json`)));
    assert.ok(data.string.some((item) => item.name === 'native_motion_reduce'), `${locale} has the motion toggle label`);
    assert.ok(data.string.some((item) => item.name === 'native_about_tagline'), `${locale} has the tagline`);
  }
});
