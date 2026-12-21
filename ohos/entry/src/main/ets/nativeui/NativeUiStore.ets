import { UIContext } from '@kit.ArkUI';
import { NativeUiPalette } from './NativeUiPalette';

export interface NativeUiHostActions {
  copyText(text: string): Promise<boolean>;
  openUrl(url: string): Promise<boolean>;
}

const DEFAULT_ACCENT: string = '#FF4A6CF7';

/**
 * Pure ArkTS navigation, theme accent and host-action store for the mihomo shell.
 *
 * The legacy C++ stack (`libaquascope_core.so`) has been removed; every screen
 * and data plane now runs directly through ArkTS and the mihomo/MITM libraries.
 */
export class NativeUiStore {
  private static uiContext: UIContext | null = null;
  private static hostActions: NativeUiHostActions | null = null;
  private static darkSurface: boolean = false;
  private static previousScreen: string = 'capture';
  private static previousFeature: string = 'settings';

  static bindContext(context: UIContext): void {
    NativeUiStore.uiContext = context;
  }

  static bindHostActions(actions: NativeUiHostActions | null): void {
    NativeUiStore.hostActions = actions;
  }

  static start(): void {
    AppStorage.setOrCreate<boolean>('nativeUiReady', true);
    AppStorage.setOrCreate<string>('nativeUiError', '');
    AppStorage.setOrCreate<string>('nativeUiScreen', 'capture');
    AppStorage.setOrCreate<string>('nativeUiFeature', 'settings');
    AppStorage.setOrCreate<boolean>('nativeUiBottomNavigation', true);
    AppStorage.setOrCreate<number>('nativeUiDiscardRequested', 0);
    NativeUiStore.publishPalette();
  }

  static stop(): void {
    NativeUiStore.hostActions = null;
    NativeUiStore.uiContext = null;
  }

  static setSurfaceColor(color: number): void {
    const dark: boolean = NativeUiPalette.isDark(color);
    if (dark === NativeUiStore.darkSurface && AppStorage.get<string>('nativeUiAccent') !== undefined) {
      return;
    }
    NativeUiStore.darkSurface = dark;
    NativeUiStore.publishPalette();
  }

  private static publishPalette(): void {
    const accent: string = NativeUiPalette.accent(DEFAULT_ACCENT, NativeUiStore.darkSurface);
    const tint: string = '#1A' + accent.substring(3);
    AppStorage.setOrCreate<string>('nativeUiAccent', accent);
    AppStorage.setOrCreate<string>('nativeUiTint', tint);
    AppStorage.setOrCreate<string>('nativeUiOnAction', NativeUiPalette.onAction(accent));
  }

  static switchTab(tab: string): void {
    if (tab === 'settings') {
      AppStorage.setOrCreate<string>('nativeUiScreen', 'advanced');
      AppStorage.setOrCreate<string>('nativeUiFeature', 'settings');
      return;
    }
    if (tab === 'capture' || tab === 'tools' || tab === 'requests' || tab === 'config') {
      AppStorage.setOrCreate<string>('nativeUiScreen', tab);
      AppStorage.setOrCreate<string>('nativeUiFeature', 'settings');
    }
  }

  static openFeature(feature: string): void {
    const currentScreen: string = AppStorage.get<string>('nativeUiScreen') ?? 'capture';
    const currentFeature: string = AppStorage.get<string>('nativeUiFeature') ?? 'settings';
    if (currentScreen !== 'advanced' || currentFeature === 'settings') {
      NativeUiStore.previousScreen = currentScreen;
      NativeUiStore.previousFeature = currentFeature;
    }
    AppStorage.setOrCreate<string>('nativeUiScreen', 'advanced');
    AppStorage.setOrCreate<string>('nativeUiFeature', feature);
  }

  static leaveAdvanced(): void {
    const targetScreen: string = NativeUiStore.previousScreen || 'advanced';
    const targetFeature: string = targetScreen === 'advanced' ? 'settings' : (NativeUiStore.previousFeature || 'settings');
    AppStorage.setOrCreate<string>('nativeUiScreen', targetScreen);
    AppStorage.setOrCreate<string>('nativeUiFeature', targetFeature);
  }

  static requestBack(): void {
    const current: number = AppStorage.get<number>('nativeUiDiscardRequested') ?? 0;
    AppStorage.setOrCreate<number>('nativeUiDiscardRequested', current + 1);
  }

  static async invoke(method: string, payload: string): Promise<boolean> {
    const actions = NativeUiStore.hostActions;
    if (actions === null) {
      return false;
    }
    if (method === 'copyText') {
      return actions.copyText(payload);
    }
    if (method === 'openUrl') {
      return actions.openUrl(payload);
    }
    return false;
  }

  static context(): UIContext | null {
    return NativeUiStore.uiContext;
  }
}
