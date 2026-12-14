import { NativeHistoryArchive, NativeHistoryBody, NativeHistoryCodec, NativeHistoryHeader, NativeHistoryQuery, NativeHistoryRequest, NativeHistoryState } from './NativeHistoryModels';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeUiStore } from './NativeUiStore';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiErrors } from './NativeUiErrors';

@Component
export struct NativeHistoryPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('back') discard: number = 0;
  @State data: NativeHistoryState = new NativeHistoryState();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  @State side: string = 'request';
  private active: boolean = false;
  private requestOffset: number = 0;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('history_list'); }
  aboutToDisappear(): void { this.active = false; }
  private back(): void {
    if (!this.active || this.busy) return;
    if (this.data.mode === 'record') this.run('history_open',this.data.archive?.token ?? '',this.requestOffset);
    else if (this.data.mode === 'requests') this.run('history_list');
    else NativeUiStore.leaveAdvanced();
  }
  private async run(action: string, token: string = '', offset: number = 0, recordIndex: number = 0): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    try {
      const raw = await NativeUiStore.invoke('editor',JSON.stringify(new NativeHistoryQuery(action,token,offset,recordIndex)));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      const data = NativeHistoryCodec.parse(raw);
      if (action !== 'history_export') this.data = data;
      if (action === 'history_open') this.requestOffset = offset;
      if (action === 'history_record') this.side = 'request';
      if (action === 'history_export') this.notice = $r('app.string.native_history_exported');
      if (action === 'history_import') this.notice = $r('app.string.native_history_imported');
    } catch (error) {
      if (!this.active) return;
      // Keep a classified native cause (expired archive, disk failure) visible;
      // unclassified text keeps the actionable HAR recovery hint.
      const mapped: ResourceStr = NativeUiErrors.message((error as Error).message);
      this.error = typeof mapped === 'string' ? $r('app.string.native_history_failed') : mapped;
    }
    finally { if (this.active) this.busy = false; }
  }
  private remove(entry: NativeHistoryArchive): void {
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_delete'), message: $r('app.string.native_history_delete_confirm',NativeHistoryCodec.time(entry.createdAt)),
      primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
      secondaryButton: { value: $r('app.string.native_confirm'), action: (): void => { this.run('history_delete',entry.token); } } });
  }
  private bodyFor(side: string): NativeHistoryBody {
    return side === 'request' ? this.data.record?.requestBody ?? new NativeHistoryBody() : this.data.record?.responseBody ?? new NativeHistoryBody();
  }
  @Builder
  archive(entry: NativeHistoryArchive) {
    Column({ space: 10 }) {
      Text(NativeHistoryCodec.time(entry.createdAt)).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
      Row({ space: 12 }) {
        Text($r('app.string.native_history_count',entry.count)).fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Text(NativeHistoryCodec.size(entry.bytes)).fontSize(12).fontColor($r('app.color.native_muted'))
      }.width('100%')
      Row({ space: 8 }) {
        Button($r('app.string.native_history_open')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).monopolizeEvents(true)
          .onClick(() => this.run('history_open',entry.token))
        Button($r('app.string.native_history_export')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).monopolizeEvents(true)
          .onClick(() => this.run('history_export',entry.token))
        Blank()
        Button($r('app.string.native_delete')).fontSize(12).fontColor($r('app.color.native_muted')).backgroundColor(Color.Transparent).enabled(!this.busy).monopolizeEvents(true)
          .onClick(() => this.remove(entry))
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(NativeHistoryCodec.time(entry.createdAt))
      .onClick(() => { if (!this.busy) this.run('history_open',entry.token); })
  }
  @Builder
  request(entry: NativeHistoryRequest) {
    Column({ space: 8 }) {
      Text(NativeHistoryCodec.time(entry.time,true)).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
      Row({ space: 10 }) {
        Text(entry.method).fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.accent).layoutWeight(1)
        Text(entry.status > 0 ? String(entry.status) : '—').fontSize(12).fontColor(entry.status >= 400 ? $r('app.color.native_error') : $r('app.color.native_muted'))
      }.width('100%')
      Text(entry.url).fontSize(12).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).fontColor($r('app.color.native_muted'))
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .accessibilityText(`${entry.method} ${entry.status > 0 ? entry.status : '—'} ${entry.url}`)
      .onClick(() => this.run('history_record',this.data.archive?.token ?? '',this.requestOffset,entry.index))
  }
  @Builder
  body(value: NativeHistoryBody) {
    Column({ space: 8 }) {
      Text($r('app.string.native_form_body')).fontSize(12).fontColor($r('app.color.native_muted'))
      if (value.kind !== 'text') { Text(value.kind === 'hex' ? $r('app.string.native_history_binary') : 'Base64').fontSize(12).fontColor($r('app.color.native_muted')) }
      if (value.truncated) { Text($r('app.string.native_history_preview')).fontSize(12).fontColor($r('app.color.native_muted')) }
      Text(value.text || '—').fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
  }
  @Builder
  header(row: NativeHistoryHeader) {
    Column({ space: 5 }) {
      Text(row.name).fontSize(12).fontColor(this.accent)
      Text(row.value).fontSize(13).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice)
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: this.data.mode === 'archives' ? $r('app.string.native_history') : this.data.mode === 'record' ? $r('app.string.native_history_detail') : NativeHistoryCodec.time(this.data.archive?.createdAt ?? 0),
        action: this.data.mode === 'archives' ? $r('app.string.native_import') : $r('app.string.native_history_export'),disabled: this.busy,
        onBack: () => this.back(),onAction: () => { this.run(this.data.mode === 'archives' ? 'history_import' : 'history_export',this.data.archive?.token ?? ''); } })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') { Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).padding(12).width('100%') }
      if (this.notice !== '') { Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding(12).width('100%') }
      if (this.data.skipped > 0) { Text($r('app.string.native_history_skipped',this.data.skipped)).fontSize(12).fontColor($r('app.color.native_muted')).padding(12) }
      if (this.data.mode === 'record') {
        Row() {
          Button($r('app.string.native_request')).layoutWeight(1).fontColor(this.side === 'request' ? this.accent : $r('app.color.native_muted')).backgroundColor(Color.Transparent).onClick(() => this.side = 'request')
          Button($r('app.string.native_response')).layoutWeight(1).fontColor(this.side === 'response' ? this.accent : $r('app.color.native_muted')).backgroundColor(Color.Transparent).onClick(() => this.side = 'response')
        }.width('100%')
      } else {
        Row() {
          Text($r('app.string.native_history_total',this.data.total)).fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
          Button($r('app.string.native_refresh')).fontSize(12).backgroundColor(Color.Transparent).fontColor(this.accent).enabled(!this.busy)
            .onClick(() => this.run(this.data.mode === 'archives' ? 'history_list' : 'history_open',this.data.archive?.token ?? '',this.data.offset))
        }.padding({ left: 16,right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.data.mode === 'archives') {
          ForEach(this.data.archives,(entry: NativeHistoryArchive) => { ListItem() { this.archive(entry) } },(entry: NativeHistoryArchive) => `${entry.token}:${entry.createdAt}:${entry.count}:${entry.bytes}`)
          if (!this.busy && this.data.archives.length === 0) {
            ListItem() {
              NativeEmptyState({ title: $r('app.string.native_history_empty_title'), hint: $r('app.string.native_history_empty'),
                actionLabel: $r('app.string.native_import'), disabled: this.busy, symbol: $r('sys.symbol.clock'),
                onAction: () => this.run('history_import') })
            }
          }
        } else if (this.data.mode === 'requests') {
          ForEach(this.data.requests,(entry: NativeHistoryRequest) => { ListItem() { this.request(entry) } },(entry: NativeHistoryRequest) => `${this.data.archive?.token}:${entry.index}`)
          if (!this.busy && this.data.requests.length === 0) {
            ListItem() {
              NativeEmptyState({ title: $r('app.string.native_history_no_requests'), actionLabel: $r('app.string.native_refresh'),
                disabled: this.busy, symbol: $r('sys.symbol.doc_text'),
                onAction: () => this.run('history_open', this.data.archive?.token ?? '') })
            }
          }
        } else if (this.data.record !== null) {
          ListItem() {
            Column({ space: 8 }) {
              Text(NativeHistoryCodec.time(this.data.record.time,true)).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
              Text(`${this.data.record.method}  ${this.data.record.status || '—'}`).fontSize(13).fontColor(this.accent)
              Text(this.data.record.url).fontSize(13).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice)
              if (this.data.record.headersLimited) { Text($r('app.string.native_history_headers_limited')).fontSize(12).fontColor($r('app.color.native_muted')) }
            }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
          }
          ForEach(this.side === 'request' ? this.data.record.requestHeaders : this.data.record.responseHeaders,(row: NativeHistoryHeader) => { ListItem() { this.header(row) } },(row: NativeHistoryHeader,index: number) => `${this.side}:${index}:${row.name}`)
          ForEach([this.side],(side: string) => { ListItem() { this.body(this.bodyFor(side)) } },(side: string) => `${this.data.record?.index}:${side}`)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16,right: 16,bottom: 16 }).scrollBar(BarState.Off)
      if (this.data.mode !== 'record' && (this.data.offset > 0 || this.data.hasMore)) {
        Row() {
          Button($r('app.string.native_previous')).enabled(!this.busy && this.data.offset > 0).onClick(() => this.run(this.data.mode === 'archives' ? 'history_list' : 'history_open',this.data.archive?.token ?? '',Math.max(0,this.data.offset-50)))
          Text(`${this.data.offset+1} / ${this.data.total}`).fontSize(12).layoutWeight(1).textAlign(TextAlign.Center).fontColor($r('app.color.native_muted'))
          Button($r('app.string.native_next')).enabled(!this.busy && this.data.hasMore).onClick(() => this.run(this.data.mode === 'archives' ? 'history_list' : 'history_open',this.data.archive?.token ?? '',this.data.offset+50))
        }.padding({ left: 16,right: 16,bottom: 12 }).width('100%')
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
