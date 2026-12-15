import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeEditorState } from './NativeEditorState';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

/** Dedicated native screen for the MCP service lifecycle and access token. */
@Component
export struct NativeMcpPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('back') discard: number = 0;
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  private active: boolean = false;
  /** Port last confirmed by native, used to explain an unapplied edit. */
  private confirmedPort: string = '';
  private card: NativeCardModifier = new NativeCardModifier();

  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }

  private back(): void { if (this.active && !this.busy) NativeUiStore.leaveAdvanced(); }
  private field(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setField(id: string, value: string): void {
    for (const field of this.data.fields) {
      if (field.id === id) field.value = value;
    }
    this.data = this.copy();
    // The port is only read by the native start action, so an edit while the
    // service is running would otherwise look saved but never take effect.
    if (id === 'port') {
      if (this.data.connected && value !== this.confirmedPort) this.notice = $r('app.string.native_mcp_port_pending');
      else this.notice = '';
    }
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('mcp', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, 'mcp');
      this.confirmedPort = this.field('port');
      NativeUiStore.notifyMcpChanged(this.data.connected);
      if (action === 'start') this.notice = $r('app.string.native_mcp_running');
      if (action === 'stop') this.notice = $r('app.string.native_mcp_stopped');
      if (action === 'rotate') this.notice = $r('app.string.native_action_rotate');
    } catch (error) {
      if (this.active) this.error = (error as Error).message;
    } finally {
      if (this.active) this.busy = false;
    }
  }
  private copyToken(): void {
    const token = this.field('token');
    if (token.length === 0) return;
    NativeUiStore.perform('copyText', token);
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: $r('app.string.native_feature_mcp'),
        action: this.data.connected ? $r('app.string.native_stop_service') : $r('app.string.native_start_service'),
        disabled: this.busy,
        onBack: () => this.back(),
        onAction: () => this.run(this.data.connected ? 'stop' : 'start') })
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
          Column({ space: 6 }) {
            Row({ space: 8 }) {
              Row().width(8).height(8).borderRadius(4)
                .backgroundColor(this.data.connected ? $r('app.color.native_success') : $r('app.color.native_muted'))
              Text(this.data.connected ? $r('app.string.native_mcp_running') : $r('app.string.native_mcp_stopped'))
                .fontSize(15).fontWeight(FontWeight.Medium)
                .fontColor(this.data.connected ? $r('app.color.native_success') : $r('app.color.native_muted'))
            }.width('100%')
            Text($r('app.string.native_mcp_endpoint')).fontSize(12).fontColor($r('app.color.native_muted')).margin({ top: 6 })
            Text(this.data.output).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_mcp_port')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.field('port') }).type(InputType.Number).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setField('port', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Row({ space: 12 }) {
              Text($r('app.string.native_mcp_redact_content')).fontSize(14).fontColor($r('app.color.native_text'))
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.field('redactContent') !== 'false' })
                .enabled(!this.busy)
                .onChange((on: boolean) => {
                  this.setField('redactContent', on ? 'true' : 'false');
                  this.run('save_protection');
                })
            }.width('100%')
            Text($r('app.string.native_mcp_redact_hint')).fontSize(12).fontColor($r('app.color.native_muted'))
              .width('100%').maxLines(5)
            Text($r('app.string.native_mcp_loopback_hint')).fontSize(12).fontColor($r('app.color.native_muted'))
              .width('100%').maxLines(5)
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_token')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.field('token') }).type(InputType.Password).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setField('token', next))
            Row({ space: 10 }) {
              Button($r('app.string.native_mcp_copy_token')).fontSize(13).height(36).borderRadius(18)
                .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy && this.field('token').length > 0)
                .onClick(() => this.copyToken())
              Button($r('app.string.native_action_rotate')).fontSize(13).height(36).borderRadius(18)
                .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy)
                .onClick(() => this.run('rotate'))
            }.width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
