/**
 * 「配置」页（设计文档 §5.4）：当前配置摘要卡 + 按资源分组的分组列表卡。
 *
 * 订阅 / 常用设置 / 规则 / DNS 复用控制台页（MihomoIndex）的分区，通过路由参数
 * `focus` 只打开其中一块；插件包、脚本、MITM 各自是独立页面。这里只做导航，
 * 不重复任何读写逻辑。分组按资源而不是按接口：规则与 DNS / 订阅与资源 / 分析与安全。
 */
import { common } from '@kit.AbilityKit';
import { DeviceProfileIo, loadProfileIndex } from '../data/ProfileStore';
import { formatBytes } from '../data/ConnectionsModel';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { AppLanguage, LANGUAGE_STORAGE_KEY, localize } from '../config/Appearance';

interface FocusParams {
  focus: string;
}

@Component
export struct MihomoConfigHome {
  @StorageLink(LANGUAGE_STORAGE_KEY) lang: AppLanguage = 'zh-Hans';
  @State activeProfileName: string = '';
  @State activeProfileDetail: string = '';
  @State profileCount: number = 0;

  aboutToAppear(): void {
    this.refreshSummary();
  }

  private refreshSummary(): void {
    try {
      const host = this.getUIContext().getHostContext();
      if (host === undefined) {
        return;
      }
      const ctx = host as common.UIAbilityContext;
      const idx = loadProfileIndex(new DeviceProfileIo(), ctx.filesDir);
      this.profileCount = idx.items.length;
      let active = idx.items.length > 0 ? idx.items[0] : null;
      for (let i = 0; i < idx.items.length; i++) {
        if (idx.items[i].id === idx.activeId) {
          active = idx.items[i];
          break;
        }
      }
      if (active !== null) {
        this.activeProfileName = active.name;
        this.activeProfileDetail = `${active.sourceHost} · ${formatBytes(active.bytes, false)} · 共 ${idx.items.length} 份配置`;
      } else {
        this.activeProfileName = '';
        this.activeProfileDetail = '';
      }
    } catch (_) {}
  }
  private open(focus: string): void {
    const params: FocusParams = { focus: focus };
    this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoIndex', params: params }).catch(() => {});
  }

  private push(url: string): void {
    this.getUIContext().getRouter().pushUrl({ url: url }).catch(() => {});
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(NativeUiTheme.CAPTION)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.native_muted'))
      .width('100%')
      .padding({ left: 4 })
  }

  @Builder
  summaryCard() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Column() {
          SymbolGlyph($r('sys.symbol.gearshape')).fontSize(20)
            .fontColor([$r('app.color.native_primary')])
        }
        .width(NativeUiTheme.ICON_TILE)
        .height(NativeUiTheme.ICON_TILE)
        .justifyContent(FlexAlign.Center)
        .borderRadius(12)
        .backgroundColor($r('app.color.native_tint'))

        Column({ space: 4 }) {
          Text(this.activeProfileName.length > 0
            ? this.activeProfileName
            : localize(this.lang, '内置默认配置', 'Built-in Default Config'))
            .fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.activeProfileDetail.length > 0
            ? this.activeProfileDetail
            : localize(this.lang, '写入经 PATCH /configs 校验后热加载，失败自动回滚', 'Validated via PATCH /configs with hot reload and auto-rollback'))
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(2)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)

        Button(localize(this.lang, '切换', 'Switch'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(28)
          .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
          .onClick(() => this.open('subscription'))
      }.width('100%').alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  entry(symbol: Resource, title: string, hint: string, action: () => void, last: boolean) {
    Column() {
      Row({ space: 12 }) {
        Column() {
          SymbolGlyph(symbol).fontSize(20).fontColor([$r('app.color.native_primary')])
        }
        .width(NativeUiTheme.ICON_TILE)
        .height(NativeUiTheme.ICON_TILE)
        .justifyContent(FlexAlign.Center)
        .borderRadius(12)
        .backgroundColor($r('app.color.native_tint'))

        Column({ space: 3 }) {
          Text(title).fontSize(NativeUiTheme.BODY).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(hint).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)

        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16)
          .fontColor([$r('app.color.native_muted')])
      }
      .width('100%')
      .constraintSize({ minHeight: NativeUiTheme.ROW_MIN })
      .padding({ top: 10, bottom: 10 })
      .onClick(() => action())

      if (!last) {
        Divider().strokeWidth(1).color($r('app.color.native_border'))
          .margin({ left: NativeUiTheme.ICON_TILE + 12 })
      }
    }.width('100%')
  }

  build() {
    Scroll() {
      Column({ space: NativeUiTheme.SECTION_SPACE }) {
        Column({ space: 4 }) {
          Text(localize(this.lang, '配置', 'Config')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text(localize(this.lang, '订阅、规则、扩展与内核设置', 'Subscriptions, rules, extensions & kernel settings'))
            .fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).width('100%')

        this.summaryCard()

        this.sectionTitle(localize(this.lang, '规则与 DNS', 'Rules & DNS'))
        Column() {
          this.entry($r('sys.symbol.list_number'),
            localize(this.lang, '规则列表与临时禁用', 'Rules & Temporary Disable'),
            'GET /rules + PATCH /rules/disable',
            () => this.open('rules'), false)
          this.entry($r('sys.symbol.wifi'),
            localize(this.lang, 'DNS 高级配置', 'DNS Settings'),
            localize(this.lang, 'FakeIP、DoH/DoT、回落 DNS 与过滤规则', 'FakeIP, DoH/DoT, fallback DNS & filters'),
            () => this.open('dns'), false)
          this.entry($r('sys.symbol.magnifyingglass'),
            localize(this.lang, '域名嗅探 Sniffer', 'Domain Sniffer'),
            localize(this.lang, 'HTTP / TLS / QUIC 嗅探与纯 IP 域名还原', 'HTTP/TLS/QUIC sniffing & pure-IP host recovery'),
            () => this.open('sniffer'), false)
          this.entry($r('sys.symbol.link'),
            localize(this.lang, 'NTP、Hosts 与端口转发', 'NTP, Hosts & Tunnels'),
            localize(this.lang, 'NTP 校时、静态 Hosts 映射与 TCP/UDP 隧道转发', 'NTP sync, static Hosts & TCP/UDP tunnels'),
            () => this.open('network'), false)
          this.entry($r('sys.symbol.wifi'),
            localize(this.lang, 'VPN 与 TUN 虚拟网卡', 'VPN & TUN Settings'),
            localize(this.lang, '网络栈 (gvisor/system/mixed)、MTU、路由排除与 DNS 劫持', 'Stack (gvisor/system/mixed), MTU, route exclusions & DNS hijack'),
            () => this.open('tun'), false)
          this.entry($r('sys.symbol.arrow_left_arrow_right'),
            localize(this.lang, '分应用代理', 'Per-App Split Tunnel'),
            localize(this.lang, '白名单 / 排除应用包名与剪贴板批量导入', 'Allow/block app bundle names & clipboard import'),
            () => NativeUiStore.openFeature('appFilter'), true)
        }
        .width('100%')
        .padding({ left: NativeUiTheme.CARD_PADDING, right: NativeUiTheme.CARD_PADDING })
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        this.sectionTitle(localize(this.lang, '订阅与资源', 'Subscriptions & Resources'))
        Column() {
          this.entry($r('sys.symbol.link'),
            localize(this.lang, '配置与订阅管理', 'Profiles & Subscriptions'),
            localize(this.lang, '多配置切换、URL/扫码订阅与粘贴导入', 'Multi-profile switching, URL/QR & YAML import'),
            () => this.open('subscription'), false)
          this.entry($r('sys.symbol.externaldrive'),
            localize(this.lang, '提供者与 Geo 库', 'Providers & GeoDB'),
            localize(this.lang, '更新外部代理/规则集与 GeoIP / GeoSite / ASN', 'Update proxy/rule providers & GeoIP/GeoSite/ASN'),
            () => this.open('resources'), false)
          this.entry($r('sys.symbol.rectangle_stack'),
            localize(this.lang, '插件包', 'Modules'),
            localize(this.lang, '导入 / 更新 / 启停 / 删除', 'Import / update / toggle / delete'),
            () => this.push('mihomo/pages/MihomoModules'), false)
          this.entry($r('sys.symbol.doc_plaintext'),
            localize(this.lang, '脚本', 'Scripts'),
            localize(this.lang, '请求 / 响应改写脚本与定时任务', 'Request / response scripts & cron tasks'),
            () => this.push('mihomo/pages/MihomoScripts'), true)
        }
        .width('100%')
        .padding({ left: NativeUiTheme.CARD_PADDING, right: NativeUiTheme.CARD_PADDING })
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        this.sectionTitle(localize(this.lang, '分析与安全', 'Analysis & Security'))
        Column() {
          this.entry($r('sys.symbol.lock'),
            'MITM',
            localize(this.lang, '证书、监听与报文查看', 'Certificates, listener & HTTP inspection'),
            () => this.push('mihomo/pages/MihomoMitm'), false)
          this.entry($r('sys.symbol.doc_plaintext'),
            localize(this.lang, '内核日志', 'Core Logs'),
            localize(this.lang, '实时日志流、级别筛选与关键词检索', 'Live core logs, level filter & search'),
            () => this.open('logs'), false)
          this.entry($r('sys.symbol.magnifyingglass'),
            localize(this.lang, '诊断工具箱', 'Diagnostics Toolbox'),
            localize(this.lang, 'DNS 查询/追踪、路由测试、MRS 反查与 GC', 'DNS query/trace, route trace, MRS lookup & GC'),
            () => this.open('toolbox'), false)
          this.entry($r('sys.symbol.clock'),
            localize(this.lang, '流量统计排行', 'Traffic Statistics'),
            localize(this.lang, '按域名、节点与规则统计持久化流量', 'Persistent traffic breakdown by host, node & rule'),
            () => this.open('stats'), false)
          this.entry($r('sys.symbol.gearshape'),
            localize(this.lang, '常用设置', 'General Settings'),
            localize(this.lang, '外观、动效与内核 Schema 设置', 'Appearance, motion & kernel schema settings'),
            () => this.open('settings'), true)
        }
        .width('100%')
        .padding({ left: NativeUiTheme.CARD_PADDING, right: NativeUiTheme.CARD_PADDING })
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
      }
      .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8, bottom: 24 })
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.Top)
    .backgroundColor($r('app.color.native_background'))
  }
}
