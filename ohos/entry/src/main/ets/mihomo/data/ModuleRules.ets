/**
 * Module `[Rule]` injection into the kernel configuration.
 *
 * A Surge module may declare rules:
 *
 *   [Rule]
 *   DOMAIN-SUFFIX,ads.example,REJECT
 *
 * The pinned kernel (mihomo v1.19.35) has no rule hook, but it accepts a whole
 * configuration through `PUT /configs` and re-parses the rule list on every apply
 * (see ConfigReload.ets, and mihomo/tools/verify-config-reload-host.ps1 for the
 * host evidence: an injected rule shows up in `/rules`, an invalid payload is
 * answered with 400 and leaves the running rules untouched). This file therefore
 * only merges module rules into the configuration text; the kernel validates them.
 *
 * What is guaranteed here:
 *   * the grammar follows `rules/common/base.go ParseRulePayload` and the type
 *     whitelist of `rules/parser.go` (v1.19.35), so an accepted line cannot make the
 *     kernel reject the reload for a syntax reason;
 *   * Surge-only spellings are translated (`SRC-IP` → `SRC-IP-CIDR`, `DEST-PORT` →
 *     `DST-PORT`, `REJECT-TINYGIF` / `REJECT-200` / `REJECT-IMG` / `REJECT-DICT` →
 *     `REJECT`) and reported as translated; Surge-only types are rejected with a reason;
 *   * a module may not define the catch-all (`MATCH` / `FINAL`): it would shadow the
 *     user's own routing;
 *   * a policy that is not a built-in is kept as written, because only the kernel knows
 *     whether it names an existing proxy or group. A wrong name makes the reload fail
 *     with 400 while the running configuration stays untouched;
 *   * the merge is idempotent (a rule already present is not inserted twice) and every
 *     inserted line carries a `# module:<id>` marker, so a module can be removed again
 *     without touching rules the user wrote;
 *   * module rules are inserted before the first catch-all rule, so the user's own rules
 *     keep their precedence.
 *
 * Each inserted entry is written as a single-quoted YAML scalar followed by the marker
 * comment, which keeps payloads containing `: `, `#` or commas valid YAML.
 */
import { parseModuleText } from './ModulePackage';

/** Rule types the pinned kernel accepts (rules/parser.go, v1.19.35). */
export const SUPPORTED_RULE_TYPES: string[] = [
  'DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'DOMAIN-REGEX', 'DOMAIN-WILDCARD',
  'GEOSITE', 'GEOIP', 'SRC-GEOIP', 'IP-ASN', 'SRC-IP-ASN',
  'IP-CIDR', 'IP-CIDR6', 'SRC-IP-CIDR', 'IP-SUFFIX', 'SRC-IP-SUFFIX',
  'SRC-PORT', 'DST-PORT', 'IN-PORT', 'DSCP',
  'PROCESS-NAME', 'PROCESS-PATH', 'PROCESS-NAME-REGEX', 'PROCESS-PATH-REGEX',
  'PROCESS-NAME-WILDCARD', 'PROCESS-PATH-WILDCARD',
  'NETWORK', 'UID', 'IN-TYPE', 'IN-USER', 'IN-NAME', 'REMATCH-NAME',
  'SUB-RULE', 'AND', 'OR', 'NOT', 'RULE-SET'
];

/**
 * Types whose payload may contain commas: the kernel joins every field after the type
 * back into the payload and takes the last field as the target, so such a rule must not
 * carry params (rules/common/base.go).
 */
export const COMMA_PAYLOAD_TYPES: string[] = [
  'NOT', 'OR', 'AND', 'SUB-RULE', 'DOMAIN-REGEX', 'PROCESS-NAME-REGEX', 'PROCESS-PATH-REGEX'
];

/** Policies the kernel always provides (config/config.go). */
export const BUILTIN_POLICIES: string[] = [
  'DIRECT', 'REJECT', 'REJECT-DROP', 'COMPATIBLE', 'PASS', 'PASS-RULE'
];

/** Marker prefix of an inserted line: ` # module:<id>`. */
export const MODULE_MARKER_PREFIX: string = '# module:';

const TYPE_ALIASES: Map<string, string> = new Map<string, string>();
TYPE_ALIASES.set('SRC-IP', 'SRC-IP-CIDR');
TYPE_ALIASES.set('DEST-PORT', 'DST-PORT');

const POLICY_ALIASES: Map<string, string> = new Map<string, string>();
POLICY_ALIASES.set('REJECT-TINYGIF', 'REJECT');
POLICY_ALIASES.set('REJECT-200', 'REJECT');
POLICY_ALIASES.set('REJECT-IMG', 'REJECT');
POLICY_ALIASES.set('REJECT-DICT', 'REJECT');

const CATCH_ALL_TYPES: string[] = ['MATCH', 'FINAL'];

export interface ModuleRuleCheck {
  ok: boolean;
  /** Normalized `TYPE,payload,policy[,params]` when ok, otherwise the trimmed input. */
  line: string;
  /** Why the line was rejected, or how it was translated. */
  reason: string;
  translated: boolean;
}

export interface ModuleRuleInput {
  moduleId: string;
  line: string;
}

export interface ModuleRuleMerge {
  ok: boolean;
  /** Non-empty when the configuration could not be edited safely. */
  error: string;
  text: string;
  added: string[];
  /** `line：reason` for every rejected or already-present rule. */
  skipped: string[];
  changed: boolean;
}

export interface ModuleRuleRemoval {
  text: string;
  removed: string[];
  changed: boolean;
}

interface RuleItem {
  /** Index of the line inside the configuration. */
  index: number;
  /** Item text without the dash, quotes and marker comment. */
  text: string;
}

interface RulesBlock {
  found: boolean;
  /** True for `rules: [...]` or any other inline value: not editable safely. */
  inline: boolean;
  /** Exclusive end of the block. */
  end: number;
  /** Indentation in front of the dash of the first item. */
  indent: string;
  items: RuleItem[];
}

function splitFields(line: string): string[] {
  const parts: string[] = line.split(',');
  const fields: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    fields.push(parts[i].trim());
  }
  return fields;
}

function reject(line: string, reason: string): ModuleRuleCheck {
  return { ok: false, line: line, reason: reason, translated: false };
}

/** `TYPE,payload,policy[,params]` in kernel spelling, or the reason it cannot be used. */
export function normalizeModuleRule(raw: string): ModuleRuleCheck {
  const trimmed: string = raw.trim();
  if (trimmed.length === 0) {
    return reject(raw, '空规则');
  }
  if (trimmed.indexOf('\n') >= 0 || trimmed.indexOf('\r') >= 0) {
    return reject(trimmed, '规则不能跨行');
  }
  const fields: string[] = splitFields(trimmed);
  if (fields.length < 2) {
    return reject(trimmed, '规则字段不足（需要 类型,载荷,策略）');
  }
  const rawType: string = fields[0].toUpperCase();
  if (CATCH_ALL_TYPES.indexOf(rawType) >= 0) {
    return reject(trimmed, '模块不能定义兜底规则（MATCH/FINAL）');
  }
  if (fields.length < 3) {
    return reject(trimmed, '规则字段不足（需要 类型,载荷,策略）');
  }
  let type: string = rawType;
  let translated: boolean = false;
  const typeAlias: string | undefined = TYPE_ALIASES.get(rawType);
  if (typeAlias !== undefined) {
    type = typeAlias;
    translated = true;
  }
  if (SUPPORTED_RULE_TYPES.indexOf(type) < 0) {
    return reject(trimmed, `内核不支持的规则类型 ${rawType}`);
  }

  const commaPayload: boolean = COMMA_PAYLOAD_TYPES.indexOf(type) >= 0;
  const lastIndex: number = fields.length - 1;
  let payload: string = '';
  let policy: string = '';
  const params: string[] = [];
  if (commaPayload) {
    const middle: string[] = [];
    for (let i = 1; i < lastIndex; i++) {
      middle.push(fields[i]);
    }
    payload = middle.join(',');
    policy = fields[lastIndex];
  } else {
    payload = fields[1];
    policy = fields[2];
    for (let i = 3; i < fields.length; i++) {
      params.push(fields[i]);
    }
  }
  if (payload.length === 0) {
    return reject(trimmed, '规则缺少载荷');
  }
  if (policy.length === 0) {
    return reject(trimmed, '规则缺少策略');
  }

  const upperPolicy: string = policy.toUpperCase();
  const policyAlias: string | undefined = POLICY_ALIASES.get(upperPolicy);
  if (policyAlias !== undefined) {
    policy = policyAlias;
    translated = true;
  } else if (BUILTIN_POLICIES.indexOf(upperPolicy) >= 0) {
    if (policy !== upperPolicy) {
      policy = upperPolicy;
      translated = true;
    }
  }

  let line: string = type + ',' + payload + ',' + policy;
  for (let i = 0; i < params.length; i++) {
    if (params[i].length > 0) {
      line = line + ',' + params[i];
    }
  }
  return {
    ok: true,
    line: line,
    reason: translated ? '已转换为内核语法' : '',
    translated: translated
  };
}

/** `[Rule]` lines of one module body; an unparsable body contributes nothing. */
export function moduleRuleLines(raw: string): string[] {
  const parsed = parseModuleText(raw);
  return parsed.ok ? parsed.rules : [];
}

function compareKey(rule: string): string {
  const fields: string[] = splitFields(rule);
  if (fields.length === 0) {
    return '';
  }
  let key: string = fields[0].toUpperCase();
  for (let i = 1; i < fields.length; i++) {
    key = key + '\u0001' + fields[i];
  }
  return key;
}

function unquote(text: string): string {
  if (text.length >= 2 && text.startsWith("'") && text.endsWith("'")) {
    return text.substring(1, text.length - 1).replace(/''/g, "'");
  }
  if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
    return text.substring(1, text.length - 1);
  }
  return text;
}

function isCatchAllItem(text: string): boolean {
  const comma: number = text.indexOf(',');
  const head: string = (comma < 0 ? text : text.substring(0, comma)).trim().toUpperCase();
  return CATCH_ALL_TYPES.indexOf(head) >= 0;
}

/** Marker comment of one module id, or an empty string when the id is unusable. */
function markerOf(moduleId: string): string {
  const cleaned: string = moduleId.replace(/[^A-Za-z0-9_-]/g, '');
  return cleaned.length === 0 ? '' : MODULE_MARKER_PREFIX + cleaned;
}

/** Item text without a trailing ` # module:<id>` marker. */
function stripMarker(text: string): string {
  const at: number = text.lastIndexOf(MODULE_MARKER_PREFIX);
  if (at <= 0) {
    return text;
  }
  const before: string = text.substring(0, at);
  if (before.trim().length === 0 || !/\s$/.test(before)) {
    return text;
  }
  return before.trim();
}

function findRulesBlock(lines: string[]): RulesBlock {
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (!line.startsWith('rules:')) {
      continue;
    }
    const rest: string = line.substring('rules:'.length).trim();
    if (rest.length > 0 && !rest.startsWith('#')) {
      return { found: true, inline: true, end: i + 1, indent: '', items: [] };
    }
    const items: RuleItem[] = [];
    let indent: string = '';
    let end: number = i + 1;
    while (end < lines.length) {
      const next: string = lines[end];
      const trimmed: string = next.trim();
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        end++;
        continue;
      }
      const indented: boolean = /^\s/.test(next);
      const item: boolean = /^\s*-\s/.test(next) || /^\s*-\s*$/.test(next);
      if (!indented && !item) {
        break;
      }
      if (item) {
        const dash: number = next.indexOf('-');
        if (items.length === 0) {
          indent = next.substring(0, dash);
        }
        items.push({ index: end, text: unquote(stripMarker(next.substring(dash + 1).trim())) });
      }
      end++;
    }
    return {
      found: true,
      inline: false,
      end: end,
      indent: items.length > 0 ? indent : '  ',
      items: items
    };
  }
  return { found: false, inline: false, end: -1, indent: '', items: [] };
}

function quoteScalar(rule: string): string {
  return "'" + rule.replace(/'/g, "''") + "'";
}

/**
 * Merges module rules into a configuration document.
 *
 * The input text is returned unchanged when there is nothing to add; an inline
 * `rules:` value is reported as an error instead of being rewritten.
 */
export function mergeModuleRules(configText: string, rules: ModuleRuleInput[]): ModuleRuleMerge {
  const lines: string[] = configText.split('\n');
  const block: RulesBlock = findRulesBlock(lines);
  if (block.inline) {
    return {
      ok: false,
      error: '配置中的 rules 为内联写法，无法安全合并',
      text: configText,
      added: [],
      skipped: [],
      changed: false
    };
  }

  const present: Set<string> = new Set<string>();
  for (let i = 0; i < block.items.length; i++) {
    present.add(compareKey(block.items[i].text));
  }

  const added: string[] = [];
  const skipped: string[] = [];
  const pending: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const input: ModuleRuleInput = rules[i];
    const marker: string = markerOf(input.moduleId);
    if (marker.length === 0) {
      skipped.push(input.line + '：模块 id 无效');
      continue;
    }
    const check: ModuleRuleCheck = normalizeModuleRule(input.line);
    if (!check.ok) {
      skipped.push(check.line + '：' + check.reason);
      continue;
    }
    const key: string = compareKey(check.line);
    if (present.has(key)) {
      skipped.push(check.line + '：已存在');
      continue;
    }
    present.add(key);
    added.push(check.line);
    pending.push(block.indent + '- ' + quoteScalar(check.line) + ' ' + marker);
  }

  if (pending.length === 0) {
    return { ok: true, error: '', text: configText, added: added, skipped: skipped, changed: false };
  }

  let merged: string[] = lines;
  if (block.found) {
    let insertAt: number = block.end;
    for (let i = 0; i < block.items.length; i++) {
      if (isCatchAllItem(block.items[i].text)) {
        insertAt = block.items[i].index;
        break;
      }
    }
    merged = lines.slice(0, insertAt).concat(pending, lines.slice(insertAt));
  } else {
    merged = lines.slice();
    if (merged.length > 0 && merged[merged.length - 1].trim().length > 0) {
      merged.push('');
    }
    merged.push('rules:');
    for (let i = 0; i < pending.length; i++) {
      merged.push('  ' + pending[i].substring(block.indent.length));
    }
  }

  let text: string = merged.join('\n');
  if (!text.endsWith('\n')) {
    text = text + '\n';
  }
  return { ok: true, error: '', text: text, added: added, skipped: skipped, changed: true };
}

/** Drops every line this module inserted; other rules stay untouched. */
export function removeModuleRules(configText: string, moduleId: string): ModuleRuleRemoval {
  const marker: string = markerOf(moduleId);
  if (marker.length === 0) {
    return { text: configText, removed: [], changed: false };
  }
  const lines: string[] = configText.split('\n');
  const kept: string[] = [];
  const removed: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    const trimmed: string = line.trim();
    const item: boolean = /^\s*-\s/.test(line);
    if (item && trimmed.endsWith(marker) && stripMarker(trimmed) !== trimmed) {
      const dash: number = trimmed.indexOf('-');
      removed.push(unquote(stripMarker(trimmed.substring(dash + 1).trim())));
      continue;
    }
    kept.push(line);
  }
  return { text: kept.join('\n'), removed: removed, changed: removed.length > 0 };
}

/** Rules of one module that are currently present in the configuration. */
export function countModuleRules(configText: string, moduleId: string): number {
  const marker: string = markerOf(moduleId);
  if (marker.length === 0) {
    return 0;
  }
  const lines: string[] = configText.split('\n');
  let count: number = 0;
  for (let i = 0; i < lines.length; i++) {
    const trimmed: string = lines[i].trim();
    if (/^\s*-\s/.test(lines[i]) && trimmed.endsWith(marker) && stripMarker(trimmed) !== trimmed) {
      count++;
    }
  }
  return count;
}
