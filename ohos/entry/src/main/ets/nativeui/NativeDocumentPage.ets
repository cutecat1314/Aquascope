import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeDocumentForm } from './NativeDocumentForm';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

/** Dedicated native screen for configuration documents that keep native field forms. */
@Component
export struct NativeDocumentPage {
  @Prop feature: string = '';
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('onBack') discardRequested: number = 0;
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  @State valid: boolean = true;
  private active: boolean = false;
  /** Last document confirmed by native; drives the dirty check and save gate. */
  private saved: string = '';
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private dirty(): boolean { return this.saved.length > 0 && this.value('document') !== this.saved; }
  private onBack(): void { if (this.active) this.leave(); }
  private leave(): void {
    if (this.busy) return;
    if (!this.dirty()) { NativeUiStore.leaveAdvanced(); return; }
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_unsaved'), message: $r('app.string.native_discard_prompt'),
      primaryButton: { value: $r('app.string.native_cancel'), action: () => {} },
      secondaryButton: { value: $r('app.string.native_discard'), action: () => NativeUiStore.leaveAdvanced() } });
  }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  /** Reuse the arrays and output instead of JSON round-tripping the whole state per keystroke. */
  private copy(): NativeEditorResult {
    const data = new NativeEditorResult();
    data.version = this.data.version; data.feature = this.data.feature;
    data.fields = this.data.fields; data.actions = this.data.actions;
    data.items = this.data.items; data.output = this.data.output;
    data.token = this.data.token; data.target = this.data.target;
    data.route = this.data.route; data.routeTarget = this.data.routeTarget;
    data.selected = this.data.selected; data.offset = this.data.offset;
    data.total = this.data.total; data.connected = this.data.connected;
    return data;
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    if (action === 'save' && !this.dirty()) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery(this.feature, action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, this.feature);
      if (['get', 'save', 'import'].includes(action)) this.saved = this.value('document');
      if (action === 'save') this.notice = $r('app.string.native_saved');
      if (action === 'import') this.notice = $r('app.string.native_saved');
      if (action === 'export') this.notice = $r('app.string.native_form_export');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title(this.feature), action: $r('app.string.native_save'),
        disabled: this.busy || !this.valid || !this.dirty(), onBack: () => this.leave(),
        onAction: () => this.run('save') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.notice !== '') {
        Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 8 }) {
            NativeDocumentForm({ document: this.value('document'), feature: this.feature, disabled: this.busy,
              onChange: (value: string) => this.setValue('document', value),
              onValidity: (valid: boolean) => this.valid = valid })
            Text($r('app.string.native_document_save_hint')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Row({ space: 10 }) {
            Button($r('app.string.native_form_import')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
              .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(() => this.run('import'))
            Button($r('app.string.native_form_export')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
              .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy).onClick(() => this.run('export'))
          }.width('100%')
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
