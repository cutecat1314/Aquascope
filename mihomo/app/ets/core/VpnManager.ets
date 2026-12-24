/**
 * Pure-ArkTS VPN Extension lifecycle controller for Aquascope.
 *
 *  - Subscribes to bundle-scoped VPN_TUN_CREATED / VPN_START_FAILED / VPN_STOPPED
 *  - Rejects START_FAILED and any tunFd <= 2
 *  - Stops stale VpnExtensionAbility instance on any start failure so subsequent
 *    starts never deliver to an expired abstract socket path
 *  - Explicitly degrades unsupported platform capabilities (smartStop -> false)
 */
import { common, Want } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'VpnManager';

export const DEFAULT_BUNDLE_NAME = 'com.aquascope.app';
export const VPN_ABILITY_NAME = 'AquascopeVpnAbility';

export const EVENT_VPN_TUN_CREATED = 'com.aquascope.app.VPN_TUN_CREATED';
export const EVENT_VPN_START_FAILED = 'com.aquascope.app.VPN_START_FAILED';
export const EVENT_VPN_STOPPED = 'com.aquascope.app.VPN_STOPPED';

const START_VPN_TIMEOUT_MS = 30000;

export type VpnRunState = 'START' | 'STOP';
export type VpnStateListener = (state: VpnRunState) => void;
export type VpnErrorListener = (message: string) => void;

export interface AccessControlJson {
  enable?: boolean;
  mode?: string;
  acceptList?: string[];
  rejectList?: string[];
}

export interface VpnOptionsJson {
  enable?: boolean;
  port?: number;
  ipv4Address?: string;
  ipv6Address?: string;
  accessControl?: AccessControlJson;
  routeAddress?: string[];
  routeMode?: string;
  dnsServerAddress?: string;
  mtu?: number;
}

export class VpnManager {
  private static instance: VpnManager | null = null;
  private running: boolean = false;
  private activeTunFd: number = -1;
  private statusSubscriber: commonEventManager.CommonEventSubscriber | null = null;
  private stateListeners: VpnStateListener[] = [];
  private errorListeners: VpnErrorListener[] = [];

  static getInstance(): VpnManager {
    if (VpnManager.instance === null) {
      VpnManager.instance = new VpnManager();
    }
    return VpnManager.instance;
  }

  isRunning(): boolean {
    return this.running;
  }

  onRunStateChanged(cb: VpnStateListener): void {
    if (!this.stateListeners.includes(cb)) {
      this.stateListeners.push(cb);
    }
  }

  onStartFailed(cb: VpnErrorListener): void {
    if (!this.errorListeners.includes(cb)) {
      this.errorListeners.push(cb);
    }
  }

  private bundleOf(context: common.UIAbilityContext): string {
    const name = context.abilityInfo?.bundleName ?? context.applicationInfo?.name ?? '';
    return name.length > 0 ? name : DEFAULT_BUNDLE_NAME;
  }

  async attach(context: common.UIAbilityContext): Promise<void> {
    if (this.statusSubscriber !== null) {
      return;
    }
    const bundleName = this.bundleOf(context);
    try {
      this.statusSubscriber = await commonEventManager.createSubscriber({
        events: [EVENT_VPN_STOPPED],
        publisherBundleName: bundleName
      });
      commonEventManager.subscribe(
        this.statusSubscriber,
        (err: BusinessError | null, data: commonEventManager.CommonEventData) => {
          if (!err && data.event === EVENT_VPN_STOPPED) {
            this.running = false;
            this.activeTunFd = -1;
            this.emitRunState('STOP');
          }
        }
      );
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'subscribe EVENT_VPN_STOPPED failed: %{public}s', JSON.stringify(e));
    }
  }

  detach(): void {
    if (this.statusSubscriber !== null) {
      commonEventManager.unsubscribe(this.statusSubscriber, (_err: BusinessError | null) => {});
      this.statusSubscriber = null;
    }
  }

  async startVpn(context: common.UIAbilityContext, configJson: string, sockPath: string): Promise<number> {
    await this.attach(context);
    if (this.running && this.activeTunFd > 2) {
      hilog.info(DOMAIN, TAG, 'VPN already running, reusing tunFd=%{public}d', this.activeTunFd);
      return this.activeTunFd;
    }
    const bundleName = this.bundleOf(context);
    if (typeof vpnExtension.startVpnExtensionAbility !== 'function' ||
      typeof vpnExtension.stopVpnExtensionAbility !== 'function') {
      throw new Error('vpn_extension_unavailable');
    }
    if (sockPath.length === 0 || !sockPath.startsWith('@')) {
      throw new Error('abstract sockPath is required for VPN TUN handover');
    }

    const subscriber = await commonEventManager.createSubscriber({
      events: [EVENT_VPN_TUN_CREATED, EVENT_VPN_START_FAILED],
      publisherBundleName: bundleName
    });

    let waitTimer: number = -1;
    let settled: boolean = false;
    const clearWait = (): void => {
      if (waitTimer >= 0) {
        clearTimeout(waitTimer);
        waitTimer = -1;
      }
    };

    const tunPromise = new Promise<number>((resolve: (fd: number) => void, reject: (err: Error) => void) => {
      waitTimer = setTimeout(() => {
        if (settled) {
          return;
        }
        settled = true;
        waitTimer = -1;
        commonEventManager.unsubscribe(subscriber, (_err: BusinessError | null) => {});
        reject(new Error('VPN start timed out waiting for authorization or TUN creation'));
      }, START_VPN_TIMEOUT_MS);

      commonEventManager.subscribe(
        subscriber,
        (err: BusinessError | null, data: commonEventManager.CommonEventData) => {
          if (settled) {
            return;
          }
          if (err) {
            settled = true;
            clearWait();
            commonEventManager.unsubscribe(subscriber, (_uErr: BusinessError | null) => {});
            reject(new Error(err.message));
            return;
          }
          if (data.event === EVENT_VPN_TUN_CREATED) {
            settled = true;
            clearWait();
            commonEventManager.unsubscribe(subscriber, (_uErr: BusinessError | null) => {});
            resolve(data.code ?? 0);
          } else if (data.event === EVENT_VPN_START_FAILED) {
            settled = true;
            clearWait();
            commonEventManager.unsubscribe(subscriber, (_uErr: BusinessError | null) => {});
            reject(new Error(data.data ?? 'VPN start failed'));
          }
        }
      );
    });

    const want: Want = {
      bundleName: bundleName,
      abilityName: VPN_ABILITY_NAME,
      parameters: {
        'vpnConfig': configJson,
        'sockPath': sockPath
      }
    };

    hilog.info(DOMAIN, TAG, 'startVpnExtensionAbility -> %{public}s', VPN_ABILITY_NAME);
    try {
      await vpnExtension.startVpnExtensionAbility(want);
    } catch (e) {
      settled = true;
      clearWait();
      commonEventManager.unsubscribe(subscriber, (_uErr: BusinessError | null) => {});
      const msg = e instanceof Error ? e.message : String(e);
      await this.stopVpn(context);
      this.emitStartFailed(msg);
      throw new Error(msg);
    }

    let tunFd = -1;
    try {
      tunFd = await tunPromise;
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      // Terminate stale extension instance so future starts use a fresh onCreate(want).
      await this.stopVpn(context);
      this.emitStartFailed(msg);
      throw new Error(msg);
    }

    if (tunFd <= 2) {
      const msg = `invalid tun fd from vpn extension: ${tunFd}`;
      await this.stopVpn(context);
      this.emitStartFailed(msg);
      throw new Error(msg);
    }

    this.running = true;
    this.activeTunFd = tunFd;
    this.emitRunState('START');
    hilog.info(DOMAIN, TAG, 'VPN started with tunFd=%{public}d', tunFd);
    return tunFd;
  }

  async stopVpn(context: common.UIAbilityContext): Promise<void> {
    const want: Want = {
      bundleName: this.bundleOf(context),
      abilityName: VPN_ABILITY_NAME
    };
    try {
      await vpnExtension.stopVpnExtensionAbility(want);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'stopVpnExtensionAbility error: %{public}s', JSON.stringify(e));
    }
    this.running = false;
    this.activeTunFd = -1;
    this.emitRunState('STOP');
  }

  /** HarmonyOS degrades smartStop to full tunnel stop/start (Section 6). */
  smartStopSupported(): boolean {
    return false;
  }

  private emitRunState(state: VpnRunState): void {
    const snapshot = this.stateListeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      snapshot[i](state);
    }
  }

  private emitStartFailed(message: string): void {
    const snapshot = this.errorListeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      snapshot[i](message);
    }
  }
}
