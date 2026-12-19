/**
 * mihomo kernel page.
 *
 * P0 part: start/stop the VPN extension, then pull the three read-only endpoints
 * through the same client the later phases use — it exists so a device test can
 * show, in order, the kernel version, the effective configs and the proxy list.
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
import { requestMihomo } from '../core/MihomoSession';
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
import { MITM_PORT, isMitmListenerUp, proxyStatus, stopProxy } from '../data/MitmApi';
import { releaseBeforeVpnStart } from '../data/MitmOwnership';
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
const STAGES_KEY = 'p0-stages';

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
  }

  private showSection(name: string): boolean {
    return this.focus.length === 0 || this.focus === name;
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
    return 'mihomo kernel - P0 smoke test';
  }

  private async startVpn(): Promise<void> {
    this.status = 'starting';
    try {
      const ctx = this.uiContext();
      if (ctx === null) {
        this.status = 'start failed';
        this.detail = '页面上下文不可用（页面可能已销毁）';
        return;
      }
      // The VPN extension binds the same MITM port. A listener left over in this
      // process would make its start fail and it would inject no rule at all
      // (KNOWN-ISSUES K22), so the page gives the port back first.
      const own = proxyStatus();
      let released = '';
      if (releaseBeforeVpnStart(own !== null && own.running)) {
        const stopped = stopProxy();
        released = stopped.ok
          ? '；已释放页面 MITM 代理端口'
          : `；页面 MITM 代理停止失败：${stopped.error}`;
      }
      await requestMihomo(ctx, true);
      // 脚本页据此触发 `event vpn-start`（进程内 goja，无 ArkWeb）。
      AppStorage.setOrCreate<boolean>('mihomoTunnelActive', true);
      this.status = 'vpn extension started';
      this.detail = 'kernel readiness is reported by the extension in hilog' + released;
    } catch (err) {
      this.status = 'start failed';
      this.detail = err instanceof Error ? err.message : JSON.stringify(err);
    }
  }

  private async stopVpn(): Promise<void> {
    try {
      const ctx = this.uiContext();
      if (ctx === null) {
        this.status = 'stop failed';
        this.detail = '页面上下文不可用（页面可能已销毁）';
        return;
      }
      await requestMihomo(ctx, false);
      AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
      this.status = 'stopped';
      this.detail = 'the extension stops the kernel in onDestroy';
    } catch (err) {
      this.status = 'stop failed';
      this.detail = err instanceof Error ? err.message : JSON.stringify(err);
    }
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
      this.versionText = `error ${version.status} ${version.error}`;
    }

    const configs = await api.getConfigs();
    // ArkTS forbids reading `configs.data['mixed-port']` by index, and the keys the
    // controller actually returns do contain hyphens, so this line shows the body.
    this.configsText = configs.ok && configs.data !== undefined
      ? JSON.stringify(configs.data)
      : `error ${configs.status} ${configs.error}`;

    const proxies = await api.getProxies();
    this.proxiesText = proxies.ok && proxies.data !== undefined
      ? `${Object.keys(proxies.data.proxies).length} nodes`
      : `error ${proxies.status} ${proxies.error}`;

    const stages = await api.getStorage(STAGES_KEY);
    this.stagesText = stages.ok && stages.data !== undefined
      ? JSON.stringify(stages.data)
      : `error ${stages.status} ${stages.error}`;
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
      this.settingsStatus = `读取配置失败 ${json.status} ${json.error}`;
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
      this.settingsStatus = `保存失败 ${saved.status} ${saved.error}`;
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
      this.ruleStatus = `读取规则失败 ${res.status} ${res.error}`;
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
      this.ruleStatus = `切换失败 ${res.status} ${res.error}`;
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

  @Builder
  settingRow(row: ConfigRow) {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(row.title).fontSize(14).width('35%')
        if (row.type === 'boolean') {
          Toggle({ type: ToggleType.Switch, isOn: row.value === 'true' })
            .onChange((isOn: boolean) => this.editSetting(row.key, isOn ? 'true' : 'false'))
        } else if (row.type === 'enum') {
          Row({ space: 4 }) {
            ForEach(row.options, (option: string) => {
              Button(option)
                .fontSize(12)
                .fontColor(Color.White)
                .backgroundColor(row.value === option ? Color.Blue : Color.Gray)
                .onClick(() => this.editSetting(row.key, option))
            }, (option: string) => `${row.key}-${option}`)
          }
        } else {
          TextInput({ text: row.value })
            .fontSize(14)
            .layoutWeight(1)
            .enabled(row.apply === 'patch')
            .onChange((text: string) => this.editSetting(row.key, text))
        }
      }.width('100%')
      if (row.error.length > 0) {
        Text(row.error).fontSize(11).fontColor(Color.Red)
      }
      if (row.apply !== 'patch') {
        Text('该字段需要整份配置重载，暂不支持在此直接修改').fontSize(11).fontColor(Color.Gray)
      }
    }.width('100%')
  }

  @Builder
  ruleRow(row: RuleRow) {
    Row({ space: 8 }) {
      Text(`#${row.index} ${row.type}`).fontSize(12).width('30%')
      Text(row.payload).fontSize(11).layoutWeight(1)
      Text(row.proxy).fontSize(11).fontColor(Color.Gray).width('18%')
      Toggle({ type: ToggleType.Switch, isOn: !row.disabled })
        .onChange((isOn: boolean) => { void this.toggleRule(row.index, !isOn); })
    }.width('100%').padding({ top: 2, bottom: 2 })
  }

  build() {
    // The hub scrolls: the rules and DNS sections sit below the phone's fold.
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          if (this.focus.length > 0) {
            Button('‹').fontSize(22).width(40).height(40).backgroundColor(Color.Transparent)
              .onClick(() => { this.getUIContext().getRouter().back(); })
          }
          Text(this.focusTitle()).fontSize(20).fontWeight(FontWeight.Bold)
        }.width('100%')
        if (this.focus.length === 0) {
          Text(`status: ${this.status}`).fontSize(14)
          // Wrap instead of a fixed Row: the phone cannot reach buttons pushed off-screen.
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            Button('start VPN').onClick(() => { void this.startVpn(); })
            Button('stop VPN').onClick(() => { void this.stopVpn(); })
            Button('read endpoints').onClick(() => { void this.readEndpoints(); })
            Button('实时连接').onClick(() => {
              NativeUiStore.switchTab('requests');
              this.getUIContext().getRouter().back();
            })
            Button('MITM 状态').onClick(() => {
              this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoMitm' }).catch(() => {});
            })
            Button('脚本').onClick(() => {
              this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoScripts' }).catch(() => {});
            })
            Button('插件包').onClick(() => {
              this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoModules' }).catch(() => {});
            })
          }
          Text(`/version: ${this.versionText}`).fontSize(14)
          Text(`/configs: ${this.configsText}`).fontSize(14)
          Text(`/proxies: ${this.proxiesText}`).fontSize(14)
          Text(`/storage/p0-stages: ${this.stagesText}`).fontSize(12)
          Text('controller secret: stored in app preferences (not displayed)').fontSize(12).fontColor(Color.Gray)
          Text(this.detail).fontSize(12).fontColor(Color.Gray)
        }

        if (this.showSection('settings')) {
          Divider()
          Text('常用设置（Schema 表单，PATCH /configs）').fontSize(18).fontWeight(FontWeight.Bold)
          Row({ space: 8 }) {
            Button('读取内核设置').onClick(() => { void this.readSettings(); })
            Button('保存设置').onClick(() => { void this.saveSettings(); })
            Button('还原').onClick(() => this.resetSettings())
          }
          Text(this.settingsStatus).fontSize(12).fontColor(Color.Gray)
          ForEach(this.settingsRows, (row: ConfigRow) => {
            this.settingRow(row)
          }, (row: ConfigRow) => row.key)
        }

        if (this.showSection('subscription')) {
          Divider()
          Text('订阅导入 / 更新（整份 YAML 校验后热加载）').fontSize(18).fontWeight(FontWeight.Bold)
          TextInput({ text: this.subUrl, placeholder: 'https://…（Clash YAML 订阅）' })
            .fontSize(14)
            .onChange((text: string) => { this.subUrl = text; })
          Button('更新订阅').onClick(() => { void this.updateSubscription(); })
          Text(this.subStatus).fontSize(12).fontColor(Color.Gray)
        }

        if (this.focus.length === 0) {
          Divider()
          Text('代理组与节点选择（PUT /proxies + 延迟测速）').fontSize(18).fontWeight(FontWeight.Bold)
          MihomoPolicy({ embedded: true })
        }

        if (this.showSection('rules')) {
          Divider()
          Text('规则列表与临时禁用（GET /rules + PATCH /rules/disable）').fontSize(18).fontWeight(FontWeight.Bold)
          Row({ space: 8 }) {
            Button('读取规则').onClick(() => { void this.readRules(); })
          }
          Text(this.ruleStatus).fontSize(12).fontColor(Color.Gray)
          ForEach(this.rules, (row: RuleRow) => {
            this.ruleRow(row)
          }, (row: RuleRow) => `rule-${row.index}`)
        }

        if (this.showSection('dns')) {
          Divider()
          Text('DNS nameserver（整份校验后热加载，可回滚）').fontSize(18).fontWeight(FontWeight.Bold)
          Row({ space: 8 }) {
            Button('读取 DNS').onClick(() => { void this.readDns(); })
            Button('保存 DNS').onClick(() => { void this.saveDns(); })
          }
          Text(this.dnsStatus).fontSize(12).fontColor(Color.Gray)
          TextInput({ text: this.dnsServers, placeholder: '223.5.5.5, 119.29.29.29' })
            .fontSize(14)
            .onChange((text: string) => { this.dnsServers = text; })
        }
      }.padding(16).width('100%')
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
  }
}
