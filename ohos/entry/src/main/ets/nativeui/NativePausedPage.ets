import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorItem, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeFormCodec } from './NativeFormCodec';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiErrors } from './NativeUiErrors';

const BODY_KINDS: string[] = ['original', 'text', 'base64', 'file'];

/** Dedicated native screen for intercepted requests that wait for a decision. */
@Component
export struct NativePausedPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('back') discard: number = 0;
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  @State editing: boolean = false;
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();

  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }

  private back(): void {
    if (!this.active || this.busy) return;
    if (this.editing) { this.editing = false; this.run('get'); return; }
    NativeUiStore.leaveAdvanced();
  }
  private field(id: string): NativeEditorField | undefined {
    return this.data.fields.find((item: NativeEditorField) => item.id === id);
  }
  private value(id: string): string { return this.field(id)?.value ?? ''; }
  private setField(id: string, value: string): void {
    const field = this.field(id);
    if (field === undefined || field.value === value) return;
    field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorResult.snapshot(this.data);
  }
  private async run(action: string, item: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('paused', action);
    query.fields = this.data.fields;
    query.token = this.data.token;
    query.item = item;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, 'paused');
      if (action === 'edit') this.editing = true;
      if (action === 'resume') this.notice = $r('app.string.native_paused_release');
      if (action === 'drop') this.notice = $r('app.string.native_action_drop');
      // A decision ends the edit session; staying on the form would show the
      // previous request's fields and only fail with pause_expired.
      if (action === 'resume' || action === 'drop') this.editing = false;
    } catch (error) {
      if (this.active) this.error = (error as Error).message;
    } finally {
      if (this.active) this.busy = false;
    }
  }
  private phaseLabel(detail: string): ResourceStr {
    return detail === 'response' ? $r('app.string.native_paused_response_phase') : $r('app.string.native_paused_request_phase');
  }
  private bodyKindLabel(value: string): ResourceStr {
    if (value === 'original') return $r('app.string.native_options_original');
    if (value === 'text') return $r('app.string.native_options_text');
    if (value === 'base64') return $r('app.string.native_options_base64');
    return $r('app.string.native_options_file');
  }
  @Builder
  decision() {
    Column({ space: 10 }) {
      Column({ space: 6 }) {
        Text($r('app.string.native_paused_decision')).fontSize(13).fontColor($r('app.color.native_muted')).width('100%')
        Text(this.value('method') + ' ' + this.value('url')).fontSize(13).fontFamily(NativeUiTheme.MONO)
          .fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%')
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_status')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        TextInput({ text: this.value('status') }).type(InputType.Number).fontSize(14).height(44).width('100%')
          .enabled(!this.busy).onChange((next: string) => this.setField('status', next))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_reason')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        TextInput({ text: this.value('reason') }).fontSize(14).height(44).width('100%')
          .enabled(!this.busy).onChange((next: string) => this.setField('reason', next))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_body_kind')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        Select(BODY_KINDS.map((kind: string) => ({ value: this.bodyKindLabel(kind) } as SelectOption)))
          .value(this.bodyKindLabel(this.value('bodyKind') || 'original'))
          .selected(Math.max(0, BODY_KINDS.indexOf(this.value('bodyKind')))).height(44).width('100%')
          .enabled(!this.busy).onSelect((index: number) => this.setField('bodyKind', BODY_KINDS[index]))
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_headers')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        NativeCodeEditor({ source: this.value('headers'), disabled: this.busy, onChange: (next: string) => this.setField('headers', next) })
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Column({ space: 6 }) {
        Text($r('app.string.native_form_body')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        NativeCodeEditor({ source: this.value('body'), disabled: this.busy, onChange: (next: string) => this.setField('body', next) })
      }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      Row({ space: 10 }) {
        Button($r('app.string.native_paused_release')).layoutWeight(1).height(44).fontSize(14).borderRadius(22)
          .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy)
          .onClick(() => this.run('resume'))
        Button($r('app.string.native_action_drop')).layoutWeight(1).height(44).fontSize(14).borderRadius(22)
          .fontColor($r('app.color.native_error')).backgroundColor(Color.Transparent).enabled(!this.busy)
          .onClick(() => this.run('drop'))
      }.width('100%')
    }.width('100%')
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: $r('app.string.native_feature_paused'),
        action: this.editing ? '' : $r('app.string.native_refresh'), disabled: this.busy,
        onBack: () => this.back(), onAction: () => this.run('get') })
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
          ListItem() { this.decision() }
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          if (this.data.items.length === 0 && !this.busy) {
            ListItem() {
              // Breakpoint rules have no mihomo equivalent (A2 decision), so the
              // empty state points at the visible feature list instead of a
              // hidden editor that could never take effect.
              NativeEmptyState({ title: $r('app.string.native_paused_empty'), hint: $r('app.string.native_paused_empty_hint'),
                actionLabel: $r('app.string.native_all_features'), disabled: this.busy, symbol: $r('sys.symbol.pause_circle'),
                onAction: () => NativeUiStore.showAllFeatures() })
            }
          }
          ForEach(this.data.items, (item: NativeEditorItem) => {
            ListItem() {
              Column({ space: 6 }) {
                Text(item.title).fontSize(14).fontColor($r('app.color.native_text')).maxLines(3)
                  .copyOption(CopyOptions.LocalDevice).width('100%')
                Text(this.phaseLabel(item.detail)).fontSize(12).fontColor(this.accent).width('100%')
              }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
                .accessibilityText(`${item.title} ${this.phaseLabel(item.detail)}`)
                .onClick(() => this.run('edit', item.id))
            }
          }, (item: NativeEditorItem) => `${'paused'}:${item.id}`)
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
