import { ConfigurationConstant } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';
import { WithEnv } from '@kit.ArkUI';
import { NativeWorkspace } from '../nativeui/NativeWorkspace';
import { NativeUiTheme } from '../nativeui/NativeUiTheme';
import { NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeUiErrors } from '../nativeui/NativeUiErrors';

class Appearance { theme: string = 'system'; locale: string = ''; }

@Entry
@Component
struct Index {
  @StorageLink('nativeUiReady') ready: boolean = false;
  @StorageLink('nativeUiError') error: string = '';
  @StorageLink('nativeUiAppearance') @Watch('applyAppearance') appearance: string = '';
  @StorageLink('nativeUiScreen') @Watch('syncSystemBars') screen: string = 'capture';
  @StorageLink('nativeUiFeature') @Watch('syncSystemBars') feature: string = 'http';
  @StorageLink('nativeUiBottomNavigation') @Watch('syncSystemBars') bottomNavigation: boolean = true;
  @State bottomSurface: boolean = true;
  // API 26 system environment: the system font scale is observed directly and the
  // clamped value is published to the whole UI subtree through WithEnv.
  @Env(WritableEnvKey.FONT_SCALE) systemFontScale: number;
  private loaded: boolean = false;
  private lastAppearance: string = '';
  aboutToAppear(): void {
    this.loaded = true;
    NativeUiStore.bindContext(this.getUIContext());
    this.applyAppearance(); this.syncSurface(); this.syncSystemBars();
  }
  onWillApplyTheme(): void { this.syncSurface(); this.syncSystemBars(); }
  private clampedFontScale(): number {
    const scale: number = this.systemFontScale > 0 ? this.systemFontScale : 1;
    return Math.min(NativeUiTheme.FONT_SCALE_MAX, Math.max(NativeUiTheme.FONT_SCALE_MIN, scale));
  }
  private syncSystemBars(): void {
    NativeSystemBars.sync();
    this.bottomSurface = NativeSystemBars.bottomSurface();
  }
  private syncSurface(): void {
    try {
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) NativeUiStore.setSurfaceColor(host.resourceManager.getColorByNameSync('native_background'));
    } catch (_) { /* A later theme callback retries after resource initialization. */ }
  }
  private applyAppearance(): void {
    if (!this.loaded || this.appearance.length === 0 || this.lastAppearance === this.appearance) return;
    try {
      const value = JSON.parse(this.appearance) as Appearance;
      const host = this.getUIContext().getHostContext();
      if (host === undefined) return;
      const context = host.getApplicationContext();
      context.setColorMode(value.theme === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
        value.theme === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      context.setLanguage(value.locale || i18n.System.getSystemLanguage());
      this.lastAppearance = this.appearance;
    } catch (error) { AppStorage.set<string>('nativeUiError', (error as Error).message); }
  }
  build() {
    Stack() {
      // Extend only the backdrop into the system gesture area. Controls keep
      // their normal safe-area layout and never intercept the system gesture.
      Column().width('100%').height('100%')
        .backgroundColor(this.bottomSurface ? $r('app.color.native_surface') : $r('app.color.native_background'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
      WithEnv() {
        // WithEnv accepts exactly one child, so the page and its overlay share one stack.
        Stack() {
          NativeWorkspace()
          if (!this.ready) {
            Column({ space: 12 }) {
              if (this.error.length === 0) { LoadingProgress().width(32).height(32) }
              Text(this.error.length > 0 ? NativeUiErrors.resolve(this.error) : $r('app.string.native_initializing')).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice)
              if (this.error.length > 0) {
                Button($r('app.string.native_retry_initialize'))
                  .onClick(() => NativeUiStore.retryStart())
              }
            }.padding(24).backgroundColor($r('app.color.native_surface')).borderRadius(12)
          }
        }.width('100%').height('100%')
      }.env(WritableEnvKey.FONT_SCALE, this.clampedFontScale())
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
  onBackPress(): boolean { return NativeUiStore.backNative(); }
}
