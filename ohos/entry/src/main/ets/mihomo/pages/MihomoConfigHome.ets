/**
 * 「配置」页（设计文档 §5.4）：当前配置摘要卡 + 按资源分组的分组列表卡。
 *
 * 订阅 / 常用设置 / 规则 / DNS 复用控制台页（MihomoIndex）的分区，通过路由参数
 * `focus` 只打开其中一块；插件包、脚本、MITM 各自是独立页面。这里只做导航，
 * 不重复任何读写逻辑。分组按资源而不是按接口：节点与分流 / 订阅与资源 / 分析与安全。
 */
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';

interface FocusParams {
  focus: string;
}

@Component
export struct MihomoConfigHome {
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
  focusChip(label: string, focus: string) {
    Text(label)
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .fontColor($r('app.color.native_text'))
      .height(36)
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .borderRadius(NativeUiTheme.RADIUS_SMALL)
      .backgroundColor($r('app.color.native_track'))
      .onClick(() => this.open(focus))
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
          Text('当前配置').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text'))
          Text('写入经 PATCH /configs 校验后热加载，失败自动回滚')
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).maxLines(2)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%')

      Row({ space: 8 }) {
        this.focusChip('订阅', 'subscription')
        this.focusChip('规则', 'rules')
        this.focusChip('DNS', 'dns')
      }.width('100%')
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
          Text('配置').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text('订阅、规则、扩展与内核设置').fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).width('100%')

        this.summaryCard()

        this.sectionTitle('节点与分流')
        Column() {
          this.entry($r('sys.symbol.arrow_left_arrow_right'), '策略组与节点', '选择节点、延迟测速与排序',
            () => NativeUiStore.switchTab('tools'), false)
          this.entry($r('sys.symbol.list_number'), '规则列表与临时禁用', 'GET /rules + PATCH /rules/disable',
            () => this.open('rules'), false)
          this.entry($r('sys.symbol.wifi'), 'DNS nameserver', '整份校验后热加载，可回滚',
            () => this.open('dns'), true)
        }
        .width('100%')
        .padding({ left: NativeUiTheme.CARD_PADDING, right: NativeUiTheme.CARD_PADDING })
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        this.sectionTitle('订阅与资源')
        Column() {
          this.entry($r('sys.symbol.link'), '订阅导入 / 更新', '整份 YAML 校验后热加载，可回滚',
            () => this.open('subscription'), false)
          this.entry($r('sys.symbol.rectangle_stack'), '插件包', '导入 / 更新 / 启停 / 删除',
            () => this.push('mihomo/pages/MihomoModules'), false)
          this.entry($r('sys.symbol.doc_plaintext'), '脚本', '请求 / 响应改写脚本与定时任务',
            () => this.push('mihomo/pages/MihomoScripts'), true)
        }
        .width('100%')
        .padding({ left: NativeUiTheme.CARD_PADDING, right: NativeUiTheme.CARD_PADDING })
        .borderRadius(NativeUiTheme.CARD_RADIUS)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        this.sectionTitle('分析与安全')
        Column() {
          this.entry($r('sys.symbol.lock'), 'MITM', '证书、监听与报文查看',
            () => this.push('mihomo/pages/MihomoMitm'), false)
          this.entry($r('sys.symbol.gearshape'), '常用设置', 'Schema 表单，PATCH /configs',
            () => this.open('settings'), false)
          this.entry($r('sys.symbol.display'), '控制台（全部）', '内核状态、版本、存储与全部分区',
            () => this.push('mihomo/pages/MihomoIndex'), true)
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
