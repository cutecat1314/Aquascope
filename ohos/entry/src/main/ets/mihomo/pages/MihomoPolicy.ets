/**
 * 策略页（Loon 式）：策略组 + 节点选择 + 延迟测速 + 全局策略。
 *
 * 行的模型全部来自 ProxyGroupModel（/proxies 报文的纯函数解析），页面只负责
 * 发请求与渲染。`embedded` 让控制台页（MihomoIndex）复用同一份实现，代理组
 * 逻辑在工程里只保留这一处。
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { parseKernelConfigText } from '../config/ConfigPatch';
import {
  DELAY_TIMEOUT_TEXT,
  GROUP_CATEGORY_ALL,
  ProxyGroupRow,
  applyGroupDelays,
  applyGroupNow,
  applySelection,
  buildProxyGroups,
  delayTarget,
  filterByCategory,
  groupCategories,
  nodeDelayText,
  orderedNodes,
  setRowDelay,
  sortByDelay
} from '../data/ProxyGroupModel';

// Delay-test target and kernel-side timeout. The kernel needs an explicit URL for
// /proxies/{name}/delay (an empty one fails the request), and there is no persisted
// equivalent in the app config, so the pair stays a page constant.
const DELAY_TEST_URL: string = 'http://www.gstatic.com/generate_204';
const DELAY_TIMEOUT_MS: number = 5000;

function modeLabel(mode: string): string {
  if (mode === 'global') {
    return '全局代理';
  }
  if (mode === 'direct') {
    return '全局直连';
  }
  return '规则分流';
}

@Component
export struct MihomoPolicy {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @Prop embedded: boolean = false;
  @State groups: ProxyGroupRow[] = [];
  @State categories: string[] = [GROUP_CATEGORY_ALL];
  @State category: string = GROUP_CATEGORY_ALL;
  @State status: string = '';
  @State modeText: string = '-';
  // Bumped on every group mutation so ForEach keys change and rows re-render.
  @State revision: number = 0;
  private api: MihomoApi | null = null;

  aboutToAppear(): void {
    void this.readGroups();
  }

  private uiContext(): common.UIAbilityContext | null {
    const host = this.getUIContext().getHostContext();
    return host === undefined ? null : host as common.UIAbilityContext;
  }

  private async client(): Promise<MihomoApi | null> {
    if (this.api !== null) {
      return this.api;
    }
    const ctx = this.uiContext();
    if (ctx === null) {
      this.status = '页面上下文不可用（页面可能已销毁）';
      return null;
    }
    const secret = await loadControllerSecret(ctx);
    this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    return this.api;
  }

  private async readGroups(): Promise<void> {
    const api = await this.client();
    if (api === null) {
      return;
    }
    const res = await api.getProxies();
    if (!res.ok || res.data === undefined) {
      this.status = `读取代理组失败 ${res.status} ${res.error}`;
      return;
    }
    this.groups = buildProxyGroups(res.data.proxies);
    this.categories = groupCategories(this.groups);
    if (this.categories.indexOf(this.category) < 0) {
      // The chip vanished with the re-read (group renamed or removed); fall back
      // to the full list instead of showing an empty page behind a dead chip.
      this.category = GROUP_CATEGORY_ALL;
    }
    this.revision++;
    this.status = `共 ${this.groups.length} 个策略组`;
    await this.readMode(api);
  }

  /** 全局策略（mode）只读展示；切换在仪表页完成。 */
  private async readMode(api: MihomoApi): Promise<void> {
    const json = await api.getConfigsJson();
    if (!json.ok || json.data === undefined) {
      this.modeText = '-';
      return;
    }
    const parsed = parseKernelConfigText(json.data);
    if (!parsed.ok || parsed.values === undefined) {
      this.modeText = '-';
      return;
    }
    this.modeText = modeLabel(parsed.values.mode);
  }

  private async selectNode(group: string, node: string): Promise<void> {
    const api = this.api;
    if (api === null) {
      return;
    }
    const res = await api.selectProxy(group, node);
    if (!res.ok) {
      this.status = `切换失败 ${res.status} ${res.error}`;
      return;
    }
    this.groups = applySelection(this.groups, group, node);
    this.revision++;
    this.status = `已切换 ${group} → ${node}`;
  }

  private async testDelay(group: string): Promise<void> {
    const api = this.api;
    if (api === null) {
      return;
    }
    let row: ProxyGroupRow | undefined = undefined;
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].name === group) {
        row = this.groups[i];
      }
    }
    if (row === undefined) {
      return;
    }
    const target: string = delayTarget(row);
    if (target === '') {
      return;
    }
    this.status = `测速中 ${target}…`;
    const res = await api.getProxyDelay(target, DELAY_TEST_URL, DELAY_TIMEOUT_MS);
    const text: string = res.ok && res.data !== undefined ? `${res.data.delay}ms` : DELAY_TIMEOUT_TEXT;
    this.groups = setRowDelay(this.groups, group, text);
    this.revision++;
    this.status = `${target}: ${text}`;
  }

  /**
   * Whole-group delay test (GET /group/{g}/delay): the kernel tests every member
   * concurrently and answers only the members that answered, so a member missing
   * from the map timed out. A URLTest/Fallback group may re-select its member while
   * testing, so `now` is re-read afterwards instead of trusting the stale row.
   */
  private async testGroupDelay(group: string): Promise<void> {
    const api = this.api;
    if (api === null) {
      return;
    }
    let members: number = 0;
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].name === group) {
        members = this.groups[i].nodes.length;
      }
    }
    if (members === 0) {
      return;
    }
    this.status = `整组测速中 ${group}（${members} 个成员）…`;
    const res = await api.getGroupDelay(group, DELAY_TEST_URL, DELAY_TIMEOUT_MS);
    if (!res.ok || res.data === undefined) {
      if (res.status === 504) {
        // The kernel answers 504 when no member answered (GroupBase.URLTest).
        const none: Record<string, number> = {};
        this.groups = applyGroupDelays(this.groups, group, none);
        this.revision++;
        this.status = `${group}: 全部成员${DELAY_TIMEOUT_TEXT}`;
      } else {
        this.status = `整组测速失败 ${res.status} ${res.error}`;
      }
      return;
    }
    this.groups = applyGroupDelays(this.groups, group, res.data);
    const proxy = await api.getProxy(group);
    if (proxy.ok && proxy.data !== undefined && proxy.data.now !== undefined) {
      this.groups = applyGroupNow(this.groups, group, proxy.data.now);
    }
    this.revision++;
    this.status = this.groupDelaySummary(group, members);
  }

  private groupDelaySummary(group: string, members: number): string {
    for (let i = 0; i < this.groups.length; i++) {
      const row: ProxyGroupRow = this.groups[i];
      if (row.name !== group) {
        continue;
      }
      let timedOut: number = 0;
      for (let j = 0; j < row.nodes.length; j++) {
        if (nodeDelayText(row, row.nodes[j]) === DELAY_TIMEOUT_TEXT) {
          timedOut++;
        }
      }
      return `${group} 整组测速完成：${members} 个成员，${timedOut} 个${DELAY_TIMEOUT_TEXT}；当前 ${row.now}: ${row.delay}`;
    }
    return `${group} 整组测速完成`;
  }

  private sortGroups(): void {
    this.groups = sortByDelay(this.groups);
    this.revision++;
    this.status = '已按延迟排序';
  }

  /** Chips only filter the rows already loaded; they never re-read the kernel. */
  private selectCategory(next: string): void {
    this.category = next;
    this.status = `${next}：${filterByCategory(this.groups, next).length} 个策略组`;
  }

  private visibleGroups(): ProxyGroupRow[] {
    return filterByCategory(this.groups, this.category);
  }

  private nodeLabel(row: ProxyGroupRow, node: string): string {
    const text: string = nodeDelayText(row, node);
    return text.length > 0 ? `${node} · ${text}` : node;
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      Text('策略').fontSize(24).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.native_text'))
      Blank()
      Button('刷新').fontSize(12).height(30)
        .onClick(() => { void this.readGroups(); })
    }.width('100%')
  }

  @Builder
  policyToolbar() {
    Row({ space: 8 }) {
      if (!this.embedded) {
        Text(`全局策略：${this.modeText}`).fontSize(12)
          .fontColor($r('app.color.native_muted')).layoutWeight(1)
      }
      Button('读取代理组').fontSize(12).height(30)
        .onClick(() => { void this.readGroups(); })
      Button('按延迟排序').fontSize(12).height(30)
        .onClick(() => this.sortGroups())
    }.width('100%')
  }

  @Builder
  categoryChips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.categories, (item: string) => {
          Text(item)
            .fontSize(12)
            .height(28)
            .padding({ left: 14, right: 14 })
            .borderRadius(14)
            .fontColor(this.category === item ? Color.White : $r('app.color.native_text'))
            .backgroundColor(this.category === item ? this.accent : $r('app.color.native_surface'))
            .onClick(() => this.selectCategory(item))
        }, (item: string) => `${item}-${this.category === item}`)
      }
      .padding({ left: 2, right: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  groupCard(row: ProxyGroupRow) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text(row.name).fontSize(15).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(row.now.length > 0 ? `当前 ${row.now}` : '未选择').fontSize(12)
            .fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text(row.type)
          .fontSize(11)
          .fontColor($r('app.color.native_muted'))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .borderRadius(8)
          .backgroundColor($r('app.color.native_background'))
        Text(row.delay).fontSize(12).fontColor(this.accent)
        Button('测速').fontSize(11).height(28)
          .onClick(() => { void this.testDelay(row.name); })
        Button('整组').fontSize(11).height(28)
          .onClick(() => { void this.testGroupDelay(row.name); })
      }.width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(orderedNodes(row), (node: string) => {
          Button(this.nodeLabel(row, node))
            .fontSize(11)
            .height(28)
            .margin({ right: 6, bottom: 6 })
            .fontColor(Color.White)
            .backgroundColor(row.now === node ? this.accent : Color.Gray)
            .onClick(() => { void this.selectNode(row.name, node); })
        }, (node: string) => `${row.name}-${node}-${nodeDelayText(row, node)}`)
      }.width('100%')
    }
    .padding(10)
    .width('100%')
    .borderRadius(10)
    .backgroundColor($r('app.color.native_surface'))
  }

  @Builder
  content() {
    Column({ space: 10 }) {
      if (!this.embedded) {
        this.header()
      }
    this.policyToolbar()
      this.categoryChips()
      Text(this.status).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
      if (this.embedded) {
        ForEach(this.visibleGroups(), (row: ProxyGroupRow) => {
          this.groupCard(row)
        }, (row: ProxyGroupRow) => `${row.name}#${this.revision}`)
      } else {
        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.visibleGroups(), (row: ProxyGroupRow) => {
              this.groupCard(row)
            }, (row: ProxyGroupRow) => `${row.name}#${this.revision}`)
          }.width('100%')
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
      }
    }.width('100%')
  }

  build() {
    if (this.embedded) {
      this.content()
    } else {
      Column() {
        this.content()
      }
      .padding(12)
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.native_background'))
    }
  }
}
