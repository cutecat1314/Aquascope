/**
 * Applies module rules to the kernel configuration on the device.
 *
 * The order is the one ConfigReload.ets guarantees for every whole-configuration
 * change: read the main config, compute the text, write a candidate, ask the kernel
 * to reload it (`PUT /configs {path}`), and only promote the candidate over
 * `config.min.yaml` when the kernel accepted it. A module whose rules the kernel
 * rejects (an unknown policy name, for instance) therefore never reaches the file a
 * restart loads, and the running configuration keeps its old rules.
 *
 * Nothing here imports a device API: the module store, the reload IO and the reload
 * call are injected, so the host test pins the ordering without fs or http.
 */
import { ModuleIo, StoredModule, loadModules } from './ModuleStore';
import { ModuleRuleSource, ModuleRuleSync, syncModuleRules } from './ModuleRuleSync';
import { ModuleDnsSource, ModuleDnsSync, syncModuleDns } from './ModuleDns';
import { ModuleHostsSource, ModuleHostsSync, syncModuleHosts } from './ModuleHosts';
import { ModuleParseResult, parseModuleText } from './ModulePackage';
import { LegacySources } from './LegacyRules';
import { ReloadAttempt, ReloadIo, ReloadOptions, ReloadOutcome, applyConfigText } from '../config/ConfigReload';

export interface ModuleRuleApplyResult {
  ok: boolean;
  /** HTTP status of the reload, 0 when no reload was attempted. */
  status: number;
  error: string;
  /** True when the configuration text changed and was sent to the kernel. */
  changed: boolean;
  added: string[];
  skipped: string[];
  removed: string[];
  /** `[DNS]` lines this sync inserted (empty when no module declares `[DNS]`). */
  dnsAdded?: string[];
  dnsSkipped?: string[];
  dnsRemoved?: string[];
  /** `[Host]` entries this sync inserted (empty when no module declares `[Host]`). */
  hostsAdded?: string[];
  hostsSkipped?: string[];
  hostsRemoved?: string[];
  /** True when the new text also became the file a restart loads. */
  promoted: boolean;
}

/** Enabled flag and body of every stored module, in store order. */
export function moduleRuleSources(modules: StoredModule[]): ModuleRuleSource[] {
  const sources: ModuleRuleSource[] = [];
  for (let i = 0; i < modules.length; i++) {
    sources.push({ moduleId: modules[i].id, enabled: modules[i].enabled, raw: modules[i].raw });
  }
  return sources;
}

/** Parsed `[DNS]` lines of every stored module, in store order. */
export function moduleDnsSources(modules: StoredModule[]): ModuleDnsSource[] {
  const sources: ModuleDnsSource[] = [];
  for (let i = 0; i < modules.length; i++) {
    const parsed: ModuleParseResult = parseModuleText(modules[i].raw);
    sources.push({ moduleId: modules[i].id, enabled: modules[i].enabled, lines: parsed.ok ? parsed.dns : [] });
  }
  return sources;
}

export function moduleHostsSources(modules: StoredModule[]): ModuleHostsSource[] {
  const sources: ModuleHostsSource[] = [];
  for (let i = 0; i < modules.length; i++) {
    const parsed: ModuleParseResult = parseModuleText(modules[i].raw);
    sources.push({ moduleId: modules[i].id, enabled: modules[i].enabled, lines: parsed.ok ? parsed.hosts : [] });
  }
  return sources;
}

/** Appends the synthetic legacy-rule source, if migration produced one. */
export function appendLegacySources(
  rules: ModuleRuleSource[],
  dns: ModuleDnsSource[],
  hosts: ModuleHostsSource[],
  legacy: LegacySources | null
): void {
  if (legacy === null) {
    return;
  }
  if (legacy.rule.length > 0) {
    rules.push(legacy.rule[0]);
  }
  if (legacy.dns.length > 0) {
    dns.push(legacy.dns[0]);
  }
  if (legacy.host.length > 0) {
    hosts.push(legacy.host[0]);
  }
}

function failed(error: string, status: number, sync: ModuleRuleSync | null): ModuleRuleApplyResult {
  return {
    ok: false,
    status: status,
    error: error,
    changed: false,
    added: sync === null ? [] : sync.added,
    skipped: sync === null ? [] : sync.skipped,
    removed: sync === null ? [] : sync.removed,
    promoted: false
  };
}

function unchanged(sync: ModuleRuleSync): ModuleRuleApplyResult {
  return {
    ok: true,
    status: 0,
    error: '',
    changed: false,
    added: sync.added,
    skipped: sync.skipped,
    removed: sync.removed,
    promoted: false
  };
}

/** One-line outcome, in the wording both pages show. */
export function describeModuleRuleApply(result: ModuleRuleApplyResult): string {
  if (!result.ok) {
    const http: string = result.status > 0 ? `（HTTP ${result.status}）` : '';
    return `模块配置未生效：${result.error}${http}`;
  }
  if (!result.changed) {
    return '模块配置无变化';
  }
  const dnsAdded: string[] = result.dnsAdded === undefined ? [] : result.dnsAdded;
  const dnsRemoved: string[] = result.dnsRemoved === undefined ? [] : result.dnsRemoved;
  const dnsSkipped: string[] = result.dnsSkipped === undefined ? [] : result.dnsSkipped;
  const hostsAdded: string[] = result.hostsAdded === undefined ? [] : result.hostsAdded;
  const hostsRemoved: string[] = result.hostsRemoved === undefined ? [] : result.hostsRemoved;
  const hostsSkipped: string[] = result.hostsSkipped === undefined ? [] : result.hostsSkipped;
  let text: string = `模块配置已热加载：规则新增 ${result.added.length} 条，移除 ${result.removed.length} 条`;
  if (dnsAdded.length > 0 || dnsRemoved.length > 0 || dnsSkipped.length > 0) {
    text += `；DNS 新增 ${dnsAdded.length} 项，移除 ${dnsRemoved.length} 项`;
  }
  if (hostsAdded.length > 0 || hostsRemoved.length > 0 || hostsSkipped.length > 0) {
    text += `；Host 新增 ${hostsAdded.length} 项，移除 ${hostsRemoved.length} 项`;
  }
  const skippedCount: number = result.skipped.length + dnsSkipped.length + hostsSkipped.length;
  if (skippedCount > 0) {
    text += `，跳过 ${skippedCount} 条`;
  }
  const persisted: string = result.promoted ? '' : `；写盘失败：${result.error}`;
  return `${text}${persisted}`;
}

/**
 * Recomputes the module rules of the main configuration and reloads the kernel when
 * the text changed.
 *
 * @param modulesDir `<filesDir>/mihomo/modules`
 * @param home kernel home directory (`<filesDir>/mihomo`)
 * @param mainName file a restart loads (`config.min.yaml`)
 * @param options renderer for the kernel-facing candidate (see ConfigReload)
 */
export async function applyModuleRules(
  moduleIo: ModuleIo,
  modulesDir: string,
  reloadIo: ReloadIo,
  home: string,
  mainName: string,
  reload: (path: string) => Promise<ReloadAttempt>,
  options?: ReloadOptions,
  legacy?: LegacySources | null
): Promise<ModuleRuleApplyResult> {
  const mainPath: string = home.endsWith('/') ? `${home}${mainName}` : `${home}/${mainName}`;
  let current: string = '';
  try {
    if (!reloadIo.exists(mainPath)) {
      return failed('未找到内核配置文件（先启动内核生成 config.min.yaml）', 0, null);
    }
    current = reloadIo.readText(mainPath);
  } catch (err) {
    return failed(`读取内核配置失败：${err instanceof Error ? err.message : String(err)}`, 0, null);
  }

  let modules: StoredModule[];
  try {
    modules = loadModules(moduleIo, modulesDir);
  } catch (err) {
    return failed(`读取模块失败：${err instanceof Error ? err.message : String(err)}`, 0, null);
  }

  const ruleSources: ModuleRuleSource[] = moduleRuleSources(modules);
  const dnsSources: ModuleDnsSource[] = moduleDnsSources(modules);
  const hostSources: ModuleHostsSource[] = moduleHostsSources(modules);
  appendLegacySources(ruleSources, dnsSources, hostSources, legacy === undefined ? null : legacy);
  const sync: ModuleRuleSync = syncModuleRules(current, ruleSources);
  if (!sync.ok) {
    return failed(sync.error, 0, sync);
  }
  const dns: ModuleDnsSync = syncModuleDns(sync.text, dnsSources);
  if (!dns.ok) {
    const denied: ModuleRuleApplyResult = failed(dns.error, 0, sync);
    denied.dnsSkipped = dns.skipped;
    return denied;
  }
  const hosts: ModuleHostsSync = syncModuleHosts(dns.text, hostSources);
  if (!hosts.ok) {
    const denied: ModuleRuleApplyResult = failed(hosts.error, 0, sync);
    denied.dnsSkipped = dns.skipped;
    denied.hostsSkipped = hosts.skipped;
    return denied;
  }
  if (!sync.changed && !dns.changed && !hosts.changed) {
    const same: ModuleRuleApplyResult = unchanged(sync);
    same.dnsAdded = dns.added;
    same.dnsSkipped = dns.skipped;
    same.dnsRemoved = dns.removed;
    same.hostsAdded = hosts.added;
    same.hostsSkipped = hosts.skipped;
    same.hostsRemoved = hosts.removed;
    return same;
  }

  const outcome: ReloadOutcome = await applyConfigText(reloadIo, home, mainName, hosts.text, reload,
    options);
  return {
    ok: outcome.ok,
    status: outcome.status,
    error: outcome.error,
    changed: true,
    added: sync.added,
    skipped: sync.skipped,
    removed: sync.removed,
    dnsAdded: dns.added,
    dnsSkipped: dns.skipped,
    dnsRemoved: dns.removed,
    hostsAdded: hosts.added,
    hostsSkipped: hosts.skipped,
    hostsRemoved: hosts.removed,
    promoted: outcome.promoted
  };
}
