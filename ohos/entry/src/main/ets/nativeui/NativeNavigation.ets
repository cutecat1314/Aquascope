import { NativeUiStore } from './NativeUiStore';
import { NativeUiTheme } from './NativeUiTheme';

@Component
export struct NativeNavigation {
  @StorageLink('nativeUiBottomNavigation') showNavigation: boolean = true;
  @StorageLink('nativeUiImeOpen') imeOpen: boolean = false;
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @Prop selected: string = 'capture';
  /** One-shot entrance: the bar fades in and rises 6 vp (220 ms). */
  @State revealed: boolean = false;

  aboutToAppear(): void {
    if (this.reduceMotion) {
      this.revealed = true;
      return;
    }
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: this.navDuration(), curve: Curve.EaseOut }, () => {
        this.revealed = true;
      });
    }, 16);
  }

  private navDuration(): number {
    return NativeUiTheme.duration(this.reduceMotion, NativeUiTheme.MOTION_NAV);
  }

  @Builder
  destination(id: string, icon: Resource, title: Resource) {
    Column({ space: 2 }) {
      Stack({ alignContent: Alignment.Center }) {
        // The tint pill fades in behind the icon (220 ms, one-shot) instead of
        // moving the whole bar; the icon lifts by 1 vp and settles.
        Row()
          .width(46)
          .height(28)
          .borderRadius(14)
          .backgroundColor($r('app.color.native_tint'))
          .opacity(this.selected === id ? 1 : 0)
          .animation({ duration: this.navDuration(), curve: Curve.EaseOut })
        Image(icon)
          .width(24)
          .height(24)
          .fillColor(this.selected === id ? this.accent : $r('app.color.native_muted'))
          .scale({ x: this.selected === id ? 1 : 0.94, y: this.selected === id ? 1 : 0.94 })
          .translate({ y: this.selected === id ? -1 : 0 })
          .animation({ duration: this.navDuration(), curve: Curve.EaseOut })
      }.width(46).height(28)
      Text(title).fontSize(NativeUiTheme.MICRO).maxLines(1)
        .fontWeight(this.selected === id ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.selected === id ? this.accent : $r('app.color.native_muted'))
        .animation({ duration: this.navDuration(), curve: Curve.EaseOut })
    }.layoutWeight(1).constraintSize({ minHeight: 60 }).justifyContent(FlexAlign.Center)
      .accessibilityText(title).accessibilitySelected(this.selected === id).accessibilityLevel('yes')
      .onClick(() => {
        if (this.selected === id) return;
        NativeUiStore.switchTab(id);
      })
  }

  build() {
    if (this.showNavigation && !this.imeOpen) {
      Row() {
        this.destination('capture', $r('app.media.native_nav_dashboard'), $r('app.string.native_nav_dashboard'))
        this.destination('tools', $r('app.media.native_nav_policy'), $r('app.string.native_nav_policy'))
        this.destination('requests', $r('app.media.native_nav_requests'), $r('app.string.native_nav_requests'))
        this.destination('config', $r('app.media.native_nav_config'), $r('app.string.native_config'))
        this.destination('settings', $r('app.media.native_nav_settings'), $r('app.string.native_settings'))
      }.width('100%').padding({ left: 8, right: 8, top: 6, bottom: 4 })
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: { top: 0.5 }, color: $r('app.color.native_border') })
        .opacity(this.revealed ? 1 : 0)
        .translate({ y: this.revealed ? 0 : NativeUiTheme.REVEAL_OFFSET })
        .animation({ duration: this.navDuration(), curve: Curve.EaseOut })
    }
  }
}
