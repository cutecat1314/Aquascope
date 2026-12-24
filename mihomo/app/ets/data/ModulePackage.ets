/**
 * Surge module (`.sgmodule` / `.plugin` / `.snippet`) parser — P4 plugin packages.
 *
 * A Surge module is an INI-like text file:
 *
 *   #!name=AdBlock
 *   #!desc=...
 *   [Script]
 *   http-request ^https?://ad\.example\.com script-path=https://…/ad.js, requires-body=1
 *   [Rule]
 *   DOMAIN-SUFFIX,ads.example,REJECT
 *   [URL Rewrite]
 *   ^https?://a.example/ https://b.example/ 302
 *   [MITM]
 *   hostname = %APPEND% ad.example, cdn.example
 *
 * This module owns the declarative half only: parse, validate and count. Executing
 * `[Script]` needs the script body to be fetched and the kernel `http-request`
 * hooks (both blocked on MITM / remote-fetch policy, see P4 doc), so enabling a
 * module here means "stored and marked active", not "already rewriting traffic".
 */
import { describeScriptLineError, isTaskKind, ScriptRule, parseScriptLine } from '../script/ScriptDecl';
import { sha256Hex } from './Sha256';

/** Hard cap for an imported module body; larger files are almost always mistakes. */
export const MODULE_MAX_CHARS = 512 * 1024;

/** Known sections; unknown sections are tolerated but only counted. */
export const KNOWN_SECTIONS: string[] = [
  'Script',
  'Rule',
  'DNS',
  'URL Rewrite',
  'MITM',
  'General',
  'Host',
  'Map Local',
  'Body Rewrite',
  'Header Rewrite',
  'Argument'
];

/** Hard cap for `[Argument]` entries; a form larger than this is a mistake, not a feature. */
export const MODULE_MAX_ARGUMENTS = 32;
/** Mirrors the engine's `MaxArgumentKeyLen`; a longer key could never reach a script. */
export const MODULE_ARGUMENT_MAX_KEY_LENGTH = 64;

/**
 * One `[Argument]` entry. The module's scripts read the effective values
 * through `$argument`; this parser only records what the author declared.
 */
export interface ModuleArgument {
  key: string;
  /** input | select | switch */
  kind: string;
  /** string | number | boolean */
  type: string;
  defaultValue: string;
  /** Non-empty only for `select`. */
  options: string[];
  desc: string;
}

export interface ModuleMeta {
  name: string;
  desc: string;
  author: string;
  version: string;
}

export interface ModuleCounts {
  scripts: number;
  rules: number;
  /** Top-level keys of the normalized `[DNS]` section. */
  dns: number;
  /** Entries of the `[Host]` section (domain → address). */
  hosts: number;
  rewrites: number;
  mitmHosts: number;
  /** Entries of the `[Argument]` section. */
  arguments: number;
  otherLines: number;
}

export interface ModuleParseResult {
  ok: boolean;
  error: string;
  /** 解析成功但存在不会被执行的声明；导入页必须显示，不能静默丢弃。 */
  warnings: string[];
  meta: ModuleMeta;
  /** `#!source=` 声明的来源地址；空串表示模块没有声明。 */
  declaredSource: string;
  /** `#!pin=true`：作者要求固定版本，禁止在线更新覆盖。 */
  declaredPin: boolean;
  scripts: ScriptRule[];
  rules: string[];
  /** Normalized `[DNS]` lines: top-level `key: …` at column 0, block children indented. */
  dns: string[];
  /** Normalized `[Host]` entries: `"domain": value` (wildcard keys quoted). */
  hosts: string[];
  rewrites: string[];
  mitmHosts: string[];
  /** Declared `[Argument]` entries, in declaration order. */
  arguments: ModuleArgument[];
  counts: ModuleCounts;
}

function emptyMeta(): ModuleMeta {
  return { name: '', desc: '', author: '', version: '' };
}

function emptyCounts(): ModuleCounts {
  return { scripts: 0, rules: 0, dns: 0, hosts: 0, rewrites: 0, mitmHosts: 0, arguments: 0, otherLines: 0 };
}

function fail(error: string): ModuleParseResult {
  return {
    ok: false,
    error: error,
    warnings: [],
    meta: emptyMeta(),
    declaredSource: '',
    declaredPin: false,
    scripts: [],
    rules: [],
    dns: [],
    hosts: [],
    rewrites: [],
    mitmHosts: [],
    arguments: [],
    counts: emptyCounts()
  };
}

function setMetaField(meta: ModuleMeta, key: string, value: string): void {
  if (key === 'name') {
    meta.name = value;
  } else if (key === 'desc') {
    meta.desc = value;
  } else if (key === 'author') {
    meta.author = value;
  } else if (key === 'version') {
    meta.version = value;
  }
}

/** `%APPEND% a.com, b.com` → ['a.com','b.com']; `%INSERT%`/`%EXTEND%` are accepted too. */
export function parseMitmHosts(line: string): string[] {
  const equals = line.indexOf('=');
  if (equals < 0) {
    return [];
  }
  let value = line.substring(equals + 1).trim();
  value = value.replace('%APPEND%', '').replace('%INSERT%', '').replace('%EXTEND%', '').trim();
  const parts = value.split(',');
  const hosts: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    const host = parts[i].trim().replace(/^["']|["']$/g, '');
    if (host.length > 0 && hosts.indexOf(host) < 0) {
      hosts.push(host);
    }
  }
  return hosts;
}

export interface ModuleDnsNormalized {
  ok: boolean;
  error: string;
  lines: string[];
}

function leadingSpaceCount(line: string): number {
  let n: number = 0;
  while (n < line.length && line.charCodeAt(n) === 32) {
    n++;
  }
  return n;
}

/**
 * Normalizes the body of a module `[DNS]` section into a YAML mapping fragment.
 *
 * Surge modules and YAML snippets indent their section differently (none, two spaces,
 * four spaces). The common leading indentation is removed so the lines start at
 * column 0 and keep only their inner structure; the merge code then re-indents them
 * under the `dns:` mapping of the main configuration. Tabs, a top-level list item,
 * a foreign top-level line or a child before any key are rejected with a message.
 */
export function normalizeModuleDns(rawLines: string[], lineNos: number[]): ModuleDnsNormalized {
  const empty: ModuleDnsNormalized = { ok: false, error: '', lines: [] };
  if (rawLines.length === 0) {
    empty.ok = true;
    return empty;
  }
  let base: number = rawLines[0].length;
  for (let i = 0; i < rawLines.length; i++) {
    const line: string = rawLines[i];
    const spaces: number = leadingSpaceCount(line);
    if (spaces < line.length && line.charCodeAt(spaces) === 9) {
      return { ok: false, error: `第 ${lineNos[i]} 行：DNS 段的缩进必须使用空格`, lines: [] };
    }
    if (spaces < base) {
      base = spaces;
    }
  }
  const lines: string[] = [];
  let seenKey: boolean = false;
  for (let i = 0; i < rawLines.length; i++) {
    const line: string = rawLines[i].substring(base);
    const trimmed: string = line.trim();
    lines.push(line);
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    const indent: number = leadingSpaceCount(line);
    if (indent === 0) {
      if (trimmed.startsWith('-')) {
        return { ok: false, error: `第 ${lineNos[i]} 行：DNS 段顶层必须是 key: value，不能是列表项`, lines: [] };
      }
      const colon: number = trimmed.indexOf(':');
      if (colon <= 0) {
        return { ok: false, error: `第 ${lineNos[i]} 行：DNS 段顶层必须是 key: value：${trimmed}`, lines: [] };
      }
      const key: string = trimmed.substring(0, colon).trim();
      if (!/^[A-Za-z0-9_-]+$/.test(key)) {
        return { ok: false, error: `第 ${lineNos[i]} 行：DNS 键名不合法：${key}`, lines: [] };
      }
      seenKey = true;
    } else if (!seenKey) {
      return { ok: false, error: `第 ${lineNos[i]} 行：DNS 段的子项前缺少顶层键`, lines: [] };
    }
  }
  return { ok: true, error: '', lines: lines };
}

/**
 * Rejects sources that cannot safely be fetched: plain HTTP, credentials in the
 * URL, and loopback/private literals (a module URL must be a public HTTPS file).
 */
export function validateModuleSource(url: string): string {
  const text = url.trim();
  if (text.length === 0) {
    return '来源 URL 为空';
  }
  if (!text.startsWith('https://')) {
    return '来源必须是 https:// 地址';
  }
  if (text.indexOf('@') >= 0) {
    return '来源 URL 不能携带凭据';
  }
  const rest = text.substring('https://'.length);
  const slash = rest.indexOf('/');
  const authority = slash < 0 ? rest : rest.substring(0, slash);
  let host = '';
  if (authority.startsWith('[')) {
    const close = authority.indexOf(']');
    host = (close > 0 ? authority.substring(0, close + 1) : authority).toLowerCase();
  } else {
    host = authority.split(':')[0].toLowerCase();
  }
  if (host.length === 0) {
    return '来源 URL 缺少主机';
  }
  if (host === 'localhost' || host === '[::1]' || host.endsWith('.local')) {
    return '来源不能是回环或本地主机';
  }
  const octets = host.split('.');
  if (octets.length === 4 && octets[0].length > 0) {
    const first = Number.parseInt(octets[0], 10);
    const second = Number.parseInt(octets[1], 10);
    if (first === 127 || first === 10 || (first === 192 && second === 168) ||
      (first === 172 && second >= 16 && second <= 31)) {
      return '来源不能是私网地址';
    }
  }
  return '';
}

/**
 * Hash of a module's source URL, recorded at import/update time (keeps the
 * same fact as `#!source`). Pasted modules have no URL and therefore no hash.
 */
export function moduleSourceHash(source: string): string {
  const text = source.trim();
  if (text.length === 0 || text === 'pasted') {
    return '';
  }
  return sha256Hex(text);
}

/**
 * True when the module now declares a `#!source` that differs from the URL it was
 * downloaded from. Empty on either side means "nothing to compare", not "changed".
 */
export function sourceChanged(recordedHash: string, declaredSource: string): boolean {
  if (recordedHash.trim().length === 0) {
    return false;
  }
  const declared = declaredSource.trim();
  if (declared.length === 0) {
    return false;
  }
  return sha256Hex(declared) !== recordedHash.trim();
}

/** First 12 hex characters of a source hash, for one-line row display. */
export function shortSourceHash(sourceHash: string): string {
  const text = sourceHash.trim();
  return text.length <= 12 ? text : text.substring(0, 12);
}

/** Stable id for one (name, version, body) triple; identical input → identical id. */
export function moduleId(meta: ModuleMeta, text: string): string {
  const seed = meta.name + '#' + meta.version + '#' + text;
  let hash = 0x811c9dc5;
  for (let i = 0; i < seed.length; i++) {
    hash ^= seed.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  const hex = (hash >>> 0).toString(16);
  return ('0000000' + hex).slice(-8);
}

/** `[Host]` line (`domain = value`) → normalized YAML entry; null when unsupported. */
export interface ModuleHostEntry {
  domain: string;
  text: string;
}

const HOST_DOMAIN = /^(\*\.)?([a-z0-9_]([a-z0-9_-]*[a-z0-9])?\.)*[a-z0-9_]([a-z0-9_-]*[a-z0-9])?$/;
const HOST_IPV4 = /^(\d{1,3}\.){3}\d{1,3}$/;

function isIpv4(value: string): boolean {
  if (!HOST_IPV4.test(value)) {
    return false;
  }
  const parts = value.split('.');
  for (let i = 0; i < parts.length; i++) {
    if (Number(parts[i]) > 255) {
      return false;
    }
  }
  return true;
}

function isIpv6(value: string): boolean {
  if (value.indexOf(':') < 0 || !/^[0-9a-fA-F:]+$/.test(value)) {
    return false;
  }
  return value.split(':').length >= 3;
}

/** Parses one `[Host]` assignment; `server:` routing syntax is not supported. */
export function parseModuleHostLine(line: string): ModuleHostEntry | null {
  const equals = line.indexOf('=');
  if (equals <= 0) {
    return null;
  }
  const domain = line.substring(0, equals).trim().toLowerCase();
  const value = line.substring(equals + 1).trim();
  if (!HOST_DOMAIN.test(domain) || domain.indexOf('..') >= 0) {
    return null;
  }
  if (value.length === 0) {
    return null;
  }
  const items: string[] = [];
  const parts = value.split(',');
  for (let i = 0; i < parts.length; i++) {
    const item = parts[i].trim();
    if (item.startsWith('server:') || item.startsWith('policy:')) {
      return null;
    }
    if (!isIpv4(item) && !isIpv6(item) && !HOST_DOMAIN.test(item)) {
      return null;
    }
    if (items.indexOf(item) < 0) {
      items.push(item);
    }
  }
  if (items.length === 0) {
    return null;
  }
  const quoted = domain.startsWith('*.') ? `"${domain}"` : domain;
  return { domain: domain, text: `${quoted}: ${items.join(', ')}` };
}

interface ModuleArgumentRead {
  arg: ModuleArgument | null;
  error: string;
}

const ARGUMENT_KEY: RegExp = /^[A-Za-z_][A-Za-z0-9_.-]*$/;
const ARGUMENT_NUMBER: RegExp = /^-?\d+(\.\d+)?$/;

/** Shared with the value validator so a declared and a stored number agree. */
export function isModuleArgumentNumber(value: string): boolean {
  return ARGUMENT_NUMBER.test(value.trim());
}

function unquoteArgumentField(field: string): string {
  const trimmed: string = field.trim();
  if (trimmed.length >= 2 && trimmed.startsWith('"') && trimmed.endsWith('"')) {
    return trimmed.substring(1, trimmed.length - 1).replace(/\\"/g, '"');
  }
  return trimmed;
}

/** Whether any field after `index` carries content (an empty slot is only meaningful then). */
function hasArgumentFieldAfter(fields: string[], index: number): boolean {
  for (let i = index + 1; i < fields.length; i++) {
    if (fields[i].length > 0) {
      return true;
    }
  }
  return false;
}

/** Splits an `[Argument]` right-hand side on commas that are outside double quotes. */
export function splitArgumentFields(text: string): string[] {
  const out: string[] = [];
  let current: string = '';
  let quoted: boolean = false;
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch === '"') {
      quoted = !quoted;
      current += ch;
    } else if (ch === ',' && !quoted) {
      out.push(current.trim());
      current = '';
    } else {
      current += ch;
    }
  }
  out.push(current.trim());
  return out;
}

/**
 * Reads one `[Argument]` line in the standard module declaration form
 * `key = kind, default[, option|option][, desc=…][, type=…]`.
 * A line this parser does not understand is reported, never silently dropped.
 */
function readModuleArgumentLine(line: string): ModuleArgumentRead {
  const equals: number = line.indexOf('=');
  if (equals <= 0) {
    return { arg: null, error: '需要 key = 类型, 默认值 的形式' };
  }
  const key: string = line.substring(0, equals).trim();
  if (!ARGUMENT_KEY.test(key)) {
    return { arg: null, error: `键名 ${key} 无效（字母、数字、下划线、点、连字符，且不以数字开头）` };
  }
  if (key.length > MODULE_ARGUMENT_MAX_KEY_LENGTH) {
    return { arg: null, error: `键名超过 ${MODULE_ARGUMENT_MAX_KEY_LENGTH} 字符` };
  }
  const fields: string[] = splitArgumentFields(line.substring(equals + 1));
  if (fields.length === 0 || fields[0].length === 0) {
    return { arg: null, error: '缺少类型（input / select / switch）' };
  }
  const kind: string = fields[0].toLowerCase();
  if (kind !== 'input' && kind !== 'select' && kind !== 'switch') {
    return { arg: null, error: `未知类型 ${fields[0]}（只支持 input / select / switch）` };
  }
  let defaultValue: string = '';
  let hasDefault: boolean = false;
  let desc: string = '';
  let declaredType: string = '';
  let hasType: boolean = false;
  const options: string[] = [];
  for (let i = 1; i < fields.length; i++) {
    const field: string = fields[i];
    if (field.length === 0) {
      // `select, , a|b` names no default but still lists its options; a
      // trailing comma is only punctuation and must not swallow that role.
      if (!hasDefault && hasArgumentFieldAfter(fields, i)) {
        hasDefault = true;
      }
      continue;
    }
    const fieldEquals: number = field.indexOf('=');
    const name: string = fieldEquals > 0 ? field.substring(0, fieldEquals).trim().toLowerCase() : '';
    if (name === 'desc') {
      desc = unquoteArgumentField(field.substring(fieldEquals + 1));
      continue;
    }
    if (name === 'type') {
      declaredType = unquoteArgumentField(field.substring(fieldEquals + 1)).toLowerCase();
      hasType = true;
      continue;
    }
    if (!hasDefault) {
      defaultValue = unquoteArgumentField(field);
      hasDefault = true;
      continue;
    }
    if (fieldEquals > 0) {
      return { arg: null, error: `不认识的字段 ${name}` };
    }
    if (kind === 'select') {
      const parts: string[] = field.split('|');
      for (let p = 0; p < parts.length; p++) {
        const option: string = unquoteArgumentField(parts[p]);
        if (option.length > 0 && options.indexOf(option) < 0) {
          options.push(option);
        }
      }
      continue;
    }
    return { arg: null, error: `多余的字段 ${field}` };
  }
  // An explicitly empty default ("no default written") behaves like none for
  // every kind; a string's empty default is the same text either way.
  if (defaultValue.length === 0) {
    hasDefault = false;
  }
  let type: string = '';
  if (kind === 'switch') {
    type = 'boolean';
    if (hasType && declaredType !== 'boolean') {
      return { arg: null, error: 'switch 只能是 boolean 类型' };
    }
    if (!hasDefault) {
      defaultValue = 'false';
    }
    const normalized: string = defaultValue.trim().toLowerCase();
    if (normalized !== 'true' && normalized !== 'false') {
      return { arg: null, error: `switch 默认值必须是 true 或 false，收到 ${defaultValue}` };
    }
    defaultValue = normalized;
  } else if (kind === 'select') {
    type = 'string';
    if (hasType && declaredType !== 'string') {
      return { arg: null, error: 'select 只能是 string 类型' };
    }
    if (options.length === 0) {
      return { arg: null, error: 'select 需要选项（默认值之后的 a|b|c）' };
    }
    if (!hasDefault) {
      defaultValue = options[0];
    }
    if (options.indexOf(defaultValue) < 0) {
      return { arg: null, error: `select 默认值 ${defaultValue} 不在选项内` };
    }
  } else {
    type = hasType ? declaredType : 'string';
    if (type !== 'string' && type !== 'number' && type !== 'boolean') {
      return { arg: null, error: `未知 type=${declaredType}（只支持 string / number / boolean）` };
    }
    if (type === 'boolean') {
      if (!hasDefault) {
        defaultValue = 'false';
      } else {
        const normalized: string = defaultValue.trim().toLowerCase();
        if (normalized !== 'true' && normalized !== 'false') {
          return { arg: null, error: `boolean 默认值必须是 true 或 false，收到 ${defaultValue}` };
        }
        defaultValue = normalized;
      }
    } else if (type === 'number') {
      if (!hasDefault) {
        defaultValue = '0';
      } else if (!isModuleArgumentNumber(defaultValue)) {
        return { arg: null, error: `number 默认值必须是数字，收到 ${defaultValue}` };
      }
    }
  }
  return { arg: { key: key, kind: kind, type: type, defaultValue: defaultValue, options: options, desc: desc }, error: '' };
}

export function parseModuleArgumentLine(line: string): ModuleArgument | null {
  return readModuleArgumentLine(line).arg;
}

export function describeModuleArgumentLineError(line: string): string {
  return readModuleArgumentLine(line).error;
}

export function parseModuleText(text: string): ModuleParseResult {
  if (text.trim().length === 0) {
    return fail('模块内容为空');
  }
  if (text.length > MODULE_MAX_CHARS) {
    return fail('模块超过 512 KiB 上限');
  }
  const meta = emptyMeta();
  let declaredSource: string = '';
  let declaredPin: boolean = false;
  const scripts: ScriptRule[] = [];
  const warnings: string[] = [];
  const rules: string[] = [];
  const dnsRaw: string[] = [];
  const dnsLineNos: number[] = [];
  const rewrites: string[] = [];
  const hostEntries: string[] = [];
  const hostDomains: string[] = [];
  const mitmHostsList: string[] = [];
  // Not named `arguments`: that identifier is reserved in strict mode.
  const argumentEntries: ModuleArgument[] = [];
  const argumentKeys: string[] = [];
  const counts = emptyCounts();
  const lines = text.split('\n');
  let section = '';
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const trimmed = raw.trim();
    if (trimmed.length === 0) {
      continue;
    }
    if (trimmed.startsWith('#!')) {
      const body = trimmed.substring(2);
      const equals = body.indexOf('=');
      if (equals > 0) {
        const key: string = body.substring(0, equals).trim().toLowerCase();
        const value: string = body.substring(equals + 1).trim();
        if (key === 'source') {
          declaredSource = value;
        } else if (key === 'pin') {
          declaredPin = value.toLowerCase() === 'true';
        } else {
          setMetaField(meta, key, value);
        }
      }
      continue;
    }
    if (trimmed.startsWith('#') || trimmed.startsWith('//')) {
      continue;
    }
    const header = /^\[(.+)\]$/.exec(trimmed);
    if (header !== null) {
      section = header[1].trim();
      if (section === 'MITM') {
        // hosts are collected from `hostname =` lines below
      }
      continue;
    }
    if (section.length === 0) {
      return fail(`第 ${i + 1} 行不在任何 [section] 内：${trimmed}`);
    }
    if (section === 'Script') {
      const rule = parseScriptLine(trimmed);
      if (rule === null) {
        const detail = describeScriptLineError(trimmed);
        const suffix = detail.length > 0 ? `（${detail}）` : '';
        return fail(`第 ${i + 1} 行不是可识别的脚本声明：${trimmed}${suffix}`);
      }
      if (isTaskKind(rule.kind)) {
        // 任务类声明随启用模块交给脚本页调度（脚本页挂载期间有效，K32）。
        // 仍然提示，避免用户以为模块导入后后台常驻运行。
        warnings.push(`第 ${i + 1} 行：模块内任务类脚本（${rule.kind}）由脚本页在挂载期间调度执行（模块停用或删除后不再执行）`);
      }
      scripts.push(rule);
    } else if (section === 'Rule') {
      rules.push(trimmed);
    } else if (section === 'DNS') {
      // Keep the raw indentation for normalizeModuleDns; the parser skips blank and
      // comment lines before reaching this branch.
      const content: string = raw.replace(/\r$/, '').replace(/\s+$/, '');
      dnsRaw.push(content);
      dnsLineNos.push(i + 1);
    } else if (section === 'URL Rewrite') {
      rewrites.push(trimmed);
    } else if (section === 'Host') {
      const entry: ModuleHostEntry | null = parseModuleHostLine(trimmed);
      if (entry === null) {
        warnings.push(`第 ${i + 1} 行：[Host] 条目不受支持（需要 domain = IPv4/IPv6/域名的逗号列表）：${trimmed}`);
        counts.otherLines++;
      } else if (hostDomains.indexOf(entry.domain) >= 0) {
        warnings.push(`第 ${i + 1} 行：[Host] 域名重复，保留首次出现的取值：${entry.domain}`);
      } else {
        hostDomains.push(entry.domain);
        hostEntries.push(entry.text);
      }
    } else if (section === 'MITM') {
      if (trimmed.toLowerCase().startsWith('hostname')) {
        const parsed = parseMitmHosts(trimmed);
        for (let h = 0; h < parsed.length; h++) {
          if (mitmHostsList.indexOf(parsed[h]) < 0) {
            mitmHostsList.push(parsed[h]);
          }
        }
      } else {
        counts.otherLines++;
      }
    } else if (section === 'Argument') {
      const read: ModuleArgumentRead = readModuleArgumentLine(trimmed);
      if (read.arg === null) {
        warnings.push(`第 ${i + 1} 行：[Argument] 条目不受支持（${read.error}）：${trimmed}`);
        counts.otherLines++;
      } else if (argumentKeys.indexOf(read.arg.key) >= 0) {
        warnings.push(`第 ${i + 1} 行：[Argument] 键名重复，保留首次出现的定义：${read.arg.key}`);
      } else if (argumentEntries.length >= MODULE_MAX_ARGUMENTS) {
        warnings.push(`第 ${i + 1} 行：[Argument] 超过 ${MODULE_MAX_ARGUMENTS} 个上限，忽略：${read.arg.key}`);
        counts.otherLines++;
      } else {
        argumentKeys.push(read.arg.key);
        argumentEntries.push(read.arg);
      }
    } else {
      counts.otherLines++;
    }
  }
  if (meta.name.length === 0) {
    return fail('缺少 #!name= 声明（无法识别模块名）');
  }
  let dns: string[] = [];
  if (dnsRaw.length > 0) {
    const normalized: ModuleDnsNormalized = normalizeModuleDns(dnsRaw, dnsLineNos);
    if (!normalized.ok) {
      return fail(`DNS 段无效 — ${normalized.error}`);
    }
    dns = normalized.lines;
  }
  counts.scripts = scripts.length;
  counts.rules = rules.length;
  let dnsKeys: number = 0;
  for (let i = 0; i < dns.length; i++) {
    const line: string = dns[i];
    if (leadingSpaceCount(line) === 0 && line.trim().length > 0 && !line.trim().startsWith('#')) {
      dnsKeys++;
    }
  }
  counts.dns = dnsKeys;
  counts.rewrites = rewrites.length;
  counts.hosts = hostEntries.length;
  counts.mitmHosts = mitmHostsList.length;
  counts.arguments = argumentEntries.length;
  return {
    ok: true,
    error: '',
    warnings: warnings,
    meta: meta,
    declaredSource: declaredSource,
    declaredPin: declaredPin,
    scripts: scripts,
    rules: rules,
    dns: dns,
    hosts: hostEntries,
    rewrites: rewrites,
    mitmHosts: mitmHostsList,
    arguments: argumentEntries,
    counts: counts
  };
}

/** One-line summary for list rows: `脚本 2 / 规则 5 / 改写 1 / MITM 3`. */
export function moduleCountsLine(counts: ModuleCounts): string {
  // `dns` / `hosts` are absent on modules stored before those merges existed.
  const dns: number = counts.dns === undefined ? 0 : counts.dns;
  const dnsPart: string = dns > 0 ? ` / DNS ${dns}` : '';
  const hosts: number = counts.hosts === undefined ? 0 : counts.hosts;
  const hostsPart: string = hosts > 0 ? ` / Host ${hosts}` : '';
  const args: number = counts.arguments === undefined ? 0 : counts.arguments;
  const argsPart: string = args > 0 ? ` / 参数 ${args}` : '';
  return `脚本 ${counts.scripts} / 规则 ${counts.rules}${dnsPart}${hostsPart} / 改写 ${counts.rewrites} / MITM ${counts.mitmHosts}${argsPart}`;
}
