/**
 * Main-process pure-ArkTS CoreManager for Aquascope's Mihomo core (libmeta.so via libentry.so).
 *
 * Architecture (pure HarmonyOS Stage native):
 *  - Unpacks bundled Geo/MRS/UI assets from rawfile into <filesDir>/mihomo
 *  - Subscribes to Go core frames via NAPI napi_threadsafe_function (entry.onCoreEvent)
 *  - Runs quickStart(initParams, setupParams, stateParams) and awaits setup completion
 *    before querying getAndroidVpnOptions()
 *  - Deduplicates concurrent startVpn() calls (reuses in-flight Promise)
 *  - Generates 128-bit CSPRNG abstract socket path: @aquascope_tun_<32hex>
 *  - Calls listenTunBridge(sockPath) == 0 -> KeepAliveManager.start -> VpnManager.startVpn
 *  - Subscribes to NetworkMonitor physical DNS changes -> updateDns() + networkChanged()
 *  - Subscribes to VpnManager STOP events -> stops sing_tun & keep-alive cleanly
 *  - Hosts Aquascope's MITM proxy, module rule/DNS/hosts sync, ScriptTaskHost and
 *    connection history sampler in the same main process as libmeta.so
 *  - Cleanly cancels callbacks and drains state on stopVpn() / shutdown()
 */
import { common } from '@kit.AbilityKit';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import cryptoFramework from '@ohos.security.cryptoFramework';
import fs from '@ohos.file.fs';
import entry from 'libentry.so';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from './MihomoController';
import { loadKernelConfig } from './RawConfig';
import { KeepAliveManager } from './KeepAliveManager';
import { NetworkMonitor, PhysicalNetworkInfo } from './NetworkMonitor';
import { VpnManager, VpnOptionsJson, VpnRunState } from './VpnManager';
import { loadVpnAppFilter } from '../data/VpnAppFilterStore';
import { VpnAppFilter } from '../data/VpnAppFilter';
import { ProxyPrefs, defaultProxyPrefs } from '../data/ProxyPrefsModel';
import { loadProxyPrefs } from '../data/ProxyPrefsStore';
import { DeviceReloadIo, kernelHomeDir } from '../data/ConfigFiles';
import { clearRuntimeRecord, writeRuntimeRecord } from '../data/RuntimeRecord';
import { MihomoApi } from '../data/MihomoApi';
import { MITM_PORT, proxyStatus, startProxyCaptureAll, stopProxy } from '../data/MitmApi';
import { applyMitmRoutes, loadMitmPrefs, MITM_BYPASS_UPSTREAM, MitmInjection } from '../data/MitmRoutes';
import { CompiledUserRewrites, compileUserRewrites, loadUserRewrites } from '../data/MitmRewriteStore';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { loadModules, moduleDir } from '../data/ModuleStore';
import { appendLegacySources, moduleDnsSources, moduleHostsSources, moduleRuleSources } from '../data/ModuleRuleApply';
import { ModuleRuleSource, ModuleRuleSync, syncModuleRules } from '../data/ModuleRuleSync';
import { ModuleDnsSource, ModuleDnsSync, syncModuleDns } from '../data/ModuleDns';
import { ModuleHostsSource, ModuleHostsSync, syncModuleHosts } from '../data/ModuleHosts';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyMitmAdditions, LegacyReport } from '../data/LegacyRules';
import {
  buildAndWriteHookManifestAsync,
  loadEnabledModuleAdditions,
  loadScriptDeclarations,
  mergeHookDeclarations,
  MitmDeclarativeAdditions
} from '../data/MitmHooks';
import { ScriptTaskHost, deviceTaskHostPort } from '../script/ScriptTaskHost';
import { DeviceBundledEngineIo, installBundledEngine, loadPackagedEngine } from '../script/ScriptEngine';
import { buildConnectionRows, ConnectionRow } from '../data/ConnectionsModel';
import {
  CONNECTION_HISTORY_LIMIT,
  CONNECTION_SNAPSHOT_INTERVAL_MS,
  recordHistorySnapshot
} from '../data/ConnectionLibrary';

const DOMAIN = 0x0001;
const TAG = 'CoreManager';

export const BUNDLED_CORE_ASSETS: string[] = [
  'geoip.metadb',
  'GeoSite.dat',
  'ASN.mmdb',
  'BundleMRS.7z',
  'zash.zip'
];

const QUICK_START_TIMEOUT_MS = 15000;
const ACTION_TIMEOUT_MS = 15000;

interface MitmTargets {
  active: boolean;
  port: number;
  rejectQuic: boolean;
  chainKernel: boolean;
}

export interface ParsedCoreFrame {
  id: string;
  method: string;
  code: number;
  payload: string;
}

/** Parses Go ActionResult.Json() "header\npayload" or plain JSON notifications. */
export function parseCoreEventFrame(raw: string): ParsedCoreFrame {
  const nl = raw.indexOf('\n');
  if (nl > 0 && raw.charAt(0) === '{') {
    try {
      const header = JSON.parse(raw.substring(0, nl)) as Record<string, Object>;
      const id = typeof header['id'] === 'string' ? header['id'] as string : '';
      const method = typeof header['method'] === 'string' ? header['method'] as string : '';
      const code = typeof header['code'] === 'number' ? header['code'] as number : 0;
      if (method.length > 0 || id.length > 0) {
        return {
          id: id,
          method: method,
          code: code,
          payload: raw.substring(nl + 1)
        };
      }
    } catch (_) {
      // Fall through to single-JSON message frame
    }
  }
  return {
    id: '',
    method: 'quickStart',
    code: raw === 'init error' ? -1 : 0,
    payload: raw
  };
}

/** Formats 16 random bytes into "@aquascope_tun_<32 lowercase hex chars>". */
export function formatTunBridgePath(bytes: number[]): string {
  const hex = '0123456789abcdef';
  let token = '';
  for (let i = 0; i < 16; i++) {
    const b = (i < bytes.length ? bytes[i] : 0) & 0xff;
    token += hex.charAt((b >> 4) & 0x0f) + hex.charAt(b & 0x0f);
  }
  return `@aquascope_tun_${token}`;
}

@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
export function generateTunBridgePath(): string {
  if (!canIUse('SystemCapability.Security.CryptoFramework.Rand')) {
    throw new Error('secure random unavailable: CryptoFramework.Rand is required for the TUN bridge token');
  }
  const bytes: number[] = [];
  try {
    const rng = cryptoFramework.createRandom();
    const blob = rng.generateRandomSync(16);
    for (let i = 0; i < blob.data.length && i < 16; i++) {
      bytes.push(blob.data[i]);
    }
  } catch (err) {
    throw new Error(err instanceof Error ? err.message : String(err));
  }
  if (bytes.length !== 16) {
    throw new Error('secure random returned insufficient bytes for the TUN bridge token');
  }
  return formatTunBridgePath(bytes);
}

/** Prepares YAML for main-process libmeta.so (disables YAML tun.file-descriptor; sing_tun uses SCM_RIGHTS fd). */
export function prepareMainCoreYaml(template: string, secret: string, controllerPort: number): string {
  let yaml = template
    .replaceAll('__SECRET__', secret)
    .replaceAll('__TUN_FD__', '0');
  yaml = yaml.replace(/(tun:\s*\r?\n(?:\s+[^\r\n]+\r?\n)*?\s+enable:\s*)true/m, '$1false');
  yaml = yaml.replace(/^\s*file-descriptor:\s*\d+\s*\r?\n/gm, '');
  if (!/^external-controller:/m.test(yaml)) {
    yaml = `external-controller: 127.0.0.1:${controllerPort}\nsecret: "${secret}"\n` + yaml;
  }
  return yaml;
}

interface PendingAction {
  resolve: (payload: string) => void;
  reject: (err: Error) => void;
  timer: number;
}

export type CoreEventSubscriber = (frame: ParsedCoreFrame) => void;

export class CoreManager {
  private static instance: CoreManager | null = null;

  private initialized: boolean = false;
  private initializing: Promise<void> | null = null;
  private startingVpn: Promise<number> | null = null;
  private startGeneration: number = 0;
  private activeTunFd: number = -1;
  private activeContext: common.UIAbilityContext | null = null;
  private mitmStartedForVpn: boolean = false;
  private taskHost: ScriptTaskHost | null = null;
  private historyTimer: number = -1;
  private historyBusy: boolean = false;
  private quickStartWaiter: PendingAction | null = null;
  private pendingActions: Map<string, PendingAction> = new Map<string, PendingAction>();
  private subscribers: CoreEventSubscriber[] = [];
  private actionSeq: number = 0;
  private netBound: boolean = false;
  private vpnStateBound: boolean = false;

  private readonly onPhysicalDnsChanged = (dns: string): void => {
    if (!this.initialized) {
      return;
    }
    if (dns.length > 0) {
      entry.updateDns(dns);
    }
    entry.networkChanged();
  };

  private readonly onVpnRunStateChanged = (state: VpnRunState): void => {
    if (state !== 'STOP') {
      return;
    }
    if (this.activeTunFd <= 2) {
      return;
    }
    hilog.warn(DOMAIN, TAG, 'VPN extension stopped externally; cleaning up sing_tun and keep-alive');
    this.activeTunFd = -1;
    if (this.initialized) {
      try {
        entry.stopTun();
        entry.stopListener();
      } catch (_) {}
    }
    this.stopSessionAuxiliaries();
    if (this.activeContext !== null) {
      void KeepAliveManager.getInstance().stop(this.activeContext);
      try {
        clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.activeContext.filesDir));
      } catch (_) {}
    }
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
    AppStorage.setOrCreate<string>('aquascopeCoreTunState', 'STOPPED');
  };

  static getInstance(): CoreManager {
    if (CoreManager.instance === null) {
      CoreManager.instance = new CoreManager();
    }
    return CoreManager.instance;
  }

  static isNativeBridgeAvailable(): boolean {
    try {
      return typeof entry?.isCoreAvailable === 'function' && entry.isCoreAvailable();
    } catch (_) {
      return false;
    }
  }

  isInitialized(): boolean {
    return this.initialized;
  }

  isTunnelActive(): boolean {
    return this.activeTunFd > 2 && VpnManager.getInstance().isRunning();
  }

  subscribeEvents(cb: CoreEventSubscriber): void {
    if (!this.subscribers.includes(cb)) {
      this.subscribers.push(cb);
    }
  }

  unsubscribeEvents(cb: CoreEventSubscriber): void {
    this.subscribers = this.subscribers.filter((s: CoreEventSubscriber) => s !== cb);
  }

  /** Unpacks bundled Geo/MRS/Zash assets from rawfile into homeDir if missing. */
  async ensureBundledAssets(context: common.Context, homeDir: string): Promise<void> {
    try {
      if (!fs.accessSync(homeDir)) {
        fs.mkdirSync(homeDir, true);
      }
    } catch (_) {}

    const rm = context.resourceManager;
    if (!rm) {
      return;
    }
    for (let i = 0; i < BUNDLED_CORE_ASSETS.length; i++) {
      const name = BUNDLED_CORE_ASSETS[i];
      const target = `${homeDir}/${name}`;
      try {
        if (fs.accessSync(target)) {
          continue;
        }
        const raw = await rm.getRawFileContent(name);
        const file = fs.openSync(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, raw.buffer);
        } finally {
          fs.closeSync(file);
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'unpack asset %{public}s skipped: %{public}s', name, JSON.stringify(e));
      }
    }
  }

  /** Initializes main-process libmeta.so via quickStart and waits until setupConfig finishes. */
  async ensureInitialized(context: common.UIAbilityContext): Promise<void> {
    this.activeContext = context;
    if (this.initialized) {
      return;
    }
    if (this.initializing !== null) {
      return this.initializing;
    }
    const task = this.initInternal(context).catch((err: Error) => {
      // A failed initialization may still have registered the NAPI event callback;
      // detach it before the next attempt so stale frames cannot reach a dead state.
      this.releaseCoreEventBridge();
      throw err;
    }).finally(() => {
      if (this.initializing === task) {
        this.initializing = null;
      }
    });
    this.initializing = task;
    return task;
  }

  private async prepareActiveProfile(context: common.UIAbilityContext, includeMitm: boolean): Promise<string> {
    const homeDir = `${context.filesDir}/mihomo`;
    try {
      if (!fs.accessSync(homeDir)) {
        fs.mkdirSync(homeDir, true);
      }
    } catch (_) {}

    const secret = await loadControllerSecret(context);
    const rawCfg = await loadKernelConfig(context);
    let template = rawCfg.text;

    // Persist base template on first run so MihomoIndex DNS/subscription tools find it.
    try {
      const basePath = `${homeDir}/config.min.yaml`;
      if (!fs.accessSync(basePath)) {
        const baseFile = fs.openSync(basePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        try {
          fs.writeSync(baseFile.fd, template);
        } finally {
          fs.closeSync(baseFile);
        }
      }
    } catch (_) {}

    if (includeMitm) {
      const mitm = await this.ensureMitmProxy(context);
      const injection: MitmInjection = applyMitmRoutes(
        template, mitm.active, [], mitm.port, mitm.rejectQuic, mitm.chainKernel
      );
      if (injection.text !== template) {
        hilog.info(DOMAIN, TAG, 'mitm routes applied=%{public}s', String(injection.applied));
      }
      template = injection.text;
    }
    template = this.syncModuleRulesAtStart(context, template);

    const yaml = prepareMainCoreYaml(template, secret, CONTROLLER_ENDPOINT_PORT);
    const profilePath = `${homeDir}/core.active.yaml`;
    try {
      const file = fs.openSync(profilePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, yaml);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      throw new Error(err instanceof Error ? err.message : String(err));
    }
    return profilePath;
  }

  private async initInternal(context: common.UIAbilityContext): Promise<void> {
    if (!CoreManager.isNativeBridgeAvailable()) {
      throw new Error(`libmeta.so unavailable: ${entry?.getCoreLoadError ? entry.getCoreLoadError() : 'not loaded'}`);
    }

    const homeDir = `${context.filesDir}/mihomo`;
    await this.ensureBundledAssets(context, homeDir);

    entry.onCoreEvent((rawFrame: string): void => {
      this.handleNativeFrame(rawFrame);
    });

    const profilePath = await this.prepareActiveProfile(context, true);
    const appFilter = await loadVpnAppFilter(context);
    const proxyPrefs = await loadProxyPrefs(context);
    const stateJson = this.buildStateJson(appFilter, proxyPrefs);
    const initParams: Record<string, Object> = {
      'home-dir': homeDir,
      'version': 26
    };
    const initJson = JSON.stringify(initParams);
    const emptySelectedMap: Record<string, Object> = {};
    const setupParams: Record<string, Object> = {
      'selected-map': emptySelectedMap,
      'test-url': proxyPrefs.testUrl,
      'profile-path': profilePath,
      'scripted-config': ''
    };
    const setupJson = JSON.stringify(setupParams);

    const setupDone = new Promise<string>((resolve: (v: string) => void, reject: (e: Error) => void) => {
      const timer = setTimeout(() => {
        this.quickStartWaiter = null;
        reject(new Error('core quickStart timed out waiting for setupConfig'));
      }, QUICK_START_TIMEOUT_MS);
      this.quickStartWaiter = { resolve: resolve, reject: reject, timer: timer };
    });

    if (!entry.quickStart(initJson, setupJson, stateJson, 1)) {
      if (this.quickStartWaiter !== null) {
        clearTimeout(this.quickStartWaiter.timer);
        this.quickStartWaiter = null;
      }
      throw new Error('entry.quickStart invocation failed');
    }

    const resultText = await setupDone;
    if (resultText === 'init error') {
      throw new Error('core quickStart reported init error');
    }
    try {
      const parsed = JSON.parse(resultText) as Record<string, Object>;
      const message = typeof parsed['message'] === 'string' ? (parsed['message'] as string) : '';
      if (message.length > 0) {
        throw new Error(`core setupConfig failed: ${message}`);
      }
    } catch (e) {
      if (e instanceof Error && e.message.startsWith('core setupConfig failed:')) {
        throw e;
      }
    }

    entry.startListener();
    this.initialized = true;

    if (!this.vpnStateBound) {
      this.vpnStateBound = true;
      VpnManager.getInstance().onRunStateChanged(this.onVpnRunStateChanged);
    }
    if (!this.netBound) {
      this.netBound = true;
      const monitor = NetworkMonitor.getInstance();
      monitor.addListener(this.onPhysicalDnsChanged);
      monitor.start();
    }
    await this.pushSystemDns();
  }

  private buildStateJson(filter: VpnAppFilter, prefs: ProxyPrefs = defaultProxyPrefs()): string {
    const enableFilter = filter.mode === 'allow' || filter.mode === 'block';
    const mode = filter.mode === 'allow' ? 'acceptSelected' : 'rejectSelected';
    const acceptList: string[] = filter.mode === 'allow' ? filter.bundles : [];
    const rejectList: string[] = filter.mode === 'block' ? filter.bundles : [];
    const accessControl: Record<string, Object> = {
      'enable': enableFilter,
      'mode': mode,
      'acceptList': acceptList,
      'rejectList': rejectList
    };
    const vpnProps: Record<string, Object> = {
      'enable': true,
      'quickResponse': prefs.quickResponse,
      'systemProxy': false,
      'allowBypass': false,
      'accessControl': accessControl
    };
    const state: Record<string, Object> = {
      'vpn-props': vpnProps,
      'current-profile-name': 'active',
      'only-statistics-proxy': prefs.onlyStatisticsProxy,
      'delay-history': prefs.delayHistory
    };
    return JSON.stringify(state);
  }

  /** Pushes updated ProxyPrefs into the live Go core without restarting VPN. */
  async applyProxyPrefs(context: common.Context, prefs: ProxyPrefs): Promise<void> {
    if (!this.initialized) {
      return;
    }
    const appFilter = await loadVpnAppFilter(context);
    entry.setState(this.buildStateJson(appFilter, prefs));
  }

  /** Reloads active configuration in libmeta.so after subscription/rule updates. */
  async reloadActiveConfig(context: common.UIAbilityContext): Promise<void> {
    if (!this.initialized) {
      return;
    }
    const profilePath = await this.prepareActiveProfile(context, true);
    const appFilter = await loadVpnAppFilter(context);
    const proxyPrefs = await loadProxyPrefs(context);
    entry.setState(this.buildStateJson(appFilter, proxyPrefs));
    await this.applySetupProfile(profilePath, proxyPrefs.testUrl);
  }

  /**
   * Validates and applies a candidate YAML file through libmeta.so setupConfig.
   * Keeps the live sing_tun listener open while atomically replacing proxies/rules/DNS.
   */
  async reloadConfigFile(context: common.UIAbilityContext, candidatePath: string): Promise<string> {
    if (!this.initialized) {
      return '内核尚未初始化';
    }
    try {
      const raw = fs.readTextSync(candidatePath);
      const secret = await loadControllerSecret(context);
      const proxyPrefs = await loadProxyPrefs(context);
      const yaml = prepareMainCoreYaml(raw, secret, CONTROLLER_ENDPOINT_PORT);
      const homeDir = `${context.filesDir}/mihomo`;
      const stagedPath = `${homeDir}/core.reload.yaml`;
      const file = fs.openSync(stagedPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, yaml);
      } finally {
        fs.closeSync(file);
      }
      await this.applySetupProfile(stagedPath, proxyPrefs.testUrl);
      return '';
    } catch (err) {
      return err instanceof Error ? err.message : String(err);
    }
  }

  private async applySetupProfile(profilePath: string, testUrl: string = defaultProxyPrefs().testUrl): Promise<void> {
    const emptySelectedMap: Record<string, Object> = {};
    const setupParams: Record<string, Object> = {
      'selected-map': emptySelectedMap,
      'test-url': testUrl,
      'profile-path': profilePath,
      'scripted-config': ''
    };
    const reply = await this.invokeAction('setupConfig', JSON.stringify(setupParams));
    try {
      const parsed = JSON.parse(reply) as Record<string, Object>;
      const message = typeof parsed['message'] === 'string' ? (parsed['message'] as string) : '';
      if (message.length > 0) {
        throw new Error(message);
      }
    } catch (e) {
      if (e instanceof Error && !e.message.startsWith('Unexpected')) {
        throw e;
      }
    }
  }

  /** Sends an asynchronous action to libmeta.so and resolves its response by Action.Id. */
  invokeAction(method: string, data: Object | string = '', timeoutMs: number = ACTION_TIMEOUT_MS): Promise<string> {
    const id = `act_${Date.now()}_${++this.actionSeq}`;
    const payload = JSON.stringify({ id: id, method: method, data: data });
    const effectiveTimeout = timeoutMs > 0 ? timeoutMs : ACTION_TIMEOUT_MS;
    return new Promise<string>((resolve: (v: string) => void, reject: (e: Error) => void) => {
      const timer = setTimeout(() => {
        this.pendingActions.delete(id);
        reject(new Error(`core action ${method} timed out`));
      }, effectiveTimeout);
      this.pendingActions.set(id, { resolve: resolve, reject: reject, timer: timer });
      if (!entry.invokeAction(payload, 1)) {
        clearTimeout(timer);
        this.pendingActions.delete(id);
        reject(new Error(`entry.invokeAction(${method}) failed`));
      }
    });
  }

  /**
   * Starts VPN with strict concurrency deduplication:
   *  ensureInitialized -> getAndroidVpnOptions -> @aquascope_tun_<32hex> ->
   *  listenTunBridge -> KeepAliveManager -> VpnManager.startVpn -> pushSystemDns.
   */
  startVpn(context: common.UIAbilityContext): Promise<number> {
    this.activeContext = context;
    if (this.startingVpn !== null) {
      hilog.info(DOMAIN, TAG, 'startVpn already in flight, reusing existing Promise');
      return this.startingVpn;
    }
    if (this.activeTunFd > 2 && VpnManager.getInstance().isRunning()) {
      hilog.info(DOMAIN, TAG, 'startVpn already running, reusing tunFd=%{public}d', this.activeTunFd);
      return Promise.resolve(this.activeTunFd);
    }
    const gen = ++this.startGeneration;
    let currentTask: Promise<number> | null = null;
    const task = this.startVpnInternal(context, gen).finally(() => {
      if (this.startingVpn === currentTask) {
        this.startingVpn = null;
      }
    });
    currentTask = task;
    this.startingVpn = task;
    return task;
  }

  private async startVpnInternal(context: common.UIAbilityContext, gen: number): Promise<number> {
    const wasAlreadyInitialized = this.initialized;
    await this.ensureInitialized(context);
    if (gen !== this.startGeneration) {
      throw new Error('VPN start cancelled by subsequent stop');
    }
    if (wasAlreadyInitialized) {
      await this.reloadActiveConfig(context);
    }
    if (gen !== this.startGeneration) {
      throw new Error('VPN start cancelled by subsequent stop');
    }
    entry.startListener();

    const rawOptions = entry.getAndroidVpnOptions();
    if (rawOptions.length === 0) {
      throw new Error('getAndroidVpnOptions returned empty payload (setupConfig incomplete)');
    }
    const options = JSON.parse(rawOptions) as VpnOptionsJson;
    const appFilter = await loadVpnAppFilter(context);
    if (appFilter.mode === 'allow' || appFilter.mode === 'block') {
      options.accessControl = {
        enable: true,
        mode: appFilter.mode === 'allow' ? 'acceptSelected' : 'rejectSelected',
        acceptList: appFilter.mode === 'allow' ? appFilter.bundles : [],
        rejectList: appFilter.mode === 'block' ? appFilter.bundles : []
      };
    }

    const sockPath = generateTunBridgePath();
    const listenRet = entry.listenTunBridge(sockPath);
    hilog.info(DOMAIN, TAG, 'listenTunBridge(%{private}s) ret=%{public}d', sockPath, listenRet);
    if (listenRet !== 0) {
      throw new Error(`listenTunBridge failed with code ${listenRet}`);
    }

    // Request continuous task keep-alive best-effort before/around VPN popup
    KeepAliveManager.getInstance().start(context).catch((err: Error) => {
      hilog.warn(DOMAIN, TAG, 'keep-alive start warning: %{public}s', err.message);
    });

    let tunFd = -1;
    try {
      tunFd = await VpnManager.getInstance().startVpn(context, JSON.stringify(options), sockPath);
    } catch (err) {
      this.activeTunFd = -1;
      this.stopSessionAuxiliaries();
      await KeepAliveManager.getInstance().stop(context);
      await VpnManager.getInstance().stopVpn(context);
      AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
      throw new Error(err instanceof Error ? err.message : String(err));
    }

    if (gen !== this.startGeneration) {
      entry.stopTun();
      this.stopSessionAuxiliaries();
      await VpnManager.getInstance().stopVpn(context);
      await KeepAliveManager.getInstance().stop(context);
      throw new Error('VPN start cancelled by subsequent stop');
    }

    this.activeTunFd = tunFd;
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', true);
    try {
      writeRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(context.filesDir), {
        tunFd: tunFd,
        writtenAt: Date.now()
      });
    } catch (_) {
      hilog.warn(DOMAIN, TAG, 'write runtime record skipped');
    }
    await this.pushSystemDns();
    this.startHistoryRecorder(context);
    void this.startTaskHost(context);
    return tunFd;
  }

  /** Stops sing_tun first, then VpnExtensionAbility and background keep-alive. */
  async stopVpn(context: common.UIAbilityContext): Promise<void> {
    ++this.startGeneration;
    this.startingVpn = null;
    this.activeTunFd = -1;
    this.stopSessionAuxiliaries();
    if (this.initialized) {
      entry.stopTun();
      entry.stopListener();
    }
    await VpnManager.getInstance().stopVpn(context);
    await KeepAliveManager.getInstance().stop(context);
    try {
      clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(context.filesDir));
    } catch (_) {}
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
    AppStorage.setOrCreate<string>('aquascopeCoreTunState', 'STOPPED');
  }

  async pushSystemDns(): Promise<void> {
    if (!this.initialized) {
      return;
    }
    try {
      const dns = await NetworkMonitor.getInstance().getSystemDns();
      if (dns.length > 0) {
        entry.updateDns(dns);
        hilog.info(DOMAIN, TAG, 'pushed physical system DNS: %{public}s', dns);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'pushSystemDns error: %{public}s', JSON.stringify(e));
    }
  }

  getTrafficJson(): string {
    return this.initialized ? entry.getTraffic() : '';
  }

  getTotalTrafficJson(): string {
    return this.initialized ? entry.getTotalTraffic() : '';
  }

  getRunTimeMs(): string {
    return this.initialized ? entry.getRunTime() : '';
  }

  getNetworkInfo(): Promise<PhysicalNetworkInfo> {
    return NetworkMonitor.getInstance().getNetworkInfo();
  }

  /** Notifies Go core of UI foreground/background transitions for battery & flush tuning. */
  setForeground(foreground: boolean): void {
    if (!this.initialized) {
      return;
    }
    void this.invokeAction('setForeground', foreground ? 'true' : 'false').catch(() => {});
    if (foreground) {
      void this.pushSystemDns();
    }
  }

  /** Full teardown on Ability destroy: stops TUN, detaches NAPI threadsafe callback, clears queues. */
  shutdown(context?: common.UIAbilityContext): void {
    ++this.startGeneration;
    this.startingVpn = null;
    this.activeTunFd = -1;
    this.stopSessionAuxiliaries();
    if (this.quickStartWaiter !== null) {
      clearTimeout(this.quickStartWaiter.timer);
      this.quickStartWaiter.reject(new Error('core shutdown'));
      this.quickStartWaiter = null;
    }
    this.pendingActions.forEach((pending: PendingAction) => {
      clearTimeout(pending.timer);
      pending.reject(new Error('core shutdown'));
    });
    this.pendingActions.clear();

    if (this.netBound) {
      NetworkMonitor.getInstance().removeListener(this.onPhysicalDnsChanged);
      NetworkMonitor.getInstance().stop();
      this.netBound = false;
    }
    VpnManager.getInstance().detach();
    const ctx = context ?? this.activeContext ?? undefined;
    void KeepAliveManager.getInstance().stop(ctx);
    if (ctx !== undefined) {
      try {
        clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(ctx.filesDir));
      } catch (_) {}
    }

    // Always detach the NAPI callback, even when initialization failed before
    // `initialized` was set; otherwise a later Ability start would inherit a
    // stale threadsafe-function registration.
    this.releaseCoreEventBridge();
    if (this.initialized) {
      try {
        entry.stopTun();
        entry.stopListener();
      } catch (_) {}
      this.initialized = false;
    }
  }

  private releaseCoreEventBridge(): void {
    try {
      entry.offCoreEvent();
    } catch (_) {}
  }

  private stopSessionAuxiliaries(): void {
    if (this.historyTimer >= 0) {
      clearInterval(this.historyTimer);
      this.historyTimer = -1;
    }
    const host = this.taskHost;
    this.taskHost = null;
    if (host !== null) {
      host.stop();
    }
    if (this.mitmStartedForVpn) {
      this.mitmStartedForVpn = false;
      try {
        stopProxy();
      } catch (_) {}
    }
  }

  private startHistoryRecorder(context: common.UIAbilityContext): void {
    if (this.historyTimer >= 0) {
      return;
    }
    this.historyTimer = setInterval((): void => {
      void this.recordHistory(context);
    }, CONNECTION_SNAPSHOT_INTERVAL_MS);
    void this.recordHistory(context);
  }

  private async recordHistory(context: common.UIAbilityContext): Promise<void> {
    if (this.historyTimer < 0 || this.historyBusy || this.activeTunFd <= 2) {
      return;
    }
    this.historyBusy = true;
    try {
      const secret = await loadControllerSecret(context);
      const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
      const response = await api.getConnections();
      if (!response.ok || response.data === undefined) {
        return;
      }
      const wire = response.data.connections;
      const list = wire === null ? [] : wire;
      const rows: ConnectionRow[] = buildConnectionRows(list, Date.now(), CONNECTION_HISTORY_LIMIT);
      recordHistorySnapshot(context.filesDir, rows, Date.now());
    } catch (_) {
      // Best-effort snapshot sampling.
    } finally {
      this.historyBusy = false;
    }
  }

  private async startTaskHost(context: common.UIAbilityContext): Promise<void> {
    if (this.taskHost !== null || this.activeTunFd <= 2) {
      return;
    }
    try {
      const prefs = await loadMitmPrefs(context);
      if (!prefs.scriptsEnabled) {
        return;
      }
      const packaged = loadPackagedEngine();
      if (!packaged.ok) {
        await installBundledEngine(new DeviceBundledEngineIo(context), context.filesDir);
      }
      const host = new ScriptTaskHost(deviceTaskHostPort(context));
      this.taskHost = host;
      await host.start();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'script task host start skipped: %{public}s',
        err instanceof Error ? err.message : String(err));
    }
  }

  private syncModuleRulesAtStart(context: common.Context, text: string): string {
    try {
      const modules = loadModules(new DeviceModuleIo(), moduleDir(context.filesDir));
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), context.filesDir);
      const ruleSources: ModuleRuleSource[] = moduleRuleSources(modules);
      const dnsSources: ModuleDnsSource[] = moduleDnsSources(modules);
      const hostSources: ModuleHostsSource[] = moduleHostsSources(modules);
      appendLegacySources(ruleSources, dnsSources, hostSources, legacy.ok ? legacy.sources : null);
      const sync: ModuleRuleSync = syncModuleRules(text, ruleSources);
      if (!sync.ok) {
        return text;
      }
      const dns: ModuleDnsSync = syncModuleDns(sync.text, dnsSources);
      if (!dns.ok) {
        return sync.text;
      }
      const hosts: ModuleHostsSync = syncModuleHosts(dns.text, hostSources);
      return hosts.ok ? hosts.text : dns.text;
    } catch (_) {
      return text;
    }
  }

  private async ensureMitmProxy(context: common.Context): Promise<MitmTargets> {
    const none: MitmTargets = { active: false, port: MITM_PORT, rejectQuic: false, chainKernel: false };
    try {
      const prefs = await loadMitmPrefs(context);
      const status = proxyStatus();
      if (status !== null && status.running) {
        const stopped = stopProxy();
        if (!stopped.ok) {
          return none;
        }
      }
      if (!prefs.enabled) {
        this.mitmStartedForVpn = false;
        return none;
      }
      const additions = loadEnabledModuleAdditions(context);
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), context.filesDir);
      const legacyRules: LegacyMitmAdditions | null = legacy.ok ? legacy.mitm : null;
      const userCompiled: CompiledUserRewrites = compileUserRewrites(loadUserRewrites(context.filesDir));
      const userActive: boolean = userCompiled.rewrites.length > 0 ||
        userCompiled.headerRewrites.length > 0 || userCompiled.bodyRewrites.length > 0;
      const legacyActive: boolean = legacyRules !== null &&
        (legacyRules.blocks.length > 0 || legacyRules.maps.length > 0 || legacyRules.rewrites.length > 0);
      const rewrites: string[] = additions.rewrites.slice();
      if (legacyRules !== null) {
        for (let i = 0; i < legacyRules.rewrites.length; i++) {
          rewrites.push(legacyRules.rewrites[i]);
        }
      }
      for (let i = 0; i < userCompiled.rewrites.length; i++) {
        rewrites.push(userCompiled.rewrites[i]);
      }
      const declarativeRules: MitmDeclarativeAdditions = {
        headerRewrites: userCompiled.headerRewrites,
        bodyRewrites: userCompiled.bodyRewrites
      };
      let hooksEnabled = false;
      if (prefs.scriptsEnabled || legacyActive || userActive) {
        const declarations = await loadScriptDeclarations(context);
        const combined = mergeHookDeclarations(declarations, additions.declarations);
        const snapshot = await buildAndWriteHookManifestAsync(
          context, combined, rewrites, additions.scriptArguments, legacyRules, declarativeRules);
        hooksEnabled = snapshot.ok && (snapshot.scripts > 0 || rewrites.length > 0 || legacyActive || userActive);
      }
      let adminSecret: string = '';
      try {
        adminSecret = await loadControllerSecret(context);
      } catch (_) {
        adminSecret = '';
      }
      const effectiveUpstream: string = prefs.upstream.length > 0
        ? prefs.upstream
        : (prefs.chainKernel ? MITM_BYPASS_UPSTREAM : '');
      const result = startProxyCaptureAll(context.filesDir, hooksEnabled, effectiveUpstream, adminSecret);
      if (!result.ok) {
        this.mitmStartedForVpn = false;
        return none;
      }
      this.mitmStartedForVpn = true;
      return {
        active: true,
        port: MITM_PORT,
        rejectQuic: prefs.rejectQuic,
        chainKernel: prefs.chainKernel
      };
    } catch (_) {
      this.mitmStartedForVpn = false;
      return none;
    }
  }

  private handleNativeFrame(rawFrame: string): void {
    const parsed = parseCoreEventFrame(rawFrame);
    if (parsed.id.length > 0 && this.pendingActions.has(parsed.id)) {
      const waiter = this.pendingActions.get(parsed.id);
      this.pendingActions.delete(parsed.id);
      if (waiter !== undefined) {
        clearTimeout(waiter.timer);
        if (parsed.code === 0) {
          waiter.resolve(parsed.payload);
        } else {
          waiter.reject(new Error(parsed.payload));
        }
      }
      return;
    }

    if (parsed.method === 'quickStart' && this.quickStartWaiter !== null) {
      const waiter = this.quickStartWaiter;
      this.quickStartWaiter = null;
      clearTimeout(waiter.timer);
      waiter.resolve(parsed.payload);
      return;
    }

    if (parsed.method === 'message') {
      try {
        const msg = JSON.parse(parsed.payload) as Record<string, Object>;
        const msgType = typeof msg['type'] === 'string' ? (msg['type'] as string) : '';
        if (msgType === 'TUN_CREATED') {
          AppStorage.setOrCreate<boolean>('mihomoTunnelActive', true);
          AppStorage.setOrCreate<string>('aquascopeCoreTunState', 'TUN_CREATED');
        } else if (msgType === 'TUN_START_FAILED') {
          AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
          AppStorage.setOrCreate<string>('aquascopeCoreTunState', 'TUN_START_FAILED');
        }
      } catch (_) {}
    }

    const snapshot = this.subscribers.slice();
    for (let i = 0; i < snapshot.length; i++) {
      snapshot[i](parsed);
    }
  }
}
