import { KeyboardAvoidMode } from '@kit.ArkUI';
import { NativeWorkspace } from '../nativeui/NativeWorkspace';
import { NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeBrandLaunch } from '../nativeui/NativeBrandLaunch';
import { applyReduceMotion, loadReduceMotionSync, restoreAppearance } from '../mihomo/config/Appearance';

@Entry
@Component
struct Index {
  @StorageLink('nativeUiReady') ready: boolean = true;
  @StorageLink('nativeUiScreen') @Watch('syncSystemBars') screen: string = 'capture';
  @StorageLink('nativeUiFeature') @Watch('syncSystemBars') feature: string = 'settings';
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

  aboutToAppear(): void {
    NativeUiStore.bindContext(this.getUIContext());
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE_WITH_CARET);
    this.syncSurface();
    this.syncSystemBars();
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

  onWillApplyTheme(): void {
    this.syncSurface();
    this.syncSystemBars();
  }

  onPageShow(): void {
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
      if (host !== undefined) {
        NativeUiStore.setSurfaceColor(host.resourceManager.getColorByNameSync('native_background'));
      }
    } catch (_) {
      // A later theme callback retries after resource initialization.
    }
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
      }
      .width('100%')
      .height('100%')
      .opacity(this.homeVisible ? 1 : 0)
      if (this.launching) {
        NativeBrandLaunch({
          homeReady: this.ready,
          onHandover: () => { this.homeVisible = true; },
          onFinished: () => {
            this.homeVisible = true;
            this.launching = false;
          }
        })
      }
    }.width('100%').height('100%')
  }
}
