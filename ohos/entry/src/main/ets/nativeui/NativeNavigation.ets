import { NativeUiStore } from './NativeUiStore';
import { NativeUiTheme } from './NativeUiTheme';

@Component
export struct NativeNavigation {
  @StorageLink('nativeUiBottomNavigation') showNavigation: boolean = true;
  @StorageLink('nativeUiImeOpen') imeOpen: boolean = false;
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @Prop selected: string = 'capture';

  @Builder
  destination(id: string, icon: Resource, title: Resource) {
    Column({ space: 4 }) {
      Image(icon).width(24).height(24)
        .fillColor(this.selected === id ? this.accent : $r('app.color.native_muted'))
      Text(title).fontSize(NativeUiTheme.MICRO).maxLines(1)
        .fontWeight(this.selected === id ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.selected === id ? this.accent : $r('app.color.native_muted'))
    }.layoutWeight(1).constraintSize({ minHeight: 56 }).justifyContent(FlexAlign.Center)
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
      }.width('100%').padding({ left: 8, right: 8 })
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: { top: 0.5 }, color: $r('app.color.native_border') })
    }
  }
}
