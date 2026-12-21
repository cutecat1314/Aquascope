/** Shared layout and typography tokens so every screen follows one visual system. */
export class NativeUiTheme {
  /** Registered in EntryAbility from rawfile/fonts so code and hex views stay aligned. */
  static readonly MONO: string = 'NativeMono';
  static readonly PAGE_MARGIN: number = 16;
  /** Tablet and foldable screens keep the phone column centered instead of stretching. */
  static readonly MAX_WIDTH: number = 960;
  /** Radius and padding follow the design spec (§4.5): 20 for normal cards, 24 for hero cards. */
  static readonly CARD_RADIUS: number = 20;
  static readonly CARD_RADIUS_LARGE: number = 24;
  static readonly CARD_PADDING: number = 20;
  static readonly CARD_PADDING_LARGE: number = 24;
  static readonly CARD_PADDING_SMALL: number = 12;
  static readonly LIST_SPACE: number = 12;
  static readonly SECTION_SPACE: number = 16;
  static readonly TOUCH_MIN: number = 48;
  static readonly RADIUS_SMALL: number = 14;
  static readonly RADIUS_PILL: number = 22;
  static readonly ICON_TILE: number = 40;
  static readonly EMPTY_PADDING: number = 32;
  /** Search fields and list rows keep the spec's 44 / 56 minimums. */
  static readonly SEARCH_HEIGHT: number = 44;
  static readonly ROW_MIN: number = 56;
  static readonly DISPLAY: number = 36;
  static readonly TITLE_LARGE: number = 32;
  static readonly TITLE: number = 24;
  static readonly TITLE_SMALL: number = 20;
  static readonly CARD_TITLE: number = 17;
  static readonly BODY: number = 16;
  static readonly BODY_MEDIUM: number = 14;
  static readonly CAPTION: number = 12;
  static readonly DATA: number = 20;
  static readonly MICRO: number = 11;
  /**
   * System font scale is clamped to this window before any screen lays out, so
   * dense traffic rows, toolbars and fixed height chrome stay readable instead
   * of overflowing. EntryAbility applies this through ApplicationContext;
   * the HarmonyOS 6.0 / API 20 floor needs no API 26 local-environment API.
   */
  static readonly FONT_SCALE_MIN: number = 0.9;
  static readonly FONT_SCALE_MAX: number = 1.3;

  /**
   * Motion follows the brand spec (§品牌动效): one-shot state changes only.
   * Durations stay inside 100–300 ms and nothing loops; the reduce-motion
   * preference collapses every value below to 0 through {@link duration}.
   * The one documented exception is the progress stroke that is drawn while
   * a connection is being established (§4.6 allows a pulse or progress
   * animation during connecting, never in the connected state).
   */
  static readonly MOTION_PRESS: number = 120;
  static readonly MOTION_STATE: number = 200;
  static readonly MOTION_NAV: number = 220;
  static readonly MOTION_PAGE: number = 250;
  static readonly MOTION_CONNECT: number = 300;
  static readonly MOTION_DRAW: number = 640;
  static readonly REVEAL_OFFSET: number = 6;
  /** Brand pulse: press 150 ms, amplitude 450 ms, reveal 300 ms, damped settle 600 ms. */
  static readonly MOTION_PRESS_PULSE: number = 150;
  static readonly MOTION_REVEAL: number = 300;
  static readonly MOTION_PULSE: number = 450;
  static readonly MOTION_SETTLE: number = 600;
  /** One pass of the connecting stroke (1.1 s), repeated only while connecting. */
  static readonly MOTION_SCAN: number = 1100;
  /** Error shake: 0.28 s, twice. */
  static readonly MOTION_SHAKE: number = 560;
  /** Launch timeline 1.6 s, then 200 ms to hand over to the home page. */
  static readonly MOTION_LAUNCH: number = 1600;
  static readonly MOTION_LAUNCH_EXIT: number = 200;
  /** Traffic chart: 800 ms scroll per 1000 ms sample. */
  static readonly MOTION_CHART: number = 800;
  /** Readouts interpolate their number over 300 ms. */
  static readonly MOTION_NUMBER: number = 300;

  static duration(reduceMotion: boolean, value: number): number {
    return reduceMotion ? 0 : value;
  }

  static clampFontScale(value?: number): number {
    const scale: number = value !== undefined && value > 0 ? value : 1;
    return Math.min(NativeUiTheme.FONT_SCALE_MAX, Math.max(NativeUiTheme.FONT_SCALE_MIN, scale));
  }
  /** Rows kept in memory beyond the viewport for the lazy traffic list. */
  static readonly LIST_CACHE: number = 8;
  /** Newest WebSocket frames rendered by the session list; older ones stay in the native session. */
  static readonly WS_RENDER_LIMIT: number = 200;
}

/** Surface card for column based rows and grouped blocks. */
export class NativeCardModifier implements AttributeModifier<ColumnAttribute> {
  applyNormalAttribute(instance: ColumnAttribute): void {
    instance.width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.CARD_RADIUS);
  }
}

/** Surface card for row based list entries. */
export class NativeRowCardModifier implements AttributeModifier<RowAttribute> {
  applyNormalAttribute(instance: RowAttribute): void {
    instance.width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.CARD_RADIUS);
  }
}

/** Group heading above a card list. */
export class NativeSectionTitleModifier implements AttributeModifier<TextAttribute> {
  applyNormalAttribute(instance: TextAttribute): void {
    instance.fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.native_muted')).width('100%')
      .padding({ left: 4, top: 4, bottom: 0 });
  }
}
