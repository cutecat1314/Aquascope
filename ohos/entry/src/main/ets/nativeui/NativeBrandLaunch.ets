import { BRAND_WAVE_STROKE, BRAND_WAVE_VIEWBOX, NativeBrandGeometry } from './NativeBrandGeometry';
import { NativeMotionTween } from './NativeMotionTween';
import { NativeUiTheme } from './NativeUiTheme';

/** Side of the launch icon in vp; the document plays it at 140 px with a 24 % radius. */
const LAUNCH_SIZE: number = 160;
/** The wave sits at the same 0.92 scale the generated launcher icon uses. */
const LAUNCH_SCALE: number = 0.92;
/** Pulse dot diameter on the 512 canvas (r = 12). */
const LAUNCH_DOT: number = 24;
/** Soft glow around the line: wide translucent strokes stacked under the line. */
const LAUNCH_GLOW_STEPS: number = 6;
/** Extra half-width of each glow layer on the 512 canvas. */
const LAUNCH_GLOW_STEP: number = 1.5;
/** Opacity of one glow layer at the peak of the documented 0 → 0.65 glow. */
const LAUNCH_GLOW_ALPHA: number = 0.14;
/**
 * Progress at which the wave is complete (1300 of 1600 ms). The hand-over to
 * the home page starts here so the exit overlaps the elastic settle instead of
 * holding the finished icon on screen.
 */
export const LAUNCH_SETTLE: number = 0.8125;

/** Every animated value of the launch at one moment. */
export class LaunchFrame {
  /** The brand icon is on screen from the first frame; only its scale moves. */
  iconOpacity: number = 1;
  iconScale: number = 0.94;
  /** Fraction of the wave that is drawn so far. */
  drawn: number = 0;
  /** Vertical stretch of the finished wave (elastic settle). */
  stretch: number = 1;
  glow: number = 0;
  dot: number = 0;
}

/** Piecewise-linear lookup between the documented keyTimes. */
function keyframe(progress: number, times: number[], values: number[]): number {
  if (progress <= times[0]) {
    return values[0];
  }
  for (let i = 1; i < times.length; i++) {
    if (progress <= times[i]) {
      const span: number = times[i] - times[i - 1];
      const t: number = span > 0 ? (progress - times[i - 1]) / span : 1;
      return values[i - 1] + (values[i] - values[i - 1]) * t;
    }
  }
  return values[values.length - 1];
}

/**
 * Launch storyboard (design document, "应用启动动效"), `progress` 0 → 1 over 1.6 s:
 * the gradient icon is already on screen on the first frame and settles from
 * 0.94 to 1, the data dot draws the line from left to right, the glow rises
 * and fades, and the finished wave settles with a small elastic bounce.
 */
export function launchFrameAt(progress: number): LaunchFrame {
  const frame: LaunchFrame = new LaunchFrame();
  // A cold start hands over from the system start window, so the first frame
  // must already show the brand icon instead of fading in from nothing.
  frame.iconOpacity = 1;
  frame.iconScale = keyframe(progress, [0, 0.125], [0.94, 1]);
  frame.drawn = keyframe(progress, [0, 0.125, 0.28125, 0.46875, 0.625, 0.8125, 1], [0, 0, 0.11, 0.265, 0.51, 1, 1]);
  frame.stretch = keyframe(progress, [0, 0.81, 0.87, 0.94, 1], [1, 1, 1.055, 0.98, 1]);
  frame.glow = keyframe(progress, [0, 0.5, 1], [0, 0.65, 0]);
  frame.dot = keyframe(progress, [0, 0.12, 0.81, 0.9, 1], [0, 1, 1, 0, 0]);
  return frame;
}

/**
 * First-frame launch motion (design document, "应用启动动效", 1.6 s).
 *
 * The veil covers the home page from the first frame and the timeline starts
 * in aboutToAppear, so the very first frame is the brand icon already playing.
 * When the wave is complete the veil fades over 200 ms while the finished wave
 * settles underneath (design document: "自然稳定，进入首页"). Desktop icons stay
 * static — the complete motion belongs on the first frame, the connect button
 * and loading states. The line, its glow and the dot are painted on a Canvas
 * from the timeline.
 */
@Component
export struct NativeBrandLaunch {
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  /**
   * The home page is ready; the handover starts at LAUNCH_SETTLE once true, and
   * finishes at MOTION_LAUNCH (1.6 s) regardless so a slow init never hangs the veil.
   */
  @Prop homeReady: boolean = false;
  onFinished: () => void = () => {};
  /** Called when the veil starts to fade, so the page underneath may be shown. */
  onHandover: () => void = () => {};
  @State private veil: number = 1;
  @State private iconOpacity: number = 1;
  @State private iconScale: number = 0.94;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  private progress: number = 0;
  private tween: NativeMotionTween = new NativeMotionTween();
  /** Runs alongside the settle so the veil can fade before the timeline ends. */
  private exitTween: NativeMotionTween = new NativeMotionTween();
  private playing: boolean = false;
  private handedOver: boolean = false;

  aboutToAppear(): void {
    this.play();
  }

  aboutToDisappear(): void {
    this.tween.dispose();
    this.exitTween.dispose();
  }

  private play(): void {
    if (this.playing) {
      return;
    }
    if (this.reduceMotion) {
      this.finish();
      return;
    }
    this.playing = true;
    this.tween.start(this.getUIContext(), NativeUiTheme.MOTION_LAUNCH, (progress: number) => {
      this.apply(progress);
      if (progress >= LAUNCH_SETTLE && this.homeReady) {
        this.handOver();
      }
    }, false, () => {
      this.handOver();
      this.finish();
    });
  }

  /** Fades the veil away; the launch tween keeps settling underneath it. */
  private handOver(): void {
    if (this.handedOver) {
      return;
    }
    this.handedOver = true;
    this.onHandover();
    this.exitTween.start(this.getUIContext(), NativeUiTheme.MOTION_LAUNCH_EXIT, (progress: number) => {
      this.veil = 1 - progress;
    }, false, () => { this.finish(); });
  }

  private finish(): void {
    this.playing = false;
    this.onHandover();
    this.onFinished();
  }

  private apply(progress: number): void {
    this.progress = progress;
    const frame: LaunchFrame = launchFrameAt(progress);
    this.iconOpacity = frame.iconOpacity;
    this.iconScale = frame.iconScale;
    this.draw(frame);
  }

  /** Paints the drawn part of the wave, its glow and the dot at the stroke tip. */
  private draw(frame: LaunchFrame): void {
    if (!this.ready) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.context;
    ctx.clearRect(0, 0, LAUNCH_SIZE, LAUNCH_SIZE);
    const unit: number = LAUNCH_SIZE / BRAND_WAVE_VIEWBOX;
    const centerX: number = NativeBrandGeometry.centerX();
    const centerY: number = NativeBrandGeometry.centerY();
    const points: number[] = NativeBrandGeometry.polyline(0, frame.drawn, frame.stretch, LAUNCH_SCALE, centerX, centerY);
    if (points.length >= 4) {
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
      ctx.strokeStyle = '#FFFFFFFF';
      // The glow is the blurred copy of the stroke the document draws underneath
      // it. Canvas shadows are not painted on every device, so the glow is
      // stacked from wide translucent strokes that fade outwards instead.
      for (let step = LAUNCH_GLOW_STEPS; step >= 1; step--) {
        ctx.globalAlpha = frame.glow * LAUNCH_GLOW_ALPHA;
        ctx.lineWidth = (BRAND_WAVE_STROKE + 2 * LAUNCH_GLOW_STEP * step) * LAUNCH_SCALE * unit;
        NativeBrandLaunch.trace(ctx, points, unit);
        ctx.stroke();
      }
      ctx.globalAlpha = 1;
      ctx.lineWidth = BRAND_WAVE_STROKE * LAUNCH_SCALE * unit;
      NativeBrandLaunch.trace(ctx, points, unit);
      ctx.stroke();
    }
    if (frame.dot > 0.001) {
      const tip = NativeBrandGeometry.pointAt(frame.drawn, frame.stretch, LAUNCH_SCALE, centerX, centerY);
      ctx.globalAlpha = frame.dot;
      ctx.beginPath();
      ctx.arc(tip.x * unit, tip.y * unit, LAUNCH_DOT * LAUNCH_SCALE * unit / 2, 0, Math.PI * 2);
      ctx.fillStyle = '#FFFFFFFF';
      ctx.fill();
      ctx.globalAlpha = 1;
    }
  }

  private static trace(ctx: CanvasRenderingContext2D, points: number[], unit: number): void {
    ctx.beginPath();
    ctx.moveTo(points[0] * unit, points[1] * unit);
    for (let i = 2; i + 1 < points.length; i += 2) {
      ctx.lineTo(points[i] * unit, points[i + 1] * unit);
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.Center }) {
        Stack()
          .width(LAUNCH_SIZE)
          .height(LAUNCH_SIZE)
          .linearGradient({ angle: 135, colors: [['#60CDFB', 0], ['#29A5FC', 0.48], ['#007BFF', 1]] })
        Canvas(this.context)
          .width(LAUNCH_SIZE)
          .height(LAUNCH_SIZE)
          .onReady(() => {
            this.ready = true;
            this.draw(launchFrameAt(this.progress));
          })
      }
      .width(LAUNCH_SIZE)
      .height(LAUNCH_SIZE)
      .borderRadius(LAUNCH_SIZE * 0.24)
      .clip(true)
      .opacity(this.iconOpacity)
      .scale({ x: this.iconScale, y: this.iconScale })
      .shadow({ radius: 34, offsetY: 18, color: '#55007AFF' })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
    .opacity(this.veil)
  }
}
