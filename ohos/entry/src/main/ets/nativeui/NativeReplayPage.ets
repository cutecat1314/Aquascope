import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorItem, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeEditorState } from './NativeEditorState';
import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiErrors } from './NativeUiErrors';

const REPLAY_METHODS: string[] = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

/** Dedicated native screen for saved requests that can be replayed. */
@Component
export struct NativeReplayPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  @State selected: string = '';
  @State editing: boolean = false;
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string, item: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('replay', action);
    query.fields = this.data.fields;
    query.item = item.length > 0 ? item : this.selected;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, 'replay');
      if (action === 'edit') { this.selected = item; this.editing = true; }
      if (action === 'new') { this.selected = ''; this.editing = true; }
      if (action === 'save') this.editing = false;
      if (action === 'delete') { this.selected = ''; this.editing = false; }
      if (action === 'run') this.notice = $r('app.string.native_replay_done');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  private confirmRemove(): void {
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_delete'),
      message: $r('app.string.native_confirm_action'),
      primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
      secondaryButton: { value: $r('app.string.native_confirm'), action: (): void => { this.run('delete', this.selected); } } });
  }
  @Builder
  editor() {
    Column({ space: 10 }) {
      Column({ space: 6 }) {
        Text($r('app.string.native_form_name')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        TextInput({ text: this.value('name') }).fontSize(14).height(44).width('100%')
          .enabled(!this.busy).onChange((next: string) => this.setValue('name', next))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_method')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        Select(REPLAY_METHODS.map((value: string) => ({ value: value } as SelectOption)))
          .value(this.value('method')).height(44).width('100%').enabled(!this.busy)
          .onSelect((index: number) => this.setValue('method', REPLAY_METHODS[index]))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_url')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        TextInput({ text: this.value('url') }).fontSize(14).height(44).width('100%')
          .enabled(!this.busy).onChange((next: string) => this.setValue('url', next))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_headers')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        NativeCodeEditor({ source: this.value('headers'), disabled: this.busy, onChange: (value: string) => this.setValue('headers', value) })
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_body')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        NativeCodeEditor({ source: this.value('body'), disabled: this.busy, onChange: (value: string) => this.setValue('body', value) })
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Row({ space: 10 }) {
        Button($r('app.string.native_save')).layoutWeight(1).height(44).fontSize(14).borderRadius(22)
          .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy && this.value('url').length > 0)
          .onClick(() => this.run('save'))
        Button($r('app.string.native_run')).layoutWeight(1).height(44).fontSize(14).borderRadius(22)
          .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy && this.selected.length > 0)
          .onClick(() => this.run('run'))
        Button($r('app.string.native_delete')).layoutWeight(1).height(44).fontSize(14).borderRadius(22)
          .fontColor($r('app.color.native_error')).backgroundColor(Color.Transparent).enabled(!this.busy && this.selected.length > 0)
          .onClick(() => this.confirmRemove())
      }.width('100%')
    }.width('100%')
  }
  /** Native returns the replay response as "status\nbody"; keep it visible and copyable. */
  @Builder
  result() {
    Column({ space: 8 }) {
      Row() {
        Text($r('app.string.native_output')).fontSize(13).layoutWeight(1).fontColor($r('app.color.native_muted'))
        Button($r('app.string.native_copy_output')).fontSize(12).fontColor(this.accent)
          .backgroundColor(Color.Transparent).enabled(!this.busy)
          .onClick(() => NativeUiStore.perform('copyText', this.data.output))
      }.width('100%')
      Text(this.data.output).fontSize(13).fontFamily(NativeUiTheme.MONO)
        .fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%')
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('replay'),
        action: this.editing ? $r('app.string.native_save') : $r('app.string.native_new'),
        disabled: this.busy, onBack: () => {
          if (this.busy) return;
          if (this.editing) { this.editing = false; this.run('get'); return; }
          NativeUiStore.leaveAdvanced();
        },
        onAction: () => { if (this.editing) this.run('save'); else this.run('new'); } })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.notice !== '') {
        Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.editing) {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          ListItem() { this.editor() }
          if (this.data.output.length > 0) {
            ListItem() { this.result() }
          }
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          if (this.data.items.length === 0 && !this.busy) {
            ListItem() {
              NativeEmptyState({ title: $r('app.string.native_replay_empty'), hint: $r('app.string.native_replay_empty_hint'),
                actionLabel: $r('app.string.native_new'), disabled: this.busy, symbol: $r('sys.symbol.arrow_counterclockwise'),
                onAction: () => this.run('new') })
            }
          }
          ForEach(this.data.items, (item: NativeEditorItem) => {
            ListItem() {
              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Text(item.title).fontSize(15).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
                  Text(item.id).fontSize(12).fontColor($r('app.color.native_muted'))
                }.width('100%')
                Text(item.detail).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2).width('100%')
              }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
                .accessibilityText(`${item.title} ${item.detail}`)
                .onClick(() => this.run('edit', item.id))
            }
          }, (item: NativeEditorItem) => `${'replay'}:${item.id}:${item.title}`)
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
