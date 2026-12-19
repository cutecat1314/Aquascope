/**
 * 「配置」页（Loon 式）：把内核配置面按资源分组列出。
 *
 * 订阅 / 常用设置 / 规则 / DNS 复用控制台页（MihomoIndex）的分区，通过路由参数
 * `focus` 只打开其中一块；插件包、脚本、MITM 各自是独立页面。这里只做导航，
 * 不重复任何读写逻辑。分组按资源而不是按接口：节点 / 订阅 / 规则 / DNS / 插件 /
 * 脚本 / MITM，「其它」放表单与完整控制台。
 */
import { NativeUiStore } from '../../nativeui/NativeUiStore';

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
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.native_muted'))
      .width('100%')
  }

  @Builder
  entry(title: string, hint: string, action: () => void) {
    Column({ space: 2 }) {
      Text(title).fontSize(15).fontColor($r('app.color.native_text'))
      Text(hint).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .width('100%')
    .borderRadius(10)
    .backgroundColor($r('app.color.native_surface'))
    .onClick(() => action())
  }

  build() {
    Scroll() {
      Column({ space: 8 }) {
        Text('配置').fontSize(24).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text')).width('100%')

        this.sectionTitle('节点')
        this.entry('策略组与节点', '选择节点、延迟测速与排序', () => NativeUiStore.switchTab('tools'))

        this.sectionTitle('订阅')
        this.entry('订阅导入 / 更新', '整份 YAML 校验后热加载，可回滚', () => this.open('subscription'))

        this.sectionTitle('规则')
        this.entry('规则列表与临时禁用', 'GET /rules + PATCH /rules/disable', () => this.open('rules'))

        this.sectionTitle('DNS')
        this.entry('DNS nameserver', '整份校验后热加载，可回滚', () => this.open('dns'))

        this.sectionTitle('插件')
        this.entry('插件包', '导入 / 更新 / 启停 / 删除', () => this.push('mihomo/pages/MihomoModules'))

        this.sectionTitle('脚本')
        this.entry('脚本', '请求 / 响应改写脚本', () => this.push('mihomo/pages/MihomoScripts'))

        this.sectionTitle('MITM')
        this.entry('MITM', '证书、监听与报文查看', () => this.push('mihomo/pages/MihomoMitm'))

        this.sectionTitle('其它')
        this.entry('常用设置', 'Schema 表单，PATCH /configs', () => this.open('settings'))
        this.entry('控制台（全部）', '内核状态、版本、存储与全部分区', () => this.push('mihomo/pages/MihomoIndex'))
      }
      .padding(12)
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
