import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { NativeUiPalette } from './NativeUiPalette';

/** Blend the system bars with the surface painted at each edge of the current screen. */
export class NativeSystemBars {
  private static mainWindow: window.Window | null = null;
  private static context: common.Context | null = null;

  static bind(mainWindow: window.Window, context: common.Context): void {
    NativeSystemBars.mainWindow = mainWindow;
    NativeSystemBars.context = context;
    NativeSystemBars.sync();
  }

  private static color(name: string): number {
    try {
      return NativeSystemBars.context?.resourceManager.getColorByNameSync(name) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  private static hex(color: number): string {
    return '#' + (color >>> 0).toString(16).toUpperCase().padStart(8, '0');
  }

  /** The bottom bar is a tab surface; every other screen keeps the page background. */
  static bottomSurface(): boolean {
    if (AppStorage.get<boolean>('nativeUiBottomNavigation') !== true) return false;
    const screen: string = AppStorage.get<string>('nativeUiScreen') ?? 'capture';
    if (screen === 'capture' || screen === 'tools' || screen === 'config') return true;
    return screen === 'advanced' && AppStorage.get<string>('nativeUiFeature') === 'settings';
  }

  /** Secondary screens own a surface title bar, so the status bar matches it. */
  private static topSurface(): boolean {
    const screen: string = AppStorage.get<string>('nativeUiScreen') ?? 'capture';
    if (screen === 'detail' || screen === 'tool') return true;
    if (screen !== 'advanced') return false;
    const feature: string = AppStorage.get<string>('nativeUiFeature') ?? '';
    return feature !== 'features' && feature !== 'settings';
  }

  /*
   * The SDK documents that setWindowSystemBarProperties has no effect on 2-in-1
   * devices; there it is a harmless no-op (the call is also wrapped in try/catch).
   * Phones/tablets need it to blend the bars, so the target-device warning is
   * suppressed rather than dropping the call.
   */
  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
  static sync(): void {
    const mainWindow = NativeSystemBars.mainWindow;
    if (mainWindow === null || NativeSystemBars.context === null) return;
    const top: number = NativeSystemBars.color(NativeSystemBars.topSurface() ? 'native_surface' : 'native_background');
    const bottom: number = NativeSystemBars.color(NativeSystemBars.bottomSurface() ? 'native_surface' : 'native_background');
    const content: string = NativeUiPalette.isDark(top) ? '#FFFFFFFF' : '#FF000000';
    try {
      mainWindow.setWindowSystemBarProperties({
        statusBarColor: NativeSystemBars.hex(top),
        statusBarContentColor: content,
        navigationBarColor: NativeSystemBars.hex(bottom),
        navigationBarContentColor: content
      });
    } catch (_) {
      // The window can already be destroyed while a late theme callback arrives.
    }
  }
}
