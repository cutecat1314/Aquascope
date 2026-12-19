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
  @State totals: string = '';
  @State liveState: string = '未连接';
  @State liveDetail: string = '等待实时连接';
  @State paused: boolean = false;
  @State searchText: string = '';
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
      this.totals = '';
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
      this.totals = `累计 ↓${formatBytes(result.frame.downloadTotal, false)} ↑${formatBytes(result.frame.uploadTotal, false)}`;
      this.liveDetail = `${this.rows.length} 条连接`;
    } else {
      this.liveDetail = `帧被忽略：${result.error}`;
    }
  }

  applyState(state: string, detail: string): void {
    this.liveState = state;
    this.liveDetail = detail;
    this.paused = state === 'paused';
  }

  private togglePause(): void {
    if (this.socket === null) {
      return;
    }
    if (this.socket.isRunning()) {
      this.socket.stop();
    } else {
      this.socket.start();
    }
  }

  private visibleRows(): ConnectionRow[] {
    return filterRows(this.rows, this.searchText);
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

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        if (this.secondary) {
          Button('‹').fontSize(22).width(40).height(40).backgroundColor(Color.Transparent)
            .fontColor($r('app.color.native_text'))
            .onClick(() => NativeUiStore.leaveAdvanced())
        }
        Text('请求').fontSize(24).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text'))
        Text(this.vpnState).fontSize(12).fontColor($r('app.color.native_muted'))
        Blank()
        if (this.busy) { LoadingProgress().width(18).height(18) }
      }.width('100%')

      Text(this.versionText.length > 0 ? `mihomo ${this.versionText}` : 'mihomo 内核未应答')
        .fontSize(12).fontColor($r('app.color.native_muted')).width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        Button('启动 VPN').fontSize(13).height(34).margin({ right: 8, bottom: 6 })
          .enabled(!this.busy).onClick(() => { void this.startVpn(); })
        Button('停止 VPN').fontSize(13).height(34).margin({ right: 8, bottom: 6 })
          .enabled(!this.busy).onClick(() => { void this.stopVpn(); })
        Button('刷新').fontSize(13).height(34).margin({ right: 8, bottom: 6 })
          .onClick(() => { void this.refreshStatus(); })
        Button('打开控制台').fontSize(13).height(34).margin({ right: 8, bottom: 6 })
          .onClick(() => this.openConsole())
      }.width('100%')

      if (this.statusDetail.length > 0) {
        Text(this.statusDetail).fontSize(12).fontColor($r('app.color.native_muted'))
          .width('100%').maxLines(2)
      }
      if (this.notice.length > 0) {
        Text(this.notice).fontSize(11).fontColor($r('app.color.native_muted')).maxLines(2)
      }

      Text('实时连接').fontSize(16).fontWeight(FontWeight.Medium).width('100%')
      Row({ space: 8 }) {
        Text(this.liveState).fontSize(12).fontColor($r('app.color.native_muted'))
        Text(this.totals.length === 0 ? '累计流量统计等待快照' : this.totals)
          .fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Button(this.paused ? '继续' : '暂停').fontSize(12).height(28).onClick(() => this.togglePause())
        Button('清空').fontSize(12).height(28).onClick(() => {
          this.rows = [];
          this.totals = '';
        })
      }.width('100%')
      Text(this.liveDetail).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索 域名/IP/进程/规则/类型/链', text: this.searchText })
          .onChange((value: string) => {
            this.searchText = value;
          })
          .layoutWeight(1)
          .height(34)
        Button('导出 CSV').fontSize(12).height(34).onClick(() => this.doExport())
      }.width('100%')

      if (this.visibleRows().length === 0) {
        Text(this.rows.length === 0 ? '暂无连接（启动 VPN 并产生流量后出现）' : '无匹配连接')
          .fontSize(14).fontColor($r('app.color.native_muted')).padding(20)
      } else {
        List({ space: 6 }) {
          ForEach(this.visibleRows(), (row: ConnectionRow) => {
            ListItem() {
              Column({ space: 4 }) {
                Row({ space: 8 }) {
                  Text(row.type)
                    .fontSize(11)
                    .fontColor(Color.White)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .borderRadius(4)
                    .backgroundColor(this.accent)
                  Text(row.host).fontSize(14).fontWeight(FontWeight.Medium).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  Text(row.duration).fontSize(11).fontColor($r('app.color.native_muted'))
                }.width('100%')
                Text(`规则 ${row.rule} · 链 ${row.chains}`).fontSize(11)
                  .fontColor($r('app.color.native_muted')).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                Row({ space: 8 }) {
                  Text(`${row.network} · ${row.sourceIp} → ${row.destinationIp}`).fontSize(11)
                    .fontColor($r('app.color.native_muted')).layoutWeight(1).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`↑${formatBytes(row.upload, true)} ↓${formatBytes(row.download, true)}`)
                    .fontSize(11).fontColor($r('app.color.native_muted'))
                  Button('断开').fontSize(11).height(28).onClick(() => {
                    void this.closeRow(row.id);
                  })
                }.width('100%')
                Text(`进程 ${row.process}`).fontSize(11).fontColor($r('app.color.native_muted'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              }
              .padding(8)
              .width('100%')
              .borderRadius(6)
              .backgroundColor($r('app.color.native_surface'))
              .onClick(() => this.openDetail(row))
            }
          }, (row: ConnectionRow) => row.id)
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .padding(12)
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.native_background'))
  }
}
