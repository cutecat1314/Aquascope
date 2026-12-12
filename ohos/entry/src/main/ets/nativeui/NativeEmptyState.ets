import { NativeUiTheme } from './NativeUiTheme';

/** Consistent explanation and recovery action for empty libraries and no-result views. */
@Component
export struct NativeEmptyState {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @Prop title: ResourceStr = '';
  @Prop hint: ResourceStr = '';
  @Prop actionLabel: ResourceStr = '';
  @Prop disabled: boolean = false;
  symbol: Resource = $r('sys.symbol.info_circle');
  onAction: () => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      SymbolGlyph(this.symbol).fontSize(32).fontColor([$r('app.color.native_muted')])
        .accessibilityLevel('no').margin({ bottom: 4 })
      Text(this.title).fontSize(NativeUiTheme.BODY).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text')).textAlign(TextAlign.Center).width('100%')
      if (this.hint !== '') {
        Text(this.hint).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
          .textAlign(TextAlign.Center).maxLines(5).width('100%')
      }
      if (this.actionLabel !== '') {
        Button(this.actionLabel).fontSize(NativeUiTheme.CAPTION)
          .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN })
          .padding({ left: 20, right: 20 }).borderRadius(NativeUiTheme.RADIUS_PILL)
          .fontColor(this.accent).backgroundColor(this.tint)
          .enabled(!this.disabled).onClick(() => this.onAction())
          .margin({ top: 4 })
      }
    }.alignItems(HorizontalAlign.Center).justifyContent(FlexAlign.Center)
      .padding({ left: NativeUiTheme.EMPTY_PADDING, right: NativeUiTheme.EMPTY_PADDING,
        top: NativeUiTheme.EMPTY_PADDING + 16, bottom: NativeUiTheme.EMPTY_PADDING + 16 })
      .width('100%')
  }
}
