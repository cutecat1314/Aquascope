import { NativeJsonTree } from './NativeJsonTree';
import { NativeUiStore } from './NativeUiStore';
import { NativeDetailCodec, NativeToolQuery } from './NativeDetailModels';
import { NativeUiCatalog, NativeFeatureLink } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeSectionTitleModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import { NativeUiGlyphs } from './NativeUiGlyphs';
import { NativeUiErrors } from './NativeUiErrors';

class NativeToolLink {
  id: string;
  label: ResourceStr;
  constructor(id: string, label: ResourceStr) { this.id = id; this.label = label; }
}

@Component
export struct NativeToolsPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State query: string = '';
  private card: NativeCardModifier = new NativeCardModifier();
  private sectionTitle: NativeSectionTitleModifier = new NativeSectionTitleModifier();
  private basic: NativeFeatureLink[] = [
    new NativeFeatureLink('json', 'basic', $r('app.string.native_json'), $r('app.string.native_tool_json_hint'), 'json 格式化 压缩'),
    new NativeFeatureLink('url', 'basic', $r('app.string.native_url'), $r('app.string.native_tool_url_hint'), 'url 编码 解码'),
    new NativeFeatureLink('base64', 'basic', $r('app.string.native_base64'), $r('app.string.native_tool_base64_hint'), 'base64 编码 解码'),
    new NativeFeatureLink('hex', 'basic', $r('app.string.native_hex'), $r('app.string.native_tool_hex_hint'), 'hex 十六进制'),
    new NativeFeatureLink('hash', 'basic', $r('app.string.native_hash'), $r('app.string.native_tool_hash_hint'), 'hash md5 sha256 sha-256 哈希 摘要'),
    new NativeFeatureLink('time', 'basic', $r('app.string.native_timestamp'), $r('app.string.native_tool_time_hint'), 'time timestamp 时间戳 日期')
  ];
  private tools(basic: boolean): NativeFeatureLink[] {
    const entries: NativeFeatureLink[] = basic ? this.basic : NativeUiCatalog.features.filter((item: NativeFeatureLink) => item.group === 'tools');
    return entries.filter((item: NativeFeatureLink) => NativeUiCatalog.matches(item, this.query));
  }
  @Builder
  toolGrid(basic: boolean, title: ResourceStr) {
    if (this.tools(basic).length > 0) {
      ListItem() {
        Text(title).attributeModifier(this.sectionTitle)
      }
      ListItem() {
        GridRow({ columns: { sm: 2, md: 3, lg: 4 }, gutter: { x: 10, y: 10 } }) {
          ForEach(this.tools(basic), (item: NativeFeatureLink) => {
            GridCol() {
              Column({ space: 5 }) {
                Row({ space: 8 }) {
                  Column() {
                    SymbolGlyph(NativeUiGlyphs.symbol(item.id)).fontSize(16).fontColor([this.accent])
                  }.width(28).height(28).justifyContent(FlexAlign.Center)
                    .backgroundColor(this.tint).borderRadius(8)
                  Text(item.title).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
                    .layoutWeight(1).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                }.width('100%')
                Text(item.hint).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2).width('100%')
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }.alignItems(HorizontalAlign.Start).constraintSize({ minHeight: 96 })
                .attributeModifier(this.card)
                .accessibilityText(`${item.title} ${item.hint}`)
                .onClick(() => { if (basic) NativeUiStore.openTool(item.id); else NativeUiStore.openFeature(item.id); })
            }
          }, (item: NativeFeatureLink) => item.id)
        }.width('100%')
      }
    }
  }
  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Text($r('app.string.native_toolbox')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .layoutWeight(1).fontColor($r('app.color.native_text'))
      }.constraintSize({ minHeight: 40 }).padding({ left: 16, right: 16, top: 14 }).width('100%')
      Text($r('app.string.native_tools_hint')).fontSize(12).fontColor($r('app.color.native_muted'))
        .padding({ left: 20, right: 20 }).width('100%')
      Search({ value: this.query, placeholder: $r('app.string.native_tool_search') }).height(44)
        .margin({ left: 16, right: 16 }).onChange((value: string) => this.query = value)
      List({ space: 10 }) {
        this.toolGrid(true, $r('app.string.native_tools_basic'))
        this.toolGrid(false, $r('app.string.native_tools_advanced'))
        if (this.tools(true).length + this.tools(false).length === 0) {
          ListItem() {
            NativeEmptyState({ title: $r('app.string.native_no_matches'), hint: $r('app.string.native_tool_search_empty_hint'),
              actionLabel: $r('app.string.native_clear'), symbol: $r('sys.symbol.magnifyingglass'),
              onAction: () => this.query = '' })
          }
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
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
