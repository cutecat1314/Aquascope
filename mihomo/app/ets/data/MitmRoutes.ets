/**
 * MITM preferences and kernel-config injection.
 *
 * The pinned kernel has no MITM, so capture works by pointing rules at the
 * loopback proxy: `proxies: [{name: MITM, type: http, ...}]` plus two global
 * rules at the top of `rules` - every TCP connection except traffic arriving
 * through the kernel bypass listener (`mitm-out`) goes to the proxy, and UDP/443
 * (QUIC) is rejected so clients fall back to TCP HTTPS that can be decrypted.
 * Capture is no longer limited to a host allow-list: all domains are captured.
 * Injection is deliberately text-based and only touches `proxies`, `rules` and
 * (with the kernel chain) `listeners`: an empty list (`proxies: []`) or a
 * block-style list is extended, an inline non-empty list is reported as
 * unsupported instead of being corrupted. That is what lets capture keep working
 * after a subscription merge, which replaces `proxies` with the subscription's
 * own block-style entries.
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export const MITM_PREF_STORE: string = 'mihomo.mitm';
const KEY_ENABLED: string = 'mitm.enabled';
const KEY_HOSTS: string = 'mitm.allowHosts';
const KEY_PORT: string = 'mitm.port';
const KEY_SCRIPTS: string = 'mitm.scriptsEnabled';
const KEY_UPSTREAM: string = 'mitm.upstream';
const KEY_REJECT_QUIC: string = 'mitm.rejectQuic';
const KEY_CHAIN_KERNEL: string = 'mitm.chainKernel';

export const MITM_BYPASS_LISTENER_NAME: string = 'mitm-out';
export const MITM_BYPASS_LISTENER_PORT: number = 7892;
export const MITM_BYPASS_UPSTREAM: string = `http://127.0.0.1:${MITM_BYPASS_LISTENER_PORT}`;

export interface MitmPrefs {
  enabled: boolean;
  /**
   * Legacy host list from the allow-list era. Capture now covers every host;
   * the value is kept only so older preferences keep loading and the developer
   * commands can still filter records by host.
   */
  hosts: string[];
  port: number;
  /** Master switch for every automatic script path: MITM hooks and cron/event tasks. */
  scriptsEnabled: boolean;
  /**
   * Optional upstream the origin leg of decrypted traffic travels through
   * (`http://127.0.0.1:7890`, `socks5://...`). Empty (the default) dials the
   * origin directly.
   */
  upstream: string;
  /** When true, rejects UDP/443 (QUIC) so clients fall back to TCP HTTPS that can be decrypted. */
  rejectQuic: boolean;
  /**
   * When true, injects a dedicated loopback bypass listener (`mitm-out` on 7892)
   * and guards the capture rule with `NOT,((IN-NAME,mitm-out))`, routing decrypted
   * traffic through the kernel's normal proxy nodes without looping.
   */
  chainKernel: boolean;
}

export interface MitmInjection {
  text: string;
  applied: boolean;
  reason: string;
}

export function parseHosts(text: string): string[] {
  const out: string[] = [];
  const parts: string[] = text.split(/[\s,;]+/);
  for (const raw of parts) {
    const host: string = raw.trim().toLowerCase();
    if (host.length === 0) continue;
    if (out.indexOf(host) < 0) out.push(host);
  }
  return out;
}

export function formatHosts(hosts: string[]): string {
  return hosts.join(', ');
}

/**
 * Master script switch as stored in preferences. Only the exact string `false`
 * turns scripts off: a missing or unreadable value must not silently disable
 * hooks and scheduled tasks that were running before the switch existed.
 */
export function parseScriptSwitch(value: string): boolean {
  return value !== 'false';
}

export async function loadMitmPrefs(context: common.Context): Promise<MitmPrefs> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    const enabled: boolean = (await store.get(KEY_ENABLED, 'false')) === 'true';
    const hostsText: string = await store.get(KEY_HOSTS, '') as string;
    const portText: string = await store.get(KEY_PORT, '8899') as string;
    const scriptsText: string = await store.get(KEY_SCRIPTS, 'true') as string;
    const upstreamText: string = await store.get(KEY_UPSTREAM, '') as string;
    const rejectQuic: boolean = (await store.get(KEY_REJECT_QUIC, 'true')) === 'true';
    const chainKernel: boolean = (await store.get(KEY_CHAIN_KERNEL, 'false')) === 'true';
    const port: number = Number(portText);
    const prefs: MitmPrefs = {
      enabled: enabled,
      hosts: parseHosts(hostsText),
      port: port > 0 ? port : 8899,
      scriptsEnabled: parseScriptSwitch(scriptsText),
      upstream: typeof upstreamText === 'string' ? upstreamText.trim() : '',
      rejectQuic: rejectQuic,
      chainKernel: chainKernel
    };
    return prefs;
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

export async function saveMitmPrefs(context: common.Context, enabled: boolean, hosts: string[]): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    await store.put(KEY_ENABLED, enabled ? 'true' : 'false');
    await store.put(KEY_HOSTS, formatHosts(hosts));
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

/**
 * Persists the master script switch on its own key, so that toggling capture or
 * editing the host list (`saveMitmPrefs`) never rewrites it.
 */
export async function saveScriptSwitch(context: common.Context, enabled: boolean): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    await store.put(KEY_SCRIPTS, enabled ? 'true' : 'false');
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

/**
 * Checks an upstream setting before it is stored. Returns '' when the proxy
 * accepts it, otherwise the reason to show. It mirrors the first checks of the
 * proxy (mitm.parseUpstream) so a typo is caught on the page; the proxy decides
 * in the end and `startProxy` reports its own refusal.
 */
export function validateUpstreamSetting(text: string, ownPort: number): string {
  const value: string = text.trim();
  if (value.length === 0) {
    return '';
  }
  const match: RegExpMatchArray | null =
    value.match(/^(https?|socks5h?):\/\/([^/?#]+)$/i);
  if (match === null) {
    return '格式须为 http(s)://主机:端口 或 socks5://主机:端口，不含路径、查询或片段';
  }
  const authority: string = match[2];
  const at: number = authority.lastIndexOf('@');
  const hostPort: string = at >= 0 ? authority.substring(at + 1) : authority;
  const parts: RegExpMatchArray | null = hostPort.match(/^(\[[^\]]+\]|[^:]+):(\d+)$/);
  if (parts === null) {
    return '必须写明端口，如 http://127.0.0.1:7890';
  }
  const host: string = parts[1].toLowerCase();
  const selfAddress: boolean = (host === 'localhost' || host === '127.0.0.1' || host === '::1' ||
    host === '[::1]') && Number(parts[2]) === ownPort;
  if (selfAddress) {
    return `上游不能是本代理自己的监听地址（端口 ${ownPort}），否则每次出站都会绕回自己`;
  }
  return '';
}

/**
 * Persists the upstream chain on its own key. An empty string turns it off.
 * Takes effect the next time the proxy is started (VPN start).
 */
export async function saveUpstreamSetting(context: common.Context, upstream: string): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    await store.put(KEY_UPSTREAM, upstream.trim());
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

export async function saveRejectQuic(context: common.Context, rejectQuic: boolean): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    await store.put(KEY_REJECT_QUIC, rejectQuic ? 'true' : 'false');
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

export async function saveChainKernel(context: common.Context, chainKernel: boolean): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, MITM_PREF_STORE);
    await store.put(KEY_CHAIN_KERNEL, chainKernel ? 'true' : 'false');
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

function ruleFor(host: string): string {
  if (host.startsWith('*.')) return 'DOMAIN-SUFFIX';
  if (host.indexOf('*') >= 0) return 'DOMAIN-WILDCARD';
  return 'DOMAIN-SUFFIX';
}

function valueFor(host: string): string {
  return host.startsWith('*.') ? host.substring(2) : host;
}

/**
 * The rule line `injectMitmRoutes` writes for one allow-listed host, without the
 * leading list dash: `DOMAIN-SUFFIX,a.example,MITM`.
 *
 * Exported so a caller that has to recognise our own rules in the *running*
 * configuration compares against the one line shape this module writes instead of
 * re-deriving the type (see MitmRestore).
 */
export function mitmRuleLineFor(host: string): string {
  return `${ruleFor(host)},${valueFor(host)},MITM`;
}

/** Rejects UDP/443 (QUIC/HTTP3) for an allow-listed host so clients fall back to TCP HTTPS. */
export function quicRejectRuleLineFor(host: string): string {
  return `AND,((NETWORK,UDP),(DST-PORT,443),(${ruleFor(host)},${valueFor(host)})),REJECT`;
}

/** Routes allow-listed host to MITM unless arriving from the kernel bypass listener (`mitm-out`). */
export function mitmChainedRuleLineFor(host: string): string {
  return `AND,((NOT,((IN-NAME,${MITM_BYPASS_LISTENER_NAME}))),(${ruleFor(host)},${valueFor(host)})),MITM`;
}

/**
 * The global capture rule: every TCP connection goes to the MITM proxy except
 * traffic arriving through the kernel bypass listener, which would otherwise
 * loop the proxy's own origin leg back into the proxy.
 */
export const MITM_CAPTURE_ALL_RULE: string =
  `AND,((NOT,((IN-NAME,${MITM_BYPASS_LISTENER_NAME}))),(NETWORK,TCP)),MITM`;

/** Rejects UDP/443 (QUIC/HTTP3) for every destination so clients fall back to TCP HTTPS. */
export const MITM_QUIC_REJECT_RULE: string = 'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT';

/**
 * The line shapes `injectMitmRoutes` writes. Removal only ever touches these
 * exact shapes (and the per-host shapes written by older versions), so a
 * configuration that defines its own `MITM` proxy in block style, or a rule
 * with a different layout, is left alone.
 */
const MITM_PROXY_LINE: RegExp =
  /^\s*-\s*\{\s*name:\s*MITM\s*,\s*type:\s*http\s*,\s*server:\s*127\.0\.0\.1\s*,\s*port:\s*\d+\s*\}\s*$/;
const MITM_ALL_RULE_LINE: RegExp =
  /^\s*-\s*AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\(NETWORK,TCP\)\),MITM\s*$/;
const MITM_QUIC_ALL_RULE_LINE: RegExp =
  /^\s*-\s*AND,\(\(NETWORK,UDP\),\(DST-PORT,443\)\),REJECT\s*$/;
const MITM_RULE_LINE: RegExp = /^\s*-\s*(DOMAIN-SUFFIX|DOMAIN-WILDCARD),[^,\s]+,MITM\s*$/;
const MITM_CHAINED_RULE_LINE: RegExp =
  /^\s*-\s*AND,\(\(NOT,\(\(IN-NAME,mitm-out\)\)\),\((DOMAIN-SUFFIX|DOMAIN-WILDCARD),[^,\s]+\)\),MITM\s*$/;
const MITM_QUIC_RULE_LINE: RegExp =
  /^\s*-\s*AND,\(\(NETWORK,UDP\),\(DST-PORT,443\),\((DOMAIN-SUFFIX|DOMAIN-WILDCARD),[^,\s]+\)\),REJECT\s*$/;
const MITM_BYPASS_LISTENER_LINE: RegExp =
  /^\s*-\s*\{\s*name:\s*mitm-out\s*,\s*type:\s*http\s*,\s*port:\s*\d+\s*,\s*listen:\s*127\.0\.0\.1\s*\}\s*$/;

export interface MitmStrip {
  text: string;
  removed: number;
}

/**
 * Removes the proxy entry and the rules a previous injection added, and restores
 * `proxies: []` when the entry was the only item. Idempotent: stripping an
 * untouched document returns it unchanged.
 *
 * Removal is anchored on the proxy entry: `injectMitmRoutes` always writes the
 * entry and its rules together, so a document without that exact entry has no
 * routes of ours in it. That keeps a configuration which defines its own proxy
 * named `MITM` (block style, or rules aimed at a different MITM) intact instead
 * of silently deleting rules this app never wrote.
 */
export function stripMitmRoutes(yaml: string): MitmStrip {
  const lines: string[] = yaml.split('\n');
  let anchored: boolean = false;
  for (const line of lines) {
    if (MITM_PROXY_LINE.test(line)) {
      anchored = true;
      break;
    }
  }
  if (!anchored) {
    const untouched: MitmStrip = { text: yaml, removed: 0 };
    return untouched;
  }
  const kept: string[] = [];
  let removed: number = 0;
  let removedProxy: boolean = false;
  let removedListener: boolean = false;
  for (const line of lines) {
    if (MITM_PROXY_LINE.test(line)) {
      removed++;
      removedProxy = true;
      continue;
    }
    if (MITM_BYPASS_LISTENER_LINE.test(line)) {
      removed++;
      removedListener = true;
      continue;
    }
    if (MITM_ALL_RULE_LINE.test(line) || MITM_QUIC_ALL_RULE_LINE.test(line) ||
        MITM_RULE_LINE.test(line) || MITM_CHAINED_RULE_LINE.test(line) || MITM_QUIC_RULE_LINE.test(line)) {
      removed++;
      continue;
    }
    kept.push(line);
  }
  if (removedListener) {
    for (let i = 0; i < kept.length; i++) {
      if (!/^listeners\s*:\s*$/.test(kept[i])) {
        continue;
      }
      let next: number = i + 1;
      while (next < kept.length && kept[next].trim() === '') {
        next++;
      }
      const hasItem: boolean = next < kept.length && kept[next].trim().startsWith('-');
      if (!hasItem) {
        kept.splice(i, 1);
      }
      break;
    }
  }
  if (removedProxy) {
    // Only the first top-level key is rewritten: a `proxies:` nested in a
    // proxy-group belongs to that group and must keep its own items, and a
    // second top-level key is not the one the entry was injected into.
    for (let i = 0; i < kept.length; i++) {
      if (!/^proxies\s*:\s*$/.test(kept[i])) {
        continue;
      }
      let next: number = i + 1;
      while (next < kept.length && kept[next].trim() === '') {
        next++;
      }
      const hasItem: boolean = next < kept.length && kept[next].trim().startsWith('-');
      if (!hasItem) {
        kept[i] = kept[i].replace('proxies:', 'proxies: []');
      }
      break;
    }
  }
  const strip: MitmStrip = { text: kept.join('\n'), removed: removed };
  return strip;
}

/** Convenience wrapper for callers that do not need the removed count. */
export function removeMitmRoutes(yaml: string): string {
  return stripMitmRoutes(yaml).text;
}

/**
 * Reconciles the MITM routes of a configuration with the current preferences:
 * every previously injected line is removed first, then the proxy and the
 * global capture rules are added again when capture is enabled.
 *
 * `hosts` is accepted for source compatibility with older callers and ignored:
 * capture now covers every host. This is what makes port or enable changes
 * take effect on the next kernel start without leaving stale rules behind.
 */
export function applyMitmRoutes(yaml: string, enabled: boolean, hosts: string[], port: number,
  rejectQuic: boolean = true, chainKernel: boolean = false): MitmInjection {
  const strip: MitmStrip = stripMitmRoutes(yaml);
  const base: string = strip.text;
  if (!enabled) {
    return injection(base, false, `disabled; stripped=${strip.removed}`);
  }
  const result: MitmInjection = injectMitmRoutes(base, hosts, port, rejectQuic, chainKernel);
  if (!result.applied) {
    return injection(base, false, `${result.reason}; stripped=${strip.removed}`);
  }
  return injection(result.text, true, `${result.reason}; stripped=${strip.removed}`);
}

/** A top-level (column 0) key line: nested keys are indented and never match. */
function topLevelKeyIndex(lines: string[], key: string): number {
  const prefix: RegExp = new RegExp('^' + key + '\\s*:');
  for (let i = 0; i < lines.length; i++) {
    if (prefix.test(lines[i])) return i;
  }
  return -1;
}

/**
 * Adds the MITM proxy and the global capture rules to `yaml`. Pure string work:
 * no file or network access, so the UI and the VPN ability can both call it.
 * `hosts` is ignored: capture covers every host.
 */
export function injectMitmRoutes(yaml: string, hosts: string[], port: number,
  rejectQuic: boolean = true, chainKernel: boolean = false): MitmInjection {
  if (yaml.indexOf('name: MITM') >= 0) return injection(yaml, false, 'already injected');

  const lines: string[] = yaml.split('\n');
  const proxiesAt: number = topLevelKeyIndex(lines, 'proxies');
  if (proxiesAt < 0) return injection(yaml, false, 'no proxies section');

  // Only an empty inline list or a block-style list can be extended; a
  // non-empty inline list would have to be rewritten, so it is refused.
  const remainder: string = lines[proxiesAt].substring(lines[proxiesAt].indexOf(':') + 1).trim();
  const emptyInline: boolean = /^\[\s*\]$/.test(remainder);
  const blockStyle: boolean = remainder.length === 0 || remainder.startsWith('#');
  if (!emptyInline && !blockStyle) {
    return injection(yaml, false, 'inline proxies list; template shape required');
  }

  const proxyEntry: string = `  - {name: MITM, type: http, server: 127.0.0.1, port: ${port}}`;
  if (emptyInline) {
    lines[proxiesAt] = lines[proxiesAt].substring(0, lines[proxiesAt].indexOf(':') + 1);
  }
  lines.splice(proxiesAt + 1, 0, proxyEntry);

  const rulesAt: number = topLevelKeyIndex(lines, 'rules');
  if (rulesAt < 0) return injection(yaml, false, 'no rules section');

  const ruleLines: string[] = [];
  if (rejectQuic) {
    ruleLines.push(`  - ${MITM_QUIC_REJECT_RULE}`);
  }
  ruleLines.push(`  - ${MITM_CAPTURE_ALL_RULE}`);
  lines.splice(rulesAt + 1, 0, ruleLines.join('\n'));

  if (chainKernel) {
    const listenerEntry: string =
      `  - {name: ${MITM_BYPASS_LISTENER_NAME}, type: http, port: ${MITM_BYPASS_LISTENER_PORT}, listen: 127.0.0.1}`;
    const listenersAt: number = topLevelKeyIndex(lines, 'listeners');
    if (listenersAt >= 0) {
      const lRem: string = lines[listenersAt].substring(lines[listenersAt].indexOf(':') + 1).trim();
      if (/^\[\s*\]$/.test(lRem)) {
        lines[listenersAt] = lines[listenersAt].substring(0, lines[listenersAt].indexOf(':') + 1);
      }
      lines.splice(listenersAt + 1, 0, listenerEntry);
    } else {
      const insertAt: number = lines.length > 0 && lines[lines.length - 1] === '' ? lines.length - 1 : lines.length;
      lines.splice(insertAt, 0, 'listeners:', listenerEntry);
    }
  }
  return injection(lines.join('\n'), true, `${ruleLines.length} rules`);
}

function injection(text: string, applied: boolean, reason: string): MitmInjection {
  const result: MitmInjection = { text: text, applied: applied, reason: reason };
  return result;
}
