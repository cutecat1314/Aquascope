/**
 * Pure-ArkTS custom routing rule builder and YAML `rules:` prepender.
 * Supports DOMAIN-SUFFIX, DOMAIN, DOMAIN-KEYWORD, IP-CIDR, IP-CIDR6, GEOIP, DST-PORT.
 */

export const CUSTOM_RULE_TYPES: string[] = [
  'DOMAIN-SUFFIX',
  'DOMAIN',
  'DOMAIN-KEYWORD',
  'IP-CIDR',
  'IP-CIDR6',
  'GEOIP',
  'DST-PORT'
];

export const DEFAULT_RULE_TARGETS: string[] = ['PROXY', 'DIRECT', 'REJECT'];

export interface CustomRuleBuildResult {
  ok: boolean;
  line: string;
  reason: string;
}

export function ruleSupportsNoResolve(ruleType: string): boolean {
  return ruleType === 'IP-CIDR' || ruleType === 'IP-CIDR6' || ruleType === 'GEOIP';
}

export function buildCustomRuleLine(
  ruleType: string,
  payload: string,
  target: string,
  noResolve: boolean = false
): CustomRuleBuildResult {
  const cleanType = ruleType.trim().toUpperCase();
  if (CUSTOM_RULE_TYPES.indexOf(cleanType) < 0) {
    return { ok: false, line: '', reason: `不支持的规则类型：${ruleType}` };
  }
  const cleanPayload = payload.trim();
  if (cleanPayload.length === 0) {
    return { ok: false, line: '', reason: '匹配目标不能为空' };
  }
  if (/[\r\n,]/.test(cleanPayload)) {
    return { ok: false, line: '', reason: '匹配目标不能包含逗号或换行符' };
  }
  const cleanTarget = target.trim();
  if (cleanTarget.length === 0 || /[\r\n,]/.test(cleanTarget)) {
    return { ok: false, line: '', reason: '策略目标无效' };
  }
  if (cleanType === 'DST-PORT') {
    const port = Number.parseInt(cleanPayload, 10);
    if (!/^\d+$/.test(cleanPayload) || port < 1 || port > 65535) {
      return { ok: false, line: '', reason: 'DST-PORT 端口必须是 1-65535 的整数' };
    }
  }
  const suffix = noResolve && ruleSupportsNoResolve(cleanType) ? ',no-resolve' : '';
  return {
    ok: true,
    line: `${cleanType},${cleanPayload},${cleanTarget}${suffix}`,
    reason: ''
  };
}

/**
 * Prepends a validated Mihomo rule line to the top of the `rules:` section in a Clash YAML.
 * If `rules:` does not exist yet, appends a new top-level `rules:` block cleanly.
 */
export function prependCustomRuleToYaml(yaml: string, ruleLine: string): string {
  const cleanRule = ruleLine.trim();
  if (cleanRule.length === 0) {
    return yaml;
  }
  const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
  const lines = yaml.split(/\r?\n/);
  const entry = `  - ${cleanRule}`;
  let rulesIndex = -1;
  for (let i = 0; i < lines.length; i++) {
    if (/^rules\s*:\s*(#.*)?$/.test(lines[i])) {
      rulesIndex = i;
      break;
    }
  }
  if (rulesIndex >= 0) {
    lines.splice(rulesIndex + 1, 0, entry);
    return lines.join(eol);
  }
  const trimmedEnd = yaml.replace(/\s*$/, '');
  return `${trimmedEnd}${eol}rules:${eol}${entry}${eol}`;
}

/**
 * Extracts rule entries from the top-level `rules:` block of a Clash YAML.
 */
export function parseYamlRules(yaml: string): string[] {
  const lines = yaml.split(/\r?\n/);
  const result: string[] = [];
  let inRules = false;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!inRules) {
      if (/^rules\s*:\s*(#.*)?$/.test(line)) {
        inRules = true;
      }
      continue;
    }
    if (/^[a-zA-Z0-9_-]+\s*:/.test(line)) {
      break;
    }
    const match = /^\s*-\s+(.+?)\s*$/.exec(line);
    if (match !== null) {
      let item = match[1].trim();
      if ((item.startsWith("'") && item.endsWith("'")) || (item.startsWith('"') && item.endsWith('"'))) {
        item = item.substring(1, item.length - 1).trim();
      }
      if (item.length > 0) {
        result.push(item);
      }
    }
  }
  return result;
}

/**
 * Removes the rule at `index` (0-based within top-level `rules:`) and returns updated YAML.
 */
export function removeYamlRuleAt(yaml: string, index: number): string {
  if (index < 0) {
    return yaml;
  }
  const eol = yaml.includes('\r\n') ? '\r\n' : '\n';
  const lines = yaml.split(/\r?\n/);
  let inRules = false;
  let ruleIdx = 0;
  let removeLine = -1;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!inRules) {
      if (/^rules\s*:\s*(#.*)?$/.test(line)) {
        inRules = true;
      }
      continue;
    }
    if (/^[a-zA-Z0-9_-]+\s*:/.test(line)) {
      break;
    }
    if (/^\s*-\s+.+/.test(line)) {
      if (ruleIdx === index) {
        removeLine = i;
        break;
      }
      ruleIdx++;
    }
  }
  if (removeLine < 0) {
    return yaml;
  }
  lines.splice(removeLine, 1);
  return lines.join(eol);
}

/**
 * Builds a Mihomo rule directly from a live connection host (IPv4 -> IP-CIDR /32,
 * IPv6 -> IP-CIDR6 /128, domain -> DOMAIN-SUFFIX). Strips trailing port if present.
 */
export function buildQuickRuleForHost(rawHost: string, target: string): CustomRuleBuildResult {
  let host = rawHost.trim();
  if (host.length === 0 || host === '—') {
    return { ok: false, line: '', reason: '当前连接没有可用的主机名或 IP' };
  }
  if (host.startsWith('[')) {
    const close = host.indexOf(']');
    if (close > 1) {
      host = host.substring(1, close);
    }
  } else {
    const firstColon = host.indexOf(':');
    const lastColon = host.lastIndexOf(':');
    if (firstColon > 0 && firstColon === lastColon) {
      host = host.substring(0, firstColon);
    }
  }
  if (/^\d{1,3}(\.\d{1,3}){3}$/.test(host)) {
    return buildCustomRuleLine('IP-CIDR', `${host}/32`, target, true);
  }
  if (host.includes(':')) {
    return buildCustomRuleLine('IP-CIDR6', `${host}/128`, target, true);
  }
  return buildCustomRuleLine('DOMAIN-SUFFIX', host, target, false);
}
