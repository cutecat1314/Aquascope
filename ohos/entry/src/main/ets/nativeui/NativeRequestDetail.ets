import { NativeJsonTree } from './NativeJsonTree';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeUiStore } from './NativeUiStore';
import { NativeDetailCodec, NativeDetailMeta, NativeDetailQuery, NativeBodyPage, NativeFramePage, NativeHeaderValue, NativeFrameValue } from './NativeDetailModels';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

@Component
export struct NativeRequestDetail {
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiDetailId') @Watch('onSelected') requestId: string = '';
  @StorageLink('nativeUiHome') @Watch('onVisible') visible: boolean = true;
  @State side: string = 'response';
  @State tab: string = 'headers';
  @State treeDocument: string = '';
  @State mode: string = 'auto';
  @State frame: number = -1;
  @State meta: NativeDetailMeta = new NativeDetailMeta();
  @State body: NativeBodyPage = new NativeBodyPage();
  @State frames: NativeFramePage = new NativeFramePage();
  @State loading: boolean = false;
  @State exporting: boolean = false;
  @State favoriting: boolean = false;
  @State error: string = '';
  @State notice: ResourceStr = '';
  @State showConnection: boolean = false;
  private timer: number = -1;
  private active: boolean = false;
  private inFlight: boolean = false;
  private pending: boolean = false;
  private epoch: number = 0;
  private headerOffset: number = 0;
  private bodyOffset: number = 0;
  private frameOffset: number = 0;
  private bodyHistory: number[] = [];
  private card: NativeCardModifier = new NativeCardModifier();

  aboutToAppear(): void {
    this.active = true;
    this.load(true);
    this.timer = setInterval(() => { if (this.visible) this.load(false); }, 1000);
  }
  aboutToDisappear(): void {
    this.active = false;
    this.epoch++;
    if (this.timer >= 0) clearInterval(this.timer);
  }
  private onVisible(): void { if (this.visible && this.active) this.load(true); }
  private onSelected(): void { if (this.active) this.choose('response', 'headers'); }

  private query(offset: number): NativeDetailQuery {
    const query = new NativeDetailQuery();
    query.id = this.requestId;
    query.side = this.side;
    query.offset = offset;
    query.mode = this.mode;
    if (this.frame >= 0) query.frame = this.frame;
    return query;
  }

  private async load(force: boolean): Promise<void> {
    if (!this.active) return;
    if (this.inFlight) { if (force) { this.pending = true; this.loading = true; } return; }
    this.inFlight = true;
    if (force) this.loading = true;
    const epoch: number = this.epoch;
    const query = this.query(this.headerOffset);
    const tab: string = this.tab;
    try {
      const meta = NativeDetailCodec.meta(await NativeUiStore.invoke('getDetail', JSON.stringify(query)), query);
      if (!this.active || epoch !== this.epoch) return;
      if (meta.protocol === 'MQTT' && this.side === 'response') { this.choose('request','messages'); return; }
      const changed: boolean = meta.signature !== this.meta.signature;
      // A one-second poll usually repeats the same page; only a real change
      // needs to invalidate the bound metadata.
      if (!NativeDetailCodec.sameMeta(this.meta, meta)) this.meta = meta;
      if (force || changed) {
        if (tab === 'body') {
          const bodyQuery = this.query(this.bodyOffset);
          const body = NativeDetailCodec.body(await NativeUiStore.invoke('getBody', JSON.stringify(bodyQuery)), bodyQuery);
          if (!this.active || epoch !== this.epoch) return;
          this.body = body;
        } else if (tab === 'tree') {
          const raw = await NativeUiStore.invoke('getJsonDocument', JSON.stringify(this.query(0)));
          if (!this.active || epoch !== this.epoch) return;
          if (typeof raw !== 'string' || raw.length > 524288) throw new Error('Invalid JSON document');
          this.treeDocument = raw;
        } else if (tab === 'messages') {
          const frameQuery = this.query(this.frameOffset);
          const frames = NativeDetailCodec.frames(await NativeUiStore.invoke('getFrames', JSON.stringify(frameQuery)), frameQuery);
          if (!this.active || epoch !== this.epoch) return;
          this.frames = frames;
        }
      }
      if (force || changed || tab === 'headers') this.error = '';
    } catch (error) {
      if (this.active && epoch === this.epoch) {
        this.error = (error as Error).message;
        if (this.error.includes('request_expired')) {
          this.meta = new NativeDetailMeta(); this.body = new NativeBodyPage(); this.frames = new NativeFramePage();
        }
      }
    } finally {
      this.inFlight = false;
      if (this.active) {
        this.loading = false;
        if (this.pending) { this.pending = false; this.load(true); }
      }
    }
  }

  private choose(side: string, tab: string, mode: string = 'auto'): void {
    this.epoch++;
    this.treeDocument = '';
    this.side = side; this.tab = tab; this.mode = mode; this.frame = -1;
    this.headerOffset = 0; this.bodyOffset = 0; this.frameOffset = 0; this.bodyHistory = [];
    this.meta = new NativeDetailMeta(); this.body = new NativeBodyPage(); this.frames = new NativeFramePage();
    this.error = ''; this.notice = '';
    this.load(true);
  }
  private async export(method: string): Promise<void> {
    if (this.exporting) return;
    this.exporting = true;
    try {
      const saved = await NativeUiStore.invoke(method, JSON.stringify(this.query(0)));
      if (this.active) this.notice = saved === true ? $r('app.string.native_saved') : $r('app.string.native_cancelled');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.exporting = false; }
  }

  private async favorite(): Promise<void> {
    if (this.favoriting || this.requestId.length === 0) return;
    this.favoriting = true;
    this.error = '';
    try {
      await NativeUiStore.addFavorite(this.requestId);
      if (this.active) this.notice = $r('app.string.native_favorite_added');
    } catch (error) {
      if (this.active) this.error = (error as Error).message;
    } finally {
      if (this.active) this.favoriting = false;
    }
  }

  private headerKey(header: NativeHeaderValue, index: number): string {
    let hash: number = 0;
    for (let i: number = 0; i < header.value.length; i++) hash = ((hash * 31) + header.value.charCodeAt(i)) | 0;
    return `${this.side}:${this.meta.headerOffset + index}:${hash}`;
  }

  @Builder
  tabButton(label: ResourceStr, tab: string) {
    Column({ space: 0 }) {
      Button(label).width('100%').constraintSize({ minHeight: 40 }).fontSize(13).enabled(!this.loading).borderRadius(0)
        .fontColor(this.tab === tab ? this.accent : $r('app.color.native_muted'))
        .fontWeight(this.tab === tab ? FontWeight.Medium : FontWeight.Normal).backgroundColor(Color.Transparent)
        .onClick(() => this.choose(this.side, tab))
      Row().height(2).width('100%').backgroundColor(this.tab === tab ? this.accent : Color.Transparent)
    }.layoutWeight(1)
  }

  @Builder
  headersView() {
    List() {
      ForEach(this.meta.headers, (header: NativeHeaderValue, index: number) => {
        ListItem() {
          Column({ space: 6 }) {
            Text(header.name).fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.accent)
            Text(header.value).fontSize(13).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice)
            if (header.clipped) { Text($r('app.string.native_preview_limited')).fontSize(12).fontColor($r('app.color.native_muted')) }
          }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
        }
      }, (header: NativeHeaderValue, index: number) => this.headerKey(header, index))
    }.layoutWeight(1).width('100%').backgroundColor($r('app.color.native_surface'))
      .divider({ strokeWidth: 0.5, color: $r('app.color.native_divider') })
    Row({ space: 12 }) {
      Button($r('app.string.native_previous')).enabled(this.meta.headerOffset > 0 && !this.loading)
        .onClick(() => { this.epoch++; this.headerOffset = Math.max(0, this.meta.headerOffset - 32); this.load(true); })
      Text(`${Math.min(this.meta.headerOffset + this.meta.headers.length, this.meta.headerTotal)} / ${this.meta.headerTotal}`)
        .fontSize(12).layoutWeight(1).textAlign(TextAlign.Center).fontColor($r('app.color.native_muted'))
      Button($r('app.string.native_next')).enabled(this.meta.headerNext < this.meta.headerTotal && !this.loading)
        .onClick(() => { this.epoch++; this.headerOffset = this.meta.headerNext; this.load(true); })
    }.padding(12).width('100%')
  }

  @Builder
  bodyView() {
    Row({ space: 4 }) {
      ForEach(['auto', 'text', 'hex', 'json'], (mode: string) => {
        Button(mode === 'auto' ? $r('app.string.native_auto') : mode.toUpperCase()).fontSize(12).layoutWeight(1)
          .enabled(!this.loading).fontColor(this.accent)
          .backgroundColor(this.mode === mode ? this.tint : $r('app.color.native_surface'))
          .onClick(() => { this.epoch++; this.mode = mode; this.body = new NativeBodyPage(); this.bodyOffset = 0; this.bodyHistory = []; this.load(true); })
      })
    }.padding({ left: 12, right: 12, bottom: 8 }).width('100%')
    if (this.frame >= 0) {
      Button($r('app.string.native_frame_body', this.frame + 1)).fontSize(12)
        .onClick(() => this.choose(this.side, 'messages'))
    }
    if (this.body.clipped || this.body.rawEncoding || this.body.streaming) {
      Text(this.body.rawEncoding ? $r('app.string.native_encoded_body') : this.body.streaming ?
        $r('app.string.native_streaming_body') : $r('app.string.native_preview_limited'))
        .fontSize(12).fontColor($r('app.color.native_muted')).padding(12).width('100%')
    }
    Scroll() {
      if (this.body.text.length === 0 && !this.loading) {
        Text($r('app.string.native_body_empty')).fontSize(13).fontColor($r('app.color.native_muted'))
          .textAlign(TextAlign.Center).padding({ top: 24, bottom: 24 }).width('100%')
      } else if (this.body.mode === 'hex') {
        Scroll() { Text(this.body.text).fontSize(12).fontFamily(NativeUiTheme.MONO)
          .width('100%').constraintSize({ minWidth: 650 })
          .fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice) }
          .scrollable(ScrollDirection.Horizontal).width('100%')
      } else {
        Text(this.body.text).fontSize(13).width('100%').fontColor($r('app.color.native_text'))
          .copyOption(CopyOptions.LocalDevice)
      }
    }.layoutWeight(1).width('100%').padding(14).backgroundColor($r('app.color.native_surface'))
    Row({ space: 8 }) {
      Button($r('app.string.native_previous')).enabled(this.bodyHistory.length > 0 && !this.loading)
        .onClick(() => { this.epoch++; this.bodyOffset = this.bodyHistory.pop() ?? 0; this.load(true); })
      Text(`${this.body.offset}–${this.body.next} / ${this.body.total} B`).fontSize(12).layoutWeight(1)
        .fontColor($r('app.color.native_muted')).textAlign(TextAlign.Center)
      Button($r('app.string.native_next')).enabled(this.body.next < this.body.total && !this.loading)
        .onClick(() => { this.epoch++; this.bodyHistory.push(this.body.offset); this.bodyOffset = this.body.next; this.load(true); })
    }.padding(12).width('100%')
    Row({ space: 8 }) {
      Button($r('app.string.native_copy_page')).fontSize(12).layoutWeight(1).enabled(this.body.text.length > 0)
        .onClick(() => NativeUiStore.perform('copyText', this.body.text))
      Button($r('app.string.native_export_body')).fontSize(12).layoutWeight(1).enabled(!this.exporting && this.meta.available)
        .onClick(() => this.export('exportBody'))
    }.padding({ left: 12, right: 12, bottom: 12 }).width('100%')
  }

  @Builder
  messagesView() {
    List() {
      ForEach(this.frames.items, (frame: NativeFrameValue) => {
        ListItem() {
          Column({ space: 7 }) {
            Text(`#${frame.index + 1}  ${frame.fromClient ? '↑' : '↓'}  OPCODE ${frame.opcode}  ·  ${frame.bytes} B`)
              .fontSize(12).fontColor(this.accent)
            Text(frame.time).fontSize(12).fontColor($r('app.color.native_muted'))
            Text(frame.text).fontSize(12).maxLines(4).textOverflow({ overflow: TextOverflow.Ellipsis })
              .fontColor($r('app.color.native_text'))
          }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
            .accessibilityText(`#${frame.index + 1} ${frame.text}`)
        }.onClick(() => { this.epoch++; this.frame = frame.index; this.tab = 'body'; this.body = new NativeBodyPage(); this.mode = 'auto'; this.bodyOffset = 0; this.bodyHistory = []; this.load(true); })
      }, (frame: NativeFrameValue) => `${this.side}:${frame.index}:${frame.time}:${frame.opcode}:${frame.bytes}`)
    }.layoutWeight(1).width('100%').backgroundColor($r('app.color.native_surface'))
    Row({ space: 8 }) {
      Button($r('app.string.native_previous')).enabled(this.frames.offset > 0 && !this.loading)
        .onClick(() => { this.epoch++; this.frameOffset = Math.max(0, this.frames.offset - 25); this.load(true); })
      Text(`${this.frames.next} / ${this.frames.total}`).fontSize(12).layoutWeight(1).textAlign(TextAlign.Center)
      Button($r('app.string.native_next')).enabled(this.frames.next < this.frames.total && !this.loading)
        .onClick(() => { this.epoch++; this.frameOffset = this.frames.next; this.load(true); })
    }.padding(12).width('100%')
  }

  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({ title: $r('app.string.native_details'), action: $r('app.string.native_more_actions'),
        onBack: () => NativeUiStore.pop(), onAction: () => NativeUiStore.openFeature('requestActions', this.requestId) })
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(this.meta.method).fontSize(12).fontWeight(FontWeight.Bold).fontColor(this.accent)
            .backgroundColor(this.tint).borderRadius(6).padding({ left: 8, right: 8, top: 4, bottom: 4 })
          Text(this.meta.protocol).fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
          Text(`${this.meta.status || '—'} ${this.meta.reason}`).fontSize(12).maxLines(1)
            .fontColor(this.meta.status >= 400 || this.meta.status < 0 ? $r('app.color.native_error') : $r('app.color.native_text'))
        }.width('100%')
        Text(this.meta.url).fontSize(13).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice).fontColor($r('app.color.native_text')).width('100%')
        if (this.meta.connection.length > 0) {
          Button(this.showConnection ? $r('app.string.native_connection_hide') : $r('app.string.native_connection_show'))
            .fontSize(12).height(36).fontColor(this.accent).backgroundColor(Color.Transparent)
            .onClick(() => this.showConnection = !this.showConnection)
          if (this.showConnection) {
            Text(this.meta.connection).fontSize(12).fontColor($r('app.color.native_muted'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }
        }
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        .margin({ left: 14, right: 14 })
      Row() {
        Button($r('app.string.native_request')).layoutWeight(1).constraintSize({ minHeight: 36 }).fontSize(13).enabled(!this.loading)
          .borderRadius(10)
          .backgroundColor(this.side === 'request' ? this.tint : Color.Transparent)
          .fontWeight(this.side === 'request' ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.side === 'request' ? this.accent : $r('app.color.native_muted'))
          .onClick(() => this.choose('request', this.tab))
        Button($r('app.string.native_response')).layoutWeight(1).constraintSize({ minHeight: 36 }).fontSize(13).enabled(!this.loading)
          .borderRadius(10)
          .backgroundColor(this.side === 'response' ? this.tint : Color.Transparent)
          .fontWeight(this.side === 'response' ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.side === 'response' ? this.accent : $r('app.color.native_muted'))
          .onClick(() => this.choose('response', this.tab))
      }.backgroundColor($r('app.color.native_surface')).borderRadius(13).padding(3)
        .width('calc(100% - 28vp)')
      Row({ space: 8 }) {
        Button($r('app.string.native_feature_media')).fontSize(13).constraintSize({ minHeight: 40 }).borderRadius(20)
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .onClick(() => NativeUiStore.openFeature('media', this.requestId, this.side))
        Button($r('app.string.native_feature_replay')).fontSize(13).constraintSize({ minHeight: 40 }).borderRadius(20)
          .padding({ left: 14, right: 14 })
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .onClick(() => NativeUiStore.openFeature('replay', this.requestId))
        Button($r('app.string.native_favorite_add')).fontSize(13).constraintSize({ minHeight: 40 }).borderRadius(20)
          .padding({ left: 14, right: 14 })
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .enabled(!this.favoriting && this.meta.available)
          .onClick(() => { this.favorite(); })
      }.width('100%').padding({ left: 14, right: 14 })
      Row({ space: 4 }) {
        this.tabButton($r('app.string.native_headers'), 'headers')
        this.tabButton($r('app.string.native_body'), 'body')
        this.tabButton('JSON', 'tree')
        this.tabButton($r('app.string.native_messages'), 'messages')
      }.backgroundColor($r('app.color.native_surface'))
        .width('calc(100% - 28vp)')
      if (this.loading || this.exporting) { LoadingProgress().width(22).height(22) }
      if (this.error.length > 0) { Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(3).padding(10) }
      if (this.notice !== '') { Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')) }
      if (!this.meta.available && !this.loading) { Text($r('app.string.native_no_response')).fontSize(12).fontColor($r('app.color.native_muted')) }
      if (this.tab === 'headers') { this.headersView() }
      else if (this.tab === 'body') { this.bodyView() }
      else if (this.tab === 'tree') {
        Row() {
          Blank()
          Button($r('app.string.native_copy_json')).fontSize(12).constraintSize({ minHeight: 36 })
            .backgroundColor(Color.Transparent).fontColor(this.accent)
            .enabled(this.treeDocument.length > 0)
            .onClick(() => NativeUiStore.perform('copyText', this.treeDocument))
        }.width('100%').padding({ left: 12, right: 12 })
        Scroll() {
          if (this.treeDocument.length > 0) { NativeJsonTree({ document: this.treeDocument, readOnly: true }) }
        }.layoutWeight(1).width('100%').padding(12)
      }
      else { this.messagesView() }
      Row({ space: 8 }) {
        Button($r('app.string.native_edit_request')).fontSize(13).layoutWeight(1).constraintSize({ minHeight: 44 }).borderRadius(22)
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .onClick(() => NativeUiStore.openFeature('http', this.requestId))
        Button($r('app.string.native_copy_url')).fontSize(13).layoutWeight(1).constraintSize({ minHeight: 44 }).borderRadius(22)
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .onClick(() => NativeUiStore.perform('copyUrl', this.requestId))
        Button($r('app.string.native_export_har')).fontSize(13).layoutWeight(1).constraintSize({ minHeight: 44 }).borderRadius(22)
          .enabled(!this.exporting)
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .onClick(() => this.export('exportHar'))
      }.padding({ left: 14, right: 14, bottom: 12 }).width('100%')
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
