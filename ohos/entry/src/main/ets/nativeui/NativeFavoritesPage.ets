import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorItem, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiErrors } from './NativeUiErrors';

/** Dedicated native screen for stored favorites. */
@Component
export struct NativeFavoritesPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  private active: boolean = false;
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private async run(action: string, item: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('favorites', action);
    query.fields = this.data.fields;
    query.item = item;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, 'favorites');
      if (action === 'import') this.notice = $r('app.string.native_saved');
      if (action === 'export') this.notice = $r('app.string.native_form_export');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  private remove(item: string): void {
    this.getUIContext().showAlertDialog({ title: $r('app.string.native_delete'),
      message: $r('app.string.native_confirm_action'),
      primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
      secondaryButton: { value: $r('app.string.native_confirm'), action: (): void => { this.run('delete', item); } } });
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('favorites'), action: $r('app.string.native_form_import'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.run('import') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.notice !== '') {
        Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.data.items.length === 0 && !this.busy) {
          ListItem() {
            NativeEmptyState({ title: $r('app.string.native_favorites_empty'), hint: $r('app.string.native_favorites_empty_hint'),
              actionLabel: $r('app.string.native_full_search'), symbol: $r('sys.symbol.star'),
              onAction: () => NativeUiStore.openFeature('records') })
          }
        }
        ForEach(this.data.items, (item: NativeEditorItem) => {
          ListItem() {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text(item.title).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(item.detail).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(1)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Button($r('app.string.native_delete')).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_error'))
                .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN })
                .backgroundColor(Color.Transparent).enabled(!this.busy).monopolizeEvents(true)
                .accessibilityText($r('app.string.native_delete'))
                .onClick(() => this.remove(item.id))
            }.width('100%').attributeModifier(this.rowCard)
              .accessibilityText(`${item.title} ${item.detail}`)
              .onClick(() => { if (!this.busy && item.detail.length > 0) NativeUiStore.openDetails(item.detail); })
          }
        }, (item: NativeEditorItem) => `${'favorite'}:${item.id}:${item.title}`)
        ListItem() {
          Button($r('app.string.native_form_export')).fontSize(13).height(40).borderRadius(20).width('100%')
            .fontColor(this.accent).backgroundColor($r('app.color.native_track')).enabled(!this.busy)
            .onClick(() => this.run('export'))
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
