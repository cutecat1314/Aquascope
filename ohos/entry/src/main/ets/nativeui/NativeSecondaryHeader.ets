import { NativeUiTheme } from './NativeUiTheme';

@Component
export struct NativeSecondaryHeader {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @Prop title: ResourceStr = '';
  @Prop action: ResourceStr = '';
  @Prop disabled: boolean = false;
  onBack: () => void = (): void => {};
  onAction: () => void = (): void => {};
  build() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(24).fontColor([$r('app.color.native_text')])
      }
        .width(NativeUiTheme.TOUCH_MIN).height(NativeUiTheme.TOUCH_MIN)
        .backgroundColor(Color.Transparent)
        .accessibilityText($r('app.string.native_back')).onClick(() => this.onBack())
      Text(this.title).fontSize(17).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center)
        .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.action !== '') {
        Button(this.action).fontSize(NativeUiTheme.BODY - 1)
          .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).padding({ left: 14, right: 14 })
          .constraintSize({ minWidth: 56, maxWidth: 120 }).borderRadius(NativeUiTheme.RADIUS_PILL)
          .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.disabled).onClick(() => this.onAction())
      } else { Blank().width(NativeUiTheme.TOUCH_MIN) }
    }.padding({ left: 8, right: 12, top: 6, bottom: 6 }).width('100%')
      .backgroundColor($r('app.color.native_surface'))
  }
}
