/** Derive display colors from the saved accent; never rewrite the preference. */
export class NativeUiPalette {
  /**
   * Lightest dark surface the accent is drawn on (dark native_track). Contrast
   * only improves on the darker background and surface, so this is the binding
   * case for the 4.5:1 guarantee.
   */
  private static readonly DARK_TRACK: number[] = [38, 43, 51];
  private static luminance(red: number, green: number, blue: number): number {
    const channels: number[] = [red, green, blue].map((value: number) => {
      const channel: number = value / 255;
      return channel <= 0.04045 ? channel / 12.92 : Math.pow((channel + 0.055) / 1.055, 2.4);
    });
    return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
  }
  static isDark(color: number): boolean {
    return NativeUiPalette.luminance((color >>> 16) & 255, (color >>> 8) & 255, color & 255) < 0.25;
  }
  static accent(saved: string, dark: boolean): string {
    if (!dark) return saved;
    const rgb: number = Number.parseInt(saved.substring(3), 16);
    const red: number = (rgb >>> 16) & 255, green: number = (rgb >>> 8) & 255, blue: number = rgb & 255;
    const surface: number = NativeUiPalette.luminance(NativeUiPalette.DARK_TRACK[0],
      NativeUiPalette.DARK_TRACK[1], NativeUiPalette.DARK_TRACK[2]);
    for (let step: number = 0; step <= 20; step++) {
      const mix: number = step / 20;
      const r: number = Math.round(red + (255 - red) * mix);
      const g: number = Math.round(green + (255 - green) * mix);
      const b: number = Math.round(blue + (255 - blue) * mix);
      if ((NativeUiPalette.luminance(r, g, b) + 0.05) / (surface + 0.05) >= 4.5) {
        return '#FF' + [r, g, b].map((value: number) => value.toString(16).padStart(2, '0')).join('').toUpperCase();
      }
    }
    return '#FFFFFFFF';
  }
  static onAction(saved: string): string {
    const rgb: number = Number.parseInt(saved.substring(3), 16);
    const light: number = NativeUiPalette.luminance((rgb >>> 16) & 255, (rgb >>> 8) & 255, rgb & 255);
    return (light + 0.05) / 0.05 >= 1.05 / (light + 0.05) ? '#FF000000' : '#FFFFFFFF';
  }
}
