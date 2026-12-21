import { NativeUiTheme } from './NativeUiTheme';
import { BRAND_WAVE_BASELINE, BRAND_WAVE_PATH, BRAND_WAVE_STROKE, BRAND_WAVE_VIEWBOX, NativeBrandGeometry } from './NativeBrandGeometry';
import { NativeEase, NativeMotionTween } from './NativeMotionTween';

export { BRAND_WAVE_PATH, BRAND_WAVE_STROKE, BRAND_WAVE_VIEWBOX } from './NativeBrandGeometry';

/**
 * Brand waveform from the design document (appendix "Aqua Pulse").
 *
 * `phase` follows the documented state table:
 * - idle: the resting baseline, completely still.
 * - connecting / reconnecting: the line is drawn left to right in a loop.
 * - connected / transfer / standby: the whole line, its height following `amplitude`.
 * - error: the line drops to 40 % height.
 * - disconnecting: the line falls back onto the baseline with a damped overshoot.
 *
 * The line is painted on a Canvas, as the document asks for the live
 * waveform: `Path.commands` is read in px while `Shape.viewPort` is in vp, and
 * a line that changes every frame is repainted instead of rebuilt as a path.
 * The height is applied to the points, so the stroke keeps its width at every
 * amplitude. The loop only runs while a connection is being established; a
 * connected tunnel never keeps an animation running (§4.6). Reduce-motion
 * collapses every phase to its final frame.
 */
@Component
export struct NativeBrandWave {
  @StorageLink('nativeReduceMotion') @Watch('onMotionPreference') reduceMotion: boolean = false;
  @Prop @Watch('onPhaseChange') phase: string = 'idle';
  @Prop @Watch('onAmplitudeChange') amplitude: number = 1;
  @Prop glyphSize: number = 48;
  /** Stroke colour as #AARRGGBB. */
  @Prop tint: string = '#FFFFFFFF';
  @Prop flatTint: ResourceColor = $r('app.color.native_pulse_idle_line');
  @State private waveOpacity: number = 0;
  @State private flatOpacity: number = 1;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  /** Current height of the line; 1 is the brand path. */
  private lineHeight: number = 1;
  /** 0 shows the whole line; 1 → −1 slides a drawing stroke across it. */
  private reveal: number = 0;
  private heightTween: NativeMotionTween = new NativeMotionTween();
  private revealTween: NativeMotionTween = new NativeMotionTween();
  private scanTween: NativeMotionTween = new NativeMotionTween();

  aboutToAppear(): void {
    this.apply(this.phase, false);
  }

  aboutToDisappear(): void {
    this.heightTween.dispose();
    this.revealTween.dispose();
    this.scanTween.dispose();
  }

  onPhaseChange(): void {
    this.apply(this.phase, true);
  }

  onAmplitudeChange(): void {
    if (this.phase === 'connected' || this.phase === 'transfer' || this.phase === 'standby') {
      this.moveHeight(this.amplitude, NativeUiTheme.MOTION_PULSE, 'inOut', this.reduceMotion);
    }
  }

  onMotionPreference(): void {
    this.apply(this.phase, true);
  }

  private apply(phase: string, animate: boolean): void {
    const still: boolean = this.reduceMotion || !animate;
    this.scanTween.stop();
    const idle: boolean = phase === 'idle';
    this.flatOpacity = idle ? 1 : 0;
    this.waveOpacity = idle ? 0 : 1;
    if (idle) {
      this.heightTween.stop();
      this.revealTween.stop();
      this.lineHeight = 1;
      this.reveal = 0;
      this.draw();
      return;
    }
    if (phase === 'connecting' || phase === 'reconnecting') {
      this.moveHeight(1, NativeUiTheme.MOTION_CONNECT, 'inOut', still);
      this.revealTween.stop();
      if (still) {
        this.reveal = 0;
        this.draw();
        return;
      }
      // The stroke starts before the left end and leaves past the right end.
      this.reveal = 1;
      this.scanTween.start(this.getUIContext(), NativeUiTheme.MOTION_SCAN, (progress: number) => {
        this.reveal = 1 - 2 * progress;
        this.draw();
      }, true);
      return;
    }
    this.moveReveal(0, NativeUiTheme.MOTION_REVEAL, still);
    if (phase === 'error') {
      this.moveHeight(0.4, NativeUiTheme.MOTION_CONNECT, 'inOut', still);
    } else if (phase === 'disconnecting') {
      this.moveHeight(0, NativeUiTheme.MOTION_SETTLE, 'back', still);
    } else {
      this.moveHeight(this.amplitude, NativeUiTheme.MOTION_PULSE, 'inOut', still);
    }
  }

  private moveHeight(to: number, duration: number, kind: NativeEase, still: boolean): void {
    const from: number = this.lineHeight;
    if (still || Math.abs(to - from) < 0.001) {
      this.heightTween.stop();
      this.lineHeight = to;
      this.draw();
      return;
    }
    this.heightTween.start(this.getUIContext(), duration, (progress: number) => {
      this.lineHeight = from + (to - from) * NativeMotionTween.ease(kind, progress);
      this.draw();
    }, false);
  }

  private moveReveal(to: number, duration: number, still: boolean): void {
    const from: number = this.reveal;
    if (still || Math.abs(to - from) < 0.001) {
      this.revealTween.stop();
      this.reveal = to;
      this.draw();
      return;
    }
    this.revealTween.start(this.getUIContext(), duration, (progress: number) => {
      this.reveal = from + (to - from) * NativeMotionTween.ease('inOut', progress);
      this.draw();
    }, false);
  }

  private fadeDuration(): number {
    return NativeUiTheme.duration(this.reduceMotion, NativeUiTheme.MOTION_CONNECT);
  }

  /** Repaints the visible window of the wave at its current height. */
  private draw(): void {
    if (!this.ready) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.context;
    ctx.clearRect(0, 0, this.glyphSize, this.glyphSize);
    const points: number[] =
      NativeBrandGeometry.polyline(Math.max(0, -this.reveal), Math.min(1, 1 - this.reveal), this.lineHeight);
    if (points.length < 4) {
      return;
    }
    const unit: number = this.glyphSize / BRAND_WAVE_VIEWBOX;
    ctx.beginPath();
    ctx.moveTo(points[0] * unit, points[1] * unit);
    for (let i = 2; i + 1 < points.length; i += 2) {
      ctx.lineTo(points[i] * unit, points[i + 1] * unit);
    }
    ctx.lineWidth = BRAND_WAVE_STROKE * unit;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.strokeStyle = this.tint;
    ctx.stroke();
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // Idle baseline: the documented resting line, 345 × 6 on the 512 canvas.
      Rect()
        .width(this.glyphSize * 345 / BRAND_WAVE_VIEWBOX)
        .height(Math.max(1.5, this.glyphSize * 6 / BRAND_WAVE_VIEWBOX))
        .borderRadius(this.glyphSize * 3 / BRAND_WAVE_VIEWBOX)
        .fill(this.flatTint)
        .translate({ y: (BRAND_WAVE_BASELINE - BRAND_WAVE_VIEWBOX / 2) * this.glyphSize / BRAND_WAVE_VIEWBOX })
        .opacity(this.flatOpacity)
        .animation({ duration: this.fadeDuration(), curve: Curve.EaseOut })
      Canvas(this.context)
        .width(this.glyphSize)
        .height(this.glyphSize)
        .opacity(this.waveOpacity)
        .animation({ duration: this.fadeDuration(), curve: Curve.EaseOut })
        .onReady(() => {
          this.ready = true;
          this.draw();
        })
    }
    .width(this.glyphSize)
    .height(this.glyphSize)
    .accessibilityLevel('no')
  }
}
