/**
 * 「请求」页：mihomo 内核实时连接（控制端口 WS `/connections`）。
 *
 * 只走 mihomo 内核栈（MihomoVpnAbility + 控制端口）。VPN 启停由「首页」
 * （MihomoDashboard）统一控制，本页仅订阅 mihomo 的 WS `/connections` 并展示实时连接。
 * 配置面在「配置」页（MihomoConfigHome → MihomoIndex），策略组在「策略」页（MihomoPolicy）。
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager } from '../core/CoreManager';
import {
  applyConnectionsFrame,
  ConnectionRow,
  filterRows,
  formatBytes,
  parseRequestsArray,
  removeConnection,
  sortConnectionRows
} from '../data/ConnectionsModel';
import {
  CONNECTION_FAVORITES_LIMIT,
  loadFavorites,
  saveFavorites,
  toggleFavorite
} from '../data/ConnectionLibrary';
import { ConnectionsSink, ConnectionsSocket } from '../data/ConnectionsSocket';
import { exportFileName, writeConnectionsCsv } from '../data/ConnectionsExport';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { AppLanguage, LANGUAGE_STORAGE_KEY, localize } from '../config/Appearance';
import { SessionDetailParams } from './MihomoSessionDetail';

const MAX_ROWS = 200;
const SORT_MODES: string[] = ['time', 'traffic', 'download', 'host'];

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
  @StorageLink(LANGUAGE_STORAGE_KEY) lang: AppLanguage = 'zh-Hans';
  @State rows: ConnectionRow[] = [];
  @State vpnState: string = '检查中';
  @State uploadTotal: number = 0;
  @State downloadTotal: number = 0;
  @State liveState: string = '未连接';
  @State liveDetail: string = '等待实时连接';
  @State paused: boolean = false;
  @State refreshing: boolean = false;
  @State searchText: string = '';
  @State filter: string = '全部';
  @State sortIdx: number = 0;
  @State viewTab: string = 'live';
  @State trackedRows: ConnectionRow[] = [];
  @State trackingRequests: boolean = false;
  @State favoriteRows: ConnectionRow[] = [];
  @State notice: string = '';

  private socket: ConnectionsSocket | null = null;
  private api: MihomoApi | null = null;
  private filesDir: string = '';
  private probeTimer: number = -1;

  aboutToAppear(): void {
    this.filesDir = AppStorage.get<string>('filesDir') ?? '';
    this.loadFavoriteRows();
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
      const ctx = host as common.UIAbilityContext;
      const secret: string = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
      this.socket = new ConnectionsSocket(CONTROLLER_ENDPOINT_PORT, secret, new RequestsSink(this));
      this.socket.start();
      await this.probeKernel();
      this.probeTimer = setInterval(() => {
        void this.probeKernel();
      }, 3000);
    } catch (err) {
      this.vpnState = '错误';
      this.notice = err instanceof Error ? err.message : String(err);
    }
  }

  private async probeKernel(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) return;
    const result = await api.getVersion();
    if (result.ok && result.data !== undefined) {
      this.vpnState = '运行中';
      if (this.socket !== null && !this.socket.isRunning() && !this.paused) {
        this.socket.start();
      }
    } else {
      this.vpnState = '已停止';
      if (this.socket !== null && this.socket.isRunning()) {
        this.socket.stop();
      }
      if (this.liveState !== '暂停') {
        this.liveState = '未连接';
        this.liveDetail = '内核未启动，在首页启动 VPN 后自动订阅连接';
      }
    }
  }

  private async refreshStatus(): Promise<void> {
    await this.probeKernel();
    if (this.socket !== null && !this.socket.isRunning()) {
      this.socket.start();
    }
    if (this.viewTab === 'requests') {
      await this.refreshTrackedRequests();
    } else if (this.viewTab === 'favorites') {
      this.loadFavoriteRows();
    }
  }

  private async refreshTrackedRequests(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.notice = localize(this.lang, '内核未启动，无法读取请求记录', 'Kernel stopped');
      return;
    }
    try {
      const raw = await core.invokeAction('getRequests');
      this.trackedRows = parseRequestsArray(raw, Date.now(), MAX_ROWS);
      this.notice = localize(this.lang, `已读取 ${this.trackedRows.length} 条内核请求记录`, `Loaded ${this.trackedRows.length} tracked requests`);
    } catch (err) {
      this.notice = `${localize(this.lang, '读取记录失败', 'Load failed')}: ${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async toggleRequestTracking(enable: boolean): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.trackingRequests = false;
      this.notice = localize(this.lang, '请先启动内核后再开启请求追踪', 'Start kernel first');
      return;
    }
    try {
      await core.invokeAction(enable ? 'startTrackRequests' : 'stopTrackRequests');
      this.trackingRequests = enable;
      if (enable) {
        await this.refreshTrackedRequests();
      }
      this.notice = enable
        ? localize(this.lang, '已开启内核请求流追踪', 'Kernel request tracking enabled')
        : localize(this.lang, '已暂停内核请求流追踪', 'Kernel request tracking paused');
    } catch (err) {
      this.notice = `${localize(this.lang, '切换追踪失败', 'Toggle failed')}: ${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async clearTrackedRequests(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      return;
    }
    try {
      await core.invokeAction('clearRequests');
      this.trackedRows = [];
      this.notice = localize(this.lang, '已清空内核请求记录', 'Cleared tracked requests');
    } catch (_) {}
  }

  private loadFavoriteRows(): void {
    const dir = this.filesDir;
    if (dir.length === 0) {
      this.favoriteRows = [];
      return;
    }
    const loaded = loadFavorites(dir);
    if (!loaded.ok) {
      this.favoriteRows = [];
      return;
    }
    const out: ConnectionRow[] = [];
    for (let i = 0; i < loaded.state.entries.length; i++) {
      out.push(loaded.state.entries[i].row);
    }
    this.favoriteRows = out;
  }

  private unpinFavorite(row: ConnectionRow): void {
    if (this.filesDir.length === 0 || row.id.length === 0) {
      return;
    }
    const loaded = loadFavorites(this.filesDir);
    if (!loaded.ok) {
      return;
    }
    const next = toggleFavorite(loaded.state, row, Date.now(), CONNECTION_FAVORITES_LIMIT);
    if (saveFavorites(this.filesDir, next).ok) {
      this.loadFavoriteRows();
      this.notice = localize(this.lang, `已取消收藏 ${row.host}`, `Unpinned ${row.host}`);
    }
  }

  private activeSourceRows(): ConnectionRow[] {
    if (this.viewTab === 'requests') {
      return this.trackedRows;
    }
    if (this.viewTab === 'favorites') {
      return this.favoriteRows;
    }
    return this.rows;
  }

  private switchViewTab(next: string): void {
    this.viewTab = next;
    if (next === 'requests') {
      void this.refreshTrackedRequests();
    } else if (next === 'favorites') {
      this.loadFavoriteRows();
    }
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
    const filtered = filterRows(this.activeSourceRows(), this.searchText);
    const matched = this.filter === '全部'
      ? filtered
      : filtered.filter((row: ConnectionRow) => this.matchesFilter(row));
    return sortConnectionRows(matched, SORT_MODES[this.sortIdx] ?? 'time');
  }

  private sortLabel(idx: number): string {
    if (idx === 1) return localize(this.lang, '按流量', 'Traffic');
    if (idx === 2) return localize(this.lang, '按下载', 'Download');
    if (idx === 3) return localize(this.lang, '按域名', 'Host');
    return localize(this.lang, '按时间', 'Recent');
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

  private async closeAllRows(): Promise<void> {
    const api: MihomoApi | null = this.api;
    if (api === null) {
      return;
    }
    const res = await api.closeAllConnections();
    if (res.ok) {
      this.rows = [];
      this.notice = localize(this.lang, '已断开全部活跃连接', 'Closed all active connections');
    } else {
      this.notice = `${localize(this.lang, '全部断开失败', 'Close all failed')}: ${res.error}`;
    }
  }

  private filterLabel(label: string): string {
    if (this.lang !== 'en-US') {
      return label;
    }
    if (label === '全部') return 'All';
    if (label === '直连') return 'Direct';
    if (label === '代理') return 'Proxy';
    return label;
  }

  @Builder
  chip(label: string) {
    Button(this.filterLabel(label), { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.CAPTION)
      .height(32)
      .padding({ left: 12, right: 12 })
      .fontColor(this.filter === label ? Color.White : $r('app.color.native_text'))
      .backgroundColor(this.filter === label ? $r('app.color.native_primary') : $r('app.color.native_surface'))
      .border({ width: 1, color: this.filter === label ? $r('app.color.native_primary') : $r('app.color.native_border') })
      .onClick(() => {
        this.filter = label;
      })
  }

  @Builder
  trafficCard() {
    Column({ space: 10 }) {
      Row() {
        this.statCell(localize(this.lang, '活跃连接', 'Active'), `${this.rows.length}`, $r('app.color.native_text'))
        Column().width(1).height(30).backgroundColor($r('app.color.native_border'))
        this.statCell(localize(this.lang, '累计上传', 'Upload'), formatBytes(this.uploadTotal, false), $r('app.color.native_upload'))
        Column().width(1).height(30).backgroundColor($r('app.color.native_border'))
        this.statCell(localize(this.lang, '累计下载', 'Download'), formatBytes(this.downloadTotal, false), $r('app.color.native_download'))
      }.width('100%').alignItems(VerticalAlign.Center)
      Row({ space: 8 }) {
        Text(this.liveState).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).maxLines(1)
        Text(this.liveDetail).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.vpnState === '运行中') {
          Button(this.paused ? localize(this.lang, '继续', 'Resume') : localize(this.lang, '暂停', 'Pause'), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.CAPTION).height(28)
            .padding({ left: 10, right: 10 })
            .fontColor($r('app.color.native_text'))
            .backgroundColor($r('app.color.native_track'))
            .onClick(() => this.togglePause())
          if (this.rows.length > 0) {
            Button(localize(this.lang, '全部断开', 'Close All'), { type: ButtonType.Capsule })
              .fontSize(NativeUiTheme.CAPTION).height(28)
              .padding({ left: 10, right: 10 })
              .fontColor($r('app.color.native_error'))
              .backgroundColor($r('app.color.native_track'))
              .onClick(() => {
                this.getUIContext().getPromptAction().showDialog({
                  title: localize(this.lang, '确认断开全部连接', 'Close All Connections'),
                  message: localize(this.lang, `将立即断开当前 ${this.rows.length} 条活跃代理与直连会话。`, `Close ${this.rows.length} active connections now?`),
                  buttons: [
                    { text: localize(this.lang, '取消', 'Cancel'), color: '#888888' },
                    { text: localize(this.lang, '全部断开', 'Close All'), color: '#E53935' }
                  ]
                }).then((resp) => {
                  if (resp.index === 1) {
                    void this.closeAllRows();
                  }
                }).catch(() => {});
              })
          }
        }
        Button(localize(this.lang, '清空', 'Clear'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(28)
          .padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => {
            this.rows = [];
            this.uploadTotal = 0;
            this.downloadTotal = 0;
            if (CoreManager.getInstance().isInitialized()) {
              void CoreManager.getInstance().invokeAction('resetTraffic').catch(() => {});
            }
            this.notice = localize(this.lang, '已清空连接列表并重置内核流量计数', 'Cleared list & reset kernel traffic');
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
  swipeActionEnd(row: ConnectionRow) {
    Row({ space: 6 }) {
      if (this.viewTab === 'live') {
        Button(localize(this.lang, '断开', 'Close'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(36)
          .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
          .onClick(() => { void this.closeRow(row.id); })
      } else if (this.viewTab === 'favorites') {
        Button(localize(this.lang, '移除', 'Unpin'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(36)
          .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
          .onClick(() => this.unpinFavorite(row))
      }
    }.padding({ left: 8, right: 4 }).alignItems(VerticalAlign.Center)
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
        if (this.viewTab === 'live') {
          Button(localize(this.lang, '断开', 'Close'), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.CAPTION).height(28)
            .padding({ left: 10, right: 10 })
            .fontColor($r('app.color.native_error'))
            .backgroundColor($r('app.color.native_track'))
            .onClick(() => {
              void this.closeRow(row.id);
            })
        } else if (this.viewTab === 'favorites') {
          Button(localize(this.lang, '移除', 'Unpin'), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.CAPTION).height(28)
            .padding({ left: 10, right: 10 })
            .fontColor($r('app.color.native_error'))
            .backgroundColor($r('app.color.native_track'))
            .onClick(() => this.unpinFavorite(row))
        }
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
        Column({ space: 4 }) {
          Text(localize(this.lang, '请求', 'Requests')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text(localize(this.lang, '实时连接与流量 · mihomo /connections', 'Live connections & traffic · mihomo /connections'))
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Button(localize(this.lang, '刷新', 'Refresh'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_surface'))
          .border({ width: 1, color: $r('app.color.native_border') })
          .onClick(() => { void this.refreshStatus(); })
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Button(`${localize(this.lang, '实时连接', 'Live')} (${this.rows.length})`, { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(34).layoutWeight(1)
          .fontColor(this.viewTab === 'live' ? Color.White : $r('app.color.native_text'))
          .backgroundColor(this.viewTab === 'live' ? this.accent : $r('app.color.native_surface'))
          .onClick(() => this.switchViewTab('live'))
        Button(`${localize(this.lang, '请求记录', 'History')} (${this.trackedRows.length})`, { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(34).layoutWeight(1)
          .fontColor(this.viewTab === 'requests' ? Color.White : $r('app.color.native_text'))
          .backgroundColor(this.viewTab === 'requests' ? this.accent : $r('app.color.native_surface'))
          .onClick(() => this.switchViewTab('requests'))
        Button(`${localize(this.lang, '已收藏', 'Pinned')} (${this.favoriteRows.length})`, { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.CAPTION).height(34).layoutWeight(1)
          .fontColor(this.viewTab === 'favorites' ? Color.White : $r('app.color.native_text'))
          .backgroundColor(this.viewTab === 'favorites' ? this.accent : $r('app.color.native_surface'))
          .onClick(() => this.switchViewTab('favorites'))
      }.width('100%')

      if (this.viewTab === 'requests') {
        Row({ space: 8 }) {
          Text(localize(this.lang, '内核请求追踪', 'Track Requests')).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_text'))
          Toggle({ type: ToggleType.Switch, isOn: this.trackingRequests })
            .selectedColor(this.accent)
            .onChange((isOn: boolean) => {
              if (isOn !== this.trackingRequests) {
                void this.toggleRequestTracking(isOn);
              }
            })
          Blank()
          Button(localize(this.lang, '清空记录', 'Clear'), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.MICRO).height(28)
            .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
            .onClick(() => { void this.clearTrackedRequests(); })
        }
        .width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .borderRadius(12).backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .alignItems(VerticalAlign.Center)
      }

      this.trafficCard()

      Row({ space: 8 }) {
        Search({ value: this.searchText, placeholder: localize(this.lang, '搜索 域名 / IP / 进程 / 规则 / 链', 'Search host / IP / process / rule / chain') })
          .height(NativeUiTheme.SEARCH_HEIGHT)
          .backgroundColor($r('app.color.native_surface'))
          .placeholderColor($r('app.color.native_muted'))
          .textFont({ size: NativeUiTheme.BODY_MEDIUM })
          .layoutWeight(1)
          .onChange((value: string) => {
            this.searchText = value;
          })
        Button(localize(this.lang, '导出', 'Export'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
          .padding({ left: 16, right: 16 })
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => this.doExport())
      }.width('100%')

      Row({ space: 6 }) {
        Scroll() {
          Row({ space: 6 }) {
            this.chip('全部')
            this.chip('TCP')
            this.chip('UDP')
            this.chip('直连')
            this.chip('代理')
          }
        }.scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).layoutWeight(1)
        Select([
          { value: localize(this.lang, '按时间', 'Recent') },
          { value: localize(this.lang, '按流量', 'Traffic') },
          { value: localize(this.lang, '按下载', 'Download') },
          { value: localize(this.lang, '按域名', 'Host') }
        ])
          .selected(this.sortIdx)
          .value(this.sortLabel(this.sortIdx))
          .font({ size: NativeUiTheme.CAPTION })
          .onSelect((idx: number) => { this.sortIdx = idx; })
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.notice.length > 0) {
        Text(this.notice).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).width('100%').maxLines(2)
      }

      if (this.visibleRows().length === 0) {
        Column({ space: 8 }) {
          Text(this.rows.length === 0
            ? localize(this.lang, '暂无连接', 'No connections')
            : localize(this.lang, '无匹配连接', 'No matching connections'))
            .fontSize(NativeUiTheme.BODY).fontColor($r('app.color.native_text'))
          Text(this.rows.length === 0
            ? localize(this.lang, '在首页启动 VPN 并产生流量后，连接会实时出现在这里', 'Start VPN on Dashboard to see live connections here')
            : localize(this.lang, '换个关键词或筛选条件试试', 'Try another keyword or filter'))
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        }
        .width('100%')
        .padding(NativeUiTheme.EMPTY_PADDING)
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
      } else {
        Refresh({ refreshing: $$this.refreshing }) {
          List({ space: NativeUiTheme.LIST_SPACE }) {
            ForEach(this.visibleRows(), (row: ConnectionRow) => {
              ListItem() {
                this.rowCard(row)
              }
              .swipeAction({ end: this.swipeActionEnd(row) })
            }, (row: ConnectionRow) => `${this.viewTab}-${row.id}`)
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
        }
        .layoutWeight(1)
        .width('100%')
        .onRefreshing(() => {
          void this.refreshStatus().finally(() => {
            this.refreshing = false;
          });
        })
      }
    }
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.native_background'))
  }
}
