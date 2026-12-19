import { NativeJsonTree } from './NativeJsonTree';
import { NativeUiStore } from './NativeUiStore';
import { NativeDetailCodec, NativeToolQuery } from './NativeDetailModels';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

class NativeToolLink {
  id: string;
  label: ResourceStr;
  constructor(id: string, label: ResourceStr) { this.id = id; this.label = label; }
}

@Component
export struct NativeToolRunner {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTool') tool: string = 'json';
  @State input: string = '';
  @State output: string = '';
  @State error: string = '';
  @State busy: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  private active: boolean = false;
  aboutToAppear(): void { this.active = true; }
  aboutToDisappear(): void { this.active = false; }
  private title(): ResourceStr {
    if (this.tool === 'time') return $r('app.string.native_timestamp');
    if (this.tool === 'hash') return $r('app.string.native_hash');
    return this.tool.toUpperCase();
  }
  private actions(): NativeToolLink[] {
    switch (this.tool) {
      case 'json': return [new NativeToolLink('json.format', $r('app.string.native_format')), new NativeToolLink('json.minify', $r('app.string.native_minify'))];
      case 'url': return [new NativeToolLink('url.encode', $r('app.string.native_encode')), new NativeToolLink('url.decode', $r('app.string.native_decode'))];
      case 'base64': return [new NativeToolLink('base64.encode', $r('app.string.native_encode')), new NativeToolLink('base64.decode', $r('app.string.native_decode'))];
      case 'hex': return [new NativeToolLink('hex.encode', $r('app.string.native_encode')), new NativeToolLink('hex.decode', $r('app.string.native_decode'))];
      case 'hash': return [new NativeToolLink('hash.md5', 'MD5'), new NativeToolLink('hash.sha256', 'SHA-256')];
      default: return [new NativeToolLink('time.seconds', 's → UTC'), new NativeToolLink('time.milliseconds', 'ms → UTC'), new NativeToolLink('time.now', $r('app.string.native_now'))];
    }
  }
  private async run(operation: string): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.error = '';
    this.output = '';
    try {
      const result = NativeDetailCodec.tool(await NativeUiStore.invoke('runTool', JSON.stringify(new NativeToolQuery(operation, this.input))), operation);
      if (this.active) this.output = result.output;
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: this.title(), action: $r('app.string.native_clear'), disabled: this.busy,
        onBack: () => NativeUiStore.pop(), onAction: () => { this.input = ''; this.output = ''; this.error = ''; } })
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 10 }) {
            Row() {
              Text($r('app.string.native_input_label')).fontSize(14).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text')).layoutWeight(1)
              Text(`${this.input.length}`).fontSize(12).fontColor($r('app.color.native_muted'))
            }.width('100%')
            TextArea({ text: this.input, placeholder: $r('app.string.native_form_input_empty') }).height(180).width('100%')
              .fontSize(14).fontFamily(NativeUiTheme.MONO).maxLength(65536).enabled(!this.busy)
              .onChange((text: string) => this.input = text)
            Row({ space: 8 }) {
              ForEach(this.actions(), (action: NativeToolLink) => {
                Button(action.label).layoutWeight(1).fontSize(NativeUiTheme.CAPTION)
                  .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL).enabled(!this.busy)
                  .backgroundColor($r('app.color.native_track')).fontColor(this.accent).onClick(() => this.run(action.id))
              }, (action: NativeToolLink) => action.id)
            }.width('100%')
          }.attributeModifier(this.card)
          if (this.busy) { LoadingProgress().width(24).height(24) }
          if (this.error.length > 0) {
            Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4).width('100%')
          }
          Column({ space: 12 }) {
            Row() {
              Text($r('app.string.native_output')).fontSize(14).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text')).layoutWeight(1)
              Button($r('app.string.native_copy_output')).fontSize(NativeUiTheme.MICRO)
                .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).enabled(this.output.length > 0)
                .backgroundColor(Color.Transparent).fontColor(this.accent).onClick(() => NativeUiStore.perform('copyText', this.output))
            }.width('100%')
            if (this.output.length === 0) {
              Text($r('app.string.native_form_output_empty')).fontSize(13).fontColor($r('app.color.native_muted'))
                .padding({ top: 24, bottom: 24 }).width('100%').textAlign(TextAlign.Center)
            } else if (this.tool === 'json') {
              NativeJsonTree({ document: this.output, onChange: (value: string) => { this.input = value; this.output = value; } })
            } else {
              Text(this.output).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
                .copyOption(CopyOptions.LocalDevice).width('100%')
            }
          }.attributeModifier(this.card)
        }.width('100%').padding({ left: 16, right: 16, top: 4, bottom: 24 })
      }.layoutWeight(1).width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
