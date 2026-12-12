/** Shared layout and typography tokens so every screen follows one visual system. */
export class NativeUiTheme {
  /** Registered in EntryAbility from rawfile/fonts so code and hex views stay aligned. */
  static readonly MONO: string = 'NativeMono';
  static readonly PAGE_MARGIN: number = 16;
  /** Tablet and foldable screens keep the phone column centered instead of stretching. */
  static readonly MAX_WIDTH: number = 960;
  static readonly CARD_RADIUS: number = 16;
  static readonly CARD_PADDING: number = 16;
  static readonly LIST_SPACE: number = 12;
  static readonly TOUCH_MIN: number = 44;
  static readonly RADIUS_SMALL: number = 10;
  static readonly RADIUS_PILL: number = 22;
  static readonly ICON_TILE: number = 36;
  static readonly EMPTY_PADDING: number = 32;
  static readonly TITLE_LARGE: number = 24;
  static readonly TITLE: number = 20;
  static readonly BODY: number = 15;
  static readonly CAPTION: number = 13;
  static readonly MICRO: number = 12;
  /**
   * System font scale is clamped to this window before any screen lays out, so
   * dense traffic rows, toolbars and fixed height chrome stay readable instead
   * of overflowing. EntryAbility applies this through ApplicationContext;
   * the HarmonyOS 6.0 / API 20 floor needs no API 26 local-environment API.
   */
  static readonly FONT_SCALE_MIN: number = 0.9;
  static readonly FONT_SCALE_MAX: number = 1.3;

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
