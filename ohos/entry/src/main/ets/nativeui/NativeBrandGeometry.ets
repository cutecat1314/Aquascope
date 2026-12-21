/**
 * Geometry of the brand waveform (design document, appendix "Aqua Pulse").
 *
 * One 512 canvas is shared by the app icon generator (tool/gen_brand_assets.py)
 * and every in-app pulse, so the launcher icon and the animation never drift.
 * The helper is pure: it flattens the brand path once and then answers
 * arc-length questions — how long the line is at a given height, where the
 * point at 37 % of it sits, and which part of it is drawn so far.
 */

/** Side of the square canvas the brand path is authored on. */
export const BRAND_WAVE_VIEWBOX: number = 512;
/** White line width on the 512 canvas, with round caps and joins. */
export const BRAND_WAVE_STROKE: number = 21;
/** Resting line: the idle pulse and every scaled wave collapse onto this y. */
export const BRAND_WAVE_BASELINE: number = 248.5;
export const BRAND_WAVE_PATH: string =
  'M83 248.5 H138 C150 248.5 155 242 161 230 L181 191 C189 174 197 172 203 193 ' +
  'L229 292 C235 314 242 313 250 293 L261 265 C265 254 270 248.5 280 248.5 ' +
  'H296 C304 248.5 309 244 315 237 C325 224 334 224 345 237 C352 245 356 248.5 365 248.5 H428';

/** A point on the 512 canvas. */
export class BrandPoint {
  x: number;
  y: number;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }
}

/** One command of the brand path (`M`, `H`, `L` or `C`) with its absolute numbers. */
class BrandCommand {
  letter: string;
  values: number[];

  constructor(letter: string, values: number[]) {
    this.letter = letter;
    this.values = values;
  }
}

/**
 * Arc-length helpers for the brand wave.
 *
 * `height` scales every y around the baseline. The points are rebuilt instead
 * of stretched, so the stroke keeps its width at any amplitude (the document
 * asks for a constant line width on the live waveform).
 */
export class NativeBrandGeometry {
  /** Samples per cubic segment; 24 keeps the chord error far below one vp. */
  private static readonly CURVE_STEPS: number = 24;
  private static parsed: BrandCommand[] = [];
  /** Flattened line as x0, y0, x1, y1, … on the unscaled canvas. */
  private static line: number[] = [];
  private static built: boolean = false;

  /** Bounding-box centre of the unscaled wave; the icon generator centres on it too. */
  static centerX(): number {
    NativeBrandGeometry.ensure();
    return NativeBrandGeometry.middle(true);
  }

  static centerY(): number {
    NativeBrandGeometry.ensure();
    return NativeBrandGeometry.middle(false);
  }

  /** Arc length of the wave when its height is scaled by `height`. */
  static arcLength(height: number = 1): number {
    NativeBrandGeometry.ensure();
    const line: number[] = NativeBrandGeometry.line;
    let total: number = 0;
    for (let i = 0; i + 3 < line.length; i += 2) {
      const dx: number = line[i + 2] - line[i];
      const dy: number = (line[i + 3] - line[i + 1]) * height;
      total += Math.sqrt(dx * dx + dy * dy);
    }
    return total;
  }

  /**
   * The part of the wave between two arc-length fractions (0 = left end,
   * 1 = right end) as x0, y0, x1, y1, … on the 512 canvas, rounded to 0.01.
   * The point (`centerX`, `centerY`) of the wave lands on the canvas centre and
   * everything is scaled by `scale` around it. An empty window returns an
   * empty list; a point that repeats the previous one is dropped.
   */
  static polyline(from: number, to: number, height: number = 1, scale: number = 1,
    centerX: number = 256, centerY: number = 256): number[] {
    NativeBrandGeometry.ensure();
    const points: number[] = [];
    const start: number = Math.min(1, Math.max(0, from));
    const end: number = Math.min(1, Math.max(0, to));
    if (end - start < 0.0005) {
      return points;
    }
    const line: number[] = NativeBrandGeometry.line;
    const total: number = NativeBrandGeometry.arcLength(height);
    const a: number = start * total;
    const b: number = end * total;
    let walked: number = 0;
    for (let i = 0; i + 3 < line.length; i += 2) {
      const x0: number = line[i];
      const y0: number = line[i + 1];
      const dx: number = line[i + 2] - x0;
      const dy: number = line[i + 3] - y0;
      const span: number = Math.sqrt(dx * dx + dy * dy * height * height);
      if (span > 0 && walked + span >= a && walked <= b) {
        const t0: number = Math.max(0, (a - walked) / span);
        const t1: number = Math.min(1, (b - walked) / span);
        // The start point is only needed for the first piece or a clipped
        // window; otherwise it repeats the end point of the previous piece.
        if (points.length === 0 || t0 > 0) {
          NativeBrandGeometry.push(points,
            NativeBrandGeometry.placeX(x0 + dx * t0, scale, centerX),
            NativeBrandGeometry.placeY(y0 + dy * t0, height, scale, centerY));
        }
        NativeBrandGeometry.push(points,
          NativeBrandGeometry.placeX(x0 + dx * t1, scale, centerX),
          NativeBrandGeometry.placeY(y0 + dy * t1, height, scale, centerY));
      }
      walked += span;
      if (walked >= b) {
        break;
      }
    }
    return points;
  }

  /** Point at `fraction` of the arc length, placed like {@link polyline}. */
  static pointAt(fraction: number, height: number = 1, scale: number = 1,
    centerX: number = 256, centerY: number = 256): BrandPoint {
    NativeBrandGeometry.ensure();
    const line: number[] = NativeBrandGeometry.line;
    const target: number = Math.min(1, Math.max(0, fraction)) * NativeBrandGeometry.arcLength(height);
    let walked: number = 0;
    for (let i = 0; i + 3 < line.length; i += 2) {
      const x0: number = line[i];
      const y0: number = line[i + 1];
      const dx: number = line[i + 2] - x0;
      const dy: number = line[i + 3] - y0;
      const span: number = Math.sqrt(dx * dx + dy * dy * height * height);
      if (span > 0 && walked + span >= target) {
        const t: number = (target - walked) / span;
        return new BrandPoint(NativeBrandGeometry.placeX(x0 + dx * t, scale, centerX),
          NativeBrandGeometry.placeY(y0 + dy * t, height, scale, centerY));
      }
      walked += span;
    }
    const last: number = line.length - 2;
    return new BrandPoint(NativeBrandGeometry.placeX(line[last], scale, centerX),
      NativeBrandGeometry.placeY(line[last + 1], height, scale, centerY));
  }

  private static placeX(x: number, scale: number, centerX: number): number {
    return (x - centerX) * scale + BRAND_WAVE_VIEWBOX / 2;
  }

  private static placeY(y: number, height: number, scale: number, centerY: number): number {
    return (BRAND_WAVE_BASELINE + (y - BRAND_WAVE_BASELINE) * height - centerY) * scale + BRAND_WAVE_VIEWBOX / 2;
  }

  private static push(points: number[], x: number, y: number): void {
    const px: number = Math.round(x * 100) / 100;
    const py: number = Math.round(y * 100) / 100;
    const count: number = points.length;
    if (count >= 2 && points[count - 2] === px && points[count - 1] === py) {
      return;
    }
    points.push(px, py);
  }

  private static middle(horizontal: boolean): number {
    const line: number[] = NativeBrandGeometry.line;
    let low: number = Number.MAX_VALUE;
    let high: number = -Number.MAX_VALUE;
    for (let i = horizontal ? 0 : 1; i < line.length; i += 2) {
      low = Math.min(low, line[i]);
      high = Math.max(high, line[i]);
    }
    return (low + high) / 2;
  }

  private static ensure(): void {
    if (NativeBrandGeometry.built) {
      return;
    }
    NativeBrandGeometry.parsed = NativeBrandGeometry.parse();
    NativeBrandGeometry.line = NativeBrandGeometry.flatten();
    NativeBrandGeometry.built = true;
  }

  /** Splits the brand path into its absolute `M` / `H` / `L` / `C` commands. */
  private static parse(): BrandCommand[] {
    const source: string = BRAND_WAVE_PATH;
    const parsed: BrandCommand[] = [];
    let index: number = 0;
    let letter: string = '';
    let values: number[] = [];
    const flush = (): void => {
      if (letter.length > 0) {
        parsed.push(new BrandCommand(letter, values));
        values = [];
      }
    };
    while (index < source.length) {
      const char: string = source.charAt(index);
      if (char === ' ' || char === ',') {
        index++;
        continue;
      }
      if ('MHLC'.indexOf(char) >= 0) {
        flush();
        letter = char;
        index++;
        continue;
      }
      const start: number = index;
      while (index < source.length && '0123456789.-+'.indexOf(source.charAt(index)) >= 0) {
        index++;
      }
      values.push(Number.parseFloat(source.substring(start, index)));
    }
    flush();
    return parsed;
  }

  private static flatten(): number[] {
    const points: number[] = [];
    let x: number = 0;
    let y: number = 0;
    for (const command of NativeBrandGeometry.parsed) {
      const v: number[] = command.values;
      if (command.letter === 'M' || command.letter === 'L') {
        x = v[0];
        y = v[1];
        points.push(x);
        points.push(y);
      } else if (command.letter === 'H') {
        x = v[0];
        points.push(x);
        points.push(y);
      } else if (command.letter === 'C') {
        for (let step = 1; step <= NativeBrandGeometry.CURVE_STEPS; step++) {
          const t: number = step / NativeBrandGeometry.CURVE_STEPS;
          const m: number = 1 - t;
          points.push(m * m * m * x + 3 * m * m * t * v[0] + 3 * m * t * t * v[2] + t * t * t * v[4]);
          points.push(m * m * m * y + 3 * m * m * t * v[1] + 3 * m * t * t * v[3] + t * t * t * v[5]);
        }
        x = v[4];
        y = v[5];
      }
    }
    return points;
  }
}
