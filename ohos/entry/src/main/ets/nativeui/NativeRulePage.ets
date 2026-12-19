import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorItem, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeDocumentForm } from './NativeDocumentForm';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiErrors } from './NativeUiErrors';

/** Dedicated native screen for rule sets that keep native field forms. */
@Component
export struct NativeRulePage {
  @Prop feature: string = '';
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: string = '';
  @State notice: ResourceStr = '';
  @State editing: boolean = false;
  @State selected: number = -1;
  @State valid: boolean = true;
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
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
    return NativeEditorResult.snapshot(this.data);
  }
  private async run(action: string, item: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery(this.feature, action);
    query.fields = this.data.fields;
    query.selected = this.selected;
    query.item = item;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, this.feature);
      if (action === 'edit') { this.selected = this.data.selected; this.editing = true; }
      if (action === 'new') { this.selected = -1; this.editing = true; }
      if (action === 'save' || action === 'delete') { this.editing = false; this.selected = -1; }
      if (action === 'save' || action === 'import') this.notice = $r('app.string.native_saved');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  private async toggleGlobal(value: boolean): Promise<void> {
    if (this.busy) return;
    const before = this.value('enabled');
    this.setValue('enabled', value ? 'true' : 'false');
    await this.run('save_global');
    if (this.error.length > 0) this.setValue('enabled', before);
  }
  private confirm(action: string, item: string): void {
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_delete'),
      message: $r('app.string.native_confirm_action'),
      primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
      secondaryButton: { value: $r('app.string.native_confirm'), action: (): void => { this.run(action, item); } } });
  }
  /** Rule families whose editors are limited to the migrated mihomo subset. */
  private showsMigrationNote(): boolean {
    return ['block', 'rewrite', 'map', 'surge'].includes(this.feature);
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title(this.feature),
        action: this.editing ? $r('app.string.native_save') : $r('app.string.native_new'),
        disabled: this.busy || !this.valid, onBack: () => {
          if (this.busy) return;
          if (this.editing) { this.editing = false; this.selected = -1; this.run('get'); return; }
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
      if (this.showsMigrationNote()) {
        Text($r('app.string.native_rule_migration_note')).fontSize(11)
          .fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%')
      }
      if (!this.editing) {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          ListItem() {
            Row({ space: 12 }) {
              Text($r('app.string.native_form_global')).fontSize(14).fontColor($r('app.color.native_text')).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.value('enabled') === 'true' }).enabled(!this.busy)
                .onChange((value: boolean) => this.toggleGlobal(value))
            }.attributeModifier(this.rowCard)
          }
          if (this.data.items.length === 0 && !this.busy) {
            ListItem() {
              NativeEmptyState({ title: $r('app.string.native_form_rules_empty'), actionLabel: $r('app.string.native_new'),
                disabled: this.busy, symbol: $r('sys.symbol.list_number'), onAction: () => this.run('new') })
            }
          }
          ForEach(this.data.items, (item: NativeEditorItem) => {
            ListItem() {
              Column({ space: 8 }) {
                Text(`${item.enabled ? '' : '○ '}${item.title}`).fontSize(14).fontColor(this.accent)
                Text(item.detail).fontSize(12).fontColor($r('app.color.native_text')).maxLines(4)
                  .copyOption(CopyOptions.LocalDevice).width('100%')
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(['up', 'down', 'delete'], (action: string) => {
                    Button(action === 'up' ? $r('app.string.native_move_up') : action === 'down' ? $r('app.string.native_move_down') : $r('app.string.native_delete'))
                      .fontSize(NativeUiTheme.MICRO).constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN })
                      .borderRadius(NativeUiTheme.RADIUS_PILL).margin(3)
                      .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_text'))
                      .enabled(!this.busy).monopolizeEvents(true)
                      .onClick(() => {
                        if (action === 'delete') this.confirm('delete', item.id);
                        else this.run(action, item.id);
                      })
                  })
                }.width('100%')
              }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
                .accessibilityText(`${item.title} ${item.detail}`)
                .onClick(() => { if (!this.busy) this.run('edit', item.id); })
            }
          }, (item: NativeEditorItem) => `${'rule'}:${this.feature}:${item.id}:${item.title}`)
          ListItem() {
            Row({ space: 10 }) {
              Button($r('app.string.native_form_import')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(() => this.run('import'))
              Button($r('app.string.native_form_export')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(() => this.run('export'))
            }.width('100%')
          }
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      } else {
        List({ space: NativeUiTheme.LIST_SPACE }) {
          ListItem() {
            Column({ space: 8 }) {
              NativeDocumentForm({ document: this.value('rule'), feature: this.feature, disabled: this.busy,
                onChange: (value: string) => this.setValue('rule', value),
                onValidity: (valid: boolean) => this.valid = valid })
            }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
          }
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
