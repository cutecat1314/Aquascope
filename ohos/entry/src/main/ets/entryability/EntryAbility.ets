import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import pasteboard from '@ohos.pasteboard';
import { OhosServices } from '../platform/OhosServices';
import { NativeUiHostActions, NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeUiTheme } from '../nativeui/NativeUiTheme';
import { handleMihomoDevWant } from '../mihomo/DevMihomoEntry';
import { DEEP_LINK_SEQUENCE_KEY, parseDeepLink, queueDeepLink } from '../mihomo/data/MihomoDeepLink';
import { restoreMihomo } from '../mihomo/core/MihomoSession';
import { CoreManager } from '../mihomo/core/CoreManager';
import { KeepAliveManager } from '../mihomo/core/KeepAliveManager';
import {
  applyAppLanguage,
  loadAppLanguageSync,
  restoreAppearance
} from '../mihomo/config/Appearance';

export default class EntryAbility extends UIAbility {
  private services: OhosServices | null = null;
  private appliedFontScale: number = 0;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.clampApplicationFont(this.context.config.fontSizeScale);
    applyAppLanguage(null, loadAppLanguageSync(this.context));
    restoreAppearance(this.context).catch(() => {});
    this.services = new OhosServices(this.context);
    NativeUiStore.bindHostActions(new EntryHostActions(this));
    NativeUiStore.start();
    AppStorage.setOrCreate<EntryAbility>('nativeAbility', this);
    // Debug builds only (BuildProfile.DEBUG): lets hdc drive the mihomo P0 checks
    // with `aa start ... --ps mihomoDev <mode>` because a VPN extension cannot be
    // started from the shell. Release builds compile the entry out.
    handleMihomoDevWant(this, want);
    this.acceptDeepLink(want);
    if (want.parameters === undefined || typeof want.parameters['mihomoDev'] !== 'string') {
      restoreMihomo(this.context).then((restored: boolean): void => {
        if (restored) console.info('mihomo-p1 saved session restore requested');
      }).catch(() => { console.error('mihomo-p1 saved session restore failed'); });
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.clampApplicationFont(newConfig.fontSizeScale);
    NativeSystemBars.sync();
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    handleMihomoDevWant(this, want);
    this.acceptDeepLink(want);
  }

  /**
   * `aquascope://` links only open a tab or a page (see MihomoDeepLink). The
   * parsed target waits in the module queue; the page takes it once the
   * content is loaded, or as soon as the sequence below changes while it is
   * already mounted.
   */
  private acceptDeepLink(want: Want): void {
    const uri: string | undefined = want.uri;
    if (typeof uri !== 'string' || uri.length === 0) {
      return;
    }
    // Redact URI parameters/credentials in release hilog via %{private}s
    hilog.info(0x0001, 'EntryAbility', 'acceptDeepLink: %{private}s', uri);
    AppStorage.setOrCreate<number>(DEEP_LINK_SEQUENCE_KEY, queueDeepLink(parseDeepLink(uri)));
  }

  onBackground(): void {
    hilog.warn(0x0001, 'EntryAbility', 'onBackground: ensure keep-alive continuous task');
    CoreManager.getInstance().setForeground(false);
    KeepAliveManager.getInstance().ensureFromBackground(this.context).catch((err: Error) => {
      hilog.warn(0x0001, 'EntryAbility', 'ensure keep-alive failed: %{public}s', err.message);
    });
  }

  onForeground(): void {
    hilog.info(0x0001, 'EntryAbility', 'onForeground');
    CoreManager.getInstance().setForeground(true);
  }

  /** Clamp the whole application; this API is available well below the API 20 floor. */
  private clampApplicationFont(systemScale?: number): void {
    const scale: number = NativeUiTheme.clampFontScale(systemScale);
    if (scale === this.appliedFontScale) return;
    try {
      this.context.getApplicationContext().setFontSizeScale(scale);
      this.appliedFontScale = scale;
    } catch (_) {
      // Preserve system scaling if an OEM image rejects the override.
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    try {
      const mainWindow: window.Window = windowStage.getMainWindowSync();
      try {
        mainWindow.getUIContext().getFont().registerFont({
          familyName: NativeUiTheme.MONO, familySrc: $rawfile('fonts/JetBrainsMono-Regular.ttf')
        });
      } catch (_) {
        // The first frame keeps the default system monospace face.
      }
      NativeSystemBars.bind(mainWindow, this.context);
      mainWindow.on('keyboardHeightChange', (height: number) => {
        AppStorage.setOrCreate<boolean>('nativeUiImeOpen', height > 0);
      });
    } catch (_) {
      // The first frame keeps the default system bars and system monospace face.
    }
    windowStage.loadContent('pages/Index', (error) => {
      if (error.code) {
        AppStorage.setOrCreate<string>('nativeUiError', error.message);
        return;
      }
      applyAppLanguage(this.context, loadAppLanguageSync(this.context));
    });
  }

  onDestroy(): void {
    CoreManager.getInstance().shutdown(this.context);
    NativeUiStore.stop();
  }

  async launchUrl(url: string): Promise<boolean> {
    return this.services?.launchUrl(url) ?? false;
  }
}

class EntryHostActions implements NativeUiHostActions {
  private owner: EntryAbility;
  constructor(owner: EntryAbility) {
    this.owner = owner;
  }

  async copyText(text: string): Promise<boolean> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      return true;
    } catch (_) {
      return false;
    }
  }

  async openUrl(url: string): Promise<boolean> {
    return this.owner.launchUrl(url);
  }
}
