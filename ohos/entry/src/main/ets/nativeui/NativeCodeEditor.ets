import { NativeCodeCodec } from './NativeCodeCodec';
import { NativeUiTheme } from './NativeUiTheme';

@Component
export struct NativeCodeEditor {
  @Prop @Watch('onSource') source: string = '';
  @Prop disabled: boolean = false;
  onChange: (value: string) => void = (_: string): void => {};
  @State folded: boolean = false;
  @State text: string = '';
  @State error: ResourceStr = '';
  private controller: RichEditorController = new RichEditorController();
  private styling: boolean = false;
  private ready: boolean = false;
  private timer: number = -1;
  aboutToAppear(): void { this.text = this.source; }
  /** The native editor can replace the field (reset, import); follow it. */
  private onSource(): void {
    if (this.source === this.text) return;
    this.text = this.source; this.error = '';
    if (this.ready && !this.folded) this.load();
  }
  aboutToDisappear(): void { if (this.timer >= 0) clearTimeout(this.timer); }
  private load(): void {
    this.styling = true;
    this.controller.deleteSpans();
    this.controller.addTextSpan(this.text, { style: { fontSize: 13, fontFamily: NativeUiTheme.MONO, fontColor: $r('app.color.native_text') } });
    this.styling = false; this.colorize();
  }
  private colorize(): void {
    if (this.folded) return;
    this.styling = true;
    this.controller.updateSpanStyle({ start: 0, end: this.text.length, textStyle: { fontColor: $r('app.color.native_text') } });
    // Large documents remain editable; lexical styling is limited to 64 KiB.
    if (this.text.length <= 65536) {
      for (const token of NativeCodeCodec.tokens(this.text)) {
        this.controller.updateSpanStyle({ start: token.start, end: token.end, textStyle: { fontColor: token.color } });
      }
    }
    this.styling = false;
  }
  private changed(): void {
    if (this.styling) return;
    const value: string = this.controller.getSpans().map((span: RichEditorImageSpanResult | RichEditorTextSpanResult): string => (span as RichEditorTextSpanResult).value ?? '').join('');
    if (value.length > 524288) { this.error = $r('app.string.native_editor_limit'); this.load(); return; }
    this.text = value; this.error = ''; this.onChange(value);
    if (this.timer >= 0) clearTimeout(this.timer);
    this.timer = setTimeout(() => this.colorize(), 250);
  }
  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text($r('app.string.native_editor_count', this.text.split('\n').length, this.text.length))
          .fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
        Button(this.folded ? $r('app.string.native_editor_expand') : $r('app.string.native_editor_fold'))
          .fontSize(12).height(36).borderRadius(18)
          .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_text'))
          .enabled(!this.disabled).onClick(() => this.folded = !this.folded)
      }.width('100%')
      if (this.folded) {
        Scroll() { Text(NativeCodeCodec.folded(this.text)).fontFamily(NativeUiTheme.MONO).fontSize(13).fontColor($r('app.color.native_text')).copyOption(CopyOptions.LocalDevice).width('100%') }.height(220)
      } else {
        RichEditor({ controller: this.controller }).height(220).width('100%').enabled(!this.disabled)
          .onReady(() => { this.ready = true; this.load(); })
          .onWillChange((value: RichEditorChangeValue) => value.replacedImageSpans.length === 0 && value.replacedSymbolSpans.length === 0)
          .onDidChange(() => this.changed())
      }
      if (this.error !== '') { Text(this.error).fontColor($r('app.color.native_error')).fontSize(12) }
    }.width('100%')
  }
}
