/**
 * Traffic-driven amplitude of the pulse (design document, "流量驱动波形").
 *
 * The documented controller maps the combined upload + download speed through
 * a log10 normalisation and then keeps 75 % of the previous amplitude on every
 * update, so one noisy sample cannot make the wave jump. Exact figures stay in
 * the speed readouts and the chart; the wave only carries the trend.
 */
export class NativePulseController {
  /** Height of a connected but idle tunnel (documented standby value). */
  static readonly REST: number = 0.75;
  private amplitude: number = NativePulseController.REST;

  /** Feeds one traffic sample and returns the smoothed height (0.75 – 1.15). */
  update(upload: number, download: number): number {
    const speed: number = NativePulseController.speed(upload, download);
    const normalized: number = Math.min(1, Math.log10(1 + speed / 1024) / 4.5);
    const target: number = NativePulseController.REST + normalized * 0.4;
    this.amplitude = this.amplitude * 0.75 + target * 0.25;
    return this.amplitude;
  }

  reset(): void {
    this.amplitude = NativePulseController.REST;
  }

  private static speed(upload: number, download: number): number {
    const total: number = upload + download;
    return Number.isFinite(total) && total > 0 ? total : 0;
  }
}
