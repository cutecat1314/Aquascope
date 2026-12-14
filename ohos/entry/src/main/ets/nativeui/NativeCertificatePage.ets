import { NativeUiStore } from './NativeUiStore';
import { NativeEditorQuery } from './NativeAdvancedModels';
import { NativeCertificateCodec, NativeCertificateInfo } from './NativeCertificateModels';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';

@Component
export struct NativeCertificatePage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('back') discard: number = 0;
  @State info: NativeCertificateInfo = new NativeCertificateInfo();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private back(): void { if (this.active && !this.busy) NativeUiStore.leaveAdvanced(); }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('certificates', action);
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.info = NativeCertificateCodec.parse(raw);
      if (action !== 'get') this.notice = action.startsWith('export') ? $r('app.string.native_ca_exported') : $r('app.string.native_saved');
    } catch (error) { if (this.active) this.error = NativeCertificateCodec.error((error as Error).message); }
    finally { if (this.active) this.busy = false; }
  }
  private act(action: string): void {
    if (['generate_ca','restore_ca'].includes(action)) {
      this.getUIContext().showAlertDialog({ title: NativeCertificateCodec.title(action),
        message: $r('app.string.native_ca_replace_confirm'),
        primaryButton: { value: $r('app.string.native_cancel'), action: (): void => {} },
        secondaryButton: { value: $r('app.string.native_confirm'), action: (): void => { this.run(action); } } });
    } else this.run(action);
  }
  @Builder
  operation(action: string) {
    Row() {
      Text(NativeCertificateCodec.title(action)).fontSize(15).fontColor(this.accent).layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
    }.attributeModifier(this.rowCard).constraintSize({ minHeight: 52 }).enabled(!this.busy)
      .accessibilityText(NativeCertificateCodec.title(action))
      .onClick(() => this.act(action))
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: $r('app.string.native_certificates'), action: $r('app.string.native_refresh'), disabled: this.busy,
        onBack: () => this.back(), onAction: () => { this.run('get'); } })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') { Text(this.error).fontSize(12).fontColor($r('app.color.native_error')).padding({ left: 16, right: 16 }).width('100%') }
      if (this.notice !== '') { Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%') }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 4 }) {
            Text(this.info.valid ? $r('app.string.native_ca_valid') : $r('app.string.native_ca_invalid')).fontSize(15).fontWeight(FontWeight.Medium)
              .fontColor(this.info.valid ? $r('app.color.native_success') : $r('app.color.native_error'))
            Text($r('app.string.native_ca_subject')).fontSize(12).fontColor($r('app.color.native_muted')).margin({ top: 6 })
            Text(this.info.subject).fontSize(13).maxLines(4).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%')
            Text('SHA-256').fontSize(12).fontColor($r('app.color.native_muted')).margin({ top: 6 })
            Text(this.info.sha256).fontSize(13).maxLines(4).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%')
            Text($r('app.string.native_ca_dates')).fontSize(12).fontColor($r('app.color.native_muted')).margin({ top: 6 })
            Text(`${this.info.validFrom}\n${this.info.validTo}`).fontSize(13).maxLines(4).fontColor($r('app.color.native_text')).width('100%')
            Text($r('app.string.native_ca_trust_unverified')).fontSize(12).fontColor($r('app.color.native_muted')).margin({ top: 6 })
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() { Text($r('app.string.native_ca_install_hint')).fontSize(12).fontColor($r('app.color.native_muted')).padding(4) }
        ListItem() { this.operation('generate_ca') }
        ListItem() { this.operation('export_ca') }
        if (this.info.canRestore) { ListItem() { this.operation('restore_ca') } }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
