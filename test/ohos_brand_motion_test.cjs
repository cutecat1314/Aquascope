// Behaviour checks for the Aqua Pulse brand motion (design document, appendix
// "Aqua Pulse 品牌动效设计规范"): the launch storyboard, the connect button
// states, the traffic-driven wave, the live chart and the numeric readouts.
//
// The pure helpers are plain TypeScript inside their .ets files, so each file
// (or the part before its component) is copied to a temporary .ts module and
// imported; what needs ArkUI is checked on the shipped source text.
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const root = path.resolve(__dirname, '..');
const ets = path.join(root, 'ohos/entry/src/main/ets');
// The copies are regenerated on every run and left in the project's build
// scratch tree; the test never deletes anything.
const scratch = path.join(root, 'build', 'tmp', 'brand-motion');
fs.mkdirSync(scratch, { recursive: true });

function read(file) {
  return fs.readFileSync(path.join(ets, file), 'utf8');
}

/**
 * Imports an .ets file as TypeScript. ArkUI imports are dropped because the
 * host cannot resolve them; `before` cuts the file at the first component so
 * only the module-level helpers remain.
 */
async function load(file, { before = null } = {}) {
  let source = read(file).replace(/^import .*$/gm, '');
  if (before !== null) {
    const cut = source.indexOf(before);
    assert.notEqual(cut, -1, `${file} has no ${before}`);
    source = source.slice(0, cut);
  }
  const target = path.join(scratch, `${path.basename(file, '.ets')}.ts`);
  fs.writeFileSync(target, source);
  return import(pathToFileURL(target).href);
}

/** Independent reference: dense sampling of the brand path at a given height. */
function reference(pathText, baseline, height) {
  const tokens = pathText.match(/[A-Za-z]|-?\d*\.?\d+/g) ?? [];
  const points = [];
  let x = 0;
  let y = 0;
  let i = 0;
  let command = '';
  const scale = (value) => baseline + (value - baseline) * height;
  while (i < tokens.length) {
    if (/[A-Za-z]/.test(tokens[i])) {
      command = tokens[i];
      i++;
      continue;
    }
    if (command === 'M' || command === 'L') {
      x = +tokens[i];
      y = +tokens[i + 1];
      points.push(x, scale(y));
      i += 2;
    } else if (command === 'H') {
      x = +tokens[i];
      points.push(x, scale(y));
      i += 1;
    } else if (command === 'C') {
      const x1 = +tokens[i], y1 = +tokens[i + 1], x2 = +tokens[i + 2], y2 = +tokens[i + 3];
      const x3 = +tokens[i + 4], y3 = +tokens[i + 5];
      for (let step = 1; step <= 4000; step++) {
        const t = step / 4000;
        const m = 1 - t;
        points.push(
          m * m * m * x + 3 * m * m * t * x1 + 3 * m * t * t * x2 + t * t * t * x3,
          scale(m * m * m * y + 3 * m * m * t * y1 + 3 * m * t * t * y2 + t * t * t * y3));
      }
      x = x3;
      y = y3;
      i += 6;
    }
  }
  const cumulative = [0];
  for (let k = 0; k + 3 < points.length; k += 2) {
    cumulative.push(cumulative[cumulative.length - 1] +
      Math.hypot(points[k + 2] - points[k], points[k + 3] - points[k + 1]));
  }
  return { points, cumulative, total: cumulative[cumulative.length - 1] };
}

function referencePoint(ref, fraction) {
  const target = fraction * ref.total;
  for (let k = 0; k + 1 < ref.cumulative.length; k++) {
    if (ref.cumulative[k + 1] >= target) {
      const span = ref.cumulative[k + 1] - ref.cumulative[k];
      const t = span > 0 ? (target - ref.cumulative[k]) / span : 0;
      return [
        ref.points[k * 2] + (ref.points[k * 2 + 2] - ref.points[k * 2]) * t,
        ref.points[k * 2 + 1] + (ref.points[k * 2 + 3] - ref.points[k * 2 + 1]) * t,
      ];
    }
  }
  return [ref.points[ref.points.length - 2], ref.points[ref.points.length - 1]];
}

test('the wave keeps its length, its points and its stroke width at any amplitude', async () => {
  const { NativeBrandGeometry, BRAND_WAVE_PATH, BRAND_WAVE_BASELINE } =
    await load('nativeui/NativeBrandGeometry.ets');
  for (const height of [1, 0.75, 1.15, 0.4, 0]) {
    const ref = reference(BRAND_WAVE_PATH, BRAND_WAVE_BASELINE, height);
    assert.ok(Math.abs(NativeBrandGeometry.arcLength(height) - ref.total) < 0.5,
      `length at ${height}: ${NativeBrandGeometry.arcLength(height)} vs ${ref.total}`);
    for (const fraction of [0, 0.11, 0.265, 0.51, 0.87, 1]) {
      const point = NativeBrandGeometry.pointAt(fraction, height);
      const [x, y] = referencePoint(ref, fraction);
      assert.ok(Math.hypot(point.x - x, point.y - y) < 0.6,
        `point at ${fraction} of height ${height}: ${point.x},${point.y} vs ${x},${y}`);
    }
  }
  // The whole line runs from the brand start point to the brand end point, and
  // the height only moves y around the baseline.
  const whole = NativeBrandGeometry.polyline(0, 1);
  assert.deepEqual(whole.slice(0, 2), [83, 248.5]);
  assert.deepEqual(whole.slice(-2), [428, 248.5]);
  assert.equal(whole.length, 350, '7 cubics × 24 samples plus the 7 straight pieces');
  const ys = (points) => points.filter((_, index) => index % 2 === 1);
  const span = (points) => Math.max(...ys(points)) - Math.min(...ys(points));
  const flat = NativeBrandGeometry.polyline(0, 1, 0);
  assert.ok(ys(flat).every((y) => y === BRAND_WAVE_BASELINE), 'height 0 collapses onto the baseline');
  const low = NativeBrandGeometry.polyline(0, 1, 0.75);
  assert.ok(Math.abs(span(low) - 0.75 * span(whole)) < 0.02, 'the wave drops to 75 % of its height');
  for (let i = 0; i < whole.length; i += 2) {
    assert.equal(low[i], whole[i], 'x is unchanged by the height');
  }
  // The launch icon centres the wave like the icon generator does.
  const centred = NativeBrandGeometry.polyline(0, 1, 1, 0.92, NativeBrandGeometry.centerX(), NativeBrandGeometry.centerY());
  assert.ok(Math.abs(centred[0] - (256 + (83 - NativeBrandGeometry.centerX()) * 0.92)) < 0.02, 'centred x');
  assert.ok(Math.abs(centred[1] - (256 + (BRAND_WAVE_BASELINE - NativeBrandGeometry.centerY()) * 0.92)) < 0.02,
    'centred y');
});

test('a drawing or scanning stroke is the right part of the wave', async () => {
  const { NativeBrandGeometry } = await load('nativeui/NativeBrandGeometry.ets');
  const whole = NativeBrandGeometry.polyline(0, 1);
  assert.deepEqual(NativeBrandGeometry.polyline(0, 1.5), whole, 'the end is clamped');
  assert.deepEqual(NativeBrandGeometry.polyline(0.5, 0.5), [], 'empty window');
  assert.deepEqual(NativeBrandGeometry.polyline(0.9, 0.1), [], 'reversed window');
  const last = NativeBrandGeometry.polyline(0.87, 1);
  assert.deepEqual(last.slice(-2), [428, 248.5], 'the last window ends on the brand end point');
  const middle = NativeBrandGeometry.polyline(0.265, 0.51);
  const expected = NativeBrandGeometry.pointAt(0.265);
  const tip = NativeBrandGeometry.pointAt(0.51);
  assert.ok(Math.hypot(middle[0] - expected.x, middle[1] - expected.y) < 0.02, 'window starts at pointAt');
  assert.ok(Math.hypot(middle[middle.length - 2] - tip.x, middle[middle.length - 1] - tip.y) < 0.02,
    'and ends at the stroke tip');
  // A growing stroke only adds points and never repeats one.
  let previous = 0;
  for (let drawn = 0.01; drawn <= 1.0001; drawn += 0.01) {
    const window = NativeBrandGeometry.polyline(0, drawn);
    assert.ok(window.length >= previous, `the stroke grows (${drawn})`);
    previous = window.length;
    for (let i = 2; i < window.length; i += 2) {
      assert.ok(window[i] !== window[i - 2] || window[i + 1] !== window[i - 1], `no repeated point at ${drawn}`);
    }
  }
  // The connecting stroke slides a window across the line: reveal 1 → −1.
  for (let reveal = -1; reveal <= 1.0001; reveal += 0.05) {
    const window = NativeBrandGeometry.polyline(Math.max(0, -reveal), Math.min(1, 1 - reveal), 1);
    assert.ok(window.length === 0 || window.length >= 4, `window at ${reveal}`);
  }
  assert.deepEqual(NativeBrandGeometry.polyline(0, 0, 1), [], 'the stroke starts before the left end');
  assert.deepEqual(NativeBrandGeometry.polyline(1, 1, 1), [], 'and leaves past the right end');
});

test('the pulse height follows the documented controller', async () => {
  const { NativePulseController } = await load('nativeui/NativePulseController.ets');
  const idle = new NativePulseController();
  assert.equal(idle.update(0, 0), 0.75, 'a connected but idle tunnel rests at 75 %');
  const busy = new NativePulseController();
  const first = busy.update(10 * 1024 * 1024, 0);
  const target = 0.75 + Math.min(1, Math.log10(1 + 10240) / 4.5) * 0.4;
  assert.ok(Math.abs(first - (0.75 * 0.75 + target * 0.25)) < 1e-9, 'each update keeps 75 % of the old height');
  for (let i = 0; i < 200; i++) {
    busy.update(20 * 1024 * 1024, 20 * 1024 * 1024);
  }
  assert.ok(Math.abs(busy.update(20 * 1024 * 1024, 20 * 1024 * 1024) - 1.15) < 0.001, 'the ceiling is 115 %');
  busy.reset();
  assert.equal(busy.update(0, 0), 0.75, 'reset returns to standby');
  assert.equal(busy.update(-5, Number.NaN), 0.75, 'a negative or missing speed is ignored');
  // The simplified button has no speed-driven glow any more.
  assert.equal(typeof NativePulseController.glow, 'undefined');
});

test('the tween eases on linear progress and the damped curve overshoots', async () => {
  const { NativeMotionTween } = await load('nativeui/NativeMotionTween.ets');
  const ease = (kind, progress) => NativeMotionTween.ease(kind, progress);
  assert.equal(ease('linear', 0.3), 0.3);
  assert.equal(ease('linear', -1), 0, 'progress is clamped');
  assert.equal(ease('linear', 2), 1);
  for (const kind of ['linear', 'inOut', 'out', 'back']) {
    assert.equal(ease(kind, 0), 0, `${kind} starts at 0`);
    assert.ok(Math.abs(ease(kind, 1) - 1) < 1e-3, `${kind} ends at 1: ${ease(kind, 1)}`);
  }
  assert.equal(ease('inOut', 0.5), 0.5);
  assert.ok(ease('inOut', 0.25) < 0.25 && ease('inOut', 0.75) > 0.75, 'inOut is slow at both ends');
  assert.ok(Math.abs(ease('out', 0.5) - 0.875) < 1e-9, 'out is the cubic ease-out');
  let peak = 0;
  for (let progress = 0; progress <= 1; progress += 0.01) {
    peak = Math.max(peak, ease('back', progress));
  }
  assert.ok(peak > 1.05 && peak < 1.2, `the damped curve overshoots by about 10 %: ${peak}`);
});

test('a cancelled tween can no longer touch the component', async () => {
  const { NativeMotionTween } = await load('nativeui/NativeMotionTween.ets');
  const created = [];
  const ui = {
    createAnimator(options) {
      const animator = {
        options, onFrame: null, onFinish: null, played: false, cancelled: false,
        play() { this.played = true; },
        cancel() { this.cancelled = true; },
      };
      created.push(animator);
      return animator;
    },
  };
  const tween = new NativeMotionTween();
  const frames = [];
  let finished = 0;
  tween.start(ui, 1100, (progress) => frames.push(progress), true);
  const scan = created[0];
  assert.equal(scan.played, true);
  assert.equal(scan.options.iterations, -1, 'the connecting stroke loops');
  scan.onFrame(0.5);
  assert.deepEqual(frames, [0.5]);
  // Leaving the connecting phase cancels the loop; on a device the cancelled
  // animator still delivers one frame at its next loop start.
  tween.stop();
  assert.equal(scan.cancelled, true);
  scan.onFrame(0);
  scan.onFinish();
  assert.deepEqual(frames, [0.5], 'the late frame is dropped');
  assert.equal(finished, 0, 'and so is its finish');
  // A new tween is independent and still delivers its own frames.
  tween.start(ui, 300, (progress) => frames.push(progress), false, () => { finished += 1; });
  const reveal = created[1];
  assert.equal(reveal.options.iterations, 1);
  reveal.onFrame(0.25);
  reveal.onFinish();
  assert.deepEqual(frames, [0.5, 0.25, 1]);
  assert.equal(finished, 1);
  // After dispose nothing is delivered any more.
  tween.dispose();
  reveal.onFrame(0.5);
  reveal.onFinish();
  assert.deepEqual(frames, [0.5, 0.25, 1]);
  assert.equal(finished, 1);
});

test('the launch storyboard matches the documented 1.6 s timeline', async () => {
  const { launchFrameAt, LAUNCH_SETTLE } = await load('nativeui/NativeBrandLaunch.ets', { before: '@Component' });
  const at = (ms) => launchFrameAt(ms / 1600);
  const close = (value, expected, label) =>
    assert.ok(Math.abs(value - expected) < 1e-6, `${label}: ${value} vs ${expected}`);

  const start = at(0);
  assert.deepEqual([start.iconOpacity, start.iconScale, start.drawn, start.dot, start.glow],
    [1, 0.94, 0, 0, 0], 'the brand icon is already on screen in the first frame');
  const entered = at(200);
  assert.deepEqual([entered.iconOpacity, entered.iconScale, entered.drawn], [1, 1, 0],
    'the gradient is in and the line is about to be drawn');
  close(at(450).drawn, 0.11, 'data enters');
  close(at(750).drawn, 0.265, 'left peak');
  close(at(1000).drawn, 0.51, 'deep valley');
  close(at(1300).drawn, 1, 'wave complete');
  assert.equal(LAUNCH_SETTLE, 0.8125, 'the hand-over starts when the wave completes');
  assert.equal(at(LAUNCH_SETTLE * 1600).drawn, 1, 'no hold after the last stroke');
  close(at(1392).stretch, 1.055, 'elastic settle, up');
  close(at(1504).stretch, 0.98, 'elastic settle, down');
  const end = at(1600);
  assert.deepEqual([end.drawn, end.stretch, end.dot, end.glow], [1, 1, 0, 0], 'rests on the finished wave');
  close(at(800).glow, 0.65, 'glow peaks in the middle');
  close(at(192).dot, 1, 'the dot appears with the line');
  close(at(1296).dot, 1, 'and stays until the line is complete');
  close(at(1440).dot, 0, 'then fades');
  let previous = -1;
  for (let ms = 0; ms <= 1600; ms += 10) {
    const drawn = at(ms).drawn;
    assert.ok(drawn >= previous, `the line only grows (${ms} ms)`);
    previous = drawn;
  }
});

test('the error shake is ±4 vp for 0.28 s, twice', async () => {
  const { pulseShakeAt } = await load('nativeui/NativeAquaPulse.ets', { before: '@Component' });
  assert.equal(pulseShakeAt(0), 0);
  assert.equal(pulseShakeAt(0.125), -4, 'first swing to the left');
  assert.equal(pulseShakeAt(0.375), 4, 'first swing to the right');
  assert.equal(pulseShakeAt(0.5), 0, 'back to centre');
  assert.equal(pulseShakeAt(0.625), -4, 'second swing to the left');
  assert.equal(pulseShakeAt(0.875), 4, 'second swing to the right');
  assert.equal(pulseShakeAt(1), 0);
  for (let progress = 0; progress <= 1; progress += 0.01) {
    assert.ok(Math.abs(pulseShakeAt(progress)) <= 4 + 1e-9, `bounded at ${progress}`);
  }
});

test('the chart scrolls one sample per tick and clamps to the sampled maximum', async () => {
  const { chartFollows, chartMaximum, chartX, chartY } =
    await load('nativeui/NativeTrafficChart.ets', { before: '@Component' });
  assert.equal(chartFollows([1, 2, 3], [2, 3, 4]), true, 'one new tail sample');
  assert.equal(chartFollows([1, 2, 3], [2, 3, 9]), true, 'the same scroll once the window is full');
  assert.equal(chartFollows([7], [9]), true, 'a single sample is replaced');
  assert.equal(chartFollows([], [1]), false, 'the first fill is not a scroll');
  assert.equal(chartFollows([1, 2], [1, 2]), false, 'an unchanged series is not a scroll');
  assert.equal(chartFollows([1, 2, 3], [2, 3]), false, 'a shorter series is not a scroll');
  assert.equal(chartFollows([1, 2, 3], [2, 7, 4]), false, 'a changed sample in the middle is not a scroll');
  assert.equal(chartMaximum([], []), 1024, 'an empty series keeps the 1 KB floor');
  assert.equal(chartMaximum([10, 5000], [7000]), 7000);
  const width = 590;
  assert.equal(chartX(59, 60, 0, width), width, 'the newest sample of a full window is on the right edge');
  assert.equal(chartX(60, 60, 0, width), width + 10, 'the incoming sample starts one slot beyond the edge');
  assert.equal(chartX(60, 60, 1, width), width, 'and lands on the edge when the scroll is done');
  assert.equal(chartX(59, 60, 0, width) - chartX(59, 60, 1, width), 10, 'shown samples move one slot left');
  assert.equal(chartX(0, 1, 0, width), width, 'a short series is right-aligned');
  assert.equal(chartY(0, 1000, 56), 52, 'zero sits on the baseline');
  assert.equal(chartY(1000, 1000, 56), 4, 'the maximum reaches the top');
  assert.equal(chartY(5000, 1000, 56), 4, 'a value above the maximum is clamped');
  assert.equal(chartY(-5, 1000, 56), 52, 'a negative value is clamped');
});

test('a readout is interpolated only inside one unit', async () => {
  const { parseRate } = await load('nativeui/NativeAnimatedRate.ets', { before: '@Component' });
  const rate = parseRate('1.2 MB/s');
  assert.deepEqual([rate.value, rate.suffix, rate.digits], [1.2, ' MB/s', 1]);
  const bytes = parseRate('0 B/s');
  assert.deepEqual([bytes.value, bytes.suffix, bytes.digits], [0, ' B/s', 0]);
  assert.equal(parseRate('—'), null, 'a placeholder is not a number');
  assert.equal(parseRate('12'), null, 'a bare count has no unit');
  assert.equal(parseRate(''), null);
});

test('the connect button phase follows the documented state table', async () => {
  const { vpnPulsePhase } = await load('mihomo/data/VpnStateCopy.ets');
  for (const [state, transferring, disconnecting, phase] of [
    ['已停止', false, false, 'idle'],
    ['启动中', false, false, 'connecting'],
    ['检查中', false, false, 'connecting'],
    ['运行中', false, false, 'standby'],
    ['运行中', true, false, 'transfer'],
    ['启动失败', false, false, 'error'],
    ['停止失败', false, false, 'error'],
    ['错误', false, false, 'error'],
    ['运行中', true, true, 'disconnecting'],
    ['已停止', false, true, 'disconnecting'],
  ]) {
    assert.equal(vpnPulsePhase(state, transferring, disconnecting), phase, `${state} ${transferring} ${disconnecting}`);
  }
});

test('the connect button is a compact brand tile with the documented colours and timings', () => {
  const pulse = read('nativeui/NativeAquaPulse.ets');
  assert.match(pulse, /\['#60CDFB', 0\], \['#29A5FC', 0\.48\], \['#007BFF', 1\]/, 'brand gradient');
  assert.match(pulse, /\['#2BAEFF', 0\], \['#8052FE', 1\]/, 'reconnecting gradient');
  assert.match(pulse, /\['#FFC463', 0\], \['#FF712C', 1\]/, 'error gradient');
  assert.match(pulse, /this\.pressed \? 0\.94 : 1/, 'press scale 0.94');
  assert.match(pulse, /MOTION_PRESS_PULSE/);
  assert.match(pulse, /MOTION_SHAKE/);
  // Simplified and small: 96 vp, the launch tile's 24 % radius, no halo rings,
  // no speed-driven glow; a soft shadow stands in for them.
  assert.match(pulse, /const PULSE_SIZE: number = 96;/);
  assert.match(pulse, /const PULSE_RADIUS: number = PULSE_SIZE \* 0\.24;/);
  assert.match(pulse, /glyphSize: PULSE_SIZE/);
  assert.match(pulse, /\.shadow\(\{ radius: 14, offsetY: 4, color: '#33007BFF' \}\)/, 'a soft shadow replaces the glow');
  assert.doesNotMatch(pulse, /haloOpacity|glowColor|\.width\(208\)|\.width\(180\)/, 'no halo rings, no glow');
  assert.doesNotMatch(pulse, /@Prop glow/);
  // Circle.fill is only declared from API 26 on; the floor stays at API 20.
  assert.doesNotMatch(pulse, /Circle\(\)/);
  assert.doesNotMatch(pulse, /\.enabled\(/, 'a disabled look would dim the connecting state');
});

test('the wave loops only while a connection is being established', () => {
  const wave = read('nativeui/NativeBrandWave.ets');
  const loops = [...wave.matchAll(/(\w+)\.start\(([\s\S]*?),\s*(true|false)\);/g)]
    .filter((match) => match[3] === 'true')
    .map((match) => match[0]);
  assert.equal(loops.length, 1, 'exactly one looping tween');
  assert.match(loops[0], /scanTween\.start/);
  assert.match(loops[0], /MOTION_SCAN/);
  const scanning = wave.slice(wave.indexOf("if (phase === 'connecting' || phase === 'reconnecting')"));
  const loopAt = scanning.indexOf('scanTween.start');
  assert.ok(loopAt >= 0 && scanning.indexOf('return;', loopAt) > loopAt,
    'the loop belongs to the connecting branch');
  assert.match(wave, /const still: boolean = this\.reduceMotion \|\| !animate;/);
  assert.match(wave, /NativeUiTheme\.MOTION_PULSE/, 'amplitude follows the traffic over 450 ms');
  assert.match(wave, /NativeUiTheme\.MOTION_SETTLE, 'back'/, 'the teardown falls back with the damped curve');
  assert.match(wave, /this\.glyphSize \* 345 \/ BRAND_WAVE_VIEWBOX/, 'idle line width');
  assert.match(wave, /this\.glyphSize \* 6 \/ BRAND_WAVE_VIEWBOX/, 'idle line thickness');
  // The line is painted on a Canvas: Path.commands is read in px while
  // Shape.viewPort is in vp, which shrinks a declarative path on a real device.
  assert.match(wave, /Canvas\(this\.context\)/);
  assert.match(wave, /NativeBrandGeometry\.polyline\(/);
  assert.doesNotMatch(wave, /\.viewPort\(|\.commands\(/);
  assert.doesNotMatch(wave, /BRAND_WAVE_FLAT/);
  const tween = read('nativeui/NativeMotionTween.ets');
  assert.match(tween, /iterations: loop \? -1 : 1/);
  assert.match(tween, /animator\.onFrame = /);
  assert.match(tween, /animator\.onFinish = /);
});

test('the chart, the launch and the readouts carry the documented timings', () => {
  const theme = read('nativeui/NativeUiTheme.ets');
  const token = (name) => Number((theme.match(new RegExp(`${name}: number = (\\d+)`)) ?? [])[1]);
  assert.deepEqual([
    token('MOTION_PRESS_PULSE'), token('MOTION_REVEAL'), token('MOTION_PULSE'), token('MOTION_SETTLE'),
    token('MOTION_SCAN'), token('MOTION_SHAKE'), token('MOTION_LAUNCH'), token('MOTION_LAUNCH_EXIT'),
    token('MOTION_CHART'), token('MOTION_NUMBER'), token('MOTION_NAV'),
  ], [150, 300, 450, 600, 1100, 560, 1600, 200, 800, 300, 220]);

  const chart = read('nativeui/NativeTrafficChart.ets');
  assert.match(chart, /'120, 107, 255', '0, 140, 255'/, 'upload #786BFF then download #008CFF');
  assert.match(chart, /addColorStop\(0, `rgba\(\$\{rgb\}, 0\.15\)`\)/);
  assert.match(chart, /addColorStop\(1, `rgba\(\$\{rgb\}, 0\)`\)/);
  assert.match(chart, /NativeUiTheme\.MOTION_CHART/);

  const launch = read('nativeui/NativeBrandLaunch.ets');
  assert.match(launch, /NativeUiTheme\.MOTION_LAUNCH,/);
  assert.match(launch, /NativeUiTheme\.MOTION_LAUNCH_EXIT/);
  assert.match(launch, /aboutToAppear\(\): void \{\s*this\.play\(\);\s*\}/, 'the timeline starts with the first frame');
  assert.match(launch, /export const LAUNCH_SETTLE: number = 0\.8125/);
  assert.match(launch, /if \(progress >= LAUNCH_SETTLE && this\.homeReady\) \{\s*this\.handOver\(\);\s*\}/,
    'the fade starts as soon as the wave is complete and the home page is ready');
  assert.match(launch, /@Prop homeReady: boolean = false;/, 'the launch waits for the home page instead of flashing its loading state');
  assert.match(launch, /this\.exitTween\.start\(this\.getUIContext\(\), NativeUiTheme\.MOTION_LAUNCH_EXIT/,
    'the exit runs beside the settle instead of after the whole timeline');
  assert.match(launch, /this\.exitTween\.dispose\(\)/);
  assert.match(launch, /Canvas\(this\.context\)/);
  assert.match(launch, /LAUNCH_GLOW_STEPS/, 'the glow is stacked from wide translucent strokes');
  assert.doesNotMatch(launch, /shadowBlur|shadowColor/, 'Canvas shadows are not painted on every device');
  assert.doesNotMatch(launch, /Circle\(\)/);
  assert.doesNotMatch(launch, /\.viewPort\(|\.commands\(/);

  const rate = read('nativeui/NativeAnimatedRate.ets');
  assert.match(rate, /NativeUiTheme\.MOTION_NUMBER/);

  const index = read('pages/Index.ets');
  assert.match(index, /import \{ NativeBrandLaunch \} from '\.\.\/nativeui\/NativeBrandLaunch';/);
  assert.match(index, /loadReduceMotionSync\(host\)/);
  assert.match(index, /this\.launching = !reduce;\s*this\.homeVisible = reduce;/, 'the first frame decides before it renders');
  assert.match(index, /NativeBrandLaunch\(\{\s*homeReady: this\.ready,\s*onHandover: \(\) => \{ this\.homeVisible = true; \},/);
  assert.doesNotMatch(index, /launchStarted|setTimeout/, 'no asynchronous gate or timer delays the launch');
  assert.match(index, /\.opacity\(this\.homeVisible \? 1 : 0\)/, 'the home stays hidden until the launch hands over');
  assert.match(launch, /onHandover: \(\) => void/);

  const navigation = read('nativeui/NativeNavigation.ets');
  assert.match(navigation, /this\.revealed \? 0 : NativeUiTheme\.REVEAL_OFFSET/, 'the bar rises 6 vp');
  assert.match(navigation, /NativeUiTheme\.MOTION_NAV/);
});

test('the dashboard drives the pulse, the chart and the readouts from live data', () => {
  const dashboard = read('mihomo/pages/MihomoDashboard.ets');
  assert.match(dashboard, /NativeAquaPulse\(\{/);
  assert.match(dashboard, /phase: vpnPulsePhase\(this\.vpnState, this\.transferring, this\.disconnecting\)/);
  assert.match(dashboard, /amplitude: this\.pulseAmplitude/);
  assert.match(dashboard, /this\.pulseAmplitude = this\.pulse\.update\(up, down\);/);
  assert.doesNotMatch(dashboard, /pulseGlow|\.glow\(/, 'the simplified button has no glow state');
  assert.match(dashboard, /this\.disconnecting = true;/);
  assert.match(dashboard, /NativeTrafficChart\(\{ down: this\.downHistory, up: this\.upHistory \}\)/);
  assert.match(dashboard, /NativeAnimatedRate\(\{/);
  assert.match(dashboard, /点击波形建立连接/);
  assert.doesNotMatch(dashboard, /pressScale|pressDown|pressUp|barHeight|chartMax/);
  // The entry copy and its mirror stay identical.
  const mirror = fs.readFileSync(path.join(root, 'mihomo/app/ets/pages/MihomoDashboard.ets'), 'utf8');
  assert.equal(dashboard, mirror, 'mihomo/app copy is in sync');
});

test('the idle button has its own light and dark colours', () => {
  for (const [folder, idle, line] of [['base', '#E4EBF4', '#98A9BC'], ['dark', '#262B33', '#6B7686']]) {
    const colors = JSON.parse(fs.readFileSync(
      path.join(root, `ohos/entry/src/main/resources/${folder}/element/color.json`), 'utf8'));
    const value = (name) => (colors.color.find((entry) => entry.name === name) ?? {}).value;
    assert.equal(value('native_pulse_idle'), idle, `${folder} idle disc`);
    assert.equal(value('native_pulse_idle_line'), line, `${folder} idle line`);
  }
});
