import { NativeUiTheme } from './NativeUiTheme';

/** A single selectable segment; @Prop keeps highlight and accessibility state observable. */
@Component
export struct NativeSegmentButton {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @Prop label: Resource = $r('app.string.native_full_search');
  @Prop selected: boolean = false;
  @Prop expanded: boolean = true;
  onChoose: () => void = (): void => {};

  build() {
    Button(this.label)
      .layoutWeight(this.expanded ? 1 : 0)
      .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN })
      .fontSize(NativeUiTheme.MICRO)
      .padding(this.expanded ? { left: 8, right: 8 } : { left: 14, right: 14 })
      .borderRadius(NativeUiTheme.RADIUS_SMALL)
      .fontColor(this.selected ? this.accent : $r('app.color.native_muted'))
      .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
      .backgroundColor(this.selected ? $r('app.color.native_surface') : Color.Transparent)
      .accessibilityText(this.label).accessibilitySelected(this.selected)
      .onClick(() => this.onChoose())
  }
}
