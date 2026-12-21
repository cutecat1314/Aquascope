import { AnimatorOptions, AnimatorResult } from '@kit.ArkUI';

/** Easing names used by the brand motion; each one is evaluated on linear progress. */
export type NativeEase = 'linear' | 'inOut' | 'out' | 'back';

/**
 * Frame-by-frame driver for the brand motion (design document, "ArkUI 原生实现").
 *
 * Property animation interpolates component attributes only, so values that
 * rebuild geometry — the height of the wave, the drawn part of the line, the
 * launch timeline, the scrolling chart — are driven through the ArkUI Animator
 * instead: every frame calls back with the eased value and the component
 * redraws from it. `loop` is reserved for the progress stroke shown while a
 * connection is being established; nothing else may run forever (§4.6).
 */
export class NativeMotionTween {
  private animator: AnimatorResult | null = null;
  private alive: boolean = true;
  /** Bumped by every start and stop; callbacks of an older animator are ignored. */
  private generation: number = 0;

  /** `back` is the documented damped overshoot cubic-bezier(0.3, 1.4, 0.55, 1). */
  static ease(kind: NativeEase, progress: number): number {
    const p: number = Math.min(1, Math.max(0, progress));
    if (kind === 'inOut') {
      return p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;
    }
    if (kind === 'out') {
      return 1 - Math.pow(1 - p, 3);
    }
    if (kind === 'back') {
      return NativeMotionTween.bezier(p, 0.3, 1.4, 0.55, 1);
    }
    return p;
  }

  /**
   * Runs `map` with the linear progress 0 → 1 over `duration` ms and calls
   * `done` after the final frame. Starting again replaces the running tween.
   */
  start(ui: UIContext, duration: number, map: (progress: number) => void, loop: boolean,
    done?: () => void): void {
    this.stop();
    const generation: number = this.generation;
    const options: AnimatorOptions = {
      duration: duration,
      easing: 'linear',
      delay: 0,
      fill: 'forwards',
      direction: 'normal',
      iterations: loop ? -1 : 1,
      begin: 0,
      end: 1
    };
    // The frame and finish callbacks belong to the result, not to the options.
    const animator: AnimatorResult = ui.createAnimator(options);
    // A cancelled animator can still deliver one late frame — a looping one
    // does so at its next loop start. Only the current generation may touch
    // the component, so such a frame cannot repaint it behind the new tween.
    animator.onFrame = (progress: number) => {
      if (this.alive && generation === this.generation) {
        map(progress);
      }
    };
    animator.onFinish = () => {
      if (!this.alive || generation !== this.generation) {
        return;
      }
      map(1);
      if (done !== undefined) {
        done();
      }
    };
    this.animator = animator;
    animator.play();
  }

  /** Stops where the last frame left the value; `done` is not called. */
  stop(): void {
    this.generation++;
    const running: AnimatorResult | null = this.animator;
    this.animator = null;
    if (running !== null) {
      running.cancel();
    }
  }

  /** The component is going away: later frames are ignored. */
  dispose(): void {
    this.alive = false;
    this.stop();
  }

  private static bezier(progress: number, x1: number, y1: number, x2: number, y2: number): number {
    if (progress <= 0) {
      return 0;
    }
    if (progress >= 1) {
      return 1;
    }
    let low: number = 0;
    let high: number = 1;
    let t: number = progress;
    for (let i = 0; i < 24; i++) {
      t = (low + high) / 2;
      const m: number = 1 - t;
      const x: number = 3 * m * m * t * x1 + 3 * m * t * t * x2 + t * t * t;
      if (x < progress) {
        low = t;
      } else {
        high = t;
      }
    }
    const rest: number = 1 - t;
    return 3 * rest * rest * t * y1 + 3 * rest * t * t * y2 + t * t * t;
  }
}
