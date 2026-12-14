import { NativeTrafficItem, NativeUiStore } from './NativeUiStore';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeRequestActionsCard } from './NativeRequestActions';
import { NativeUiErrors } from './NativeUiErrors';
import { NativeSegmentButton } from './NativeSegmentButton';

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

  private accessibleSummary(): string {
    const status: string = this.request.status < 0 ? (this.request.reason || String(this.request.status)) :
      this.request.status === 0 ? '—' : String(this.request.status);
    return `${this.request.method} ${this.request.host}${this.request.path} ${status} ${this.request.metadataText()}`;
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
        if (this.selectMode) {
          Stack() {
            if (this.request.selected) { Stack().width(10).height(10).borderRadius(5).backgroundColor(this.accent) }
          }.width(20).height(20).borderRadius(10)
            .border({ width: 1.5, color: this.request.selected ? this.accent : $r('app.color.native_muted') })
        }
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
      Text(this.request.metadataText()).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2).width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(this.accessibleSummary())
      .accessibilityDescription($r('app.string.native_request_open_hint'))
      .accessibilityLevel('yes')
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
  @State domainRows: NativeDomain[] = [];
  @State emptyCompact: boolean = false;
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private source: NativeTrafficSource = new NativeTrafficSource();

  aboutToAppear(): void {
    this.syncRows();
    if (this.actionsMode()) NativeUiStore.selectSeedIfEmpty();
  }

  /** Push the filtered rows into the lazy source instead of re-running the filter per frame. */
  private syncRows(): void {
    const rows: NativeTrafficItem[] = this.requests();
    this.rowCount = rows.length;
    this.domainRows = this.domains(rows);
    this.source.replace(rows);
  }

  /** The request actions panel picks a request instead of opening details. */
  private actionsMode(): boolean { return this.secondary && this.feature === 'requestActions'; }

  private requests(): NativeTrafficItem[] {
    const keyword: string = this.query.trim().toLowerCase();
    const terms: string[] = keyword.split(/\s+/).filter((term: string): boolean => term.length > 0);
    return this.items.filter((item: NativeTrafficItem) =>
      (this.domain.length === 0 || item.host === this.domain) &&
      (keyword.length === 0 || this.matchesSearch(item, keyword, terms)));
  }

  /** Domain mode matches host only; keyword mode matches the flattened request text. */
  private matchesSearch(item: NativeTrafficItem, keyword: string, terms: string[]): boolean {
    if (this.searchMode === 'domain') {
      const host: string = item.host.toLowerCase();
      return this.matchMode === 'exact' ? host === keyword : host.includes(keyword);
    }
    const haystack: string = item.searchIndex();
    if (this.matchMode === 'exact') {
      return haystack.includes(keyword);
    }
    return terms.every((term: string): boolean => haystack.includes(term));
  }

  private domains(rows: NativeTrafficItem[]): NativeDomain[] {
    const domains: Map<string, NativeDomain> = new Map();
    for (const item of rows) {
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

  @Builder
  emptyState(title: ResourceStr, hint: ResourceStr, filterEmpty: boolean) {
    Scroll() {
      Column({ space: 10 }) {
        if (this.emptyCompact) {
          Row({ space: 8 }) {
            Text(title).fontSize(NativeUiTheme.TITLE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.native_text')).textAlign(TextAlign.Center).maxLines(1)
            if (filterEmpty) {
              Text($r('app.string.native_filter_reset')).fontSize(NativeUiTheme.CAPTION)
                .fontColor(this.accent).maxLines(1).padding({ left: 10, right: 10, top: 8, bottom: 8 })
                .onClick(() => { this.query = ''; this.domain = ''; })
            }
          }.justifyContent(FlexAlign.Center).width('100%')
        } else {
          SymbolGlyph(filterEmpty ? $r('sys.symbol.magnifyingglass') : $r('sys.symbol.waveform'))
            .fontSize(34).fontColor([$r('app.color.native_muted')]).margin({ bottom: 4 })
          Text(title).fontSize(NativeUiTheme.TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).textAlign(TextAlign.Center)
          Text(hint).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
            .textAlign(TextAlign.Center).maxLines(4)
          if (filterEmpty) {
            Button($r('app.string.native_filter_reset')).constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN })
              .fontSize(NativeUiTheme.CAPTION).fontColor(this.accent).backgroundColor(this.tint)
              .onClick(() => { this.query = ''; this.domain = ''; })
          }
        }
      }.justifyContent(FlexAlign.Center)
        .padding(NativeUiTheme.EMPTY_PADDING).width('100%')
    }.layoutWeight(1).width('100%').align(Alignment.Center).scrollBar(BarState.Off)
      .onAreaChange((_oldValue: Area, newValue: Area) => {
        let height: number = 0;
        if (typeof newValue.height === 'number') {
          height = newValue.height;
        } else if (typeof newValue.height === 'string') {
          height = parseFloat(newValue.height);
        }
        this.emptyCompact = height > 0 && height < 240;
      })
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
          Row().width(8).height(8).borderRadius(4)
            .backgroundColor(this.running ? $r('app.color.native_success') : $r('app.color.native_muted'))
          Text(this.running ? $r('app.string.native_running') : $r('app.string.native_stopped'))
            .fontSize(NativeUiTheme.MICRO).fontColor(this.running ? $r('app.color.native_success') : $r('app.color.native_muted'))
        }.padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .borderRadius(NativeUiTheme.RADIUS_PILL).backgroundColor($r('app.color.native_track'))
        .accessibilityText(this.running ? $r('app.string.native_running') : $r('app.string.native_stopped'))
        if (this.pausedCount > 0) {
          Button($r('app.string.native_paused_count', this.pausedCount)).fontSize(NativeUiTheme.MICRO)
            .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL)
            .backgroundColor($r('app.color.native_track'))
            .fontColor($r('app.color.native_text'))
            .onClick(() => NativeUiStore.openFeature('paused'))
        }
        Blank()
        if (this.busy) { LoadingProgress().width(18).height(18) }
        Text($r('app.string.native_proxy_endpoint', this.port)).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.End).constraintSize({ maxWidth: 150 })
      }.width('100%').padding({ left: 18, right: 18, bottom: 12 })
      Row({ space: 8 }) {
        Search({
          value: this.query,
          placeholder: this.searchMode === 'domain' ?
            $r('app.string.native_search_domain_hint') : $r('app.string.native_search_keyword_hint')
        })
          .layoutWeight(1).constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).onChange((value: string) => this.query = value)
        Button($r('app.string.native_clear')).fontSize(NativeUiTheme.CAPTION)
          .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).enabled(this.items.length > 0 && !this.busy)
          .borderRadius(NativeUiTheme.RADIUS_PILL).padding({ left: 16, right: 16 })
          .fontColor(this.accent).backgroundColor($r('app.color.native_track'))
          .onClick(() => this.clear())
      }.padding({ left: 16, right: 16, bottom: 10 }).width('100%')
      Row({ space: 8 }) {
        Row() {
          NativeSegmentButton({ label: $r('app.string.native_search_mode_domain'),
            selected: this.searchMode === 'domain', onChoose: () => this.searchMode = 'domain' })
          NativeSegmentButton({ label: $r('app.string.native_search_mode_keyword'),
            selected: this.searchMode === 'keyword', onChoose: () => this.searchMode = 'keyword' })
        }.padding(3).borderRadius(NativeUiTheme.RADIUS_SMALL + 3)
          .backgroundColor($r('app.color.native_track')).layoutWeight(1)
        Row() {
          NativeSegmentButton({ label: $r('app.string.native_search_match_exact'), expanded: false,
            selected: this.matchMode === 'exact', onChoose: () => this.matchMode = 'exact' })
          NativeSegmentButton({ label: $r('app.string.native_search_match_fuzzy'), expanded: false,
            selected: this.matchMode === 'fuzzy', onChoose: () => this.matchMode = 'fuzzy' })
        }.padding(3).borderRadius(NativeUiTheme.RADIUS_SMALL + 3).backgroundColor($r('app.color.native_track'))
      }.padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, bottom: 10 }).width('100%')
      Row() {
        NativeSegmentButton({ label: $r('app.string.native_recent'),
          selected: !this.grouped, onChoose: () => this.grouped = false })
        NativeSegmentButton({ label: $r('app.string.native_domains'), selected: this.grouped,
          onChoose: () => { this.domain = ''; this.grouped = true; } })
      }.padding(3).borderRadius(NativeUiTheme.RADIUS_SMALL + 3).backgroundColor($r('app.color.native_track'))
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
        this.emptyState(
          this.query.trim().length > 0 || this.domain.length > 0 ?
            $r('app.string.native_no_matches') : $r('app.string.native_waiting'),
          this.query.trim().length > 0 || this.domain.length > 0 ?
            $r('app.string.native_search_empty_hint') :
            this.running ? $r('app.string.native_capture_running_hint') : $r('app.string.native_capture_ready_hint'),
          this.query.trim().length > 0 || this.domain.length > 0)
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          if (this.grouped) {
            ForEach(this.domainRows, (group: NativeDomain) => {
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
                  onSelect: (id: string): void => NativeUiStore.toggleSelection(id) })
              }
            }, (item: NativeTrafficItem) => item.id)
          }
        }.layoutWeight(1).width('100%').cachedCount(NativeUiTheme.LIST_CACHE)
          .padding({ left: 16, right: 16 }).scrollBar(BarState.Off)
      }
      Row() {
        Text($r('app.string.native_count', this.items.length, this.total)).fontSize(12)
          .fontColor($r('app.color.native_muted')).layoutWeight(1)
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
