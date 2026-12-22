/**
 * VpnExtensionAbility: owns the virtual NIC and hands its fd to the kernel.
 *
 * API contract (checked against the installed SDK, @ohos.net.vpnExtension.d.ts):
 *   vpnExtension.createVpnConnection(context).create(config) -> Promise<number>
 * and the resolved number *is* the tun file descriptor the kernel expects in
 * `tun.file-descriptor`. The ability must also install the routes and DNS, because
 * the kernel runs with auto-route/auto-detect-interface disabled.
 *
 * MTU is capped at 1500 by the platform ([576,1500]), so the kernel's
 * tun.mtu must not exceed it.
 */
import { vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { common, Want } from '@kit.AbilityKit';
import fs from '@ohos.file.fs';
import { loadControllerSecret, MihomoController } from '../core/MihomoController';
import * as core from '../core/MihomoBridge';
import { loadKernelConfig } from '../core/RawConfig';
import { recordStartup } from '../core/StartupMetrics';
import { KernelRecovery, RecoveryPorts } from '../core/KernelRecovery';
import { allowListPath, MITM_PORT, proxyStatus, startProxyWithAllowList } from '../data/MitmApi';
import { DeviceAllowListIo, writeAllowList } from '../data/MitmAllowFile';
import {
  applyMitmRoutes,
  loadMitmPrefs,
  MITM_BYPASS_UPSTREAM,
  MitmInjection
} from '../data/MitmRoutes';
import {
  CompiledUserRewrites,
  compileUserRewrites,
  loadUserRewrites
} from '../data/MitmRewriteStore';
import { clearRuntimeRecord, writeRuntimeRecord } from '../data/RuntimeRecord';
import { DeviceReloadIo, kernelHomeDir } from '../data/ConfigFiles';
import { DeviceModuleIo } from '../data/ModuleFiles';
import { loadModules, moduleDir } from '../data/ModuleStore';
import { buildVpnAppSelection, VpnAppSelection } from '../data/VpnAppFilter';
import { loadVpnAppFilter } from '../data/VpnAppFilterStore';
import {
  appendLegacySources,
  moduleDnsSources,
  moduleHostsSources,
  moduleRuleSources
} from '../data/ModuleRuleApply';
import { ModuleRuleSource, ModuleRuleSync, syncModuleRules } from '../data/ModuleRuleSync';
import { ModuleDnsSource, ModuleDnsSync, syncModuleDns } from '../data/ModuleDns';
import { ModuleHostsSource, ModuleHostsSync, syncModuleHosts } from '../data/ModuleHosts';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyMitmAdditions, LegacyReport } from '../data/LegacyRules';
import {
  buildAndWriteHookManifestAsync,
  loadEnabledModuleAdditions,
  loadScriptDeclarations,
  mergeHookDeclarations,
  MitmDeclarativeAdditions
} from '../data/MitmHooks';
import { ScriptTaskHost, deviceTaskHostPort } from '../script/ScriptTaskHost';
import { DeviceBundledEngineIo, installBundledEngine, loadPackagedEngine } from '../script/ScriptEngine';
import { buildConnectionRows, ConnectionRow } from '../data/ConnectionsModel';
import {
  CONNECTION_HISTORY_LIMIT,
  CONNECTION_SNAPSHOT_INTERVAL_MS,
  recordHistorySnapshot
} from '../data/ConnectionLibrary';

const TUN_ADDRESS = '172.19.0.1';
const TUN_PREFIX = 24;
const TUN_MTU = 1400;
const DNS_SERVER = '223.5.5.5';
// Debug fault injection. The P1 device script (tools/device/80-auto-recovery.ps1)
// runs in the UI process, and a kernelStop() there cannot stop the kernel owned by
// this extension process, so the script's debug entry arms this flag file instead
// and the supervisor consumes it on its next poll. A release package contains no
// writer for the file, so the hook stays inert: it costs one accessSync per poll.
const DEBUG_FAULT_FILE = 'mihomo/dev-kernel-fault';

/** Hosts and port the kernel configuration must route at the loopback proxy. */
interface MitmTargets {
  hosts: string[];
  port: number;
  rejectQuic: boolean;
  chainKernel: boolean;
}

export default class MihomoVpnAbility extends VpnExtensionAbility {
  private connection: vpnExtension.VpnConnection | null = null;
  private controller: MihomoController | null = null;
  private destroyed: boolean = false;
  private recovery: KernelRecovery | null = null;
  private recoveryTimer: number = -1;
  private recoveryCount: number = 0;
  private debugFaultPath: string = '';
  private taskHost: ScriptTaskHost | null = null;
  private historyTimer: number = -1;
  private historyBusy: boolean = false;

  async onCreate(want: Want): Promise<void> {
    if (!await this.startSession(want) || this.destroyed) { return; }
    this.debugFaultPath = `${this.context.filesDir}/${DEBUG_FAULT_FILE}`;
    this.startHistoryRecorder();
    const ports: RecoveryPorts = {
      healthy: (): Promise<boolean> => this.healthy(),
      recover: (): Promise<boolean> => this.recoverSession(want),
      exhausted: (): void => { this.failAndQuit('recovery attempts exhausted'); }
    };
    this.recovery = new KernelRecovery(ports);
    const recovery = this.recovery;
    this.recoveryTimer = setInterval((): void => {
      this.consumeDebugFault();
      void recovery.poll();
    }, 5000);
    void this.startTaskHost();
  }

  /**
   * Samples `/connections` while the tunnel runs and appends the rows to the
   * history document (A2: history/favorites are mihomo snapshots, not the old
   * capture archive). The extension owns the sampler so the list keeps filling
   * while the UI is backgrounded; a sampling failure only logs.
   */
  private startHistoryRecorder(): void {
    if (this.historyTimer >= 0) { return; }
    this.historyTimer = setInterval((): void => {
      void this.recordHistory();
    }, CONNECTION_SNAPSHOT_INTERVAL_MS);
    void this.recordHistory();
  }

  private async recordHistory(): Promise<void> {
    if (this.destroyed || this.historyTimer < 0 || this.historyBusy) { return; }
    const controller: MihomoController | null = this.controller;
    if (controller === null) { return; }
    const api = controller.apiClient();
    if (api === null) { return; }
    this.historyBusy = true;
    try {
      const response = await api.getConnections();
      if (!response.ok || response.data === undefined) { return; }
      const wire = response.data.connections;
      const list = wire === null ? [] : wire;
      const rows: ConnectionRow[] = buildConnectionRows(list, Date.now(), CONNECTION_HISTORY_LIMIT);
      const written = recordHistorySnapshot(this.context.filesDir, rows, Date.now());
      if (!written.ok) {
        console.warn(`mihomo-history write failed: ${written.error}`);
      }
    } catch (err) {
      console.warn(`mihomo-history sample failed: ${describe(err as Object)}`);
    } finally {
      this.historyBusy = false;
    }
  }

  /**
   * Starts the cron/event script host in this (VPN extension) process. The
   * scheduler lives here so it keeps running while the UI page is not mounted;
   * the UI page no longer starts its own scheduler or watches tunnel/network
   * events. Failures only log: a script problem must not block the tunnel.
   */
  private async startTaskHost(): Promise<void> {
    if (this.destroyed || this.taskHost !== null) { return; }
    try {
      const prefs = await loadMitmPrefs(this.context);
      if (!prefs.scriptsEnabled) {
        console.info('mihomo-script host skipped: script switch off');
        return;
      }
      await this.ensureBundledEngine();
      const host = new ScriptTaskHost(deviceTaskHostPort(this.context));
      this.taskHost = host;
      await host.start();
      if (this.destroyed) { host.stop(); }
    } catch (err) {
      const stack = err instanceof Error && err.stack !== undefined ? err.stack : '';
      console.warn(`mihomo-script host start failed: ${describe(err as Object)} ${stack}`);
    }
  }

  /**
   * Installs the engine shipped in the HAP's rawfile into the private directory.
   * Runs in this (VPN extension) process so the dlopen happens where scripts
   * execute; a missing or unreadable engine only logs and leaves tasks reporting
   * "engine not installed" instead of failing the tunnel.
   */
  private async ensureBundledEngine(): Promise<void> {
    const packaged = loadPackagedEngine();
    console.info(`mihomo-script packaged engine ok=${packaged.ok} error=${packaged.error}`);
    if (packaged.ok) {
      return;
    }
    try {
      const result = await installBundledEngine(new DeviceBundledEngineIo(this.context), this.context.filesDir);
      console.info(`mihomo-script bundled engine ok=${result.ok} path=${result.path} error=${result.error}`);
    } catch (err) {
      console.warn(`mihomo-script bundled engine install failed: ${describe(err as Object)}`);
    }
  }

  /**
   * Stops this process' kernel when the debug entry left its flag file behind.
   * Only the supervisor can stop the kernel it watches; see DEBUG_FAULT_FILE.
   */
  private consumeDebugFault(): void {
    if (this.debugFaultPath.length === 0) { return; }
    try {
      if (!fs.accessSync(this.debugFaultPath)) { return; }
      fs.unlinkSync(this.debugFaultPath);
    } catch (_) {
      return;
    }
    const stopped = core.kernelStop();
    // The fd in the record belongs to the kernel that just died; a UI reload must
    // not render it into a candidate for the next session.
    clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.context.filesDir));
    console.info(`mihomo-p1 fault injected kernel-stop ok=${stopped.ok}`);
  }

  private async startSession(want: Want): Promise<boolean> {
    const startedAt: number = Date.now();
    const context = this.context;
    const mitm: MitmTargets = await this.ensureMitmProxy(context);
    this.controller = new MihomoController(context);
    core.kernelSetLogLevel(1);
    const bridgeMs: number = Date.now() - startedAt;

    let template: string;
    let configSource: string;
    const configAt: number = Date.now();
    try {
      const config = await loadKernelConfig(context);
      template = config.text;
      configSource = config.source;
    } catch (err) {
      this.failAndQuit(`config template unavailable: ${describe(err as Object)}`);
      return false;
    }
    const configMs: number = Date.now() - configAt;
    if (this.destroyed) { return false; }

    // The kernel has no MITM of its own: the template the kernel starts with has
    // to carry the loopback proxy and one rule per allow-listed host. Previously
    // injected lines are stripped first, so a host, port or enable change takes
    // effect on this start instead of accumulating rules.
    const injection: MitmInjection = applyMitmRoutes(template, mitm.hosts.length > 0, mitm.hosts,
      mitm.port, mitm.rejectQuic, mitm.chainKernel);
    if (injection.text !== template) {
      console.info(`mihomo-mitm routes applied=${injection.applied} reason=${injection.reason}`);
    }
    template = injection.text;
    template = this.syncModuleRulesAtStart(context, template);

    // Split tunnelling is a property of the TUN, not of the kernel template, so
    // it is read from preferences on every start. The UI saves without
    // restarting; the new selection applies to the next tunnel.
    const appSelection: VpnAppSelection = buildVpnAppSelection(
      await loadVpnAppFilter(context),
      want.bundleName ?? this.context.applicationInfo.name);

    let tunFd = -1;
    const tunAt: number = Date.now();
    try {
      this.connection = vpnExtension.createVpnConnection(this.context as vpnExtension.VpnExtensionContext);
      const tunConfig: vpnExtension.VpnConfig = {
        addresses: [{
          address: { address: TUN_ADDRESS, family: 1 },
          prefixLength: TUN_PREFIX
        }],
        routes: [{
          interface: 'mihomo-tun',
          destination: { address: { address: '0.0.0.0', family: 1 }, prefixLength: 0 },
          gateway: { address: TUN_ADDRESS, family: 1 },
          hasGateway: false,
          isDefaultRoute: true
        }],
        dnsAddresses: [DNS_SERVER],
        mtu: TUN_MTU,
        isIPv4Accepted: true,
        isIPv6Accepted: false
      };
      // The two lists are mutually exclusive. The selection already contains the
      // self exclusion for "off"/"block" and omits Aquascope for "allow", which
      // keeps the kernel's own outbound sockets out of the TUN it services.
      if (appSelection.trustedApplications.length > 0) {
        tunConfig.trustedApplications = appSelection.trustedApplications;
      } else {
        tunConfig.blockedApplications = appSelection.blockedApplications;
      }
      tunFd = await this.connection.create(tunConfig);
    } catch (err) {
      this.failAndQuit(`tun creation failed: ${describe(err as Object)}`);
      return false;
    }
    if (this.destroyed) { this.releaseTunnel(); return false; }
    if (tunFd < 0) {
      this.failAndQuit(`tun creation returned fd=${tunFd}`);
      return false;
    }
    const tunMs: number = Date.now() - tunAt;

    const controllerAt: number = Date.now();
    const outcome = await this.controller.start(template, tunFd);
    if (this.destroyed) { core.kernelStop(); this.releaseTunnel(); return false; }
    if (!outcome.ok) {
      this.failAndQuit(`kernel start failed at ${outcome.stage}: ${outcome.error}`);
      return false;
    }
    // Hot reloads in the UI process render __TUN_FD__ from this record; without it
    // they are refused instead of handing the kernel a candidate that would close
    // the running TUN.
    if (!writeRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.context.filesDir),
      { tunFd: tunFd, writtenAt: Date.now() })) {
      console.warn('mihomo-p1 runtime record not written; hot reload will be refused');
    }
    try {
      recordStartup(context, {
        configSource: configSource, bridgeMs: bridgeMs, configMs: configMs, tunMs: tunMs,
        controllerMs: Date.now() - controllerAt, totalMs: Date.now() - startedAt
      });
    } catch (err) {
      console.warn(`mihomo-p1 startup record failed: ${describe(err as Object)}`);
    }
    // The `mihomo-p0` prefix is the contract the device acceptance scripts grep in
    // hilog; keep it stable (see docs/P0-DEVICE-RUNBOOK.md).
    console.info(`mihomo-p0 kernel ready in ${outcome.elapsedMs} ms (tun fd=${tunFd} record=${outcome.recordPath})`);
    return true;
  }

  /**
   * Merges the `[Rule]` lines and the `[DNS]` settings of every enabled module into
   * the text the kernel starts with, so module contributions do not depend on a
   * later hot reload: the runtime record a hot reload needs only exists while the
   * kernel runs, and the first start has no persisted configuration to reload.
   * Both sync functions strip the lines their own marker owns before merging, so
   * this is idempotent.
   */
  private syncModuleRulesAtStart(context: common.Context, text: string): string {
    try {
      const modules = loadModules(new DeviceModuleIo(), moduleDir(context.filesDir));
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), context.filesDir);
      if (!legacy.ok) {
        console.warn(`mihomo-legacy migration skipped: ${legacy.error}`);
      } else if (legacy.rules > 0 || legacy.hosts > 0 || legacy.unsupported.length > 0) {
        console.info(`mihomo-legacy rules=${legacy.rules} hosts=${legacy.hosts} ` +
          `skipped=${legacy.skipped.length} unsupported=${legacy.unsupported.length}`);
      }
      const ruleSources: ModuleRuleSource[] = moduleRuleSources(modules);
      const dnsSources: ModuleDnsSource[] = moduleDnsSources(modules);
      const hostSources: ModuleHostsSource[] = moduleHostsSources(modules);
      appendLegacySources(ruleSources, dnsSources, hostSources, legacy.ok ? legacy.sources : null);
      const sync: ModuleRuleSync = syncModuleRules(text, ruleSources);
      if (!sync.ok) {
        console.warn(`mihomo-module rule sync skipped: ${sync.error}`);
        return text;
      }
      const dns: ModuleDnsSync = syncModuleDns(sync.text, dnsSources);
      if (!dns.ok) {
        // Rules already merged are still valid; a DNS merge that cannot be done
        // safely leaves the rules and the original dns mapping in place.
        console.warn(`mihomo-module dns sync skipped: ${dns.error}`);
        return sync.text;
      }
      const hosts: ModuleHostsSync = syncModuleHosts(dns.text, hostSources);
      if (!hosts.ok) {
        console.warn(`mihomo-module hosts sync skipped: ${hosts.error}`);
        return dns.text;
      }
      if (sync.changed || dns.changed || hosts.changed) {
        console.info(`mihomo-module rules added=${sync.added.length} removed=${sync.removed.length} ` +
          `skipped=${sync.skipped.length} dnsAdded=${dns.added.length} dnsRemoved=${dns.removed.length} ` +
          `dnsSkipped=${dns.skipped.length} hostsAdded=${hosts.added.length} ` +
          `hostsRemoved=${hosts.removed.length} hostsSkipped=${hosts.skipped.length}`);
      }
      return hosts.text;
    } catch (err) {
      console.warn(`mihomo-module rule sync failed: ${describe(err as Object)}`);
      return text;
    }
  }

  /**
   * P3 MITM: the kernel's injected rules point at the loopback proxy, so the proxy
   * must already be listening before the kernel starts. Returns the hosts the
   * configuration may route at it; a proxy that could not be started returns no
   * hosts, so no rule is injected for a listener that does not exist.
   */
  private async ensureMitmProxy(context: common.Context): Promise<MitmTargets> {
    // The listener port is buildConfig's MITM_PORT, not the stored preference: a
    // rule that points anywhere else would route allow-listed hosts at nothing.
    const none: MitmTargets = { hosts: [], port: MITM_PORT, rejectQuic: false, chainKernel: false };
    try {
      const prefs = await loadMitmPrefs(context);
      if (!prefs.enabled || prefs.hosts.length === 0) { return none; }
      const status = proxyStatus();
      const additions = loadEnabledModuleAdditions(context);
      const hosts: string[] = prefs.hosts.slice();
      for (const host of additions.hosts) {
        if (hosts.indexOf(host) < 0) { hosts.push(host); }
      }
      if (status !== null && status.running) {
        console.info(`mihomo-mitm proxy already running addr=${status.addr}`);
        // The listener is up; make sure the list it follows is the current one.
        try {
          writeAllowList(new DeviceAllowListIo(), allowListPath(context.filesDir), hosts);
        } catch (err) {
          console.warn(`mihomo-mitm allow-list file not refreshed: ${err instanceof Error ? err.message : String(err)}`);
        }
        const running: MitmTargets = {
          hosts: hosts,
          port: MITM_PORT,
          rejectQuic: prefs.rejectQuic,
          chainKernel: prefs.chainKernel
        };
        return running;
      }
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), context.filesDir);
      // LegacyMitmAdditions, not the narrower MitmRuleAdditions: the legacy
      // rewrites are merged below, and only the wide type carries them.
      const legacyRules: LegacyMitmAdditions | null = legacy.ok ? legacy.mitm : null;
      const userCompiled: CompiledUserRewrites = compileUserRewrites(loadUserRewrites(context.filesDir));
      const userActive: boolean = userCompiled.rewrites.length > 0 ||
        userCompiled.headerRewrites.length > 0 || userCompiled.bodyRewrites.length > 0;
      const legacyActive: boolean = legacyRules !== null &&
        (legacyRules.blocks.length > 0 || legacyRules.maps.length > 0 || legacyRules.rewrites.length > 0);
      const rewrites: string[] = additions.rewrites.slice();
      if (legacyRules !== null) {
        for (let i = 0; i < legacyRules.rewrites.length; i++) {
          rewrites.push(legacyRules.rewrites[i]);
        }
      }
      for (let i = 0; i < userCompiled.rewrites.length; i++) {
        rewrites.push(userCompiled.rewrites[i]);
      }
      const declarativeRules: MitmDeclarativeAdditions = {
        headerRewrites: userCompiled.headerRewrites,
        bodyRewrites: userCompiled.bodyRewrites
      };
      // Master switch off: no snapshot is written and the proxy gets no scripts
      // directory, so neither hooks nor module rewrites can run.
      let hooksEnabled = false;
      let scriptCount = 0;
      if (prefs.scriptsEnabled || legacyActive || userActive) {
        const declarations = await loadScriptDeclarations(context);
        const combined = mergeHookDeclarations(declarations, additions.declarations);
        const snapshot = await buildAndWriteHookManifestAsync(
          context, combined, rewrites, additions.scriptArguments, legacyRules, declarativeRules);
        if (!snapshot.ok) {
          console.warn(`mihomo-mitm hook snapshot skipped: ${snapshot.error}`);
        }
        scriptCount = snapshot.scripts;
        hooksEnabled = snapshot.ok && (snapshot.scripts > 0 || rewrites.length > 0 || legacyActive || userActive);
      } else {
        console.info('mihomo-mitm hooks skipped: script switch off');
      }
      let adminSecret: string = '';
      try {
        adminSecret = await loadControllerSecret(this.context);
      } catch (_) {
        adminSecret = '';
      }
      const effectiveUpstream: string = prefs.upstream.length > 0
        ? prefs.upstream
        : (prefs.chainKernel ? MITM_BYPASS_UPSTREAM : '');
      const result = startProxyWithAllowList(
        this.context.filesDir, hosts, hooksEnabled, effectiveUpstream, adminSecret);
      console.info(`mihomo-mitm hooks scripts=${scriptCount} rewrites=${rewrites.length} ` +
        `headers=${userCompiled.headerRewrites.length} bodies=${userCompiled.bodyRewrites.length} ` +
        `blocks=${legacyRules === null ? 0 : legacyRules.blocks.length} ` +
        `maps=${legacyRules === null ? 0 : legacyRules.maps.length} enabled=${hooksEnabled}`);
      console.info(`mihomo-mitm proxy start ok=${result.ok} error=${result.error}`);
      if (!result.ok) { return none; }
      const started: MitmTargets = {
        hosts: hosts,
        port: MITM_PORT,
        rejectQuic: prefs.rejectQuic,
        chainKernel: prefs.chainKernel
      };
      return started;
    } catch (err) {
      console.warn(`mihomo-mitm proxy start failed: ${describe(err as Object)}`);
      return none;
    }
  }

  private async healthy(): Promise<boolean> {
    if (!core.kernelIsRunning()) { return false; }
    const api = this.controller?.apiClient();
    if (api === null || api === undefined) { return false; }
    const config = await api.getConfigs();
    return config.ok && config.data?.tun?.enable === true;
  }

  private async recoverSession(want: Want): Promise<boolean> {
    if (this.destroyed) { return false; }
    this.recoveryCount++;
    core.kernelStop();
    clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.context.filesDir));
    this.controller = null;
    const connection = this.connection;
    this.connection = null;
    if (connection !== null) {
      try { await connection.destroy(); } catch (_) { return false; }
    }
    if (this.destroyed) { return false; }
    const recovered: boolean = await this.startSession(want);
    // Fixed fields only: never log errors/configs containing credentials.
    console.info(`mihomo-p1 recovery attempt=${this.recoveryCount} ok=${recovered}`);
    return recovered;
  }

  onDestroy(): void {
    this.destroyed = true;
    this.recovery?.cancel();
    if (this.historyTimer >= 0) { clearInterval(this.historyTimer); this.historyTimer = -1; }
    if (this.recoveryTimer >= 0) { clearInterval(this.recoveryTimer); this.recoveryTimer = -1; }
    const host = this.taskHost;
    this.taskHost = null;
    if (host !== null) { host.stop(); }
    clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.context.filesDir));
    // Ability destruction does not await JS promises. Stop Go synchronously
    // and submit the destroy IPC before returning to the system.
    const stopped = core.kernelStop();
    this.controller = null;
    this.releaseTunnel();
    if (stopped.ok) {
      console.info('mihomo-p0 vpn ability destroyed, kernel stopped');
    } else {
      console.error(`mihomo-p0 kernel stop failed: ${stopped.error}`);
    }
  }

  private failAndQuit(reason: string): void {
    console.error(`mihomo-p0 ${reason}`);
    clearRuntimeRecord(new DeviceReloadIo(), kernelHomeDir(this.context.filesDir));
    // VpnExtensionContext exposes no terminateSelf: stop the kernel, keep the
    // extension alive, and let the operator or the next start clean it up.
    core.kernelStop();
    this.releaseTunnel();
  }

  private releaseTunnel(): void {
    const connection = this.connection;
    this.connection = null;
    if (connection !== null) {
      connection.destroy().catch(() => { console.error('mihomo-p1 tunnel cleanup failed'); });
    }
  }
}

function describe(err: Object): string {
  return err instanceof Error ? err.message : JSON.stringify(err);
}
