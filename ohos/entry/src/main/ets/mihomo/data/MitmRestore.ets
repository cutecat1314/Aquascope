/**
 * Puts MITM capture back after a change that replaced the traffic sections.
 *
 * A subscription update replaces `proxies` and `rules` wholesale (SubscriptionMerge),
 * so the loopback proxy entry and the per-host rules the VPN extension injected at
 * start disappear from the running configuration: the listener in the extension
 * process stays up, but nothing routes to it any more. This module writes exactly
 * the routes that were running back, and only when that is safe:
 *
 *   * the running configuration really carried them - a proxy named MITM of type
 *     http plus DOMAIN-SUFFIX / DOMAIN-WILDCARD rules targeting MITM; and
 *   * something accepts connections on the loopback port - without a listener the
 *     allow-listed hosts would be black-holed until the next VPN start.
 *
 * Preferences are deliberately not consulted: a preference the extension has not
 * applied yet (the page defers a toggle while the tunnel runs, see MitmOwnership)
 * must never turn into live routes, and a preference the user turned off must not
 * resurrect routes either. What was running is what gets restored.
 *
 * Nothing here imports a device API: the reload IO and the reload call are injected,
 * so the host test pins the ordering without fs or http.
 */
import { ReloadAttempt, ReloadIo, ReloadOptions, ReloadOutcome, applyConfigText } from '../config/ConfigReload';
import { applyMitmRoutes, MitmInjection, mitmRuleLineFor } from './MitmRoutes';

export const MITM_PROXY_NAME: string = 'MITM';

/** The fields of a running rule (`GET /rules`) this module reads. */
export interface MitmRunningRule {
  type: string;
  payload: string;
  proxy: string;
}

/** The fields of a running proxy (`GET /proxies`) this module reads. */
export interface MitmRunningProxy {
  name: string;
  type: string;
}

export interface MitmRestorePlan {
  /** True when the running configuration carried this app's MITM routes before the change. */
  hadRoutes: boolean;
  /** True when those routes should be written back. */
  restore: boolean;
  /** Hosts to re-inject, in running order. */
  hosts: string[];
  reason: string;
}

export interface MitmRestoreResult {
  ok: boolean;
  /** HTTP status of the reload, 0 when no reload was attempted. */
  status: number;
  error: string;
  /** True when the routes were injected into a candidate. */
  applied: boolean;
  /** True when that candidate differs from the persisted configuration and was sent to the kernel. */
  changed: boolean;
  /** True when the candidate also became the file a restart loads. */
  promoted: boolean;
  reason: string;
}

/** A rule payload that can be written back as an injected rule line. */
const PAYLOAD: RegExp = /^[^,\s]+$/;

/**
 * Type names as the kernel reports them at runtime, folded for comparison.
 *
 * `GET /proxies` answers with the adapter name (`Http`, constant/adapters.go
 * AdapterType.String) and `GET /rules` with the rule type name (`DomainSuffix`,
 * constant/rule.go RuleType.String), while the document this app writes says
 * `type: http` and `DOMAIN-SUFFIX`. Folding case and dashes makes all three
 * spellings compare equal without accepting a different type.
 */
function canonicalType(type: string): string {
  return type.toLowerCase().replace(/-/g, '');
}

/**
 * True when a running rule is one this app injected: it aims at the MITM proxy and
 * is either the global capture rule (an AND composite) or one of the legacy
 * per-host DOMAIN-SUFFIX / DOMAIN-WILDCARD rules an older version wrote.
 *
 * The second half is what keeps a restore semantically identical to what was
 * running: a rule this app would rewrite as another type (a wildcard rule whose
 * payload carries no `*`), or a rule of any other type aimed at MITM by the user,
 * is left alone instead of being turned into a different rule.
 */
function isInjectedRule(rule: MitmRunningRule): boolean {
  if (rule.proxy !== MITM_PROXY_NAME) {
    return false;
  }
  const type: string = canonicalType(rule.type);
  if (type === 'and') {
    return true;
  }
  const payload: string = rule.payload.trim();
  if (!PAYLOAD.test(payload)) {
    return false;
  }
  const line: string = mitmRuleLineFor(payload);
  return type === canonicalType(line.substring(0, line.indexOf(',')));
}

/**
 * Decides what to restore from the state the kernel was running before the change.
 *
 * @param rules running rules (`GET /rules`), in running order
 * @param proxies running proxies (`GET /proxies`)
 * @param listenerUp true when the loopback MITM port accepts connections
 */
export function mitmRestorePlan(rules: MitmRunningRule[], proxies: MitmRunningProxy[],
  listenerUp: boolean): MitmRestorePlan {
  let named: boolean = false;
  let ours: boolean = false;
  for (let i = 0; i < proxies.length; i++) {
    if (proxies[i].name !== MITM_PROXY_NAME) {
      continue;
    }
    named = true;
    if (canonicalType(proxies[i].type) === 'http') {
      ours = true;
    }
  }
  const hosts: string[] = [];
  let ruleCount: number = 0;
  for (let i = 0; i < rules.length; i++) {
    const rule: MitmRunningRule = rules[i];
    if (!isInjectedRule(rule)) {
      continue;
    }
    ruleCount++;
    const payload: string = rule.payload.trim();
    // A composite rule's payload is an expression, not a host name.
    if (!PAYLOAD.test(payload)) {
      continue;
    }
    if (hosts.indexOf(payload) >= 0) {
      continue;
    }
    hosts.push(payload);
  }
  if (!named) {
    const none: MitmRestorePlan = { hadRoutes: false, restore: false, hosts: [], reason: '运行中的配置没有 MITM 代理' };
    return none;
  }
  if (!ours) {
    const foreign: MitmRestorePlan = { hadRoutes: false, restore: false, hosts: [],
      reason: '运行中的 MITM 代理不是本应用的 http 代理' };
    return foreign;
  }
  if (ruleCount === 0) {
    const noRules: MitmRestorePlan = { hadRoutes: false, restore: false, hosts: [],
      reason: '运行中的配置没有 MITM 规则' };
    return noRules;
  }
  if (!listenerUp) {
    const down: MitmRestorePlan = { hadRoutes: true, restore: false, hosts: hosts,
      reason: '本地 MITM 代理未在监听' };
    return down;
  }
  const plan: MitmRestorePlan = { hadRoutes: true, restore: true, hosts: hosts,
    reason: `${ruleCount} 条 MITM 规则` };
  return plan;
}

/** What the page says when capture was running and will not be restored. */
export function describeMitmPlan(plan: MitmRestorePlan): string {
  if (!plan.hadRoutes || plan.restore) {
    return '';
  }
  return `MITM 捕获未恢复（${plan.reason}）；重启 VPN 后生效`;
}

function failed(error: string): MitmRestoreResult {
  const result: MitmRestoreResult = { ok: false, status: 0, error: error, applied: false, changed: false,
    promoted: false, reason: '' };
  return result;
}

/** One-line outcome, in the wording the page shows. */
export function describeMitmRestore(result: MitmRestoreResult): string {
  if (!result.ok) {
    const http: string = result.status > 0 ? `（HTTP ${result.status}）` : '';
    return `MITM 捕获未恢复：${result.error}${http}`;
  }
  if (!result.applied) {
    return `MITM 捕获未恢复（${result.reason}）；重启 VPN 后生效`;
  }
  if (!result.changed) {
    return 'MITM 路由未变化（无需恢复）';
  }
  const persisted: string = result.promoted ? '' : `；写盘失败：${result.error}`;
  return `MITM 捕获已恢复（${result.reason}）${persisted}`;
}

/**
 * Writes the given hosts back into the main configuration and reloads the kernel.
 *
 * Previously injected lines are stripped first (applyMitmRoutes), so a document that
 * already carries them is reconciled instead of accumulating rules, and a document
 * that cannot be extended safely is reported instead of being corrupted.
 *
 * @param home kernel home directory (`<filesDir>/mihomo`)
 * @param mainName file a restart loads (`config.min.yaml`)
 * @param port loopback port of the MITM proxy entry
 * @param options renderer for the kernel-facing candidate (see ConfigReload)
 */
export async function restoreMitmRoutes(reloadIo: ReloadIo, home: string, mainName: string, hosts: string[],
  port: number, reload: (path: string) => Promise<ReloadAttempt>,
  options?: ReloadOptions): Promise<MitmRestoreResult> {
  const mainPath: string = home.endsWith('/') ? `${home}${mainName}` : `${home}/${mainName}`;
  let current: string = '';
  try {
    if (!reloadIo.exists(mainPath)) {
      return failed('未找到内核配置文件（先启动内核生成 config.min.yaml）');
    }
    current = reloadIo.readText(mainPath);
  } catch (err) {
    return failed(`读取内核配置失败：${err instanceof Error ? err.message : String(err)}`);
  }

  const injection: MitmInjection = applyMitmRoutes(current, true, hosts, port);
  if (!injection.applied) {
    const refused: MitmRestoreResult = { ok: true, status: 0, error: '', applied: false, changed: false,
      promoted: false, reason: injection.reason };
    return refused;
  }
  if (injection.text === current) {
    const same: MitmRestoreResult = { ok: true, status: 0, error: '', applied: true, changed: false,
      promoted: false, reason: injection.reason };
    return same;
  }

  const outcome: ReloadOutcome = await applyConfigText(reloadIo, home, mainName, injection.text, reload,
    options);
  const result: MitmRestoreResult = { ok: outcome.ok, status: outcome.status, error: outcome.error,
    applied: true, changed: true, promoted: outcome.promoted, reason: injection.reason };
  return result;
}
