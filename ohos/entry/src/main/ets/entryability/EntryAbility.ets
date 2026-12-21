import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { OhosServices } from '../platform/OhosServices';
import { NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeUiTheme } from '../nativeui/NativeUiTheme';
import pasteboard from '@ohos.pasteboard';
import { NativeCaptureParameters, NativeUiPorts } from '../platform/NativeUiPorts';
import { CoreRuntime } from '../backend/runtime/CoreRuntime';
import { OhosDocuments, PickedDocument } from '../platform/OhosDocuments';
import { handleMihomoDevWant } from '../mihomo/DevMihomoEntry';
import { DEEP_LINK_SEQUENCE_KEY, parseDeepLink, queueDeepLink } from '../mihomo/data/MihomoDeepLink';
import { mihomoRequested, requestMihomo, restoreMihomo } from '../mihomo/core/MihomoSession';
import { restoreAppearance } from '../mihomo/config/Appearance';
export { PickedDocument } from '../platform/OhosDocuments';

export default class EntryAbility extends UIAbility {
  private services: OhosServices | null = null;
  private appliedFontScale: number = 0;
  private runtime: CoreRuntime = new CoreRuntime();

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.clampApplicationFont(this.context.config.fontSizeScale);
    restoreAppearance(this.context).catch(() => {});
    this.services = new OhosServices(this.context);
    if (!this.runtime.ready()) {
      AppStorage.setOrCreate<string>('nativeUiError', this.runtime.error());
    }
    NativeUiStore.bindPlatform(new EntryNativePorts(this));
    NativeUiStore.start(this.context.getApplicationContext().filesDir);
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
    AppStorage.setOrCreate<number>(DEEP_LINK_SEQUENCE_KEY, queueDeepLink(parseDeepLink(uri)));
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
        // The global font manager is deprecated since API 18; register through the
        // window UI context so the monospace face is bound to the rendered page.
        mainWindow.getUIContext().getFont().registerFont({
          familyName: NativeUiTheme.MONO, familySrc: $rawfile('fonts/JetBrainsMono-Regular.ttf') });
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
      }
    });
  }

  onForeground(): void {
    NativeUiStore.onForeground();
  }

  onBackground(): void {
    NativeUiStore.onBackground();
  }

  onDestroy(): void {
    this.runtime.beginQuiesce();
    this.runtime.disposed();
    NativeUiStore.stop();
  }

  canLaunchUrl(url: string): boolean {
    return this.services?.canLaunchUrl(url) ?? false;
  }

  async launchUrl(url: string): Promise<boolean> {
    return this.services?.launchUrl(url) ?? false;
  }

  async scanCode(): Promise<string | null> {
    if (this.services === null) {
      throw new Error('services_unavailable');
    }
    return this.services.scanCode();
  }

  async scanImage(path: string): Promise<string | null> {
    if (this.services === null) {
      throw new Error('services_unavailable');
    }
    return this.services.scanImage(path);
  }

  async share(text: string | null, title: string, isUrl: boolean,
              paths: string[]): Promise<Object> {
    if (this.services === null) {
      throw new Error('services_unavailable');
    }
    return this.services.share(text, title, isUrl, paths);
  }

  private documents(): OhosDocuments { return new OhosDocuments(this.context); }

  async pickFiles(allowedExtensions: string[], multiple: boolean, storageRoot: string = this.context.filesDir,
                  maximum: number = 100, maximumBytes: number = 0): Promise<PickedDocument[]> {
    return this.documents().pickFiles(allowedExtensions, multiple, storageRoot, maximum, maximumBytes);
  }
  async saveFile(bytes: Uint8Array, fileName: string): Promise<string | null> { return this.documents().saveFile(bytes, fileName); }
  async exportNativeFile(method: string, payload: string): Promise<string | null> { return this.documents().exportNativeFile(method, payload); }
  async exportZip(recordIds: string[], progress: (ratio: number) => void,
                  cancelled: () => boolean): Promise<string | null> {
    return this.documents().exportZip(recordIds, progress, cancelled);
  }
  async certificateFile(payload: string): Promise<string | null> { return this.documents().certificateFile(payload); }
  async configurationFile(payload: string): Promise<string | null> { return this.documents().configurationFile(payload); }
  async historyFile(payload: string): Promise<string | null> { return this.documents().historyFile(payload); }
  async mediaFile(payload: string): Promise<string | null> { return this.documents().mediaFile(payload); }

}

class EntryNativePorts implements NativeUiPorts {
  private owner: EntryAbility;
  constructor(owner: EntryAbility) { this.owner = owner; }
  async startCapture(params: NativeCaptureParameters): Promise<boolean> {
    await requestMihomo(this.owner.context, true);
    return true;
  }
  async stopCapture(): Promise<boolean> {
    await requestMihomo(this.owner.context, false);
    return true;
  }
  running(): boolean { return mihomoRequested(); }
  async copyText(text: string): Promise<boolean> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
    } catch (error) {
      throw new Error((error as Error).message);
    }
    return true;
  }
  async saveImage(bytes: Uint8Array): Promise<boolean> { return (await this.owner.saveFile(bytes, 'qrcode.png')) !== null; }
  async exportFile(method: string, payload: string): Promise<string | null> { return this.owner.exportNativeFile(method, payload); }
  async exportZip(recordIds: string[], progress: (ratio: number) => void,
                  cancelled: () => boolean): Promise<string | null> {
    return this.owner.exportZip(recordIds, progress, cancelled);
  }
  async certificateFile(payload: string): Promise<string | null> { return this.owner.certificateFile(payload); }
  async configurationFile(payload: string): Promise<string | null> { return this.owner.configurationFile(payload); }
  async openUrl(url: string): Promise<boolean> { return this.owner.launchUrl(url); }
  async historyFile(payload: string): Promise<string | null> { return this.owner.historyFile(payload); }
  async mediaFile(payload: string): Promise<string | null> { return this.owner.mediaFile(payload); }
}
