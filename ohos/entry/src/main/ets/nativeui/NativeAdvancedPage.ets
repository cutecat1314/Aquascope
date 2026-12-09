import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeQrPreview } from './NativeQrPreview';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeHttpHeader, NativeHttpResult } from './NativeHttpResult';
import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeDetailCodec, NativeToolQuery } from './NativeDetailModels';
import { image } from '@kit.ImageKit';
import { NativeActionLabels } from './NativeActionLabels';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

/** Lazy source for the response headers, which a large response can carry in the hundreds. */
class NativeHeaderSource implements IDataSource {
  private rows: NativeHttpHeader[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.rows.length; }
  getData(index: number): NativeHttpHeader { return this.rows[index]; }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const at: number = this.listeners.indexOf(listener);
    if (at >= 0) this.listeners.splice(at, 1);
  }

  replace(rows: NativeHttpHeader[]): void {
    this.rows = rows;
    for (const listener of this.listeners) listener.onDataReloaded();
  }
}

/** Native editor screens for the HTTP client, the QR code tool and media preview. */
@Component
export struct NativeAdvancedPage {
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiFeature') @Watch('onFeature') feature: string = '';
  @StorageLink('nativeUiScreen') screen: string = '';
  @StorageLink('nativeUiSeedTarget') seedTarget: string = '';
  @StorageLink('nativeUiSeedId') seedId: string = '';
  @StorageLink('nativeUiEditorDirty') dirty: boolean = false;
  @StorageLink('nativeUiDiscardRequested') @Watch('onBack') discardRequested: number = 0;
  @StorageLink('nativeUiHome') visible: boolean = true;
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: string = '';
  @State notice: ResourceStr = '';
  @State find: string = '';
  @State replacement: string = '';
  @State editing: string = '';
  @State revision: number = 0;
  @State httpSide: string = 'request';
  @State httpTab: string = 'headers';
  @State httpResponseTab: string = 'headers';
  @State @Watch('syncHeaders') httpResult: NativeHttpResult = new NativeHttpResult();
  private active: boolean = false;
  private epoch: number = 0;
  private httpMethods: string[] = ['GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS','CONNECT'];
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private headers: NativeHeaderSource = new NativeHeaderSource();

  aboutToAppear(): void {
    this.active = true; this.dirty = false;
    this.syncHeaders();
    this.run('get');
  }
  /** Hand the response headers to the lazy source instead of rebuilding every row. */
  private syncHeaders(): void { this.headers.replace(this.httpResult.headers); }
  aboutToDisappear(): void { this.active = false; this.epoch++; }
  private onFeature(): void {
    if (!this.active || this.screen !== 'advanced') return;
    this.epoch++; this.busy = false; this.error = ''; this.notice = ''; this.dirty = false;
    this.httpSide = 'request'; this.httpTab = 'headers';
    this.httpResult = new NativeHttpResult(); this.httpResponseTab = 'headers';
    this.data = new NativeEditorResult(); this.run('get');
  }
  private onBack(): void { if (this.active) this.leave(); }
  private leave(): void {
    if (this.busy) return;
    this.confirm(() => NativeUiStore.leaveAdvanced());
  }
  private confirm(action: () => void): void {
    if (!this.dirty) { action(); return; }
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_unsaved'), message: $r('app.string.native_discard_prompt'),
      primaryButton: { value: $r('app.string.native_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.native_discard'), action: () => { this.dirty = false; action(); } } });
  }
  private query(action: string): NativeEditorQuery {
    const q = new NativeEditorQuery(this.feature, action);
    q.fields = this.data.fields; q.token = this.data.token;
    q.selected = this.data.selected; q.offset = this.data.offset;
    q.requestId = this.seedId; q.target = this.data.target || this.seedTarget;
    return q;
  }
  private copyData(): NativeEditorResult {
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  private setField(id: string, value: string, reset: boolean = false): void {
    let changed: boolean = false;
    for (const field of this.data.fields) {
      if (field.id === id && field.value !== value) { field.value = value; changed = true; }
    }
    if (changed) this.dirty = true;
    if (reset) this.revision++;
  }
  private async run(action: string, item: string = '', offset: number = -1, field: string = ''): Promise<void> {
    if (this.busy && action !== 'stop' && action !== 'disconnect') return;
    const epoch: number = ++this.epoch;
    this.busy = true; this.error = ''; this.notice = '';
    if (this.feature === 'http' && action === 'run') this.httpResult = new NativeHttpResult();
    const q = this.query(action); q.item = item; q.field = field;
    if (offset >= 0) q.offset = offset;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(q));
      if (raw === null) { if (this.active && epoch === this.epoch) this.notice = $r('app.string.native_cancelled'); return; }
      const data = NativeAdvancedCodec.parse(raw, this.feature);
      if (this.active && epoch === this.epoch) {
        if (data.route.length > 0) {
          this.busy = false;
          if (data.route === 'detail') NativeUiStore.openDetails(data.routeTarget);
          else NativeUiStore.openFeature(data.route, '', data.routeTarget);
          return;
        }
        this.data = data;
        if (this.feature === 'http' && action === 'run') {
          this.httpResult = NativeHttpResult.parse(data.output); this.httpSide = 'response';
        }
        this.revision++;
        if (['save','import','export'].includes(action)) this.notice = $r('app.string.native_saved');
        if (['get', 'save', 'import', 'export'].includes(action)) this.dirty = false;
      }
    } catch (error) { if (this.active && epoch === this.epoch) this.error = (error as Error).message; }
    finally { if (this.active && epoch === this.epoch) this.busy = false; }
  }
  /** Media preview asks the platform picker for a file and lets native validate it. */
  private async pickMedia(): Promise<void> {
    if (this.busy) return;
    const epoch: number = ++this.epoch;
    this.busy = true; this.error = ''; this.notice = '';
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(this.query('pick')));
      if (raw === null) { if (this.active && epoch === this.epoch) this.notice = $r('app.string.native_cancelled'); return; }
      const data = NativeAdvancedCodec.parse(raw, this.feature);
      if (this.active && epoch === this.epoch) { this.data = data; this.revision++; this.dirty = false; }
    } catch (error) { if (this.active && epoch === this.epoch) this.error = (error as Error).message; }
    finally { if (this.active && epoch === this.epoch) this.busy = false; }
  }
  private act(action: string, item: string = ''): void {
    if (['delete', 'delete_filtered', 'drop'].includes(action)) {
      this.getUIContext().showAlertDialog({ title: this.label(action), message: $r('app.string.native_confirm_action'),
        primaryButton: { value: $r('app.string.native_cancel'), action: () => {} },
        secondaryButton: { value: $r('app.string.native_confirm'), action: () => this.run(action, item) } });
    } else if (['new', 'get', 'import'].includes(action)) { this.confirm(() => this.run(action, item)); }
    else this.run(action, item);
  }
  private async format(field: NativeEditorField): Promise<void> {
    try {
      const operation: string = 'json.format';
      const result = NativeDetailCodec.tool(await NativeUiStore.invoke('runTool',
        JSON.stringify(new NativeToolQuery(operation, field.value))), operation);
      if (this.active) this.setField(field.id, result.output, true);
    } catch (error) { if (this.active) this.error = (error as Error).message; }
  }
  private replaceInField(field: NativeEditorField): void {
    if (this.find.length > 0) this.setField(field.id, field.value.split(this.find).join(this.replacement), true);
  }
  private async saveQr(): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    let pixel: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      pixel = await this.getUIContext().getComponentSnapshot().get('native_qrcode');
      packer = image.createImagePacker();
      const bytes: ArrayBuffer = await packer.packToData(pixel, { format: 'image/png', quality: 100 });
      const saved = await NativeUiStore.invoke('saveNativeImage', new Uint8Array(bytes));
      if (this.active) this.notice = saved === true ? $r('app.string.native_saved') : $r('app.string.native_cancelled');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally {
      try { if (pixel !== null) await pixel.release(); } catch (_) {}
      try { if (packer !== null) await packer.release(); } catch (_) {}
      if (this.active) this.busy = false;
    }
  }
  private label(action: string): ResourceStr {
    if ((action === 'run' || action === 'generate')) {
      return this.feature === 'qr' ? $r('app.string.native_generate_qr') : $r('app.string.native_send');
    }
    return NativeActionLabels.label(action);
  }
  private fieldValue(id: string): string { return this.data.fields.find((field: NativeEditorField) => field.id === id)?.value ?? ''; }
  @Builder
  fieldEditor(field: NativeEditorField) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(field.id === 'input' && this.feature === 'qr' ? $r('app.string.native_qr_content') : field.id === 'url' && this.feature === 'http' ? 'URL' : field.id)
          .fontSize(13).fontColor($r('app.color.native_muted')).layoutWeight(1)
        if (field.kind === 'json') {
          Button($r('app.string.native_format')).fontSize(12).constraintSize({ minHeight: 36 }).borderRadius(18).padding({ left: 12, right: 12 })
            .backgroundColor($r('app.color.native_track')).fontColor(this.accent).enabled(!this.busy).onClick(() => this.format(field))
        }
        if ((field.kind === 'code' || field.kind === 'json') && this.feature !== 'qr') {
          Button($r('app.string.native_find_replace')).fontSize(12).constraintSize({ minHeight: 36 }).borderRadius(18).padding({ left: 12, right: 12 })
            .backgroundColor($r('app.color.native_track')).fontColor(this.accent).enabled(!this.busy)
            .onClick(() => this.editing = this.editing === field.id ? '' : field.id)
        }
      }.width('100%')
      if (field.kind === 'bool') {
        Toggle({ type: ToggleType.Switch, isOn: field.value === 'true' }).enabled(!this.busy)
          .onChange((value: boolean) => { if (field.value !== String(value)) this.setField(field.id, String(value)); })
      } else if (this.feature === 'http' && field.id === 'method') {
        Select(this.httpMethods.map((value: string) => ({ value: value } as SelectOption)))
          .value(field.value).enabled(!this.busy).onSelect((index: number) => this.setField(field.id, this.httpMethods[index]))
      } else if (this.feature === 'qr' && field.id === 'input') {
        TextArea({ text: field.value, placeholder: $r('app.string.native_qr_placeholder') }).height(112).width('100%')
          .fontSize(14).maxLength(65536).enabled(!this.busy).onChange((value: string) => this.setField(field.id, value))
      } else if (field.kind === 'code' || field.kind === 'json') {
        NativeCodeEditor({ source: field.value, disabled: this.busy, onChange: (value: string) => this.setField(field.id, value) })
      } else {
        TextInput({ text: field.value }).fontSize(13).width('100%').type(field.kind === 'secret' ? InputType.Password : InputType.Normal)
          .maxLength(524288).enabled(!this.busy).onChange((value: string) => this.setField(field.id, value))
      }
      if (this.editing === field.id) {
        TextInput({ text: this.find, placeholder: $r('app.string.native_find') }).onChange((v: string) => this.find = v)
        TextInput({ text: this.replacement, placeholder: $r('app.string.native_replace') }).onChange((v: string) => this.replacement = v)
        Button($r('app.string.native_replace_all')).fontSize(12).enabled(!this.busy && this.find.length > 0)
          .onClick(() => this.replaceInField(field))
      }
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
  }
  @Builder
  httpRequestLine() {
    Column({ space: 8 }) {
      Text($r('app.string.native_form_request_content')).fontSize(12).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_muted')).width('100%')
      Row({ space: 8 }) {
        Select(this.httpMethods.map((value: string) => ({ value: value } as SelectOption)))
          .value(this.fieldValue('method')).width(96).height(44).enabled(!this.busy)
          .onSelect((index: number) => this.setField('method', this.httpMethods[index]))
        TextInput({ text: this.fieldValue('url'), placeholder: 'https://example.com/' }).layoutWeight(1).height(44)
          .fontSize(13).maxLength(8192).enabled(!this.busy).onChange((value: string) => this.setField('url', value))
      }.width('100%')
    }.attributeModifier(this.card)
  }
  @Builder
  httpSelector() {
    Row() {
      ForEach(['request','response'], (side: string) => {
        Button(side === 'request' ? $r('app.string.native_request') : $r('app.string.native_response'))
          .layoutWeight(1).height(36).fontSize(14).borderRadius(10)
          .fontColor(this.httpSide === side ? this.accent : $r('app.color.native_muted'))
          .backgroundColor(this.httpSide === side ? this.tint : Color.Transparent).onClick(() => this.httpSide = side)
      })
    }.width('100%').padding(3).borderRadius(13).backgroundColor($r('app.color.native_surface'))
    Row({ space: 8 }) {
      ForEach(this.httpSide === 'request' ? ['headers','body','curl'] : ['headers','body'], (tab: string) => {
        Button(tab === 'headers' ? $r('app.string.native_headers') : tab === 'body' ? $r('app.string.native_body') : 'cURL')
          .layoutWeight(1).height(36).fontSize(12).borderRadius(10)
          .fontColor((this.httpSide === 'request' ? this.httpTab : this.httpResponseTab) === tab ? this.accent : $r('app.color.native_muted'))
          .backgroundColor((this.httpSide === 'request' ? this.httpTab : this.httpResponseTab) === tab ? this.tint : Color.Transparent)
          .onClick(() => { if (this.httpSide === 'request') this.httpTab = tab; else this.httpResponseTab = tab; })
      })
    }.padding({ left: 12, right: 12 }).width('100%')
  }
  private httpFields(): NativeEditorField[] {
    return this.data.fields.filter((field: NativeEditorField) => this.httpSide === 'request' && field.id === this.httpTab);
  }
  private httpActions(): string[] {
    return this.data.actions.filter((action: string) =>
      this.httpSide === 'request' && this.httpTab === 'curl' && ['import','export'].includes(action));
  }
  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({ title: this.feature === 'http' ? $r('app.string.native_feature_http') :
        this.feature === 'qr' ? $r('app.string.native_feature_qr') : $r('app.string.native_feature_media'),
        action: this.feature === 'qr' ? $r('app.string.native_generate_qr') : this.feature === 'media' ?
          $r('app.string.native_media_pick') : $r('app.string.native_send'),
        disabled: this.busy, onBack: () => this.leave(),
        onAction: () => { if (this.feature === 'media') this.pickMedia(); else this.act(this.feature === 'qr' ? 'generate' : 'run'); } })
      if (this.feature === 'http') { this.httpSelector() }
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error.length > 0) {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4).copyOption(CopyOptions.LocalDevice).padding(10)
      }
      if (this.notice !== '') {
        Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding(10)
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.feature === 'http' && this.httpSide === 'request') { ListItem() { this.httpRequestLine() } }
        ForEach(this.httpFields(), (field: NativeEditorField) => {
          ListItem() { this.fieldEditor(field) }
        }, (field: NativeEditorField) => `${this.feature}:${field.id}:${this.revision}`)
        ForEach(this.httpActions(), (action: string) => {
          ListItem() {
            Button(this.label(action)).fontSize(13).constraintSize({ minHeight: 40 }).borderRadius(20)
              .fontColor(this.accent).backgroundColor($r('app.color.native_track')).enabled(!this.busy)
              .onClick(() => this.act(action))
          }
        }, (action: string) => `${'action'}:${action}`)
        if (this.feature === 'qr' && this.data.output.length > 0) {
          ListItem() {
            Column({ space: 10 }) {
              Column() {
                NativeQrPreview({ document: this.data.output })
              }.id('native_qrcode').padding(16).borderRadius(16)
                .backgroundColor($r('app.color.native_qr_surface'))
                .border({ width: 1, color: $r('app.color.native_border') })
              Button($r('app.string.native_save_qr')).fontSize(12).enabled(!this.busy).onClick(() => this.saveQr())
            }.width('100%')
          }
        }
        if (this.feature === 'media' && !this.data.output.startsWith('file://')) {
          ListItem() {
            Text($r('app.string.native_media_hint')).fontSize(13).fontColor($r('app.color.native_muted'))
              .padding(16).width('100%')
          }
        }
        if (this.feature === 'media' && this.data.output.startsWith('file://')) {
          ListItem() {
            if (this.data.token.startsWith('image/')) {
              Image(this.data.output).width('100%').height(360).objectFit(ImageFit.Contain)
                .accessibilityText($r('app.string.native_media_preview'))
            } else {
              Video({ src: this.data.output }).width('100%').height(320).autoPlay(false).controls(true)
                .accessibilityText($r('app.string.native_media_preview'))
            }
          }
        }
        if (this.feature === 'http' && this.httpSide === 'response' && this.httpResult.status === 0) {
          ListItem() { Text($r('app.string.native_form_response_empty')).padding(32).fontSize(13).fontColor($r('app.color.native_muted')) }
        }
        if (this.feature === 'http' && this.httpSide === 'response' && this.httpResult.status > 0) {
          ListItem() {
            Row() {
              Text(`${this.httpResult.status} ${this.httpResult.reason}`).fontSize(16).fontWeight(FontWeight.Medium)
                .fontColor(this.httpResult.status >= 400 ? $r('app.color.native_error') : $r('app.color.native_success')).layoutWeight(1)
              Button($r('app.string.native_copy_output')).constraintSize({ minHeight: 36 }).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
                .onClick(() => NativeUiStore.perform('copyText', this.httpResponseTab === 'body' ? this.httpResult.body : JSON.stringify(this.httpResult.headers)))
            }.padding(16).width('100%').backgroundColor($r('app.color.native_surface')).borderRadius(16)
          }
          if (this.httpResponseTab === 'headers') {
            LazyForEach(this.headers, (header: NativeHttpHeader) => {
              ListItem() {
                Column({ space: 5 }) {
                  Text(header.name).fontSize(12).fontColor(this.accent)
                  Text(header.value).fontSize(13).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice)
                }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
                  .accessibilityText(`${header.name}: ${header.value}`)
              }
            }, (header: NativeHttpHeader, index: number) => `${index}:${header.name}:${header.value}`, {
              // API 26: release the preload area while the response list is invisible or memory is low.
              memoryOptimizationStrategy: LazyForEachMemOptStrategy.ENABLE_AUTO_CACHE_OPTIMIZATION
            })
          } else {
            ListItem() {
              Text(this.httpResult.body).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
                .copyOption(CopyOptions.LocalDevice).padding(16).width('100%').backgroundColor($r('app.color.native_surface')).borderRadius(16)
            }
          }
        }
        if (this.feature !== 'media' && this.feature !== 'qr' && this.data.output.length > 0 &&
          (this.feature !== 'http' || (this.httpSide === 'request' && this.httpTab === 'curl'))) {
          ListItem() {
            Column({ space: 8 }) {
              Row() {
                Text($r('app.string.native_output')).fontSize(13).layoutWeight(1).fontColor($r('app.color.native_muted'))
                Button($r('app.string.native_copy_output')).fontSize(12).onClick(() => NativeUiStore.perform('copyText', this.data.output))
              }.width('100%')
              Text(this.data.output).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
                .copyOption(CopyOptions.LocalDevice).width('100%')
            }.padding(16).width('100%').backgroundColor($r('app.color.native_surface')).borderRadius(16)
          }
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 })
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
