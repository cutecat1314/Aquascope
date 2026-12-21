import { NativeMotionTween } from './NativeMotionTween';
import { NativeUiTheme } from './NativeUiTheme';

/** Samples kept on screen; the newest one sits on the right edge. */
const CHART_SLOTS: number = 60;
/** Room for the 2 vp stroke at the top and bottom. */
const CHART_PADDING: number = 4;
/** Documented series colours, drawn in this order: upload #786BFF, download #008CFF. */
const CHART_RGB: string[] = ['120, 107, 255', '0, 140, 255'];

/**
 * True when `next` is `shown` shifted left by one sample with a new tail: the
 * oldest sample is dropped, so `next[i]` is `shown[i + 1]`. The series either
 * grows by one or, once the window is full, keeps its length.
 */
export function chartFollows(shown: number[], next: number[]): boolean {
  if (shown.length === 0 || (next.length !== shown.length && next.length !== shown.length + 1)) {
    return false;
  }
  for (let i = 0; i + 1 < shown.length; i++) {
    if (shown[i + 1] !== next[i]) {
      return false;
    }
  }
  return true;
}

/** Sampled maximum; never below 1 KB so an idle series stays on the baseline. */
export function chartMaximum(down: number[], up: number[]): number {
  let max: number = 1024;
  for (let i = 0; i < down.length; i++) {
    max = Math.max(max, down[i]);
  }
  for (let i = 0; i < up.length; i++) {
    max = Math.max(max, up[i]);
  }
  return max;
}

/**
 * X of sample `index` of a `count`-sample series. While a new sample scrolls
 * in (`shift` 0 → 1) the shown samples sit one slot to the right of their
 * final place and the incoming sample (index `count`) is still beyond the
 * right edge.
 */
export function chartX(index: number, count: number, shift: number, width: number): number {
  return (CHART_SLOTS - count + index - shift) * width / (CHART_SLOTS - 1);
}

/** Y of a value, clamped to the sampled maximum ("避免曲线超出采样极值"). */
export function chartY(value: number, max: number, height: number): number {
  return height - CHART_PADDING - Math.min(1, Math.max(0, value / max)) * (height - CHART_PADDING * 2);
}

/**
 * Live traffic chart (design document, "全局动效规范 · 实时流量图表").
 *
 * Download is #008CFF, upload is #786BFF, and the area under each curve fades
 * from 15 % to 0 %. Every 1000 ms sample scrolls the series to the left over
 * 800 ms, so the line moves continuously instead of jumping; values are
 * clamped to the sampled maximum. Exact figures stay in the readouts.
 */
@Component
export struct NativeTrafficChart {
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @Prop @Watch('onSamples') down: number[] = [];
  @Prop @Watch('onSamples') up: number[] = [];
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private tween: NativeMotionTween = new NativeMotionTween();
  private ready: boolean = false;
  private shownDown: number[] = [];
  private shownUp: number[] = [];
  private incomingDown: number = 0;
  private incomingUp: number = 0;
  /** A new sample is being scrolled in from the right. */
  private scrolling: boolean = false;
  private progress: number = 1;
  private scaleFrom: number = 1024;
  private scaleTo: number = 1024;

  aboutToAppear(): void {
    this.accept(this.down.slice(), this.up.slice(), false);
  }

  aboutToDisappear(): void {
    this.tween.dispose();
  }

  onSamples(): void {
    const down: number[] = this.down.slice();
    const up: number[] = this.up.slice();
    const scrolls: boolean = !this.scrolling && chartFollows(this.shownDown, down) && chartFollows(this.shownUp, up);
    this.accept(down, up, scrolls && !this.reduceMotion);
  }

  /**
   * Takes a new series. A one-sample shift is scrolled in; the first fill, a
   * reset or a non-contiguous jump is drawn as it is.
   */
  private accept(down: number[], up: number[], scroll: boolean): void {
    this.scaleFrom = this.scaleTo;
    this.scaleTo = chartMaximum(down, up);
    if (!scroll || !this.ready) {
      this.tween.stop();
      this.commit(down, up);
      return;
    }
    this.incomingDown = down[down.length - 1];
    this.incomingUp = up[up.length - 1];
    this.scrolling = true;
    this.progress = 0;
    this.tween.start(this.getUIContext(), NativeUiTheme.MOTION_CHART, (progress: number) => {
      this.progress = progress;
      this.draw();
    }, false, () => { this.commit(down, up); });
  }

  private commit(down: number[], up: number[]): void {
    this.shownDown = down;
    this.shownUp = up;
    this.scrolling = false;
    this.progress = 1;
    this.scaleFrom = this.scaleTo;
    this.draw();
  }

  private draw(): void {
    if (!this.ready) {
      return;
    }
    const width: number = this.context.width;
    const height: number = this.context.height;
    this.context.clearRect(0, 0, width, height);
    if (this.shownDown.length === 0 || width <= 0 || height <= 0) {
      return;
    }
    const max: number = this.scaleFrom + (this.scaleTo - this.scaleFrom) * (this.scrolling ? this.progress : 1);
    this.series(this.shownUp, this.incomingUp, CHART_RGB[0], width, height, max);
    this.series(this.shownDown, this.incomingDown, CHART_RGB[1], width, height, max);
  }

  private series(values: number[], incoming: number, rgb: string, width: number, height: number, max: number): void {
    const ctx: CanvasRenderingContext2D = this.context;
    const count: number = values.length;
    const shift: number = this.scrolling ? this.progress : 0;
    const last: number = this.scrolling ? count : count - 1;
    ctx.beginPath();
    ctx.moveTo(chartX(0, count, shift, width), chartY(values[0], max, height));
    for (let i = 1; i < count; i++) {
      ctx.lineTo(chartX(i, count, shift, width), chartY(values[i], max, height));
    }
    if (this.scrolling) {
      ctx.lineTo(chartX(count, count, shift, width), chartY(incoming, max, height));
    }
    ctx.lineWidth = 2;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    ctx.strokeStyle = `rgb(${rgb})`;
    ctx.stroke();
    // Area under the curve: 15 % at the top fading to 0 % at the baseline.
    ctx.lineTo(chartX(last, count, shift, width), height);
    ctx.lineTo(chartX(0, count, shift, width), height);
    ctx.closePath();
    const fill = ctx.createLinearGradient(0, 0, 0, height);
    fill.addColorStop(0, `rgba(${rgb}, 0.15)`);
    fill.addColorStop(1, `rgba(${rgb}, 0)`);
    ctx.fillStyle = fill;
    ctx.fill();
  }

  build() {
    Canvas(this.context)
      .width('100%')
      .height(56)
      .accessibilityLevel('no')
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }
}
