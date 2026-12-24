/**
 * 策略页：策略组 + 节点选择 + 延迟测速 + 全局策略。
 *
 * 行的模型全部来自 ProxyGroupModel（/proxies 报文的纯函数解析），页面只负责
 * 发请求与渲染；代理组逻辑在工程里只保留这一处。
 */
import { common } from '@kit.AbilityKit';
import pasteboard from '@ohos.pasteboard';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager } from '../core/CoreManager';
import { DEFAULT_TEST_URL } from '../data/ProxyPrefsModel';
import { loadProxyPrefs } from '../data/ProxyPrefsStore';
import {
  DelayHistoryDetail,
  DelayRankRow,
  buildDelayHistoryRequest,
  buildDelayRankingRequest,
  parseDelayHistoryJson,
  parseDelayRankingJson
} from '../data/CoreToolboxModel';
import { ConfigUpdate, buildConfigPatch, parseKernelConfigText } from '../config/ConfigPatch';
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
import { AppLanguage, LANGUAGE_STORAGE_KEY, localize } from '../config/Appearance';

// Delay-test target and kernel-side timeout. The kernel needs an explicit URL for
// /proxies/{name}/delay (an empty one fails the request), and there is no persisted
// equivalent in the app config, so the pair stays a page constant.
const DELAY_TIMEOUT_MS: number = 5000;
const POLICY_MODES: string[] = ['rule', 'global', 'direct'];

function modeLabel(mode: string): string {
  if (mode === 'global') {
    return '全局代理';
  }
  if (mode === 'direct') {
    return '全局直连';
  }
  return '规则分流';
}

function modeChipLabel(mode: string, lang: AppLanguage): string {
  if (mode === 'global') {
    return localize(lang, '全局', 'Global');
  }
  if (mode === 'direct') {
    return localize(lang, '直连', 'Direct');
  }
  return localize(lang, '规则', 'Rule');
}

@Component
export struct MihomoPolicy {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink(LANGUAGE_STORAGE_KEY) lang: AppLanguage = 'zh-Hans';
  @State groups: ProxyGroupRow[] = [];
  @State categories: string[] = [GROUP_CATEGORY_ALL];
  @State category: string = GROUP_CATEGORY_ALL;
  @State query: string = '';
  @State status: string = '';
  @State mode: string = 'rule';
  @State modeText: string = '-';
  @State rankingSummary: string = '';
  @State refreshing: boolean = false;
  @State testing: boolean = false;
  @State hideTimeout: boolean = false;
  @State nodeOrderIdx: number = 0;
  @State collapsedGroups: string[] = [];
  @State batchProgress: number = 0;
  @State batchTotal: number = 0;
  // Bumped on every group mutation so ForEach keys change and rows re-render.
  @State revision: number = 0;
  private api: MihomoApi | null = null;
  private testUrl: string = DEFAULT_TEST_URL;
  private closeOnSwitch: boolean = true;

  aboutToAppear(): void {
    void this.loadPrefs();
    void this.readGroups();
  }

  private async loadPrefs(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const prefs = await loadProxyPrefs(ctx);
    this.testUrl = prefs.testUrl;
    this.closeOnSwitch = prefs.closeOnSwitch;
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

  /** 读取当前全局策略（mode），供策略页顶部模式切换芯片高亮。 */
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
    this.mode = parsed.values.mode;
    this.modeText = modeLabel(parsed.values.mode);
  }

  private async switchMode(next: string): Promise<void> {
    const api = await this.client();
    if (api === null) {
      return;
    }
    const updates: ConfigUpdate[] = [{ key: 'mode', value: next }];
    const patch = buildConfigPatch(updates);
    if (!patch.ok) {
      this.status = patch.reason;
      return;
    }
    const res = await api.patchConfigs(patch.body);
    if (!res.ok) {
      this.status = `切换模式失败：HTTP ${res.status}`;
      return;
    }
    this.mode = next;
    this.modeText = modeLabel(next);
    this.status = `已切换至${this.modeText}`;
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
    let closedNote = '';
    if (this.closeOnSwitch && CoreManager.getInstance().isInitialized()) {
      try {
        await CoreManager.getInstance().invokeAction('closeGroupConnections', group);
        closedNote = '（已断开旧连接）';
      } catch (_) {}
    }
    this.status = `已切换 ${group} → ${node}${closedNote}`;
  }

  private async closeGroupLinks(group: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.status = '内核未启动，无法断开组连接';
      return;
    }
    try {
      await core.invokeAction('closeGroupConnections', group);
      this.status = `已断开策略组 ${group} 的活跃连接`;
    } catch (err) {
      this.status = `断开组连接失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async checkGroupUdp(row: ProxyGroupRow): Promise<void> {
    const target = row.now.length > 0 ? row.now : row.name;
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.status = '内核未启动，无法检测 UDP 支持';
      return;
    }
    try {
      const raw = await core.invokeAction('checkDialerUDP', target);
      const supported = raw.trim() === 'true';
      this.status = `${target}：${supported ? '支持 UDP 转发' : '不支持 UDP 转发'}`;
    } catch (err) {
      this.status = `UDP 检测失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async loadStabilityRanking(row: ProxyGroupRow): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.status = '内核未启动，无法读取延迟稳定性排行';
      return;
    }
    try {
      const req = buildDelayRankingRequest(row.nodes, this.testUrl);
      const raw = await core.invokeAction('getDelayRanking', req);
      const ranked: DelayRankRow[] = parseDelayRankingJson(raw);
      if (ranked.length === 0) {
        this.rankingSummary = `${row.name}：暂无历史测速样本（请先测速数次）`;
      } else {
        const top = ranked.slice(0, 3)
          .map((r: DelayRankRow, idx: number) => `${idx + 1}.${r.name}(${r.score}分/${r.medianMs}ms/${r.successRatePct}%)`)
          .join('  ');
        this.rankingSummary = `${row.name} 稳定性 TOP：${top}`;
      }
      this.status = this.rankingSummary;
    } catch (err) {
      this.status = `读取稳定性排行失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async showCurrentNodeHistory(row: ProxyGroupRow): Promise<void> {
    const target = row.now.length > 0 ? row.now : row.name;
    await this.showNodeHistory(row, target);
  }

  private async showNodeHistory(row: ProxyGroupRow, target: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.status = '内核未启动，无法查询节点延迟历史';
      return;
    }
    try {
      const req = buildDelayHistoryRequest(target, this.testUrl, row.nodes);
      const raw = await core.invokeAction('getDelayHistory', req);
      const detail: DelayHistoryDetail = parseDelayHistoryJson(raw);
      const msg = detail.ok && (detail.samples > 0 || detail.tests > 0)
        ? `节点：${target}\n综合评分：${detail.score >= 0 ? detail.score : '-'} 分${detail.rank > 0 ? `（组内第 ${detail.rank}/${detail.rankTotal}）` : ''}\n中位延迟：${detail.medianMs} ms · 抖动：${detail.swingMs} ms\n可用率：${detail.availabilityPct}% · 尖峰率：${detail.spikeRatePct}%\n累计测试：${detail.tests} 次 · 有效采样：${detail.samples} 条`
        : `节点「${target}」暂无足够历史测速样本，请先进行多次测速。`;
      this.getUIContext().getPromptAction().showDialog({
        title: '节点延迟稳定性报告',
        message: msg,
        buttons: [{ text: '关闭', color: '#4A6CF7' }]
      }).catch(() => {});
    } catch (err) {
      this.status = `查询延迟历史失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async testSingleNode(groupName: string, nodeName: string): Promise<void> {
    const api = this.api;
    if (api === null) {
      return;
    }
    this.status = `测速中 ${nodeName}…`;
    this.testing = true;
    const res = await api.getProxyDelay(nodeName, this.testUrl, DELAY_TIMEOUT_MS);
    this.testing = false;
    const delayMs = res.ok && res.data !== undefined ? res.data.delay : 0;
    const text = delayMs > 0 ? `${delayMs}ms` : DELAY_TIMEOUT_TEXT;
    const map: Record<string, number> = {};
    if (delayMs > 0) {
      map[nodeName] = delayMs;
      this.groups = applyGroupDelays(this.groups, groupName, map);
    }
    this.revision++;
    this.status = `${nodeName}: ${text}`;
    try {
      this.getUIContext().getPromptAction().showToast({ message: `${nodeName}: ${text}`, duration: 1500 });
    } catch (_) {}
  }

  private async checkNodeUdp(nodeName: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.status = '内核未启动，无法检测 UDP 支持';
      return;
    }
    try {
      const raw = await core.invokeAction('checkDialerUDP', nodeName);
      const supported = raw.trim() === 'true';
      const msg = `${nodeName}：${supported ? '支持 UDP 转发' : '不支持 UDP 转发'}`;
      this.status = msg;
      try {
        this.getUIContext().getPromptAction().showToast({ message: msg, duration: 1800 });
      } catch (_) {}
    } catch (err) {
      this.status = `UDP 检测失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async copyNodeName(nodeName: string): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, nodeName);
      await pasteboard.getSystemPasteboard().setData(data);
      this.getUIContext().getPromptAction().showToast({ message: `已复制节点名 ${nodeName}`, duration: 1500 });
    } catch (_) {}
  }

  private openNodeActionMenu(row: ProxyGroupRow, node: string): void {
    this.getUIContext().getPromptAction().showActionMenu({
      title: node,
      buttons: [
        { text: '单节点测速', color: '#4A6CF7' },
        { text: '延迟稳定性报告', color: '#333333' },
        { text: '检测 UDP 转发', color: '#333333' },
        { text: '复制节点名称', color: '#333333' }
      ]
    }).then((resp) => {
      if (resp.index === 0) {
        void this.testSingleNode(row.name, node);
      } else if (resp.index === 1) {
        void this.showNodeHistory(row, node);
      } else if (resp.index === 2) {
        void this.checkNodeUdp(node);
      } else if (resp.index === 3) {
        void this.copyNodeName(node);
      }
    }).catch(() => {});
  }

  private async testAllVisibleGroups(): Promise<void> {
    const rows = this.visibleGroups();
    if (rows.length === 0 || this.testing) {
      return;
    }
    this.batchTotal = rows.length;
    this.batchProgress = 0;
    for (let i = 0; i < rows.length; i++) {
      await this.testGroupDelay(rows[i].name);
      this.batchProgress = i + 1;
    }
    this.batchTotal = 0;
    this.status = `全部 ${rows.length} 个策略组测速完成`;
  }

  private filteredNodes(row: ProxyGroupRow): string[] {
    let list = this.nodeOrderIdx === 1
      ? orderedNodes(row)
      : (this.nodeOrderIdx === 2
        ? row.nodes.slice().sort((a: string, b: string) => a.localeCompare(b))
        : row.nodes.slice());
    if (!this.hideTimeout) {
      return list;
    }
    return list.filter((node: string) => node === row.now || nodeDelayText(row, node) !== DELAY_TIMEOUT_TEXT);
  }

  private nodeOrderLabel(idx: number): string {
    if (idx === 1) return localize(this.lang, '延迟升序', 'By Delay');
    if (idx === 2) return localize(this.lang, '名称排序', 'By Name');
    return localize(this.lang, '默认顺序', 'Default');
  }

  private isGroupCollapsed(name: string): boolean {
    return this.collapsedGroups.indexOf(name) >= 0;
  }

  private toggleGroupCollapsed(name: string): void {
    if (this.isGroupCollapsed(name)) {
      this.collapsedGroups = this.collapsedGroups.filter((g: string) => g !== name);
    } else {
      this.collapsedGroups = this.collapsedGroups.concat([name]);
    }
    this.revision++;
  }

  private toggleAllCollapsed(): void {
    const visible = this.visibleGroups();
    if (this.collapsedGroups.length >= visible.length && visible.length > 0) {
      this.collapsedGroups = [];
    } else {
      this.collapsedGroups = visible.map((r: ProxyGroupRow) => r.name);
    }
    this.revision++;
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
    this.testing = true;
    const res = await api.getProxyDelay(target, this.testUrl, DELAY_TIMEOUT_MS);
    this.testing = false;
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
    this.testing = true;
    const res = await api.getGroupDelay(group, this.testUrl, DELAY_TIMEOUT_MS);
    this.testing = false;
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
        Text(localize(this.lang, '策略', 'Policy')).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text'))
        Text(localize(this.lang, '策略组、节点与延迟测速', 'Proxy groups, nodes & latency test')).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.testing) {
        LoadingProgress().width(22).height(22).color(this.accent)
      }
      Button(localize(this.lang, '刷新', 'Refresh'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.BODY_MEDIUM).height(32)
        .fontColor($r('app.color.native_text'))
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .onClick(() => { void this.readGroups(); })
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  policyToolbar() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        ForEach(POLICY_MODES, (item: string) => {
          Button(modeChipLabel(item, this.lang), { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.CAPTION)
            .height(32)
            .padding({ left: 12, right: 12 })
            .fontColor(this.mode === item ? Color.White : $r('app.color.native_text'))
            .backgroundColor(this.mode === item ? this.accent : $r('app.color.native_surface'))
            .border({ width: 1, color: this.mode === item ? this.accent : $r('app.color.native_border') })
            .onClick(() => { void this.switchMode(item); })
        }, (item: string) => `${item}-${this.mode}-${this.lang}`)
        Blank()
        Button(localize(this.lang, '全部测速', 'Test All'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(32)
          .fontColor(Color.White)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.accent)
          .enabled(!this.testing && this.groups.length > 0)
          .onClick(() => { void this.testAllVisibleGroups(); })
        Button(localize(this.lang, '按延迟排序', 'Sort'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(32)
          .fontColor($r('app.color.native_text'))
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => this.sortGroups())
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Select([
          { value: localize(this.lang, '默认顺序', 'Default') },
          { value: localize(this.lang, '延迟升序', 'By Delay') },
          { value: localize(this.lang, '名称排序', 'By Name') }
        ])
          .selected(this.nodeOrderIdx)
          .value(this.nodeOrderLabel(this.nodeOrderIdx))
          .font({ size: NativeUiTheme.CAPTION })
          .onSelect((idx: number) => { this.nodeOrderIdx = idx; this.revision++; })
        Button(this.collapsedGroups.length > 0 ? localize(this.lang, '展开全部', 'Expand') : localize(this.lang, '折叠全部', 'Collapse'), { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
          .onClick(() => this.toggleAllCollapsed())
        Blank()
        Text(localize(this.lang, '隐藏超时', 'Hide Timeout')).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
        Toggle({ type: ToggleType.Switch, isOn: this.hideTimeout })
          .selectedColor(this.accent)
          .onChange((isOn: boolean) => { this.hideTimeout = isOn; })
      }.width('100%').alignItems(VerticalAlign.Center)

      if (this.batchTotal > 0) {
        Progress({ value: this.batchProgress, total: this.batchTotal, type: ProgressType.Linear })
          .width('100%').color(this.accent)
      }
    }.width('100%')
  }

  @Builder
  searchField() {
    Search({ value: this.query, placeholder: localize(this.lang, '搜索策略组或节点', 'Search proxy groups or nodes') })
      .height(NativeUiTheme.SEARCH_HEIGHT)
      .backgroundColor($r('app.color.native_surface'))
      .placeholderColor($r('app.color.native_muted'))
      .textFont({ size: NativeUiTheme.BODY_MEDIUM })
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
          Button(item, { type: ButtonType.Capsule })
            .fontSize(NativeUiTheme.BODY_MEDIUM)
            .height(34)
            .padding({ left: 16, right: 16 })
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
          Text(row.now.length > 0 ? `${localize(this.lang, '当前', 'Now')} ${row.now}` : localize(this.lang, '未选择', 'Unselected')).fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontColor($r('app.color.native_muted')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick(() => this.toggleGroupCollapsed(row.name))
        Text(`${row.nodes.length}`)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
        Button(this.isGroupCollapsed(row.name) ? '展开' : '收起', { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.MICRO).height(26).padding({ left: 8, right: 8 })
          .fontColor($r('app.color.native_muted')).backgroundColor($r('app.color.native_track'))
          .onClick(() => this.toggleGroupCollapsed(row.name))
        Text(row.type)
          .fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(10)
          .backgroundColor($r('app.color.native_track'))
        Text(row.delay).fontSize(NativeUiTheme.BODY_MEDIUM).fontColor(this.accent)
        Button(localize(this.lang, '测速', 'Test'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(30)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.testDelay(row.name); })
        Button(localize(this.lang, '整组', 'All'), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(30)
          .fontColor($r('app.color.native_text'))
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.testGroupDelay(row.name); })
      }.width('100%')
      Row({ space: 6 }) {
        Button('UDP 检测', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
          .onClick(() => { void this.checkGroupUdp(row); })
        Button('延迟报告', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.showCurrentNodeHistory(row); })
        Button('稳定性排行', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.loadStabilityRanking(row); })
        Button('断开组连接', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26).padding({ left: 10, right: 10 })
          .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
          .onClick(() => { void this.closeGroupLinks(row.name); })
      }.width('100%')
      if (!this.isGroupCollapsed(row.name)) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.filteredNodes(row), (node: string) => {
            Button(this.nodeLabel(row, node), { type: ButtonType.Capsule })
              .fontSize(NativeUiTheme.CAPTION)
              .height(34)
              .padding({ left: 12, right: 12 })
              .margin({ right: 8, bottom: 8 })
              .fontColor(row.now === node ? Color.White : this.delayColor(row, node))
              .backgroundColor(row.now === node ? this.accent : $r('app.color.native_track'))
              .onClick(() => { void this.selectNode(row.name, node); })
              .gesture(
                LongPressGesture({ repeat: false, duration: 450 })
                  .onAction(() => { this.openNodeActionMenu(row, node); })
              )
          }, (node: string) => `${row.name}-${node}-${nodeDelayText(row, node)}-${row.now === node}`)
        }.width('100%')
      }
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
      this.header()
      this.searchField()
      this.policyToolbar()
      this.categoryChips()
      Text(this.status).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column({ space: NativeUiTheme.LIST_SPACE }) {
            if (this.visibleGroups().length === 0) {
              Column({ space: 8 }) {
                Text(this.groups.length === 0
                  ? localize(this.lang, '暂无策略组', 'No proxy groups')
                  : localize(this.lang, '无匹配策略组', 'No matching proxy groups'))
                  .fontSize(NativeUiTheme.BODY).fontColor($r('app.color.native_text'))
                Text(this.groups.length === 0
                  ? localize(this.lang, '启动内核后读取 /proxies；或在配置中导入订阅', 'Start kernel to load /proxies or import a subscription in Config')
                  : localize(this.lang, '换个关键词或分类试试', 'Try another keyword or category'))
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
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
      }
      .layoutWeight(1)
      .width('100%')
      .onRefreshing(() => {
        void this.readGroups().finally(() => {
          this.refreshing = false;
        });
      })
    }.width('100%')
  }

  build() {
    Column() {
      this.content()
    }
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
  }
}
