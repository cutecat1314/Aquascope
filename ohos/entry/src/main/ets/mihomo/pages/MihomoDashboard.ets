/**
 * 「仪表」页（设计文档 §5.1.1）：品牌头 + 电源环形卡（状态/连接时长/上下行）
 * + 运行模式分段 + 当前策略卡 + 60 秒实时流量图 + 统计四格。
 *
 * 开关、模式、策略、累计流量都来自 mihomo 控制端口；策略、请求、配置等完整操作
 * 统一在底部对应主 Tab 完成，避免首页堆叠重复导航入口。
 *
 * 速率卡接内核 `/traffic` WebSocket（每秒一帧，`hub/route/server.go:371`）。socket 跟随
 * 内核探活：内核不应答时不开连接，卡片回到 `—` 并标注「未连接」，不显示推算或历史值。
 */
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import pasteboard from '@ohos.pasteboard';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager } from '../core/CoreManager';
import { PhysicalNetworkInfo } from '../core/NetworkMonitor';
import { ConfigUpdate, buildConfigPatch, parseKernelConfigText } from '../config/ConfigPatch';
import {
  ExitProbeSummary,
  buildSpeedTestRequest,
  formatCoreMemoryBytes,
  parseExitProbeResult
} from '../data/CoreToolboxModel';
import {
  DeviceProfileIo,
  ProfileRecord,
  loadProfileIndex,
  markActiveProfile,
  readProfileContent,
  saveProfile
} from '../data/ProfileStore';
import { isProfileDueForUpdate } from '../data/ProxyPrefsModel';
import { loadProxyPrefs } from '../data/ProxyPrefsStore';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import {
  fetchSubscriptionText,
  formatSubscriptionQuota,
  subscriptionUsedPercent,
  updateFromSubscription
} from '../data/Subscription';
import { ReloadAttempt } from '../config/ConfigReload';
import { HotReload, loadHotReload } from '../config/HotReload';
import { applyConnectionsFrame, ConnectionRow, formatBytes } from '../data/ConnectionsModel';
import { ConnectionsSink, ConnectionsSocket } from '../data/ConnectionsSocket';
import { TrafficRates, parseTrafficFrame } from '../data/TrafficModel';
import { KernelProxies } from '../data/MihomoApi';
import { ProxyGroupRow, buildProxyGroups } from '../data/ProxyGroupModel';
import { startMihomoVpn, stopMihomoVpn } from '../data/VpnControl';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { NativeBrandWave } from '../../nativeui/NativeBrandWave';
import { NativeAnimatedRate } from '../../nativeui/NativeAnimatedRate';
import { NativeAquaPulse } from '../../nativeui/NativeAquaPulse';
import { NativePulseController } from '../../nativeui/NativePulseController';
import { NativeTrafficChart } from '../../nativeui/NativeTrafficChart';
import { vpnPulsePhase, vpnStatusLabel, vpnTone } from '../data/VpnStateCopy';
import { AppLanguage, LANGUAGE_STORAGE_KEY, localize } from '../config/Appearance';

const MAX_ROWS = 50;
const CHART_SAMPLES = 60;

class ModeOption {
  value: string;
  label: string;

  constructor(value: string, label: string) {
    this.value = value;
    this.label = label;
  }
}

/** Segment order follows the design prototype: rule → global → direct. */
const MODES: ModeOption[] = [new ModeOption('rule', '规则'), new ModeOption('global', '全局'),
  new ModeOption('direct', '直连')];

interface TrafficRaw {
  up?: number;
  down?: number;
}

interface ProxyHistorySample {
  delay: number;
}

function modeLabel(mode: string): string {
  if (mode === 'global') {
    return '全局代理';
  }
  if (mode === 'direct') {
    return '全局直连';
  }
  return '规则分流';
}

function formatDuration(ms: number): string {
  const total: number = Math.max(0, Math.floor(ms / 1000));
  const hours: number = Math.floor(total / 3600);
  const minutes: number = Math.floor((total % 3600) / 60);
  const seconds: number = total % 60;
  const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
  return `${pad(hours)}:${pad(minutes)}:${pad(seconds)}`;
}

class DashboardSink implements ConnectionsSink {
  private readonly page: MihomoDashboard;

  constructor(page: MihomoDashboard) {
    this.page = page;
  }

  onFrame(json: string): void {
    this.page.applyFrame(json);
  }

  onState(state: string, detail: string): void {
    this.page.applyState(state, detail);
  }
}

class TrafficSink implements ConnectionsSink {
  private readonly page: MihomoDashboard;

  constructor(page: MihomoDashboard) {
    this.page = page;
  }

  onFrame(json: string): void {
    this.page.applyTrafficFrame(json);
  }

  onState(state: string, detail: string): void {
    this.page.applyTrafficState(state, detail);
  }
}

@Component
export struct MihomoDashboard {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeReduceMotion') reduceMotion: boolean = false;
  @StorageLink(LANGUAGE_STORAGE_KEY) lang: AppLanguage = 'zh-Hans';
  @State brandReveal: boolean = false;
  /** Smoothed height of the brand pulse (0.75 – 1.15). */
  @State pulseAmplitude: number = NativePulseController.REST;
  @State transferring: boolean = false;
  @State disconnecting: boolean = false;
  @State vpnState: string = '检查中';
  @State versionText: string = '';
  @State statusDetail: string = '';
  @State busy: boolean = false;
  @State mode: string = 'rule';
  @State modeStatus: string = '';
  @State upRate: string = '—';
  @State downRate: string = '—';
  @State rateState: string = '未连接';
  @State totals: string = '';
  @State liveCount: number = 0;
  @State liveState: string = '未连接';
  @State socketDetail: string = '';
  @State ruleCount: string = '-';
  @State durationText: string = '未连接';
  @State policyGroup: string = '';
  @State policyNow: string = '';
  @State policyDelay: string = '';
  @State downHistory: number[] = [];
  @State upHistory: number[] = [];
  @State netType: string = '';
  @State netIface: string = '';
  @State netIp: string = '';
  @State netGateway: string = '';
  @State netDns: string = '';
  @State dnsSyncNote: string = '';
  @State refreshing: boolean = false;
  @State ipv6Enabled: boolean = false;
  @State allowLanEnabled: boolean = false;
  @State mixedPort: number = 7890;
  @State quickOptionNote: string = '';
  @State exitProbing: boolean = false;
  @State exitProbe: ExitProbeSummary | null = null;
  @State exitProbeNote: string = '';
  @State savedProfiles: ProfileRecord[] = [];
  @State activeProfileIdx: number = 0;
  @State activeProfileName: string = '';
  @State activeProfileMeta: string = '';
  @State activeProfileUrl: string = '';
  @State activeProfileQuotaText: string = '';
  @State activeProfileUsedPct: number = -1;
  @State activeProfileDue: boolean = false;
  @State updatingActiveProfile: boolean = false;
  @State profileSwitchNote: string = '';
  @State coreMemoryText: string = '-';

  private socket: ConnectionsSocket | null = null;
  private traffic: ConnectionsSocket | null = null;
  private api: MihomoApi | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private snapshot: ConnectionRow[] = [];
  private probeTimer: number = -1;
  private tickTimer: number = -1;
  private connectedAt: number = 0;
  private tickCount: number = 0;
  private pulse: NativePulseController = new NativePulseController();

  aboutToAppear(): void {
    this.revealBrand();
    void this.bootstrap();
  }

  private motion(value: number): number {
    return NativeUiTheme.duration(this.reduceMotion, value);
  }

  /**
   * One-time entrance for the brand header (≤520 ms). The flag lives in
   * AppStorage, so returning from the background or switching tabs does not
   * replay it; reduce-motion skips straight to the final frame.
   */
  private revealBrand(): void {
    if (this.reduceMotion || AppStorage.get<boolean>('nativeBrandRevealed') === true) {
      this.brandReveal = true;
      return;
    }
    AppStorage.setOrCreate<boolean>('nativeBrandRevealed', true);
    setTimeout(() => {
      this.getUIContext().animateTo({ duration: this.motion(NativeUiTheme.MOTION_DRAW), curve: Curve.EaseOut }, () => {
        this.brandReveal = true;
      });
    }, 16);
  }

  private statusColor(): Resource {
    const tone = vpnTone(this.vpnState);
    if (tone === 'success') {
      return $r('app.color.native_success');
    }
    if (tone === 'warning') {
      return $r('app.color.native_warning');
    }
    if (tone === 'error') {
      return $r('app.color.native_error');
    }
    return $r('app.color.native_muted');
  }

  private statusLine(): string {
    if (this.running()) {
      return this.connectedAt > 0 ? `已连接 ${this.durationText}` : '流量经 mihomo 内核转发';
    }
    if (this.vpnState === '启动中' || this.vpnState === '检查中') {
      return '';
    }
    return '点击波形建立连接';
  }

  /** No live frame: the wave falls back to its resting height. */
  private resetPulse(): void {
    this.pulse.reset();
    this.pulseAmplitude = NativePulseController.REST;
    this.transferring = false;
  }

  aboutToDisappear(): void {
    if (this.probeTimer >= 0) {
      clearInterval(this.probeTimer);
      this.probeTimer = -1;
    }
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
    if (this.socket !== null) {
      this.socket.stop();
    }
    if (this.traffic !== null) {
      this.traffic.stop();
    }
  }

  private async bootstrap(): Promise<void> {
    try {
      const host = this.getUIContext().getHostContext();
      if (host === undefined) {
        throw new Error('页面上下文不可用（页面可能已销毁）');
      }
      this.ctx = host as common.UIAbilityContext;
      const secret: string = await loadControllerSecret(this.ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
      this.socket = new ConnectionsSocket(CONTROLLER_ENDPOINT_PORT, secret, new DashboardSink(this));
      // `/traffic` takes no `interval`; it starts with the first successful probe.
      this.traffic = new ConnectionsSocket(CONTROLLER_ENDPOINT_PORT, secret, new TrafficSink(this), '/traffic', '');
      this.socket.start();
      await this.probeKernel();
      void this.refreshNetworkInfo();
      void this.refreshActiveProfile();
      void this.refreshCoreMemory();
      // A kernel that was already answering (debug auto-start, background recovery)
      // was refreshed by the transition inside probeKernel; only read ahead when
      // it is still down, so module/script inventory is visible with VPN stopped.
      if (!this.running()) {
        await this.refreshCounts();
      }
      this.probeTimer = setInterval(() => {
        void this.probeKernel();
      }, 3000);
      this.tickTimer = setInterval(() => {
        this.tick();
      }, 1000);
    } catch (err) {
      this.vpnState = '错误';
      this.statusDetail = err instanceof Error ? err.message : String(err);
    }
  }

  private running(): boolean {
    return this.vpnState === '运行中';
  }

  /** One-second clock: connection duration and a 12 s policy refresh while running. */
  private tick(): void {
    this.durationText = this.connectedAt > 0 ? formatDuration(Date.now() - this.connectedAt) : '未连接';
    this.tickCount++;
    if (this.running() && this.tickCount % 12 === 0) {
      void this.refreshPolicy();
      void this.refreshCoreMemory();
    }
  }

  private async probeKernel(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null || this.busy) return;
    const wasRunning: boolean = this.running();
    const result = await api.getVersion();
    const config = result.ok ? await api.getConfigs() : null;
    const tunnelReady: boolean = config !== null && config.ok && config.data?.tun?.enable === true;
    if (result.ok && result.data !== undefined && tunnelReady) {
      this.vpnState = '运行中';
      this.versionText = `${result.data.version} (meta=${result.data.meta})`;
      if (!wasRunning) {
        // The first probe can race the VPN extension bringing the controller up
        // (the bootstrap read then gets connection-refused and '-' counts).
        // Fill the counters on the stopped → running transition, not just once.
        this.connectedAt = Date.now();
        await this.refreshCounts();
        void this.refreshNetworkInfo();
        void this.refreshCoreMemory();
      }
    } else if (this.vpnState !== '启动中') {
      this.vpnState = '已停止';
      this.versionText = '';
      this.connectedAt = 0;
      this.coreMemoryText = '-';
    }
    this.syncTrafficSocket();
  }

  /**
   * `/traffic` only answers while the kernel runs, so the socket follows the probe
   * instead of retrying against a stopped kernel.
   */
  private syncTrafficSocket(): void {
    const socket: ConnectionsSocket | null = this.traffic;
    if (socket === null) {
      return;
    }
    if (this.running() && !socket.isRunning()) {
      socket.start();
    } else if (!this.running() && socket.isRunning()) {
      socket.stop();
    }
  }

  applyTrafficFrame(json: string): void {
    const rates: TrafficRates | null = parseTrafficFrame(json);
    if (rates === null) {
      return;
    }
    this.upRate = rates.up;
    this.downRate = rates.down;
    this.pushSample(json);
  }

  /**
   * The chart and the brand pulse need raw bytes, while `TrafficRates` carries
   * formatted text only. A malformed frame is ignored by `parseTrafficFrame`
   * before reaching here.
   */
  private pushSample(json: string): void {
    let up: number = 0;
    let down: number = 0;
    try {
      const raw = JSON.parse(json) as TrafficRaw;
      if (typeof raw.up === 'number' && Number.isFinite(raw.up) && raw.up >= 0) {
        up = raw.up;
      }
      if (typeof raw.down === 'number' && Number.isFinite(raw.down) && raw.down >= 0) {
        down = raw.down;
      }
    } catch (err) {
      return;
    }
    const downs: number[] = this.downHistory.slice();
    const ups: number[] = this.upHistory.slice();
    downs.push(down);
    ups.push(up);
    this.downHistory = downs.length > CHART_SAMPLES ? downs.slice(downs.length - CHART_SAMPLES) : downs;
    this.upHistory = ups.length > CHART_SAMPLES ? ups.slice(ups.length - CHART_SAMPLES) : ups;
    // The wave only carries the trend: its height follows the documented
    // speed brackets, the exact figures stay in the readouts.
    this.pulseAmplitude = this.pulse.update(up, down);
    this.transferring = up + down > 0;
  }

  applyTrafficState(state: string, detail: string): void {
    if (state === 'open') {
      this.rateState = '实时';
      return;
    }
    this.resetPulse();
    if (state === 'connecting') {
      this.rateState = '连接中';
    } else if (state === 'paused') {
      this.rateState = '已暂停';
      this.upRate = '—';
      this.downRate = '—';
    } else {
      this.rateState = '未连接';
      this.upRate = '—';
      this.downRate = '—';
    }
  }

  private async toggleVpn(): Promise<void> {
    if (this.busy) return;
    const ctx: common.UIAbilityContext | null = this.ctx;
    const api: MihomoApi | null = this.api;
    if (ctx === null || api === null) {
      this.statusDetail = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.busy = true;
    if (this.running()) {
      // The kernel keeps answering until the teardown finishes; the button
      // shows the documented "正在断开" phase meanwhile.
      this.disconnecting = true;
      const outcome = await stopMihomoVpn(ctx);
      this.disconnecting = false;
      this.vpnState = outcome.state;
      this.statusDetail = outcome.detail;
      if (outcome.ok) {
        this.totals = '';
        this.liveCount = 0;
        this.connectedAt = 0;
        this.downHistory = [];
        this.upHistory = [];
        this.resetPulse();
      }
    } else {
      this.vpnState = '启动中';
      this.statusDetail = '正在请求 VPN 扩展启动 mihomo 内核';
      const outcome = await startMihomoVpn(ctx, api);
      this.vpnState = outcome.state;
      this.statusDetail = outcome.detail;
    }
    this.busy = false;
    await this.probeKernel();
    await this.refreshCounts();
  }

  private async setMode(next: string): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      this.modeStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.modeStatus = '切换中…';
    // PATCH body 只能由 ConfigPatch 生成（schema 校验 + 内核要求的扁平/嵌套形状）。
    const updates: ConfigUpdate[] = [{ key: 'mode', value: next }];
    const patch = buildConfigPatch(updates);
    if (!patch.ok) {
      this.modeStatus = `切换失败：${patch.reason}`;
      return;
    }
    const res = await api.patchConfigs(patch.body);
    if (!res.ok) {
      this.modeStatus = `切换失败 ${res.status} ${res.error}`;
      return;
    }
    this.mode = next;
    this.modeStatus = `已切换为 ${modeLabel(next)}`;
  }

  /** 当前策略只读：优选取到 now 的选择器组，延时取节点最后一次历史。 */
  private applyPolicy(data: KernelProxies): void {
    const groups: ProxyGroupRow[] = buildProxyGroups(data.proxies);
    let chosen: ProxyGroupRow | null = null;
    for (let i = 0; i < groups.length; i++) {
      if (groups[i].now.length > 0) {
        chosen = groups[i];
        break;
      }
    }
    if (chosen === null) {
      this.policyGroup = '';
      this.policyNow = '';
      this.policyDelay = '';
      return;
    }
    this.policyGroup = chosen.name;
    this.policyNow = chosen.now;
    this.policyDelay = '';
    const entry = data.proxies[chosen.now];
    if (entry !== undefined && entry.history !== undefined && entry.history.length > 0) {
      const history = entry.history as ProxyHistorySample[];
      const delay: number = history[history.length - 1].delay;
      this.policyDelay = delay > 0 ? `${delay} ms` : '';
    }
  }

  private async refreshPolicy(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      return;
    }
    const proxies = await api.getProxies();
    if (proxies.ok && proxies.data !== undefined) {
      this.applyPolicy(proxies.data);
    }
  }

  private async refreshNetworkInfo(): Promise<void> {
    try {
      const info: PhysicalNetworkInfo = await CoreManager.getInstance().getNetworkInfo();
      this.netType = info.type;
      this.netIface = info.interface;
      this.netIp = info.ip;
      this.netGateway = info.gateway;
      this.netDns = info.dns.join(', ');
    } catch (_) {
      // Keep previous physical network values on transient query errors.
    }
  }

  private async syncPhysicalDns(): Promise<void> {
    this.dnsSyncNote = localize(this.lang, '正在同步物理 DNS…', 'Syncing physical DNS…');
    await CoreManager.getInstance().pushSystemDns();
    await this.refreshNetworkInfo();
    this.dnsSyncNote = this.netDns.length > 0
      ? localize(this.lang, `已下推 ${this.netDns}`, `Pushed ${this.netDns}`)
      : localize(this.lang, '未检测到物理网络 DNS', 'No physical DNS detected');
  }

  /** 计数只读；任何一项失败都显示 '-'，不覆盖其它已取到的值。 */
  private async refreshCounts(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      return;
    }
    const proxies = await api.getProxies();
    if (proxies.ok && proxies.data !== undefined) {
      this.applyPolicy(proxies.data);
    } else {
      this.policyGroup = '';
      this.policyNow = '';
      this.policyDelay = '';
    }
    const rules = await api.getRules();
    this.ruleCount = rules.ok && rules.data !== undefined ? `${rules.data.rules.length}` : '-';
    const configs = await api.getConfigsJson();
    if (configs.ok && configs.data !== undefined) {
      const parsed = parseKernelConfigText(configs.data);
      if (parsed.ok && parsed.values !== undefined) {
        this.mode = parsed.values.mode;
        this.ipv6Enabled = parsed.values.ipv6;
        this.allowLanEnabled = parsed.values.allowLan;
        this.mixedPort = parsed.values.mixedPort;
      }
    }
  }

  private async patchQuickBoolean(key: string, label: string, nextValue: boolean): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      return;
    }
    const updates: ConfigUpdate[] = [{ key: key, value: nextValue ? 'true' : 'false' }];
    const patch = buildConfigPatch(updates);
    if (!patch.ok) {
      this.quickOptionNote = patch.reason;
      return;
    }
    const res = await api.patchConfigs(patch.body);
    if (!res.ok) {
      this.quickOptionNote = `${label}修改失败（请先启动内核）`;
      await this.refreshCounts();
      return;
    }
    if (key === 'ipv6') {
      this.ipv6Enabled = nextValue;
    } else if (key === 'allow-lan') {
      this.allowLanEnabled = nextValue;
    }
    this.quickOptionNote = `${label}已${nextValue ? '开启' : '关闭'}`;
  }

  private async copyProxyAddress(): Promise<void> {
    const host = this.allowLanEnabled && this.netIp.length > 0 ? this.netIp : '127.0.0.1';
    const addr = `http://${host}:${this.mixedPort}`;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, addr);
      await pasteboard.getSystemPasteboard().setData(data);
      this.quickOptionNote = localize(this.lang, `已复制代理地址 ${addr}`, `Copied ${addr}`);
    } catch (_) {
      this.quickOptionNote = localize(this.lang, '复制失败', 'Copy failed');
    }
  }

  private async refreshCoreMemory(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.coreMemoryText = '-';
      return;
    }
    try {
      const raw = await core.invokeAction('getMemory');
      this.coreMemoryText = formatCoreMemoryBytes(raw);
    } catch (_) {
      // Keep previous memory reading on transient failures.
    }
  }

  private async runForceGc(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.quickOptionNote = localize(this.lang, '内核未运行，无需释放内存', 'Kernel stopped');
      return;
    }
    try {
      await core.invokeAction('forceGc');
      await this.refreshCoreMemory();
      this.quickOptionNote = localize(this.lang, `已触发内核 GC（当前 ${this.coreMemoryText}）`, `GC done (${this.coreMemoryText})`);
      try {
        this.getUIContext().getPromptAction().showToast({ message: this.quickOptionNote, duration: 1500 });
      } catch (_) {}
    } catch (_) {
      this.quickOptionNote = localize(this.lang, '释放内存失败', 'GC failed');
    }
  }

  private async probeOutboundExit(): Promise<void> {
    if (this.exitProbing) {
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.exitProbeNote = localize(this.lang, '请先启动连接后再检测出口 IP', 'Start connection before probing exit IP');
      return;
    }
    this.exitProbing = true;
    this.exitProbeNote = localize(this.lang, '正在检测代理出口 IP 与归属地…', 'Probing outbound IP & region…');
    try {
      const req = buildSpeedTestRequest('cloudflare', 'h2', 5, 4, '');
      const raw = await core.invokeAction('probeSpeedTest', req, 15000);
      const parsed = parseExitProbeResult(raw);
      this.exitProbe = parsed;
      this.exitProbeNote = parsed.ok
        ? localize(this.lang, '出口连通性正常', 'Outbound connectivity OK')
        : `${localize(this.lang, '检测失败', 'Probe failed')}: ${parsed.error}`;
    } catch (err) {
      this.exitProbeNote = `${localize(this.lang, '检测异常', 'Probe error')}: ${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.exitProbing = false;
    }
  }

  private openIndexFocus(focus: string): void {
    const params: Record<string, Object> = { 'focus': focus };
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoIndex', params: params }).catch(() => {});
  }

  private async refreshActiveProfile(): Promise<void> {
    const ctx = this.ctx;
    if (ctx === null) {
      return;
    }
    try {
      const idx = loadProfileIndex(new DeviceProfileIo(), ctx.filesDir);
      this.savedProfiles = idx.items;
      let activeIdx = 0;
      for (let i = 0; i < idx.items.length; i++) {
        if (idx.items[i].id === idx.activeId) {
          activeIdx = i;
          break;
        }
      }
      this.activeProfileIdx = activeIdx;
      const active = idx.items.length > 0 ? idx.items[activeIdx] : null;
      if (active === null) {
        this.activeProfileName = '';
        this.activeProfileMeta = '';
        this.activeProfileUrl = '';
        this.activeProfileQuotaText = '';
        this.activeProfileUsedPct = -1;
        this.activeProfileDue = false;
        return;
      }
      this.activeProfileName = active.name;
      this.activeProfileMeta = `${active.sourceHost} · ${formatBytes(active.bytes, false)}`;
      this.activeProfileUrl = active.url;
      if (active.userInfo !== undefined) {
        this.activeProfileQuotaText = formatSubscriptionQuota(active.userInfo);
        this.activeProfileUsedPct = active.userInfo.total > 0 ? subscriptionUsedPercent(active.userInfo) : -1;
      } else {
        this.activeProfileQuotaText = '';
        this.activeProfileUsedPct = -1;
      }
      const prefs = await loadProxyPrefs(ctx);
      this.activeProfileDue = prefs.autoUpdateSubscription && active.url.length > 0 &&
        isProfileDueForUpdate(active.updatedAt, Date.now(), prefs.autoUpdateHours);
    } catch (_) {}
  }

  private async updateActiveProfileNow(): Promise<void> {
    const ctx = this.ctx;
    const api = this.api;
    if (ctx === null || api === null || this.updatingActiveProfile) {
      return;
    }
    const active = this.savedProfiles[this.activeProfileIdx];
    if (active === undefined || active.url.length === 0) {
      return;
    }
    this.updatingActiveProfile = true;
    this.profileSwitchNote = localize(this.lang, `正在更新订阅 ${active.name}…`, `Updating ${active.name}…`);
    try {
      const home = kernelHomeDir(ctx.filesDir);
      const hot: HotReload = await loadHotReload(ctx);
      const reload = async (candidate: string): Promise<ReloadAttempt> => {
        if (CoreManager.getInstance().isInitialized()) {
          const err = await CoreManager.getInstance().reloadConfigFile(ctx, candidate);
          return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
        }
        const res = await api.reloadConfig(candidate);
        return { ok: res.ok, status: res.status, error: res.error };
      };
      const outcome = await updateFromSubscription(
        fetchSubscriptionText,
        new DeviceReloadIo(),
        home,
        MAIN_CONFIG_FILE,
        active.url,
        reload,
        hot.ok ? hot.options : undefined
      );
      if (!outcome.ok) {
        this.profileSwitchNote = localize(this.lang, `更新失败：${outcome.error}`, `Update failed: ${outcome.error}`);
        return;
      }
      const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
      const io = new DeviceReloadIo();
      if (io.exists(mainPath)) {
        saveProfile(new DeviceProfileIo(), ctx.filesDir, {
          id: active.id,
          name: active.name,
          url: active.url,
          content: io.readText(mainPath),
          userInfo: outcome.userInfo ?? active.userInfo
        });
      }
      await this.refreshActiveProfile();
      await this.refreshCounts();
      this.profileSwitchNote = localize(this.lang, `订阅 ${active.name} 已更新并生效`, `Updated ${active.name}`);
    } catch (err) {
      this.profileSwitchNote = `${localize(this.lang, '更新异常', 'Update error')}: ${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.updatingActiveProfile = false;
    }
  }

  private profileSelectOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (let i = 0; i < this.savedProfiles.length; i++) {
      out.push({ value: this.savedProfiles[i].name });
    }
    return out;
  }

  private async switchDashboardProfile(index: number): Promise<void> {
    const ctx = this.ctx;
    const api = this.api;
    if (ctx === null || api === null || index < 0 || index >= this.savedProfiles.length) {
      return;
    }
    const target = this.savedProfiles[index];
    const content = readProfileContent(new DeviceProfileIo(), ctx.filesDir, target.id);
    if (content.length === 0) {
      this.profileSwitchNote = `读取配置 ${target.name} 失败`;
      return;
    }
    this.profileSwitchNote = `正在切换至 ${target.name}…`;
    const home = kernelHomeDir(ctx.filesDir);
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (candidate: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, candidate);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(candidate);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await updateFromSubscription(
      async () => ({ ok: true, status: 200, error: '', text: content }),
      new DeviceReloadIo(),
      home,
      MAIN_CONFIG_FILE,
      target.url.length > 0 ? target.url : 'https://local.profile/active.yaml',
      reload,
      hot.ok ? hot.options : undefined
    );
    if (!outcome.ok) {
      this.profileSwitchNote = `切换失败：${outcome.error}`;
      return;
    }
    markActiveProfile(new DeviceProfileIo(), ctx.filesDir, target.id);
    await this.refreshActiveProfile();
    await this.refreshCounts();
    this.profileSwitchNote = `已切换并热加载 ${target.name}`;
  }

  applyFrame(json: string): void {
    const result = applyConnectionsFrame(this.snapshot, json, Date.now(), MAX_ROWS);
    if (result.ok && result.frame !== null) {
      this.snapshot = result.frame.rows;
      this.liveCount = result.frame.rows.length;
      this.totals = `累计 ↓${formatBytes(result.frame.downloadTotal, false)} ↑${formatBytes(result.frame.uploadTotal, false)}`;
    }
  }

  applyState(state: string, detail: string): void {
    this.liveState = state;
    if (state === 'closed' || state === 'error') {
      this.liveCount = 0;
      // Socket state never shares the VPN action result line: a reconnect clears it.
      this.socketDetail = state === 'error' ? detail : '';
    } else if (state === 'open') {
      this.socketDetail = '';
    }
  }

  private tileValue(field: string): string {
    if (field === 'live') {
      return `${this.liveCount}`;
    }
    if (field === 'up') {
      return this.upRate;
    }
    if (field === 'down') {
      return this.downRate;
    }
    return this.ruleCount;
  }

  @Builder
  header() {
    Column({ space: 6 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Row({ space: 8 }) {
            NativeBrandWave({ phase: 'connected', glyphSize: 28, tint: this.accent })
            Text('观澜').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.native_text'))
            Text('Aquascope').fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.native_muted')).letterSpacing(1.1)
          }.alignItems(VerticalAlign.Bottom)
          Text(localize(this.lang, '让每一次网络连接清晰可控。', 'Clear and controllable network traffic.')).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted')).maxLines(1)
          Text(this.versionText.length > 0 ? `mihomo ${this.versionText}` : localize(this.lang, 'mihomo 内核未启动', 'mihomo kernel stopped'))
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.busy) {
          LoadingProgress().width(22).height(22).color(this.accent)
        }
        Button(localize(this.lang, '刷新', 'Refresh'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
          .backgroundColor($r('app.color.native_surface'))
          .fontColor($r('app.color.native_text'))
          .border({ width: 1, color: $r('app.color.native_border') })
          .onClick(() => { void this.probeKernel(); void this.refreshCounts(); void this.refreshNetworkInfo(); void this.refreshCoreMemory(); })
      }.width('100%').alignItems(VerticalAlign.Center)
    }.width('100%').alignItems(HorizontalAlign.Start)
      .opacity(this.brandReveal ? 1 : 0)
      .translate({ y: this.brandReveal ? 0 : NativeUiTheme.REVEAL_OFFSET })
      .animation({ duration: this.motion(NativeUiTheme.MOTION_DRAW), curve: Curve.EaseOut })
  }

  @Builder
  powerCard() {
    Column({ space: 14 }) {
      // The brand wave is the connect control; the label below carries the
      // state and the timer, the row under it the live speeds.
      NativeAquaPulse({
        phase: vpnPulsePhase(this.vpnState, this.transferring, this.disconnecting),
        amplitude: this.pulseAmplitude,
        active: !this.busy,
        label: this.running() ? '停止连接' : '启动连接',
        onToggle: () => { void this.toggleVpn(); }
      })

      Column({ space: 4 }) {
        Text(vpnStatusLabel(this.vpnState)).fontSize(NativeUiTheme.TITLE_SMALL).fontWeight(FontWeight.Medium)
          .fontColor(this.statusColor())
          .animation({ duration: this.motion(NativeUiTheme.MOTION_STATE), curve: Curve.EaseOut })
        Text(this.statusLine())
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
      }.alignItems(HorizontalAlign.Center)

      Row({ space: 12 }) {
        this.speedBlock(localize(this.lang, '↑ 上传', '↑ Upload'), true)
        Divider().vertical(true).height(36).color($r('app.color.native_border'))
        this.speedBlock(localize(this.lang, '↓ 下载', '↓ Download'), false)
      }.width('100%').justifyContent(FlexAlign.Center)

      Text(this.totals.length === 0 ? localize(this.lang, '累计流量等待内核快照', 'Waiting for kernel traffic snapshot') : this.totals)
        .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING_LARGE)
    .borderRadius(NativeUiTheme.CARD_RADIUS_LARGE)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  speedBlock(title: string, upload: boolean) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Row().width(8).height(8).borderRadius(4)
          .backgroundColor(upload ? $r('app.color.native_upload') : $r('app.color.native_download'))
        Text(title).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
      }
      // 状态读取在 builder 内，读数才会订阅速率更新（K47：参数按值复制）。
      NativeAnimatedRate({
        text: upload ? this.upRate : this.downRate,
        textSize: NativeUiTheme.DATA,
        textColor: upload ? $r('app.color.native_upload') : $r('app.color.native_download')
      })
    }.alignItems(HorizontalAlign.Center).layoutWeight(1)
  }

  private modeTextOf(value: string, zhLabel: string): string {
    if (this.lang !== 'en-US') {
      return zhLabel;
    }
    if (value === 'global') return 'Global';
    if (value === 'direct') return 'Direct';
    return 'Rule';
  }

  @Builder
  modeCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text(localize(this.lang, '运行模式', 'Routing Mode')).fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text'))
        Blank()
        Text(this.modeStatus.length > 0 ? this.modeStatus : this.modeTextOf(this.mode, modeLabel(this.mode)))
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(1)
      }.width('100%')

      Row({ space: 8 }) {
        ForEach(MODES, (item: ModeOption) => {
          Button(this.modeTextOf(item.value, item.label), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontWeight(this.mode === item.value ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.mode === item.value ? Color.White : $r('app.color.native_text'))
            .height(40)
            .layoutWeight(1)
            .backgroundColor(this.mode === item.value ? this.accent : $r('app.color.native_track'))
            .animation({ duration: this.motion(NativeUiTheme.MOTION_STATE), curve: Curve.EaseOut })
            .onClick(() => { void this.setMode(item.value); })
        }, (item: ModeOption) => `${item.value}-${this.lang}-${this.mode}`)
      }.width('100%')
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  policyCard() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(localize(this.lang, '当前策略', 'Active Policy')).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        Text(this.policyGroup.length > 0 ? this.policyGroup : localize(this.lang, '暂无策略组', 'No proxy groups'))
          .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 8 }) {
          Text(this.policyNow.length > 0 ? this.policyNow : localize(this.lang, '启动内核后显示当前节点', 'Start kernel to show current node'))
            .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.policyDelay.length > 0) {
            Text(this.policyDelay).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_success'))
          }
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text(localize(this.lang, '切换', 'Switch')).fontSize(NativeUiTheme.BODY_MEDIUM).fontColor(this.accent)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .borderRadius(NativeUiTheme.RADIUS_PILL)
        .backgroundColor($r('app.color.native_tint'))
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16)
        .fontColor([$r('app.color.native_muted')])
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
    .onClick(() => NativeUiStore.switchTab('tools'))
  }

  @Builder
  trafficCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(localize(this.lang, '实时流量', 'Live Traffic')).fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text'))
        Blank()
        Row({ space: 4 }) {
          Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.native_upload'))
          Text(localize(this.lang, '上传', 'Up')).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        Row({ space: 4 }) {
          Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.native_download'))
          Text(localize(this.lang, '下载', 'Down')).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        Text(localize(this.lang, '60 秒', '60s')).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
      }.width('100%')

      if (this.downHistory.length > 0) {
        NativeTrafficChart({ down: this.downHistory, up: this.upHistory })
      } else {
        Text(localize(this.lang, '启动内核后显示最近 60 秒曲线', 'Start kernel to show 60s traffic chart'))
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
          .width('100%').height(56).textAlign(TextAlign.Center)
      }

      Row({ space: 8 }) {
        Text(this.totals.length === 0 ? localize(this.lang, '等待内核累计值', 'Waiting for totals') : this.totals)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${localize(this.lang, '实时速率', 'Rate')} · ${this.rateState}`).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.width('100%')
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  statTile(title: string, field: string, hint: string, action?: () => void) {
    Column({ space: 6 }) {
      Row({ space: 4 }) {
        Text(title).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
        if (action !== undefined) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(12)
            .fontColor([$r('app.color.native_muted')])
        }
      }.width('100%').alignItems(VerticalAlign.Center)
      Text(this.tileValue(field)).fontSize(NativeUiTheme.TITLE).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(hint).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(1)
    }
    .alignItems(HorizontalAlign.Start)
    .padding(NativeUiTheme.CARD_PADDING_SMALL + 4)
    .layoutWeight(1)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
    .onClick(() => {
      if (action !== undefined) {
        action();
      }
    })
  }

  @Builder
  statGrid() {
    Column({ space: NativeUiTheme.LIST_SPACE }) {
      Row({ space: NativeUiTheme.LIST_SPACE }) {
        this.statTile(localize(this.lang, '活跃连接', 'Active Connections'), 'live', this.liveState, () => NativeUiStore.switchTab('requests'))
        this.statTile(localize(this.lang, '下载速率', 'Download'), 'down', localize(this.lang, '来自 /traffic 实时帧', 'Live /traffic stream'))
      }.width('100%')
      Row({ space: NativeUiTheme.LIST_SPACE }) {
        this.statTile(localize(this.lang, '上传速率', 'Upload'), 'up', localize(this.lang, '来自 /traffic 实时帧', 'Live /traffic stream'))
        this.statTile(localize(this.lang, '规则条数', 'Rules'), 'rule', 'GET /rules', () => NativeUiStore.switchTab('config'))
      }.width('100%')
    }.width('100%')
  }

  @Builder
  profileCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(localize(this.lang, '当前配置', 'Active Profile')).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted'))
            if (this.activeProfileDue) {
              Text(localize(this.lang, '待更新', 'Due')).fontSize(NativeUiTheme.MICRO)
                .fontColor(Color.White).padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(8).backgroundColor($r('app.color.native_warning'))
            }
          }
          Text(this.activeProfileName.length > 0 ? this.activeProfileName : localize(this.lang, '内置默认配置', 'Built-in Default'))
            .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.activeProfileMeta.length > 0) {
            Text(this.activeProfileMeta).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        if (this.savedProfiles.length > 1) {
          Select(this.profileSelectOptions())
            .selected(this.activeProfileIdx)
            .value(this.activeProfileName)
            .font({ size: NativeUiTheme.CAPTION })
            .onSelect((idx: number) => { void this.switchDashboardProfile(idx); })
        }
        if (this.activeProfileUrl.length > 0) {
          if (this.updatingActiveProfile) {
            LoadingProgress().width(20).height(20).color(this.accent)
          } else {
            Button(localize(this.lang, '更新', 'Update'), { type: ButtonType.Capsule })
              .fontSize(NativeUiTheme.MICRO).height(28)
              .fontColor(Color.White).backgroundColor(this.accent)
              .onClick(() => { void this.updateActiveProfileNow(); })
          }
        }
        Button(localize(this.lang, '管理', 'Manage'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(28)
          .fontColor(this.accent).backgroundColor($r('app.color.native_tint'))
          .onClick(() => this.openIndexFocus('subscription'))
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.activeProfileQuotaText.length > 0) {
        Column({ space: 4 }) {
          if (this.activeProfileUsedPct >= 0) {
            Progress({ value: this.activeProfileUsedPct, total: 100, type: ProgressType.Linear })
              .width('100%')
              .color(this.activeProfileUsedPct >= 95
                ? $r('app.color.native_error')
                : (this.activeProfileUsedPct >= 80 ? $r('app.color.native_warning') : this.accent))
          }
          Text(this.activeProfileQuotaText)
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }.width('100%')
      }

      if (this.profileSwitchNote.length > 0) {
        Text(this.profileSwitchNote).fontSize(NativeUiTheme.MICRO).fontColor(this.accent).width('100%')
      }
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  quickControlCard() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(localize(this.lang, '代理快捷控制', 'Proxy Quick Controls'))
          .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        Button(localize(this.lang, '复制代理', 'Copy Proxy'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(28)
          .fontColor(this.accent).backgroundColor($r('app.color.native_tint'))
          .onClick(() => { void this.copyProxyAddress(); })
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Text(`${localize(this.lang, '混合端口', 'Mixed Port')}: ${this.allowLanEnabled && this.netIp.length > 0 ? this.netIp : '127.0.0.1'}:${this.mixedPort} · ${localize(this.lang, '内存', 'Mem')}: ${this.coreMemoryText}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Button(localize(this.lang, '释放内存', 'GC'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(26)
          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.runForceGc(); })
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 12 }) {
        Row({ space: 6 }) {
          Text('IPv6').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.ipv6Enabled })
            .selectedColor(this.accent)
            .onChange((isOn: boolean) => {
              if (isOn !== this.ipv6Enabled) {
                void this.patchQuickBoolean('ipv6', 'IPv6', isOn);
              }
            })
        }.layoutWeight(1).alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text(localize(this.lang, '局域网共享', 'Allow LAN')).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_text')).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.allowLanEnabled })
            .selectedColor(this.accent)
            .onChange((isOn: boolean) => {
              if (isOn !== this.allowLanEnabled) {
                void this.patchQuickBoolean('allow-lan', '局域网共享', isOn);
              }
            })
        }.layoutWeight(1).alignItems(VerticalAlign.Center)
      }.width('100%')

      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        Button(localize(this.lang, '诊断工具箱', 'Toolbox'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(30).fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track')).onClick(() => this.openIndexFocus('toolbox'))
        Button(localize(this.lang, '内核日志', 'Logs'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(30).fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track')).onClick(() => this.openIndexFocus('logs'))
        Button(localize(this.lang, '流量排行', 'Stats'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(30).fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track')).onClick(() => this.openIndexFocus('stats'))
        Button(localize(this.lang, '提供者', 'Providers'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(30).fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track')).onClick(() => this.openIndexFocus('resources'))
        Button(localize(this.lang, '分应用', 'Split App'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(30).fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track')).onClick(() => NativeUiStore.openFeature('appFilter'))
      }.width('100%')

      if (this.quickOptionNote.length > 0) {
        Text(this.quickOptionNote).fontSize(NativeUiTheme.MICRO).fontColor(this.accent).width('100%')
      }
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  exitProbeCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(localize(this.lang, '出口 IP 与连通性检测', 'Outbound IP & Connectivity'))
          .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        if (this.exitProbing) {
          LoadingProgress().width(18).height(18).color(this.accent)
        }
        Button(localize(this.lang, '立即检测', 'Probe'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(28)
          .fontColor(this.accent).backgroundColor($r('app.color.native_tint'))
          .enabled(!this.exitProbing)
          .onClick(() => { void this.probeOutboundExit(); })
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.exitProbe !== null && this.exitProbe.ok) {
        Text(`IP: ${this.exitProbe.exitIp || '-'}${this.exitProbe.country.length > 0 ? ` · ${this.exitProbe.country}` : ''}${this.exitProbe.city.length > 0 ? ` · ${this.exitProbe.city}` : ''}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).width('100%')
        if (this.exitProbe.isp.length > 0 || this.exitProbe.outboundChain.length > 0) {
          Text(`${this.exitProbe.isp.length > 0 ? `ISP: ${this.exitProbe.isp}` : ''}${this.exitProbe.outboundChain.length > 0 ? ` · 链路: ${this.exitProbe.outboundChain}` : ''}`)
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }
      } else if (this.exitProbeNote.length > 0) {
        Text(this.exitProbeNote).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
      } else {
        Text(localize(this.lang, '点击检测当前代理出口公网 IP、地区与出站链路', 'Tap to check exit IP, region & outbound chain'))
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
      }
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  networkCard() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(localize(this.lang, '物理网络与系统 DNS', 'Physical Network & DNS'))
          .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        Button(localize(this.lang, '同步 DNS', 'Sync DNS'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(28)
          .fontColor(this.accent)
          .padding({ left: 10, right: 10 })
          .backgroundColor($r('app.color.native_tint'))
          .onClick(() => { void this.syncPhysicalDns(); })
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Text(`${localize(this.lang, '承载', 'Bearer')}: ${this.netType.length > 0 ? this.netType : '-'}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Text(`${localize(this.lang, '网卡', 'Iface')}: ${this.netIface.length > 0 ? this.netIface : '-'}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
      }.width('100%')

      Row({ space: 8 }) {
        Text(`IP: ${this.netIp.length > 0 ? this.netIp : '-'}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Text(`${localize(this.lang, '网关', 'Gateway')}: ${this.netGateway.length > 0 ? this.netGateway : '-'}`)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
      }.width('100%')

      Text(`DNS: ${this.netDns.length > 0 ? this.netDns : '-'}`)
        .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.dnsSyncNote.length > 0) {
        Text(this.dnsSyncNote)
          .fontSize(NativeUiTheme.MICRO).fontColor(this.accent).width('100%').maxLines(1)
      }
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  build() {
    Refresh({ refreshing: $$this.refreshing }) {
      Scroll() {
        Column({ space: NativeUiTheme.SECTION_SPACE }) {
          this.header()
          this.powerCard()
          this.modeCard()
          this.profileCard()
          this.policyCard()
          this.quickControlCard()
          this.exitProbeCard()
          this.trafficCard()

          this.statGrid()
          this.networkCard()

          if (this.socketDetail.length > 0) {
            Text(this.socketDetail).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
              .width('100%').maxLines(2)
          }
          if (this.statusDetail.length > 0) {
            Text(this.statusDetail).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_warning')).width('100%').maxLines(3)
          }
        }
        .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8, bottom: 24 })
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
    .onRefreshing(() => {
      void Promise.all([
        this.probeKernel(),
        this.refreshCounts(),
        this.refreshNetworkInfo(),
        this.refreshActiveProfile(),
        this.refreshCoreMemory()
      ]).finally(() => {
        this.refreshing = false;
      });
    })
  }
}
