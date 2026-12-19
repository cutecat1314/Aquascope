import { NativeUiStore } from './NativeUiStore';
import { NativeConfigState, NativeConfigRule, NativeConfigChange, NativeDetailCodec } from './NativeDetailModels';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeRowCardModifier, NativeSectionTitleModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiGlyphs } from './NativeUiGlyphs';
import { NativeUiErrors } from './NativeUiErrors';

@Component
export struct NativeConfigPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiHome') @Watch('onVisible') visible: boolean = true;
  @State data: NativeConfigState = new NativeConfigState();
  @State loading: boolean = true;
  @State error: string = '';
  @State revision: number = 0;
  private active: boolean = false;
  private epoch: number = 0;
  private saving: boolean = false;
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private sectionTitleStyle: NativeSectionTitleModifier = new NativeSectionTitleModifier();
  aboutToAppear(): void { this.active = true; this.reload(); }
  aboutToDisappear(): void { this.active = false; this.epoch++; }
  private onVisible(): void { if (this.visible && this.active) this.reload(); }
  private async reload(): Promise<void> {
    if (this.saving) return;
    const epoch: number = ++this.epoch;
    this.loading = true;
    try {
      const data = NativeDetailCodec.config(await NativeUiStore.invoke('getConfig'));
      if (this.active && epoch === this.epoch) { this.data = data; this.revision++; this.error = ''; }
    } catch (error) { if (this.active && epoch === this.epoch) this.error = (error as Error).message; }
    finally { if (this.active && epoch === this.epoch) this.loading = false; }
  }
  private async save(id: string, value: boolean): Promise<void> {
    if (this.loading) return;
    const epoch: number = ++this.epoch;
    this.saving = true;
    this.loading = true;
    try {
      const data = NativeDetailCodec.config(await NativeUiStore.invoke('setConfig', JSON.stringify(new NativeConfigChange(id, value))));
      if (this.active && epoch === this.epoch) { this.data = data; this.error = ''; }
    } catch (error) { if (this.active && epoch === this.epoch) this.error = (error as Error).message; }
    finally {
      this.saving = false;
      if (this.active && epoch === this.epoch) { this.revision++; this.loading = false; }
    }
  }
  /** Only rule families with a mihomo execution surface get a switch/editor. */
  private visibleRules(): NativeConfigRule[] {
    return this.data.rules.filter((rule: NativeConfigRule) => NativeUiCatalog.visible(rule.id));
  }
  private name(id: string): Resource {
    switch (id) {
      case 'block': return $r('app.string.native_rule_block');
      case 'rewrite': return $r('app.string.native_rule_rewrite');
      case 'map': return $r('app.string.native_rule_map');
      case 'crypto': return $r('app.string.native_rule_crypto');
      case 'scripts': return $r('app.string.native_rule_scripts');
      default: return $r('app.string.native_rule_breakpoint');
    }
  }
  @Builder
  feature(label: Resource, id: string) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(NativeUiGlyphs.symbol(id)).fontSize(18).fontColor([this.accent])
      }.width(36).height(36).justifyContent(FlexAlign.Center)
        .backgroundColor(this.tint).borderRadius(10)
      Text(label).fontSize(15).fontColor($r('app.color.native_text')).layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
    }.attributeModifier(this.rowCard)
      .enabled(!this.loading)
      .accessibilityText(label)
      .onClick(() => NativeUiStore.openFeature(id))
  }
  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Text($r('app.string.native_config')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold).layoutWeight(1)
          .fontColor($r('app.color.native_text'))
        Button($r('app.string.native_refresh')).fontSize(NativeUiTheme.CAPTION)
          .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL)
          .padding({ left: 14, right: 14 }).enabled(!this.loading)
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text')).onClick(() => this.reload())
      }.constraintSize({ minHeight: 40 }).padding({ left: 16, right: 16, top: 14 }).width('100%')
      if (this.loading) { LoadingProgress().width(24).height(24) }
      if (this.error.length > 0) {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error'))
          .padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() { this.sectionTitle($r('app.string.native_group_library')) }
        ListItem() { this.feature($r('app.string.native_history'), 'history') }
        ListItem() { this.feature($r('app.string.native_favorites'), 'favorites') }
        ListItem() { this.sectionTitle($r('app.string.native_group_rules')) }
        ListItem() {
          Text($r('app.string.native_rules_hint')).fontSize(12).fontColor($r('app.color.native_muted'))
            .padding({ left: 4, right: 4, top: 4 })
        }
        ForEach(this.visibleRules(), (rule: NativeConfigRule) => {
          ListItem() {
            Row({ space: 10 }) {
              Column() {
                SymbolGlyph(NativeUiGlyphs.symbol(rule.id)).fontSize(18).fontColor([this.accent])
              }.width(36).height(36).justifyContent(FlexAlign.Center)
                .backgroundColor(this.tint).borderRadius(10)
              Column({ space: 5 }) {
                Text(this.name(rule.id)).fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text'))
                Text($r('app.string.native_rules_count', rule.count)).fontSize(12)
                  .fontColor(rule.enabled ? $r('app.color.native_success') : $r('app.color.native_muted'))
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                .accessibilityText(this.name(rule.id))
                .onClick(() => NativeUiStore.openFeature(rule.id))
              Button($r('app.string.native_edit')).fontSize(NativeUiTheme.CAPTION)
                .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL)
                .padding({ left: 14, right: 14 }).enabled(!this.loading)
                .backgroundColor($r('app.color.native_track'))
                .fontColor($r('app.color.native_text'))
                .onClick(() => NativeUiStore.openFeature(rule.id))
              Toggle({ type: ToggleType.Switch, isOn: rule.enabled }).enabled(!this.loading)
                .onChange((value: boolean) => { if (value !== rule.enabled) this.save(rule.id, value); })
            }.attributeModifier(this.rowCard)
          }
        }, (rule: NativeConfigRule) => `${rule.id}:${this.revision}`)
        ListItem() { this.feature($r('app.string.native_hosts'), 'hosts') }
        ListItem() { this.feature($r('app.string.native_environment'), 'environment') }
      }.layoutWeight(1).padding({ left: 16, right: 16, bottom: 16 }).width('100%')
        .scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
  @Builder
  sectionTitle(title: ResourceStr) {
    Text(title).attributeModifier(this.sectionTitleStyle)
  }
}
