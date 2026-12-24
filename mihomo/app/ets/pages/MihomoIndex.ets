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
import pasteboard from '@ohos.pasteboard';
import { MihomoApi, KernelVersion } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager, ParsedCoreFrame } from '../core/CoreManager';
import { validateImportUrl } from '../data/ImportGuard';
import {
  DeviceProfileIo,
  ProfileRecord,
  deleteProfile,
  loadProfileIndex,
  markActiveProfile,
  readProfileContent,
  renameProfile,
  saveProfile
} from '../data/ProfileStore';
import {
  CoreLogEntry,
  LOG_LEVEL_ALL,
  appendCoreLog,
  filterCoreLogs,
  formatLogClock,
  parseCoreLogsJson,
  parseLiveLogMessage
} from '../data/CoreLogModel';
import {
  AgeCryptSummary,
  AgeKeyPairSummary,
  CoreStatusSummary,
  DelayHistoryUsageSummary,
  DnsAnswerRow,
  DnsQuerySummary,
  DnsTraceSummary,
  IperfClientSummary,
  LocalPingSummary,
  MrsLookupSummary,
  MrsMatchRow,
  RouteTraceSummary,
  SpeedTestServerRow,
  SpeedTestSummary,
  StunTestSummary,
  TracerouteHopRow,
  TracerouteSummary,
  buildAgeCryptRequest,
  buildDecryptAgeConfigRequest,
  buildDnsQueryRequest,
  buildDnsTraceRequest,
  buildIperfClientRequest,
  buildIperfServerRequest,
  buildLocalPingRequest,
  buildMrsLookupRequest,
  buildRouteTraceRequest,
  buildSideLoadProviderRequest,
  buildSpeedTestRequest,
  buildSpeedTestServersRequest,
  buildStunTestRequest,
  buildTestNodeRequest,
  buildTracerouteRequest,
  formatBitsPerSecond,
  formatCoreMemoryBytes,
  parseAgeCryptResult,
  parseAgeKeyPairResult,
  parseCoreStatusJson,
  parseDelayHistoryUsageJson,
  parseDnsQueryResult,
  parseDnsTraceResult,
  parseIperfClientResult,
  parseIperfServerInfo,
  parseLiveSpeedTestMessage,
  parseLocalPingResult,
  parseMrsLookupResult,
  parseRouteTraceResult,
  parseSpeedTestResult,
  parseSpeedTestServersJson,
  parseStunTestResult,
  parseTestNodeResult,
  parseTracerouteResult
} from '../data/CoreToolboxModel';
import {
  CUSTOM_RULE_TYPES,
  DEFAULT_RULE_TARGETS,
  buildCustomRuleLine,
  parseYamlRules,
  prependCustomRuleToYaml,
  removeYamlRuleAt,
  ruleSupportsNoResolve
} from '../data/CustomRuleModel';
import { exportProfileToPicker, importProfileFromPicker } from '../data/ProfileFilePicker';
import { MergeProfileInput, mergeProfileYamls } from '../data/ProfileMergeModel';
import {
  BackupProfileItem,
  ProxyBackupBundle,
  parseProxyBackupJson,
  serializeProxyBackup
} from '../data/ProxyBackupModel';
import { exportBackupToPicker, importBackupFromPicker } from '../data/ProxyBackupPicker';
import { loadVpnAppFilter, saveVpnAppFilter } from '../data/VpnAppFilterStore';
import {
  AUTO_UPDATE_HOUR_OPTIONS,
  DEFAULT_TEST_URL,
  ProxyPrefs,
  TEST_URL_PRESETS,
  TestUrlPreset,
  sanitizeProxyPrefs
} from '../data/ProxyPrefsModel';
import { loadProxyPrefs, saveProxyPrefs } from '../data/ProxyPrefsStore';
import {
  buildProfileYamlFromProxies,
  parseNodesResponse,
  parseWarpResponse
} from '../data/NodeImportModel';
import {
  GEO_DB_SPECS,
  GeoDbSpec,
  ProviderRow,
  buildUpdateGeoDataRequest,
  parseExternalProvidersJson
} from '../data/CoreResourcesModel';
import {
  TrafficRankRow,
  TrafficStatsSummary,
  buildTrafficStatsRequest,
  parseTrafficStatsJson
} from '../data/CoreTrafficStatsModel';
import { formatBytes } from '../data/ConnectionsModel';
import { OhosServices } from '../../platform/OhosServices';
import { ConfigFormModel, ConfigRow } from '../config/ConfigFormModel';
import { parseKernelConfigText } from '../config/ConfigPatch';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import {
  fetchSubscriptionText,
  formatSubscriptionQuota,
  subscriptionUsedPercent,
  updateFromSubscription,
  SubscriptionOutcome
} from '../data/Subscription';
import { applyConfigText, ReloadAttempt } from '../config/ConfigReload';
import { HotReload, loadHotReload } from '../config/HotReload';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { moduleDir } from '../data/ModuleStore';
import { ModuleRuleApplyResult, applyModuleRules, describeModuleRuleApply } from '../data/ModuleRuleApply';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyReport } from '../data/LegacyRules';
import {
  DnsAdvancedConfig,
  HostMappingRow,
  NtpConfig,
  ProxyAuthAccount,
  SnifferConfig,
  TUN_STACK_OPTIONS,
  TunSectionConfig,
  TunnelForwardRow,
  applyAuthSection,
  applyDnsAdvanced,
  applyHostsSection,
  applyNtpConfig,
  applySnifferConfig,
  applyTunSection,
  applyTunnelsSection,
  parseAuthSection,
  parseCsvOrLines,
  parseDnsAdvanced,
  parseHostsSection,
  parseNtpConfig,
  parseSnifferConfig,
  parseTunSection,
  parseTunnelsSection,
  redactSecretsInYaml
} from '../config/YamlProxySections';
import {
  MEDIA_PLATFORM_SPECS,
  MediaUnlockRow,
  initialMediaUnlockRows,
  mediaStatusBadgeText
} from '../data/MediaUnlockModel';
import { probeMediaPlatform } from '../data/MediaUnlockChecker';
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
const LOG_LEVELS: string[] = [LOG_LEVEL_ALL, 'info', 'warning', 'error', 'debug'];
const DNS_RECORD_TYPES: string[] = ['A', 'AAAA', 'CNAME', 'TXT'];
const TRACE_NETWORKS: string[] = ['tcp', 'udp'];
const PING_PROTOCOLS: string[] = ['tcp', 'udp', 'icmp'];
const STATS_TABS: string[] = ['hosts', 'nodes', 'rules'];
const SPEED_PROVIDERS: string[] = ['cloudflare', 'apple', 'speedtest'];
const SPEED_PROTOCOLS: string[] = ['h2', 'h3', 'h1'];
const IPERF_PROTOCOLS: string[] = ['tcp', 'udp'];
const IPERF_DIRECTIONS: string[] = ['bidir', 'download', 'upload'];
const DNS_MODES: string[] = ['fake-ip', 'redir-host'];
const AGE_KEY_KINDS: string[] = ['x25519', 'mlkem768x25519'];
const TUNNEL_NETWORKS: string[] = ['tcp/udp', 'tcp', 'udp'];
const RULE_POLICY_FILTERS: string[] = ['ALL', 'PROXY', 'DIRECT', 'REJECT'];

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
  @State subName: string = '';
  @State subPaste: string = '';
  @State subStatus: string = '';
  @State profiles: ProfileRecord[] = [];
  @State activeProfileId: string = '';
  @State editingProfileId: string = '';
  @State editingProfileName: string = '';
  @State editingProfileUrl: string = '';
  @State editingProfileYaml: string = '';
  @State yamlRules: string[] = [];
  @State showYamlRules: boolean = false;
  @State logs: CoreLogEntry[] = [];
  @State logLevel: string = LOG_LEVEL_ALL;
  @State logQuery: string = '';
  @State logPaused: boolean = false;
  @State logStatus: string = '';
  @State diagDnsDomain: string = 'www.google.com';
  @State diagDnsType: string = 'A';
  @State diagDnsMode: string = 'follow';
  @State diagDnsResult: DnsQuerySummary | null = null;
  @State diagDnsStatus: string = '';
  @State diagTraceTarget: string = 'www.google.com';
  @State diagTraceNetwork: string = 'tcp';
  @State diagTracePort: string = '443';
  @State diagTraceResult: RouteTraceSummary | null = null;
  @State diagTraceStatus: string = '';
  @State diagDnsTraceDomain: string = 'www.google.com';
  @State diagDnsTraceResult: DnsTraceSummary | null = null;
  @State diagDnsTraceStatus: string = '';
  @State diagMrsTarget: string = 'www.google.com';
  @State diagMrsResult: MrsLookupSummary | null = null;
  @State diagMrsStatus: string = '';
  @State diagStunServer: string = 'stun.cloudflare.com:3478';
  @State diagStunDirect: boolean = false;
  @State diagStunResult: StunTestSummary | null = null;
  @State diagStunStatus: string = '';
  @State diagPingTarget: string = '1.1.1.1';
  @State diagPingProtocol: string = 'tcp';
  @State diagPingPort: string = '443';
  @State diagPingResult: LocalPingSummary | null = null;
  @State diagPingStatus: string = '';
  @State diagTracerouteTarget: string = '1.1.1.1';
  @State diagTracerouteResult: TracerouteSummary | null = null;
  @State diagTracerouteStatus: string = '';
  @State speedProviderIdx: number = 0;
  @State speedProtocolIdx: number = 0;
  @State speedDuration: number = 8;
  @State speedStreams: number = 8;
  @State speedDirect: boolean = false;
  @State speedRunning: boolean = false;
  @State speedResult: SpeedTestSummary | null = null;
  @State speedStatus: string = '';
  @State speedServers: SpeedTestServerRow[] = [];
  @State speedServerIdx: number = 0;
  @State speedServersLoading: boolean = false;
  @State subAgeKey: string = '';
  @State showSubAgeDecrypt: boolean = false;
  @State geoLookupIp: string = '1.1.1.1';
  @State geoLookupStatus: string = '';
  @State iperfHost: string = '127.0.0.1';
  @State iperfPort: string = '5201';
  @State iperfProtoIdx: number = 0;
  @State iperfDirIdx: number = 0;
  @State iperfDuration: number = 5;
  @State iperfParallel: number = 2;
  @State iperfRunning: boolean = false;
  @State iperfResult: IperfClientSummary | null = null;
  @State iperfStatus: string = '';
  @State iperfServerRunning: boolean = false;
  @State iperfServerStatus: string = '';
  @State coreStatus: CoreStatusSummary | null = null;
  @State coreMemoryText: string = '-';
  @State toolboxStatus: string = '';
  @State prefQuickResponse: boolean = true;
  @State prefCloseOnSwitch: boolean = true;
  @State prefOnlyStatsProxy: boolean = false;
  @State prefDelayHistory: boolean = true;
  @State prefTestUrl: string = DEFAULT_TEST_URL;
  @State prefAutoUpdateSub: boolean = false;
  @State prefAutoUpdateHoursIdx: number = 2;
  @State prefStatus: string = '';
  @State subBatchBusy: boolean = false;
  @State subBatchDone: number = 0;
  @State subBatchTotal: number = 0;
  @State providers: ProviderRow[] = [];
  @State resourcesStatus: string = '';
  @State trafficStats: TrafficStatsSummary | null = null;
  @State trafficStatsTab: string = 'hosts';
  @State trafficStatsStatus: string = '';
  @State rules: RuleRow[] = [];
  @State ruleQuery: string = '';
  @State rulePolicyFilter: string = 'ALL';
  @State ruleTypeIdx: number = 0;
  @State rulePayload: string = '';
  @State ruleTargetIdx: number = 0;
  @State ruleTargets: string[] = DEFAULT_RULE_TARGETS;
  @State ruleNoResolve: boolean = false;
  @State ruleStatus: string = '';
  @State dnsEnable: boolean = true;
  @State dnsModeIdx: number = 0;
  @State dnsIpv6: boolean = false;
  @State dnsRespectRules: boolean = false;
  @State dnsFakeIpRange: string = '198.18.0.1/16';
  @State dnsDefaultServers: string = '223.5.5.5, 119.29.29.29';
  @State dnsServers: string = '';
  @State dnsFallback: string = '';
  @State dnsFakeIpFilter: string = '*.lan, +.stun.*.*';
  @State dnsStatus: string = '';
  @State snifferEnable: boolean = true;
  @State snifferForceDns: boolean = true;
  @State snifferPureIp: boolean = true;
  @State snifferOverrideDst: boolean = true;
  @State snifferHttp: boolean = true;
  @State snifferTls: boolean = true;
  @State snifferQuic: boolean = true;
  @State snifferSkipDomains: string = 'Mijia Cloud, +.push.apple.com';
  @State snifferStatus: string = '';
  @State tunEnable: boolean = true;
  @State tunStackIdx: number = 0;
  @State tunMtu: number = 1500;
  @State tunAutoRoute: boolean = true;
  @State tunStrictRoute: boolean = false;
  @State tunAutoDetect: boolean = true;
  @State tunDisableIcmp: boolean = false;
  @State tunDnsHijack: string = 'any:53, tcp://any:53';
  @State tunRouteExclude: string = '';
  @State tunStatus: string = '';
  @State ageKeyKindIdx: number = 0;
  @State agePublicKey: string = '';
  @State ageSecretKey: string = '';
  @State ageInputText: string = '';
  @State ageOutputText: string = '';
  @State ageStatus: string = '';
  @State mediaRows: MediaUnlockRow[] = initialMediaUnlockRows();
  @State mediaTesting: boolean = false;
  @State mediaDoneCount: number = 0;
  @State mediaStatus: string = '';
  @State ntpEnable: boolean = false;
  @State ntpServer: string = 'time.apple.com';
  @State ntpPort: string = '123';
  @State ntpInterval: string = '30';
  @State hostsRows: HostMappingRow[] = [];
  @State hostDomainInput: string = '';
  @State hostValueInput: string = '';
  @State tunnelRows: TunnelForwardRow[] = [];
  @State tunnelNetIdx: number = 0;
  @State tunnelAddrInput: string = '127.0.0.1:6553';
  @State tunnelTargetInput: string = '1.1.1.1:53';
  @State tunnelProxyInput: string = 'PROXY';
  @State authRows: ProxyAuthAccount[] = [];
  @State authUserInput: string = '';
  @State authPassInput: string = '';
  @State networkConfigStatus: string = '';
  @State runtimePreview: string = '';
  @State selectedMergeIds: string[] = [];
  @State delayHistoryText: string = '-';
  @State previewNodes: Record<string, Object>[] = [];
  @State previewNodeDelays: Record<string, string> = {};
  @State resourceBusy: boolean = false;
  @State resourceDone: number = 0;
  @State resourceTotal: number = 0;
  @State appearanceMode: AppearanceMode = 'system';
  @State reduceMotion: boolean = false;

  private form: ConfigFormModel | null = null;
  private api: MihomoApi | null = null;
  private logSubscribed: boolean = false;
  private speedSubscribed: boolean = false;
  private readonly onCoreLogFrame = (frame: ParsedCoreFrame): void => {
    if (this.logPaused || frame.method !== 'message') {
      return;
    }
    const entry = parseLiveLogMessage(frame.payload);
    if (entry !== null) {
      this.logs = appendCoreLog(this.logs, entry);
    }
  };
  private readonly onSpeedTestFrame = (frame: ParsedCoreFrame): void => {
    if (!this.speedRunning || frame.method !== 'message') {
      return;
    }
    const live = parseLiveSpeedTestMessage(frame.payload);
    if (live !== null) {
      this.speedResult = live;
      this.speedStatus = live.phase === 'download'
        ? `下载测速中… ${formatBitsPerSecond(live.liveSpeedBps)}`
        : (live.phase === 'upload'
          ? `上传测速中… ${formatBitsPerSecond(live.liveSpeedBps)}`
          : `测速阶段：${live.phase || 'connecting'}`);
    }
  };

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
    } else if (this.focus === 'subscription') {
      this.refreshProfiles();
    } else if (this.focus === 'rules') {
      void this.readRules();
    } else if (this.focus === 'dns') {
      void this.readDns();
    } else if (this.focus === 'sniffer') {
      void this.readSniffer();
    } else if (this.focus === 'tun') {
      void this.readTunConfig();
    } else if (this.focus === 'network') {
      void this.readNetworkSections();
    } else if (this.focus === 'logs') {
      void this.startLogStream();
    } else if (this.focus === 'toolbox') {
      void this.refreshCoreMemory();
      void this.refreshCoreStatus();
    } else if (this.focus === 'resources') {
      void this.loadProviders();
    } else if (this.focus === 'stats') {
      void this.loadTrafficStats();
    } else {
      this.refreshProfiles();
    }
    void this.loadAppearance();
    void this.loadProxyPreferences();
  }

  aboutToDisappear(): void {
    this.stopLogStream();
    this.detachSpeedListener();
  }

  private detachSpeedListener(): void {
    if (this.speedSubscribed) {
      this.speedSubscribed = false;
      CoreManager.getInstance().unsubscribeEvents(this.onSpeedTestFrame);
    }
    if (this.speedRunning && CoreManager.getInstance().isInitialized()) {
      this.speedRunning = false;
      void CoreManager.getInstance().invokeAction('cancelSpeedTest').catch(() => {});
    }
    if (this.iperfRunning && CoreManager.getInstance().isInitialized()) {
      this.iperfRunning = false;
      void CoreManager.getInstance().invokeAction('cancelIperfClient').catch(() => {});
    }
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

  private async loadProxyPreferences(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const prefs: ProxyPrefs = await loadProxyPrefs(ctx);
    this.prefQuickResponse = prefs.quickResponse;
    this.prefCloseOnSwitch = prefs.closeOnSwitch;
    this.prefOnlyStatsProxy = prefs.onlyStatisticsProxy;
    this.prefDelayHistory = prefs.delayHistory;
    this.prefTestUrl = prefs.testUrl;
    this.prefAutoUpdateSub = prefs.autoUpdateSubscription;
    const hIdx = AUTO_UPDATE_HOUR_OPTIONS.indexOf(prefs.autoUpdateHours);
    this.prefAutoUpdateHoursIdx = hIdx >= 0 ? hIdx : 2;
  }

  private async saveProxyPreferences(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.prefStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const clean = sanitizeProxyPrefs({
      quickResponse: this.prefQuickResponse,
      closeOnSwitch: this.prefCloseOnSwitch,
      onlyStatisticsProxy: this.prefOnlyStatsProxy,
      delayHistory: this.prefDelayHistory,
      testUrl: this.prefTestUrl,
      autoUpdateSubscription: this.prefAutoUpdateSub,
      autoUpdateHours: AUTO_UPDATE_HOUR_OPTIONS[this.prefAutoUpdateHoursIdx] ?? 24
    });
    try {
      const saved = await saveProxyPrefs(ctx, clean);
      this.prefQuickResponse = saved.quickResponse;
      this.prefCloseOnSwitch = saved.closeOnSwitch;
      this.prefOnlyStatsProxy = saved.onlyStatisticsProxy;
      this.prefDelayHistory = saved.delayHistory;
      this.prefTestUrl = saved.testUrl;
      this.prefAutoUpdateSub = saved.autoUpdateSubscription;
      const savedIdx = AUTO_UPDATE_HOUR_OPTIONS.indexOf(saved.autoUpdateHours);
      this.prefAutoUpdateHoursIdx = savedIdx >= 0 ? savedIdx : 2;
      await CoreManager.getInstance().applyProxyPrefs(ctx, saved);
      this.prefStatus = '代理偏好已保存并同步到内核';
    } catch (err) {
      this.prefStatus = `保存失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private focusTitle(): string {
    if (this.focus === 'settings') {
      return '常用设置';
    }
    if (this.focus === 'subscription') {
      return '配置与订阅管理';
    }
    if (this.focus === 'rules') {
      return '规则列表';
    }
    if (this.focus === 'dns') {
      return 'DNS 高级配置';
    }
    if (this.focus === 'sniffer') {
      return '域名嗅探 Sniffer';
    }
    if (this.focus === 'tun') {
      return 'VPN 与 TUN 虚拟网卡';
    }
    if (this.focus === 'network') {
      return 'NTP、Hosts 与端口转发';
    }
    if (this.focus === 'logs') {
      return '内核日志';
    }
    if (this.focus === 'toolbox') {
      return '诊断工具箱';
    }
    if (this.focus === 'resources') {
      return '提供者与 Geo 数据库';
    }
    if (this.focus === 'stats') {
      return '流量统计排行';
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
    const urlCheck = validateImportUrl(this.subUrl, false);
    if (!urlCheck.ok) {
      this.subStatus = urlCheck.reason;
      return;
    }
    const url: string = urlCheck.normalized;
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
    // A subscription replaces `proxies` and `rules`, so the MITM routes injected
    // at start disappear from the running configuration. Snapshot what is running
    // now: only that is written back after the update (MitmRestore).
    const plan: MitmRestorePlan = await this.runningMitmPlan(api);
    const reload = async (candidate: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, candidate);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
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
    // Also record the updated subscription in the multi-profile store for switching.
    try {
      const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
      const io = new DeviceReloadIo();
      if (io.exists(mainPath)) {
        const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
          name: this.subName.trim().length > 0 ? this.subName : (outcome.suggestedName ?? ''),
          url: url,
          content: io.readText(mainPath),
          userInfo: outcome.userInfo
        });
        if (saved.ok && saved.record !== undefined) {
          markActiveProfile(new DeviceProfileIo(), ctx.filesDir, saved.record.id);
          this.refreshProfiles();
        }
      }
    } catch (_) {
      // Profile index persistence is best-effort after kernel reload.
    }
    this.subStatus = (outcome.promoted
      ? `已更新并热加载（${outcome.bytes} 字节）${mergeNote}`
      : `已热加载，但写入持久配置失败：${outcome.error}${mergeNote}`) +
      `；${describeModuleRuleApply(ruleSync)}${captureNote}`;
    await this.readSettings();
  }

  private refreshProfiles(): void {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const index = loadProfileIndex(new DeviceProfileIo(), ctx.filesDir);
    this.profiles = index.items;
    this.activeProfileId = index.activeId;
  }

  private async savePastedProfile(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
      name: this.subName,
      content: this.subPaste
    });
    if (!saved.ok || saved.record === undefined) {
      this.subStatus = `保存失败：${saved.error}`;
      return;
    }
    this.subPaste = '';
    this.subName = '';
    this.refreshProfiles();
    await this.activateProfile(saved.record);
  }

  private async activateProfile(record: ProfileRecord): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const content = readProfileContent(new DeviceProfileIo(), ctx.filesDir, record.id);
    if (content.length === 0) {
      this.subStatus = `读取配置 ${record.name} 失败`;
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api: MihomoApi = this.api;
    const home: string = kernelHomeDir(ctx.filesDir);
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (candidate: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, candidate);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const reloaded = await api.reloadConfig(candidate);
      return { ok: reloaded.ok, status: reloaded.status, error: reloaded.error };
    };
    const outcome = await updateFromSubscription(
      async () => ({ ok: true, status: 200, error: '', text: content }),
      new DeviceReloadIo(),
      home,
      MAIN_CONFIG_FILE,
      record.url.length > 0 ? record.url : 'https://local.profile/active.yaml',
      reload,
      hot.ok ? hot.options : undefined
    );
    if (!outcome.ok) {
      this.subStatus = `切换 ${record.name} 失败：${outcome.error}`;
      return;
    }
    markActiveProfile(new DeviceProfileIo(), ctx.filesDir, record.id);
    this.refreshProfiles();
    this.subStatus = `已激活配置 ${record.name}（${record.bytes} 字节）`;
  }

  private async refreshUrlProfile(record: ProfileRecord): Promise<void> {
    if (record.url.length === 0) {
      this.subStatus = `${record.name} 为本地粘贴配置，无需在线更新`;
      return;
    }
    this.subUrl = record.url;
    this.subName = record.name;
    await this.updateSubscription();
  }

  private async refreshAllUrlProfiles(): Promise<void> {
    const urlProfiles = this.profiles.filter((p: ProfileRecord) => p.url.length > 0);
    if (this.subBatchBusy || urlProfiles.length === 0) {
      this.subStatus = '当前没有可在线更新的 URL 订阅';
      return;
    }
    this.subBatchBusy = true;
    this.subBatchTotal = urlProfiles.length;
    this.subBatchDone = 0;
    for (let i = 0; i < urlProfiles.length; i++) {
      await this.refreshUrlProfile(urlProfiles[i]);
      this.subBatchDone = i + 1;
    }
    this.subBatchBusy = false;
    this.subStatus = `已完成全部 ${urlProfiles.length} 个 URL 订阅更新`;
  }

  private removeProfile(record: ProfileRecord): void {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    deleteProfile(new DeviceProfileIo(), ctx.filesDir, record.id);
    if (this.editingProfileId === record.id) {
      this.cancelEditProfile();
    }
    this.refreshProfiles();
    this.subStatus = `已删除配置 ${record.name}`;
  }

  private startEditProfile(record: ProfileRecord): void {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const content = readProfileContent(new DeviceProfileIo(), ctx.filesDir, record.id);
    this.editingProfileId = record.id;
    this.editingProfileName = record.name;
    this.editingProfileUrl = record.url;
    this.editingProfileYaml = content;
    this.subStatus = `正在编辑配置 ${record.name}（${content.length} 字符）`;
  }

  private cancelEditProfile(): void {
    this.editingProfileId = '';
    this.editingProfileName = '';
    this.editingProfileUrl = '';
    this.editingProfileYaml = '';
  }

  private async validateEditingProfile(): Promise<void> {
    const text = this.editingProfileYaml.trim();
    if (text.length === 0) {
      this.subStatus = '配置内容不能为空';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，请先建立连接后再校验 YAML';
      return;
    }
    this.subStatus = '正在校验编辑中的 YAML…';
    try {
      const errText = await core.invokeAction('validateConfig', text);
      this.subStatus = errText.trim().length === 0
        ? '编辑中的 YAML 校验通过'
        : `校验未通过：${errText.trim()}`;
    } catch (err) {
      this.subStatus = `校验异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private renameEditingProfileOnly(): void {
    const ctx = this.uiContext();
    if (ctx === null || this.editingProfileId.length === 0) {
      return;
    }
    const outcome = renameProfile(new DeviceProfileIo(), ctx.filesDir, this.editingProfileId, this.editingProfileName);
    if (!outcome.ok) {
      this.subStatus = `重命名失败：${outcome.error}`;
      return;
    }
    this.refreshProfiles();
    this.subStatus = `已重命名为 ${this.editingProfileName.trim()}`;
    this.cancelEditProfile();
  }

  private async saveEditedProfile(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null || this.editingProfileId.length === 0) {
      return;
    }
    const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
      id: this.editingProfileId,
      name: this.editingProfileName,
      url: this.editingProfileUrl,
      content: this.editingProfileYaml
    });
    if (!saved.ok || saved.record === undefined) {
      this.subStatus = `保存修改失败：${saved.error}`;
      return;
    }
    const record = saved.record;
    this.cancelEditProfile();
    this.refreshProfiles();
    await this.activateProfile(record);
    this.subStatus = `已保存并应用配置 ${record.name}`;
  }

  private async scanSubscriptionQr(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    try {
      const scanned = await new OhosServices(ctx).scanCode();
      if (scanned === null || scanned.trim().length === 0) {
        this.subStatus = '已取消扫码';
        return;
      }
      const checked = validateImportUrl(scanned, false);
      if (!checked.ok) {
        this.subStatus = `二维码内容不是有效的订阅链接：${checked.reason}`;
        return;
      }
      this.subUrl = checked.normalized;
      await this.updateSubscription();
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.subStatus = msg === 'scan_unavailable'
        ? '当前设备不支持扫码能力，请直接粘贴订阅链接'
        : `扫码失败：${msg}`;
    }
  }

  private async importNodeShareLinks(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const rawText = this.subPaste.trim();
    if (rawText.length === 0) {
      this.subStatus = '请先在下方文本框粘贴节点分享链接（vless/vmess/ss/trojan/hy2/tuic/wg）';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，请先在首页建立连接后再解析节点链接';
      return;
    }
    this.subStatus = '正在解析节点链接…';
    try {
      const raw = await core.invokeAction('parseNodes', rawText);
      const parsed = parseNodesResponse(raw);
      if (!parsed.ok) {
        this.subStatus = `节点解析失败：${parsed.error}`;
        return;
      }
      this.previewNodes = parsed.proxies;
      this.previewNodeDelays = {};
      this.subStatus = `已解析 ${parsed.proxies.length} 个节点${parsed.invalid > 0 ? `（忽略 ${parsed.invalid} 条无效项）` : ''}，可先单节点测活再保存激活`;
    } catch (err) {
      this.subStatus = `节点解析异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private previewNodeLabel(node: Record<string, Object>, index: number): string {
    const name = typeof node['name'] === 'string' && (node['name'] as string).trim().length > 0
      ? (node['name'] as string).trim() : `Node-${index + 1}`;
    const kind = typeof node['type'] === 'string' ? (node['type'] as string).toUpperCase() : 'PROXY';
    const server = typeof node['server'] === 'string' ? (node['server'] as string) : '';
    const port = typeof node['port'] === 'number' ? String(node['port']) : '';
    return `[${kind}] ${name}${server.length > 0 ? ` (${server}${port.length > 0 ? ':' + port : ''})` : ''}`;
  }

  private async probePreviewNode(index: number): Promise<void> {
    if (index < 0 || index >= this.previewNodes.length) {
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，无法执行节点测活';
      return;
    }
    const key = `n_${index}`;
    const nextPending: Record<string, string> = {};
    const existingKeys = Object.keys(this.previewNodeDelays);
    for (let i = 0; i < existingKeys.length; i++) {
      nextPending[existingKeys[i]] = this.previewNodeDelays[existingKeys[i]];
    }
    nextPending[key] = '测活中…';
    this.previewNodeDelays = nextPending;
    try {
      const req = buildTestNodeRequest(this.previewNodes[index], '');
      const raw = await core.invokeAction('testNode', req, 15000);
      const res = parseTestNodeResult(raw);
      const nextDone: Record<string, string> = {};
      const keys2 = Object.keys(this.previewNodeDelays);
      for (let i = 0; i < keys2.length; i++) {
        nextDone[keys2[i]] = this.previewNodeDelays[keys2[i]];
      }
      nextDone[key] = res.ok ? `${res.delayMs} ms` : (res.error.length > 0 ? '超时/失败' : '失败');
      this.previewNodeDelays = nextDone;
    } catch (_) {
      const nextErr: Record<string, string> = {};
      const keys3 = Object.keys(this.previewNodeDelays);
      for (let i = 0; i < keys3.length; i++) {
        nextErr[keys3[i]] = this.previewNodeDelays[keys3[i]];
      }
      nextErr[key] = '异常';
      this.previewNodeDelays = nextErr;
    }
  }

  private async savePreviewNodesAsProfile(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null || this.previewNodes.length === 0) {
      return;
    }
    const yaml = buildProfileYamlFromProxies(this.previewNodes, this.prefTestUrl);
    const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
      name: this.subName.trim().length > 0 ? this.subName : `节点导入-${this.previewNodes.length}`,
      content: yaml
    });
    if (!saved.ok || saved.record === undefined) {
      this.subStatus = `保存失败：${saved.error}`;
      return;
    }
    const count = this.previewNodes.length;
    this.previewNodes = [];
    this.previewNodeDelays = {};
    this.subPaste = '';
    this.subName = '';
    this.refreshProfiles();
    await this.activateProfile(saved.record);
    this.subStatus = `已保存并激活 ${count} 个节点`;
  }

  private async registerWarpProfile(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，请先在首页建立连接后再注册 WARP';
      return;
    }
    this.subStatus = '正在向 Cloudflare 注册 WARP 节点…';
    try {
      const raw = await core.invokeAction('registerWarp');
      const parsed = parseWarpResponse(raw);
      if (!parsed.ok || parsed.proxy === null) {
        this.subStatus = `WARP 注册失败：${parsed.error}`;
        return;
      }
      const yaml = buildProfileYamlFromProxies([parsed.proxy], this.prefTestUrl);
      const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
        name: this.subName.trim().length > 0 ? this.subName : 'Cloudflare-WARP',
        content: yaml
      });
      if (!saved.ok || saved.record === undefined) {
        this.subStatus = `保存 WARP 配置失败：${saved.error}`;
        return;
      }
      this.subName = '';
      this.refreshProfiles();
      await this.activateProfile(saved.record);
      this.subStatus = `已注册并激活 Cloudflare WARP（${parsed.serverSummary}）`;
    } catch (err) {
      this.subStatus = `WARP 注册异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async importLocalProfileFile(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const picked = await importProfileFromPicker();
    if (picked.cancelled) {
      this.subStatus = '已取消选择本地文件';
      return;
    }
    if (!picked.ok) {
      this.subStatus = picked.error;
      return;
    }
    const core = CoreManager.getInstance();
    if (core.isInitialized()) {
      try {
        const errText = await core.invokeAction('validateConfig', picked.content);
        if (errText.trim().length > 0) {
          this.subStatus = `配置校验未通过：${errText.trim()}`;
          return;
        }
      } catch (_) {}
    }
    const profileName = this.subName.trim().length > 0
      ? this.subName.trim()
      : picked.fileName.replace(/\.(yaml|yml|txt)$/i, '');
    const saved = saveProfile(new DeviceProfileIo(), ctx.filesDir, {
      name: profileName,
      content: picked.content
    });
    if (!saved.ok || saved.record === undefined) {
      this.subStatus = `保存本地配置失败：${saved.error}`;
      return;
    }
    this.subName = '';
    this.refreshProfiles();
    await this.activateProfile(saved.record);
  }

  private async validatePastedYaml(): Promise<void> {
    const text = this.subPaste.trim();
    if (text.length === 0) {
      this.subStatus = '请先粘贴要校验的 YAML 配置';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，请先在首页建立连接后再调用内核校验';
      return;
    }
    this.subStatus = '正在校验 YAML 语法与代理字段…';
    try {
      const errText = await core.invokeAction('validateConfig', text);
      this.subStatus = errText.trim().length === 0
        ? 'YAML 校验通过（语法与代理配置有效）'
        : `校验未通过：${errText.trim()}`;
    } catch (err) {
      this.subStatus = `校验异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async decryptPastedAgeConfig(): Promise<void> {
    const raw = this.subPaste.trim();
    if (raw.length === 0) {
      this.subStatus = '请先粘贴 Age 加密配置内容';
      return;
    }
    const key = this.subAgeKey.trim();
    if (key.length === 0) {
      this.subStatus = '请输入 AGE-SECRET-KEY 私钥';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.subStatus = '内核未启动，请先在首页建立连接后再执行 Age 解密';
      return;
    }
    this.subStatus = '正在使用内核解密 Age 配置…';
    try {
      const decrypted = await core.invokeAction('decryptAgeConfig', buildDecryptAgeConfigRequest(raw, key));
      if (decrypted.trim().length === 0) {
        this.subStatus = 'Age 解密失败（请检查私钥或密文格式）';
        return;
      }
      this.subPaste = decrypted;
      this.subAgeKey = '';
      this.showSubAgeDecrypt = false;
      this.subStatus = `Age 解密成功（${decrypted.length} 字符），可直接校验或保存激活`;
    } catch (err) {
      this.subStatus = `Age 解密异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async exportSavedProfile(record: ProfileRecord): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const content = readProfileContent(new DeviceProfileIo(), ctx.filesDir, record.id);
    const outcome = await exportProfileToPicker(record.name, content);
    if (outcome.cancelled) {
      this.subStatus = '已取消导出配置';
      return;
    }
    this.subStatus = outcome.ok ? `已导出配置 ${record.name}` : outcome.error;
  }

  private previewRuntimeYaml(): void {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const io = new DeviceReloadIo();
    const home = kernelHomeDir(ctx.filesDir);
    const activePath = `${home}/core.active.yaml`;
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const targetPath = io.exists(activePath) ? activePath : (io.exists(mainPath) ? mainPath : '');
    if (targetPath.length === 0) {
      this.subStatus = '尚未生成运行时配置文件（请先启动一次内核）';
      return;
    }
    try {
      const redacted = redactSecretsInYaml(io.readText(targetPath));
      const lines = redacted.split(/\r?\n/).length;
      this.runtimePreview = redacted;
      this.subStatus = `已读取生效配置（共 ${lines} 行，控制器密钥已脱敏）`;
    } catch (err) {
      this.subStatus = `读取生效配置失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private toggleMergeSelection(id: string, checked: boolean): void {
    const next = this.selectedMergeIds.filter((x: string) => x !== id);
    if (checked) {
      next.push(id);
    }
    this.selectedMergeIds = next;
  }

  private async mergeSelectedProfiles(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    const io = new DeviceProfileIo();
    const inputs: MergeProfileInput[] = [];
    for (let i = 0; i < this.profiles.length; i++) {
      const rec = this.profiles[i];
      if (this.selectedMergeIds.indexOf(rec.id) >= 0) {
        const content = readProfileContent(io, ctx.filesDir, rec.id);
        if (content.length > 0) {
          inputs.push({ name: rec.name, content: content });
        }
      }
    }
    const merged = mergeProfileYamls(inputs, this.prefTestUrl);
    if (!merged.ok) {
      this.subStatus = `合并失败：${merged.error}`;
      return;
    }
    const saved = saveProfile(io, ctx.filesDir, {
      name: this.subName.trim().length > 0 ? this.subName.trim() : `合并配置-${merged.sourceCount}源`,
      content: merged.yaml
    });
    if (!saved.ok || saved.record === undefined) {
      this.subStatus = `保存合并配置失败：${saved.error}`;
      return;
    }
    this.selectedMergeIds = [];
    this.subName = '';
    this.refreshProfiles();
    await this.activateProfile(saved.record);
    this.subStatus = `已合并 ${merged.sourceCount} 个配置（共 ${merged.nodeCount} 个节点）并激活`;
  }

  private async exportFullBackup(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    try {
      const prefs = await loadProxyPrefs(ctx);
      const filter = await loadVpnAppFilter(ctx);
      const io = new DeviceProfileIo();
      const idx = loadProfileIndex(io, ctx.filesDir);
      const items: BackupProfileItem[] = [];
      for (let i = 0; i < idx.items.length; i++) {
        const rec = idx.items[i];
        const content = readProfileContent(io, ctx.filesDir, rec.id);
        if (content.length > 0) {
          items.push({
            name: rec.name,
            url: rec.url,
            content: content,
            active: rec.id === idx.activeId
          });
        }
      }
      const jsonText = serializeProxyBackup(prefs, filter, items);
      const res = await exportBackupToPicker(jsonText);
      if (res.cancelled) {
        this.subStatus = '已取消导出备份';
        return;
      }
      this.subStatus = res.ok
        ? `已导出完整备份（${items.length} 份配置 + 代理偏好 + 分应用规则）`
        : res.error;
    } catch (err) {
      this.subStatus = `备份异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async restoreFullBackup(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.subStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const read = await importBackupFromPicker();
    if (read.cancelled) {
      this.subStatus = '已取消选择备份文件';
      return;
    }
    if (!read.ok) {
      this.subStatus = read.error;
      return;
    }
    const parsed = parseProxyBackupJson(read.text);
    if (!parsed.ok || parsed.bundle === null) {
      this.subStatus = parsed.error;
      return;
    }
    const bundle = parsed.bundle;
    this.getUIContext().getPromptAction().showDialog({
      title: '确认恢复代理备份',
      message: `将恢复 ${bundle.profiles.length} 份配置、代理偏好与分应用规则（${bundle.appFilter.bundles.length} 个应用）。`,
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '确认恢复', color: '#4A6CF7' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        void this.applyRestoredBackup(ctx, bundle);
      }
    }).catch(() => {});
  }

  private async applyRestoredBackup(
    ctx: common.UIAbilityContext,
    bundle: ProxyBackupBundle
  ): Promise<void> {
    try {
      await saveProxyPrefs(ctx, bundle.proxyPrefs);
      await CoreManager.getInstance().applyProxyPrefs(ctx, bundle.proxyPrefs);
      await saveVpnAppFilter(ctx, bundle.appFilter);
      await this.loadProxyPreferences();

      const io = new DeviceProfileIo();
      let activeRecord: ProfileRecord | null = null;
      let restoredCount = 0;
      for (let i = 0; i < bundle.profiles.length; i++) {
        const p = bundle.profiles[i];
        const saved = saveProfile(io, ctx.filesDir, { name: p.name, url: p.url, content: p.content });
        if (saved.ok && saved.record !== undefined) {
          restoredCount++;
          if (p.active || activeRecord === null) {
            activeRecord = saved.record;
          }
        }
      }
      this.refreshProfiles();
      if (activeRecord !== null) {
        await this.activateProfile(activeRecord);
      }
      this.subStatus = `已恢复 ${restoredCount} 份配置、代理偏好与分应用规则`;
      this.getUIContext().getPromptAction().showToast({ message: '备份恢复完成', duration: 1500 });
    } catch (err) {
      this.subStatus = `恢复失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runAllMediaChecks(): Promise<void> {
    if (this.mediaTesting) {
      return;
    }
    const ctx = this.uiContext();
    let mixedPort = 7890;
    if (ctx !== null) {
      try {
        if (this.api === null) {
          const secret = await loadControllerSecret(ctx);
          this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
        }
        const json = await this.api.getConfigsJson();
        if (json.ok && json.data !== undefined) {
          const parsed = parseKernelConfigText(json.data);
          if (parsed.ok && parsed.values !== undefined && parsed.values.mixedPort > 0) {
            mixedPort = parsed.values.mixedPort;
          }
        }
      } catch (_) {}
    }
    const usePort = CoreManager.getInstance().isInitialized() ? mixedPort : 0;
    this.mediaTesting = true;
    this.mediaDoneCount = 0;
    this.mediaStatus = usePort > 0
      ? `正在经由 127.0.0.1:${usePort} 检测 ${MEDIA_PLATFORM_SPECS.length} 项服务…`
      : `内核未运行，正在直连检测 ${MEDIA_PLATFORM_SPECS.length} 项服务…`;
    const initial = initialMediaUnlockRows();
    for (let i = 0; i < initial.length; i++) {
      initial[i].status = 'testing';
      initial[i].detail = '检测中…';
    }
    this.mediaRows = initial;
    for (let i = 0; i < MEDIA_PLATFORM_SPECS.length; i++) {
      const row = await probeMediaPlatform(MEDIA_PLATFORM_SPECS[i], usePort);
      const next = this.mediaRows.slice();
      next[i] = row;
      this.mediaRows = next;
      this.mediaDoneCount = i + 1;
    }
    let unlocked = 0;
    for (let i = 0; i < this.mediaRows.length; i++) {
      if (this.mediaRows[i].status === 'unlocked' || this.mediaRows[i].status === 'originals') {
        unlocked++;
      }
    }
    this.mediaTesting = false;
    this.mediaStatus = `检测完成：${unlocked} / ${MEDIA_PLATFORM_SPECS.length} 项可用或解锁`;
  }

  private async retestMediaRow(index: number): Promise<void> {
    if (index < 0 || index >= MEDIA_PLATFORM_SPECS.length) {
      return;
    }
    const usePort = CoreManager.getInstance().isInitialized() ? 7890 : 0;
    const loading = this.mediaRows.slice();
    loading[index] = {
      id: loading[index].id,
      name: loading[index].name,
      category: loading[index].category,
      status: 'testing',
      region: '',
      detail: '检测中…',
      latencyMs: 0
    };
    this.mediaRows = loading;
    const row = await probeMediaPlatform(MEDIA_PLATFORM_SPECS[index], usePort);
    const next = this.mediaRows.slice();
    next[index] = row;
    this.mediaRows = next;
  }

  private mediaStatusColor(status: string): ResourceColor {
    if (status === 'unlocked') return $r('app.color.native_success');
    if (status === 'originals') return $r('app.color.native_warning');
    if (status === 'blocked') return $r('app.color.native_error');
    return $r('app.color.native_muted');
  }

  private async readNetworkSections(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.networkConfigStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const mainPath = `${kernelHomeDir(ctx.filesDir)}/${MAIN_CONFIG_FILE}`;
    try {
      const text = new DeviceReloadIo().readText(mainPath);
      const ntp: NtpConfig = parseNtpConfig(text);
      this.ntpEnable = ntp.enable;
      this.ntpServer = ntp.server;
      this.ntpPort = String(ntp.port);
      this.ntpInterval = String(ntp.interval);
      this.hostsRows = parseHostsSection(text);
      this.tunnelRows = parseTunnelsSection(text);
      this.authRows = parseAuthSection(text);
      this.networkConfigStatus = `已读取：NTP ${ntp.enable ? '开启' : '关闭'} · ${this.hostsRows.length} Hosts · ${this.tunnelRows.length} 转发 · ${this.authRows.length} 认证`;
    } catch (err) {
      this.networkConfigStatus = `读取失败：${err instanceof Error ? err.message : String(err)}（先启动内核生成配置文件）`;
    }
  }

  private addAuthRow(): void {
    const user = this.authUserInput.trim();
    const pass = this.authPassInput;
    if (user.length === 0 || pass.length === 0 || user.includes(':')) {
      this.networkConfigStatus = '用户名与密码不能为空，且用户名不能包含冒号';
      return;
    }
    const next = this.authRows.filter((a: ProxyAuthAccount) => a.username !== user);
    next.push({ username: user, password: pass });
    this.authRows = next;
    this.authUserInput = '';
    this.authPassInput = '';
    this.networkConfigStatus = `已暂存代理认证账号 ${user}，点击「保存并热加载」生效`;
  }

  private removeAuthRow(username: string): void {
    this.authRows = this.authRows.filter((a: ProxyAuthAccount) => a.username !== username);
  }

  private addHostRow(): void {
    const domain = this.hostDomainInput.trim();
    const val = this.hostValueInput.trim();
    if (domain.length === 0 || val.length === 0) {
      this.networkConfigStatus = '请填写域名与目标 IP';
      return;
    }
    const next = this.hostsRows.filter((h: HostMappingRow) => h.domain !== domain);
    next.push({ domain: domain, value: val });
    this.hostsRows = next;
    this.hostDomainInput = '';
    this.hostValueInput = '';
    this.networkConfigStatus = `已暂存 Hosts ${domain} → ${val}，点击「保存并热加载」生效`;
  }

  private removeHostRow(domain: string): void {
    this.hostsRows = this.hostsRows.filter((h: HostMappingRow) => h.domain !== domain);
  }

  private addTunnelRow(): void {
    const net = TUNNEL_NETWORKS[this.tunnelNetIdx] ?? 'tcp/udp';
    const addr = this.tunnelAddrInput.trim();
    const target = this.tunnelTargetInput.trim();
    const proxy = this.tunnelProxyInput.trim();
    if (addr.length === 0 || target.length === 0 || proxy.length === 0) {
      this.networkConfigStatus = '请完整填写本地监听地址、远端目标与出站策略';
      return;
    }
    const next = this.tunnelRows.slice();
    next.push({ network: net, address: addr, target: target, proxy: proxy });
    this.tunnelRows = next;
    this.networkConfigStatus = `已暂存转发 ${net} ${addr} → ${target} (${proxy})，点击「保存并热加载」生效`;
  }

  private removeTunnelRow(index: number): void {
    const next: TunnelForwardRow[] = [];
    for (let i = 0; i < this.tunnelRows.length; i++) {
      if (i !== index) next.push(this.tunnelRows[i]);
    }
    this.tunnelRows = next;
  }

  private async saveNetworkSections(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let text = '';
    try {
      text = io.readText(mainPath);
    } catch (_) {
      this.networkConfigStatus = '读取失败：先启动内核生成配置文件';
      return;
    }
    const portNum = Number.parseInt(this.ntpPort.trim(), 10);
    const intNum = Number.parseInt(this.ntpInterval.trim(), 10);
    text = applyNtpConfig(text, {
      enable: this.ntpEnable,
      server: this.ntpServer,
      port: Number.isNaN(portNum) ? 123 : portNum,
      interval: Number.isNaN(intNum) ? 30 : intNum
    });
    text = applyHostsSection(text, this.hostsRows);
    text = applyTunnelsSection(text, this.tunnelRows);
    text = applyAuthSection(text, this.authRows);
    this.networkConfigStatus = '正在保存并热加载 NTP / Hosts / 转发 / 认证…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, text, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.networkConfigStatus = `保存失败：${outcome.error}`;
      return;
    }
    this.networkConfigStatus = outcome.promoted ? 'NTP / Hosts / 端口转发已保存并生效' : `已生效但写盘失败：${outcome.error}`;
  }

  private async startLogStream(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.logStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    if (!this.logSubscribed) {
      this.logSubscribed = true;
      core.subscribeEvents(this.onCoreLogFrame);
    }
    try {
      const raw = await core.invokeAction('getLogs');
      this.logs = parseCoreLogsJson(raw);
      await core.invokeAction('startLog');
      this.logStatus = `实时日志已连接（${this.logs.length} 条）`;
    } catch (err) {
      this.logStatus = `日志读取失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private stopLogStream(): void {
    if (!this.logSubscribed) {
      return;
    }
    this.logSubscribed = false;
    const core = CoreManager.getInstance();
    core.unsubscribeEvents(this.onCoreLogFrame);
    if (core.isInitialized()) {
      void core.invokeAction('stopLog').catch(() => {});
    }
  }

  private async clearCoreLogs(): Promise<void> {
    this.logs = [];
    const core = CoreManager.getInstance();
    if (core.isInitialized()) {
      try {
        await core.invokeAction('clearLogs');
      } catch (_) {}
    }
    this.logStatus = '日志已清空';
  }

  private visibleLogs(): CoreLogEntry[] {
    return filterCoreLogs(this.logs, this.logLevel, this.logQuery);
  }

  private showLogDetail(row: CoreLogEntry): void {
    const full = `[${formatLogClock(row.time)}] [${row.level.toUpperCase()}]\n${row.payload}`;
    this.getUIContext().getPromptAction().showDialog({
      title: '日志详情',
      message: full,
      buttons: [
        { text: '关闭', color: '#888888' },
        { text: '复制', color: '#4A6CF7' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        void this.copyPlainText(full, '日志内容');
      }
    }).catch(() => {});
  }

  private async exportVisibleLogs(): Promise<void> {
    const rows = this.visibleLogs();
    if (rows.length === 0) {
      this.logStatus = '当前没有可导出的日志';
      return;
    }
    const lines: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      lines.push(`[${formatLogClock(rows[i].time)}] [${rows[i].level.toUpperCase()}] ${rows[i].payload}`);
    }
    const outcome = await exportProfileToPicker('aquascope-core-logs.txt', lines.join('\n') + '\n');
    if (outcome.cancelled) {
      this.logStatus = '已取消导出日志';
      return;
    }
    this.logStatus = outcome.ok ? `已导出 ${rows.length} 条日志` : outcome.error;
  }

  private async runDnsQuery(): Promise<void> {
    const domain = this.diagDnsDomain.trim();
    if (domain.length === 0) {
      this.diagDnsStatus = '请输入要查询的域名';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagDnsStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagDnsStatus = '查询中…';
    try {
      const raw = await core.invokeAction('dnsQuery', buildDnsQueryRequest(domain, this.diagDnsType, this.diagDnsMode));
      const parsed = parseDnsQueryResult(raw);
      this.diagDnsResult = parsed;
      this.diagDnsStatus = parsed.ok
        ? `完成（${parsed.rcode} · ${parsed.elapsedMs} ms）`
        : `查询失败：${parsed.error}`;
    } catch (err) {
      this.diagDnsStatus = `查询异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runRouteTrace(): Promise<void> {
    const target = this.diagTraceTarget.trim();
    if (target.length === 0) {
      this.diagTraceStatus = '请输入目标域名或 IP';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagTraceStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagTraceStatus = '追踪中…';
    const portNum = Number.parseInt(this.diagTracePort.trim(), 10);
    try {
      const raw = await core.invokeAction(
        'routeTrace',
        buildRouteTraceRequest(target, this.diagTraceNetwork, Number.isNaN(portNum) ? 443 : portNum)
      );
      const parsed = parseRouteTraceResult(raw);
      this.diagTraceResult = parsed;
      this.diagTraceStatus = parsed.ok
        ? `匹配完成（检查 ${parsed.checked}/${parsed.total} 条 · ${parsed.elapsedMs} ms）`
        : `追踪失败：${parsed.error}`;
    } catch (err) {
      this.diagTraceStatus = `追踪异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async refreshCoreMemory(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.coreMemoryText = '-';
      this.toolboxStatus = '内核未启动，内存与缓存操作需在运行后执行';
      return;
    }
    try {
      const raw = await core.invokeAction('getMemory');
      this.coreMemoryText = formatCoreMemoryBytes(raw);
      this.toolboxStatus = `当前内核堆内存：${this.coreMemoryText}`;
    } catch (err) {
      this.toolboxStatus = `内存查询失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runMaintenanceAction(method: string, label: string, arg: string = ''): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.toolboxStatus = '内核未启动';
      return;
    }
    try {
      await core.invokeAction(method, arg);
      this.toolboxStatus = `${label}已完成`;
      if (method === 'forceGc') {
        await this.refreshCoreMemory();
      }
    } catch (err) {
      this.toolboxStatus = `${label}失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runDnsTrace(): Promise<void> {
    const domain = this.diagDnsTraceDomain.trim();
    if (domain.length === 0) {
      this.diagDnsTraceStatus = '请输入要追踪的域名';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagDnsTraceStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagDnsTraceStatus = '追踪 DNS 决策中…';
    try {
      const raw = await core.invokeAction('dnsTrace', buildDnsTraceRequest(domain));
      const parsed = parseDnsTraceResult(raw);
      this.diagDnsTraceResult = parsed;
      this.diagDnsTraceStatus = parsed.ok
        ? `完成（${parsed.route || '-'} · ${parsed.elapsedMs} ms）`
        : `追踪失败：${parsed.error}`;
    } catch (err) {
      this.diagDnsTraceStatus = `追踪异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runMrsPrepare(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagMrsStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagMrsStatus = '正在准备内置 MRS 规则集索引…';
    try {
      const raw = await core.invokeAction('mrsPrepare');
      this.diagMrsStatus = raw.trim().length > 0 ? `MRS 索引就绪：${raw.trim()}` : 'MRS 规则集索引已就绪';
    } catch (err) {
      this.diagMrsStatus = `准备失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runMrsLookup(): Promise<void> {
    const target = this.diagMrsTarget.trim();
    if (target.length === 0) {
      this.diagMrsStatus = '请输入要反查的域名或 IP';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagMrsStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagMrsStatus = '反查 MRS 规则集中…';
    try {
      const raw = await core.invokeAction('mrsLookup', buildMrsLookupRequest(target, true));
      const parsed = parseMrsLookupResult(raw);
      this.diagMrsResult = parsed;
      this.diagMrsStatus = parsed.ok
        ? `命中 ${parsed.matches.length} 个规则集（${parsed.elapsedMs} ms，点击条目可查看规则内容）`
        : `查询失败：${parsed.error}`;
    } catch (err) {
      this.diagMrsStatus = `查询异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async inspectMrsRuleSet(row: MrsMatchRow): Promise<void> {
    const file = row.file.trim().length > 0 ? row.file.trim() : `${row.name}.mrs`;
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      return;
    }
    try {
      const content = await core.invokeAction('mrsDump', file, 20000);
      if (content.trim().length === 0) {
        this.diagMrsStatus = `无法读取规则集 ${row.name}`;
        return;
      }
      const lines = content.trim().split(/\r?\n/);
      const preview = lines.slice(0, 30).join('\n') + (lines.length > 30 ? `\n…（共 ${lines.length} 条规则）` : '');
      this.getUIContext().getPromptAction().showDialog({
        title: `MRS 规则集：${row.name} (${lines.length})`,
        message: preview,
        buttons: [
          { text: '关闭', color: '#888888' },
          { text: '复制前 30 条', color: '#4A6CF7' }
        ]
      }).then((resp) => {
        if (resp.index === 1) {
          void this.copyPlainText(preview, `MRS ${row.name}`);
        }
      }).catch(() => {});
    } catch (err) {
      this.diagMrsStatus = `读取规则集异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async deriveAgePublicKey(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.ageStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    const sec = this.ageSecretKey.trim();
    if (sec.length === 0) {
      this.ageStatus = '请先粘贴 Age 私钥（AGE-SECRET-KEY-…）';
      return;
    }
    try {
      const pub = await core.invokeAction('convertAgeSecretKeyToPublicKey', sec);
      if (pub.trim().length > 0) {
        this.agePublicKey = pub.trim();
        this.ageStatus = '已根据私钥推导出对应公钥';
      } else {
        this.ageStatus = '私钥格式无效，无法推导公钥';
      }
    } catch (err) {
      this.ageStatus = `推导失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async refreshCoreStatus(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.coreStatus = null;
      this.delayHistoryText = '-';
      return;
    }
    try {
      const raw = await core.invokeAction('getCoreStatus');
      this.coreStatus = parseCoreStatusJson(raw);
    } catch (_) {}
    try {
      const usageRaw = await core.invokeAction('getDelayHistoryUsage');
      const usage: DelayHistoryUsageSummary = parseDelayHistoryUsageJson(usageRaw);
      this.delayHistoryText = `${usage.points} 条采样 · ${formatBytes(usage.sizeBytes, false)}`;
    } catch (_) {}
  }

  private async runStunTest(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagStunStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagStunStatus = '正在检测 NAT 类型（STUN）…';
    try {
      const req = buildStunTestRequest(this.diagStunServer, this.diagStunDirect ? 'DIRECT' : '');
      const raw = await core.invokeAction('startStunTest', req);
      const parsed = parseStunTestResult(raw);
      this.diagStunResult = parsed;
      this.diagStunStatus = parsed.ok
        ? `NAT 类型：${parsed.natType}${parsed.latencyMs >= 0 ? ` · ${parsed.latencyMs} ms` : ''}`
        : `检测失败：${parsed.error}`;
    } catch (err) {
      this.diagStunStatus = `检测异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runLocalPing(): Promise<void> {
    const target = this.diagPingTarget.trim();
    if (target.length === 0) {
      this.diagPingStatus = '请输入目标域名或 IP';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagPingStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagPingStatus = '正在执行 Ping 测试…';
    const portNum = Number.parseInt(this.diagPingPort.trim(), 10);
    try {
      const req = buildLocalPingRequest(
        target,
        this.diagPingProtocol,
        Number.isNaN(portNum) ? 443 : portNum,
        4
      );
      const raw = await core.invokeAction('startLocalPing', req);
      const parsed = parseLocalPingResult(raw);
      this.diagPingResult = parsed;
      this.diagPingStatus = parsed.ok
        ? `${parsed.received}/${parsed.sent} 响应 · 丢包 ${parsed.lossPct}% · 平均 ${parsed.avgMs} ms`
        : `测试失败：${parsed.error}`;
    } catch (err) {
      this.diagPingStatus = `测试异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runTraceroute(): Promise<void> {
    const target = this.diagTracerouteTarget.trim();
    if (target.length === 0) {
      this.diagTracerouteStatus = '请输入路由追踪目标';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.diagTracerouteStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.diagTracerouteStatus = '正在执行 Traceroute…';
    try {
      const req = buildTracerouteRequest(target, 20, 2);
      const raw = await core.invokeAction('startTraceroute', req);
      const parsed = parseTracerouteResult(raw);
      this.diagTracerouteResult = parsed;
      this.diagTracerouteStatus = parsed.ok
        ? `完成（${parsed.hops.length} 跳${parsed.reached > 0 ? ` · 第 ${parsed.reached} 跳到达` : ''}）`
        : `追踪失败：${parsed.error}`;
    } catch (err) {
      this.diagTracerouteStatus = `追踪异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runSpeedTest(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.speedStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    if (this.speedRunning) {
      return;
    }
    const provider = SPEED_PROVIDERS[this.speedProviderIdx] ?? 'cloudflare';
    const protocol = SPEED_PROTOCOLS[this.speedProtocolIdx] ?? 'h2';
    this.speedRunning = true;
    this.speedResult = null;
    this.speedStatus = `正在连接 ${provider.toUpperCase()} (${protocol.toUpperCase()}) 测速节点…`;
    if (!this.speedSubscribed) {
      this.speedSubscribed = true;
      core.subscribeEvents(this.onSpeedTestFrame);
    }
    try {
      const chosenServer = provider === 'speedtest' && this.speedServerIdx > 0 && this.speedServerIdx <= this.speedServers.length
        ? this.speedServers[this.speedServerIdx - 1]
        : null;
      const req = buildSpeedTestRequest(
        provider,
        protocol,
        this.speedDuration,
        this.speedStreams,
        this.speedDirect ? 'DIRECT' : '',
        chosenServer
      );
      const raw = await core.invokeAction('startSpeedTest', req, (this.speedDuration * 2 + 25) * 1000);
      const parsed = parseSpeedTestResult(raw);
      this.speedResult = parsed;
      this.speedStatus = parsed.ok
        ? `完成 · ↓ ${formatBitsPerSecond(parsed.downloadBps)} · ↑ ${formatBitsPerSecond(parsed.uploadBps)}`
        : `测速结束：${parsed.error}`;
    } catch (err) {
      this.speedStatus = `测速异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.speedRunning = false;
      if (this.speedSubscribed) {
        this.speedSubscribed = false;
        core.unsubscribeEvents(this.onSpeedTestFrame);
      }
    }
  }

  private speedServerSelectOptions(): SelectOption[] {
    const out: SelectOption[] = [{ value: '自动优选测速点' }];
    for (let i = 0; i < this.speedServers.length; i++) {
      out.push({ value: this.speedServers[i].label });
    }
    return out;
  }

  private speedServerLabel(): string {
    if (this.speedServerIdx > 0 && this.speedServerIdx <= this.speedServers.length) {
      return this.speedServers[this.speedServerIdx - 1].label;
    }
    return '自动优选测速点';
  }

  private async loadSpeedTestServers(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.speedStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    if (this.speedServersLoading) {
      return;
    }
    this.speedServersLoading = true;
    this.speedStatus = '正在探测 Speedtest 测速节点并测延迟…';
    try {
      const raw = await core.invokeAction('getSpeedTestServers', buildSpeedTestServersRequest(this.speedDirect ? 'DIRECT' : '', ''), 25000);
      const servers = parseSpeedTestServersJson(raw);
      this.speedServers = servers;
      this.speedServerIdx = servers.length > 0 ? 1 : 0;
      this.speedStatus = servers.length > 0
        ? `已获取 ${servers.length} 个可用测速节点，已默认选中延迟最低节点`
        : '未获取到可用测速节点，将使用自动优选';
    } catch (err) {
      this.speedStatus = `拉取节点失败：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.speedServersLoading = false;
    }
  }

  private async cancelSpeedTest(): Promise<void> {
    const core = CoreManager.getInstance();
    if (core.isInitialized()) {
      try {
        await core.invokeAction('cancelSpeedTest');
      } catch (_) {}
    }
    this.speedRunning = false;
    this.speedStatus = '已取消测速';
  }

  private async runGeoIpLookup(): Promise<void> {
    const ip = this.geoLookupIp.trim();
    if (ip.length === 0) {
      this.geoLookupStatus = '请输入要查询的 IPv4 / IPv6 地址';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.geoLookupStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    try {
      const code = await core.invokeAction('getCountryCode', ip);
      const clean = code.trim();
      this.geoLookupStatus = clean.length > 0 ? `${ip} → 国家/地区代码：${clean}` : `${ip} → 未命中 GeoIP 记录`;
    } catch (err) {
      this.geoLookupStatus = `查询失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runIperfClient(): Promise<void> {
    const host = this.iperfHost.trim();
    if (host.length === 0) {
      this.iperfStatus = '请输入 iPerf3 服务端地址';
      return;
    }
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.iperfStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    if (this.iperfRunning) {
      return;
    }
    const portNum = Number.parseInt(this.iperfPort.trim(), 10);
    const proto = IPERF_PROTOCOLS[this.iperfProtoIdx] ?? 'tcp';
    const dir = IPERF_DIRECTIONS[this.iperfDirIdx] ?? 'bidir';
    this.iperfRunning = true;
    this.iperfResult = null;
    this.iperfStatus = `正在连接 ${host}:${Number.isNaN(portNum) ? 5201 : portNum} (${proto.toUpperCase()})…`;
    try {
      const req = buildIperfClientRequest(
        host,
        Number.isNaN(portNum) ? 5201 : portNum,
        proto,
        dir,
        this.iperfParallel,
        this.iperfDuration
      );
      const raw = await core.invokeAction('startIperfClient', req, (this.iperfDuration * 2 + 20) * 1000);
      const parsed = parseIperfClientResult(raw);
      this.iperfResult = parsed;
      this.iperfStatus = parsed.ok
        ? `完成 · ↑ ${formatBitsPerSecond(parsed.uploadBps)} · ↓ ${formatBitsPerSecond(parsed.downloadBps)}`
        : `压测失败：${parsed.error}`;
    } catch (err) {
      this.iperfStatus = `压测异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.iperfRunning = false;
    }
  }

  private async cancelIperfClient(): Promise<void> {
    const core = CoreManager.getInstance();
    if (core.isInitialized()) {
      try {
        await core.invokeAction('cancelIperfClient');
      } catch (_) {}
    }
    this.iperfRunning = false;
    this.iperfStatus = '已取消 iPerf3 压测';
  }

  private async toggleIperfServer(enable: boolean): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.iperfServerRunning = false;
      this.iperfServerStatus = '内核未启动，无法开启本地 iPerf3 服务端';
      return;
    }
    if (!enable) {
      try {
        await core.invokeAction('stopIperfServer');
      } catch (_) {}
      this.iperfServerRunning = false;
      this.iperfServerStatus = '本地 iPerf3 服务端已停止';
      return;
    }
    const portNum = Number.parseInt(this.iperfPort.trim(), 10);
    try {
      const raw = await core.invokeAction('startIperfServer', buildIperfServerRequest(Number.isNaN(portNum) ? 5201 : portNum));
      const info = parseIperfServerInfo(raw);
      if (info.ok) {
        this.iperfServerRunning = true;
        this.iperfServerStatus = `本地监听端口 ${info.port}（TCP${info.udp ? ' + UDP' : ''}）`;
      } else {
        this.iperfServerRunning = false;
        this.iperfServerStatus = `启动失败：${info.error}`;
      }
    } catch (err) {
      this.iperfServerRunning = false;
      this.iperfServerStatus = `启动异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async loadProviders(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.providers = [];
      this.resourcesStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.resourcesStatus = '正在读取外部提供者…';
    try {
      const raw = await core.invokeAction('getExternalProviders');
      this.providers = parseExternalProvidersJson(raw);
      this.resourcesStatus = this.providers.length > 0
        ? `共 ${this.providers.length} 个外部提供者`
        : '当前配置未定义外部 Proxy/Rule Provider';
    } catch (err) {
      this.resourcesStatus = `读取提供者失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async updateProvider(name: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.resourcesStatus = '内核未启动';
      return;
    }
    this.resourcesStatus = `正在更新 ${name}…`;
    try {
      const errMsg = await core.invokeAction('updateExternalProvider', name);
      if (errMsg.trim().length > 0) {
        this.resourcesStatus = `更新 ${name} 失败：${errMsg.trim()}`;
        return;
      }
      await this.loadProviders();
      this.resourcesStatus = `已更新提供者 ${name}`;
    } catch (err) {
      this.resourcesStatus = `更新 ${name} 异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async updateGeoDb(spec: GeoDbSpec): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.resourcesStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.resourcesStatus = `正在更新 ${spec.fileName}…`;
    try {
      const errMsg = await core.invokeAction('updateGeoData', buildUpdateGeoDataRequest(spec.geoType, spec.fileName), 60000);
      this.resourcesStatus = errMsg.trim().length > 0
        ? `更新 ${spec.fileName} 失败：${errMsg.trim()}`
        : `已更新 ${spec.fileName}`;
    } catch (err) {
      this.resourcesStatus = `更新 ${spec.fileName} 异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async updateAllProviders(): Promise<void> {
    if (this.resourceBusy || this.providers.length === 0) {
      return;
    }
    this.resourceBusy = true;
    this.resourceTotal = this.providers.length;
    this.resourceDone = 0;
    for (let i = 0; i < this.providers.length; i++) {
      await this.updateProvider(this.providers[i].name);
      this.resourceDone = i + 1;
    }
    this.resourceBusy = false;
    this.resourcesStatus = `已完成全部 ${this.providers.length} 个提供者更新`;
  }

  private async updateAllGeoDbs(): Promise<void> {
    if (this.resourceBusy) {
      return;
    }
    this.resourceBusy = true;
    this.resourceTotal = GEO_DB_SPECS.length;
    this.resourceDone = 0;
    for (let i = 0; i < GEO_DB_SPECS.length; i++) {
      await this.updateGeoDb(GEO_DB_SPECS[i]);
      this.resourceDone = i + 1;
    }
    this.resourceBusy = false;
    this.resourcesStatus = '已完成全部 Geo 数据库更新';
  }

  private async sideLoadProvider(name: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.resourcesStatus = '内核未启动，无法侧载提供者文件';
      return;
    }
    const picked = await importProfileFromPicker();
    if (picked.cancelled) {
      this.resourcesStatus = '已取消选择侧载文件';
      return;
    }
    if (!picked.ok) {
      this.resourcesStatus = picked.error;
      return;
    }
    this.resourcesStatus = `正在侧载本地文件至 ${name}…`;
    try {
      const errMsg = await core.invokeAction('sideLoadExternalProvider', buildSideLoadProviderRequest(name, picked.content));
      if (errMsg.trim().length > 0) {
        this.resourcesStatus = `侧载 ${name} 失败：${errMsg.trim()}`;
        return;
      }
      await this.loadProviders();
      this.resourcesStatus = `已成功将 ${picked.fileName} 侧载至 ${name}`;
    } catch (err) {
      this.resourcesStatus = `侧载异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async inspectProviderContent(name: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.resourcesStatus = '内核未启动，无法查看提供者内容';
      return;
    }
    this.resourcesStatus = `正在解析 ${name} 内容…`;
    try {
      const content = await core.invokeAction('parseExternalProviderContent', name, 15000);
      if (content.trim().length === 0) {
        this.resourcesStatus = `${name} 内容为空`;
        return;
      }
      const lines = content.trim().split(/\r?\n/);
      const preview = lines.slice(0, 35).join('\n') + (lines.length > 35 ? `\n…（共 ${lines.length} 行）` : '');
      this.resourcesStatus = `已读取 ${name}（共 ${lines.length} 行）`;
      this.getUIContext().getPromptAction().showDialog({
        title: `提供者内容：${name} (${lines.length} 行)`,
        message: preview,
        buttons: [
          { text: '关闭', color: '#888888' },
          { text: '复制预览', color: '#4A6CF7' }
        ]
      }).then((resp) => {
        if (resp.index === 1) {
          void this.copyPlainText(preview, `${name} 内容`);
        }
      }).catch(() => {});
    } catch (err) {
      this.resourcesStatus = `解析失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async loadTrafficStats(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.trafficStats = null;
      this.trafficStatsStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    this.trafficStatsStatus = '读取流量统计中…';
    try {
      const raw = await core.invokeAction('getTrafficStats', buildTrafficStatsRequest(20));
      const parsed = parseTrafficStatsJson(raw);
      this.trafficStats = parsed;
      this.trafficStatsStatus = parsed.ok
        ? `统计自 ${parsed.since.length > 0 ? parsed.since : '本次运行'} · 规则命中 ${parsed.ruleHits} 次`
        : '暂无持久化流量统计';
    } catch (err) {
      this.trafficStatsStatus = `读取统计失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async clearTrafficStats(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.trafficStatsStatus = '内核未启动';
      return;
    }
    try {
      await core.invokeAction('clearTrafficStats');
      await this.loadTrafficStats();
      this.trafficStatsStatus = '已清空流量统计';
    } catch (err) {
      this.trafficStatsStatus = `清空失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private activeTrafficRows(): TrafficRankRow[] {
    if (this.trafficStats === null) {
      return [];
    }
    if (this.trafficStatsTab === 'nodes') {
      return this.trafficStats.nodes;
    }
    if (this.trafficStatsTab === 'rules') {
      return this.trafficStats.rules;
    }
    return this.trafficStats.hosts;
  }

  private trafficTabLabel(tab: string): string {
    if (tab === 'nodes') {
      return '按节点';
    }
    if (tab === 'rules') {
      return '按规则';
    }
    return '按域名';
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
    this.rules = buildRuleRows(res.data.rules, 100);
    this.ruleStatus = `显示前 ${this.rules.length} / ${res.data.rules.length} 条规则`;
    this.loadYamlRules(ctx);
    // Refresh selectable target policy groups from live /proxies
    try {
      const proxiesRes = await this.api.getProxies();
      if (proxiesRes.ok && proxiesRes.data !== undefined) {
        const nextTargets: string[] = DEFAULT_RULE_TARGETS.slice();
        const names = Object.keys(proxiesRes.data.proxies);
        for (let i = 0; i < names.length; i++) {
          const item = proxiesRes.data.proxies[names[i]];
          if (item !== undefined && item.all !== undefined && item.all.length > 0 && nextTargets.indexOf(names[i]) < 0) {
            nextTargets.push(names[i]);
          }
        }
        this.ruleTargets = nextTargets;
        if (this.ruleTargetIdx >= this.ruleTargets.length) {
          this.ruleTargetIdx = 0;
        }
      }
    } catch (_) {}
  }

  private visibleRules(): RuleRow[] {
    const q = this.ruleQuery.trim().toLowerCase();
    const pf = this.rulePolicyFilter;
    return this.rules.filter((row: RuleRow) => {
      if (pf === 'DIRECT' && row.proxy.toUpperCase() !== 'DIRECT') {
        return false;
      }
      if (pf === 'REJECT' && !row.proxy.toUpperCase().startsWith('REJECT')) {
        return false;
      }
      if (pf === 'PROXY' && (row.proxy.toUpperCase() === 'DIRECT' || row.proxy.toUpperCase().startsWith('REJECT'))) {
        return false;
      }
      if (q.length === 0) {
        return true;
      }
      return row.type.toLowerCase().includes(q) ||
        row.payload.toLowerCase().includes(q) ||
        row.proxy.toLowerCase().includes(q);
    });
  }

  private async addCustomRule(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.ruleStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const ruleType = CUSTOM_RULE_TYPES[this.ruleTypeIdx] ?? 'DOMAIN-SUFFIX';
    const target = this.ruleTargets[this.ruleTargetIdx] ?? 'PROXY';
    const built = buildCustomRuleLine(ruleType, this.rulePayload, target, this.ruleNoResolve);
    if (!built.ok) {
      this.ruleStatus = built.reason;
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current = '';
    try {
      current = io.readText(mainPath);
    } catch (_) {
      this.ruleStatus = '请先启动内核生成配置文件后再添加自定义规则';
      return;
    }
    const updatedYaml = prependCustomRuleToYaml(current, built.line);
    this.ruleStatus = '写入规则并热加载中…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, updatedYaml, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.ruleStatus = `添加规则失败：${outcome.error}`;
      return;
    }
    this.rulePayload = '';
    this.ruleStatus = `已添加规则 ${built.line} 并热加载`;
    this.loadYamlRules(ctx);
    await this.readRules();
  }

  private loadYamlRules(ctx: common.UIAbilityContext): void {
    try {
      const mainPath = `${kernelHomeDir(ctx.filesDir)}/${MAIN_CONFIG_FILE}`;
      const io = new DeviceReloadIo();
      if (io.exists(mainPath)) {
        this.yamlRules = parseYamlRules(io.readText(mainPath));
      } else {
        this.yamlRules = [];
      }
    } catch (_) {
      this.yamlRules = [];
    }
  }

  private confirmDeleteYamlRule(index: number, ruleText: string): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '删除自定义规则',
      message: `确认从配置文件中移除规则？\n${ruleText}`,
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '删除', color: '#E53935' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        void this.deleteYamlRuleAt(index);
      }
    }).catch(() => {});
  }

  private async deleteYamlRuleAt(index: number): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current = '';
    try {
      current = io.readText(mainPath);
    } catch (_) {
      this.ruleStatus = '读取配置文件失败';
      return;
    }
    const updatedYaml = removeYamlRuleAt(current, index);
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, updatedYaml, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.ruleStatus = `删除规则失败：${outcome.error}`;
      return;
    }
    this.ruleStatus = `已删除配置规则 #${index + 1} 并热加载`;
    this.loadYamlRules(ctx);
    await this.readRules();
  }

  private toSelectOptions(items: string[]): SelectOption[] {
    const out: SelectOption[] = [];
    for (let i = 0; i < items.length; i++) {
      out.push({ value: items[i] });
    }
    return out;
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

  private confirmRemoveProfile(record: ProfileRecord): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '确认删除配置',
      message: `确定删除配置「${record.name}」吗？该操作不可恢复。`,
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '删除', color: '#E53935' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        this.removeProfile(record);
      }
    }).catch(() => {});
  }

  private confirmClearTrafficStats(): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '清空流量统计',
      message: '将清空持久化域名、节点与规则流量排行记录。',
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '清空', color: '#E53935' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        void this.clearTrafficStats();
      }
    }).catch(() => {});
  }

  private async generateAgeKeys(): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.ageStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    const kind = AGE_KEY_KINDS[this.ageKeyKindIdx] ?? 'x25519';
    this.ageStatus = `正在生成 ${kind} 密钥对…`;
    try {
      const raw = await core.invokeAction('generateAgeKeyPair', kind);
      const parsed: AgeKeyPairSummary = parseAgeKeyPairResult(raw);
      if (!parsed.ok) {
        this.ageStatus = `生成失败：${parsed.error}`;
        return;
      }
      this.agePublicKey = parsed.publicKey;
      this.ageSecretKey = parsed.secretKey;
      this.ageStatus = `已生成 ${kind} 密钥对（私钥仅保存在当前页面内存）`;
    } catch (err) {
      this.ageStatus = `生成异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async runAgeCrypt(mode: string): Promise<void> {
    const core = CoreManager.getInstance();
    if (!core.isInitialized()) {
      this.ageStatus = '内核未启动，请先在首页建立连接';
      return;
    }
    const key = mode === 'encrypt' ? this.agePublicKey.trim() : this.ageSecretKey.trim();
    if (key.length === 0) {
      this.ageStatus = mode === 'encrypt' ? '请先生成或填写公钥' : '请先生成或填写私钥';
      return;
    }
    if (this.ageInputText.trim().length === 0) {
      this.ageStatus = '请先输入待加解密文本';
      return;
    }
    try {
      const req = buildAgeCryptRequest(mode, this.ageInputText, [key]);
      const raw = await core.invokeAction('ageCrypt', req);
      const parsed: AgeCryptSummary = parseAgeCryptResult(raw);
      if (!parsed.ok) {
        this.ageStatus = `${mode === 'encrypt' ? '加密' : '解密'}失败：${parsed.error}`;
        return;
      }
      this.ageOutputText = parsed.data;
      this.ageStatus = `${mode === 'encrypt' ? '加密' : '解密'}完成（${parsed.data.length} 字符）`;
    } catch (err) {
      this.ageStatus = `操作异常：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async copyPlainText(text: string, label: string): Promise<void> {
    if (text.trim().length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      await pasteboard.getSystemPasteboard().setData(data);
      this.getUIContext().getPromptAction().showToast({ message: `已复制${label}`, duration: 1500 });
    } catch (_) {}
  }

  private async readSniffer(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.snifferStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const mainPath = `${kernelHomeDir(ctx.filesDir)}/${MAIN_CONFIG_FILE}`;
    try {
      const cfg: SnifferConfig = parseSnifferConfig(new DeviceReloadIo().readText(mainPath));
      this.snifferEnable = cfg.enable;
      this.snifferForceDns = cfg.forceDnsMapping;
      this.snifferPureIp = cfg.parsePureIp;
      this.snifferOverrideDst = cfg.overrideDestination;
      this.snifferHttp = cfg.sniffHttp;
      this.snifferTls = cfg.sniffTls;
      this.snifferQuic = cfg.sniffQuic;
      this.snifferSkipDomains = cfg.skipDomains.join(', ');
      this.snifferStatus = cfg.enable ? '已读取当前配置（域名嗅探已启用）' : '已读取当前配置（域名嗅探未启用）';
    } catch (err) {
      this.snifferStatus = `读取失败：${err instanceof Error ? err.message : String(err)}（先启动内核生成配置文件）`;
    }
  }

  private async saveSniffer(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.snifferStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current = '';
    try {
      current = io.readText(mainPath);
    } catch (_) {
      this.snifferStatus = '读取失败：先启动内核生成配置文件';
      return;
    }
    const next = applySnifferConfig(current, {
      enable: this.snifferEnable,
      forceDnsMapping: this.snifferForceDns,
      parsePureIp: this.snifferPureIp,
      overrideDestination: this.snifferOverrideDst,
      sniffHttp: this.snifferHttp,
      sniffTls: this.snifferTls,
      sniffQuic: this.snifferQuic,
      skipDomains: parseCsvOrLines(this.snifferSkipDomains)
    });
    this.snifferStatus = '保存并热加载 Sniffer 中…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, next, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.snifferStatus = `保存失败：${outcome.error}`;
      return;
    }
    this.snifferStatus = outcome.promoted ? '域名嗅探配置已保存并生效' : `已生效但写盘失败：${outcome.error}`;
  }

  private async readTunConfig(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.tunStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const mainPath = `${kernelHomeDir(ctx.filesDir)}/${MAIN_CONFIG_FILE}`;
    try {
      const cfg: TunSectionConfig = parseTunSection(new DeviceReloadIo().readText(mainPath));
      this.tunEnable = cfg.enable;
      const idx = TUN_STACK_OPTIONS.indexOf(cfg.stack);
      this.tunStackIdx = idx >= 0 ? idx : 0;
      this.tunMtu = cfg.mtu;
      this.tunAutoRoute = cfg.autoRoute;
      this.tunStrictRoute = cfg.strictRoute;
      this.tunAutoDetect = cfg.autoDetectInterface;
      this.tunDisableIcmp = cfg.disableIcmpForwarding;
      this.tunDnsHijack = cfg.dnsHijack.join(', ');
      this.tunRouteExclude = cfg.routeExcludeAddress.join(', ');
      this.tunStatus = `当前 TUN：${cfg.stack} · MTU ${cfg.mtu}`;
    } catch (err) {
      this.tunStatus = `读取失败：${err instanceof Error ? err.message : String(err)}（先建立一次连接以生成配置文件）`;
    }
  }

  private async saveTunConfig(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.tunStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current = '';
    try {
      current = io.readText(mainPath);
    } catch (_) {
      this.tunStatus = '读取失败：请先在首页建立一次连接以生成配置文件';
      return;
    }
    const next = applyTunSection(current, {
      enable: this.tunEnable,
      stack: TUN_STACK_OPTIONS[this.tunStackIdx] ?? 'gvisor',
      mtu: this.tunMtu,
      autoRoute: this.tunAutoRoute,
      strictRoute: this.tunStrictRoute,
      autoDetectInterface: this.tunAutoDetect,
      disableIcmpForwarding: this.tunDisableIcmp,
      dnsHijack: parseCsvOrLines(this.tunDnsHijack),
      routeExcludeAddress: parseCsvOrLines(this.tunRouteExclude)
    });
    this.tunStatus = '保存 TUN 配置并热加载中…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, next, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.tunStatus = `保存失败：${outcome.error}`;
      return;
    }
    this.tunStatus = outcome.promoted
      ? 'TUN 配置已保存（MTU/网络栈变更将在下次重连生效）'
      : `已热加载但写盘失败：${outcome.error}`;
    try {
      this.getUIContext().getPromptAction().showToast({ message: 'TUN 配置已保存', duration: 1500 });
    } catch (_) {}
  }

  private applyDnsPreset(preset: string): void {
    this.dnsEnable = true;
    this.dnsDefaultServers = '223.5.5.5, 119.29.29.29';
    if (preset === 'doh') {
      this.dnsModeIdx = 0;
      this.dnsServers = 'https://dns.alidns.com/dns-query, https://doh.pub/dns-query';
      this.dnsFallback = 'https://1.1.1.1/dns-query, tls://8.8.8.8:853';
      this.dnsStatus = '已填入国内 DoH + 海外加密回落预设，点击保存生效';
    } else {
      this.dnsModeIdx = 1;
      this.dnsServers = '223.5.5.5, 119.29.29.29';
      this.dnsFallback = '1.1.1.1, 8.8.8.8';
      this.dnsStatus = '已填入 Redir-Host 预设，点击保存生效';
    }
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
      const cfg: DnsAdvancedConfig = parseDnsAdvanced(io.readText(mainPath));
      this.dnsEnable = cfg.enable;
      this.dnsModeIdx = cfg.enhancedMode === 'redir-host' ? 1 : 0;
      this.dnsIpv6 = cfg.ipv6;
      this.dnsRespectRules = cfg.respectRules;
      this.dnsFakeIpRange = cfg.fakeIpRange;
      this.dnsDefaultServers = cfg.defaultNameserver.join(', ');
      this.dnsServers = cfg.nameserver.join(', ');
      this.dnsFallback = cfg.fallback.join(', ');
      this.dnsFakeIpFilter = cfg.fakeIpFilter.join(', ');
      this.dnsStatus = `当前 ${cfg.nameserver.length} 个主 DNS · ${cfg.enhancedMode}`;
    } catch (err) {
      const message: string = err instanceof Error ? err.message : String(err);
      this.dnsStatus = `读取失败：${message}（先启动内核以生成配置文件）`;
    }
  }

  private async saveDns(): Promise<void> {
    const ctx = this.uiContext();
    if (ctx === null) {
      this.dnsStatus = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (this.api === null) {
      const secret = await loadControllerSecret(ctx);
      this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    }
    const api = this.api;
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
    let next: string = '';
    try {
      next = applyDnsAdvanced(current, {
        enable: this.dnsEnable,
        enhancedMode: DNS_MODES[this.dnsModeIdx] ?? 'fake-ip',
        ipv6: this.dnsIpv6,
        respectRules: this.dnsRespectRules,
        fakeIpRange: this.dnsFakeIpRange,
        defaultNameserver: parseCsvOrLines(this.dnsDefaultServers),
        nameserver: parseCsvOrLines(this.dnsServers),
        fallback: parseCsvOrLines(this.dnsFallback),
        fakeIpFilter: parseCsvOrLines(this.dnsFakeIpFilter)
      });
    } catch (err) {
      this.dnsStatus = err instanceof Error ? err.message : String(err);
      return;
    }
    this.dnsStatus = '热加载中…';
    const hot: HotReload = await loadHotReload(ctx);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, next, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.dnsStatus = `失败 ${outcome.status} ${outcome.error}` + (hot.ok ? '' : `（${hot.reason}）`);
      return;
    }
    this.dnsStatus = outcome.promoted ? 'DNS 高级配置已保存并生效' : `已生效但写盘失败：${outcome.error}`;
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
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([$r('app.color.native_text')])
      }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .accessibilityText('返回')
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
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .height(38)
      .padding({ left: 16, right: 16 })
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
        this.chip('复制控制器地址', false, () => { void this.copyPlainText(`http://127.0.0.1:${CONTROLLER_ENDPOINT_PORT}`, '控制器地址'); })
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
          Select(this.toSelectOptions(row.options))
            .selected(Math.max(0, row.options.indexOf(row.value)))
            .value(row.value)
            .font({ size: NativeUiTheme.CAPTION })
            .layoutWeight(1)
            .onSelect((_idx: number, val: string) => this.editSetting(row.key, val))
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
      ForEach(this.visibleRules(), (row: RuleRow) => {
        this.ruleRow(row)
      }, (row: RuleRow) => `rule-${row.index}-${row.disabled}`)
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
                  Button(appearanceLabel(mode), { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.BODY_MEDIUM)
                    .height(38)
                    .padding({ left: 16, right: 16 })
                    .fontColor(this.appearanceMode === mode ? Color.White : $r('app.color.native_text'))
                    .backgroundColor(this.appearanceMode === mode ?
                      $r('app.color.native_primary') : $r('app.color.native_track'))
                    .onClick(() => this.chooseAppearance(mode))
                }, (mode: AppearanceMode) => `${mode}-${this.appearanceMode}`)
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
            Column({ space: 10 }) {
              Text('代理行为与测速偏好').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text')).width('100%')
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('网络切换快速响应 (QuickResponse)').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text'))
                  Text('切 Wi-Fi / 蜂窝时自动重置连接与 DNS 解析器').fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.prefQuickResponse })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => { this.prefQuickResponse = isOn; })
              }.width('100%').alignItems(VerticalAlign.Center)
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('切换节点自动断开旧连接').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text'))
                  Text('策略页切换节点后立即清理该策略组旧会话').fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.prefCloseOnSwitch })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => { this.prefCloseOnSwitch = isOn; })
              }.width('100%').alignItems(VerticalAlign.Center)
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('仅统计代理流量').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text'))
                  Text('流量统计排除 DIRECT 直连会话').fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.prefOnlyStatsProxy })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => { this.prefOnlyStatsProxy = isOn; })
              }.width('100%').alignItems(VerticalAlign.Center)
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('记录节点延迟历史').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text'))
                  Text('用于策略页延迟稳定性评分与排行').fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.prefDelayHistory })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => { this.prefDelayHistory = isOn; })
              }.width('100%').alignItems(VerticalAlign.Center)
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('定期自动更新订阅').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text'))
                  Text('到达设定间隔后自动检查并提示更新 URL 订阅').fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                Toggle({ type: ToggleType.Switch, isOn: this.prefAutoUpdateSub })
                  .selectedColor($r('app.color.native_primary'))
                  .onChange((isOn: boolean) => { this.prefAutoUpdateSub = isOn; })
              }.width('100%').alignItems(VerticalAlign.Center)
              if (this.prefAutoUpdateSub) {
                Row({ space: 12 }) {
                  Text('自动更新间隔').fontSize(NativeUiTheme.CAPTION)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  Select([
                    { value: '每 6 小时' },
                    { value: '每 12 小时' },
                    { value: '每 24 小时' },
                    { value: '每 72 小时' }
                  ])
                    .selected(this.prefAutoUpdateHoursIdx)
                    .value(`每 ${AUTO_UPDATE_HOUR_OPTIONS[this.prefAutoUpdateHoursIdx] ?? 24} 小时`)
                    .font({ size: NativeUiTheme.CAPTION })
                    .onSelect((idx: number) => { this.prefAutoUpdateHoursIdx = idx; })
                }.width('100%').alignItems(VerticalAlign.Center)
              }
              Text('测速 URL').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).width('100%')
              Row({ space: 6 }) {
                ForEach(TEST_URL_PRESETS, (preset: TestUrlPreset) => {
                  Button(preset.label, { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                    .fontColor(this.prefTestUrl === preset.url ? Color.White : $r('app.color.native_text'))
                    .backgroundColor(this.prefTestUrl === preset.url
                      ? $r('app.color.native_primary') : $r('app.color.native_track'))
                    .onClick(() => { this.prefTestUrl = preset.url; })
                }, (preset: TestUrlPreset) => `${preset.label}-${this.prefTestUrl}`)
              }.width('100%')
              TextInput({ text: this.prefTestUrl, placeholder: DEFAULT_TEST_URL })
                .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12)
                .backgroundColor($r('app.color.native_track'))
                .onChange((text: string) => { this.prefTestUrl = text; })
              Row({ space: 8 }) {
                this.chip('保存代理偏好', true, () => { void this.saveProxyPreferences(); })
              }.width('100%')
              if (this.prefStatus.length > 0) {
                Text(this.prefStatus).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              }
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
              this.sectionTitle('配置与订阅管理')
            }
            Column({ space: 10 }) {
              TextInput({ text: this.subName, placeholder: '配置名称（可选，默认取主机名）' })
                .fontSize(NativeUiTheme.BODY_MEDIUM)
                .height(NativeUiTheme.SEARCH_HEIGHT)
                .borderRadius(NativeUiTheme.RADIUS_PILL)
                .backgroundColor($r('app.color.native_surface'))
                .border({ width: 1, color: $r('app.color.native_border') })
                .onChange((text: string) => { this.subName = text; })
              TextInput({ text: this.subUrl, placeholder: 'https://…（Clash YAML 订阅）' })
                .fontSize(NativeUiTheme.BODY_MEDIUM)
                .height(NativeUiTheme.SEARCH_HEIGHT)
                .borderRadius(NativeUiTheme.RADIUS_PILL)
                .backgroundColor($r('app.color.native_surface'))
                .border({ width: 1, color: $r('app.color.native_border') })
                .onChange((text: string) => { this.subUrl = text; })
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('导入 / 更新订阅', true, () => { void this.updateSubscription(); })
                this.chip('扫码导入', false, () => { void this.scanSubscriptionQr(); })
                this.chip('导入本地文件', false, () => { void this.importLocalProfileFile(); })
                if (this.profiles.length > 0) {
                  this.chip('全部更新订阅', false, () => { void this.refreshAllUrlProfiles(); })
                }
              }.width('100%')
              if (this.subBatchBusy) {
                Row({ space: 8 }) {
                  LoadingProgress().width(18).height(18).color($r('app.color.native_primary'))
                  Progress({ value: this.subBatchDone, total: Math.max(1, this.subBatchTotal), type: ProgressType.Linear })
                    .layoutWeight(1).color($r('app.color.native_primary'))
                }.width('100%').alignItems(VerticalAlign.Center)
              }
              TextArea({ text: this.subPaste, placeholder: '粘贴 Clash YAML 或单条/多条节点分享链接（vless:// / vmess:// / ss:// / trojan:// / hysteria2:// / wg://）' })
                .fontSize(NativeUiTheme.CAPTION)
                .height(96)
                .borderRadius(12)
                .backgroundColor($r('app.color.native_surface'))
                .border({ width: 1, color: $r('app.color.native_border') })
                .onChange((text: string) => { this.subPaste = text; })
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('保存 YAML 并激活', false, () => { void this.savePastedProfile(); })
                this.chip('校验 YAML', false, () => { void this.validatePastedYaml(); })
                this.chip('Age 解密配置', false, () => { this.showSubAgeDecrypt = !this.showSubAgeDecrypt; })
                this.chip('解析并预览节点', false, () => { void this.importNodeShareLinks(); })
                this.chip('一键注册 Cloudflare WARP', false, () => { void this.registerWarpProfile(); })
                this.chip('预览当前生效配置', false, () => this.previewRuntimeYaml())
                this.chip('导出全部备份', false, () => { void this.exportFullBackup(); })
                this.chip('从备份恢复', false, () => { void this.restoreFullBackup(); })
                if (this.selectedMergeIds.length >= 2) {
                  this.chip(`合并所选配置 (${this.selectedMergeIds.length})`, true, () => { void this.mergeSelectedProfiles(); })
                }
              }.width('100%')
              if (this.showSubAgeDecrypt || this.subPaste.includes('BEGIN AGE ENCRYPTED')) {
                Row({ space: 8 }) {
                  TextInput({ text: this.subAgeKey, placeholder: '输入 AGE-SECRET-KEY-1… 私钥' })
                    .type(InputType.Password)
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_surface'))
                    .border({ width: 1, color: $r('app.color.native_border') })
                    .onChange((text: string) => { this.subAgeKey = text; })
                  Button('解密', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(36)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => { void this.decryptPastedAgeConfig(); })
                }.width('100%').alignItems(VerticalAlign.Center)
              }
              if (this.previewNodes.length > 0) {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    Text(`已解析节点预览 (${this.previewNodes.length})`).fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('保存并激活', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                      .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                      .onClick(() => { void this.savePreviewNodesAsProfile(); })
                    Button('取消', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                      .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => { this.previewNodes = []; this.previewNodeDelays = {}; })
                  }.width('100%').alignItems(VerticalAlign.Center)
                  ForEach(this.previewNodes.slice(0, 30), (node: Record<string, Object>, idx: number) => {
                    Row({ space: 8 }) {
                      Text(this.previewNodeLabel(node, idx)).fontSize(NativeUiTheme.MICRO)
                        .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      if ((this.previewNodeDelays[`n_${idx}`] ?? '').length > 0) {
                        Text(this.previewNodeDelays[`n_${idx}`]).fontSize(NativeUiTheme.MICRO)
                          .fontColor($r('app.color.native_primary'))
                      }
                      Button('测活', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                        .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                        .onClick(() => { void this.probePreviewNode(idx); })
                    }.width('100%').alignItems(VerticalAlign.Center)
                  }, (_node: Record<string, Object>, idx: number) => `pnode-${idx}-${this.previewNodeDelays[`n_${idx}`] ?? ''}`)
                }
                .width('100%').padding(12).borderRadius(12)
                .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_primary') })
              }
              if (this.runtimePreview.length > 0) {
                Column({ space: 6 }) {
                  Row({ space: 8 }) {
                    Text('当前生效配置（密钥已脱敏）').fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('导出', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                      .onClick(() => { void exportProfileToPicker('aquascope-runtime', this.runtimePreview); })
                    Button('收起', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => { this.runtimePreview = ''; })
                  }.width('100%')
                  Text(this.runtimePreview.substring(0, 1400) + (this.runtimePreview.length > 1400 ? '\n…（已截断，点导出查看全文）' : ''))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                .width('100%').padding(12).borderRadius(12)
                .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
              }
              Text(this.subStatus).fontSize(NativeUiTheme.CAPTION)
                .fontColor($r('app.color.native_muted')).width('100%')
              if (this.editingProfileId.length > 0) {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    Text('编辑配置（名称 / YAML 原文）').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('取消', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                      .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => this.cancelEditProfile())
                  }.width('100%').alignItems(VerticalAlign.Center)
                  TextInput({ text: this.editingProfileName, placeholder: '配置名称' })
                    .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.editingProfileName = text; })
                  TextArea({ text: this.editingProfileYaml, placeholder: 'Clash YAML 配置内容' })
                    .fontSize(NativeUiTheme.MICRO).height(180).borderRadius(12)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.editingProfileYaml = text; })
                  Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                    this.chip('校验 YAML', false, () => { void this.validateEditingProfile(); })
                    this.chip('仅重命名', false, () => this.renameEditingProfileOnly())
                    this.chip('保存并应用', true, () => { void this.saveEditedProfile(); })
                  }.width('100%')
                }
                .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
                .backgroundColor($r('app.color.native_surface'))
                .border({ width: 1, color: $r('app.color.native_primary') })
              }
              if (this.profiles.length > 0) {
                Column({ space: 8 }) {
                  ForEach(this.profiles, (item: ProfileRecord) => {
                    Column({ space: 6 }) {
                      Row({ space: 8 }) {
                        Checkbox({ name: `merge-${item.id}`, group: 'mergeProfiles' })
                          .select(this.selectedMergeIds.indexOf(item.id) >= 0)
                          .selectedColor($r('app.color.native_primary'))
                          .width(20).height(20)
                          .onChange((checked: boolean) => this.toggleMergeSelection(item.id, checked))
                        Text(item.name).fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                          .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        if (item.id === this.activeProfileId) {
                          Text('当前').fontSize(NativeUiTheme.MICRO).fontColor(Color.White)
                            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                            .borderRadius(8).backgroundColor($r('app.color.native_primary'))
                        }
                      }.width('100%').alignItems(VerticalAlign.Center)
                      Text(`${item.sourceHost} · ${item.bytes} B`)
                        .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                      if (item.userInfo !== undefined) {
                        if (item.userInfo.total > 0) {
                          Progress({
                            value: subscriptionUsedPercent(item.userInfo),
                            total: 100,
                            type: ProgressType.Linear
                          })
                            .width('100%')
                            .color(subscriptionUsedPercent(item.userInfo) >= 95
                              ? $r('app.color.native_error')
                              : (subscriptionUsedPercent(item.userInfo) >= 80
                                ? $r('app.color.native_warning') : $r('app.color.native_primary')))
                        }
                        Text(formatSubscriptionQuota(item.userInfo))
                          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                      }
                      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
                        Button('激活', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(28)
                          .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                          .padding({ left: 10, right: 10 })
                          .onClick(() => { void this.activateProfile(item); })
                        Button('编辑', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(28)
                          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                          .padding({ left: 10, right: 10 })
                          .onClick(() => this.startEditProfile(item))
                        if (item.url.length > 0) {
                          Button('更新', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(28)
                            .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                            .padding({ left: 10, right: 10 })
                            .onClick(() => { void this.refreshUrlProfile(item); })
                        }
                        Button('导出', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(28)
                          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_track'))
                          .padding({ left: 10, right: 10 })
                          .onClick(() => { void this.exportSavedProfile(item); })
                        Button('删除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(28)
                          .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
                          .padding({ left: 10, right: 10 })
                          .onClick(() => this.confirmRemoveProfile(item))
                      }.width('100%')
                    }
                    .width('100%')
                    .padding(12)
                    .borderRadius(12)
                    .backgroundColor($r('app.color.native_surface'))
                    .border({ width: 1, color: item.id === this.activeProfileId
                      ? $r('app.color.native_primary') : $r('app.color.native_border') })
                  }, (item: ProfileRecord) => `${item.id}-${item.updatedAt}-${this.activeProfileId}`)
                }.width('100%')
              }
            }.width('100%')
          }

          if (this.showSection('logs')) {
            if (this.focus.length === 0) {
              this.sectionTitle('内核日志')
            }
            Column({ space: 10 }) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('刷新日志', true, () => { void this.startLogStream(); })
                this.chip(this.logPaused ? '恢复滚动' : '暂停滚动', false, () => { this.logPaused = !this.logPaused; })
                this.chip('导出日志', false, () => { void this.exportVisibleLogs(); })
                this.chip('清空', false, () => { void this.clearCoreLogs(); })
              }.width('100%')
              Row({ space: 6 }) {
                ForEach(LOG_LEVELS, (lvl: string) => {
                  Button(lvl === LOG_LEVEL_ALL ? '全部' : lvl.toUpperCase(), { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.MICRO)
                    .height(28)
                    .padding({ left: 10, right: 10 })
                    .fontColor(this.logLevel === lvl ? Color.White : $r('app.color.native_text'))
                    .backgroundColor(this.logLevel === lvl
                      ? $r('app.color.native_primary') : $r('app.color.native_track'))
                    .onClick(() => { this.logLevel = lvl; })
                }, (lvl: string) => `${lvl}-${this.logLevel}`)
              }.width('100%')
              Search({ value: this.logQuery, placeholder: '过滤日志关键词…' })
                .height(NativeUiTheme.SEARCH_HEIGHT)
                .backgroundColor($r('app.color.native_surface'))
                .placeholderColor($r('app.color.native_muted'))
                .textFont({ size: NativeUiTheme.BODY_MEDIUM })
                .onChange((text: string) => { this.logQuery = text; })
              Text(this.logStatus.length > 0 ? this.logStatus : `共 ${this.visibleLogs().length} 条日志`)
                .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
              Column({ space: 6 }) {
                ForEach(this.visibleLogs().slice(-120).reverse(), (row: CoreLogEntry) => {
                  Column({ space: 2 }) {
                    Text(`[${formatLogClock(row.time)}] [${row.level.toUpperCase()}]`)
                      .fontSize(NativeUiTheme.MICRO)
                      .fontColor(row.level === 'error' ? $r('app.color.native_error')
                        : (row.level === 'warning' ? $r('app.color.native_warning') : $r('app.color.native_primary')))
                    Text(row.payload).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text')).width('100%')
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Start)
                  .padding(8)
                  .borderRadius(8)
                  .backgroundColor($r('app.color.native_surface'))
                  .border({ width: 1, color: $r('app.color.native_border') })
                  .onClick(() => this.showLogDetail(row))
                }, (row: CoreLogEntry) => `${row.id}`)
              }.width('100%')
            }.width('100%')
          }

          if (this.showSection('toolbox')) {
            if (this.focus.length === 0) {
              this.sectionTitle('诊断工具箱')
            }
            Column({ space: 12 }) {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text('流媒体与 AI 解锁检测').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  if (this.mediaTesting) {
                    LoadingProgress().width(18).height(18).color($r('app.color.native_primary'))
                  }
                  Button(this.mediaTesting ? '检测中' : '一键全测', { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.CAPTION).height(32)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .enabled(!this.mediaTesting)
                    .onClick(() => { void this.runAllMediaChecks(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.mediaTesting) {
                  Progress({ value: this.mediaDoneCount, total: MEDIA_PLATFORM_SPECS.length, type: ProgressType.Linear })
                    .width('100%').color($r('app.color.native_primary'))
                }
                if (this.mediaStatus.length > 0) {
                  Text(this.mediaStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                ForEach(this.mediaRows, (row: MediaUnlockRow, idx: number) => {
                  Row({ space: 8 }) {
                    Text(row.category).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary'))
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(6)
                      .backgroundColor($r('app.color.native_tint'))
                    Text(row.name).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                    Text(mediaStatusBadgeText(row)).fontSize(NativeUiTheme.MICRO)
                      .fontColor(this.mediaStatusColor(row.status))
                  }
                  .width('100%').padding({ top: 4, bottom: 4 }).alignItems(VerticalAlign.Center)
                  .onClick(() => { void this.retestMediaRow(idx); })
                }, (row: MediaUnlockRow) => `${row.id}-${row.status}-${row.detail}-${row.latencyMs}`)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('DNS 解析查询').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagDnsDomain, placeholder: '输入域名，例如 www.google.com' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagDnsDomain = text; })
                Row({ space: 6 }) {
                  ForEach(DNS_RECORD_TYPES, (rt: string) => {
                    Button(rt, { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                      .fontColor(this.diagDnsType === rt ? Color.White : $r('app.color.native_text'))
                      .backgroundColor(this.diagDnsType === rt ? $r('app.color.native_primary') : $r('app.color.native_track'))
                      .onClick(() => { this.diagDnsType = rt; })
                  }, (rt: string) => `${rt}-${this.diagDnsType}`)
                  Blank()
                  Button(this.diagDnsMode === 'follow' ? '跟随配置' : '系统 DNS', { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                    .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                    .onClick(() => { this.diagDnsMode = this.diagDnsMode === 'follow' ? 'system' : 'follow'; })
                }.width('100%')
                Row({ space: 8 }) {
                  this.chip('执行 DNS 查询', true, () => { void this.runDnsQuery(); })
                }.width('100%')
                if (this.diagDnsStatus.length > 0) {
                  Text(this.diagDnsStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagDnsResult !== null && this.diagDnsResult.ok) {
                  Text(`路由: ${this.diagDnsResult.route || '-'} · 出站: ${this.diagDnsResult.outbound || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  ForEach(this.diagDnsResult.answers, (ans: DnsAnswerRow, idx: number) => {
                    Text(`${ans.type}  ${ans.data}  (TTL ${ans.ttl}s)`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  }, (_ans: DnsAnswerRow, idx: number) => `dns-ans-${idx}`)
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('分流路由追踪').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagTraceTarget, placeholder: '输入域名或 IP，例如 api.github.com' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagTraceTarget = text; })
                Row({ space: 8 }) {
                  ForEach(TRACE_NETWORKS, (net: string) => {
                    Button(net.toUpperCase(), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                      .fontColor(this.diagTraceNetwork === net ? Color.White : $r('app.color.native_text'))
                      .backgroundColor(this.diagTraceNetwork === net ? $r('app.color.native_primary') : $r('app.color.native_track'))
                      .onClick(() => { this.diagTraceNetwork = net; })
                  }, (net: string) => `${net}-${this.diagTraceNetwork}`)
                  TextInput({ text: this.diagTracePort, placeholder: '443' })
                    .fontSize(NativeUiTheme.CAPTION).height(32).width(84).borderRadius(12)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.diagTracePort = text; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  this.chip('测试分流命中', true, () => { void this.runRouteTrace(); })
                }.width('100%')
                if (this.diagTraceStatus.length > 0) {
                  Text(this.diagTraceStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagTraceResult !== null && this.diagTraceResult.ok) {
                  Text(`命中规则: ${this.diagTraceResult.matchedRule || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  Text(`出站链路: ${this.diagTraceResult.chainText || this.diagTraceResult.matchedAdapter || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary')).width('100%')
                  if (this.diagTraceResult.resolvedIps.length > 0) {
                    Text(`解析 IP: ${this.diagTraceResult.resolvedIps.join(', ')}`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  }
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('DNS 决策追踪').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagDnsTraceDomain, placeholder: '输入域名查看 FakeIP / 策略匹配与分流链路' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagDnsTraceDomain = text; })
                Row({ space: 8 }) {
                  this.chip('追踪 DNS 决策', true, () => { void this.runDnsTrace(); })
                }.width('100%')
                if (this.diagDnsTraceStatus.length > 0) {
                  Text(this.diagDnsTraceStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagDnsTraceResult !== null && this.diagDnsTraceResult.ok) {
                  Text(`模式: ${this.diagDnsTraceResult.enhancedMode || '-'} · 阶段: ${this.diagDnsTraceResult.stage || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  if (this.diagDnsTraceResult.fakeIp.length > 0) {
                    Text(`FakeIP: ${this.diagDnsTraceResult.fakeIp}`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary')).width('100%')
                  }
                  if (this.diagDnsTraceResult.ips.length > 0) {
                    Text(`真实 IP: ${this.diagDnsTraceResult.ips.join(', ')}`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  }
                  if (this.diagDnsTraceResult.rule.length > 0 || this.diagDnsTraceResult.chainText.length > 0) {
                    Text(`规则: ${this.diagDnsTraceResult.rule || '-'} · 链路: ${this.diagDnsTraceResult.chainText || '-'}`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  }
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('MRS 规则集反查').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagMrsTarget, placeholder: '输入域名或 IP 反查所属 MRS 规则集' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagMrsTarget = text; })
                Row({ space: 8 }) {
                  this.chip('反查规则集', true, () => { void this.runMrsLookup(); })
                  this.chip('初始化索引', false, () => { void this.runMrsPrepare(); })
                }.width('100%')
                if (this.diagMrsStatus.length > 0) {
                  Text(this.diagMrsStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagMrsResult !== null && this.diagMrsResult.ok && this.diagMrsResult.matches.length > 0) {
                  ForEach(this.diagMrsResult.matches.slice(0, 20), (m: MrsMatchRow, idx: number) => {
                    Row({ space: 6 }) {
                      Text(`${m.kind} · ${m.name} (${m.via}${m.count > 0 ? ` · ${m.count}条` : ''}${m.referenced ? ' · 已引用' : ''})`)
                        .fontSize(NativeUiTheme.MICRO)
                        .fontColor(m.referenced ? $r('app.color.native_primary') : $r('app.color.native_text'))
                        .layoutWeight(1)
                      Button('查看', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(24).padding({ left: 8, right: 8 })
                        .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                        .onClick(() => { void this.inspectMrsRuleSet(m); })
                    }.width('100%').alignItems(VerticalAlign.Center)
                  }, (m: MrsMatchRow, idx: number) => `mrs-${m.name}-${idx}`)
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('STUN NAT 类型检测').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagStunServer, placeholder: 'stun.cloudflare.com:3478' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagStunServer = text; })
                Row({ space: 8 }) {
                  Button(this.diagStunDirect ? '出站：直连 (DIRECT)' : '出站：按分流规则', { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                    .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                    .onClick(() => { this.diagStunDirect = !this.diagStunDirect; })
                  Blank()
                  this.chip('开始检测', true, () => { void this.runStunTest(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.diagStunStatus.length > 0) {
                  Text(this.diagStunStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagStunResult !== null && this.diagStunResult.ok) {
                  Text(`NAT: ${this.diagStunResult.natType} · 映射: ${this.diagStunResult.mapping || '-'} · 过滤: ${this.diagStunResult.filtering || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  Text(`公网地址: ${this.diagStunResult.externalAddress || '-'} · 链路: ${this.diagStunResult.outboundChain || '-'}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary')).width('100%')
                  if (this.diagStunResult.latencyMs >= 0) {
                    Text(`延迟: ${this.diagStunResult.latencyMs} ms · 抖动: ${this.diagStunResult.jitterMs} ms · 丢包: ${this.diagStunResult.packetLossPct}%`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  }
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('TCP / UDP / ICMP Ping').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                TextInput({ text: this.diagPingTarget, placeholder: '输入域名或 IP，例如 1.1.1.1' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                  .borderRadius(NativeUiTheme.RADIUS_PILL)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.diagPingTarget = text; })
                Row({ space: 6 }) {
                  ForEach(PING_PROTOCOLS, (proto: string) => {
                    Button(proto.toUpperCase(), { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                      .fontColor(this.diagPingProtocol === proto ? Color.White : $r('app.color.native_text'))
                      .backgroundColor(this.diagPingProtocol === proto ? $r('app.color.native_primary') : $r('app.color.native_track'))
                      .onClick(() => { this.diagPingProtocol = proto; })
                  }, (proto: string) => `${proto}-${this.diagPingProtocol}`)
                  if (this.diagPingProtocol !== 'icmp') {
                    TextInput({ text: this.diagPingPort, placeholder: '443' })
                      .fontSize(NativeUiTheme.CAPTION).height(32).width(76).borderRadius(12)
                      .backgroundColor($r('app.color.native_track'))
                      .onChange((text: string) => { this.diagPingPort = text; })
                  }
                  Blank()
                  this.chip('执行 Ping', true, () => { void this.runLocalPing(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.diagPingStatus.length > 0) {
                  Text(this.diagPingStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagPingResult !== null && this.diagPingResult.ok) {
                  Text(`解析 IP: ${this.diagPingResult.address || '-'} · 最小 ${this.diagPingResult.minMs} / 平均 ${this.diagPingResult.avgMs} / 最大 ${this.diagPingResult.maxMs} ms`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('路由追踪 Traceroute').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Row({ space: 8 }) {
                  TextInput({ text: this.diagTracerouteTarget, placeholder: '输入目标域名或 IP' })
                    .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                    .borderRadius(NativeUiTheme.RADIUS_PILL).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.diagTracerouteTarget = text; })
                  this.chip('追踪', true, () => { void this.runTraceroute(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.diagTracerouteStatus.length > 0) {
                  Text(this.diagTracerouteStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.diagTracerouteResult !== null && this.diagTracerouteResult.ok && this.diagTracerouteResult.hops.length > 0) {
                  ForEach(this.diagTracerouteResult.hops.slice(0, 20), (hop: TracerouteHopRow) => {
                    Text(`#${hop.ttl}  ${hop.addrs}  ·  ${hop.avgMs} ms  (丢包 ${hop.lossPct}%)`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  }, (hop: TracerouteHopRow) => `hop-${hop.ttl}-${hop.addrs}`)
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Text('代理带宽测速').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  if (this.speedRunning) {
                    LoadingProgress().width(20).height(20).color($r('app.color.native_primary'))
                  }
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  Select([
                    { value: 'Cloudflare' },
                    { value: 'Apple' },
                    { value: 'Speedtest' }
                  ])
                    .selected(this.speedProviderIdx)
                    .value(this.speedProviderIdx === 1 ? 'Apple' : (this.speedProviderIdx === 2 ? 'Speedtest' : 'Cloudflare'))
                    .font({ size: NativeUiTheme.CAPTION })
                    .layoutWeight(1)
                    .onSelect((index: number) => { this.speedProviderIdx = index; })
                  Select([
                    { value: 'HTTP/2' },
                    { value: 'HTTP/3' },
                    { value: 'HTTP/1.1' }
                  ])
                    .selected(this.speedProtocolIdx)
                    .value(this.speedProtocolIdx === 1 ? 'HTTP/3' : (this.speedProtocolIdx === 2 ? 'HTTP/1.1' : 'HTTP/2'))
                    .font({ size: NativeUiTheme.CAPTION })
                    .layoutWeight(1)
                    .onSelect((index: number) => { this.speedProtocolIdx = index; })
                }.width('100%')
                if (this.speedProviderIdx === 2) {
                  Row({ space: 8 }) {
                    Select(this.speedServerSelectOptions())
                      .selected(this.speedServerIdx)
                      .value(this.speedServerLabel())
                      .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                      .onSelect((idx: number) => { this.speedServerIdx = idx; })
                    if (this.speedServersLoading) {
                      LoadingProgress().width(20).height(20).color($r('app.color.native_primary'))
                    } else {
                      Button('拉取测速点', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(30)
                        .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                        .onClick(() => { void this.loadSpeedTestServers(); })
                    }
                  }.width('100%').alignItems(VerticalAlign.Center)
                }
                Row({ space: 8 }) {
                  Text(`单向时长 ${this.speedDuration}s`).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width(86)
                  Slider({ value: this.speedDuration, min: 5, max: 20, step: 1, style: SliderStyle.OutSet })
                    .selectedColor($r('app.color.native_primary'))
                    .layoutWeight(1)
                    .onChange((val: number) => { this.speedDuration = Math.round(val); })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  Text(`并发流 ${this.speedStreams}`).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width(86)
                  Slider({ value: this.speedStreams, min: 2, max: 16, step: 2, style: SliderStyle.OutSet })
                    .selectedColor($r('app.color.native_primary'))
                    .layoutWeight(1)
                    .onChange((val: number) => { this.speedStreams = Math.round(val); })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  Button(this.speedDirect ? '出站：直连' : '出站：按规则', { type: ButtonType.Capsule })
                    .fontSize(NativeUiTheme.MICRO).height(32)
                    .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                    .onClick(() => { this.speedDirect = !this.speedDirect; })
                  Blank()
                  if (this.speedRunning) {
                    Button('取消测速', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                      .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
                      .onClick(() => { void this.cancelSpeedTest(); })
                  } else {
                    Button('开始测速', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                      .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                      .onClick(() => { void this.runSpeedTest(); })
                  }
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.speedRunning || this.speedResult !== null) {
                  Progress({
                    value: Math.round((this.speedResult?.progress ?? 0) * 100),
                    total: 100,
                    type: ProgressType.Linear
                  })
                    .width('100%')
                    .color($r('app.color.native_primary'))
                }
                if (this.speedStatus.length > 0) {
                  Text(this.speedStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.speedResult !== null && this.speedResult.ok) {
                  Text(`↓ ${formatBitsPerSecond(this.speedResult.downloadBps)} · ↑ ${formatBitsPerSecond(this.speedResult.uploadBps)} · 延迟 ${this.speedResult.latencyMs} ms / 抖动 ${this.speedResult.jitterMs} ms`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                  if (this.speedResult.exitIp.length > 0 || this.speedResult.outboundChain.length > 0) {
                    Text(`出口 IP: ${this.speedResult.exitIp || '-'} · 节点: ${this.speedResult.serverLabel || '-'} · 链路: ${this.speedResult.outboundChain || '-'}`)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary')).width('100%')
                  }
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text('iPerf3 吞吐量压测').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  if (this.iperfRunning) {
                    LoadingProgress().width(18).height(18).color($r('app.color.native_primary'))
                  }
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  TextInput({ text: this.iperfHost, placeholder: '服务端主机 / IP' })
                    .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.iperfHost = text; })
                  TextInput({ text: this.iperfPort, placeholder: '5201' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).width(78).borderRadius(12)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.iperfPort = text; })
                }.width('100%')
                Row({ space: 8 }) {
                  Select([{ value: 'TCP' }, { value: 'UDP' }])
                    .selected(this.iperfProtoIdx)
                    .value(this.iperfProtoIdx === 1 ? 'UDP' : 'TCP')
                    .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                    .onSelect((idx: number) => { this.iperfProtoIdx = idx; })
                  Select([{ value: '双向' }, { value: '下载' }, { value: '上传' }])
                    .selected(this.iperfDirIdx)
                    .value(this.iperfDirIdx === 1 ? '下载' : (this.iperfDirIdx === 2 ? '上传' : '双向'))
                    .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                    .onSelect((idx: number) => { this.iperfDirIdx = idx; })
                }.width('100%')
                Row({ space: 8 }) {
                  Text(`时长 ${this.iperfDuration}s`).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width(72)
                  Slider({ value: this.iperfDuration, min: 3, max: 30, step: 1, style: SliderStyle.OutSet })
                    .selectedColor($r('app.color.native_primary')).layoutWeight(1)
                    .onChange((v: number) => { this.iperfDuration = Math.round(v); })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  Text(`并发 ${this.iperfParallel}`).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width(72)
                  Slider({ value: this.iperfParallel, min: 1, max: 8, step: 1, style: SliderStyle.OutSet })
                    .selectedColor($r('app.color.native_primary')).layoutWeight(1)
                    .onChange((v: number) => { this.iperfParallel = Math.round(v); })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  if (this.iperfRunning) {
                    Button('取消压测', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                      .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
                      .onClick(() => { void this.cancelIperfClient(); })
                  } else {
                    Button('开始压测', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                      .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                      .onClick(() => { void this.runIperfClient(); })
                  }
                  Blank()
                  Text('本地服务端').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                  Toggle({ type: ToggleType.Switch, isOn: this.iperfServerRunning })
                    .selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => {
                      if (isOn !== this.iperfServerRunning) {
                        void this.toggleIperfServer(isOn);
                      }
                    })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.iperfStatus.length > 0) {
                  Text(this.iperfStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_primary')).width('100%')
                }
                if (this.iperfServerStatus.length > 0) {
                  Text(this.iperfServerStatus).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('Age 配置加密与密钥对').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Row({ space: 8 }) {
                  Select([{ value: 'X25519' }, { value: 'ML-KEM-768 + X25519' }])
                    .selected(this.ageKeyKindIdx)
                    .value(this.ageKeyKindIdx === 1 ? 'ML-KEM-768 + X25519' : 'X25519')
                    .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                    .onSelect((idx: number) => { this.ageKeyKindIdx = idx; })
                  Button('生成密钥对', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => { void this.generateAgeKeys(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                TextInput({ text: this.agePublicKey, placeholder: 'Age 公钥（age1…）' })
                  .fontSize(NativeUiTheme.MICRO).height(38).borderRadius(10)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.agePublicKey = text; })
                TextInput({ text: this.ageSecretKey, placeholder: 'Age 私钥（AGE-SECRET-KEY-…）' })
                  .type(InputType.Password)
                  .fontSize(NativeUiTheme.MICRO).height(38).borderRadius(10)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.ageSecretKey = text; })
                TextArea({ text: this.ageInputText, placeholder: '输入待加密明文或待解密 Age 密文' })
                  .fontSize(NativeUiTheme.MICRO).height(76).borderRadius(10)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.ageInputText = text; })
                Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                  this.chip('加密', true, () => { void this.runAgeCrypt('encrypt'); })
                  this.chip('解密', false, () => { void this.runAgeCrypt('decrypt'); })
                  this.chip('私钥推导公钥', false, () => { void this.deriveAgePublicKey(); })
                  if (this.agePublicKey.length > 0) {
                    this.chip('复制公钥', false, () => { void this.copyPlainText(this.agePublicKey, 'Age 公钥'); })
                  }
                  if (this.ageOutputText.length > 0) {
                    this.chip('复制结果', false, () => { void this.copyPlainText(this.ageOutputText, 'Age 结果'); })
                  }
                }.width('100%')
                if (this.ageStatus.length > 0) {
                  Text(this.ageStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.ageOutputText.length > 0) {
                  Text(this.ageOutputText.substring(0, 260) + (this.ageOutputText.length > 260 ? '…' : ''))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).width('100%')
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('GeoIP 属地查询').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Row({ space: 8 }) {
                  TextInput({ text: this.geoLookupIp, placeholder: '输入 IPv4 / IPv6 地址' })
                    .fontSize(NativeUiTheme.BODY_MEDIUM).height(NativeUiTheme.SEARCH_HEIGHT)
                    .borderRadius(NativeUiTheme.RADIUS_PILL).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.geoLookupIp = text; })
                  Button('查询', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => { void this.runGeoIpLookup(); })
                }.width('100%').alignItems(VerticalAlign.Center)
                if (this.geoLookupStatus.length > 0) {
                  Text(this.geoLookupStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_primary')).width('100%')
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Text('内核状态与缓存维护').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  Text(`堆内存 ${this.coreMemoryText}`).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_primary'))
                }.width('100%')
                if (this.coreStatus !== null && this.coreStatus.ok) {
                  Progress({
                    value: this.coreStatus.inUseBytes,
                    total: Math.max(1, this.coreStatus.physicalBytes),
                    type: ProgressType.Linear
                  })
                    .width('100%')
                    .color($r('app.color.native_primary'))
                  Text(`物理 ${formatBytes(this.coreStatus.physicalBytes, false)} · 使用中 ${formatBytes(this.coreStatus.inUseBytes, false)} · 协程 ${this.coreStatus.goroutines}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  Text(`节点 ${this.coreStatus.proxies} · 策略组 ${this.coreStatus.proxyGroups} · 规则 ${this.coreStatus.rules} · Geo: ${this.coreStatus.geodataUse}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                  Text(`延迟历史库：${this.delayHistoryText}`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                  this.chip('刷新内核详情', false, () => { void this.refreshCoreMemory(); void this.refreshCoreStatus(); })
                  this.chip('释放内存 GC', false, () => { void this.runMaintenanceAction('forceGc', '释放内存', 'true'); })
                  this.chip('清空 FakeIP', false, () => { void this.runMaintenanceAction('flushFakeIP', '清空 FakeIP'); })
                  this.chip('清空 DNS 缓存', false, () => { void this.runMaintenanceAction('flushDnsCache', '清空 DNS 缓存'); })
                  this.chip('清空延迟历史', false, () => { void this.runMaintenanceAction('clearDelayHistory', '清空延迟历史').then(() => this.refreshCoreStatus()); })
                  this.chip('断开全部连接', false, () => { void this.runMaintenanceAction('closeConnections', '断开全部连接'); })
                  this.chip('重置连接与路由', false, () => { void this.runMaintenanceAction('resetConnections', '重置连接与路由'); })
                  this.chip('清理 Overlay 缓存', false, () => { void this.runMaintenanceAction('pruneOverlay', '清理 Overlay 缓存', '[]'); })
                }.width('100%')
                if (this.toolboxStatus.length > 0) {
                  Text(this.toolboxStatus).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
          }

          if (this.showSection('resources')) {
            if (this.focus.length === 0) {
              this.sectionTitle('提供者与 Geo 数据库')
            }
            Column({ space: 12 }) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('刷新提供者', true, () => { void this.loadProviders(); })
                if (this.providers.length > 0) {
                  this.chip('全部更新提供者', false, () => { void this.updateAllProviders(); })
                }
                this.chip('全部更新 Geo 库', false, () => { void this.updateAllGeoDbs(); })
              }.width('100%')
              if (this.resourceBusy) {
                Row({ space: 8 }) {
                  LoadingProgress().width(18).height(18).color($r('app.color.native_primary'))
                  Progress({ value: this.resourceDone, total: Math.max(1, this.resourceTotal), type: ProgressType.Linear })
                    .layoutWeight(1).color($r('app.color.native_primary'))
                }.width('100%').alignItems(VerticalAlign.Center)
              }
              if (this.resourcesStatus.length > 0) {
                Text(this.resourcesStatus).fontSize(NativeUiTheme.CAPTION)
                  .fontColor($r('app.color.native_muted')).width('100%')
              }
              Column({ space: 8 }) {
                Text('外部代理 / 规则提供者').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                if (this.providers.length === 0) {
                  Text('暂无外部提供者（在配置中声明 proxy-providers / rule-providers 后自动列出）')
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                } else {
                  ForEach(this.providers, (item: ProviderRow) => {
                    Column({ space: 4 }) {
                      Row({ space: 8 }) {
                        Column({ space: 2 }) {
                          Text(item.name).fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                            .fontColor($r('app.color.native_text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          Text(`${item.type}${item.vehicleType.length > 0 ? ' · ' + item.vehicleType : ''} · ${item.count} 条 · ${item.updatedAt}`)
                            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                        Button('查看', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_surface'))
                          .onClick(() => { void this.inspectProviderContent(item.name); })
                        Button('侧载', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                          .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_surface'))
                          .onClick(() => { void this.sideLoadProvider(item.name); })
                        Button('更新', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(28)
                          .fontColor($r('app.color.native_primary')).backgroundColor($r('app.color.native_tint'))
                          .onClick(() => { void this.updateProvider(item.name); })
                      }.width('100%').alignItems(VerticalAlign.Center)
                      if (item.subscriptionSummary.length > 0) {
                        Text(item.subscriptionSummary).fontSize(NativeUiTheme.MICRO)
                          .fontColor($r('app.color.native_muted')).width('100%')
                      }
                    }
                    .width('100%').padding(10).borderRadius(12)
                    .backgroundColor($r('app.color.native_track'))
                  }, (item: ProviderRow) => `${item.name}-${item.updatedAt}-${item.count}`)
                }
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('Geo 数据库在线更新').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                ForEach(GEO_DB_SPECS, (spec: GeoDbSpec) => {
                  Row({ space: 8 }) {
                    Text(spec.label).fontSize(NativeUiTheme.BODY_MEDIUM)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('更新', { type: ButtonType.Capsule })
                      .fontSize(NativeUiTheme.CAPTION).height(28)
                      .fontColor($r('app.color.native_primary'))
                      .backgroundColor($r('app.color.native_tint'))
                      .onClick(() => { void this.updateGeoDb(spec); })
                  }.width('100%').padding({ top: 4, bottom: 4 }).alignItems(VerticalAlign.Center)
                }, (spec: GeoDbSpec) => spec.fileName)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
          }

          if (this.showSection('stats')) {
            if (this.focus.length === 0) {
              this.sectionTitle('流量统计排行')
            }
            Column({ space: 12 }) {
              Row({ space: 8 }) {
                this.chip('刷新统计', true, () => { void this.loadTrafficStats(); })
                this.chip('清空统计', false, () => this.confirmClearTrafficStats())
              }.width('100%')
              if (this.trafficStatsStatus.length > 0) {
                Text(this.trafficStatsStatus).fontSize(NativeUiTheme.CAPTION)
                  .fontColor($r('app.color.native_muted')).width('100%')
              }
              if (this.trafficStats !== null && this.trafficStats.ok) {
                Column({ space: 6 }) {
                  Text(`总流量：↑ ${formatBytes(this.trafficStats.up, false)}  ↓ ${formatBytes(this.trafficStats.down, false)}`)
                    .fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).width('100%')
                  Text(`代理流量：↑ ${formatBytes(this.trafficStats.proxyUp, false)}  ↓ ${formatBytes(this.trafficStats.proxyDown, false)} · 命中 ${this.trafficStats.ruleHits} 次`)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
                .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

                Row({ space: 8 }) {
                  ForEach(STATS_TABS, (tab: string) => {
                    Button(this.trafficTabLabel(tab), { type: ButtonType.Capsule })
                      .fontSize(NativeUiTheme.CAPTION)
                      .height(32).padding({ left: 14, right: 14 })
                      .fontColor(this.trafficStatsTab === tab ? Color.White : $r('app.color.native_text'))
                      .backgroundColor(this.trafficStatsTab === tab
                        ? $r('app.color.native_primary') : $r('app.color.native_track'))
                      .onClick(() => { this.trafficStatsTab = tab; })
                  }, (tab: string) => `${tab}-${this.trafficStatsTab}`)
                }.width('100%')

                Column({ space: 6 }) {
                  if (this.activeTrafficRows().length === 0) {
                    Text('当前维度暂无流量记录').fontSize(NativeUiTheme.CAPTION)
                      .fontColor($r('app.color.native_muted')).width('100%')
                  } else {
                    ForEach(this.activeTrafficRows(), (row: TrafficRankRow, idx: number) => {
                      Row({ space: 8 }) {
                        Text(`${idx + 1}. ${row.name}`).fontSize(NativeUiTheme.CAPTION)
                          .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Column({ space: 2 }) {
                          Text(formatBytes(row.total, false)).fontSize(NativeUiTheme.CAPTION)
                            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_primary'))
                          Text(`↑${formatBytes(row.up, false)} ↓${formatBytes(row.down, false)} · ${row.hits}次`)
                            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                        }.alignItems(HorizontalAlign.End)
                      }
                      .width('100%').padding(10).borderRadius(10)
                      .backgroundColor($r('app.color.native_surface'))
                      .border({ width: 1, color: $r('app.color.native_border') })
                    }, (row: TrafficRankRow, idx: number) => `${this.trafficStatsTab}-${row.name}-${idx}`)
                  }
                }.width('100%')
              }
            }.width('100%')
          }

          if (this.showSection('rules')) {
            if (this.focus.length === 0) {
              this.sectionTitle('规则列表与临时禁用')
            }
            Column({ space: 8 }) {
              Text('新增自定义分流规则').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text')).width('100%')
              Row({ space: 8 }) {
                Select(this.toSelectOptions(CUSTOM_RULE_TYPES))
                  .selected(this.ruleTypeIdx)
                  .value(CUSTOM_RULE_TYPES[this.ruleTypeIdx] ?? 'DOMAIN-SUFFIX')
                  .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                  .onSelect((idx: number) => { this.ruleTypeIdx = idx; })
                Select(this.toSelectOptions(this.ruleTargets))
                  .selected(this.ruleTargetIdx)
                  .value(this.ruleTargets[this.ruleTargetIdx] ?? 'PROXY')
                  .font({ size: NativeUiTheme.CAPTION }).layoutWeight(1)
                  .onSelect((idx: number) => { this.ruleTargetIdx = idx; })
              }.width('100%')
              TextInput({ text: this.rulePayload, placeholder: '匹配内容，如 openai.com / 10.0.0.0/8 / CN / 443' })
                .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                .backgroundColor($r('app.color.native_track'))
                .onChange((text: string) => { this.rulePayload = text; })
              Row({ space: 8 }) {
                if (ruleSupportsNoResolve(CUSTOM_RULE_TYPES[this.ruleTypeIdx] ?? '')) {
                  Text('no-resolve').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                  Toggle({ type: ToggleType.Switch, isOn: this.ruleNoResolve })
                    .selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.ruleNoResolve = isOn; })
                }
                Blank()
                this.chip('添加规则并热加载', true, () => { void this.addCustomRule(); })
              }.width('100%').alignItems(VerticalAlign.Center)
            }
            .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
            .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

            Row({ space: 8 }) {
              this.chip('读取规则', true, () => { void this.readRules(); })
              if (this.yamlRules.length > 0) {
                this.chip(this.showYamlRules ? `收起配置规则 (${this.yamlRules.length})` : `管理配置规则 (${this.yamlRules.length})`, false, () => {
                  this.showYamlRules = !this.showYamlRules;
                })
              }
            }.width('100%')
            if (this.showYamlRules && this.yamlRules.length > 0) {
              Column({ space: 6 }) {
                Text('配置文件前置规则（支持移除并热加载）').fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                ForEach(this.yamlRules.slice(0, 40), (ruleText: string, idx: number) => {
                  Row({ space: 8 }) {
                    Text(`${idx + 1}. ${ruleText}`).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Button('删除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => this.confirmDeleteYamlRule(idx, ruleText))
                  }.width('100%').alignItems(VerticalAlign.Center)
                }, (ruleText: string, idx: number) => `yr-${idx}-${ruleText}`)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }
            Row({ space: 6 }) {
              ForEach(RULE_POLICY_FILTERS, (pf: string) => {
                Button(pf === 'ALL' ? '全部策略' : pf, { type: ButtonType.Capsule })
                  .fontSize(NativeUiTheme.MICRO).height(28).padding({ left: 10, right: 10 })
                  .fontColor(this.rulePolicyFilter === pf ? Color.White : $r('app.color.native_text'))
                  .backgroundColor(this.rulePolicyFilter === pf ? $r('app.color.native_primary') : $r('app.color.native_track'))
                  .onClick(() => { this.rulePolicyFilter = pf; })
              }, (pf: string) => `${pf}-${this.rulePolicyFilter}`)
            }.width('100%')
            Search({ value: this.ruleQuery, placeholder: '搜索规则类型 / 域名 / 策略…' })
              .height(NativeUiTheme.SEARCH_HEIGHT)
              .backgroundColor($r('app.color.native_surface'))
              .placeholderColor($r('app.color.native_muted'))
              .textFont({ size: NativeUiTheme.BODY_MEDIUM })
              .onChange((text: string) => { this.ruleQuery = text; })
            Text(this.ruleStatus).fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted')).width('100%')
            if (this.visibleRules().length > 0) {
              this.rulesCard()
            }
          }

          if (this.showSection('dns')) {
            if (this.focus.length === 0) {
              this.sectionTitle('DNS 高级配置')
            }
            Column({ space: 10 }) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('读取 DNS', false, () => { void this.readDns(); })
                this.chip('保存并热加载', true, () => { void this.saveDns(); })
                this.chip('国内 DoH 预设', false, () => this.applyDnsPreset('doh'))
                this.chip('Redir-Host 预设', false, () => this.applyDnsPreset('redir'))
                this.chip('清 DNS 缓存', false, () => { void this.runMaintenanceAction('flushDnsCache', '清空 DNS 缓存'); })
                this.chip('清 FakeIP', false, () => { void this.runMaintenanceAction('flushFakeIP', '清空 FakeIP'); })
              }.width('100%')
              Text(this.dnsStatus).fontSize(NativeUiTheme.CAPTION)
                .fontColor($r('app.color.native_muted')).width('100%')
              Column({ space: 10 }) {
                Row({ space: 12 }) {
                  Text('启用内核 DNS').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.dnsEnable }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.dnsEnable = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('增强模式 (enhanced-mode)').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Select([{ value: 'fake-ip' }, { value: 'redir-host' }])
                    .selected(this.dnsModeIdx)
                    .value(DNS_MODES[this.dnsModeIdx] ?? 'fake-ip')
                    .font({ size: NativeUiTheme.CAPTION })
                    .onSelect((idx: number) => { this.dnsModeIdx = idx; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('DNS IPv6 解析').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.dnsIpv6 }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.dnsIpv6 = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('遵循分流规则 (respect-rules)').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.dnsRespectRules }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.dnsRespectRules = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Text('FakeIP 网段').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextInput({ text: this.dnsFakeIpRange, placeholder: '198.18.0.1/16' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.dnsFakeIpRange = text; })
                Text('引导 DNS (default-nameserver，逗号分隔)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextInput({ text: this.dnsDefaultServers, placeholder: '223.5.5.5, 119.29.29.29' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.dnsDefaultServers = text; })
                Text('主 DNS (nameserver，支持 DoH / DoT / UDP)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextArea({ text: this.dnsServers, placeholder: 'https://dns.alidns.com/dns-query, 223.5.5.5' })
                  .fontSize(NativeUiTheme.CAPTION).height(64).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.dnsServers = text; })
                Text('回落 DNS (fallback，可选)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextArea({ text: this.dnsFallback, placeholder: 'https://1.1.1.1/dns-query, tls://8.8.8.8:853' })
                  .fontSize(NativeUiTheme.CAPTION).height(56).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.dnsFallback = text; })
                Text('FakeIP 排除域名 (fake-ip-filter)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextArea({ text: this.dnsFakeIpFilter, placeholder: '*.lan, +.stun.*.*, time.*.com' })
                  .fontSize(NativeUiTheme.CAPTION).height(56).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.dnsFakeIpFilter = text; })
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
          }

          if (this.showSection('sniffer')) {
            if (this.focus.length === 0) {
              this.sectionTitle('域名嗅探 Sniffer')
            }
            Column({ space: 10 }) {
              Row({ space: 8 }) {
                this.chip('读取 Sniffer', false, () => { void this.readSniffer(); })
                this.chip('保存并热加载', true, () => { void this.saveSniffer(); })
              }.width('100%')
              Text(this.snifferStatus).fontSize(NativeUiTheme.CAPTION)
                .fontColor($r('app.color.native_muted')).width('100%')
              Column({ space: 10 }) {
                Row({ space: 12 }) {
                  Column({ space: 2 }) {
                    Text('启用域名嗅探').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text'))
                    Text('从 TLS SNI / HTTP Host 还原纯 IP 连接的真实域名').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferEnable }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferEnable = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('强制 DNS 映射 (force-dns-mapping)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferForceDns }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferForceDns = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('解析纯 IP 连接 (parse-pure-ip)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferPureIp }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferPureIp = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('覆盖目标地址 (override-destination)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferOverrideDst }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferOverrideDst = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('HTTP (80 / 8080-8880)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferHttp }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferHttp = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('TLS (443 / 8443)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferTls }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferTls = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('QUIC (443 / 8443)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.snifferQuic }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.snifferQuic = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Text('跳过嗅探域名 (skip-domain)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextArea({ text: this.snifferSkipDomains, placeholder: 'Mijia Cloud, +.push.apple.com' })
                  .fontSize(NativeUiTheme.CAPTION).height(56).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.snifferSkipDomains = text; })
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
          }

          if (this.showSection('tun')) {
            if (this.focus.length === 0) {
              this.sectionTitle('VPN 与 TUN 虚拟网卡')
            }
            Column({ space: 10 }) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                this.chip('读取 TUN 配置', false, () => { void this.readTunConfig(); })
                this.chip('保存并热加载', true, () => { void this.saveTunConfig(); })
                this.chip('分应用代理', false, () => {
                  this.getUIContext().getRouter().back();
                  NativeUiStore.openFeature('appFilter');
                })
              }.width('100%')
              if (this.tunStatus.length > 0) {
                Text(this.tunStatus).fontSize(NativeUiTheme.CAPTION)
                  .fontColor($r('app.color.native_muted')).width('100%')
              }
              Column({ space: 10 }) {
                Row({ space: 12 }) {
                  Column({ space: 2 }) {
                    Text('启用 TUN 接管').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text'))
                    Text('通过虚拟网卡接管设备三层 TCP / UDP 流量').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Toggle({ type: ToggleType.Switch, isOn: this.tunEnable }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.tunEnable = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('TUN 协议栈 (stack)').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Select([{ value: 'gvisor' }, { value: 'system' }, { value: 'mixed' }])
                    .selected(this.tunStackIdx)
                    .value(TUN_STACK_OPTIONS[this.tunStackIdx] ?? 'gvisor')
                    .font({ size: NativeUiTheme.CAPTION })
                    .onSelect((idx: number) => { this.tunStackIdx = idx; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  Text(`MTU ${this.tunMtu}`).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).width(74)
                  Slider({ value: this.tunMtu, min: 576, max: 1500, step: 4, style: SliderStyle.OutSet })
                    .selectedColor($r('app.color.native_primary')).layoutWeight(1)
                    .onChange((v: number) => { this.tunMtu = Math.max(576, Math.min(1500, Math.round(v))); })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 6 }) {
                  ForEach([1280, 1420, 1500], (preset: number) => {
                    Button(`MTU ${preset}`, { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .padding({ left: 10, right: 10 })
                      .fontColor(this.tunMtu === preset ? Color.White : $r('app.color.native_text'))
                      .backgroundColor(this.tunMtu === preset ? $r('app.color.native_primary') : $r('app.color.native_track'))
                      .onClick(() => { this.tunMtu = preset; })
                  }, (preset: number) => `mtu-${preset}-${this.tunMtu}`)
                }.width('100%')
                Row({ space: 12 }) {
                  Text('自动路由 (auto-route)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.tunAutoRoute }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.tunAutoRoute = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('严格路由 (strict-route)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.tunStrictRoute }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.tunStrictRoute = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('自动检测出站网卡 (auto-detect-interface)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.tunAutoDetect }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.tunAutoDetect = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 12 }) {
                  Text('禁用 ICMP 转发 (disable-icmp-forwarding)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.tunDisableIcmp }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.tunDisableIcmp = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Text('DNS 劫持规则 (dns-hijack)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextInput({ text: this.tunDnsHijack, placeholder: 'any:53, tcp://any:53' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.tunDnsHijack = text; })
                Text('路由排除网段 (route-exclude-address，可选 CIDR，逗号分隔)').fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
                TextArea({ text: this.tunRouteExclude, placeholder: '192.168.0.0/16, 10.0.0.0/8' })
                  .fontSize(NativeUiTheme.CAPTION).height(56).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.tunRouteExclude = text; })
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
          }

          if (this.showSection('network')) {
            if (this.focus.length === 0) {
              this.sectionTitle('NTP、Hosts 与端口转发')
            }
            Column({ space: 12 }) {
              Row({ space: 8 }) {
                this.chip('读取配置', false, () => { void this.readNetworkSections(); })
                this.chip('保存并热加载', true, () => { void this.saveNetworkSections(); })
              }.width('100%')
              if (this.networkConfigStatus.length > 0) {
                Text(this.networkConfigStatus).fontSize(NativeUiTheme.CAPTION)
                  .fontColor($r('app.color.native_muted')).width('100%')
              }
              Column({ space: 8 }) {
                Row({ space: 12 }) {
                  Text('NTP 校时服务').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.native_text')).layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.ntpEnable }).selectedColor($r('app.color.native_primary'))
                    .onChange((isOn: boolean) => { this.ntpEnable = isOn; })
                }.width('100%').alignItems(VerticalAlign.Center)
                TextInput({ text: this.ntpServer, placeholder: 'time.apple.com' })
                  .fontSize(NativeUiTheme.BODY_MEDIUM).height(40).borderRadius(12)
                  .backgroundColor($r('app.color.native_track'))
                  .onChange((text: string) => { this.ntpServer = text; })
                Row({ space: 8 }) {
                  TextInput({ text: this.ntpPort, placeholder: '端口 123' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.ntpPort = text; })
                  TextInput({ text: this.ntpInterval, placeholder: '间隔(分钟) 30' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.ntpInterval = text; })
                }.width('100%')
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('自定义 Hosts 映射').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Row({ space: 8 }) {
                  TextInput({ text: this.hostDomainInput, placeholder: '域名（如 *.local）' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.hostDomainInput = text; })
                  TextInput({ text: this.hostValueInput, placeholder: 'IP（如 127.0.0.1）' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.hostValueInput = text; })
                  Button('添加', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => this.addHostRow())
                }.width('100%').alignItems(VerticalAlign.Center)
                ForEach(this.hostsRows, (h: HostMappingRow) => {
                  Row({ space: 8 }) {
                    Text(`${h.domain}  →  ${h.value}`).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('移除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => this.removeHostRow(h.domain))
                  }.width('100%').alignItems(VerticalAlign.Center)
                }, (h: HostMappingRow) => `${h.domain}=${h.value}`)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('Tunnel 端口转发').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Row({ space: 8 }) {
                  Select(this.toSelectOptions(TUNNEL_NETWORKS))
                    .selected(this.tunnelNetIdx)
                    .value(TUNNEL_NETWORKS[this.tunnelNetIdx] ?? 'tcp/udp')
                    .font({ size: NativeUiTheme.CAPTION }).width(104)
                    .onSelect((idx: number) => { this.tunnelNetIdx = idx; })
                  TextInput({ text: this.tunnelProxyInput, placeholder: '出站策略（PROXY）' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.tunnelProxyInput = text; })
                }.width('100%').alignItems(VerticalAlign.Center)
                Row({ space: 8 }) {
                  TextInput({ text: this.tunnelAddrInput, placeholder: '本地 127.0.0.1:6553' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.tunnelAddrInput = text; })
                  TextInput({ text: this.tunnelTargetInput, placeholder: '目标 1.1.1.1:53' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.tunnelTargetInput = text; })
                  Button('添加', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => this.addTunnelRow())
                }.width('100%').alignItems(VerticalAlign.Center)
                ForEach(this.tunnelRows, (t: TunnelForwardRow, idx: number) => {
                  Row({ space: 8 }) {
                    Text(`${t.network} ${t.address} → ${t.target} (${t.proxy})`).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('移除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => this.removeTunnelRow(idx))
                  }.width('100%').alignItems(VerticalAlign.Center)
                }, (t: TunnelForwardRow, idx: number) => `${idx}-${t.address}-${t.target}`)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })

              Column({ space: 8 }) {
                Text('入站代理认证 (authentication)').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Text('开启局域网共享（Allow-LAN）时建议配置代理账号密码保护混合端口').fontSize(NativeUiTheme.MICRO)
                  .fontColor($r('app.color.native_muted')).width('100%')
                Row({ space: 8 }) {
                  TextInput({ text: this.authUserInput, placeholder: '用户名' })
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.authUserInput = text; })
                  TextInput({ text: this.authPassInput, placeholder: '密码' })
                    .type(InputType.Password)
                    .fontSize(NativeUiTheme.CAPTION).height(40).borderRadius(12).layoutWeight(1)
                    .backgroundColor($r('app.color.native_track'))
                    .onChange((text: string) => { this.authPassInput = text; })
                  Button('添加', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(34)
                    .fontColor(Color.White).backgroundColor($r('app.color.native_primary'))
                    .onClick(() => this.addAuthRow())
                }.width('100%').alignItems(VerticalAlign.Center)
                ForEach(this.authRows, (a: ProxyAuthAccount) => {
                  Row({ space: 8 }) {
                    Text(`${a.username}  :  ••••••`).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text')).layoutWeight(1)
                    Button('移除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO).height(26)
                      .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_track'))
                      .onClick(() => this.removeAuthRow(a.username))
                  }.width('100%').alignItems(VerticalAlign.Center)
                }, (a: ProxyAuthAccount) => a.username)
              }
              .width('100%').padding(NativeUiTheme.CARD_PADDING).borderRadius(NativeUiTheme.CARD_RADIUS)
              .backgroundColor($r('app.color.native_surface')).border({ width: 1, color: $r('app.color.native_border') })
            }.width('100%')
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
