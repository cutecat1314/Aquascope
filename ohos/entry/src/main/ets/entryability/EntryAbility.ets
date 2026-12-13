import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { vpnExtension } from '@kit.NetworkKit';
import { VpnStateStore } from '../vpn/VpnState';
import { VpnAuthorization } from '../vpn/VpnAuthorization';
import { OhosServices } from '../platform/OhosServices';
import { OhosBackground } from '../platform/OhosBackground';
import { NativeUiStore } from '../nativeui/NativeUiStore';
import { NativeSystemBars } from '../nativeui/NativeSystemBars';
import { NativeUiTheme } from '../nativeui/NativeUiTheme';
import pasteboard from '@ohos.pasteboard';
import { NativeCaptureParameters, NativeUiPorts } from '../platform/NativeUiPorts';
import { CoreRuntime } from '../backend/runtime/CoreRuntime';
import { OhosDocuments, PickedDocument } from '../platform/OhosDocuments';
export { PickedDocument } from '../platform/OhosDocuments';

export interface VpnParams {
  proxyHost: string;
  proxyPort: number;
  allowApps: string[];
  disallowApps: string[];
  proxyPassDomains: string[];
}

class VpnParamsJson {
  startToken: number = 0;
  proxyHost: string = '127.0.0.1';
  proxyPort: number = 9099;
  allowApps: string[] = [];
  disallowApps: string[] = [];
  proxyPassDomains: string[] = [];
  ownBundleName: string = '';
}

export default class EntryAbility extends UIAbility {
  private services: OhosServices | null = null;
  private background: OhosBackground | null = null;
  private vpnOperation: Promise<void> = Promise.resolve();
  private vpnRequest: number = 0;
  private readonly vpnAuthorization: VpnAuthorization = new VpnAuthorization();
  private vpnStateTimer: number = -1;
  private appliedFontScale: number = 0;
  private runtime: CoreRuntime = new CoreRuntime();
  private vpnStateListener: () => void = (): void => {
    AppStorage.setOrCreate<boolean>('vpnRunning', VpnStateStore.running);
    AppStorage.setOrCreate<boolean>('vpnStarting', VpnStateStore.starting);
    AppStorage.setOrCreate<string>('vpnError', VpnStateStore.error);
    NativeUiStore.reportPlatform(0, VpnStateStore.error);
    if (!VpnStateStore.running && !VpnStateStore.starting) {
      this.background?.stop().catch(() => {});
    }
  };

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.clampApplicationFont(this.context.config.fontSizeScale);
    VpnStateStore.initialize(this.context.filesDir);
    this.services = new OhosServices(this.context);
    if (!this.runtime.ready()) {
      AppStorage.setOrCreate<string>('nativeUiError', this.runtime.error());
    }
    NativeUiStore.bindPlatform(new EntryNativePorts(this));
    NativeUiStore.start(this.context.getApplicationContext().filesDir);
    VpnStateStore.addListener(this.vpnStateListener);
    this.vpnStateTimer = setInterval(() => VpnStateStore.refresh(), 500);
    AppStorage.setOrCreate<EntryAbility>('nativeAbility', this);
   
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.clampApplicationFont(newConfig.fontSizeScale);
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
    VpnStateStore.refresh();
    NativeUiStore.onForeground();
  }

  onBackground(): void {
    VpnStateStore.refresh();
    NativeUiStore.onBackground();
  }

  onDestroy(): void {
    this.runtime.beginQuiesce();
    this.runtime.disposed();
    NativeUiStore.stop();
    if (this.vpnStateTimer >= 0) {
      clearInterval(this.vpnStateTimer);
      this.vpnStateTimer = -1;
    }
    VpnStateStore.removeListener(this.vpnStateListener);
    this.vpnAuthorization.stop();
    this.vpnRequest++;
    VpnStateStore.cancelStart();
    const want: Want = this.buildVpnWant('');
    this.vpnOperation = this.vpnOperation.then(async (): Promise<void> => {
      await vpnExtension.stopVpnExtensionAbility(want).catch(() => {});
      await this.background?.stop().catch(() => {});
    });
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

  isVpnRunning(): boolean {
    VpnStateStore.refresh();
    return VpnStateStore.running;
  }

  private documents(): OhosDocuments { return new OhosDocuments(this.context); }

  async pickFiles(allowedExtensions: string[], multiple: boolean, storageRoot: string = this.context.filesDir,
                  maximum: number = 100, maximumBytes: number = 0): Promise<PickedDocument[]> {
    return this.documents().pickFiles(allowedExtensions, multiple, storageRoot, maximum, maximumBytes);
  }
  async saveFile(bytes: Uint8Array, fileName: string): Promise<string | null> { return this.documents().saveFile(bytes, fileName); }
  async exportNativeFile(method: string, payload: string): Promise<string | null> { return this.documents().exportNativeFile(method, payload); }
  async certificateFile(payload: string): Promise<string | null> { return this.documents().certificateFile(payload); }
  async configurationFile(payload: string): Promise<string | null> { return this.documents().configurationFile(payload); }
  async historyFile(payload: string): Promise<string | null> { return this.documents().historyFile(payload); }
  async mediaFile(payload: string): Promise<string | null> { return this.documents().mediaFile(payload); }

  async startVpn(params: NativeCaptureParameters): Promise<boolean> {
    const token: number = VpnStateStore.beginStart();
    const paramsJson: string = this.buildVpnParamsJson(params, token);
    const want: Want = this.buildVpnWant(paramsJson);
    const request: number = ++this.vpnRequest;
    this.vpnAuthorization.stop();
    return new Promise<boolean>((resolve, reject) => {
      this.vpnOperation = this.vpnOperation.then(async (): Promise<void> => {
        if (request !== this.vpnRequest) {
          resolve(false);
          return;
        }
        await vpnExtension.stopVpnExtensionAbility(want).catch(() => {});
        if (request !== this.vpnRequest) {
          resolve(false);
          return;
        }
        if (this.background === null) {
          this.background = new OhosBackground(this.context,
            () => this.stopForBackgroundCancellation());
        }
        await this.background.start();
        if (request !== this.vpnRequest) {
          await this.background.stop();
          resolve(false);
          return;
        }
        this.persistVpnParams(paramsJson);
        await this.vpnAuthorization.start(token, (): void => {
          if (request !== this.vpnRequest || token !== VpnStateStore.token || !VpnStateStore.starting) return;
          VpnStateStore.stopped(token, 'vpn_authorization_denied');
        });
        // The lazy module load yields once; stop/restart may have happened meanwhile.
        if (request !== this.vpnRequest || token !== VpnStateStore.token) {
          resolve(false);
          return;
        }
        if (VpnStateStore.starting) {
          await vpnExtension.startVpnExtensionAbility(want);
        }
        const deadline: number = Date.now() + 30000;
        while (request === this.vpnRequest && token === VpnStateStore.token &&
               VpnStateStore.starting) {
          VpnStateStore.refresh();
          // A terminal status published by the extension wins at the deadline.
          if (!VpnStateStore.starting) break;
          if (Date.now() >= deadline) {
            // Keep the original token: stopped() must publish this error, while
            // cancelStart() would advance the token and discard the update.
            throw new Error('Timed out waiting for the VPN tunnel');
          }
          await new Promise<void>((done: () => void) => { setTimeout(done, 50); });
        }
        // Detaching the callback is safe: the observer itself stays alive for
        // the process lifetime because its NAPI finalizer can block the UI
        // thread inside the system network manager (THREAD_BLOCK_6S).
        if (request === this.vpnRequest) this.vpnAuthorization.stop();
        if (request !== this.vpnRequest || token !== VpnStateStore.token) {
          resolve(false);
        } else if (VpnStateStore.error.length > 0) {
          throw new Error(VpnStateStore.error);
        } else {
          resolve(VpnStateStore.running);
        }
      }).catch(async (error: Error): Promise<void> => {
        if (request === this.vpnRequest) {
          this.vpnAuthorization.stop();
          await vpnExtension.stopVpnExtensionAbility(want).catch(() => {});
          await this.background?.stop().catch(() => {});
        }
        VpnStateStore.stopped(token,
          (error as Error).message ?? 'Could not start the VPN extension');
        reject(error);
      });
    });
  }

  async stopVpn(): Promise<boolean> {
    this.vpnRequest += 1;
    this.vpnAuthorization.stop();
    VpnStateStore.cancelStart();
    const want: Want = this.buildVpnWant('');
    this.vpnOperation = this.vpnOperation.then(async (): Promise<void> => {
      await vpnExtension.stopVpnExtensionAbility(want);
      await this.background?.stop();
    }).catch(() => {});
    return this.vpnOperation.then(() => true).catch(() => false);
  }

  async restartVpn(params: NativeCaptureParameters): Promise<boolean> {
    await this.stopVpn();
    return this.startVpn(params);
  }

  private stopForBackgroundCancellation(): void {
    const request: number = ++this.vpnRequest;
    this.vpnAuthorization.stop();
    VpnStateStore.cancelStart();
    const token: number = VpnStateStore.token;
    const want: Want = this.buildVpnWant('');
    this.vpnOperation = this.vpnOperation.then(async (): Promise<void> => {
      if (request !== this.vpnRequest) {
        return;
      }
      await vpnExtension.stopVpnExtensionAbility(want).catch(() => {});
      if (request === this.vpnRequest) {
        VpnStateStore.stopped(token,
          'Background proxy task was cancelled by the system');
      }
    });
  }

  private buildVpnParamsJson(params: NativeCaptureParameters, token: number): string {
    const value: VpnParamsJson = new VpnParamsJson();
    value.startToken = token;
    if (params.proxyHost.length > 0) {
      value.proxyHost = params.proxyHost;
    }
    if (params.proxyPort > 0 && params.proxyPort < 65536) {
      value.proxyPort = params.proxyPort;
    }
    value.allowApps = params.allowApps;
    value.disallowApps = params.disallowApps;
    value.proxyPassDomains = params.proxyPassDomains;
    value.ownBundleName = this.context.abilityInfo.bundleName;
    return JSON.stringify(value);
  }

  private buildVpnWant(paramsJson: string): Want {
    return {
      bundleName: this.context.abilityInfo.bundleName,
      abilityName: 'VpnTunnelAbility',
      moduleName: 'entry',
      parameters: {
        'vpnParams': paramsJson
      }
    };
  }

  private persistVpnParams(paramsJson: string): void {
    try {
      const path: string = `${this.context.cacheDir}/vpn_tunnel_config.json`;
      const file = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(file.fd, paramsJson);
      fileIo.closeSync(file);
    } catch (error) {
    }
  }
}

class EntryNativePorts implements NativeUiPorts {
  private owner: EntryAbility;
  constructor(owner: EntryAbility) { this.owner = owner; }
  async startCapture(params: NativeCaptureParameters): Promise<boolean> { return this.owner.startVpn(params); }
  async stopCapture(): Promise<boolean> { return this.owner.stopVpn(); }
  running(): boolean { return VpnStateStore.running; }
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
  async certificateFile(payload: string): Promise<string | null> { return this.owner.certificateFile(payload); }
  async configurationFile(payload: string): Promise<string | null> { return this.owner.configurationFile(payload); }
  async openUrl(url: string): Promise<boolean> { return this.owner.launchUrl(url); }
  async historyFile(payload: string): Promise<string | null> { return this.owner.historyFile(payload); }
  async mediaFile(payload: string): Promise<string | null> { return this.owner.mediaFile(payload); }
}
