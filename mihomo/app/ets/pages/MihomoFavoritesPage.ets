/**
 * 「收藏夹」页：保存用户从实时连接/历史记录里星标的 mihomo 连接快照。
 *
 * A2 裁决把 favorites 从旧抓包归档迁到 mihomo 数据面：收藏项就是
 * ConnectionLibrary 里保存的 `ConnectionRow`，点开仍进入 MihomoSessionDetail。
 * 收藏只保存内核已经上报且已脱敏的字段，不会为缺失的连接伪造报文。
 */
import { ConnectionRow, formatBytes } from '../data/ConnectionsModel';
import {
  favoriteRows,
  FavoriteEntry,
  FavoritesState,
  filterFavorites,
  loadFavorites,
  removeFavorite,
  saveFavorites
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

function clock(iso: string): string {
  const ms: number = Date.parse(iso);
  if (!Number.isFinite(ms) || ms <= 0) {
    return '—';
  }
  const date = new Date(ms);
  return `${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ` +
    `${pad2(date.getHours())}:${pad2(date.getMinutes())}`;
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
export struct MihomoFavoritesPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State entries: FavoriteEntry[] = [];
  @State query: string = '';
  @State error: string = '';
  @State notice: string = '';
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
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private reload(): void {
    const loaded = loadFavorites(this.filesDir);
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

  private visibleEntries(): FavoriteEntry[] {
    return filterFavorites(this.entries, this.query);
  }

  private remove(entry: FavoriteEntry): void {
    this.getUIContext().showAlertDialog({
      title: '删除收藏',
      message: `从收藏夹移除 ${entry.row.host}？`,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除',
        action: (): void => {
          const next: FavoritesState = removeFavorite({ version: 1, entries: this.entries }, entry.id);
          const written = saveFavorites(this.filesDir, next);
          if (!written.ok) {
            this.error = written.error;
            return;
          }
          this.entries = next.entries;
          this.notice = '已从收藏夹移除';
        }
      }
    });
  }

  private exportCsv(): void {
    const rows: ConnectionRow[] = favoriteRows(this.visibleEntries());
    if (rows.length === 0) {
      return;
    }
    const result = writeConnectionsCsv(rows, this.filesDir, exportFileName(new Date()));
    this.notice = result.ok ? `已导出 ${rows.length} 条收藏` : `导出失败：${result.error}`;
  }

  private openDetail(row: ConnectionRow): void {
    const params: SessionDetailParams = detailParams(row);
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoSessionDetail', params: params })
      .catch(() => {});
  }

  private openRequests(): void {
    NativeUiStore.leaveAdvanced();
    NativeUiStore.switchTab('requests');
  }

  @Builder
  swipeRemove(entry: FavoriteEntry) {
    Button('删除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
      .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
      .margin({ left: 8 })
      .onClick(() => this.remove(entry))
  }

  @Builder
  entryRow(entry: FavoriteEntry) {
    Column({ space: 5 }) {
      Row({ space: 8 }) {
        Text(entry.row.host).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Button('删除', { type: ButtonType.Capsule }).fontSize(11).height(28)
          .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_error'))
          .accessibilityText('删除收藏')
          .onClick(() => this.remove(entry))
      }.width('100%').alignItems(VerticalAlign.Center)
      Text(`${entry.row.network} / ${entry.row.type} · 规则 ${entry.row.rule}`).fontSize(11)
        .fontColor($r('app.color.native_muted')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      Row({ space: 8 }) {
        Text(`↑${formatBytes(entry.row.upload, true)} ↓${formatBytes(entry.row.download, true)}`)
          .fontSize(11).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Text(`收藏于 ${clock(entry.savedAt)}`).fontSize(11).fontColor($r('app.color.native_muted'))
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(`${entry.row.host} ${entry.row.type}`)
      .onClick(() => this.openDetail(entry.row))
  }

  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({
        title: '收藏夹',
        action: '导出 CSV',
        disabled: this.entries.length === 0,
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
      Search({ placeholder: '搜索 域名/IP/规则/进程/类型', value: this.query })
        .height(NativeUiTheme.SEARCH_HEIGHT)
        .backgroundColor($r('app.color.native_surface'))
        .placeholderColor($r('app.color.native_muted'))
        .textFont({ size: NativeUiTheme.BODY_MEDIUM })
        .margin({ left: 16, right: 16, top: 4 })
        .onChange((value: string) => { this.query = value; })
      if (this.visibleEntries().length === 0) {
        NativeEmptyState({
          title: this.entries.length === 0 ? '收藏夹为空' : '没有匹配的收藏',
          hint: this.entries.length === 0
            ? '在实时连接或历史记录里点开一条连接，点右上角星标即可收藏。收藏保存的是当时的 mihomo 连接快照。'
            : '清空搜索词或换一个域名/进程关键词。',
          actionLabel: this.entries.length === 0 ? '查看实时连接' : '刷新',
          symbol: $r('sys.symbol.star'),
          onAction: () => {
            if (this.entries.length === 0) {
              this.openRequests();
            } else {
              this.reload();
            }
          }
        })
      } else {
        Refresh({ refreshing: $$this.refreshing }) {
          List({ space: NativeUiTheme.LIST_SPACE }) {
            ForEach(this.visibleEntries(), (entry: FavoriteEntry) => {
              ListItem() { this.entryRow(entry) }
                .swipeAction({ end: this.swipeRemove(entry) })
            }, (entry: FavoriteEntry) => `${entry.id}:${entry.savedAt}`)
          }.width('100%').height('100%').padding({ left: 16, right: 16, bottom: 16 })
            .scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)
        }
        .layoutWeight(1).width('100%')
        .onRefreshing(() => {
          this.reload();
          this.refreshing = false;
        })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
