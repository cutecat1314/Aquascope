/**
 * mihomo kernel page.
 *
 * P0 part: pull the three read-only endpoints through the same client the later
 * phases use — it exists so a device test can show, in order, the kernel
 * version, the effective configs and the proxy list. Starting and stopping the
 * VPN is owned by VpnControl and exposed from the Dashboard and Requests tabs.
 *
 * P2 part: the schema-driven settings form. The page itself owns no field
 * knowledge: ConfigFormModel turns CONFIG_SCHEMA into rows, validates every edit
 * and produces the PATCH /configs body (ConfigPatch), which this page sends and
 * then re-reads. Adding a setting means adding a schema field, not editing here.
 */
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { MihomoApi, KernelVersion } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { ConfigFormModel, ConfigRow } from '../config/ConfigFormModel';
import { parseKernelConfigText } from '../config/ConfigPatch';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import { fetchSubscriptionText, updateFromSubscription, SubscriptionOutcome } from '../data/Subscription';
import { applyConfigText, ReloadAttempt } from '../config/ConfigReload';
import { HotReload, loadHotReload } from '../config/HotReload';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { moduleDir } from '../data/ModuleStore';
import { ModuleRuleApplyResult, applyModuleRules, describeModuleRuleApply } from '../data/ModuleRuleApply';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyReport } from '../data/LegacyRules';
import { parseNameservers, setNameservers } from '../config/YamlDns';
import { buildRuleRows, ruleDisableBody, setRuleDisabled, RuleRow } from '../data/RuleListModel';
import { MITM_PORT, isMitmListenerUp } from '../data/MitmApi';
import {
  MitmRestorePlan,
  MitmRestoreResult,
  MitmRunningProxy,
  MitmRunningRule,
  describeMitmPlan,
  describeMitmRestore,
  mitmRestorePlan,
  restoreMitmRoutes
} from '../data/MitmRestore';
import { MihomoPolicy } from './MihomoPolicy';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { NativeSystemBars } from '../../nativeui/NativeSystemBars';
import {
  AppearanceMode,
  applyAppearanceMode,
  appearanceLabel,
  applyReduceMotion,
  loadAppearanceMode,
  loadReduceMotion,
  saveAppearanceMode,
  saveReduceMotion
} from '../config/Appearance';
const STAGES_KEY = 'p0-stages';
const APPEARANCE_MODES: AppearanceMode[] = ['system', 'light', 'dark'];

@Entry
@Component
struct MihomoIndex {
  @State focus: string = '';
  @State status: string = 'idle';
  @State detail: string = '';
  @State versionText: string = '-';
  @State configsText: string = '-';
  @State proxiesText: string = '-';
  @State stagesText: string = '-';
  @State settingsRows: ConfigRow[] = [];
  @State settingsStatus: string = '';
  @State subUrl: string = '';
  @State subStatus: string = '';
  @State rules: RuleRow[] = [];
  @State ruleStatus: string = '';
  @State dnsServers: string = '';
  @State dnsStatus: string = '';
  @State appearanceMode: AppearanceMode = 'system';
  @State reduceMotion: boolean = false;

  private form: ConfigFormModel | null = null;
  private api: MihomoApi | null = null;

  private uiContext(): common.UIAbilityContext | null {
    const host = this.getUIContext().getHostContext();
    return host === undefined ? null : host as common.UIAbilityContext;
  }

  /**
   * 「配置」页用路由参数 `focus` 打开单个分区（settings / subscription / rules /
   * dns）；没有参数时是完整控制台。被打开的分区直接读一次内核，省掉一次点击。
   */
  aboutToAppear(): void {
    const raw: Object | undefined = this.getUIContext().getRouter().getParams();
    if (raw !== undefined && raw !== null) {
      const params = raw as Record<string, Object>;
      const focus = params['focus'];
      if (typeof focus === 'string') {
        this.focus = focus;
      }
    }
    if (this.focus === 'settings') {
      void this.readSettings();
    } else if (this.focus === 'rules') {
      void this.readRules();
    } else if (this.focus === 'dns') {
      void this.readDns();
    }
    void this.loadAppearance();
  }

  private showSection(name: string): boolean {
    return this.focus.length === 0 || this.focus === name;
  }

  private async loadAppearance(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    this.appearanceMode = await loadAppearanceMode(ctx);
    this.reduceMotion = await loadReduceMotion(ctx);
    applyReduceMotion(this.reduceMotion);
  }

  private chooseAppearance(mode: AppearanceMode): void {
    this.appearanceMode = mode;
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    // Persist before switching: forcing a color mode rebuilds the page, and the
    // rebuilt page reads the stored value in aboutToAppear.
    saveAppearanceMode(ctx, mode).then(() => {
      applyAppearanceMode(ctx, mode);
      NativeSystemBars.sync();
    }).catch(() => {});
  }

  /** Reduce-motion is applied live; no page rebuild is needed for it. */
  private chooseReduceMotion(value: boolean): void {
    this.reduceMotion = value;
    applyReduceMotion(value);
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    saveReduceMotion(ctx, value).catch(() => {});
  }

  private focusTitle(): string {
    if (this.focus === 'settings') {
      return '常用设置';
    }
    if (this.focus === 'subscription') {
      return '订阅导入 / 更新';
    }
    if (this.focus === 'rules') {
      return '规则列表';
    }
    if (this.focus === 'dns') {
      return 'DNS nameserver';
    }
    return 'mihomo 内核';
  }

  private async readEndpoints(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.detail = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const secret = await loadControllerSecret(ctx);
    const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    this.api = api;

    const version = await api.getVersion();
    if (version.ok && version.data !== undefined) {
      const info: KernelVersion = version.data;
      this.versionText = `${info.version} (meta=${info.meta})`;
    } else {
      this.versionText = this.describeError(version.status);
    }

    const configs = await api.getConfigs();
    // ArkTS forbids reading `configs.data['mixed-port']` by index, and the keys the
    // controller actually returns do contain hyphens, so this line shows the body.
    this.configsText = configs.ok && configs.data !== undefined
      ? JSON.stringify(configs.data)
      : this.describeError(configs.status);

    const proxies = await api.getProxies();
    this.proxiesText = proxies.ok && proxies.data !== undefined
      ? `${Object.keys(proxies.data.proxies).length} nodes`
      : this.describeError(proxies.status);

    const stages = await api.getStorage(STAGES_KEY);
    this.stagesText = stages.ok && stages.data !== undefined
      ? JSON.stringify(stages.data)
      : this.describeError(stages.status);
  }

  private async readSettings(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.settingsStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const json = await this.api.getConfigsJson();
    if (!json.ok || json.data === undefined) {
      this.settingsStatus = `读取配置失败：${this.describeError(json.status)}`;
      return;
    }
    const parsed = parseKernelConfigText(json.data);
    if (!parsed.ok || parsed.values === undefined) {
      this.settingsStatus = parsed.reason;
      return;
    }
    this.form = new ConfigFormModel(parsed.values);
    this.settingsRows = this.form.rows();
    this.settingsStatus = '已读取内核当前配置';
  }

  private editSetting(key: string, value: string): void {
    if (this.form === null) {
      return;
    }
    this.settingsStatus = this.form.setValue(key, value);
    this.settingsRows = this.form.rows();
  }

  private async saveSettings(): Promise<void> {
    if (this.form === null || this.api === null) {
      this.settingsStatus = '先读取内核当前配置';
      return;
    }
    const patch = this.form.buildPatch();
    if (!patch.ok) {
      this.settingsStatus = patch.reason;
      return;
    }
    this.settingsStatus = '保存中…';
    const saved = await this.api.patchConfigs(patch.body);
    if (!saved.ok) {
      this.settingsStatus = `保存失败：${this.describeError(saved.status)}`;
      return;
    }
    const json = await this.api.getConfigsJson();
    if (json.ok && json.data !== undefined) {
      const parsed = parseKernelConfigText(json.data);
      if (parsed.ok && parsed.values !== undefined) {
        this.form.reload(parsed.values);
        this.settingsRows = this.form.rows();
      }
    }
    this.settingsStatus = '已生效（PATCH /configs）';
  }

  private resetSettings(): void {
    if (this.form === null) {
      return;
    }
    this.form.reset();
    this.settingsRows = this.form.rows();
    this.settingsStatus = '已还原为读取时的值';
  }

  /**
   * Subscription import/update: fetch the URL, let ConfigReload write a candidate and
   * ask the kernel to reload it (PUT /configs {path}). The main config is only
   * replaced after the kernel accepted the file, and the previous file is kept as
   * config.previous.yaml, so a bad subscription cannot break a restart. When the
   * main config carries device-only runtime information (tun block / placeholders)
   * only the traffic sections of the subscription are spliced in (SubscriptionMerge),
   * so an update neither closes the TUN nor drops the placeholders a restart renders.
   */
  private async updateSubscription(): Promise<void> {
    const url: string = this.subUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      this.subStatus = '请输入 http(s) 订阅链接';
      return;
    }
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api: MihomoApi = this.api;
    const home: string = kernelHomeDir(ctx.filesDir);
    const hot: HotReload = await loadHotReload(ctx);
    const hotOptions = hot.ok ? hot.options : undefined;
    // A subscription replaces `proxies` and `rules`, so the MITM routes the VPN
    // extension injected at start disappear from the running configuration. Snapshot
    // what is running now: only that is written back after the update (MitmRestore).
    const plan: MitmRestorePlan = await this.runningMitmPlan(api);
    const reload = async (candidate: string): Promise<ReloadAttempt> => {
      const reloaded = await api.reloadConfig(candidate);
      return { ok: reloaded.ok, status: reloaded.status, error: reloaded.error };
    };
    this.subStatus = '拉取订阅中…';
    const outcome: SubscriptionOutcome = await updateFromSubscription(fetchSubscriptionText,
      new DeviceReloadIo(), home, MAIN_CONFIG_FILE, url, reload, hotOptions);
    if (!outcome.ok) {
      this.subStatus = `更新失败 ${outcome.status} ${outcome.error}` +
        (hot.ok ? '' : `（${hot.reason}）`);
      return;
    }
    // A subscription replaces the rules section, so the module rules of the enabled
    // modules have to be merged back; the kernel validates the merged candidate.
    const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), ctx.filesDir);
    const ruleSync: ModuleRuleApplyResult = await applyModuleRules(new DeviceModuleIo(),
      moduleDir(ctx.filesDir), new DeviceReloadIo(), home, MAIN_CONFIG_FILE, reload, hotOptions,
      legacy.ok ? legacy.sources : null);
    // Same for the MITM routes: the listener in the extension process is still up,
    // only the configuration stopped pointing at it.
    let mitmNote: string = describeMitmPlan(plan);
    if (plan.restore) {
      const restored: MitmRestoreResult = await restoreMitmRoutes(new DeviceReloadIo(), home,
        MAIN_CONFIG_FILE, plan.hosts, MITM_PORT, reload, hotOptions);
      mitmNote = describeMitmRestore(restored);
    }
    const mergeNote: string = outcome.merged ? '；已合并导入（保留本机 tun/端口/DNS）' : '';
    const captureNote: string = mitmNote.length > 0 ? `；${mitmNote}` : '';
    this.subStatus = (outcome.promoted
      ? `已更新并热加载（${outcome.bytes} 字节）${mergeNote}`
      : `已热加载，但写入持久配置失败：${outcome.error}${mergeNote}`) +
      `；${describeModuleRuleApply(ruleSync)}${captureNote}`;
    await this.readSettings();
  }

  /**
   * What the kernel is running right now, reduced to what MitmRestore needs: the
   * rules and proxies of the running configuration plus a loopback connect probe
   * (the listener may live in the VPN extension process, which this page cannot ask).
   */
  private async runningMitmPlan(api: MihomoApi): Promise<MitmRestorePlan> {
    const rules: MitmRunningRule[] = [];
    const proxies: MitmRunningProxy[] = [];
    const runningRules = await api.getRules();
    if (runningRules.ok && runningRules.data !== undefined) {
      for (let i = 0; i < runningRules.data.rules.length; i++) {
        const rule = runningRules.data.rules[i];
        const item: MitmRunningRule = { type: rule.type, payload: rule.payload, proxy: rule.proxy };
        rules.push(item);
      }
    }
    const runningProxies = await api.getProxies();
    if (runningProxies.ok && runningProxies.data !== undefined) {
      const names: string[] = Object.keys(runningProxies.data.proxies);
      for (let i = 0; i < names.length; i++) {
        const proxyNode = runningProxies.data.proxies[names[i]];
        const item: MitmRunningProxy = { name: names[i], type: proxyNode.type };
        proxies.push(item);
      }
    }
    const listenerUp: boolean = await isMitmListenerUp(MITM_PORT);
    return mitmRestorePlan(rules, proxies, listenerUp);
  }

  private async readRules(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.ruleStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const res = await this.api.getRules();
    if (!res.ok || res.data === undefined) {
      this.ruleStatus = `读取规则失败：${this.describeError(res.status)}`;
      return;
    }
    this.rules = buildRuleRows(res.data.rules, 50);
    this.ruleStatus = `显示前 ${this.rules.length} / ${res.data.rules.length} 条规则`;
  }

  private async toggleRule(index: number, disabled: boolean): Promise<void> {
    if (this.api === null) {
      return;
    }
    const res = await this.api.patchRulesDisabled(ruleDisableBody(index, disabled));
    if (!res.ok) {
      this.ruleStatus = `切换失败：${this.describeError(res.status)}`;
      return;
    }
    this.rules = setRuleDisabled(this.rules, index, disabled);
    this.ruleStatus = `规则 #${index} ${disabled ? '已禁用' : '已启用'}`;
  }

  private async readDns(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.dnsStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const home: string = kernelHomeDir(ctx.filesDir);
    const mainPath: string = `${home}/${MAIN_CONFIG_FILE}`;
    try {
      const io = new DeviceReloadIo();
      const servers: string[] = parseNameservers(io.readText(mainPath));
      this.dnsServers = servers.join(', ');
      this.dnsStatus = servers.length > 0 ? `当前 ${servers.length} 个 nameserver` : '未找到 nameserver 列表';
    } catch (err) {
      const message: string = err instanceof Error ? err.message : String(err);
      this.dnsStatus = `读取失败：${message}（先启动内核以生成配置文件）`;
    }
  }

  private async saveDns(): Promise<void> {
    const api = this.api;
    if (api === null) {
      this.dnsStatus = '先读取内核配置以初始化客户端';
      return;
    }
    const ctx = this.uiContext();
    if (ctx === null) {
      this.dnsStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const home: string = kernelHomeDir(ctx.filesDir);
    const mainPath: string = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current: string = '';
    try {
      current = io.readText(mainPath);
    } catch (err) {
      this.dnsStatus = '读取失败：先启动内核生成配置文件';
      return;
    }
    const parts: string[] = this.dnsServers.split(',');
    const servers: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const server: string = parts[i].trim();
      if (server !== '') {
        servers.push(server);
      }
    }
    let next: string = '';
    try {
      next = setNameservers(current, servers);
    } catch (err) {
      this.dnsStatus = err instanceof Error ? err.message : String(err);
      return;
    }
    this.dnsStatus = '热加载中…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, next, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.dnsStatus = `失败 ${outcome.status} ${outcome.error}` + (hot.ok ? '' : `（${hot.reason}）`);
      return;
    }
    this.dnsStatus = outcome.promoted ? 'DNS 已保存并生效' : `已生效但写盘失败：${outcome.error}`;
  }

  private statusLabel(): string {
    if (this.status === 'idle') {
      return '空闲';
    }
    if (this.status === 'starting') {
      return '启动中';
    }
    if (this.status === 'vpn extension started') {
      return '扩展已启动';
    }
    if (this.status === 'start failed') {
      return '启动失败';
    }
    if (this.status === 'stopped') {
      return '已停止';
    }
    if (this.status === 'stop failed') {
      return '停止失败';
    }
    return this.status;
  }

  private describeError(status: number): string {
    if (status === 0) {
      return '内核未启动或控制器不可达';
    }
    return `HTTP ${status}`;
  }

  @Builder
  pageHeader() {
    Row({ space: 10 }) {
      Button('‹')
        .fontSize(26)
        .fontColor($r('app.color.native_text'))
        .width(40)
        .height(40)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .onClick(() => { this.getUIContext().getRouter().back(); })
      Column({ space: 2 }) {
        Text(this.focusTitle()).fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('启动、配置与扩展').fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Center).margin({ bottom: 10 })
  }

  @Builder
  sectionTitle(title: string) {
    Text(title).fontSize(NativeUiTheme.TITLE).fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.native_text')).width('100%').margin({ top: 8 })
  }

  @Builder
  chip(label: string, primary: boolean, action: () => void) {
    Text(label)
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .height(40)
      .padding({ left: 18, right: 18 })
      .borderRadius(20)
      .fontColor(primary ? Color.White : $r('app.color.native_text'))
      .backgroundColor(primary ? $r('app.color.native_primary') : $r('app.color.native_track'))
      .onClick(action)
  }

  @Builder
  consoleCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('内核状态').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        Text(this.statusLabel()).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(10)
          .backgroundColor($r('app.color.native_track'))
      }.width('100%').alignItems(VerticalAlign.Center)
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        this.chip('读取端点', false, () => { void this.readEndpoints(); })
        this.chip('实时连接', false, () => {
          NativeUiStore.switchTab('requests');
          this.getUIContext().getRouter().back();
        })
        this.chip('MITM 状态', false, () => {
          this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoMitm' }).catch(() => {});
        })
        this.chip('脚本', false, () => {
          this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoScripts' }).catch(() => {});
        })
        this.chip('插件包', false, () => {
          this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoModules' }).catch(() => {});
        })
      }.width('100%')
      Column({ space: 4 }) {
        Text(`/version ${this.versionText}`).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).maxLines(2)
        Text(`/configs ${this.configsText}`).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).maxLines(2)
        Text(`/proxies ${this.proxiesText}`).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).maxLines(2)
        Text(`/storage/p0-stages ${this.stagesText}`).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).maxLines(2)
      }.width('100%').alignItems(HorizontalAlign.Start)
      Text('控制器密钥保存在应用偏好中，不在此展示').fontSize(NativeUiTheme.MICRO)
        .fontColor($r('app.color.native_muted'))
      if (this.detail.length > 0) {
        Text(this.detail).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_error'))
      }
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  settingRow(row: ConfigRow) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(row.title).fontSize(NativeUiTheme.BODY_MEDIUM)
          .fontColor($r('app.color.native_text')).width('38%')
        if (row.type === 'boolean') {
          Toggle({ type: ToggleType.Switch, isOn: row.value === 'true' })
            .selectedColor($r('app.color.native_primary'))
            .onChange((isOn: boolean) => this.editSetting(row.key, isOn ? 'true' : 'false'))
        } else if (row.type === 'enum') {
          Row({ space: 6 }) {
            ForEach(row.options, (option: string) => {
              Text(option)
                .fontSize(NativeUiTheme.CAPTION)
                .height(30)
                .padding({ left: 12, right: 12 })
                .borderRadius(15)
                .fontColor(row.value === option ? Color.White : $r('app.color.native_text'))
                .backgroundColor(row.value === option
                  ? $r('app.color.native_primary') : $r('app.color.native_track'))
                .onClick(() => this.editSetting(row.key, option))
            }, (option: string) => `${row.key}-${option}`)
          }
        } else {
          TextInput({ text: row.value })
            .fontSize(NativeUiTheme.BODY_MEDIUM)
            .height(40)
            .borderRadius(12)
            .backgroundColor($r('app.color.native_track'))
            .layoutWeight(1)
            .enabled(row.apply === 'patch')
            .onChange((text: string) => this.editSetting(row.key, text))
        }
      }.width('100%').alignItems(VerticalAlign.Center)
      if (row.error.length > 0) {
        Text(row.error).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_error'))
      }
      if (row.apply !== 'patch') {
        Text('该字段需要整份配置重载，暂不支持在此直接修改')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
      }
    }.width('100%')
  }

  @Builder
  ruleRow(row: RuleRow) {
    Row({ space: 8 }) {
      Text(`#${row.index} ${row.type}`).fontSize(NativeUiTheme.CAPTION)
        .fontColor($r('app.color.native_muted')).width('30%').maxLines(1)
      Text(row.payload).fontSize(NativeUiTheme.MICRO)
        .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(row.proxy).fontSize(NativeUiTheme.MICRO)
        .fontColor($r('app.color.native_muted')).width('18%').maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Toggle({ type: ToggleType.Switch, isOn: !row.disabled })
        .selectedColor($r('app.color.native_primary'))
        .onChange((isOn: boolean) => { void this.toggleRule(row.index, !isOn); })
    }.width('100%').padding({ top: 3, bottom: 3 }).alignItems(VerticalAlign.Center)
  }

  @Builder
  settingsCard() {
    Column({ space: 14 }) {
      ForEach(this.settingsRows, (row: ConfigRow) => {
        this.settingRow(row)
      }, (row: ConfigRow) => row.key)
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  @Builder
  rulesCard() {
    Column({ space: 6 }) {
      ForEach(this.rules, (row: RuleRow) => {
        this.ruleRow(row)
      }, (row: RuleRow) => `rule-${row.index}`)
    }
    .width('100%')
    .padding(NativeUiTheme.CARD_PADDING)
    .borderRadius(NativeUiTheme.CARD_RADIUS)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  build() {
    // The hub scrolls: the rules and DNS sections sit below the phone's fold.
    Column() {
      this.pageHeader()
      List() {
        ListItem() {
          Column({ space: NativeUiTheme.SECTION_SPACE }) {
          if (this.focus.length === 0) {
            this.consoleCard()
          }

          if (this.showSection('settings')) {
            if (this.focus.length === 0) {
              this.sectionTitle('常用设置')
            }
            Column({ space: 8 }) {
              Text('外观').fontSize(NativeUiTheme.BODY_MEDIUM)
                .fontColor($r('app.color.native_text')).width('100%')
              Row({ space: 8 }) {
                // Inline (not @Builder chip): a builder's value parameters do
                // not re-render when @State appearanceMode changes after the
                // async preference load, so the highlight would stick at 跟随系统.
                ForEach(APPEARANCE_MODES, (mode: AppearanceMode) => {
                  Text(appearanceLabel(mode))
                    .fontSize(NativeUiTheme.BODY_MEDIUM)
                    .height(40)
                    .padding({ left: 18, right: 18 })
                    .borderRadius(20)
                    .fontColor(this.appearanceMode === mode ? Color.White : $r('app.color.native_text'))
                    .backgroundColor(this.appearanceMode === mode ?
                      $r('app.color.native_primary') : $r('app.color.native_track'))
                    .onClick(() => this.chooseAppearance(mode))
                }, (mode: AppearanceMode) => mode)
              }.width('100%')
              Text('切换后立即生效；选择保存在 preferences，冷启动继续沿用。')
                .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text($r('app.string.native_motion_reduce')).fontSize(NativeUiTheme.BODY_MEDIUM)
                    .fontColor($r('app.color.native_text')).width('100%')
                  Text($r('app.string.native_motion_reduce_desc'))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.reduceMotion })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => this.chooseReduceMotion(isOn))
              }.width('100%').alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .padding(14)
            .borderRadius(16)
            .backgroundColor($r('app.color.native_surface'))
            .border({ width: 1, color: $r('app.color.native_border') })
            Row({ space: 8 }) {
              this.chip('读取内核设置', true, () => { void this.readSettings(); })
              this.chip('保存设置', false, () => { void this.saveSettings(); })
              this.chip('还原', false, () => this.resetSettings())
            }.width('100%')
            Text(this.settingsStatus).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted')).width('100%')
            if (this.settingsRows.length > 0) {
              this.settingsCard()
            } else {
              Text('点击「读取内核设置」后显示可编辑字段')
                .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
            }
          }

          if (this.showSection('subscription')) {
            if (this.focus.length === 0) {
              this.sectionTitle('订阅导入 / 更新')
            }
            TextInput({ text: this.subUrl, placeholder: 'https://…（Clash YAML 订阅）' })
              .fontSize(NativeUiTheme.BODY_MEDIUM)
              .height(NativeUiTheme.SEARCH_HEIGHT)
              .borderRadius(NativeUiTheme.RADIUS_PILL)
              .backgroundColor($r('app.color.native_surface'))
              .border({ width: 1, color: $r('app.color.native_border') })
              .onChange((text: string) => { this.subUrl = text; })
            Row() {
              this.chip('更新订阅', true, () => { void this.updateSubscription(); })
            }.width('100%')
            Text(this.subStatus).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted')).width('100%')
          }

          if (this.focus.length === 0) {
            this.sectionTitle('代理组与节点')
            MihomoPolicy({ embedded: true })
          }

          if (this.showSection('rules')) {
            if (this.focus.length === 0) {
              this.sectionTitle('规则列表与临时禁用')
            }
            Row({ space: 8 }) {
              this.chip('读取规则', true, () => { void this.readRules(); })
            }.width('100%')
            Text(this.ruleStatus).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted')).width('100%')
            if (this.rules.length > 0) {
              this.rulesCard()
            }
          }

          if (this.showSection('dns')) {
            if (this.focus.length === 0) {
              this.sectionTitle('DNS nameserver')
            }
            Row({ space: 8 }) {
              this.chip('读取 DNS', true, () => { void this.readDns(); })
              this.chip('保存 DNS', false, () => { void this.saveDns(); })
            }.width('100%')
            Text(this.dnsStatus).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.dnsServers, placeholder: '223.5.5.5, 119.29.29.29' })
              .fontSize(NativeUiTheme.BODY_MEDIUM)
              .height(NativeUiTheme.SEARCH_HEIGHT)
              .borderRadius(NativeUiTheme.RADIUS_PILL)
              .backgroundColor($r('app.color.native_surface'))
              .border({ width: 1, color: $r('app.color.native_border') })
              .onChange((text: string) => { this.dnsServers = text; })
          }
          }.width('100%').padding({ bottom: 24 })
        }
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .backgroundColor($r('app.color.native_background'))
  }
}
