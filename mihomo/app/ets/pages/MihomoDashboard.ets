/**
 * 「仪表」页（Loon 式首屏）：大开关 + 实时速率卡 + 流量模式（底部 sheet）+ 快捷卡片
 * + 累计流量。
 *
 * 开关、模式、累计流量都来自 mihomo 控制端口；策略组/节点/规则/插件/脚本/MITM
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
import { buildProxyGroups } from '../data/ProxyGroupModel';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { loadModules, moduleDir } from '../data/ModuleStore';
import { loadScriptDeclarations } from '../data/MitmHooks';
import { parseScriptConfig } from '../script/ScriptDecl';
import { MITM_PORT, isMitmListenerUp, proxyStatus } from '../data/MitmApi';
import { startMihomoVpn, stopMihomoVpn } from '../data/VpnControl';
import { NativeUiStore } from '../../nativeui/NativeUiStore';

const MAX_ROWS = 50;
/** Sheet order follows the kernel's own naming: direct → rule → global. */
const SHEET_MODES: string[] = ['direct', 'rule', 'global'];

function modeLabel(mode: string): string {
  if (mode === 'global') {
    return '全局代理';
  }
  if (mode === 'direct') {
    return '全局直连';
  }
  return '规则分流';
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
  @State vpnState: string = '检查中';
  @State versionText: string = '';
  @State statusDetail: string = '';
  @State busy: boolean = false;
  @State mode: string = 'rule';
  @State modeStatus: string = '';
  @State showModeSheet: boolean = false;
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

  private socket: ConnectionsSocket | null = null;
  private traffic: ConnectionsSocket | null = null;
  private api: MihomoApi | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private snapshot: ConnectionRow[] = [];
  private probeTimer: number = -1;

  aboutToAppear(): void {
    void this.bootstrap();
  }

  aboutToDisappear(): void {
    if (this.probeTimer >= 0) {
      clearInterval(this.probeTimer);
      this.probeTimer = -1;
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
    } catch (err) {
      this.vpnState = '错误';
      this.statusDetail = err instanceof Error ? err.message : String(err);
    }
  }

  private running(): boolean {
    return this.vpnState === '运行中';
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
        await this.refreshCounts();
      }
    } else if (this.vpnState !== '启动中') {
      this.vpnState = '已停止';
      this.versionText = '';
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
  }

  applyTrafficState(state: string, detail: string): void {
    if (state === 'open') {
      this.rateState = '实时';
    } else if (state === 'connecting') {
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
      const outcome = await stopMihomoVpn(ctx);
      this.vpnState = outcome.state;
      this.statusDetail = outcome.detail;
      if (outcome.ok) {
        this.totals = '';
        this.liveCount = 0;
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
    } else {
      this.groupCount = '-';
      this.nodeCount = '-';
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

  @Builder
  rateCard(title: string, upload: boolean) {
    Column({ space: 4 }) {
      Text(title).fontSize(12).fontColor($r('app.color.native_muted'))
      // @Builder arguments are evaluated once (by value). A state read inside the
      // builder, not a copied string argument, is what subscribes the Text to updates.
      Text(upload ? this.upRate : this.downRate).fontSize(20).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text')).maxLines(1)
    }
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .layoutWeight(1)
    .borderRadius(10)
    .backgroundColor($r('app.color.native_surface'))
  }

  @Builder
  modeSheet() {
    Column() {
      ForEach(SHEET_MODES, (item: string) => {
        Row({ space: 12 }) {
          Text(modeLabel(item)).fontSize(16).fontColor($r('app.color.native_text')).layoutWeight(1)
          // A bordered dot instead of Circle().fill()/.stroke(): those two attributes
          // are SDK 26+ and the downlevel floor is API 20.
          Row()
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor(this.mode === item ? this.accent : Color.Transparent)
            .border({ width: 2, color: this.mode === item ? this.accent : $r('app.color.native_muted') })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .onClick(() => {
          this.showModeSheet = false;
          void this.setMode(item);
        })
      }, (item: string) => `${item}-${this.mode}`)
    }
    .width('100%')
    .padding({ top: 4, bottom: 16 })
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

  @Builder
  card(title: string, field: string, action: () => void) {
    Column({ space: 4 }) {
      Text(title).fontSize(12).fontColor($r('app.color.native_muted'))
      Text(this.cardValue(field)).fontSize(18).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .width('48%')
    .margin({ bottom: 8 })
    .borderRadius(10)
    .backgroundColor($r('app.color.native_surface'))
    .onClick(() => action())
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Text('仪表').fontSize(24).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Blank()
          Button('刷新').fontSize(12).height(30)
            .onClick(() => { void this.refreshCounts(); })
          if (this.busy) { LoadingProgress().width(18).height(18) }
        }.width('100%')

        Text(this.versionText.length > 0 ? `mihomo ${this.versionText}` : 'mihomo 内核未应答')
          .fontSize(12).fontColor($r('app.color.native_muted')).width('100%')

        Column({ space: 8 }) {
          Button(this.running() ? '停止' : '启动', { type: ButtonType.Circle })
            .width(120)
            .height(120)
            .fontSize(20)
            .fontColor(Color.White)
            .backgroundColor(this.running() ? Color.Gray : this.accent)
            .enabled(!this.busy)
            .onClick(() => { void this.toggleVpn(); })
          Text(this.vpnState).fontSize(14).fontColor($r('app.color.native_text'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)

        Row({ space: 8 }) {
          this.rateCard('上行', true)
          this.rateCard('下行', false)
        }.width('100%')
        Text(`实时速率 · ${this.rateState}`).fontSize(11)
          .fontColor($r('app.color.native_muted')).width('100%')

        Row({ space: 8 }) {
          Text('流量模式').fontSize(14).fontColor($r('app.color.native_text'))
          Blank()
          Text(modeLabel(this.mode)).fontSize(14).fontColor(this.accent)
          Text('›').fontSize(18).fontColor($r('app.color.native_muted'))
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(10)
        .backgroundColor($r('app.color.native_surface'))
        .onClick(() => { this.showModeSheet = true; })
        .bindSheet($$this.showModeSheet, this.modeSheet(), {
          height: 300,
          showClose: true,
          title: { title: '流量模式' }
        })

        if (this.modeStatus.length > 0) {
          Text(this.modeStatus).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        }

        Row({ space: 8 }) {
          Text(this.totals.length === 0 ? '累计流量等待快照' : this.totals)
            .fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
          Text(`${this.liveState} · ${this.liveCount} 条`).fontSize(12)
            .fontColor($r('app.color.native_muted'))
        }.width('100%')

        if (this.socketDetail.length > 0) {
          Text(this.socketDetail).fontSize(12).fontColor($r('app.color.native_muted'))
            .width('100%').maxLines(2)
        }

        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          this.card('策略组', 'group', () => NativeUiStore.switchTab('tools'))
          this.card('节点', 'node', () => NativeUiStore.switchTab('tools'))
          this.card('规则', 'rule', () => NativeUiStore.switchTab('config'))
          this.card('实时连接', 'live', () => NativeUiStore.switchTab('requests'))
          this.card('插件包', 'module', () => this.push('mihomo/pages/MihomoModules'))
          this.card('脚本', 'script', () => this.push('mihomo/pages/MihomoScripts'))
          this.card('MITM', 'mitm', () => this.push('mihomo/pages/MihomoMitm'))
          this.card('控制台', 'console', () => this.push('mihomo/pages/MihomoIndex'))
        }.width('100%')

        if (this.statusDetail.length > 0) {
          Text(this.statusDetail).fontSize(12).fontColor($r('app.color.native_muted'))
            .width('100%').maxLines(3)
        }
      }
      .padding(12)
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
