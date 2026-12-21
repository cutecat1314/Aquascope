import { ConfigurationConstant } from '@kit.AbilityKit';
import { i18n } from '@kit.LocalizationKit';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { NativeWorkspace } from '../nativeui/NativeWorkspace';
import { NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeUiErrors } from '../nativeui/NativeUiErrors';
import { NativeBrandLaunch } from '../nativeui/NativeBrandLaunch';
import { applyReduceMotion, loadReduceMotionSync, restoreAppearance } from '../mihomo/config/Appearance';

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
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @State bottomSurface: boolean = true;
  /** The launch veil covers the home page until the 1.6 s timeline has played. */
  @State launching: boolean = true;
  /**
   * The home stays hidden until the launch hands over. The veil's own
   * background is not painted on the very first frame, so without this the
   * page would show through during the start-window cross-fade.
   */
  @State homeVisible: boolean = true;
  private loaded: boolean = false;
  private lastAppearance: string = '';
  aboutToAppear(): void {
    this.loaded = true;
    NativeUiStore.bindContext(this.getUIContext());
    // Forms and tools own scrollable lists. Resize follows the caret and keeps
    // the focused editor reachable under the soft keyboard on API 20+.
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE_WITH_CARET);
    this.applyAppearance(); this.syncSurface(); this.syncSystemBars();
    this.beginLaunch();
  }
  /**
   * Decided before the first build: the veil and the motion are already in
   * place on the first frame, so a cold start never shows an empty page
   * waiting for a preference read. Reduce-motion skips the launch entirely.
   */
  private beginLaunch(): void {
    const host = this.getUIContext().getHostContext();
    const reduce: boolean = host !== undefined && loadReduceMotionSync(host);
    applyReduceMotion(reduce);
    this.launching = !reduce;
    this.homeVisible = reduce;
  }
  onWillApplyTheme(): void { this.syncSurface(); this.syncSystemBars(); }
  onPageShow(): void {
    // Mihomo's stored appearance can only take effect once the window and its
    // resource configuration exist; UIAbility.onCreate/aboutToAppear are too early.
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      restoreAppearance(host).then(() => {
        this.syncSurface();
        this.syncSystemBars();
      }).catch(() => {});
    }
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
      .opacity(this.homeVisible ? 1 : 0)
      if (this.launching) {
        NativeBrandLaunch({
          homeReady: this.ready,
          onHandover: () => { this.homeVisible = true; },
          onFinished: () => { this.launching = false; this.homeVisible = true; }
        })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
  onBackPress(): boolean { return NativeUiStore.backNative(); }
}
