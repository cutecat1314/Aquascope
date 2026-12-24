import { common } from '@kit.AbilityKit';
import { NativeUiStore } from './NativeUiStore';
import { NativeRowCardModifier, NativeSectionTitleModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeEmptyState } from './NativeEmptyState';
import {
  APP_LANGUAGES,
  AppLanguage,
  LANGUAGE_STORAGE_KEY,
  applyAppLanguage,
  languageLabel,
  localize,
  saveAppLanguage
} from '../mihomo/config/Appearance';

interface SettingsEntry {
  id: string;
  group: string;
  title: string;
  titleEn: string;
  hint: string;
  hintEn: string;
  symbol: Resource;
  keywords: string;
  route?: string;
  feature?: string;
}

const ENTRIES: SettingsEntry[] = [
  {
    id: 'mihomo',
    group: 'core',
    title: 'mihomo 内核与控制台',
    titleEn: 'mihomo Kernel & Console',
    hint: '内核配置、外观主题、减弱动效与诊断控制台',
    hintEn: 'Kernel config, appearance, reduce motion and console',
    symbol: $r('sys.symbol.gearshape'),
    keywords: 'mihomo 内核 控制台 外观 主题 动效 kernel console appearance theme',
    route: 'mihomo/pages/MihomoIndex'
  },
  {
    id: 'mitm',
    group: 'core',
    title: 'MITM 抓包与证书',
    titleEn: 'MITM Capture & Certificates',
    hint: 'HTTPS 解密主机名单、CA 证书导出与抓包记录',
    hintEn: 'HTTPS decryption, CA certificate export and capture logs',
    symbol: $r('sys.symbol.lock'),
    keywords: 'mitm 抓包 证书 ca https 解密 capture',
    route: 'mihomo/pages/MihomoMitm'
  },
  {
    id: 'archive',
    group: 'core',
    title: '数据持久化',
    titleEn: 'Data Persistence',
    hint: '变量提取与抓包元数据归档',
    hintEn: 'Variable extraction and capture metadata archive',
    symbol: $r('sys.symbol.doc_plaintext'),
    keywords: '数据持久化 变量 归档 抓包 元数据 metadata archive variables persist',
    route: 'mihomo/pages/MihomoArchive'
  },
  {
    id: 'modules',
    group: 'core',
    title: '插件与模块',
    titleEn: 'Plugins & Modules',
    hint: '安装、启用与配置扩展模块包',
    hintEn: 'Install, toggle and configure extension modules',
    symbol: $r('sys.symbol.externaldrive'),
    keywords: '模块 插件 module plugin extension',
    route: 'mihomo/pages/MihomoModules'
  },
  {
    id: 'scripts',
    group: 'core',
    title: '脚本管理',
    titleEn: 'Scripts',
    hint: 'HTTP / Cron / 事件脚本与内置脚本引擎',
    hintEn: 'HTTP / Cron / event scripts and built-in JS engine',
    symbol: $r('sys.symbol.character'),
    keywords: '脚本 script cron http engine js',
    route: 'mihomo/pages/MihomoScripts'
  },
  {
    id: 'appFilter',
    group: 'data',
    title: '应用过滤',
    titleEn: 'App Filter',
    hint: '按应用包名分流（关闭 / 仅选中 / 排除选中）',
    hintEn: 'Per-app VPN routing (Off / Allow / Block)',
    symbol: $r('sys.symbol.arrow_left_arrow_right'),
    keywords: '应用过滤 分流 vpn app filter bundle',
    feature: 'appFilter'
  },
  {
    id: 'history',
    group: 'data',
    title: '连接历史',
    titleEn: 'Connection History',
    hint: '查看 mihomo 自动采样的历史连接记录',
    hintEn: 'Browse sampled historical mihomo connections',
    symbol: $r('sys.symbol.clock'),
    keywords: '历史 history connections',
    feature: 'history'
  },
  {
    id: 'favorites',
    group: 'data',
    title: '连接收藏',
    titleEn: 'Connection Favorites',
    hint: '已星标保存的连接与会话快照',
    hintEn: 'Starred connections and saved session snapshots',
    symbol: $r('sys.symbol.star'),
    keywords: '收藏 favorites star',
    feature: 'favorites'
  },
  {
    id: 'mcpGuide',
    group: 'app',
    title: 'MCP 智能体连接',
    titleEn: 'MCP Agent Guide',
    hint: '14 项代理与 MITM 抓包工具、端口转发与客户端 JSON 配置',
    hintEn: '14 proxy & MITM tools, port forwarding and client JSON',
    symbol: $r('sys.symbol.link'),
    keywords: 'mcp ai agent claude cursor antigravity secret fport 智能体',
    feature: 'mcpGuide'
  },
  {
    id: 'about',
    group: 'app',
    title: '关于 Aquascope',
    titleEn: 'About Aquascope',
    hint: '版本信息、第三方许可与 GPLv3 源码声明',
    hintEn: 'Version info, third-party notices and GPLv3 source offer',
    symbol: $r('sys.symbol.info_circle'),
    keywords: '关于 版本 许可 about license gpl notice',
    feature: 'about'
  }
];

@Component
export struct NativeFeatureHub {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink(LANGUAGE_STORAGE_KEY) lang: AppLanguage = 'zh-Hans';
  @Prop view: string = 'settings';
  @State query: string = '';
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  private sectionTitle: NativeSectionTitleModifier = new NativeSectionTitleModifier();

  private matches(item: SettingsEntry): boolean {
    const q: string = this.query.trim().toLowerCase();
    if (q.length === 0) {
      return true;
    }
    return item.title.toLowerCase().includes(q) ||
      item.titleEn.toLowerCase().includes(q) ||
      item.hint.toLowerCase().includes(q) ||
      item.hintEn.toLowerCase().includes(q) ||
      item.keywords.toLowerCase().includes(q);
  }

  private matchesLanguageCard(): boolean {
    const q: string = this.query.trim().toLowerCase();
    if (q.length === 0) {
      return true;
    }
    return '语言 language 简体中文 chinese english locale'.includes(q);
  }

  private chooseLanguage(next: AppLanguage): void {
    if (next === this.lang) {
      return;
    }
    let ctx: common.Context | null = null;
    try {
      const host = this.getUIContext().getHostContext();
      if (host !== undefined) {
        ctx = host;
      }
    } catch (_) {
      ctx = null;
    }
    applyAppLanguage(ctx, next);
    if (ctx !== null) {
      void saveAppLanguage(ctx, next);
    }
  }

  private groupEntries(group: string): SettingsEntry[] {
    return ENTRIES.filter((item: SettingsEntry) => item.group === group && this.matches(item));
  }

  private openEntry(item: SettingsEntry): void {
    if (item.route !== undefined && item.route.length > 0) {
      this.getUIContext().getRouter().pushUrl({ url: item.route }).catch(() => {});
      return;
    }
    if (item.feature !== undefined && item.feature.length > 0) {
      NativeUiStore.openFeature(item.feature);
    }
  }

  @Builder
  private languageCard() {
    ListItem() {
      Column({ space: 10 }) {
        Row({ space: 12 }) {
          Column() {
            SymbolGlyph($r('sys.symbol.character')).fontSize(18).fontColor([this.accent])
          }.width(36).height(36).justifyContent(FlexAlign.Center)
            .backgroundColor(this.tint).borderRadius(10)
          Column({ space: 2 }) {
            Text(localize(this.lang, '语言', 'Language'))
              .fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
            Text(localize(this.lang, '仅支持简体中文与英语，切换后立即生效', 'Simplified Chinese & English; applies immediately'))
              .fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%').alignItems(VerticalAlign.Center)
        Row({ space: 8 }) {
          ForEach(APP_LANGUAGES, (item: AppLanguage) => {
            Button(languageLabel(item), { type: ButtonType.Capsule })
              .fontSize(NativeUiTheme.BODY_MEDIUM)
              .fontWeight(this.lang === item ? FontWeight.Medium : FontWeight.Normal)
              .height(36)
              .layoutWeight(1)
              .fontColor(this.lang === item ? Color.White : $r('app.color.native_text'))
              .backgroundColor(this.lang === item ? this.accent : $r('app.color.native_track'))
              .onClick(() => this.chooseLanguage(item))
          }, (item: AppLanguage) => `${item}-${this.lang === item}`)
        }.width('100%')
      }
      .width('100%')
      .padding(NativeUiTheme.CARD_PADDING)
      .borderRadius(NativeUiTheme.CARD_RADIUS)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })
    }
  }

  @Builder
  private section(group: string, title: string) {
    if (this.groupEntries(group).length > 0) {
      ListItem() {
        Text(title).attributeModifier(this.sectionTitle)
      }
      ForEach(this.groupEntries(group), (item: SettingsEntry) => {
        ListItem() {
          Row({ space: 12 }) {
            Column() {
              SymbolGlyph(item.symbol).fontSize(18).fontColor([this.accent])
            }.width(36).height(36).justifyContent(FlexAlign.Center)
              .backgroundColor(this.tint).borderRadius(10)
            Column({ space: 4 }) {
              Text(localize(this.lang, item.title, item.titleEn))
                .fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
              Text(localize(this.lang, item.hint, item.hintEn))
                .fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
          }.attributeModifier(this.rowCard).constraintSize({ minHeight: 72 })
            .accessibilityText(localize(this.lang, item.title, item.titleEn))
            .onClick(() => this.openEntry(item))
        }
      }, (item: SettingsEntry) => `${item.id}-${this.lang}`)
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text($r('app.string.native_feature_settings')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text(localize(this.lang, '外观、语言、内核与数据管理', 'Appearance, language, kernel & data'))
            .fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.constraintSize({ minHeight: 40 }).width('100%').padding({ left: 16, right: 16, top: 14 })
      Search({ value: this.query, placeholder: $r('app.string.native_feature_search') }).height(44)
        .borderRadius(NativeUiTheme.RADIUS_PILL)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .margin({ left: 16, right: 16 }).onChange((value: string) => this.query = value)
      List({ space: NativeUiTheme.LIST_SPACE }) {
        if (this.matchesLanguageCard()) {
          this.languageCard()
        }
        this.section('core', localize(this.lang, '内核与抓包', 'Core & Capture'))
        this.section('data', localize(this.lang, '分流与记录', 'Routing & Records'))
        this.section('app', localize(this.lang, '应用', 'App'))
        if (!this.matchesLanguageCard() &&
          this.groupEntries('core').length + this.groupEntries('data').length + this.groupEntries('app').length === 0) {
          ListItem() {
            NativeEmptyState({
              title: $r('app.string.native_no_matches'),
              hint: $r('app.string.native_search_empty_hint'),
              actionLabel: $r('app.string.native_clear'),
              symbol: $r('sys.symbol.magnifyingglass'),
              onAction: () => this.query = ''
            })
          }
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
