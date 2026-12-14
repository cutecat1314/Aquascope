import { NativeUiStore } from './NativeUiStore';
import { NativeFeatureLink, NativeUiCatalog } from './NativeUiCatalog';
import { NativeRowCardModifier, NativeSectionTitleModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiGlyphs } from './NativeUiGlyphs';
import { NativeEmptyState } from './NativeEmptyState';

@Component
export struct NativeFeatureHub {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @Prop view: string = 'settings';
  @State query: string = '';
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private sectionTitle: NativeSectionTitleModifier = new NativeSectionTitleModifier();

  private entries(group: string): NativeFeatureLink[] {
    // The full directory lists every catalog entry except itself; the settings
    // tab hides the settings entry because the tab already is that surface.
    return NativeUiCatalog.features.filter((item: NativeFeatureLink) => item.group === group &&
      item.id !== 'features' && (this.view === 'features' || item.id !== 'settings') &&
      NativeUiCatalog.matches(item, this.query));
  }

  /** Entry that opens the complete feature directory from the settings tab. */
  @Builder
  directoryEntry() {
    ListItem() {
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph(NativeUiGlyphs.symbol('features')).fontSize(18).fontColor([this.accent])
        }.width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor(this.tint).borderRadius(10)
        Column({ space: 4 }) {
          Text($r('app.string.native_all_features')).fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text'))
          Text($r('app.string.native_feature_features_hint')).fontSize(12)
            .fontColor($r('app.color.native_muted')).maxLines(2)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
      }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
        .accessibilityText($r('app.string.native_all_features'))
        .onClick(() => NativeUiStore.showAllFeatures())
    }
  }

  @Builder
  section(group: string, title: ResourceStr) {
    if (this.entries(group).length > 0) {
      ListItem() {
        Text(title).attributeModifier(this.sectionTitle)
      }
      ForEach(this.entries(group), (item: NativeFeatureLink) => {
        ListItem() {
          Row({ space: 12 }) {
            Column() {
              SymbolGlyph(NativeUiGlyphs.symbol(item.id)).fontSize(18).fontColor([this.accent])
            }.width(36).height(36).justifyContent(FlexAlign.Center)
              .backgroundColor(this.tint).borderRadius(10)
            Column({ space: 4 }) {
              Text(item.title).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
              Text(item.hint).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
          }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
            .accessibilityText(item.title)
            .onClick(() => NativeUiStore.openFeature(
              // The request scoped panel needs a request; the panel lets the user pick one.
              item.id === 'requestActions' ? 'requestActions' : item.id))
        }
      }, (item: NativeFeatureLink) => item.id)
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        if (this.view !== 'settings') {
          Button($r('app.string.native_back')).constraintSize({ minHeight: 40 }).fontSize(13).borderRadius(20)
            .backgroundColor($r('app.color.native_surface')).fontColor($r('app.color.native_text'))
            .onClick(() => NativeUiStore.leaveAdvanced())
        }
        Text(NativeUiCatalog.title(this.view)).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .layoutWeight(1).fontColor($r('app.color.native_text'))
      }.constraintSize({ minHeight: 40 }).width('100%').padding({ left: 16, right: 16, top: 14 })
      Search({ value: this.query, placeholder: $r('app.string.native_feature_search') }).height(44)
        .margin({ left: 16, right: 16 }).onChange((value: string) => this.query = value)
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.view === 'settings' && this.query.trim().length === 0) { this.directoryEntry() }
        if (this.view !== 'settings') {
          this.section('traffic', $r('app.string.native_group_traffic'))
          this.section('rules', $r('app.string.native_group_rules'))
          this.section('tools', $r('app.string.native_group_tools'))
        }
        this.section('settings', $r('app.string.native_group_settings'))
        if (this.entries('settings').length === 0 && (this.view === 'settings' ||
          this.entries('traffic').length + this.entries('rules').length + this.entries('tools').length === 0)) {
          ListItem() {
            NativeEmptyState({ title: $r('app.string.native_no_matches'),
              hint: $r('app.string.native_search_empty_hint'),
              actionLabel: $r('app.string.native_clear'), symbol: $r('sys.symbol.magnifyingglass'),
              onAction: () => this.query = '' })
          }
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
