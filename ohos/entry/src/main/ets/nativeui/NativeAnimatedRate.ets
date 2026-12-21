import { NativeMotionTween } from './NativeMotionTween';
import { NativeUiTheme } from './NativeUiTheme';

/** A readout split into its number and the rest of the text, e.g. "1.2 MB/s". */
export class RateParts {
  value: number;
  suffix: string;
  digits: number;

  constructor(value: number, suffix: string, digits: number) {
    this.value = value;
    this.suffix = suffix;
    this.digits = digits;
  }
}

/** "1.2 MB/s" → 1.2, " MB/s", 1; text without a number is not interpolated. */
export function parseRate(text: string): RateParts | null {
  const match: RegExpMatchArray | null = text.match(/^(\d+(?:\.\d+)?)(\s.*)$/);
  if (match === null) {
    return null;
  }
  const number: string = match[1];
  const dot: number = number.indexOf('.');
  return new RateParts(Number.parseFloat(number), match[2], dot < 0 ? 0 : number.length - dot - 1);
}

/**
 * Numeric readout (design document, "全局动效规范 · 数字变化").
 *
 * The number interpolates to its new value over 300 ms while the unit stays
 * the same; a unit change, a placeholder such as "—" and reduce-motion are
 * shown at once.
 */
@Component
export struct NativeAnimatedRate {
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @Prop @Watch('onText') text: string = '—';
  @Prop textSize: number = 20;
  @Prop textColor: ResourceColor = Color.Black;
  @State private shown: string = '—';
  private tween: NativeMotionTween = new NativeMotionTween();

  aboutToAppear(): void {
    this.shown = this.text;
  }

  aboutToDisappear(): void {
    this.tween.dispose();
  }

  onText(): void {
    const next: RateParts | null = parseRate(this.text);
    const current: RateParts | null = parseRate(this.shown);
    if (this.reduceMotion || next === null || current === null || next.suffix !== current.suffix ||
      Math.abs(next.value - current.value) < 0.05) {
      this.tween.stop();
      this.shown = this.text;
      return;
    }
    const from: number = current.value;
    const to: number = next.value;
    this.tween.start(this.getUIContext(), NativeUiTheme.MOTION_NUMBER, (progress: number) => {
      this.shown = (from + (to - from) * NativeMotionTween.ease('out', progress)).toFixed(next.digits) + next.suffix;
    }, false, () => { this.shown = this.text; });
  }

  build() {
    Text(this.shown)
      .fontSize(this.textSize)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.textColor)
      .maxLines(1)
  }
}
