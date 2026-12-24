/**
 * 「历史记录」页：读取 VPN 扩展每 15 秒落盘的 `/connections` 快照。
 *
 * A2 裁决把 history 从旧抓包归档迁到 mihomo 数据面。这里只展示
 * ConnectionLibrary 持久化的行（已由 ConnectionsModel 脱敏），不读取旧 HAR、
 * 不访问旧 NativeCore；点一行打开 MihomoSessionDetail，右侧星标把该行加入
 * 收藏（与收藏夹页共用同一文档）。
 */
import { ConnectionRow, formatBytes } from '../data/ConnectionsModel';
import {
  CONNECTION_FAVORITES_LIMIT,
  emptyHistory,
  filterHistory,
  hasFavorite,
  HistoryEntry,
  HistoryState,
  historyRows,
  loadFavorites,
  loadHistory,
  saveFavorites,
  saveHistory,
  toggleFavorite
} from '../data/ConnectionLibrary';
import { exportFileName, writeConnectionsCsv } from '../data/ConnectionsExport';
import { NativeEmptyState } from '../../nativeui/NativeEmptyState';
import { NativeSecondaryHeader } from '../../nativeui/NativeSecondaryHeader';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeCardModifier, NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { SessionDetailParams } from './MihomoSessionDetail';

function pad2(value: number): string {
  return value < 10 ? '0' + value.toString() : value.toString();
}

/** Local clock for a persisted ISO timestamp; an absent/invalid value is an em dash. */
function clock(iso: string): string {
  const ms: number = Date.parse(iso);
  if (!Number.isFinite(ms) || ms <= 0) {
    return '—';
  }
  const date = new Date(ms);
  return `${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ` +
    `${pad2(date.getHours())}:${pad2(date.getMinutes())}:${pad2(date.getSeconds())}`;
}

function detailParams(row: ConnectionRow): SessionDetailParams {
  return {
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
}

@Component
export struct MihomoHistoryPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State entries: HistoryEntry[] = [];
  @State favorites: string[] = [];
  @State query: string = '';
  @State error: string = '';
  @State notice: string = '';
  @State busy: boolean = false;
  @State refreshing: boolean = false;
  private active: boolean = false;
  private filesDir: string = '';
  private card: NativeCardModifier = new NativeCardModifier();

  aboutToAppear(): void {
    this.active = true;
    try {
      const host = this.getUIContext().getHostContext();
      this.filesDir = host === undefined ? '' : host.filesDir;
    } catch (_) {
      this.filesDir = '';
    }
    if (this.filesDir.length === 0) {
      this.filesDir = AppStorage.get<string>('filesDir') ?? '';
    }
    this.reload();
    this.reloadFavorites();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private reload(): void {
    const loaded = loadHistory(this.filesDir);
    if (!this.active) {
      return;
    }
    if (!loaded.ok) {
      this.error = loaded.error;
      this.entries = [];
      return;
    }
    this.error = '';
    this.entries = loaded.state.entries;
  }

  private reloadFavorites(): void {
    const loaded = loadFavorites(this.filesDir);
    if (!this.active || !loaded.ok) {
      return;
    }
    this.favorites = loaded.state.entries.map((entry) => entry.row.id);
  }

  private isFavorite(id: string): boolean {
    return this.favorites.includes(id);
  }

  private visibleEntries(): HistoryEntry[] {
    return filterHistory(this.entries, this.query);
  }

  private toggleSaved(row: ConnectionRow): void {
    const loaded = loadFavorites(this.filesDir);
    if (!loaded.ok) {
      this.error = loaded.error;
      return;
    }
    const next = toggleFavorite(loaded.state, row, Date.now(), CONNECTION_FAVORITES_LIMIT);
    const written = saveFavorites(this.filesDir, next);
    if (!written.ok) {
      this.error = written.error;
      return;
    }
    this.favorites = next.entries.map((entry) => entry.row.id);
    this.notice = hasFavorite(next, row.id) ? '已加入收藏夹' : '已取消收藏';
  }

  private clearAll(): void {
    this.getUIContext().showAlertDialog({
      title: '清空历史',
      message: '只会删除本机保存的连接快照，不影响 mihomo 的内核状态。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '清空',
        action: (): void => {
          const empty: HistoryState = emptyHistory();
          const written = saveHistory(this.filesDir, empty);
          if (!written.ok) {
            this.error = written.error;
            return;
          }
          this.entries = [];
          this.notice = '历史已清空';
        }
      }
    });
  }

  private exportCsv(): void {
    const rows: ConnectionRow[] = historyRows(this.visibleEntries());
    if (rows.length === 0) {
      return;
    }
    const result = writeConnectionsCsv(rows, this.filesDir, exportFileName(new Date()));
    this.notice = result.ok ? `已导出 ${rows.length} 条连接快照` : `导出失败：${result.error}`;
  }

  private openDetail(row: ConnectionRow): void {
    const params: SessionDetailParams = detailParams(row);
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoSessionDetail', params: params })
      .catch(() => {});
  }

  @Builder
  swipePin(entry: HistoryEntry) {
    Button(this.isFavorite(entry.row.id) ? '取消收藏' : '收藏', { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.CAPTION).height(34)
      .fontColor(Color.White).backgroundColor(this.accent)
      .margin({ left: 8 })
      .onClick(() => this.toggleSaved(entry.row))
  }

  @Builder
  entryRow(entry: HistoryEntry) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(entry.row.host).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(entry.endedAt.length === 0 ? '进行中' : '已结束').fontSize(11)
          .fontColor(entry.endedAt.length === 0 ? $r('app.color.native_success') : $r('app.color.native_muted'))
      }.width('100%')
      Text(`${entry.row.network} / ${entry.row.type} · 规则 ${entry.row.rule}`).fontSize(11)
        .fontColor($r('app.color.native_muted')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      Row({ space: 8 }) {
        Text(`↑${formatBytes(entry.row.upload, true)} ↓${formatBytes(entry.row.download, true)}`)
          .fontSize(11).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Text(entry.endedAt.length === 0 ? `最后 ${clock(entry.lastSeenAt)}` : `结束 ${clock(entry.endedAt)}`)
          .fontSize(11).fontColor($r('app.color.native_muted'))
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.star')).fontSize(16)
            .fontColor([this.isFavorite(entry.row.id) ? this.accent : $r('app.color.native_muted')])
        }.width(32).height(32).backgroundColor(Color.Transparent)
          .accessibilityText(this.isFavorite(entry.row.id) ? '取消收藏' : '收藏')
          .onClick(() => this.toggleSaved(entry.row))
      }.width('100%').alignItems(VerticalAlign.Center)
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(`${entry.row.host} ${entry.row.type} ${entry.endedAt.length === 0 ? '进行中' : '已结束'}`)
      .onClick(() => this.openDetail(entry.row))
  }

  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({
        title: '历史记录',
        action: '导出 CSV',
        disabled: this.busy || this.entries.length === 0,
        onBack: () => NativeUiStore.leaveAdvanced(),
        onAction: () => this.exportCsv()
      })
      if (this.error.length > 0) {
        Text(this.error).fontSize(12).fontColor($r('app.color.native_error'))
          .padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.notice.length > 0) {
        Text(this.notice).fontSize(11).fontColor($r('app.color.native_muted'))
          .padding({ left: 16, right: 16 }).width('100%')
      }
      Row({ space: 8 }) {
        Text(`${this.entries.length} 条快照`).fontSize(12)
          .fontColor($r('app.color.native_muted')).layoutWeight(1)
        Button('清空', { type: ButtonType.Capsule }).fontSize(12).height(30).enabled(this.entries.length > 0)
          .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
          .onClick(() => this.clearAll())
      }.padding({ left: 16, right: 16 }).width('100%').alignItems(VerticalAlign.Center)
      Search({ placeholder: '搜索 域名/IP/规则/进程/类型', value: this.query })
        .height(NativeUiTheme.SEARCH_HEIGHT)
        .backgroundColor($r('app.color.native_surface'))
        .placeholderColor($r('app.color.native_muted'))
        .textFont({ size: NativeUiTheme.BODY_MEDIUM })
        .margin({ left: 16, right: 16 })
        .onChange((value: string) => { this.query = value; })
      if (this.visibleEntries().length === 0) {
        NativeEmptyState({
          title: this.entries.length === 0 ? '还没有连接历史' : '没有匹配的连接',
          hint: this.entries.length === 0
            ? '启动 VPN 后，扩展每 15 秒记录一次 mihomo /connections 快照；列表保留最近 500 条，已结束的连接会标记结束时间。'
            : '清空搜索词或换一个域名/进程关键词。',
          actionLabel: '刷新',
          symbol: $r('sys.symbol.clock'),
          onAction: () => this.reload()
        })
      } else {
        Refresh({ refreshing: $$this.refreshing }) {
          List({ space: NativeUiTheme.LIST_SPACE }) {
            ForEach(this.visibleEntries(), (entry: HistoryEntry) => {
              ListItem() { this.entryRow(entry) }
                .swipeAction({ end: this.swipePin(entry) })
            }, (entry: HistoryEntry) => `${entry.id}:${entry.lastSeenAt}:${entry.endedAt}:${this.isFavorite(entry.row.id)}`)
          }.width('100%').height('100%').padding({ left: 16, right: 16, bottom: 16 })
            .scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)
        }
        .layoutWeight(1).width('100%')
        .onRefreshing(() => {
          this.reload();
          this.reloadFavorites();
          this.refreshing = false;
        })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
