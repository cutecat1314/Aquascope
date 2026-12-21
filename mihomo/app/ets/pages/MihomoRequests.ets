/**
 * 「请求」页：mihomo 内核实时连接（控制端口 WS `/connections`）。
 *
 * 只走 mihomo 内核栈（MihomoVpnAbility + 控制端口）。旧 VpnTunnelAbility /
 * VpnPacket 抓包栈已从应用移除；这里开关 VPN 用 requestMihomo，连接表来自
 * mihomo 的 WS `/connections`。配置面在「配置」页（MihomoConfigHome →
 * MihomoIndex），策略组在「策略」页（MihomoPolicy）。
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import {
  applyConnectionsFrame,
  ConnectionRow,
  filterRows,
  formatBytes,
  removeConnection
} from '../data/ConnectionsModel';
import { ConnectionsSink, ConnectionsSocket } from '../data/ConnectionsSocket';
import { exportFileName, writeConnectionsCsv } from '../data/ConnectionsExport';
import { startMihomoVpn, stopMihomoVpn } from '../data/VpnControl';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { SessionDetailParams } from './MihomoSessionDetail';

const MAX_ROWS = 200;

class RequestsSink implements ConnectionsSink {
  private readonly page: MihomoRequests;

  constructor(page: MihomoRequests) {
    this.page = page;
  }

  onFrame(json: string): void {
    this.page.applyFrame(json);
  }

  onState(state: string, detail: string): void {
    this.page.applyState(state, detail);
  }
}

@Component
export struct MihomoRequests {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @Prop secondary: boolean = false;
  @State rows: ConnectionRow[] = [];
  @State vpnState: string = '检查中';
  @State versionText: string = '';
  @State statusDetail: string = '';
  @State uploadTotal: number = 0;
  @State downloadTotal: number = 0;
  @State liveState: string = '未连接';
  @State liveDetail: string = '等待实时连接';
  @State paused: boolean = false;
  @State searchText: string = '';
  @State filter: string = '全部';
  @State notice: string = '';
  @State busy: boolean = false;

  private socket: ConnectionsSocket | null = null;
  private api: MihomoApi | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private filesDir: string = '';
  private probeTimer: number = -1;

  aboutToAppear(): void {
    this.filesDir = AppStorage.get<string>('filesDir') ?? '';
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
      this.socket = new ConnectionsSocket(CONTROLLER_ENDPOINT_PORT, secret, new RequestsSink(this));
      this.socket.start();
      await this.probeKernel();
      this.probeTimer = setInterval(() => {
        void this.probeKernel();
      }, 3000);
    } catch (err) {
      this.vpnState = '错误';
      this.statusDetail = err instanceof Error ? err.message : String(err);
    }
  }

  private async probeKernel(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null || this.busy) return;
    const result = await api.getVersion();
    if (result.ok && result.data !== undefined) {
      this.vpnState = '运行中';
      this.versionText = `${result.data.version} (meta=${result.data.meta})`;
    } else if (this.vpnState !== '启动中') {
      this.vpnState = '已停止';
      this.versionText = '';
      if (this.socket !== null && this.socket.isRunning()) {
        this.socket.stop();
      }
      if (this.liveState !== '暂停') {
        this.liveState = '未连接';
        this.liveDetail = '内核未启动，启动 VPN 后自动订阅连接';
      }
    }
  }

  private async startVpn(): Promise<void> {
    if (this.busy) return;
    const ctx: common.UIAbilityContext | null = this.ctx;
    const api: MihomoApi | null = this.api;
    if (ctx === null || api === null) {
      this.statusDetail = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.busy = true;
    this.vpnState = '启动中';
    this.statusDetail = '正在请求 VPN 扩展启动 mihomo 内核';
    // 启动流程（释放页面 MITM 端口 → 请求扩展 → 轮询 /version）只有 VpnControl 一处。
    const outcome = await startMihomoVpn(ctx, api);
    this.vpnState = outcome.state;
    this.statusDetail = outcome.detail;
    this.busy = false;
    if (outcome.ok && this.socket !== null && !this.socket.isRunning()) {
      this.socket.start();
    }
    await this.probeKernel();
  }

  private async stopVpn(): Promise<void> {
    if (this.busy) return;
    const ctx: common.UIAbilityContext | null = this.ctx;
    if (ctx === null) {
      this.statusDetail = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.busy = true;
    const outcome = await stopMihomoVpn(ctx);
    this.vpnState = outcome.state;
    this.statusDetail = outcome.detail;
    if (outcome.ok) {
      this.versionText = '';
      this.rows = [];
      this.liveState = '未连接';
      this.liveDetail = '等待实时连接';
    }
    this.busy = false;
    await this.probeKernel();
  }

  private async refreshStatus(): Promise<void> {
    await this.probeKernel();
    if (this.socket !== null && !this.socket.isRunning()) {
      this.socket.start();
    }
  }

  private openConsole(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoIndex' }).catch(() => {});
  }

  applyFrame(json: string): void {
    const result = applyConnectionsFrame(this.rows, json, Date.now(), MAX_ROWS);
    if (result.ok && result.frame !== null) {
      this.rows = result.frame.rows;
      this.uploadTotal = result.frame.uploadTotal;
      this.downloadTotal = result.frame.downloadTotal;
      this.liveDetail = `${this.rows.length} 条连接`;
    } else {
      this.liveDetail = `帧被忽略：${result.error}`;
    }
  }

  applyState(state: string, detail: string): void {
    if ((state === 'error' || state === 'paused') && this.vpnState !== '运行中') {
      this.liveState = '未连接';
      this.liveDetail = '内核未启动，启动 VPN 后自动订阅连接';
      this.paused = false;
      return;
    }
    this.liveState = state;
    this.liveDetail = detail;
    this.paused = state === 'paused';
  }

  private togglePause(): void {
    if (this.socket === null) {
      return;
    }
    if (this.vpnState !== '运行中') {
      this.liveState = '未连接';
      this.liveDetail = '内核未启动，启动 VPN 后自动订阅连接';
      return;
    }
    if (this.socket.isRunning()) {
      this.socket.stop();
    } else {
      this.socket.start();
    }
  }

  private visibleRows(): ConnectionRow[] {
    const filtered = filterRows(this.rows, this.searchText);
    if (this.filter === '全部') {
      return filtered;
    }
    return filtered.filter((row: ConnectionRow) => this.matchesFilter(row));
  }

  private matchesFilter(row: ConnectionRow): boolean {
    const network = row.network.toLowerCase();
    const direct = row.chains.toUpperCase().includes('DIRECT');
    if (this.filter === 'TCP') {
      return network.includes('tcp');
    }
    if (this.filter === 'UDP') {
      return network.includes('udp');
    }
    if (this.filter === '直连') {
      return direct;
    }
    if (this.filter === '代理') {
      return !direct;
    }
    return true;
  }

  private doExport(): void {
    const name = exportFileName(new Date());
    const result = writeConnectionsCsv(this.rows, this.filesDir, name);
    if (result.ok) {
      this.notice = `已导出 ${this.rows.length} 条：${result.path}`;
    } else {
      this.notice = `导出失败：${result.error}`;
    }
  }

  private async closeRow(id: string): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      return;
    }
    const result = await api.closeConnection(id);
    if (result.ok) {
      this.rows = removeConnection(this.rows, id);
      this.liveDetail = '已断开 1 条连接';
    } else {
      this.liveDetail = `断开失败：${result.error}`;
    }
  }

  /**
   * Opens the session detail with the row as it was when tapped. The page
   * renders exactly these kernel fields; it has no live data of its own.
   */
  private openDetail(row: ConnectionRow): void {
    const params: SessionDetailParams = {
      id: row.id,
      host: row.host,
      network: row.network,
      type: row.type,
      sourceIp: row.sourceIp,
      destinationIp: row.destinationIp,
      process: row.process,
      upload: row.upload,
      download: row.download,
      startedAt: row.startedAt,
      duration: row.duration,
      chains: row.chains,
      rule: row.rule
    };
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoSessionDetail', params: params })
      .catch(() => {});
  }

  @Builder
  statCell(label: string, value: string, tone: ResourceColor) {
    Column({ space: 4 }) {
      Text(value).fontSize(NativeUiTheme.DATA).fontWeight(FontWeight.Medium)
        .fontColor(tone).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(label).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(1)
    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
  }

  @Builder
  chip(label: string) {
    Text(label)
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .height(34)
      .padding({ left: 16, right: 16 })
      .borderRadius(17)
      .fontColor(this.filter === label ? Color.White : $r('app.color.native_text'))
      .backgroundColor(this.filter === label ? $r('app.color.native_primary') : $r('app.color.native_surface'))
      .border({ width: 1, color: this.filter === label ? $r('app.color.native_primary') : $r('app.color.native_border') })
      .onClick(() => {
        this.filter = label;
      })
  }

  @Builder
  controlCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text(this.versionText.length > 0 ? `mihomo ${this.versionText}` : 'mihomo 内核未应答')
          .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.busy) {
          LoadingProgress().width(16).height(16)
        }
        Text(this.vpnState)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor(this.vpnState === '运行中' ? $r('app.color.native_success') : $r('app.color.native_muted'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(12)
          .backgroundColor($r('app.color.native_track'))
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.statusDetail.length > 0) {
        Text(this.statusDetail).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).width('100%').maxLines(2)
      }

      Row({ space: 8 }) {
        this.controlButton('启动 VPN', 'primary', () => {
          void this.startVpn();
        })
        this.controlButton('停止 VPN', 'outline', () => {
          void this.stopVpn();
        })
      }.width('100%')
      Row({ space: 8 }) {
        this.controlButton('刷新', 'track', () => {
          void this.refreshStatus();
        })
        this.controlButton('控制台', 'track', () => this.openConsole())
      }.width('100%')
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  controlButton(label: string, kind: string, action: () => void) {
    Text(label)
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .fontWeight(kind === 'primary' ? FontWeight.Medium : FontWeight.Normal)
      .textAlign(TextAlign.Center)
      .height(40)
      .layoutWeight(1)
      .borderRadius(20)
      .fontColor(kind === 'primary' ? Color.White : $r('app.color.native_text'))
      .backgroundColor(kind === 'primary'
        ? $r('app.color.native_primary')
        : (kind === 'outline' ? $r('app.color.native_surface') : $r('app.color.native_track')))
      .border(kind === 'outline' ? { width: 1, color: $r('app.color.native_border') } : { width: 0 })
      .opacity(this.busy ? 0.5 : 1)
      .onClick(() => {
        if (!this.busy) {
          action();
        }
      })
  }

  @Builder
  trafficCard() {
    Column({ space: 10 }) {
      Row() {
        this.statCell('活跃连接', `${this.rows.length}`, $r('app.color.native_text'))
        Column().width(1).height(30).backgroundColor($r('app.color.native_border'))
        this.statCell('累计上传', formatBytes(this.uploadTotal, false), $r('app.color.native_upload'))
        Column().width(1).height(30).backgroundColor($r('app.color.native_border'))
        this.statCell('累计下载', formatBytes(this.downloadTotal, false), $r('app.color.native_download'))
      }.width('100%').alignItems(VerticalAlign.Center)
      Row({ space: 8 }) {
        Text(this.liveState).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).maxLines(1)
        Text(this.liveDetail).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.vpnState === '运行中') {
          Text(this.paused ? '继续' : '暂停')
            .fontSize(NativeUiTheme.CAPTION).height(28)
            .padding({ left: 10, right: 10 })
            .borderRadius(14)
            .fontColor($r('app.color.native_text'))
            .backgroundColor($r('app.color.native_track'))
            .onClick(() => this.togglePause())
        }
        Text('清空')
          .fontSize(NativeUiTheme.CAPTION).height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => {
            this.rows = [];
            this.uploadTotal = 0;
            this.downloadTotal = 0;
          })
      }.width('100%').alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  rowCard(row: ConnectionRow) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(row.network.length > 0 ? row.network.toUpperCase() : row.type)
          .fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_primary'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(8)
          .backgroundColor($r('app.color.native_tint'))
        Text(row.host)
          .fontSize(NativeUiTheme.CARD_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(row.duration).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        Text('断开')
          .fontSize(NativeUiTheme.CAPTION).height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .fontColor($r('app.color.native_error'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => {
            void this.closeRow(row.id);
          })
      }.width('100%').alignItems(VerticalAlign.Center)

      Text(`${row.sourceIp} → ${row.destinationIp}`)
        .fontSize(NativeUiTheme.CAPTION)
        .fontColor($r('app.color.native_muted'))
        .width('100%').maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Text(`规则 ${row.rule} · ${row.chains}`)
        .fontSize(NativeUiTheme.CAPTION)
        .fontColor($r('app.color.native_muted'))
        .width('100%').maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      Row({ space: 12 }) {
        Text(`↑${formatBytes(row.upload, true)}`)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_upload'))
        Text(`↓${formatBytes(row.download, true)}`)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_download'))
        Blank()
        Text(row.process)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '55%' })
      }.width('100%').alignItems(VerticalAlign.Center)
    }
    .padding(NativeUiTheme.CARD_PADDING)
    .width('100%')
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
    .onClick(() => this.openDetail(row))
  }

  build() {
    Column({ space: NativeUiTheme.SECTION_SPACE }) {
      Row({ space: 10 }) {
        if (this.secondary) {
          Text('‹')
            .fontSize(26)
            .width(36)
            .height(36)
            .textAlign(TextAlign.Center)
            .fontColor($r('app.color.native_text'))
            .onClick(() => NativeUiStore.leaveAdvanced())
        }
        Column({ space: 4 }) {
          Text('请求').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text('实时连接与流量 · mihomo /connections')
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Center)

      this.controlCard()
      this.trafficCard()

      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索 域名 / IP / 进程 / 规则 / 链', text: this.searchText })
          .height(NativeUiTheme.SEARCH_HEIGHT)
          .borderRadius(NativeUiTheme.RADIUS_PILL)
          .fontSize(NativeUiTheme.BODY_MEDIUM)
          .placeholderColor($r('app.color.native_muted'))
          .backgroundColor($r('app.color.native_surface'))
          .border({ width: 1, color: $r('app.color.native_border') })
          .layoutWeight(1)
          .onChange((value: string) => {
            this.searchText = value;
          })
        Text('导出')
          .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
          .padding({ left: 16, right: 16 })
          .borderRadius(NativeUiTheme.RADIUS_PILL)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => this.doExport())
      }.width('100%')

      Row({ space: 8 }) {
        this.chip('全部')
        this.chip('TCP')
        this.chip('UDP')
        this.chip('直连')
        this.chip('代理')
      }.width('100%')

      if (this.notice.length > 0) {
        Text(this.notice).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).width('100%').maxLines(2)
      }

      if (this.visibleRows().length === 0) {
        Column({ space: 8 }) {
          Text(this.rows.length === 0 ? '暂无连接' : '无匹配连接')
            .fontSize(NativeUiTheme.BODY).fontColor($r('app.color.native_text'))
          Text(this.rows.length === 0 ? '启动 VPN 并产生流量后，连接会实时出现在这里' : '换个关键词或筛选条件试试')
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        .width('100%')
        .padding(NativeUiTheme.EMPTY_PADDING)
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          ForEach(this.visibleRows(), (row: ConnectionRow) => {
            ListItem() {
              this.rowCard(row)
            }
          }, (row: ConnectionRow) => row.id)
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.native_background'))
  }
}
