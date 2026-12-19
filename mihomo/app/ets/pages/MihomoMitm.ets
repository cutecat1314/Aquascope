/**
 * P3 MITM capture page.
 *
 * The pinned kernel has no HTTPS interception, so capture is done by a
 * standalone loopback proxy (mihomo/mitm, shipped as libmihomo_mitm.so behind
 * the libmihomo_mitm_napi.so bridge). The kernel only learns about it through
 * two injected config entries: a `type: http` proxy named MITM and one rule per
 * allow-listed host. Injection happens when the VPN ability starts the kernel;
 * saving the list on this page applies it to the running kernel and to the
 * proxy's allow-list file without a VPN restart (data/MitmAllowFile.ets).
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
  MITM_CA_SUBDIR,
  MITM_MAX_RECORDS,
  MITM_PORT,
  MitmRecord,
  allowListPath,
  bodyPreview,
  cleanBodies,
  exportFileName,
  exportRecord,
  isMitmListenerUp,
  lastProxyError,
  proxyStatus,
  recentRecords,
  startProxyWithAllowList,
  stopProxy
} from '../data/MitmApi';
import {
  DeviceAllowListIo,
  RoutesOutcome,
  describeAllowListUpdate,
  sameHosts,
  updateAllowList
} from '../data/MitmAllowFile';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import { loadHotReload } from '../config/HotReload';
import { ReloadAttempt } from '../config/ConfigReload';
import { restoreMitmRoutes } from '../data/MitmRestore';
import {
  formatHosts,
  loadMitmPrefs,
  parseHosts,
  saveMitmPrefs,
  saveUpstreamSetting,
  validateUpstreamSetting
} from '../data/MitmRoutes';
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
import { cleanBodiesOnDisk, loadRecordsFromDisk, mergeRecords } from '../data/MitmRecords';
import { SystemSharePanel, shareExportedRecordWith } from '../data/MitmShare';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import {
  buildAndWriteHookManifestAsync,
  loadEnabledModuleAdditions,
  loadScriptDeclarations,
  mergeHookDeclarations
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

const UPSTREAM_NOTE_DIRECT: string = '未配置上游：解密流量直连源站（默认）。';
const UPSTREAM_NOTE_KERNEL: string =
  '注意：上游若是本应用的内核端口，内核必须把代理自己的出站送往 MITM 规则以外的出口' +
  '（例如为它单独开一个指定代理的 listener），否则请求会在源站证书校验处失败并记为 502。';

function upstreamSavedNote(upstream: string): string {
  const base: string = `已保存，下次启动 VPN 生效：解密流量经 ${upstream} 转发；上游不可用时回 502，不会改为直连。`;
  const loopback: boolean = upstream.indexOf('127.0.0.1') >= 0 || upstream.toLowerCase().indexOf('localhost') >= 0;
  return loopback ? `${base}${UPSTREAM_NOTE_KERNEL}` : base;
}

@Entry
@Component
struct MihomoMitm {
  @State hostsText: string = '';
  @State proxyEnabled: boolean = false;
  @State running: boolean = false;
  @State statusLine: string = '未启动';
  @State caPathText: string = '';
  @State records: MitmRecord[] = [];
  @State selected: MitmRecord | null = null;
  @State reqPreview: string = '';
  @State respPreview: string = '';
  @State exportNotice: string = '';
  @State reconcileNotice: string = '';
  @State scriptsEnabled: boolean = true;
  @State wizardOpen: boolean = false;
  @State trust: MitmCaTrust | null = null;
  @State caFingerprint: string = '';
  @State wizardNotice: string = '';
  @State installSteps: string[] = installGuideSteps();
  @State removeSteps: string[] = removeGuideSteps();
  @State upstreamText: string = '';
  @State upstreamNote: string = UPSTREAM_NOTE_DIRECT;
  /** Standing notice while the VPN extension holds the listener (K22). */
  @State ownershipNote: string = '';
  /** A tunnel session owns the proxy: its CA lives in the extension process. */
  private tunnelRunning: boolean = false;
  private context: common.Context | null = null;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.statusLine = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.context = host;
    this.reload();
  }

  private async reload(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const prefs = await loadMitmPrefs(ctx);
    this.hostsText = formatHosts(prefs.hosts);
    this.proxyEnabled = prefs.enabled;
    this.scriptsEnabled = prefs.scriptsEnabled;
    this.upstreamText = prefs.upstream;
    this.upstreamNote = prefs.upstream.length > 0 ? upstreamSavedNote(prefs.upstream) : UPSTREAM_NOTE_DIRECT;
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
    this.tunnelRunning = await this.kernelReachable();
    await this.reconcile(this.tunnelRunning);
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
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const status = proxyStatus();
    const pageProxyRunning = status !== null && status.running;
    const listenerUp: boolean = this.tunnelRunning && await isMitmListenerUp(MITM_PORT);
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
      this.proxyEnabled = false;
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
    const disk: MitmRecord[] = ctx === null ? [] : loadRecordsFromDisk(ctx.filesDir, 50);
    this.records = mergeRecords(recentRecords(50), disk, 50);
    if (lastProxyError().length > 0 && !this.running) {
      this.statusLine = `代理未运行：${lastProxyError()}`;
    }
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

  /**
   * Applies `hosts` to the running kernel rules through the whole-config
   * reload (candidate first, promoted only once the kernel accepted it).
   */
  private async applyRoutesLive(ctx: common.Context, hosts: string[]): Promise<RoutesOutcome> {
    const secret = await loadControllerSecret(ctx);
    const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    const hot = await loadHotReload(ctx);
    const reload = async (candidate: string): Promise<ReloadAttempt> => {
      const reloaded = await api.reloadConfig(candidate);
      return { ok: reloaded.ok, status: reloaded.status, error: reloaded.error };
    };
    const restored = await restoreMitmRoutes(new DeviceReloadIo(), kernelHomeDir(ctx.filesDir),
      MAIN_CONFIG_FILE, hosts, MITM_PORT, reload, hot.ok ? hot.options : undefined);
    const applied: RoutesOutcome = { ok: restored.ok, error: restored.error };
    return applied;
  }

  /**
   * Saves the host list on screen. While a tunnel runs with capture on it takes
   * effect at once (the proxy follows the allow-list file, the kernel rules are
   * reloaded); otherwise it is stored for the next start. A failure puts the
   * previous list back and says so.
   */
  private async saveHosts(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      this.statusLine = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const hosts = parseHosts(this.hostsText);
    if (hosts.length === 0) {
      this.statusLine = '名单为空：请至少填写一个要解密的域名，或关闭抓包';
      return;
    }
    const prefs = await loadMitmPrefs(ctx);
    if (sameHosts(prefs.hosts, hosts)) {
      this.statusLine = '名单未变化';
      return;
    }
    // The list the proxy and the kernel share: the saved hosts plus the hosts
    // the enabled modules contribute (the union the VPN start injects too).
    const additions = loadEnabledModuleAdditions(ctx);
    const withModules = (base: string[]): string[] => {
      const union: string[] = base.slice();
      for (const host of additions.hosts) {
        if (union.indexOf(host) < 0) { union.push(host); }
      }
      return union;
    };
    const tunnelRunning = prefs.enabled && await this.kernelReachable();
    this.tunnelRunning = tunnelRunning;
    const update = await updateAllowList({
      io: new DeviceAllowListIo(),
      path: allowListPath(ctx.filesDir),
      tunnelRunning: tunnelRunning,
      applyRoutes: (list: string[]): Promise<RoutesOutcome> => this.applyRoutesLive(ctx, list),
      persist: (list: string[]): Promise<void> => saveMitmPrefs(ctx, prefs.enabled, list)
    }, withModules(prefs.hosts), withModules(hosts));
    this.statusLine = describeAllowListUpdate(update, hosts);
    if (update.ok) {
      this.hostsText = formatHosts(hosts);
    }
    this.refresh();
    await this.refreshOwnership();
  }

  private async toggle(on: boolean): Promise<void> {
    this.reconcileNotice = '';
    const ctx = this.context;
    if (ctx === null) {
      this.statusLine = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    // The upstream on screen travels with a capture start; an unacceptable
    // one is reported instead of silently kept as it was.
    const upstreamSaved: boolean = await this.saveUpstream();
    if (on && !upstreamSaved) {
      this.proxyEnabled = false;
      this.statusLine = '上游设置无效，请先改正或清空';
      return;
    }
    const hosts = parseHosts(this.hostsText);
    if (on && hosts.length === 0) {
      this.proxyEnabled = false;
      this.statusLine = '请先填写要解密的域名（每行或逗号分隔）';
      return;
    }
    await saveMitmPrefs(ctx, on, hosts);
    this.hostsText = formatHosts(hosts);
    const prefs = await loadMitmPrefs(ctx);
    this.scriptsEnabled = prefs.scriptsEnabled;
    const kernelRunning = await this.kernelReachable();
    this.tunnelRunning = kernelRunning;
    const action = pageToggleAction(on, kernelRunning);
    if (action === MITM_ACTION_START) {
      const additions = loadEnabledModuleAdditions(ctx);
      const merged = hosts.slice();
      for (const host of additions.hosts) {
        if (merged.indexOf(host) < 0) { merged.push(host); }
      }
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
          this.statusLine = `脚本快照跳过：${snapshot.error}`;
        }
        hooksEnabled = snapshot.ok && (snapshot.scripts > 0 || rewrites.length > 0 || legacyActive);
      }
      const prefsNow = await loadMitmPrefs(ctx);
      const result = startProxyWithAllowList(ctx.filesDir, merged, hooksEnabled, prefsNow.upstream);
      if (!result.ok) {
        this.proxyEnabled = false;
        this.statusLine = `启动失败：${result.error}`;
        return;
      }
    } else if (action === MITM_ACTION_STOP) {
      const result = stopProxy();
      if (!result.ok) {
        this.statusLine = `停止失败：${result.error}`;
        this.refresh();
        return;
      }
    }
    // A deferred toggle persists the preference only: starting a listener here would
    // hold the port the extension needs and no rule would ever be injected.
    this.proxyEnabled = on;
    const own = proxyStatus();
    const pageProxyRunning = own !== null && own.running;
    this.statusLine = toggleActionMessage(action, kernelRunning) +
      (action === MITM_ACTION_DEFER ? deferHint(pageProxyRunning) : '');
    this.refresh();
    await this.refreshOwnership();
  }

  private select(record: MitmRecord): void {
    this.selected = record;
    this.reqPreview = bodyPreview(record.reqBodyFile === undefined ? '' : record.reqBodyFile, 4096);
    this.respPreview = bodyPreview(record.respBodyFile === undefined ? '' : record.respBodyFile, 4096);
  }

  private async exportCa(): Promise<void> {
    const ctx = this.context;
    const status = proxyStatus();
    // The extension's proxy is invisible here (separate library instances), so
    // the path falls back to the sandbox file that proxy writes.
    const path: string = caPathFor(ctx === null ? '' : ctx.filesDir, MITM_CA_SUBDIR, status === null ? '' : status.caPath);
    if (ctx === null || readCaPem(path).length === 0) {
      this.exportNotice = 'CA 尚未生成（先启动一次抓包代理）';
      return;
    }
    const result = await exportCaToPicker(path, CA_EXPORT_FILE_NAME);
    this.exportNotice = result.ok ? `CA 已导出到 ${result.uri}` : result.error;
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

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('MITM 抓包（L3）').fontSize(18).fontWeight(FontWeight.Bold)
        Button('返回').fontSize(11).height(28).onClick(() => {
          this.getUIContext().getRouter().back();
        })
      }
      .width('100%')

      Text(this.statusLine).fontSize(12).fontColor(this.running ? '#15803D' : '#B45309')
      if (this.reconcileNotice.length > 0) {
        Text(this.reconcileNotice).fontSize(11).fontColor('#B45309')
      }
      if (this.ownershipNote.length > 0) {
        Text(this.ownershipNote).fontSize(11).fontColor('#B45309')
      }
      if (this.caPathText.length > 0) {
        Text(`CA 证书：${this.caPathText}`).fontSize(10).fontColor(Color.Gray)
      }
      if (!this.scriptsEnabled) {
        Text('脚本总开关已关闭：代理不加载脚本与模块重写（仍只解密列表内域名）。在「脚本」页可重新打开。')
          .fontSize(10).fontColor('#B45309')
      }
      Text('把 CA 导入系统或用户证书库后，浏览器/应用才会信任解密连接（导出、检查、安装与移除见「证书向导」）；代理只监听 127.0.0.1，不对外网开放。')
        .fontSize(10).fontColor(Color.Gray)

      Row({ space: 8 }) {
        Text('启用抓包代理').fontSize(14)
        Toggle({ type: ToggleType.Switch, isOn: this.proxyEnabled })
          .onChange((on: boolean) => {
            this.proxyEnabled = on;
            this.toggle(on);
          })
        Blank()
        Button('刷新').fontSize(11).height(28).onClick(() => {
          this.reconcileAndRefresh();
        })
        Button('清空 body').fontSize(11).height(28).onClick(() => {
          // The proxy's own cleanup only reaches a listener in this process;
          // with the tunnel up the files were written by the extension's proxy.
          cleanBodies(20);
          const ctx = this.context;
          if (ctx !== null) {
            cleanBodiesOnDisk(ctx.filesDir, 20);
          }
          this.refresh();
        })
        Button('导出选中').fontSize(11).height(28).onClick(() => {
          this.exportSelected();
        })
        Button(this.wizardOpen ? '返回抓包' : '证书向导').fontSize(11).height(28).onClick(() => {
          this.openWizard(!this.wizardOpen);
        })
      }
      .width('100%')

      if (this.exportNotice.length > 0) {
        Text(this.exportNotice).fontSize(10).fontColor(Color.Gray)
      }
      if (this.wizardNotice.length > 0) {
        Text(this.wizardNotice).fontSize(10).fontColor(Color.Gray)
      }

      if (this.wizardOpen) {
        this.certificateWizard()
      } else {
        TextArea({ text: this.hostsText, placeholder: '要解密的域名，逗号或换行分隔，如 api.example.com, *.example.org' })
          .fontSize(12)
          .height(64)
          .onChange((value: string) => {
            this.hostsText = value;
          })
        Row({ space: 6 }) {
          Text('VPN 运行中保存名单即时生效（代理名单与内核路由），失败时恢复原名单；其余流量走原规则。')
            .fontSize(10).fontColor(Color.Gray)
            .layoutWeight(1)
          Button('保存名单').fontSize(11)
            .onClick(() => {
              this.saveHosts();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          TextInput({
            text: this.upstreamText,
            placeholder: '可选上游：解密流量经此转发，如 http://127.0.0.1:7890 或 socks5://127.0.0.1:1080'
          })
            .fontSize(11)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.upstreamText = value;
            })
          Button('保存上游').fontSize(11)
            .onClick(() => {
              this.saveUpstream();
            })
        }
        .width('100%')
        Text(this.upstreamNote).fontSize(10).fontColor(Color.Gray)

        Text(`已捕获 ${this.records.length} 条（上限 ${MITM_MAX_RECORDS}，仅保留最近 50 条展示）`)
          .fontSize(12).fontWeight(FontWeight.Medium)

        List({ space: 6 }) {
          ForEach(this.records, (record: MitmRecord) => {
            ListItem() {
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(`${record.method} ${record.host}`).fontSize(12).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                  Text(record.tunneled ? '隧道' : '解密').fontSize(10)
                    .fontColor(record.tunneled ? Color.Gray : '#15803D')
                  Text(`${record.status}`).fontSize(11).fontColor(record.status >= 400 ? '#B91C1C' : '#15803D')
                }
                .width('100%')
                Text(`${record.path} · ${record.durationMs}ms · ${this.bodyHint(record)}`).fontSize(10).fontColor(Color.Gray)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .padding(8)
              .width('100%')
              .backgroundColor('#F5F5F5')
              .borderRadius(8)
              .onClick(() => {
                this.select(record);
              })
            }
          }, (record: MitmRecord) => record.id)
        }
        .layoutWeight(1)
        .width('100%')

        if (this.selected !== null) {
          Text(`详情 ${this.selected.method} ${this.selected.host}${this.selected.path}`).fontSize(12).fontWeight(FontWeight.Medium)
          Scroll() {
            Column({ space: 6 }) {
              Text('请求 body').fontSize(11).fontColor(Color.Gray)
              Text(this.reqPreview.length === 0 ? '（空）' : this.reqPreview).fontSize(10).fontFamily('monospace')
              Text('响应 body').fontSize(11).fontColor(Color.Gray)
              Text(this.respPreview.length === 0 ? '（空）' : this.respPreview).fontSize(10).fontFamily('monospace')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
          }
          .height(140)
          .width('100%')
        }
      }
    }
    .padding(12)
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Opens or closes the wizard; opening re-reads the certificate and the user CA store. */
  private openWizard(open: boolean): void {
    this.wizardOpen = open;
    if (open) {
      this.wizardNotice = '';
      this.refreshCertificateState();
    }
  }

  /** Export -> trust check -> install guide -> remove guide -> reset. Wording comes from MitmCertState. */
  @Builder
  certificateWizard() {
    Scroll() {
      Column({ space: 8 }) {
        Text('① 证书与信任状态').fontSize(12).fontWeight(FontWeight.Medium)
        if (this.caFingerprint.length === 0) {
          Text('CA 尚未生成：打开一次「启用抓包代理」后，这里会显示证书指纹。').fontSize(11).fontColor(Color.Gray)
        } else {
          Text(`SHA-256 ${formatFingerprint(this.caFingerprint)}`).fontSize(10).fontFamily('monospace')
        }
        if (this.trust !== null) {
          Text(trustHeadline(this.trust)).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor(this.trust.state === 'present' ? '#15803D' : '#B45309')
          Text(trustDetail(this.trust)).fontSize(10).fontColor(Color.Gray)
        }
        Row({ space: 8 }) {
          Button('导出 CA…').fontSize(11).height(28).onClick(() => {
            this.exportCa();
          })
          Button('重新检查').fontSize(11).height(28).onClick(() => {
            this.refreshCertificateState();
          })
          Button('重置 CA…').fontSize(11).height(28).fontColor(Color.Red).onClick(() => {
            this.confirmResetCa();
          })
        }
        .width('100%')

        Text('② 安装到系统（需要你在系统设置中操作，应用不会静默安装）').fontSize(12).fontWeight(FontWeight.Medium)
        ForEach(this.installSteps, (step: string) => {
          Text(step).fontSize(10).fontColor(Color.Gray)
        }, (step: string, index: number) => `${index}`)

        Text('③ 从系统移除（同样需要你在系统设置中操作）').fontSize(12).fontWeight(FontWeight.Medium)
        ForEach(this.removeSteps, (step: string) => {
          Text(step).fontSize(10).fontColor(Color.Gray)
        }, (step: string, index: number) => `${index}`)

        Text(PINNING_NOTE).fontSize(10).fontColor('#B45309')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
    .layoutWeight(1)
    .width('100%')
  }
}
