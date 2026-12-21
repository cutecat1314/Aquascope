import { NativeUiStore } from './NativeUiStore';
import { NativeFeatureLink, NativeUiCatalog } from './NativeUiCatalog';
import { NativeRowCardModifier, NativeSectionTitleModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiGlyphs } from './NativeUiGlyphs';
import { NativeEmptyState } from './NativeEmptyState';

/**
 * The six encoding/utility runners were the only content of the retired toolbox page.
 * They are not catalog features (the catalog stays at the frozen 44 entries), so the
 * directory lists them from this local table to keep every runner reachable.
 */
class NativeQuickTool {
  id: string; title: Resource; hint: Resource; keywords: string;
  constructor(id: string, title: Resource, hint: Resource, keywords: string) {
    this.id = id; this.title = title; this.hint = hint; this.keywords = keywords;
  }
}

@Component
export struct NativeFeatureHub {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @Prop view: string = 'settings';
  @State query: string = '';
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private sectionTitle: NativeSectionTitleModifier = new NativeSectionTitleModifier();

  private entries(group: string): NativeFeatureLink[] {
    // The full directory lists every visible catalog entry except itself; the
    // settings tab hides the settings entry because the tab already is that
    // surface. Hidden rule families stay in the catalog only for the contract.
    return NativeUiCatalog.visibleFeatures().filter((item: NativeFeatureLink) => item.group === group &&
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

  /**
   * Opens the mihomo kernel console. The kernel surfaces now live in the five
   * bottom tabs (dashboard, policy, requests, config); the console keeps the
   * raw kernel status, the full settings form and the MITM/scripts/modules
   * router pages. Showing this row in the settings tab and in the feature
   * directory keeps them reachable.
   */
  @Builder
  mihomoEntry() {
    ListItem() {
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.gearshape')).fontSize(18).fontColor([this.accent])
        }.width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor(this.tint).borderRadius(10)
        Column({ space: 4 }) {
          Text($r('app.string.native_mihomo_title')).fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text'))
          Text($r('app.string.native_mihomo_hint')).fontSize(12)
            .fontColor($r('app.color.native_muted')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
      }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
        .accessibilityText($r('app.string.native_mihomo_title'))
        .onClick(() => this.openMihomo())
    }
  }

  private openMihomo(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoIndex' }).catch(() => {});
  }

  /** Data-persistence page: variables and the metadata-only capture archive. */
  @Builder
  dataPersistenceEntry() {
    ListItem() {
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.doc_plaintext')).fontSize(18).fontColor([this.accent])
        }.width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor(this.tint).borderRadius(10)
        Column({ space: 4 }) {
          Text('数据持久化').fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text'))
          Text('变量提取与抓包元数据归档').fontSize(12)
            .fontColor($r('app.color.native_muted')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
      }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
        .accessibilityText('数据持久化')
        .onClick(() => this.openDataPersistence())
    }
  }

  private openDataPersistence(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoArchive' }).catch(() => {});
  }

  private showDataPersistence(): boolean {
    const query: string = this.query.trim().toLowerCase();
    return query.length === 0 ||
      '数据持久化 变量 归档 抓包 元数据 metadata archive variables'.includes(query);
  }

  private showMihomo(): boolean {
    const query: string = this.query.trim().toLowerCase();
    return query.length === 0 ||
      'mihomo 内核 控制台 mitm 脚本 插件包 kernel console scripts modules'.includes(query);
  }

  private quickTools: NativeQuickTool[] = [
    new NativeQuickTool('json', $r('app.string.native_json'), $r('app.string.native_tool_json_hint'), 'json 格式化 压缩'),
    new NativeQuickTool('url', $r('app.string.native_url'), $r('app.string.native_tool_url_hint'), 'url 编码 解码'),
    new NativeQuickTool('base64', $r('app.string.native_base64'), $r('app.string.native_tool_base64_hint'), 'base64 编码 解码'),
    new NativeQuickTool('hex', $r('app.string.native_hex'), $r('app.string.native_tool_hex_hint'), 'hex 十六进制'),
    new NativeQuickTool('hash', $r('app.string.native_hash'), $r('app.string.native_tool_hash_hint'), 'hash md5 sha256 sha-256 哈希 摘要'),
    new NativeQuickTool('time', $r('app.string.native_timestamp'), $r('app.string.native_tool_time_hint'), 'time timestamp 时间戳 日期')
  ];

  /** Encoding/utility runners of the retired toolbox, shown in the full directory. */
  private quickEntries(): NativeQuickTool[] {
    const query: string = this.query.trim().toLowerCase();
    return this.quickTools.filter((item: NativeQuickTool) => item.keywords.toLowerCase().includes(query));
  }

  @Builder
  quickToolsSection() {
    if (this.quickEntries().length > 0) {
      ListItem() {
        Text($r('app.string.native_tools_basic')).attributeModifier(this.sectionTitle)
      }
      ForEach(this.quickEntries(), (item: NativeQuickTool) => {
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
            .onClick(() => NativeUiStore.openTool(item.id))
        }
      }, (item: NativeQuickTool) => item.id)
    }
  }

  /** Row that opens the native configuration page (library, rules, hosts, environment). */
  @Builder
  nativeConfigEntry() {
    ListItem() {
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph(NativeUiGlyphs.symbol('environment')).fontSize(18).fontColor([this.accent])
        }.width(36).height(36).justifyContent(FlexAlign.Center)
          .backgroundColor(this.tint).borderRadius(10)
        Column({ space: 4 }) {
          Text($r('app.string.native_entry_native_config_title')).fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text'))
          Text($r('app.string.native_entry_native_config_hint')).fontSize(12)
            .fontColor($r('app.color.native_muted')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
      }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
        .accessibilityText($r('app.string.native_entry_native_config_title'))
        .onClick(() => NativeUiStore.openNativeConfig())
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
        Column({ space: 4 }) {
          Text(NativeUiCatalog.title(this.view)).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          if (this.view === 'settings') {
            Text('外观、内核与数据管理').fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted'))
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.constraintSize({ minHeight: 40 }).width('100%').padding({ left: 16, right: 16, top: 14 })
      Search({ value: this.query, placeholder: $r('app.string.native_feature_search') }).height(44)
        .borderRadius(NativeUiTheme.RADIUS_PILL)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .margin({ left: 16, right: 16 }).onChange((value: string) => this.query = value)
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.view === 'settings' && this.query.trim().length === 0) {
          this.directoryEntry()
          this.nativeConfigEntry()
        }
        if (this.showMihomo()) { this.mihomoEntry() }
        if (this.view === 'settings' && this.showDataPersistence()) {
          this.dataPersistenceEntry()
        }
        if (this.view === 'settings' && this.query.trim().length === 0) {
          ListItem() {
            Text($r('app.string.native_legacy_settings_note')).fontSize(11)
              .fontColor($r('app.color.native_muted')).padding({ left: 4, right: 4, top: 2 })
          }
        }
        if (this.view !== 'settings') {
          this.section('traffic', $r('app.string.native_group_traffic'))
          this.section('rules', $r('app.string.native_group_rules'))
          this.section('tools', $r('app.string.native_group_tools'))
          this.quickToolsSection()
        }
        this.section('settings', $r('app.string.native_group_settings'))
        if (this.entries('settings').length === 0 && !this.showMihomo() &&
          !(this.view === 'settings' && this.showDataPersistence()) && (this.view === 'settings' ||
          this.entries('traffic').length + this.entries('rules').length + this.entries('tools').length +
          this.quickEntries().length === 0)) {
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
