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
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';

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
  @State query: string = '';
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
      this.status = res.status === 0
        ? '读取代理组失败：内核未启动或控制器不可达'
        : `读取代理组失败：HTTP ${res.status}`;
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
    const rows = filterByCategory(this.groups, this.category);
    const query = this.query.trim().toLowerCase();
    if (query.length === 0) {
      return rows;
    }
    return rows.filter((row: ProxyGroupRow) => {
      if (row.name.toLowerCase().includes(query)) {
        return true;
      }
      for (let i = 0; i < row.nodes.length; i++) {
        if (row.nodes[i].toLowerCase().includes(query)) {
          return true;
        }
      }
      return false;
    });
  }

  private nodeLabel(row: ProxyGroupRow, node: string): string {
    const text: string = nodeDelayText(row, node);
    return text.length > 0 ? `${node} · ${text}` : node;
  }

  /** Design §5.2.3: ≤80 绿、≤150 蓝、≤300 橙、其余与超时红、未测灰。 */
  private delayColor(row: ProxyGroupRow, node: string): ResourceColor {
    const text: string = nodeDelayText(row, node);
    if (text.length === 0) {
      return $r('app.color.native_muted');
    }
    if (text.indexOf('ms') < 0) {
      return $r('app.color.native_error');
    }
    const ms: number = Number(text.replace('ms', ''));
    if (!Number.isFinite(ms)) {
      return $r('app.color.native_muted');
    }
    if (ms <= 80) {
      return $r('app.color.native_success');
    }
    if (ms <= 150) {
      return $r('app.color.native_primary');
    }
    if (ms <= 300) {
      return $r('app.color.native_warning');
    }
    return $r('app.color.native_error');
  }

  @Builder
  header() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text('策略').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text'))
        Text('策略组、节点与延迟测速').fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button('刷新').fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
        .fontColor($r('app.color.native_text'))
        .backgroundColor($r('app.color.native_surface'))
        .borderRadius(16)
        .border({ width: 1, color: $r('app.color.native_border') })
        .onClick(() => { void this.readGroups(); })
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  policyToolbar() {
    Row({ space: 8 }) {
      if (!this.embedded) {
        Text(`全局策略：${this.modeText}`).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Text('读取代理组').fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
        .fontColor($r('app.color.native_text'))
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .backgroundColor($r('app.color.native_track'))
        .onClick(() => { void this.readGroups(); })
      Text('按延迟排序').fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
        .fontColor($r('app.color.native_text'))
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .backgroundColor($r('app.color.native_track'))
        .onClick(() => this.sortGroups())
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  searchField() {
    TextInput({ placeholder: '搜索策略组或节点', text: this.query })
      .height(NativeUiTheme.SEARCH_HEIGHT)
      .borderRadius(NativeUiTheme.RADIUS_PILL)
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .placeholderColor($r('app.color.native_muted'))
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })
      .width('100%')
      .onChange((value: string) => {
        this.query = value;
      })
  }

  @Builder
  categoryChips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.categories, (item: string) => {
          Text(item)
            .fontSize(NativeUiTheme.BODY_MEDIUM)
            .height(34)
            .padding({ left: 16, right: 16 })
            .borderRadius(17)
            .fontColor(this.category === item ? Color.White : $r('app.color.native_text'))
            .backgroundColor(this.category === item ? this.accent : $r('app.color.native_surface'))
            .border({ width: 1, color: this.category === item ? this.accent : $r('app.color.native_border') })
            .onClick(() => this.selectCategory(item))
        }, (item: string) => `${item}-${this.category === item}`)
      }
      .width('100%')
      .padding({ left: 2, right: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  groupCard(row: ProxyGroupRow) {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(row.name).fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(row.now.length > 0 ? `当前 ${row.now}` : '未选择').fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text(`${row.nodes.length}`)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
        Text(row.type)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor($r('app.color.native_track'))
        Text(row.delay).fontSize(NativeUiTheme.BODY_MEDIUM).fontColor(this.accent)
        Button('测速').fontSize(NativeUiTheme.CAPTION).height(30)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.testDelay(row.name); })
        Button('整组').fontSize(NativeUiTheme.CAPTION).height(30)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.testGroupDelay(row.name); })
      }.width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(orderedNodes(row), (node: string) => {
          Text(this.nodeLabel(row, node))
            .fontSize(NativeUiTheme.CAPTION)
            .height(34)
            .padding({ left: 12, right: 12 })
            .margin({ right: 8, bottom: 8 })
            .borderRadius(17)
            .fontColor(row.now === node ? Color.White : this.delayColor(row, node))
            .backgroundColor(row.now === node ? this.accent : $r('app.color.native_track'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .onClick(() => { void this.selectNode(row.name, node); })
        }, (node: string) => `${row.name}-${node}-${nodeDelayText(row, node)}`)
      }.width('100%')
    }
    .padding(NativeUiTheme.CARD_PADDING)
    .width('100%')
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  content() {
    Column({ space: NativeUiTheme.SECTION_SPACE }) {
      if (!this.embedded) {
        this.header()
        this.searchField()
      }
      this.policyToolbar()
      this.categoryChips()
      Text(this.status).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
      if (this.embedded) {
        ForEach(this.visibleGroups(), (row: ProxyGroupRow) => {
          this.groupCard(row)
        }, (row: ProxyGroupRow) => `${row.name}#${this.revision}`)
      } else {
        Scroll() {
          Column({ space: NativeUiTheme.LIST_SPACE }) {
            if (this.visibleGroups().length === 0) {
              Column({ space: 8 }) {
                Text(this.groups.length === 0 ? '暂无策略组' : '无匹配策略组')
                  .fontSize(NativeUiTheme.BODY).fontColor($r('app.color.native_text'))
                Text(this.groups.length === 0 ? '启动内核后读取 /proxies；或在配置中导入订阅' : '换个关键词或分类试试')
                  .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
              }
              .width('100%')
              .padding(NativeUiTheme.CARD_PADDING)
              .borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface'))
            } else {
              ForEach(this.visibleGroups(), (row: ProxyGroupRow) => {
                this.groupCard(row)
              }, (row: ProxyGroupRow) => `${row.name}#${this.revision}`)
            }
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
      .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.native_background'))
    }
  }
}
