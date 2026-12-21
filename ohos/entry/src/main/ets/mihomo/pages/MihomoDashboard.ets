/**
 * 「仪表」页（设计文档 §5.1.1）：品牌头 + 电源环形卡（状态/连接时长/上下行）
 * + 运行模式分段 + 当前策略卡 + 60 秒实时流量图 + 活跃连接/MITM 两格 + 更多入口。
 *
 * 开关、模式、策略、累计流量都来自 mihomo 控制端口；策略组/节点/规则/插件/脚本/MITM
 * 只取计数，真正的操作在「策略」「请求」「配置」三页与各自的功能页里完成。
 *
 * 速率卡接内核 `/traffic` WebSocket（每秒一帧，`hub/route/server.go:371`）。socket 跟随
 * 内核探活：内核不应答时不开连接，卡片回到 `—` 并标注「未连接」，不显示推算或历史值。
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { ConfigUpdate, buildConfigPatch, parseKernelConfigText } from '../config/ConfigPatch';
import { applyConnectionsFrame, ConnectionRow, formatBytes } from '../data/ConnectionsModel';
import { ConnectionsSink, ConnectionsSocket } from '../data/ConnectionsSocket';
import { TrafficRates, parseTrafficFrame } from '../data/TrafficModel';
import { KernelProxies } from '../data/MihomoApi';
import { ProxyGroupRow, buildProxyGroups } from '../data/ProxyGroupModel';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { loadModules, moduleDir } from '../data/ModuleStore';
import { loadScriptDeclarations } from '../data/MitmHooks';
import { parseScriptConfig } from '../script/ScriptDecl';
import { MITM_PORT, isMitmListenerUp, proxyStatus } from '../data/MitmApi';
import { startMihomoVpn, stopMihomoVpn } from '../data/VpnControl';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { NativeBrandWave } from '../../nativeui/NativeBrandWave';
import { NativeAnimatedRate } from '../../nativeui/NativeAnimatedRate';
import { NativeAquaPulse } from '../../nativeui/NativeAquaPulse';
import { NativePulseController } from '../../nativeui/NativePulseController';
import { NativeTrafficChart } from '../../nativeui/NativeTrafficChart';
import { vpnPulsePhase, vpnStatusLabel, vpnTone } from '../data/VpnStateCopy';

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
  @State groupCount: string = '-';
  @State nodeCount: string = '-';
  @State ruleCount: string = '-';
  @State moduleCount: string = '-';
  @State scriptCount: string = '-';
  @State mitmState: string = '-';
  @State durationText: string = '未连接';
  @State policyGroup: string = '';
  @State policyNow: string = '';
  @State policyDelay: string = '';
  @State downHistory: number[] = [];
  @State upHistory: number[] = [];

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
    }
  }

  private async probeKernel(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null || this.busy) return;
    const wasRunning: boolean = this.running();
    const result = await api.getVersion();
    if (result.ok && result.data !== undefined) {
      this.vpnState = '运行中';
      this.versionText = `${result.data.version} (meta=${result.data.meta})`;
      if (!wasRunning) {
        // The first probe can race the VPN extension bringing the controller up
        // (the bootstrap read then gets connection-refused and '-' counts).
        // Fill the counters on the stopped → running transition, not just once.
        this.connectedAt = Date.now();
        await this.refreshCounts();
      }
    } else if (this.vpnState !== '启动中') {
      this.vpnState = '已停止';
      this.versionText = '';
      this.connectedAt = 0;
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

  /** 计数只读；任何一项失败都显示 '-'，不覆盖其它已取到的值。 */
  private async refreshCounts(): Promise<void> {
    const api: MihomoApi | null = this.api;
    const ctx: common.UIAbilityContext | null = this.ctx;
    if (api === null || ctx === null) {
      return;
    }
    const proxies = await api.getProxies();
    if (proxies.ok && proxies.data !== undefined) {
      this.groupCount = `${buildProxyGroups(proxies.data.proxies).length}`;
      this.nodeCount = `${Object.keys(proxies.data.proxies).length}`;
      this.applyPolicy(proxies.data);
    } else {
      this.groupCount = '-';
      this.nodeCount = '-';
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
      }
    }
    try {
      const modules = loadModules(new DeviceModuleIo(), moduleDir(ctx.filesDir));
      let enabled: number = 0;
      for (let i = 0; i < modules.length; i++) {
        if (modules[i].enabled) {
          enabled++;
        }
      }
      this.moduleCount = `${enabled}/${modules.length}`;
    } catch (err) {
      this.moduleCount = '-';
    }
    try {
      const declarations: string = await loadScriptDeclarations(ctx);
      const parsedScripts = parseScriptConfig(declarations);
      this.scriptCount = parsedScripts.ok ? `${parsedScripts.rules.length}` : '-';
    } catch (err) {
      this.scriptCount = '-';
    }
    const own = proxyStatus();
    const listenerUp: boolean = await isMitmListenerUp(MITM_PORT);
    this.mitmState = listenerUp ? '运行中' : (own !== null && own.running ? '页面代理' : '未运行');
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

  private push(url: string): void {
    this.getUIContext().getRouter().pushUrl({ url: url }).catch(() => {});
  }

  private cardValue(field: string): string {
    if (field === 'group') {
      return this.groupCount;
    }
    if (field === 'node') {
      return this.nodeCount;
    }
    if (field === 'rule') {
      return this.ruleCount;
    }
    if (field === 'live') {
      return `${this.liveCount}`;
    }
    if (field === 'module') {
      return this.moduleCount;
    }
    if (field === 'script') {
      return this.scriptCount;
    }
    if (field === 'mitm') {
      return this.mitmState;
    }
    return '全部入口';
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
    if (field === 'rule') {
      return this.ruleCount;
    }
    return this.mitmState;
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
          Text('让每一次网络连接清晰可控。').fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted')).maxLines(1)
          Text(this.versionText.length > 0 ? `mihomo ${this.versionText}` : 'mihomo 内核未启动')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        if (this.busy) {
          LoadingProgress().width(22).height(22).color(this.accent)
        }
        Button('刷新').fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
          .backgroundColor($r('app.color.native_surface'))
          .fontColor($r('app.color.native_text'))
          .borderRadius(16)
          .border({ width: 1, color: $r('app.color.native_border') })
          .onClick(() => { void this.probeKernel(); void this.refreshCounts(); })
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
        this.speedBlock('↑ 上传', true)
        Divider().vertical(true).height(36).color($r('app.color.native_border'))
        this.speedBlock('↓ 下载', false)
      }.width('100%').justifyContent(FlexAlign.Center)

      Text(this.totals.length === 0 ? '累计流量等待内核快照' : this.totals)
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

  @Builder
  modeCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('运行模式').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text'))
        Blank()
        Text(this.modeStatus.length > 0 ? this.modeStatus : modeLabel(this.mode))
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(1)
      }.width('100%')

      Row({ space: 8 }) {
        ForEach(MODES, (item: ModeOption) => {
          Text(item.label)
            .fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontWeight(this.mode === item.value ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.mode === item.value ? Color.White : $r('app.color.native_text'))
            .textAlign(TextAlign.Center)
            .height(40)
            .layoutWeight(1)
            .borderRadius(20)
            .backgroundColor(this.mode === item.value ? this.accent : $r('app.color.native_track'))
            .animation({ duration: this.motion(NativeUiTheme.MOTION_STATE), curve: Curve.EaseOut })
            .onClick(() => { void this.setMode(item.value); })
        }, (item: ModeOption) => item.value)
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
        Text('当前策略').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        Text(this.policyGroup.length > 0 ? this.policyGroup : '暂无策略组')
          .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 8 }) {
          Text(this.policyNow.length > 0 ? this.policyNow : '启动内核后显示当前节点')
            .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.policyDelay.length > 0) {
            Text(this.policyDelay).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_success'))
          }
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text('切换').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor(this.accent)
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
        Text('实时流量').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text'))
        Blank()
        Row({ space: 4 }) {
          Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.native_upload'))
          Text('上传').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        Row({ space: 4 }) {
          Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.native_download'))
          Text('下载').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        Text('60 秒').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
      }.width('100%')

      if (this.downHistory.length > 0) {
        NativeTrafficChart({ down: this.downHistory, up: this.upHistory })
      } else {
        Text('启动内核后显示最近 60 秒曲线')
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
          .width('100%').height(56).textAlign(TextAlign.Center)
      }

      Row({ space: 8 }) {
        Text(this.totals.length === 0 ? '等待内核累计值' : this.totals)
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`实时速率 · ${this.rateState}`).fontSize(NativeUiTheme.CAPTION)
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
  statTile(title: string, field: string, hint: string, action: () => void) {
    Column({ space: 6 }) {
      Text(title).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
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
    .onClick(() => action())
  }

  @Builder
  statGrid() {
    Column({ space: NativeUiTheme.LIST_SPACE }) {
      Row({ space: NativeUiTheme.LIST_SPACE }) {
        this.statTile('活跃连接', 'live', this.liveState, () => NativeUiStore.switchTab('requests'))
        this.statTile('下载速率', 'down', '来自 /traffic 实时帧', () => NativeUiStore.switchTab('requests'))
      }.width('100%')
      Row({ space: NativeUiTheme.LIST_SPACE }) {
        this.statTile('上传速率', 'up', '来自 /traffic 实时帧', () => NativeUiStore.switchTab('requests'))
        this.statTile('规则条数', 'rule', 'GET /rules', () => NativeUiStore.switchTab('config'))
      }.width('100%')
    }.width('100%')
  }

  @Builder
  quickCard(title: string, field: string, action: () => void) {
    Column({ space: 4 }) {
      Text(title).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
      Text(this.cardValue(field)).fontSize(NativeUiTheme.BODY).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .width('48.5%')
    .margin({ bottom: 10 })
    .borderRadius(NativeUiTheme.RADIUS_SMALL + 2)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
    .onClick(() => action())
  }

  build() {
    Scroll() {
      Column({ space: NativeUiTheme.SECTION_SPACE }) {
        this.header()
        this.powerCard()
        this.modeCard()
        this.policyCard()
        this.trafficCard()

        this.statGrid()

        Column({ space: 10 }) {
          Text('更多入口').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).width('100%')
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
            this.quickCard('策略组', 'group', () => NativeUiStore.switchTab('tools'))
            this.quickCard('规则', 'rule', () => NativeUiStore.switchTab('config'))
            this.quickCard('插件包', 'module', () => this.push('mihomo/pages/MihomoModules'))
            this.quickCard('脚本', 'script', () => this.push('mihomo/pages/MihomoScripts'))
          }.width('100%')
        }.width('100%')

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
    .backgroundColor($r('app.color.native_background'))
  }
}
