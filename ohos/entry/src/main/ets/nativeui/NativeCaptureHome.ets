import { NativeTrafficItem, NativeUiStore } from './NativeUiStore';
import { NativeTrafficFormat } from './NativeTrafficFormat';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeRequestActionsCard } from './NativeRequestActions';
import { NativeUiErrors } from './NativeUiErrors';

class NativeDomain {
  host: string;
  count: number = 0;
  constructor(host: string) { this.host = host; }
}

/**
 * Lazy data source for the traffic list. The store keeps one observed instance
 * per request id, so reloading only rebuilds the rows near the viewport while
 * already visible rows keep their @ObjectLink binding.
 *
 * Repeat's virtualScroll needs state management V2, so this V1 tree keeps
 * LazyForEach plus its manual IDataSource.
 */
class NativeTrafficSource implements IDataSource {
  private rows: NativeTrafficItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.rows.length; }
  getData(index: number): NativeTrafficItem { return this.rows[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const at: number = this.listeners.indexOf(listener);
    if (at >= 0) this.listeners.splice(at, 1);
  }

  replace(rows: NativeTrafficItem[]): void {
    this.rows = rows;
    for (const listener of this.listeners) listener.onDataReloaded();
  }
}

@Component
struct NativeTrafficRow {
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @ObjectLink request: NativeTrafficItem;
  /** Request scoped panels select the row instead of opening the detail page. */
  @Prop selectMode: boolean = false;
  onSelect: (id: string) => void = (_: string): void => {};
  private card: NativeCardModifier = new NativeCardModifier();

  private statusColor(): ResourceColor {
    if (this.request.status < 0 || this.request.status >= 400) return $r('app.color.native_error');
    if (this.request.status >= 200 && this.request.status < 300) return $r('app.color.native_success');
    return $r('app.color.native_muted');
  }

  private metadata(): string {
    const size: string = this.request.bytes >= 1024 ? `${(this.request.bytes / 1024).toFixed(1)} KB` : `${this.request.bytes} B`;
    return [NativeTrafficFormat.time(this.request.time), this.request.type, size, this.request.duration].filter((part: string) => part.length > 0).join(' · ');
  }

  @Builder
  rowMenu() {
    Menu() {
      MenuItem({ content: $r('app.string.native_copy_url') })
        .onClick(() => NativeUiStore.perform('copyUrl', this.request.id))
      MenuItem({ content: $r('app.string.native_details') })
        .onClick(() => NativeUiStore.openDetails(this.request.id))
    }
  }

  build() {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Text(this.request.method).fontSize(12).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
          .fontColor(this.accent).padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(this.tint).borderRadius(7).constraintSize({ minWidth: 42 })
        Text(this.request.host).fontSize(15).fontWeight(FontWeight.Medium).layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor(this.request.color || $r('app.color.native_text'))
        Text(this.request.status < 0 ? $r('app.string.native_request_failed') : this.request.status === 0 ? '—' : `${this.request.status}`).fontSize(13).fontWeight(FontWeight.Bold)
          .fontColor(this.statusColor())
      }.width('100%')
      if (this.request.path.length > 0) {
        Text(this.request.path).fontSize(13).fontColor($r('app.color.native_muted')).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      }
      if (this.request.status < 0 && this.request.reason.length > 0) {
        Text(this.request.reason).fontSize(12).fontColor($r('app.color.native_error')).maxLines(2).width('100%')
      }
      Text(this.metadata()).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2).width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(`${this.request.method} ${this.request.host}${this.request.path}`)
      .onClick(() => { if (this.selectMode) this.onSelect(this.request.id); else NativeUiStore.openDetails(this.request.id); })
      .bindContextMenu(this.rowMenu, ResponseType.LongPress)
  }
}

@Component
export struct NativeCaptureHome {
  /** Set when the traffic list is opened as a secondary screen over the tabs. */
  @Prop secondary: boolean = false;
  @StorageLink('nativeUiAction') actionColor: string = '#FF4A6CF7';
  @StorageLink('nativeUiOnAction') onAction: string = '#FFFFFFFF';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiPausedCount') pausedCount: number = 0;
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiItems') @Watch('syncRows') items: NativeTrafficItem[] = [];
  @StorageLink('nativeUiRunning') running: boolean = false;
  @StorageLink('nativeUiBusy') busy: boolean = false;
  @StorageLink('nativeUiConfirmClear') confirmClear: boolean = true;
  @StorageLink('nativeUiPort') port: number = 9099;
  @StorageLink('nativeUiTotal') total: number = 0;
  @StorageLink('nativeUiError') error: string = '';
  @StorageLink('nativeUiSeedId') seedId: string = '';
  @StorageLink('nativeUiFeature') feature: string = '';
  @State @Watch('syncRows') query: string = '';
  @State @Watch('syncRows') searchMode: string = 'keyword';
  @State @Watch('syncRows') matchMode: string = 'fuzzy';
  @State grouped: boolean = false;
  @State @Watch('syncRows') domain: string = '';
  @State rowCount: number = 0;
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private source: NativeTrafficSource = new NativeTrafficSource();

  aboutToAppear(): void { this.syncRows(); }

  /** Push the filtered rows into the lazy source instead of re-running the filter per frame. */
  private syncRows(): void {
    const rows: NativeTrafficItem[] = this.requests();
    this.rowCount = rows.length;
    this.source.replace(rows);
  }

  /** The request actions panel picks a request instead of opening details. */
  private actionsMode(): boolean { return this.secondary && this.feature === 'requestActions'; }

  private requests(): NativeTrafficItem[] {
    const keyword: string = this.query.trim().toLowerCase();
    return this.items.filter((item: NativeTrafficItem) =>
      (this.domain.length === 0 || item.host === this.domain) &&
      (keyword.length === 0 || this.matchesSearch(item, keyword)));
  }

  /** Domain mode matches host only; keyword mode matches the flattened request text. */
  private matchesSearch(item: NativeTrafficItem, keyword: string): boolean {
    if (this.searchMode === 'domain') {
      const host: string = item.host.toLowerCase();
      return this.matchMode === 'exact' ? host === keyword : host.includes(keyword);
    }
    const haystack: string =
      `${item.method} ${item.host} ${item.path} ${item.url} ${item.status} ${item.reason} ${item.type}`.toLowerCase();
    if (this.matchMode === 'exact') {
      return haystack.includes(keyword);
    }
    const terms: string[] = keyword.split(/\s+/).filter((term: string): boolean => term.length > 0);
    return terms.every((term: string): boolean => haystack.includes(term));
  }

  private domains(): NativeDomain[] {
    const domains: Map<string, NativeDomain> = new Map();
    for (const item of this.requests()) {
      let group = domains.get(item.host);
      if (group === undefined) { group = new NativeDomain(item.host); domains.set(item.host, group); }
      group.count++;
    }
    const result: NativeDomain[] = [];
    domains.forEach((value: NativeDomain) => result.push(value));
    return result;
  }

  private clear(): void {
    if (!this.confirmClear) { NativeUiStore.perform('clear'); return; }
    this.getUIContext().showAlertDialog({
      message: $r('app.string.native_clear_confirm'),
      primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
      secondaryButton: { value: $r('app.string.native_clear'), action: (): void => NativeUiStore.perform('clear') }
    });
  }

  build() {
    Column() {
      Row() {
        if (this.secondary) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([$r('app.color.native_text')])
          }.width(NativeUiTheme.TOUCH_MIN).height(NativeUiTheme.TOUCH_MIN)
            .backgroundColor(Color.Transparent).accessibilityText($r('app.string.native_back'))
            .onClick(() => NativeUiStore.leaveAdvanced())
        }
        Text(this.actionsMode() ? $r('app.string.native_feature_requestActions') : $r('app.string.app_name'))
          .fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
      }.width('100%').padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 16, bottom: 12 })
      Row() {
        Row({ space: 6 }) {
          Circle().width(8).height(8)
            .fill(this.running ? $r('app.color.native_success') : $r('app.color.native_muted'))
          Text(this.running ? $r('app.string.native_running') : $r('app.string.native_stopped'))
            .fontSize(12).fontColor(this.running ? $r('app.color.native_success') : $r('app.color.native_muted'))
        }.padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .borderRadius(13).backgroundColor($r('app.color.native_track'))
        if (this.pausedCount > 0) {
          Button($r('app.string.native_paused_count', this.pausedCount)).fontSize(12).constraintSize({ minHeight: 32 }).borderRadius(16)
            .backgroundColor($r('app.color.native_track'))
            .fontColor($r('app.color.native_text'))
            .onClick(() => NativeUiStore.openFeature('paused'))
        }
        Blank()
        if (this.busy) { LoadingProgress().width(18).height(18) }
        Text($r('app.string.native_proxy_endpoint', this.port)).fontSize(12).fontColor($r('app.color.native_muted'))
      }.width('100%').padding({ left: 18, right: 18, bottom: 12 })
      Row({ space: 8 }) {
        Search({
          value: this.query,
          placeholder: this.searchMode === 'domain' ?
            $r('app.string.native_search_domain_hint') : $r('app.string.native_search_keyword_hint')
        })
          .layoutWeight(1).constraintSize({ minHeight: 42 }).onChange((value: string) => this.query = value)
        Button($r('app.string.native_clear')).fontSize(13).constraintSize({ minHeight: 44 }).enabled(this.items.length > 0 && !this.busy)
          .borderRadius(22).padding({ left: 16, right: 16 })
          .fontColor(this.accent).backgroundColor($r('app.color.native_track'))
          .onClick(() => this.clear())
      }.padding({ left: 16, right: 16, bottom: 10 }).width('100%')
      Row({ space: 8 }) {
        Row() {
          Button($r('app.string.native_search_mode_domain')).layoutWeight(1).constraintSize({ minHeight: 32 }).fontSize(13)
            .borderRadius(10)
            .fontColor(this.searchMode === 'domain' ? this.accent : $r('app.color.native_muted'))
            .fontWeight(this.searchMode === 'domain' ? FontWeight.Medium : FontWeight.Normal)
            .backgroundColor(this.searchMode === 'domain' ? $r('app.color.native_surface') : Color.Transparent)
            .onClick(() => this.searchMode = 'domain')
          Button($r('app.string.native_search_mode_keyword')).layoutWeight(1).constraintSize({ minHeight: 32 }).fontSize(13)
            .borderRadius(10)
            .fontColor(this.searchMode === 'keyword' ? this.accent : $r('app.color.native_muted'))
            .fontWeight(this.searchMode === 'keyword' ? FontWeight.Medium : FontWeight.Normal)
            .backgroundColor(this.searchMode === 'keyword' ? $r('app.color.native_surface') : Color.Transparent)
            .onClick(() => this.searchMode = 'keyword')
        }.padding(3).borderRadius(13).backgroundColor($r('app.color.native_track')).layoutWeight(1)
        Row() {
          Button($r('app.string.native_search_match_exact')).constraintSize({ minHeight: 32 }).fontSize(13)
            .padding({ left: 14, right: 14 }).borderRadius(10)
            .fontColor(this.matchMode === 'exact' ? this.accent : $r('app.color.native_muted'))
            .fontWeight(this.matchMode === 'exact' ? FontWeight.Medium : FontWeight.Normal)
            .backgroundColor(this.matchMode === 'exact' ? $r('app.color.native_surface') : Color.Transparent)
            .onClick(() => this.matchMode = 'exact')
          Button($r('app.string.native_search_match_fuzzy')).constraintSize({ minHeight: 32 }).fontSize(13)
            .padding({ left: 14, right: 14 }).borderRadius(10)
            .fontColor(this.matchMode === 'fuzzy' ? this.accent : $r('app.color.native_muted'))
            .fontWeight(this.matchMode === 'fuzzy' ? FontWeight.Medium : FontWeight.Normal)
            .backgroundColor(this.matchMode === 'fuzzy' ? $r('app.color.native_surface') : Color.Transparent)
            .onClick(() => this.matchMode = 'fuzzy')
        }.padding(3).borderRadius(13).backgroundColor($r('app.color.native_track'))
      }.padding({ left: 16, right: 16, bottom: 10 }).width('100%')
      Row() {
        Button($r('app.string.native_recent')).layoutWeight(1).constraintSize({ minHeight: 36 }).fontSize(13)
          .borderRadius(10)
          .fontColor(!this.grouped ? this.accent : $r('app.color.native_muted'))
          .fontWeight(!this.grouped ? FontWeight.Medium : FontWeight.Normal)
          .backgroundColor(!this.grouped ? $r('app.color.native_surface') : Color.Transparent)
          .onClick(() => this.grouped = false)
        Button($r('app.string.native_domains')).layoutWeight(1).constraintSize({ minHeight: 36 }).fontSize(13)
          .borderRadius(10)
          .fontColor(this.grouped ? this.accent : $r('app.color.native_muted'))
          .fontWeight(this.grouped ? FontWeight.Medium : FontWeight.Normal)
          .backgroundColor(this.grouped ? $r('app.color.native_surface') : Color.Transparent)
          .onClick(() => { this.domain = ''; this.grouped = true; })
      }.padding(3).borderRadius(13).backgroundColor($r('app.color.native_track'))
        .margin({ bottom: 10 }).width('calc(100% - 32vp)')
      if (this.domain.length > 0) {
        Button() {
          Row({ space: 6 }) {
            Text(this.domain).fontSize(13).fontColor(this.accent).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis }).constraintSize({ maxWidth: 220 })
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(12).fontColor([this.accent])
          }
        }.constraintSize({ minHeight: 32 }).padding({ left: 14, right: 12 }).borderRadius(16)
          .backgroundColor(this.tint).margin({ left: 16, bottom: 10 })
          .onClick(() => this.domain = '')
      }
      if (this.actionsMode()) { NativeRequestActionsCard() }
      if (this.error.length > 0) {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).maxLines(3).fontColor($r('app.color.native_error'))
          .padding({ left: 16, right: 16, bottom: 8 }).width('100%')
      }
      if (this.rowCount === 0) {
        Column({ space: 10 }) {
          Text(this.query.trim().length > 0 || this.domain.length > 0 ? $r('app.string.native_no_matches') : $r('app.string.native_waiting'))
            .fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
          Text(this.query.trim().length > 0 || this.domain.length > 0 ? $r('app.string.native_search_empty_hint') :
            this.running ? $r('app.string.native_capture_running_hint') : $r('app.string.native_capture_ready_hint'))
            .fontSize(13).fontColor($r('app.color.native_muted')).textAlign(TextAlign.Center)
          if (this.query.trim().length > 0 || this.domain.length > 0) {
            Button($r('app.string.native_filter_reset')).constraintSize({ minHeight: 40 }).fontSize(13)
              .fontColor(this.accent).backgroundColor(this.tint).onClick(() => { this.query = ''; this.domain = ''; })
          }
        }.layoutWeight(1).justifyContent(FlexAlign.Center).padding(32).width('100%')
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          if (this.grouped) {
            ForEach(this.domains(), (group: NativeDomain) => {
              ListItem() {
                Row({ space: 12 }) {
                  Text(group.host).fontSize(15).fontWeight(FontWeight.Medium).layoutWeight(1).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.native_text'))
                  Text(`${group.count}`).fontSize(13).fontColor($r('app.color.native_muted'))
                  SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
                }.attributeModifier(this.rowCard)
                  .accessibilityText(`${group.host} ${group.count}`)
              }.onClick(() => { this.domain = group.host; this.grouped = false; })
            }, (group: NativeDomain) => group.host)
          } else {
            LazyForEach(this.source, (item: NativeTrafficItem) => {
              ListItem() {
                NativeTrafficRow({ request: item, selectMode: this.actionsMode(),
                  onSelect: (id: string): void => NativeUiStore.seedRequest(id) })
              }
            }, (item: NativeTrafficItem) => item.id, {
              // API 26: release the preload area while the list is invisible or memory is low.
              memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION
            })
          }
        }.layoutWeight(1).width('100%').cachedCount(NativeUiTheme.LIST_CACHE)
          .padding({ left: 16, right: 16 }).scrollBar(BarState.Off)
      }
      Row() {
        Text($r('app.string.native_count', this.items.length, this.total)).fontSize(12)
          .fontColor($r('app.color.native_muted')).layoutWeight(1)
        if (!this.actionsMode()) {
          Button($r('app.string.native_full_search')).fontSize(13).constraintSize({ minHeight: 40 }).padding({ left: 12, right: 12 })
            .backgroundColor(Color.Transparent).fontColor(this.accent).onClick(() => NativeUiStore.openFeature('records'))
        }
      }.width('100%').padding({ left: 18, right: 12, top: 2, bottom: 4 })
      Row() {
        Button(this.running ? $r('app.string.native_stop') : $r('app.string.native_start'))
          .fontSize(16).fontWeight(FontWeight.Bold).constraintSize({ minHeight: 52 }).width('100%').enabled(!this.busy)
          .borderRadius(26)
          .backgroundColor(this.actionColor)
          .fontColor(this.onAction)
          .onClick(() => NativeUiStore.perform('setCapture', !this.running))
      }.width('100%').padding({ left: 16, right: 16, bottom: 16 })
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
