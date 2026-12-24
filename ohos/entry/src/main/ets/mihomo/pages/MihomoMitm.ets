/**
 * P3 MITM capture page.
 *
 * The pinned kernel has no HTTPS interception, so capture is done by a
 * standalone loopback proxy (mihomo/mitm, shipped as libmihomo_mitm.so behind
 * the libmihomo_mitm_napi.so bridge). The kernel only learns about it through
 * two injected config entries: a `type: http` proxy named MITM and global rules
 * that route every TCP connection (except the kernel bypass listener) at it.
 * Capture covers every host; there is no domain allow-list any more. Injection
 * happens when the VPN ability starts the kernel.
 *
 * Trust boundary: the CA this proxy signs with is app-private until the user
 * installs it in the system/user store. The page only shows the certificate
 * path and never claims that HTTPS bodies are visible before that step.
 *
 * Certificate wizard (task book P3 #6): the decisions and the wording live in
 * data/MitmCertState.ets, the platform calls in data/MitmCertStore.ets. The
 * trust check answers "unknown" whenever it cannot read the user certificate
 * store; installing and removing stay system-settings actions.
 */
import { common } from '@kit.AbilityKit';
import {
  MITM_BODY_PREVIEW_LIMIT,
  MITM_CA_SUBDIR,
  MITM_EXPORT_BODY_LIMIT,
  MITM_MAX_RECORDS,
  MITM_PORT,
  MitmBodyPreview,
  MitmRecord,
  bodyCaption,
  bodyKindBadge,
  bodyNotice,
  cleanBodies,
  ensureCa,
  exportFileName,
  exportRecord,
  isMitmListenerUp,
  lastProxyError,
  nextPreviewBudget,
  proxyStatus,
  recordBodyPreview,
  recentRecords,
  startProxyCaptureAll,
  stopProxy
} from '../data/MitmApi';
import {
  loadMitmPrefs,
  MITM_BYPASS_UPSTREAM,
  saveChainKernel,
  saveMitmPrefs,
  saveRejectQuic,
  saveUpstreamSetting,
  validateUpstreamSetting
} from '../data/MitmRoutes';
import {
  CompiledUserRewrites,
  compileUserRewrites,
  describeUserRewrite,
  loadUserRewrites,
  saveUserRewrites,
  UserRewriteKind,
  UserRewritePhase,
  UserRewriteRule,
  validateUserRewrite
} from '../data/MitmRewriteStore';
import { MitmReplayResult, replayMitmRecord } from '../data/MitmReplay';
import { exportCaToPicker } from '../data/MitmCertExport';
import {
  CA_EXPORT_FILE_NAME,
  MitmCaTrust,
  PINNING_NOTE,
  caPathFor,
  caRotated,
  checkCaTrust,
  formatFingerprint,
  installGuideSteps,
  pemFingerprint,
  removeGuideSteps,
  resetCaFiles,
  resetWarning,
  trustDetail,
  trustHeadline
} from '../data/MitmCertState';
import { DeviceCaFilesIo, DeviceCaStoreIo, PlatformCaDigestIo, readCaPem } from '../data/MitmCertStore';
import {
  MitmRecordFacet,
  TimingSegment,
  chainHint,
  cleanBodiesOnDisk,
  captureStateLabel,
  contentTypeBadge,
  filterRecords,
  filterRecordsByFacet,
  headerLines,
  isDecryptedRecord,
  loadRecordsFromDisk,
  mergeRecords,
  parseQueryParams,
  protocolSummary,
  recordFailureDetail,
  recordToCurl,
  recordsToHar,
  stageSummary,
  timingSegments,
  timingSummary,
  tlsMetadataLines
} from '../data/MitmRecords';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { SystemSharePanel, shareExportedRecordWith } from '../data/MitmShare';
import { MihomoApi } from '../data/MihomoApi';
import { startMihomoVpn, stopMihomoVpn } from '../data/VpnControl';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import {
  buildAndWriteHookManifestAsync,
  loadEnabledModuleAdditions,
  loadScriptDeclarations,
  mergeHookDeclarations,
  MitmDeclarativeAdditions
} from '../data/MitmHooks';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyMitmAdditions, LegacyReport } from '../data/LegacyRules';
import {
  MITM_ACTION_DEFER,
  MITM_ACTION_START,
  MITM_ACTION_STOP,
  MITM_OWNER_EXTENSION,
  deferHint,
  listenerOwner,
  ownedStatusLine,
  ownershipNotice,
  pageToggleAction,
  reconcileMessage,
  shouldReleaseForKernel,
  toggleActionMessage
} from '../data/MitmOwnership';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';

const UPSTREAM_NOTE_DIRECT: string = '未配置上游：解密流量直连源站（默认）。';
const UPSTREAM_NOTE_KERNEL: string =
  '注意：上游若是本应用的内核端口，内核必须把代理自己的出站送往 MITM 规则以外的出口' +
  '（例如为它单独开一个指定代理的 listener），否则请求会在源站证书校验处失败并记为 502。';
const RECORD_REFRESH_MS: number = 3000;
const RECENT_RECORD_LIMIT: number = 50;

function upstreamSavedNote(upstream: string): string {
  const base: string = `已保存，下次启动 VPN 生效：解密流量经 ${upstream} 转发；上游不可用时回 502，不会改为直连。`;
  const loopback: boolean = upstream.indexOf('127.0.0.1') >= 0 || upstream.toLowerCase().indexOf('localhost') >= 0;
  return loopback ? `${base}${UPSTREAM_NOTE_KERNEL}` : base;
}

@Entry
@Component
struct MihomoMitm {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State proxyEnabled: boolean = false;
  @State running: boolean = false;
  @State statusLine: string = '未启动';
  @State caPathText: string = '';
  @State records: MitmRecord[] = [];
  @State queryText: string = '';
  @State facet: MitmRecordFacet = 'all';
  /** True after a search loaded the retained 200-record history once. */
  @State fullHistoryLoaded: boolean = false;
  @State selected: MitmRecord | null = null;
  @State detailOpen: boolean = false;
  @State detailTab: string = 'overview';
  @State reqPreview: MitmBodyPreview = new MitmBodyPreview();
  @State respPreview: MitmBodyPreview = new MitmBodyPreview();
  @State reqPreviewLimit: number = MITM_BODY_PREVIEW_LIMIT;
  @State respPreviewLimit: number = MITM_BODY_PREVIEW_LIMIT;
  @State exportNotice: string = '';
  @State reconcileNotice: string = '';
  @State actionNotice: string = '';
  @State toggleBusy: boolean = false;
  @State scriptsEnabled: boolean = true;
  @State wizardOpen: boolean = false;
  @State trust: MitmCaTrust | null = null;
  @State caFingerprint: string = '';
  @State wizardNotice: string = '';
  @State installSteps: string[] = installGuideSteps();
  @State removeSteps: string[] = removeGuideSteps();
  @State upstreamText: string = '';
  @State upstreamNote: string = UPSTREAM_NOTE_DIRECT;
  @State rejectQuic: boolean = true;
  @State chainKernel: boolean = false;
  @State rulesOpen: boolean = false;
  @State userRules: UserRewriteRule[] = [];
  @State ruleKind: UserRewriteKind = 'reject';
  @State rulePhase: UserRewritePhase = 'response';
  @State rulePattern: string = '';
  @State ruleAction: string = 'reject-200';
  @State ruleTarget: string = '';
  @State ruleValue: string = '';
  @State ruleNotice: string = '';
  @State replaying: boolean = false;
  @State replayResult: MitmReplayResult | null = null;
  /** Standing notice while the VPN extension holds the listener (K22). */
  @State ownershipNote: string = '';
  /** A tunnel session owns the proxy: its CA lives in the extension process. */
  private tunnelRunning: boolean = false;
  private syncingToggle: boolean = false;
  private context: common.Context | null = null;
  private recordTimer: number = -1;
  private refreshGeneration: number = 0;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.statusLine = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.context = host;
    this.reload();
    this.startRecordRefresh();
  }

  aboutToDisappear(): void {
    this.stopRecordRefresh();
  }

  private startRecordRefresh(): void {
    if (this.recordTimer >= 0) {
      return;
    }
    // The listener usually lives in the VPN extension, so the page cannot be
    // pushed new records; poll the documents the proxy shares on disk.
    this.recordTimer = setInterval(() => {
      void this.reconcileAndRefresh();
    }, RECORD_REFRESH_MS);
  }

  private stopRecordRefresh(): void {
    if (this.recordTimer >= 0) {
      clearInterval(this.recordTimer);
      this.recordTimer = -1;
      this.refreshGeneration++;
    }
  }

  private async reload(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const prefs = await loadMitmPrefs(ctx);
    this.setToggleState(prefs.enabled);
    this.scriptsEnabled = prefs.scriptsEnabled;
    this.upstreamText = prefs.upstream;
    this.chainKernel = prefs.chainKernel;
    this.upstreamNote = prefs.upstream.length > 0
      ? upstreamSavedNote(prefs.upstream)
      : (prefs.chainKernel
          ? `已开启「经内核代理」：解密流量将经专用回环入口 ${MITM_BYPASS_UPSTREAM} 走内核选中节点出站（免死循环）。`
          : UPSTREAM_NOTE_DIRECT);
    this.rejectQuic = prefs.rejectQuic;
    this.userRules = loadUserRewrites(ctx.filesDir);
    this.tunnelRunning = await this.kernelReachable();
    await this.reconcile(this.tunnelRunning);
    await this.refreshCertificateState();
    this.refresh();
    await this.refreshOwnership();
  }

  /**
   * Gives a listener left over in this process back to a running tunnel. The extension
   * binds the same port, so a page listener means it could not have injected any rule -
   * including for a VPN session the page did not start itself (KNOWN-ISSUES K22).
   */
  private async reconcile(kernelRunning: boolean): Promise<void> {
    const status = proxyStatus();
    const pageProxyRunning = status !== null && status.running;
    if (!shouldReleaseForKernel(kernelRunning, pageProxyRunning)) {
      return;
    }
    const stopped = stopProxy();
    this.reconcileNotice = stopped.ok ? reconcileMessage() : `页面代理停止失败：${stopped.error}`;
  }

  private async reconcileAndRefresh(): Promise<void> {
    const generation: number = ++this.refreshGeneration;
    const kernelRunning: boolean = await this.kernelReachable();
    if (generation !== this.refreshGeneration) return;
    this.tunnelRunning = kernelRunning;
    await this.reconcile(kernelRunning);
    if (generation !== this.refreshGeneration) return;
    this.refresh();
    await this.refreshOwnership();
  }

  /**
   * Cross-process state (KNOWN-ISSUES K22): while a tunnel runs the listener
   * belongs to the VPN extension and this process's proxy says "not running".
   * A connect probe on the loopback port is the only signal that crosses the
   * boundary; with it the page reports the listener as up, names its owner and
   * says that it cannot be stopped from here.
   */
  private async refreshOwnership(): Promise<void> {
    const generation: number = this.refreshGeneration;
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const status = proxyStatus();
    const pageProxyRunning = status !== null && status.running;
    const listenerUp: boolean = this.tunnelRunning && await isMitmListenerUp(MITM_PORT);
    if (generation !== this.refreshGeneration) return;
    const owner = listenerOwner(this.tunnelRunning, pageProxyRunning, listenerUp);
    this.ownershipNote = ownershipNotice(owner);
    if (!pageProxyRunning && owner === MITM_OWNER_EXTENSION) {
      this.running = true;
      this.statusLine = ownedStatusLine(owner, MITM_PORT);
      // The extension's proxy writes the CA into the same sandbox directory.
      this.caPathText = caPathFor(ctx.filesDir, MITM_CA_SUBDIR, '');
    }
  }

  /**
   * Fingerprint and trust state of the CA on disk. The path is the running
   * proxy's when there is one in this process, else the sandbox file the
   * extension's proxy writes (the two hold separate library instances).
   */
  private async refreshCertificateState(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const status = proxyStatus();
    const caPath: string = caPathFor(ctx.filesDir, MITM_CA_SUBDIR, status === null ? '' : status.caPath);
    const pem: string = readCaPem(caPath);
    const fingerprint: string = pem.length === 0 ? '' : await pemFingerprint(pem, new PlatformCaDigestIo());
    this.caFingerprint = fingerprint;
    this.trust = await checkCaTrust(new DeviceCaStoreIo(), fingerprint);
  }

  /** The reset is destructive and not undoable, so it always goes through a confirmation. */
  private confirmResetCa(): void {
    const own = proxyStatus();
    const pageProxyRunning = own !== null && own.running;
    this.getUIContext().showAlertDialog({
      title: '重置 CA 证书',
      message: resetWarning(this.tunnelRunning, pageProxyRunning),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '删除并重置',
        fontColor: Color.Red,
        action: (): void => {
          this.resetCa();
        }
      }
    });
  }

  private setToggleState(on: boolean): void {
    this.syncingToggle = true;
    this.proxyEnabled = on;
    this.syncingToggle = false;
  }

  private async generateCaNow(): Promise<boolean> {
    const ctx = this.context;
    if (ctx === null) {
      this.wizardNotice = '页面上下文不可用（页面可能已销毁）';
      return false;
    }
    const res = ensureCa(ctx.filesDir);
    if (!res.ok) {
      this.wizardNotice = `CA 生成失败：${res.error}`;
      this.exportNotice = this.wizardNotice;
      return false;
    }
    if (res.value !== undefined && res.value.length > 0) {
      this.caPathText = res.value;
    }
    await this.refreshCertificateState();
    this.wizardNotice = this.caFingerprint.length > 0
      ? 'CA 证书已就绪，可直接点击「导出 CA…」并到系统设置中安装信任。'
      : 'CA 文件已写入，但指纹读取失败，请点击「重新检查」。';
    return this.caFingerprint.length > 0;
  }

  private async restartVpnForMitm(ctx: common.Context, on: boolean): Promise<boolean> {
    const uiCtx = ctx as common.UIAbilityContext;
    this.actionNotice = on ? '正在重启 VPN 以启用抓包代理并注入规则…' : '正在重启 VPN 以停止抓包代理并清理规则…';
    const stopped = await stopMihomoVpn(uiCtx);
    if (!stopped.ok) {
      this.actionNotice = `停止 VPN 失败：${stopped.detail}；请返回首页手动重启 VPN`;
      return false;
    }
    await new Promise<void>((done: () => void) => {
      setTimeout(done, 1200);
    });
    const secret = await loadControllerSecret(ctx);
    const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    const started = await startMihomoVpn(uiCtx, api);
    if (!started.ok) {
      this.actionNotice = `重启 VPN 失败：${started.detail}；请返回首页手动启动 VPN`;
      return false;
    }
    this.tunnelRunning = await this.kernelReachable();
    return true;
  }

  private async resetCa(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const before: string = this.caFingerprint;
    const result = resetCaFiles(new DeviceCaFilesIo(), `${ctx.filesDir}/mihomo/${MITM_CA_SUBDIR}`);
    if (!result.ok) {
      this.wizardNotice = `重置未完成：${result.error}`;
      return;
    }
    // A listener in this process still signs with the CA it loaded at start.
    const own = proxyStatus();
    if (own !== null && own.running) {
      this.setToggleState(false);
      stopProxy();
    }
    await this.refreshCertificateState();
    this.wizardNotice = result.removedCert || result.removedKey
      ? `CA 文件已删除。${caRotated(before, this.caFingerprint)}`
      : '没有可删除的 CA 文件。';
    this.refresh();
  }

  private refresh(): void {
    const status = proxyStatus();
    this.running = status !== null && status.running;
    if (status === null) {
      this.statusLine = '代理未运行';
      this.caPathText = '';
    } else {
      this.statusLine = status.running ? `运行中 ${status.addr}` : '代理未运行';
      this.caPathText = status.caPath;
    }
    // While the tunnel is up the listener belongs to the VPN extension, so this
    // process's list is empty and the record documents on disk are the record of
    // what was decrypted (KNOWN-ISSUES K22).
    const ctx = this.context;
    const disk: MitmRecord[] = ctx === null ? [] : loadRecordsFromDisk(ctx.filesDir, RECENT_RECORD_LIMIT);
    const fresh: MitmRecord[] = mergeRecords(recentRecords(RECENT_RECORD_LIMIT), disk, RECENT_RECORD_LIMIT);
    // A full-history search is a one-off read. Later refreshes only poll the
    // newest records and merge them into the retained history, so the timer
    // never re-parses all 200 documents.
    const limit: number = this.fullHistoryLoaded ? MITM_MAX_RECORDS : RECENT_RECORD_LIMIT;
    this.records = mergeRecords(fresh, this.records, limit);
    if (lastProxyError().length > 0 && !this.running) {
      this.statusLine = `代理未运行：${lastProxyError()}`;
    }
  }

  /**
   * A search should cover every record still retained by the proxy, not just
   * the newest page-sized slice. Load that history once, then let refresh()
   * merge only newly written documents into it.
   */
  private ensureFullHistory(): void {
    if (this.fullHistoryLoaded) {
      return;
    }
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const disk: MitmRecord[] = loadRecordsFromDisk(ctx.filesDir, MITM_MAX_RECORDS);
    const loaded: MitmRecord[] = mergeRecords(recentRecords(MITM_MAX_RECORDS), disk, MITM_MAX_RECORDS);
    this.records = mergeRecords(loaded, this.records, MITM_MAX_RECORDS);
    this.fullHistoryLoaded = true;
  }

  /** Newest first: an auto-refreshed record appears at the top without scrolling. */
  private visibleRecords(): MitmRecord[] {
    const matched: MitmRecord[] = filterRecordsByFacet(this.records, this.queryText, this.facet);
    const newestFirst: MitmRecord[] = [];
    for (let i = matched.length - 1; i >= 0; i--) {
      newestFirst.push(matched[i]);
    }
    return newestFirst;
  }

  /**
   * True when a tunnel session answers on the controller, i.e. the VPN extension owns
   * (or is about to own) the MITM listener. The page's own NAPI instance never sees the
   * extension's proxy, so the controller is the only cross-process signal available.
   */
  private async kernelReachable(): Promise<boolean> {
    try {
      const ctx = this.context;
      if (ctx === null) {
        return false;
      }
      const secret = await loadControllerSecret(ctx);
      const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
      const version = await api.getVersion();
      return version.ok;
    } catch (err) {
      return false;
    }
  }

  /**
   * Validates and stores the upstream on screen. False when the text is not
   * acceptable: nothing is stored then and the note says why.
   */
  private async toggleRejectQuic(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const next: boolean = !this.rejectQuic;
    try {
      await saveRejectQuic(ctx, next);
      this.rejectQuic = next;
      this.statusLine = next
        ? '已开启 QUIC 回落（下次启动 VPN 生效：拒绝全部 UDP/443，浏览器回落 TCP HTTPS）'
        : '已关闭 QUIC 回落（下次启动 VPN 生效：QUIC/HTTP3 流量将不会被解密）';
    } catch (err) {
      this.statusLine = `保存 QUIC 回落开关失败：${(err as Error).message}`;
    }
  }

  private async toggleChainKernel(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const next: boolean = !this.chainKernel;
    try {
      await saveChainKernel(ctx, next);
      this.chainKernel = next;
      this.upstreamNote = next
        ? `已开启「经内核代理」：下次启动 VPN 后，解密流量将经 ${MITM_BYPASS_UPSTREAM} 走内核选中节点出站（自动规避循环）。`
        : (this.upstreamText.trim().length > 0 ? upstreamSavedNote(this.upstreamText.trim()) : UPSTREAM_NOTE_DIRECT);
    } catch (err) {
      this.upstreamNote = `经内核代理设置保存失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async syncUserRewriteManifest(ctx: common.Context): Promise<void> {
    try {
      const additions = loadEnabledModuleAdditions(ctx);
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), ctx.filesDir);
      const legacyRules: LegacyMitmAdditions | null = legacy.ok ? legacy.mitm : null;
      const compiled: CompiledUserRewrites = compileUserRewrites(this.userRules);
      const rewrites: string[] = additions.rewrites.slice();
      if (legacyRules !== null) {
        for (let i = 0; i < legacyRules.rewrites.length; i++) {
          rewrites.push(legacyRules.rewrites[i]);
        }
      }
      for (let i = 0; i < compiled.rewrites.length; i++) {
        rewrites.push(compiled.rewrites[i]);
      }
      const declarativeRules: MitmDeclarativeAdditions = {
        headerRewrites: compiled.headerRewrites,
        bodyRewrites: compiled.bodyRewrites
      };
      const declarations = await loadScriptDeclarations(ctx);
      const combined = mergeHookDeclarations(declarations, additions.declarations);
      const snapshot = await buildAndWriteHookManifestAsync(
        ctx, combined, rewrites, additions.scriptArguments, legacyRules, declarativeRules);
      this.ruleNotice = snapshot.ok
        ? `已保存并写入 manifest.json（运行中的代理 500ms 内热生效，共 ${this.userRules.length} 条规则）`
        : `规则已保存，但快照写入提示：${snapshot.error}`;
    } catch (err) {
      this.ruleNotice = `热重载写入失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private async addUserRule(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const draft: UserRewriteRule = {
      id: `r_${Date.now()}_${this.userRules.length}`,
      enabled: true,
      kind: this.ruleKind,
      pattern: this.rulePattern.trim(),
      phase: this.rulePhase,
      action: this.ruleAction.trim(),
      target: this.ruleTarget.trim(),
      value: this.ruleValue
    };
    const problem: string = validateUserRewrite(draft);
    if (problem.length > 0) {
      this.ruleNotice = problem;
      return;
    }
    const next: UserRewriteRule[] = this.userRules.slice();
    next.unshift(draft);
    if (!saveUserRewrites(ctx.filesDir, next)) {
      this.ruleNotice = '保存规则文件失败';
      return;
    }
    this.userRules = next;
    this.rulePattern = '';
    this.ruleTarget = '';
    this.ruleValue = '';
    await this.syncUserRewriteManifest(ctx);
  }

  private async toggleUserRule(id: string): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const next: UserRewriteRule[] = [];
    for (let i = 0; i < this.userRules.length; i++) {
      const item: UserRewriteRule = this.userRules[i];
      if (item.id === id) {
        const updated: UserRewriteRule = {
          id: item.id,
          enabled: !item.enabled,
          kind: item.kind,
          pattern: item.pattern,
          phase: item.phase,
          action: item.action,
          target: item.target,
          value: item.value
        };
        next.push(updated);
      } else {
        next.push(item);
      }
    }
    if (!saveUserRewrites(ctx.filesDir, next)) {
      this.ruleNotice = '更新规则状态失败';
      return;
    }
    this.userRules = next;
    await this.syncUserRewriteManifest(ctx);
  }

  private async removeUserRule(id: string): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const next: UserRewriteRule[] = this.userRules.filter((item: UserRewriteRule) => item.id !== id);
    if (!saveUserRewrites(ctx.filesDir, next)) {
      this.ruleNotice = '删除规则失败';
      return;
    }
    this.userRules = next;
    await this.syncUserRewriteManifest(ctx);
  }

  private async replaySelected(): Promise<void> {
    const record = this.selected;
    if (record === null || this.replaying) {
      return;
    }
    this.replaying = true;
    this.replayResult = null;
    try {
      this.replayResult = await replayMitmRecord(record, this.reqPreview.text);
    } finally {
      this.replaying = false;
    }
  }

  private async saveUpstream(): Promise<boolean> {
    const ctx = this.context;
    if (ctx === null) {
      this.statusLine = '页面上下文不可用（页面可能已销毁）';
      return false;
    }
    const problem: string = validateUpstreamSetting(this.upstreamText, MITM_PORT);
    if (problem.length > 0) {
      this.upstreamNote = problem;
      return false;
    }
    const value: string = this.upstreamText.trim();
    try {
      await saveUpstreamSetting(ctx, value);
    } catch (err) {
      this.upstreamNote = `上游未保存：${(err as Error).message}`;
      return false;
    }
    this.upstreamText = value;
    this.upstreamNote = value.length > 0 ? upstreamSavedNote(value) : UPSTREAM_NOTE_DIRECT;
    return true;
  }

  private async toggle(on: boolean): Promise<void> {
    if (this.toggleBusy) {
      return;
    }
    this.toggleBusy = true;
    this.reconcileNotice = '';
    this.actionNotice = '';
    try {
      const ctx = this.context;
      if (ctx === null) {
        this.actionNotice = '页面上下文不可用（页面可能已销毁）';
        this.setToggleState(!on);
        return;
      }
      // Always make sure the CA exists when turning capture on, so certificate
      // export never fails with "CA not generated yet".
      if (on) {
        const caRes = ensureCa(ctx.filesDir);
        if (caRes.ok && caRes.value !== undefined && caRes.value.length > 0) {
          this.caPathText = caRes.value;
        }
        await this.refreshCertificateState();
      }
      // The upstream on screen travels with a capture start; an unacceptable
      // one is reported instead of silently kept as it was.
      const upstreamSaved: boolean = await this.saveUpstream();
      if (on && !upstreamSaved) {
        this.setToggleState(false);
        this.actionNotice = '上游设置无效，请先改正或清空';
        return;
      }
      // Capture covers every host; the legacy host list is no longer a gate.
      await saveMitmPrefs(ctx, on, []);
      const prefs = await loadMitmPrefs(ctx);
      this.scriptsEnabled = prefs.scriptsEnabled;
      const kernelRunning = await this.kernelReachable();
      this.tunnelRunning = kernelRunning;
      const action = pageToggleAction(on, kernelRunning);
      if (action === MITM_ACTION_START) {
        const additions = loadEnabledModuleAdditions(ctx);
        // Master switch off: no snapshot is written and the proxy gets no scripts
        // directory, so neither hooks nor module rewrites can run.
        let hooksEnabled = false;
        const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), ctx.filesDir);
        // LegacyMitmAdditions, not the narrower MitmRuleAdditions: the legacy
        // rewrites are merged below, and only the wide type carries them.
        const legacyRules: LegacyMitmAdditions | null = legacy.ok ? legacy.mitm : null;
        const legacyActive: boolean = legacyRules !== null &&
          (legacyRules.blocks.length > 0 || legacyRules.maps.length > 0 || legacyRules.rewrites.length > 0);
        const rewrites: string[] = additions.rewrites.slice();
        if (legacyRules !== null) {
          for (let i = 0; i < legacyRules.rewrites.length; i++) {
            rewrites.push(legacyRules.rewrites[i]);
          }
        }
        if (this.scriptsEnabled || legacyActive) {
          const declarations = await loadScriptDeclarations(ctx);
          const combined = mergeHookDeclarations(declarations, additions.declarations);
          const snapshot = await buildAndWriteHookManifestAsync(
            ctx, combined, rewrites, additions.scriptArguments, legacyRules);
          if (!snapshot.ok) {
            this.actionNotice = `脚本快照跳过：${snapshot.error}`;
          }
          hooksEnabled = snapshot.ok && (snapshot.scripts > 0 || rewrites.length > 0 || legacyActive);
        }
        const prefsNow = await loadMitmPrefs(ctx);
        const effectiveUpstream: string = prefsNow.upstream.length > 0
          ? prefsNow.upstream
          : (prefsNow.chainKernel ? MITM_BYPASS_UPSTREAM : '');
        const result = startProxyCaptureAll(ctx.filesDir, hooksEnabled, effectiveUpstream);
        if (!result.ok) {
          this.setToggleState(false);
          this.actionNotice = `启动失败：${result.error}`;
          return;
        }
        this.setToggleState(true);
        this.actionNotice = toggleActionMessage(action, kernelRunning);
      } else if (action === MITM_ACTION_DEFER || (action === MITM_ACTION_STOP && kernelRunning)) {
        // VPN is already running: restart it cleanly so the VPN extension
        // immediately starts/stops the MITM proxy and reconciles kernel rules.
        this.setToggleState(on);
        const restarted: boolean = await this.restartVpnForMitm(ctx, on);
        if (restarted) {
          this.actionNotice = on
            ? '抓包代理已生效（VPN 已自动重启并注入 MITM 规则）'
            : '抓包代理已关闭（VPN 已自动重启并移除 MITM 规则）';
        }
      } else if (action === MITM_ACTION_STOP) {
        const result = stopProxy();
        if (!result.ok) {
          this.actionNotice = `停止失败：${result.error}`;
          this.refresh();
          return;
        }
        this.setToggleState(false);
        this.actionNotice = toggleActionMessage(action, kernelRunning);
      }
      await this.refreshCertificateState();
      this.refresh();
      await this.refreshOwnership();
    } finally {
      this.toggleBusy = false;
    }
  }

  private select(record: MitmRecord): void {
    this.selected = record;
    this.reqPreviewLimit = MITM_BODY_PREVIEW_LIMIT;
    this.respPreviewLimit = MITM_BODY_PREVIEW_LIMIT;
    this.reqPreview = recordBodyPreview(record, 'request', this.reqPreviewLimit);
    this.respPreview = recordBodyPreview(record, 'response', this.respPreviewLimit);
    this.replayResult = null;
    this.detailOpen = true;
  }

  private selectedIndexInVisible(): number {
    if (this.selected === null) {
      return -1;
    }
    const list: MitmRecord[] = this.visibleRecords();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === this.selected.id) {
        return i;
      }
    }
    return -1;
  }

  private stepSelected(delta: number): void {
    const list: MitmRecord[] = this.visibleRecords();
    if (list.length === 0) {
      return;
    }
    const idx: number = this.selectedIndexInVisible();
    if (idx < 0) {
      this.select(list[0]);
      return;
    }
    const next: number = idx + delta;
    if (next >= 0 && next < list.length) {
      this.select(list[next]);
    }
  }

  private selectedPositionLabel(): string {
    const list: MitmRecord[] = this.visibleRecords();
    const idx: number = this.selectedIndexInVisible();
    if (idx < 0 || list.length === 0) {
      return '';
    }
    return `第 ${idx + 1} / ${list.length} 条`;
  }

  private expandPreview(kind: string): void {
    if (this.selected === null) {
      return;
    }
    if (kind === 'request') {
      this.reqPreviewLimit = nextPreviewBudget(this.reqPreviewLimit);
      this.reqPreview = recordBodyPreview(this.selected, 'request', this.reqPreviewLimit);
    } else {
      this.respPreviewLimit = nextPreviewBudget(this.respPreviewLimit);
      this.respPreview = recordBodyPreview(this.selected, 'response', this.respPreviewLimit);
    }
  }

  private copyPreviewBody(kind: string): void {
    const preview: MitmBodyPreview = kind === 'request' ? this.reqPreview : this.respPreview;
    if (preview.text.length === 0) {
      this.exportNotice = kind === 'request' ? '请求体为空' : '响应体为空';
      return;
    }
    void NativeUiStore.invoke('copyText', preview.text).then((ok: boolean) => {
      const side: string = kind === 'request' ? '请求体' : '响应体';
      this.exportNotice = ok ? `已复制${side}` : `复制${side}失败`;
    });
  }

  private copyDecodedBlocks(kind: string): void {
    const preview: MitmBodyPreview = kind === 'request' ? this.reqPreview : this.respPreview;
    if (preview.decoded.length === 0) {
      return;
    }
    void NativeUiStore.invoke('copyText', preview.decoded.join('\n\n')).then((ok: boolean) => {
      this.exportNotice = ok ? '已复制内嵌解码内容' : '复制内嵌解码失败';
    });
  }

  private async exportCa(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      this.exportNotice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const status = proxyStatus();
    // The extension's proxy is invisible here (separate library instances), so
    // the path falls back to the sandbox file that proxy writes.
    let path: string = caPathFor(ctx.filesDir, MITM_CA_SUBDIR, status === null ? '' : status.caPath);
    if (readCaPem(path).length === 0) {
      const generated: boolean = await this.generateCaNow();
      if (!generated) {
        return;
      }
      path = caPathFor(ctx.filesDir, MITM_CA_SUBDIR, this.caPathText);
    }
    const result = await exportCaToPicker(path, CA_EXPORT_FILE_NAME);
    this.exportNotice = result.ok ? `CA 已导出到 ${result.uri}` : result.error;
    this.wizardNotice = this.exportNotice;
  }

  private async exportSelected(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      this.exportNotice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const record = this.selected;
    if (record === null) {
      this.exportNotice = '先选择一条记录再导出';
      return;
    }
    // The private export stays the fallback path: the share panel is opened on
    // that file, and cancel/failure only changes the notice, never the file.
    const result = exportRecord(ctx.filesDir, record);
    if (!result.ok) {
      this.exportNotice = result.error;
      return;
    }
    this.exportNotice = `已导出 ${result.path}`;
    const shared = await shareExportedRecordWith(new SystemSharePanel(), ctx, result,
      exportFileName(record));
    this.exportNotice = shared.message;
  }

  private bodyHint(record: MitmRecord): string {
    const req = record.reqBytes;
    const resp = record.respBytes;
    const mask = record.reqBodyFile === undefined && record.respBodyFile === undefined ? '（未保留 body）' : '';
    return `${req} B → ${resp} B ${mask}${record.truncated ? ' 已截断' : ''}`;
  }

  /** 详情里的链路分段：只有真的跑过的段，按发生顺序。 */
  private detailSegments(record: MitmRecord): TimingSegment[] {
    return timingSegments(record.timing);
  }

  /**
   * 详情里的链路结论。失败记录说清断在哪一段；成功记录说清时间花在哪，
   * 这是这一页回答「为什么慢」的地方，而不是把总耗时再抄一遍。
   */
  private chainVerdict(record: MitmRecord): string {
    const failed: string = recordFailureDetail(record);
    if (failed.length > 0) {
      return failed;
    }
    const parts: string = timingSummary(record.timing);
    if (parts.length === 0) {
      return '无分段耗时（旧记录或未建立到源站的连接）';
    }
    return record.timing !== undefined && record.timing.reused === true
      ? `复用连接 · ${parts}`
      : parts;
  }

  /**
   * 详情里的解密证据：双向 HTTP 协议、两段 TLS 的协商结果，或客户端拒绝代理证书时
   * 它实际发来的 ClientHello。旧记录没有这些字段，返回空列表，页面不补猜。
   */
  private detailTlsLines(): string[] {
    const record = this.selected;
    if (record === null) {
      return [];
    }
    return tlsMetadataLines(record);
  }

  @Builder
  chip(label: string, primary: boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.MICRO)
      .height(30)
      .padding({ left: 12, right: 12 })
      .fontColor(primary ? Color.White : $r('app.color.native_text'))
      .backgroundColor(primary ? $r('app.color.native_primary') : $r('app.color.native_track'))
      .onClick(action)
  }

  build() {
    Scroll() {
      Column({ space: 10 }) {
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
          Text('MITM 抓包').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text('本机回环代理 · 解密全部域名的 HTTP(S) 流量').fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Center)

      Column({ space: 6 }) {
        Text(this.statusLine).fontSize(NativeUiTheme.BODY_MEDIUM)
          .fontColor(this.running ? $r('app.color.native_success') : $r('app.color.native_warning'))
          .width('100%')
        if (this.actionNotice.length > 0) {
          Text(this.actionNotice).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_primary')).width('100%')
        }
        if (this.reconcileNotice.length > 0) {
          Text(this.reconcileNotice).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_warning')).width('100%')
        }
        if (this.ownershipNote.length > 0) {
          Text(this.ownershipNote).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_warning')).width('100%')
        }
        if (this.caPathText.length > 0) {
          Text(`CA 证书：${this.caPathText}`).fontSize(NativeUiTheme.MICRO)
            .fontColor($r('app.color.native_muted')).maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
        }
        if (!this.scriptsEnabled) {
          Text('脚本总开关已关闭：代理不加载脚本与模块重写（仍解密全部域名的 HTTP(S) 流量）。在「脚本」页可重新打开。')
            .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_warning')).width('100%')
        }
        Text('把 CA 导入系统或用户证书库后，浏览器/应用才会信任解密连接（导出、检查、安装与移除见「证书向导」）；代理只监听 127.0.0.1，不对外网开放。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })

      Row({ space: 8 }) {
        Text(this.toggleBusy ? '正在切换抓包代理…' : '启用抓包代理')
          .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text'))
        Toggle({ type: ToggleType.Switch, isOn: this.proxyEnabled })
          .selectedColor($r('app.color.native_primary'))
          .enabled(!this.toggleBusy)
          .onChange((on: boolean) => {
            if (this.syncingToggle || this.toggleBusy || on === this.proxyEnabled) {
              return;
            }
            this.proxyEnabled = on;
            void this.toggle(on);
          })
        Blank()
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        this.chip('刷新', false, () => { this.reconcileAndRefresh(); })
        this.chip('清空 body', false, () => {
          cleanBodies(20);
          const ctx = this.context;
          if (ctx !== null) {
            cleanBodiesOnDisk(ctx.filesDir, 20);
          }
          this.refresh();
        })
        this.chip(this.rulesOpen ? '返回抓包' : `改写规则(${this.userRules.length})`, this.rulesOpen, () => {
          this.rulesOpen = !this.rulesOpen;
          if (this.rulesOpen) {
            this.wizardOpen = false;
          }
        })
        this.chip(this.wizardOpen ? '返回抓包' : '证书向导', false, () => {
          if (!this.wizardOpen) {
            this.rulesOpen = false;
          }
          this.openWizard(!this.wizardOpen);
        })
      }.width('100%')

      if (this.exportNotice.length > 0) {
        Text(this.exportNotice).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      }
      if (this.wizardNotice.length > 0) {
        Text(this.wizardNotice).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      }

      if (this.wizardOpen) {
        this.certificateWizard()
      } else if (this.rulesOpen) {
        this.rewriteRulesEditor()
      } else {
        Column({ space: 4 }) {
          Text('全局解密（已移除域名限制）')
            .fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).width('100%')
          Text('开启后所有域名的 HTTP/HTTPS 流量（全部 TCP 连接）都会经本机代理解密并记录；非 TLS 协议自动回退为透明隧道，不会中断。内核规则下次启动 VPN 生效。')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }.width('100%').padding(12).borderRadius(12)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Row({ space: 8 }) {
          TextInput({
            text: this.upstreamText,
            placeholder: '可选上游：如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080'
          })
            .fontSize(NativeUiTheme.CAPTION)
            .height(40)
            .borderRadius(12)
            .backgroundColor($r('app.color.native_surface'))
            .border({ width: 1, color: $r('app.color.native_border') })
            .layoutWeight(1)
            .onChange((value: string) => {
              this.upstreamText = value;
            })
          this.chip('保存上游', true, () => { this.saveUpstream(); })
        }.width('100%').alignItems(VerticalAlign.Center)
        Text(this.upstreamNote).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')

        Row({ space: 6 }) {
          Text(`已加载 ${this.records.length} 条`).fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
          Text(this.fullHistoryLoaded
            ? `已载入全部历史（上限 ${MITM_MAX_RECORDS} 条）· 3 秒增量刷新 · 最新在上`
            : `最近 ${RECENT_RECORD_LIMIT} 条 · 搜索时载入全部历史 · 最新在上`).fontSize(NativeUiTheme.MICRO)
            .fontColor($r('app.color.native_muted')).layoutWeight(1)
          if (!this.fullHistoryLoaded) {
            this.chip('载入全部', false, () => { this.ensureFullHistory(); })
          }
        }.width('100%').alignItems(VerticalAlign.Center)

        Search({ value: this.queryText, placeholder: '筛选：方法、域名、路径或状态码' })
          .height(NativeUiTheme.SEARCH_HEIGHT)
          .backgroundColor($r('app.color.native_surface'))
          .placeholderColor($r('app.color.native_muted'))
          .textFont({ size: NativeUiTheme.BODY_MEDIUM })
          .onChange((value: string) => {
            this.queryText = value;
            if (value.trim().length > 0) {
              this.ensureFullHistory();
            }
          })
        Row({ space: 6 }) {
          ForEach(['all', 'decrypted', 'errors', 'post'], (item: string) => {
            Button(item === 'all' ? '全部' : item === 'decrypted' ? '仅解密' : item === 'errors' ? '仅错误' : 'POST', { type: ButtonType.Capsule })
              .height(28).fontSize(NativeUiTheme.MICRO)
              .padding({ left: 10, right: 10 })
              .backgroundColor(this.facet === item ? this.accent : $r('app.color.native_surface'))
              .fontColor(this.facet === item ? Color.White : $r('app.color.native_text'))
              .onClick(() => {
                this.facet = item as MitmRecordFacet;
                if (this.facet !== 'all') {
                  this.ensureFullHistory();
                }
              })
          }, (item: string) => `${item}-${this.facet}`)
          Blank()
          Button(this.rejectQuic ? 'QUIC 回落：开' : 'QUIC 回落：关', { type: ButtonType.Capsule })
            .height(28).fontSize(NativeUiTheme.MICRO)
            .padding({ left: 10, right: 10 })
            .backgroundColor(this.rejectQuic ? this.accent : $r('app.color.native_surface'))
            .fontColor(this.rejectQuic ? Color.White : $r('app.color.native_text'))
            .onClick(() => { void this.toggleRejectQuic(); })
        }.width('100%')
        Row({ space: 6 }) {
          Button(this.chainKernel ? '经内核代理：开' : '经内核代理：关', { type: ButtonType.Capsule })
            .height(28).fontSize(NativeUiTheme.MICRO)
            .padding({ left: 10, right: 10 })
            .backgroundColor(this.chainKernel ? this.accent : $r('app.color.native_surface'))
            .fontColor(this.chainKernel ? Color.White : $r('app.color.native_text'))
            .onClick(() => { void this.toggleChainKernel(); })
          Text('开启后解密流量经 mitm-out(7892) 走内核代理节点，自动规避循环')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).layoutWeight(1)
        }.width('100%').alignItems(VerticalAlign.Center)

        if (this.visibleRecords().length === 0) {
          Text(this.records.length === 0
            ? '暂无记录：打开抓包代理并让任意应用产生 HTTPS 请求。'
            : '没有匹配的记录，试试域名、路径或状态码。')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }

        Column({ space: 8 }) {
          ForEach(this.visibleRecords(), (record: MitmRecord) => {
            Column({ space: 4 }) {
                Row({ space: 6 }) {
                  Text(`${record.method} ${record.host}`).fontSize(NativeUiTheme.BODY_MEDIUM)
                    .fontColor($r('app.color.native_text'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  if (contentTypeBadge(record).length > 0) {
                    Text(contentTypeBadge(record)).fontSize(10)
                      .fontColor($r('app.color.native_primary'))
                      .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                      .borderRadius(6)
                      .backgroundColor($r('app.color.native_background'))
                  }
                  Text(captureStateLabel(record)).fontSize(NativeUiTheme.MICRO)
                    .fontColor(isDecryptedRecord(record) ? $r('app.color.native_success') : $r('app.color.native_warning'))
                  Text(`${record.status}`).fontSize(NativeUiTheme.MICRO)
                    .fontColor(record.status >= 400 ? $r('app.color.native_error') : $r('app.color.native_success'))
                }.width('100%')
                Text(`${record.path} · ${record.durationMs}ms · ${this.bodyHint(record)}`)
                  .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                if (chainHint(record).length > 0) {
                  Text(chainHint(record))
                    .fontSize(NativeUiTheme.MICRO)
                    .fontColor(record.stage === undefined ? $r('app.color.native_muted') : $r('app.color.native_error'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                if (protocolSummary(record).length > 0) {
                  Text(protocolSummary(record))
                    .fontSize(NativeUiTheme.MICRO)
                    .fontColor($r('app.color.native_muted'))
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }
              .padding(12)
              .width('100%')
              .backgroundColor($r('app.color.native_surface'))
              .borderRadius(12)
              .border({
                width: this.selected !== null && this.selected.id === record.id ? 2 : 1,
                color: this.selected !== null && this.selected.id === record.id
                  ? this.accent
                  : $r('app.color.native_border')
              })
              .onClick(() => {
                this.select(record);
              })
          }, (record: MitmRecord) => `${record.id}-${this.selected !== null && this.selected.id === record.id}`)
        }
        .width('100%')
      }
      }
      .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8, bottom: 16 })
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
    .scrollBar(BarState.Auto)
    .bindSheet($$this.detailOpen, this.recordDetailSheet(), {
      detents: [SheetSize.LARGE, SheetSize.MEDIUM],
      dragBar: true,
      showClose: true,
      backgroundColor: $r('app.color.native_surface'),
      onDisappear: () => {
        this.detailOpen = false;
      }
    })
  }

  @Builder
  recordDetailSheet() {
    Column({ space: 8 }) {
      if (this.selected !== null) {
        Row({ space: 6 }) {
          Text(this.selectedPositionLabel())
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          Blank()
          Button('上一条', { type: ButtonType.Capsule }).height(28).fontSize(NativeUiTheme.MICRO)
            .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
            .enabled(this.selectedIndexInVisible() > 0)
            .onClick(() => { this.stepSelected(-1); })
          Button('下一条', { type: ButtonType.Capsule }).height(28).fontSize(NativeUiTheme.MICRO)
            .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
            .enabled(this.selectedIndexInVisible() >= 0 && this.selectedIndexInVisible() < this.visibleRecords().length - 1)
            .onClick(() => { this.stepSelected(1); })
          Button('导出', { type: ButtonType.Capsule }).height(28).fontSize(NativeUiTheme.MICRO)
            .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_primary'))
            .onClick(() => { void this.exportSelected(); })
        }.width('100%').alignItems(VerticalAlign.Center)

        Text(`详情 ${this.selected.method} ${this.selected.host}${this.selected.path}`)
          .fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')

        Row({ space: 6 }) {
          ForEach(['overview', 'request', 'response'], (tab: string) => {
            Button(tab === 'overview' ? '概览' : tab === 'request' ? '请求' : '响应', { type: ButtonType.Capsule })
              .height(28).fontSize(NativeUiTheme.MICRO)
              .padding({ left: 12, right: 12 })
              .backgroundColor(this.detailTab === tab ? this.accent : $r('app.color.native_background'))
              .fontColor(this.detailTab === tab ? Color.White : $r('app.color.native_text'))
              .onClick(() => { this.detailTab = tab; })
          }, (tab: string) => `${tab}-${this.detailTab}`)
          Blank()
          Button('复制 cURL', { type: ButtonType.Capsule }).height(28).fontSize(NativeUiTheme.MICRO)
            .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
            .onClick(() => {
              if (this.selected === null) return;
              const cmd: string = recordToCurl(this.selected, this.reqPreview.text);
              void NativeUiStore.invoke('copyText', cmd).then((ok: boolean) => {
                this.exportNotice = ok ? '已复制 cURL 命令' : '复制 cURL 失败';
              });
            })
          Button('复制 HAR', { type: ButtonType.Capsule }).height(28).fontSize(NativeUiTheme.MICRO)
            .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
            .onClick(() => {
              if (this.selected === null) return;
              const har: string = recordsToHar([this.selected]);
              void NativeUiStore.invoke('copyText', har).then((ok: boolean) => {
                this.exportNotice = ok ? '已复制 HAR 1.2 JSON' : '复制 HAR 失败';
              });
            })
        }.width('100%')

        if (this.exportNotice.length > 0) {
          Text(this.exportNotice).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_primary')).width('100%')
        }

        Scroll() {
          Column({ space: 8 }) {
            if (this.detailTab === 'overview') {
              Text(this.chainVerdict(this.selected))
                .fontSize(NativeUiTheme.MICRO)
                .fontColor(this.selected.stage === undefined ? $r('app.color.native_muted') : $r('app.color.native_error'))
                .width('100%')
              if (this.detailTlsLines().length > 0) {
                Column({ space: 2 }) {
                  ForEach(this.detailTlsLines(), (line: string, index: number) => {
                    Text(line)
                      .fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_muted'))
                      .width('100%')
                  }, (line: string, index: number) => `${index}-${line}`)
                }
                .width('100%')
                .padding(10)
                .borderRadius(10)
                .backgroundColor($r('app.color.native_background'))
              }
              if (isDecryptedRecord(this.selected)) {
                Row({ space: 8 }) {
                  Button(this.replaying ? '重放中…' : '重放请求').height(30).fontSize(NativeUiTheme.MICRO).borderRadius(12)
                    .backgroundColor(this.accent).fontColor(Color.White)
                    .enabled(!this.replaying)
                    .onClick(() => { void this.replaySelected(); })
                }.width('100%')
              }
              if (this.replayResult !== null) {
                Column({ space: 4 }) {
                  Text(this.replayResult.ok
                    ? `重放响应：HTTP ${this.replayResult.status} · ${this.replayResult.durationMs}ms`
                    : `重放失败（${this.replayResult.durationMs}ms）：${this.replayResult.error}`)
                    .fontSize(NativeUiTheme.MICRO)
                    .fontColor(this.replayResult.ok ? $r('app.color.native_success') : $r('app.color.native_error'))
                    .width('100%')
                  if (this.replayResult.preview.length > 0) {
                    Text(this.replayResult.preview)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').maxLines(8).textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }
                }
                .width('100%')
                .padding(10)
                .borderRadius(10)
                .backgroundColor($r('app.color.native_background'))
              }
              if (this.detailSegments(this.selected).length > 0) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.detailSegments(this.selected), (segment: TimingSegment) => {
                    Text(`${segment.label} ${segment.ms}ms`)
                      .fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_text'))
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .margin({ right: 6, bottom: 4 })
                      .borderRadius(8)
                      .backgroundColor($r('app.color.native_background'))
                      .border({ width: 1, color: $r('app.color.native_border') })
                  }, (segment: TimingSegment) => segment.label)
                }.width('100%')
              }
              if (parseQueryParams(this.selected.path).length > 0) {
                Text(`Query 参数 (${parseQueryParams(this.selected.path).length})`)
                  .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                Column({ space: 2 }) {
                  ForEach(parseQueryParams(this.selected.path), (line: string, index: number) => {
                    Text(line).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                  }, (line: string, index: number) => `q-${index}-${line}`)
                }.width('100%').padding(10).borderRadius(10).backgroundColor($r('app.color.native_background'))
              }
            } else if (this.detailTab === 'request') {
              if (parseQueryParams(this.selected.path).length > 0) {
                Text(`Query 参数 (${parseQueryParams(this.selected.path).length})`)
                  .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                Column({ space: 2 }) {
                  ForEach(parseQueryParams(this.selected.path), (line: string, index: number) => {
                    Text(line).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                  }, (line: string, index: number) => `rq-${index}-${line}`)
                }.width('100%').padding(10).borderRadius(10).backgroundColor($r('app.color.native_background'))
              }
              Text(`请求头 (${headerLines(this.selected.reqHeaders).length})`)
                .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              if (headerLines(this.selected.reqHeaders).length > 0) {
                Column({ space: 2 }) {
                  ForEach(headerLines(this.selected.reqHeaders), (line: string, index: number) => {
                    Text(line).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                  }, (line: string, index: number) => `rh-${index}-${line}`)
                }.width('100%').padding(10).borderRadius(10).backgroundColor($r('app.color.native_background'))
              } else {
                Text('（无请求头）').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              }
              Row({ space: 6 }) {
                Text('请求 body').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                if (bodyKindBadge(this.reqPreview.kind).length > 0) {
                  Text(bodyKindBadge(this.reqPreview.kind)).fontSize(10).fontColor($r('app.color.native_primary'))
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(6)
                    .backgroundColor($r('app.color.native_background'))
                }
                Blank()
                if (this.reqPreview.truncated && this.reqPreviewLimit < MITM_EXPORT_BODY_LIMIT) {
                  Button('展开更多').height(24).fontSize(10).borderRadius(10)
                    .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_primary'))
                    .onClick(() => { this.expandPreview('request'); })
                }
                if (this.reqPreview.text.length > 0) {
                  Button('复制').height(24).fontSize(10).borderRadius(10)
                    .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
                    .onClick(() => { this.copyPreviewBody('request'); })
                }
              }.width('100%').alignItems(VerticalAlign.Center)
              Column({ space: 6 }) {
                if (this.reqPreview.text.length > 0) {
                  Text(this.reqPreview.text)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).fontFamily('monospace')
                    .width('100%')
                }
                if (bodyNotice(this.reqPreview, '（空）').length > 0) {
                  Text(bodyNotice(this.reqPreview, '（空）'))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (bodyCaption(this.reqPreview).length > 0) {
                  Text(bodyCaption(this.reqPreview))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.reqPreview.decoded.length > 0) {
                  Row({ space: 6 }) {
                    Text(`内嵌解码 (${this.reqPreview.decoded.length})`)
                      .fontSize(NativeUiTheme.MICRO).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.native_primary'))
                    Blank()
                    Button('复制解码').height(22).fontSize(10).borderRadius(10)
                      .backgroundColor($r('app.color.native_surface')).fontColor($r('app.color.native_text'))
                      .onClick(() => { this.copyDecodedBlocks('request'); })
                  }.width('100%').alignItems(VerticalAlign.Center)
                  ForEach(this.reqPreview.decoded, (block: string, index: number) => {
                    Text(block)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                      .padding(8).borderRadius(8).backgroundColor($r('app.color.native_surface'))
                  }, (block: string, index: number) => `req-dec-${index}-${block.length}`)
                }
              }.alignItems(HorizontalAlign.Start).width('100%').padding(10).borderRadius(10)
              .backgroundColor($r('app.color.native_background'))
            } else {
              Text(`响应头 (${headerLines(this.selected.respHeaders).length})`)
                .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              if (headerLines(this.selected.respHeaders).length > 0) {
                Column({ space: 2 }) {
                  ForEach(headerLines(this.selected.respHeaders), (line: string, index: number) => {
                    Text(line).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                  }, (line: string, index: number) => `sh-${index}-${line}`)
                }.width('100%').padding(10).borderRadius(10).backgroundColor($r('app.color.native_background'))
              } else {
                Text('（无响应头）').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
              }
              Row({ space: 6 }) {
                Text('响应 body').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                if (bodyKindBadge(this.respPreview.kind).length > 0) {
                  Text(bodyKindBadge(this.respPreview.kind)).fontSize(10).fontColor($r('app.color.native_primary'))
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 }).borderRadius(6)
                    .backgroundColor($r('app.color.native_background'))
                }
                Blank()
                if (this.respPreview.truncated && this.respPreviewLimit < MITM_EXPORT_BODY_LIMIT) {
                  Button('展开更多').height(24).fontSize(10).borderRadius(10)
                    .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_primary'))
                    .onClick(() => { this.expandPreview('response'); })
                }
                if (this.respPreview.text.length > 0) {
                  Button('复制').height(24).fontSize(10).borderRadius(10)
                    .backgroundColor($r('app.color.native_background')).fontColor($r('app.color.native_text'))
                    .onClick(() => { this.copyPreviewBody('response'); })
                }
              }.width('100%').alignItems(VerticalAlign.Center)
              Column({ space: 6 }) {
                if (this.respPreview.text.length > 0) {
                  Text(this.respPreview.text)
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text')).fontFamily('monospace')
                    .width('100%')
                }
                if (bodyNotice(this.respPreview, '（空）').length > 0) {
                  Text(bodyNotice(this.respPreview, '（空）'))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (bodyCaption(this.respPreview).length > 0) {
                  Text(bodyCaption(this.respPreview))
                    .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
                }
                if (this.respPreview.decoded.length > 0) {
                  Row({ space: 6 }) {
                    Text(`内嵌解码 (${this.respPreview.decoded.length})`)
                      .fontSize(NativeUiTheme.MICRO).fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.native_primary'))
                    Blank()
                    Button('复制解码').height(22).fontSize(10).borderRadius(10)
                      .backgroundColor($r('app.color.native_surface')).fontColor($r('app.color.native_text'))
                      .onClick(() => { this.copyDecodedBlocks('response'); })
                  }.width('100%').alignItems(VerticalAlign.Center)
                  ForEach(this.respPreview.decoded, (block: string, index: number) => {
                    Text(block)
                      .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_text'))
                      .fontFamily('monospace').width('100%')
                      .padding(8).borderRadius(8).backgroundColor($r('app.color.native_surface'))
                  }, (block: string, index: number) => `resp-dec-${index}-${block.length}`)
                }
              }.alignItems(HorizontalAlign.Start).width('100%').padding(10).borderRadius(10)
              .backgroundColor($r('app.color.native_background'))
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ bottom: 20 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 14 })
    .alignItems(HorizontalAlign.Start)
  }

  /** Opens or closes the wizard; opening auto-generates the CA if missing and checks the user CA store. */
  private openWizard(open: boolean): void {
    this.wizardOpen = open;
    if (open) {
      this.wizardNotice = '';
      void this.ensureAndRefreshWizard();
    }
  }

  private async ensureAndRefreshWizard(): Promise<void> {
    await this.refreshCertificateState();
    if (this.caFingerprint.length === 0) {
      await this.generateCaNow();
    }
  }

  /** Export -> trust check -> install guide -> remove guide -> reset. Wording comes from MitmCertState. */
  @Builder
  certificateWizard() {
    Column({ space: 10 }) {
        Column({ space: 6 }) {
          Text('① 证书与信任状态').fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
          if (this.caFingerprint.length === 0) {
            Text('CA 尚未生成：点击下方「生成 CA 证书」即可立即创建，无需先启动抓包代理。')
              .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          } else {
            Text(`SHA-256 ${formatFingerprint(this.caFingerprint)}`).fontSize(NativeUiTheme.MICRO)
              .fontColor($r('app.color.native_muted')).fontFamily('monospace')
          }
          if (this.trust !== null) {
            Text(trustHeadline(this.trust)).fontSize(NativeUiTheme.CAPTION)
              .fontColor(this.trust.state === 'present'
                ? $r('app.color.native_success') : $r('app.color.native_warning'))
            Text(trustDetail(this.trust)).fontSize(NativeUiTheme.MICRO)
              .fontColor($r('app.color.native_muted'))
          }
          Row({ space: 8 }) {
            if (this.caFingerprint.length === 0) {
              this.chip('生成 CA 证书', true, () => { void this.generateCaNow(); })
            }
            this.chip('导出 CA…', this.caFingerprint.length > 0, () => { void this.exportCa(); })
            this.chip('重新检查', false, () => { void this.refreshCertificateState(); })
            this.chip('重置 CA…', false, () => { this.confirmResetCa(); })
          }.width('100%')
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Column({ space: 4 }) {
          Text('② 安装到系统（需要你在系统设置中操作，应用不会静默安装）').fontSize(NativeUiTheme.CAPTION)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text')).width('100%')
          ForEach(this.installSteps, (step: string) => {
            Text(step).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
          }, (step: string, index: number) => `${index}`)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Column({ space: 4 }) {
          Text('③ 从系统移除（同样需要你在系统设置中操作）').fontSize(NativeUiTheme.CAPTION)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text')).width('100%')
          ForEach(this.removeSteps, (step: string) => {
            Text(step).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
          }, (step: string, index: number) => `${index}`)
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Text(PINNING_NOTE).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_warning')).width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  /** Declarative rewrite rules editor: reject shortcuts, header/body rewrites, URL redirects. */
  @Builder
  rewriteRulesEditor() {
    Column({ space: 10 }) {
      Column({ space: 8 }) {
        Text('新增声明式改写规则（保存后 500ms 热生效，免重启 VPN）')
          .fontSize(NativeUiTheme.CAPTION).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).width('100%')
        Row({ space: 6 }) {
          ForEach(['reject', 'header', 'body', 'redirect'], (kind: string) => {
            Button(kind === 'reject' ? '拒绝响应' : kind === 'header' ? '改 Header' : kind === 'body' ? '改 Body' : 'URL 重定向')
              .height(28).fontSize(NativeUiTheme.MICRO).borderRadius(14)
              .padding({ left: 10, right: 10 })
              .backgroundColor(this.ruleKind === kind ? this.accent : $r('app.color.native_background'))
              .fontColor(this.ruleKind === kind ? Color.White : $r('app.color.native_text'))
              .onClick(() => {
                this.ruleKind = kind as UserRewriteKind;
                if (kind === 'reject') {
                  this.ruleAction = 'reject-200';
                } else if (kind === 'header') {
                  this.ruleAction = 'set';
                } else if (kind === 'redirect') {
                  this.ruleAction = '302';
                } else {
                  this.ruleAction = 'replace';
                }
              })
          }, (kind: string) => kind)
        }.width('100%')

        TextInput({ text: this.rulePattern, placeholder: 'URL 匹配正则，如 ^https://api\\.example\\.com/v1/ads' })
          .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
          .backgroundColor($r('app.color.native_background'))
          .onChange((v: string) => { this.rulePattern = v; })

        if (this.ruleKind === 'reject') {
          Row({ space: 6 }) {
            ForEach(['reject-200', 'reject-dict', 'reject-array', 'reject-img', 'reject'], (act: string) => {
              Button(act)
                .height(26).fontSize(NativeUiTheme.MICRO).borderRadius(13)
                .padding({ left: 8, right: 8 })
                .backgroundColor(this.ruleAction === act ? this.accent : $r('app.color.native_background'))
                .fontColor(this.ruleAction === act ? Color.White : $r('app.color.native_text'))
                .onClick(() => { this.ruleAction = act; })
            }, (act: string) => act)
          }.width('100%')
        } else if (this.ruleKind === 'redirect') {
          TextInput({ text: this.ruleTarget, placeholder: '目标 URL，如 https://mock.example.com/$1' })
            .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
            .backgroundColor($r('app.color.native_background'))
            .onChange((v: string) => { this.ruleTarget = v; })
        } else if (this.ruleKind === 'header') {
          Row({ space: 6 }) {
            ForEach(['request', 'response'], (ph: string) => {
              Button(ph === 'request' ? '请求头' : '响应头')
                .height(26).fontSize(NativeUiTheme.MICRO).borderRadius(13).padding({ left: 8, right: 8 })
                .backgroundColor(this.rulePhase === ph ? this.accent : $r('app.color.native_background'))
                .fontColor(this.rulePhase === ph ? Color.White : $r('app.color.native_text'))
                .onClick(() => { this.rulePhase = ph as UserRewritePhase; })
            }, (ph: string) => ph)
            ForEach(['set', 'add', 'del'], (act: string) => {
              Button(act)
                .height(26).fontSize(NativeUiTheme.MICRO).borderRadius(13).padding({ left: 8, right: 8 })
                .backgroundColor(this.ruleAction === act ? this.accent : $r('app.color.native_background'))
                .fontColor(this.ruleAction === act ? Color.White : $r('app.color.native_text'))
                .onClick(() => { this.ruleAction = act; })
            }, (act: string) => act)
          }.width('100%')
          TextInput({ text: this.ruleTarget, placeholder: 'Header 名称，如 X-Debug-Tag' })
            .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
            .backgroundColor($r('app.color.native_background'))
            .onChange((v: string) => { this.ruleTarget = v; })
          if (this.ruleAction !== 'del') {
            TextInput({ text: this.ruleValue, placeholder: 'Header 值' })
              .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
              .backgroundColor($r('app.color.native_background'))
              .onChange((v: string) => { this.ruleValue = v; })
          }
        } else {
          Row({ space: 6 }) {
            ForEach(['request', 'response'], (ph: string) => {
              Button(ph === 'request' ? '请求体' : '响应体')
                .height(26).fontSize(NativeUiTheme.MICRO).borderRadius(13).padding({ left: 8, right: 8 })
                .backgroundColor(this.rulePhase === ph ? this.accent : $r('app.color.native_background'))
                .fontColor(this.rulePhase === ph ? Color.White : $r('app.color.native_text'))
                .onClick(() => { this.rulePhase = ph as UserRewritePhase; })
            }, (ph: string) => ph)
          }.width('100%')
          TextInput({ text: this.ruleTarget, placeholder: '匹配正则，如 "vip":false' })
            .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
            .backgroundColor($r('app.color.native_background'))
            .onChange((v: string) => { this.ruleTarget = v; })
          TextInput({ text: this.ruleValue, placeholder: '替换为，如 "vip":true' })
            .fontSize(NativeUiTheme.CAPTION).height(38).borderRadius(10)
            .backgroundColor($r('app.color.native_background'))
            .onChange((v: string) => { this.ruleValue = v; })
        }

        Row({ space: 8 }) {
          Blank()
          this.chip('添加规则', true, () => { void this.addUserRule(); })
        }.width('100%')
        if (this.ruleNotice.length > 0) {
          Text(this.ruleNotice).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })

      if (this.userRules.length === 0) {
        Text('暂无自定义改写规则。添加后会自动合并写入 manifest.json 并实时热生效。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      } else {
        Column({ space: 8 }) {
          ForEach(this.userRules, (rule: UserRewriteRule) => {
            Row({ space: 8 }) {
              Text(describeUserRewrite(rule))
                .fontSize(NativeUiTheme.MICRO)
                .fontColor(rule.enabled ? $r('app.color.native_text') : $r('app.color.native_muted'))
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
                .selectedColor(this.accent)
                .onChange((isOn: boolean) => {
                  if (isOn !== rule.enabled) {
                    void this.toggleUserRule(rule.id);
                  }
                })
              Button('删除', { type: ButtonType.Capsule })
                .height(28).fontSize(NativeUiTheme.MICRO).padding({ left: 10, right: 10 })
                .backgroundColor($r('app.color.native_background'))
                .fontColor($r('app.color.native_error'))
                .onClick(() => { void this.removeUserRule(rule.id); })
            }
            .width('100%')
            .padding(10)
            .borderRadius(12)
            .backgroundColor($r('app.color.native_surface'))
            .border({ width: 1, color: $r('app.color.native_border') })
          }, (rule: UserRewriteRule) => rule.id)
        }.width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}
