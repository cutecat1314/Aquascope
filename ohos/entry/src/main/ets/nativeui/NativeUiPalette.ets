/** Derive display colors from the saved accent; never rewrite the preference. */
export class NativeUiPalette {
  /**
   * Accent text is drawn on this track and on a 10% accent blend over it.
   * The tinted chip is usually the binding contrast case; the darker/lighter
   * page and card surfaces are checked by the resource contrast test.
   */
  private static readonly DARK_TRACK: number[] = [38, 43, 51];
  /** Light native_track used by segmented groups and tinted action chips. */
  private static readonly LIGHT_TRACK: number[] = [236, 240, 246];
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
  private static contrast(foreground: number[], background: number[], dark: boolean): number {
    const first: number = NativeUiPalette.luminance(foreground[0], foreground[1], foreground[2]);
    const second: number = NativeUiPalette.luminance(background[0], background[1], background[2]);
    return dark ? (first + 0.05) / (second + 0.05) : (second + 0.05) / (first + 0.05);
  }

  static accent(saved: string, dark: boolean): string {
    const rgb: number = Number.parseInt(saved.substring(3), 16);
    const red: number = (rgb >>> 16) & 255, green: number = (rgb >>> 8) & 255, blue: number = rgb & 255;
    const background: number[] = dark ? NativeUiPalette.DARK_TRACK : NativeUiPalette.LIGHT_TRACK;
    // Dark themes lighten toward white; light themes deepen toward black.
    for (let step: number = 0; step <= 80; step++) {
      const mix: number = step / 80;
      const target: number = dark ? 255 : 0;
      const channels: number[] = [
        Math.round(red + (target - red) * mix),
        Math.round(green + (target - green) * mix),
        Math.round(blue + (target - blue) * mix)
      ];
      const tint: number[] = channels.map((value: number, index: number) =>
        Math.round(value * 0.1 + background[index] * 0.9));
      if (NativeUiPalette.contrast(channels, background, dark) >= 4.5 &&
        NativeUiPalette.contrast(channels, tint, dark) >= 4.5) {
        return '#FF' + channels.map((value: number) => value.toString(16).padStart(2, '0')).join('').toUpperCase();
      }
    }
    return dark ? '#FFFFFFFF' : '#FF000000';
  }
  static onAction(saved: string): string {
    const rgb: number = Number.parseInt(saved.substring(3), 16);
    const light: number = NativeUiPalette.luminance((rgb >>> 16) & 255, (rgb >>> 8) & 255, rgb & 255);
    return (light + 0.05) / 0.05 >= 1.05 / (light + 0.05) ? '#FF000000' : '#FFFFFFFF';
  }
}
