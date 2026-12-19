/**
 * Surge script declaration parser (P4 groundwork) plus the two in-app task
 * kinds (event / generic).
 *
 * The pinned kernel has no script engine (see docs/P4-SCRIPT-ENGINE-20261217.md),
 * so this module only owns the declarative half: the lines a user copies from a
 * Surge module — `http-request`, `http-response`, `cron` — are validated here
 * before anything is allowed to run. Keeping parsing separate from execution is
 * also what lets the same declarations be handed to goja or ArkWeb later.
 *
 * `event <name> script-path=...` and `generic script-path=...` are this app's
 * own task declarations: they run in-process on the goja engine (no ArkWeb),
 * so a task script costs no WebView start-up and no extra runtime.
 *
 * Loon's `network-changed script-path=...,tag=...,timeout=...,argument=...,enable=...`
 * is accepted as an alias of `event network-change`; its comma-separated options
 * are tolerated (script-path is cut at the first comma, `enable=false` disables the
 * declaration). `tag` / `timeout` / per-line `argument` are parsed but not used.
 */

export interface ScriptRule {
  kind: string;
  urlPattern: string;
  scriptPath: string;
  cron: string;
  /** Event name for `kind === 'event'`; empty for every other kind. */
  eventName: string;
  requiresBody: boolean;
  maxSize: number;
  /** `enable=false` (Loon / Surge) disables the declaration without deleting it. */
  enabled: boolean;
}

export interface ScriptParseResult {
  ok: boolean;
  error: string;
  rules: ScriptRule[];
}

/**
 * Event names the app can actually trigger; anything else is rejected.
 *
 * `network-change` is observed with `connection.createNetConnection()`, which
 * requires `ohos.permission.GET_NETWORK_INFO` (declared in module.json5; the
 * user explicitly approved adding it on 2026-12-18).
 */
export const SUPPORTED_EVENTS: string[] = ['vpn-start', 'vpn-stop', 'network-change'];

/** Task kinds never rewrite an exchange and are not required to call $done. */
export function isTaskKind(kind: string): boolean {
  return kind === 'cron' || kind === 'event' || kind === 'generic';
}

/** Explains a recognized-but-invalid declaration; '' when nothing is known. */
export function describeScriptLineError(line: string): string {
  const text = line.trim();
  if (text.startsWith('network-changed') && text.indexOf(' script-path=') < 0) {
    return 'network-changed 声明需要 script-path=（例：network-changed script-path=network.js）';
  }
  if (text.startsWith('event ')) {
    const scriptAt = text.indexOf(' script-path=');
    if (scriptAt > 0) {
      const name = text.substring(text.indexOf(' ') + 1, scriptAt).trim();
      if (name.length > 0 && SUPPORTED_EVENTS.indexOf(name) < 0) {
        return `事件名 ${name} 不受支持（支持：${SUPPORTED_EVENTS.join('、')}）`;
      }
    }
  }
  return '';
}

function emptyRule(): ScriptRule {
  return {
    kind: '',
    urlPattern: '',
    scriptPath: '',
    cron: '',
    eventName: '',
    requiresBody: false,
    maxSize: 0,
    enabled: true
  };
}

function parseIntSafe(text: string, fallback: number): number {
  const value = Number.parseInt(text, 10);
  return Number.isNaN(value) ? fallback : value;
}

/**
 * `cron "0 8 * * *" script-path=...`, `http-request <pattern> script-path=...`,
 * `event <name> script-path=...` or `generic script-path=...`.
 */
export function parseScriptLine(line: string): ScriptRule | null {
  const text = line.trim();
  if (text.length === 0 || text.startsWith('#') || text.startsWith('//')) {
    return null;
  }
  const scriptAt = text.indexOf(' script-path=');
  if (scriptAt < 0) {
    return null;
  }
  const rule = emptyRule();
  if (text.startsWith('cron ')) {
    rule.kind = 'cron';
    const quoteStart = text.indexOf('"');
    const quoteEnd = quoteStart < 0 ? -1 : text.indexOf('"', quoteStart + 1);
    if (quoteStart < 0 || quoteEnd < 0) {
      return null;
    }
    rule.cron = text.substring(quoteStart + 1, quoteEnd).trim();
  } else if (text.startsWith('event ')) {
    rule.kind = 'event';
    rule.eventName = text.substring(text.indexOf(' ') + 1, scriptAt).trim();
    if (rule.eventName.length === 0 || SUPPORTED_EVENTS.indexOf(rule.eventName) < 0) {
      return null;
    }
  } else if (text.startsWith('network-changed ')) {
    // Loon 的 network-changed 行等价于本应用的 `event network-change`。
    rule.kind = 'event';
    rule.eventName = 'network-change';
  } else if (text.startsWith('generic ')) {
    rule.kind = 'generic';
  } else if (text.startsWith('http-request ') || text.startsWith('http-response ')) {
    const space = text.indexOf(' ');
    rule.kind = text.substring(0, space);
  } else {
    return null;
  }
  // Loon 用逗号分隔选项（`script-path=a.js,tag=...,enable=true`），路径只取第一段。
  rule.scriptPath = text.substring(scriptAt + 13).split(/[\s,]+/)[0];
  if (rule.kind === 'http-request' || rule.kind === 'http-response') {
    const space = text.indexOf(' ');
    rule.urlPattern = text.substring(space + 1, scriptAt).trim();
  }
  const bodyFlag = /(?:^|[\s,])requires-body=(1|0|true|false)(?=$|[\s,])/i.exec(text);
  if (bodyFlag !== null) {
    const flag = bodyFlag[1].toLowerCase();
    rule.requiresBody = flag === '1' || flag === 'true';
  }
  const maxSize = /(?:^|[\s,])max-size=(\d+)/.exec(text);
  if (maxSize !== null) {
    rule.maxSize = parseIntSafe(maxSize[1], 0);
  }
  rule.enabled = !/(?:^|[\s,])enabled?\s*=\s*false(?=$|[\s,])/i.test(text);
  if (rule.kind === 'cron') {
    if (rule.cron.length === 0 || rule.scriptPath.length === 0) {
      return null;
    }
  } else if (rule.kind === 'event' || rule.kind === 'generic') {
    if (rule.scriptPath.length === 0) {
      return null;
    }
  } else if (rule.urlPattern.length === 0 || rule.scriptPath.length === 0) {
    return null;
  }
  return rule;
}

/** Parses a module body; invalid lines are reported instead of silently skipped. */
export function parseScriptConfig(text: string): ScriptParseResult {
  const lines = text.split('\n');
  const rules: ScriptRule[] = [];
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i].trim();
    if (raw.length === 0 || raw.startsWith('#') || raw.startsWith('//')) {
      continue;
    }
    const rule = parseScriptLine(raw);
    if (rule === null) {
      const detail = describeScriptLineError(raw);
      const suffix = detail.length > 0 ? `（${detail}）` : '';
      return { ok: false, error: `第 ${i + 1} 行不是可识别的 Surge 脚本声明：${raw}${suffix}`, rules: [] };
    }
    rules.push(rule);
  }
  return { ok: true, error: '', rules: rules };
}
