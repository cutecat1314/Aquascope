/**
 * Legacy rule migration 鈥?old rule documents 鈫?one synthetic Surge module.
 *
 * The original Aquascope rule pages stored `request_surge.json`, `hosts.json` and
 * `request_plugin.json` next to the capture core. The capture core no longer has
 * an execution plane (the VPN tunnel was removed), so those documents were
 * configurable but inert. This module turns the executable subset into the same
 * module text the mihomo pipeline already understands:
 *
 *   [Rule]   surge rules  鈫?kernel rules (ModuleRules validates / aliases them)
 *   [Host]   hosts.json  鈫?kernel `hosts:` entries (ModuleHosts merges them)
 *   plugins  plugin `module` bodies 鈫?parsed and folded into the same sections
 *
 * Everything here is pure except `collectLegacySources`, whose IO is injected.
 * The returned sources carry a fixed module id so repeated syncs replace the
 * previous pass instead of accumulating rules.
 *
 * Deliberately not migrated (no equivalent in the pinned kernel):
 *   - request_rewrite / request_map / request_crypto / request_breakpoint
 *     (URL-level matching, local bodies, body crypto, request pausing)
 *   - request_block with URL wildcards
 * They are reported in `unsupported` instead of being silently dropped.
 */
import fs from '@ohos.file.fs';
import { ModuleDnsSource } from './ModuleDns';
import { ModuleHostsSource } from './ModuleHosts';
import { ModuleRuleSource } from './ModuleRuleSync';
import { ModuleParseResult, parseModuleText } from './ModulePackage';
import { MitmMapEntry, MitmRuleAdditions } from './MitmHooks';

/** Stable id: one synthetic source, replaced on every sync. */
export const LEGACY_MODULE_ID: string = 'legacy-console';
export const LEGACY_MODULE_NAME: string = 'Aquascope legacy rules';
const LEGACY_MODULE_DESC: string = 'Generated from request_surge.json / hosts.json / request_plugin.json';
const MAX_LEGACY_BYTES: number = 512 * 1024;

export interface LegacyRuleIo {
  readText(path: string): string | null;
}

/** Device adapter; a missing or unreadable file is "no legacy data", not an error. */
export class DeviceLegacyRuleIo implements LegacyRuleIo {
  readText(path: string): string | null {
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      return fs.readTextSync(path);
    } catch (_) {
      return null;
    }
  }
}

interface LegacyDoc {
  enabled?: boolean;
}

export interface LegacySurgeItem {
  enabled?: boolean;
  type?: string;
  value?: string;
  policy?: string;
  noResolve?: boolean;
  no_resolve?: boolean;
}

export interface LegacySurgeDoc extends LegacyDoc {
  list?: LegacySurgeItem[];
}

export interface LegacyHostItem {
  enabled?: boolean;
  host?: string;
  toAddress?: string;
  isFolder?: boolean;
}

export interface LegacyHostsDoc extends LegacyDoc {
  list?: LegacyHostItem[];
}

export interface LegacyPluginItem {
  enabled?: boolean;
  name?: string;
  module?: string;
}

export interface LegacyPluginDoc extends LegacyDoc {
  list?: LegacyPluginItem[];
}

export interface LegacyBlockItem {
  enabled?: boolean;
  url?: string;
  type?: string;
}

export interface LegacyBlockDoc extends LegacyDoc {
  list?: LegacyBlockItem[];
}

export interface LegacyMapItem {
  enabled?: boolean;
  url?: string;
  type?: string;
  itemPath?: string;
}

export interface LegacyMapDoc extends LegacyDoc {
  list?: LegacyMapItem[];
}

export interface LegacyRewriteItem {
  enabled?: boolean;
  url?: string;
  type?: string;
  rewritePath?: string;
}

export interface LegacyRewriteDoc extends LegacyDoc {
  list?: LegacyRewriteItem[];
}

export interface LegacyMapSidecar {
  statusCode?: number;
  status?: number;
  headers?: Object;
  body?: string;
  bodyFile?: string;
  bodyType?: string;
  script?: string;
}

/** Operation fields shared by a sidecar document and its nested `values`. */
export interface LegacyRewriteValues {
  redirectUrl?: string;
  target_url?: string;
  statusCode?: number;
  status_code?: number;
  type?: string;
  op?: string;
  key?: string;
  value?: string;
  queryParam?: string;
  query?: string;
  headers?: Object;
  body?: string;
  bodyFile?: string;
  bodyType?: string;
  method?: string;
  path?: string;
}

/** One inline operation of a sidecar (`items: [...]` in the legacy document). */
export interface LegacyRewriteOp extends LegacyRewriteValues {
  enabled?: boolean;
  values?: LegacyRewriteValues;
}

export interface LegacyRewriteSidecar extends LegacyRewriteValues {
  enabled?: boolean;
  items?: LegacyRewriteOp[];
  values?: LegacyRewriteValues;
}

// ArkTS has no structural typing: a second interface with the same fields is a
// different type, so the translated rules reuse the manifest builder's types
// instead of declaring look-alikes.
export type LegacyMapEntry = MitmMapEntry;

/**
 * URL-level rules migrated from the legacy documents, executed by the proxy.
 * Extends the manifest shape so it can be handed to `buildHookManifest` as is;
 * `rewrites` is the part the caller merges into the manifest's rewrite list.
 */
export interface LegacyMitmAdditions extends MitmRuleAdditions {
  rewrites: string[];
}

export interface LegacySources {
  rule: ModuleRuleSource[];
  dns: ModuleDnsSource[];
  host: ModuleHostsSource[];
}

export interface LegacyReport {
  ok: boolean;
  error: string;
  /** Synthetic module body; empty when no legacy document has executable data. */
  moduleText: string;
  rules: number;
  hosts: number;
  dns: number;
  /** Invalid / disabled entries, with the feature they came from. */
  skipped: string[];
  /** Documents that exist but have no kernel equivalent. */
  unsupported: string[];
  /** URL-level rules the MITM proxy can execute. */
  mitm: LegacyMitmAdditions;
  blocks: number;
  maps: number;
  rewrites: number;
  sources: LegacySources;
}

function emptySources(): LegacySources {
  return { rule: [], dns: [], host: [] };
}

function emptyReport(): LegacyReport {
  return {
    ok: true,
    error: '',
    moduleText: '',
    rules: 0,
    hosts: 0,
    dns: 0,
    skipped: [],
    unsupported: [],
    mitm: { blocks: [], maps: [], rewrites: [] },
    blocks: 0,
    maps: 0,
    rewrites: 0,
    sources: emptySources()
  };
}

export interface LegacySurgeTranslation {
  /** Kernel-spelling rule lines, in source order (catch-all moved to the end). */
  lines: string[];
  skipped: string[];
  unsupported: string[];
}

const SURGE_ONLY_TYPES: string[] = ['URL-REGEX', 'USER-AGENT'];

/** Translates the executable subset of `request_surge.json`. */
export function translateSurgeRules(doc: LegacySurgeDoc | null): LegacySurgeTranslation {
  const lines: string[] = [];
  const skipped: string[] = [];
  const unsupported: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { lines: lines, skipped: skipped, unsupported: unsupported };
  }
  const list: LegacySurgeItem[] = doc.list === undefined ? [] : doc.list;
  let catchAll: string = '';
  for (let i = 0; i < list.length; i++) {
    const item: LegacySurgeItem = list[i];
    if (item.enabled === false) {
      continue;
    }
    const type: string = (item.type === undefined ? '' : item.type).trim().toUpperCase();
    const value: string = (item.value === undefined ? '' : item.value).trim();
    const policy: string = (item.policy === undefined ? '' : item.policy).trim();
    if (type.length === 0) {
      skipped.push('surge：缺少规则类型');
      continue;
    }
    if (policy.length === 0) {
      skipped.push(`surge：${type} 缺少策略`);
      continue;
    }
    if (SURGE_ONLY_TYPES.indexOf(type) >= 0) {
      unsupported.push(`surge：${type} 需要 URL/UA 级匹配，内核不支持`);
      continue;
    }
    if (type === 'FINAL' || type === 'MATCH') {
      catchAll = `MATCH,${policy}`;
      continue;
    }
    if (value.length === 0) {
      skipped.push(`surge：${type} 缺少匹配值`);
      continue;
    }
    const noResolve: boolean = item.noResolve === true || item.no_resolve === true;
    lines.push(`${type},${value},${policy}${noResolve ? ',no-resolve' : ''}`);
  }
  if (catchAll.length > 0) {
    lines.push(catchAll);
  }
  return { lines: lines, skipped: skipped, unsupported: unsupported };
}

export interface LegacyHostsTranslation {
  lines: string[];
  skipped: string[];
}

/** Translates `hosts.json` into `[Host]` lines (`domain = address`). */
export function translateLegacyHosts(doc: LegacyHostsDoc | null): LegacyHostsTranslation {
  const lines: string[] = [];
  const skipped: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { lines: lines, skipped: skipped };
  }
  const list: LegacyHostItem[] = doc.list === undefined ? [] : doc.list;
  for (let i = 0; i < list.length; i++) {
    const item: LegacyHostItem = list[i];
    if (item.enabled === false || item.isFolder === true) {
      continue;
    }
    const host: string = (item.host === undefined ? '' : item.host).trim().toLowerCase();
    const address: string = (item.toAddress === undefined ? '' : item.toAddress).trim();
    if (host.length === 0 || address.length === 0) {
      skipped.push('hosts：缺少域名或地址');
      continue;
    }
    if (address.indexOf('server:') >= 0 || address.indexOf('policy:') >= 0) {
      skipped.push(`hosts：${host} 使用 server:/policy: 路由，[Host] 不支持`);
      continue;
    }
    lines.push(`${host} = ${address}`);
  }
  return { lines: lines, skipped: skipped };
}

export interface LegacyPluginTranslation {
  rules: string[];
  hosts: string[];
  dns: string[];
  skipped: string[];
}

/** Folds enabled plugin `module` bodies into the synthetic module. */
export function translateLegacyPlugins(doc: LegacyPluginDoc | null): LegacyPluginTranslation {
  const rules: string[] = [];
  const hosts: string[] = [];
  const dns: string[] = [];
  const skipped: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { rules: rules, hosts: hosts, dns: dns, skipped: skipped };
  }
  const list: LegacyPluginItem[] = doc.list === undefined ? [] : doc.list;
  for (let i = 0; i < list.length; i++) {
    const item: LegacyPluginItem = list[i];
    if (item.enabled === false) {
      continue;
    }
    const name: string = (item.name === undefined ? '' : item.name).trim();
    const body: string = item.module === undefined ? '' : item.module;
    if (body.trim().length === 0) {
      skipped.push(`plugin：${name.length > 0 ? name : '未命名'} 没有模块正文`);
      continue;
    }
    if (body.length > MAX_LEGACY_BYTES) {
      skipped.push(`plugin：${name} 超过 ${MAX_LEGACY_BYTES} 字节上限`);
      continue;
    }
    const parsed: ModuleParseResult = parseModuleText(body);
    if (!parsed.ok) {
      skipped.push(`plugin：${name} 解析失败（${parsed.error}）`);
      continue;
    }
    for (let j = 0; j < parsed.rules.length; j++) {
      rules.push(parsed.rules[j]);
    }
    for (let j = 0; j < parsed.hosts.length; j++) {
      hosts.push(parsed.hosts[j]);
    }
    for (let j = 0; j < parsed.dns.length; j++) {
      dns.push(parsed.dns[j]);
    }
  }
  return { rules: rules, hosts: hosts, dns: dns, skipped: skipped };
}

/** Legacy wildcard (host/path glob) to an anchored regex; `?` stays literal. */
export function legacyUrlPattern(url: string): string {
  const trimmed: string = url.trim();
  if (trimmed.startsWith('^')) {
    return trimmed;
  }
  let out: string = '^';
  for (let i = 0; i < trimmed.length; i++) {
    const ch: string = trimmed.charAt(i);
    if (ch === '*') {
      out += '.*';
    } else if ('\\.^$|()[]{}+?'.indexOf(ch) >= 0) {
      out += '\\' + ch;
    } else {
      out += ch;
    }
  }
  return out + '$';
}

export interface LegacyBlockTranslation {
  patterns: string[];
  skipped: string[];
  unsupported: string[];
}

/** `request_block.json` 鈫?URL-level block patterns. Response blocking has no hook. */
export function translateLegacyBlocks(doc: LegacyBlockDoc | null): LegacyBlockTranslation {
  const patterns: string[] = [];
  const skipped: string[] = [];
  const unsupported: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { patterns: patterns, skipped: skipped, unsupported: unsupported };
  }
  const list: LegacyBlockItem[] = doc.list === undefined ? [] : doc.list;
  for (let i = 0; i < list.length; i++) {
    const item: LegacyBlockItem = list[i];
    if (item.enabled === false) {
      continue;
    }
    const url: string = (item.url === undefined ? '' : item.url).trim();
    if (url.length === 0) {
      skipped.push('block：缺少 URL');
      continue;
    }
    if ((item.type === undefined ? '' : item.type) === 'blockResponse') {
      unsupported.push('block：响应屏蔽未迁移（代理只有请求阶段）');
      continue;
    }
    patterns.push(legacyUrlPattern(url));
  }
  return { patterns: patterns, skipped: skipped, unsupported: unsupported };
}

export interface LegacyMapTranslation {
  entries: LegacyMapEntry[];
  skipped: string[];
}

/** `request_map.json` + sidecar 鈫?Map Local entries with an inline body. */
export function translateLegacyMaps(doc: LegacyMapDoc | null, io: LegacyRuleIo,
  filesDir: string): LegacyMapTranslation {
  const entries: LegacyMapEntry[] = [];
  const skipped: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { entries: entries, skipped: skipped };
  }
  const list: LegacyMapItem[] = doc.list === undefined ? [] : doc.list;
  for (let i = 0; i < list.length; i++) {
    const item: LegacyMapItem = list[i];
    if (item.enabled === false) {
      continue;
    }
    const url: string = (item.url === undefined ? '' : item.url).trim();
    if (url.length === 0) {
      skipped.push('map：缺少 URL');
      continue;
    }
    const relative: string = (item.itemPath === undefined ? '' : item.itemPath).replace(/^\/+/, '');
    if (relative.length === 0) {
      skipped.push(`map：${url} 缺少 itemPath`);
      continue;
    }
    const raw: Object | null = readJson(io, `${filesDir}/${relative}`, skipped);
    if (raw === null) {
      skipped.push(`map：${url} 的本地响应文件不可读`);
      continue;
    }
    const sidecar: LegacyMapSidecar = raw as LegacyMapSidecar;
    if (sidecar.script !== undefined && sidecar.script.length > 0) {
      skipped.push(`map：${url} 使用脚本响应，需脚本运行时`);
      continue;
    }
    let body: string = sidecar.body === undefined ? '' : sidecar.body;
    if (body.length === 0 && sidecar.bodyFile !== undefined && sidecar.bodyFile.length > 0) {
      const file: string = sidecar.bodyFile.startsWith('/') ? sidecar.bodyFile :
        `${filesDir}/${sidecar.bodyFile}`;
      const text: string | null = io.readText(file);
      if (text === null) {
        skipped.push(`map：${url} 的 bodyFile 不可读`);
        continue;
      }
      body = text;
    }
    const status: number = sidecar.statusCode === undefined ?
      (sidecar.status === undefined ? 200 : sidecar.status) : sidecar.statusCode;
    const headersJson: string = sidecar.headers === undefined ? '' : JSON.stringify(sidecar.headers);
    entries.push({ pattern: legacyUrlPattern(url), status: status, headersJson: headersJson, body: body });
  }
  return { entries: entries, skipped: skipped };
}

/**
 * Names the unimplemented operation category of a legacy rewrite sidecar. The
 * proxy executes URL Rewrite lines (redirect / URL replace) only; header, body
 * and query operations are reported one by one instead of being dropped.
 */
function legacyRewriteOpCategory(op: string, values: LegacyRewriteValues): string {
  const name: string = op.trim();
  if (name === 'replaceRequestHeader' || name === 'replaceResponseHeader' ||
    name === 'addHeader' || name === 'removeHeader' || name === 'updateHeader') {
    return `头部操作（${name}）`;
  }
  if (name === 'replaceRequestBody' || name === 'replaceResponseBody' || name === 'updateBody') {
    return `正文操作（${name}）`;
  }
  if (name === 'addQueryParam' || name === 'removeQueryParam' || name === 'updateQueryParam') {
    return `查询参数操作（${name}）`;
  }
  if (name === 'replaceRequestLine' || name === 'replaceResponseStatus') {
    return `请求行/响应状态操作（${name}）`;
  }
  if (values.headers !== undefined) {
    return `头部操作（${name.length > 0 ? name : 'headers'}）`;
  }
  if (values.body !== undefined || values.bodyFile !== undefined) {
    return `正文操作（${name.length > 0 ? name : 'body'}）`;
  }
  if (values.queryParam !== undefined || values.query !== undefined) {
    return `查询参数操作（${name.length > 0 ? name : 'query'}）`;
  }
  return `头部/正文/查询参数操作（${name.length > 0 ? name : 'op'}）`;
}

function legacyRewriteUnsupportedOps(sidecar: LegacyRewriteSidecar, values: LegacyRewriteValues,
  item: LegacyRewriteItem): string[] {
  const out: string[] = [];
  const items: LegacyRewriteOp[] | undefined = sidecar.items;
  if (items !== undefined && items.length > 0) {
    for (let i = 0; i < items.length; i++) {
      const entry: LegacyRewriteOp = items[i];
      if (entry.enabled === false) {
        continue;
      }
      const op: string = entry.type !== undefined ? entry.type :
        (entry.op !== undefined ? entry.op : '');
      const entryValues: LegacyRewriteValues = entry.values === undefined ?
        (entry as LegacyRewriteValues) : entry.values;
      out.push(legacyRewriteOpCategory(op, entryValues));
    }
  }
  if (out.length > 0) {
    return out;
  }
  const op: string = values.type !== undefined ? values.type :
    (values.op !== undefined ? values.op :
      (sidecar.type !== undefined ? sidecar.type :
        (sidecar.op !== undefined ? sidecar.op : (item.type === undefined ? '' : item.type))));
  out.push(legacyRewriteOpCategory(op, values));
  return out;
}

export interface LegacyRewriteTranslation {
  lines: string[];
  skipped: string[];
  unsupported: string[];
}

/** `request_rewrite.json` + sidecar 鈫?`[URL Rewrite]` lines (redirect / URL replace). */
export function translateLegacyRewrites(doc: LegacyRewriteDoc | null, io: LegacyRuleIo,
  filesDir: string): LegacyRewriteTranslation {
  const lines: string[] = [];
  const skipped: string[] = [];
  const unsupported: string[] = [];
  if (doc === null || doc.enabled !== true) {
    return { lines: lines, skipped: skipped, unsupported: unsupported };
  }
  const list: LegacyRewriteItem[] = doc.list === undefined ? [] : doc.list;
  for (let i = 0; i < list.length; i++) {
    const item: LegacyRewriteItem = list[i];
    if (item.enabled === false) {
      continue;
    }
    const url: string = (item.url === undefined ? '' : item.url).trim();
    const relative: string = (item.rewritePath === undefined ? '' : item.rewritePath)
      .replace(/^\/+/, '');
    if (url.length === 0) {
      skipped.push('rewrite：缺少 URL');
      continue;
    }
    if (relative.length === 0) {
      skipped.push(`rewrite：${url} 缺少 rewritePath`);
      continue;
    }
    const raw: Object | null = readJson(io, `${filesDir}/.aquascope/${relative}`, skipped);
    if (raw === null) {
      skipped.push(`rewrite：${url} 的改写文件不可读`);
      continue;
    }
    const sidecar: LegacyRewriteSidecar = raw as LegacyRewriteSidecar;
    const values: LegacyRewriteValues = sidecar.values === undefined ?
      (sidecar as LegacyRewriteValues) : sidecar.values;
    let target: string = values.redirectUrl === undefined ? '' : values.redirectUrl;
    if (target.length === 0 && values.target_url !== undefined) {
      target = values.target_url;
    }
    if (target.length === 0) {
      const ops: string[] = legacyRewriteUnsupportedOps(sidecar, values, item);
      for (let j = 0; j < ops.length; j++) {
        unsupported.push(`rewrite：${url} 的${ops[j]}未迁移`);
      }
      continue;
    }
    const kind: string = values.type === undefined ?
      (sidecar.type === undefined ? (item.type === undefined ? '' : item.type) : sidecar.type) :
      values.type;
    let status: number = values.statusCode === undefined ?
      (values.status_code === undefined ? 0 : values.status_code) : values.statusCode;
    if (status === 0 && kind === 'redirect') {
      status = 302;
    }
    if (status !== 0 && (status < 300 || status > 399)) {
      unsupported.push(`rewrite：${url} 的目标状态 ${status} 不是 3xx`);
      continue;
    }
    const line: string = `${legacyUrlPattern(url)} ${target}${status > 0 ? ' ' + status : ''}`;
    lines.push(line);
  }
  return { lines: lines, skipped: skipped, unsupported: unsupported };
}

/** Builds one Surge module body from the translated sections. */
export function buildLegacyModuleText(rules: string[], hosts: string[], dns: string[]): string {
  if (rules.length === 0 && hosts.length === 0 && dns.length === 0) {
    return '';
  }
  const lines: string[] = [`#!name=${LEGACY_MODULE_NAME}`, `#!desc=${LEGACY_MODULE_DESC}`];
  if (rules.length > 0) {
    lines.push('[Rule]');
    for (let i = 0; i < rules.length; i++) {
      lines.push(rules[i]);
    }
  }
  if (hosts.length > 0) {
    lines.push('[Host]');
    for (let i = 0; i < hosts.length; i++) {
      lines.push(hosts[i]);
    }
  }
  if (dns.length > 0) {
    lines.push('[DNS]');
    for (let i = 0; i < dns.length; i++) {
      lines.push(dns[i]);
    }
  }
  return lines.join('\n') + '\n';
}

/** Parses the synthetic body into the three source lists used by the pipeline. */
export function legacySourcesFromText(text: string): LegacyReport {
  const report: LegacyReport = emptyReport();
  report.moduleText = text;
  if (text.length === 0) {
    return report;
  }
  const parsed: ModuleParseResult = parseModuleText(text);
  if (!parsed.ok) {
    report.ok = false;
    report.error = parsed.error;
    return report;
  }
  report.rules = parsed.rules.length;
  report.hosts = parsed.hosts.length;
  report.dns = parsed.dns.length;
  report.sources = {
    rule: [{ moduleId: LEGACY_MODULE_ID, enabled: true, raw: text }],
    dns: [{ moduleId: LEGACY_MODULE_ID, enabled: true, lines: parsed.dns }],
    host: [{ moduleId: LEGACY_MODULE_ID, enabled: true, lines: parsed.hosts }]
  };
  return report;
}

function readJson(io: LegacyRuleIo, path: string, skipped: string[]): Object | null {
  const text: string | null = io.readText(path);
  if (text === null || text.trim().length === 0) {
    return null;
  }
  try {
    return JSON.parse(text) as Object;
  } catch (_) {
    skipped.push(`legacy：${path} 不是合法 JSON`);
    return null;
  }
}

function countEnabled(text: string | null): number {
  if (text === null || text.trim().length === 0) {
    return 0;
  }
  try {
    const doc: Object = JSON.parse(text) as Object;
    if ((doc as LegacyDoc).enabled === false) {
      return 0;
    }
    const list = (doc as LegacySurgeDoc).list;
    if (list === undefined) {
      return 0;
    }
    let count: number = 0;
    for (let i = 0; i < list.length; i++) {
      if (list[i].enabled !== false) {
        count++;
      }
    }
    return count;
  } catch (_) {
    return -1;
  }
}

/**
 * Reads the legacy documents under `<filesDir>` and returns the synthetic module
 * sources. Never throws: an unreadable or malformed document is reported and the
 * VPN start keeps going with the rules it already has.
 */
export function collectLegacySources(io: LegacyRuleIo, filesDir: string): LegacyReport {
  const skipped: string[] = [];
  const unsupported: string[] = [];
  let surge: LegacySurgeDoc | null = null;
  let hosts: LegacyHostsDoc | null = null;
  let plugins: LegacyPluginDoc | null = null;
  let blocks: LegacyBlockDoc | null = null;
  let maps: LegacyMapDoc | null = null;
  let rewrites: LegacyRewriteDoc | null = null;
  try {
    const surgeRaw = readJson(io, `${filesDir}/request_surge.json`, skipped);
    if (surgeRaw !== null) {
      surge = surgeRaw as LegacySurgeDoc;
    }
    const hostsRaw = readJson(io, `${filesDir}/hosts.json`, skipped);
    if (hostsRaw !== null) {
      hosts = hostsRaw as LegacyHostsDoc;
    }
    const pluginsRaw = readJson(io, `${filesDir}/request_plugin.json`, skipped);
    if (pluginsRaw !== null) {
      plugins = pluginsRaw as LegacyPluginDoc;
    }
    const blocksRaw = readJson(io, `${filesDir}/request_block.json`, skipped);
    if (blocksRaw !== null) {
      blocks = blocksRaw as LegacyBlockDoc;
    }
    const mapsRaw = readJson(io, `${filesDir}/request_map.json`, skipped);
    if (mapsRaw !== null) {
      maps = mapsRaw as LegacyMapDoc;
    }
    const rewritesRaw = readJson(io, `${filesDir}/.aquascope/request_rewrite.json`, skipped);
    if (rewritesRaw !== null) {
      rewrites = rewritesRaw as LegacyRewriteDoc;
    }
  } catch (error) {
    const failed: LegacyReport = emptyReport();
    failed.ok = false;
    failed.error = (error as Error).message;
    return failed;
  }

  const surgeTranslation: LegacySurgeTranslation = translateSurgeRules(surge);
  const hostTranslation: LegacyHostsTranslation = translateLegacyHosts(hosts);
  const pluginTranslation: LegacyPluginTranslation = translateLegacyPlugins(plugins);
  for (let i = 0; i < surgeTranslation.skipped.length; i++) {
    skipped.push(surgeTranslation.skipped[i]);
  }
  for (let i = 0; i < surgeTranslation.unsupported.length; i++) {
    unsupported.push(surgeTranslation.unsupported[i]);
  }
  for (let i = 0; i < hostTranslation.skipped.length; i++) {
    skipped.push(hostTranslation.skipped[i]);
  }
  for (let i = 0; i < pluginTranslation.skipped.length; i++) {
    skipped.push(pluginTranslation.skipped[i]);
  }

  const rules: string[] = surgeTranslation.lines.slice();
  for (let i = 0; i < pluginTranslation.rules.length; i++) {
    rules.push(pluginTranslation.rules[i]);
  }
  const hostsLines: string[] = hostTranslation.lines.slice();
  for (let i = 0; i < pluginTranslation.hosts.length; i++) {
    hostsLines.push(pluginTranslation.hosts[i]);
  }

  const text: string = buildLegacyModuleText(rules, hostsLines, pluginTranslation.dns);
  const report: LegacyReport = legacySourcesFromText(text);
  report.skipped = skipped;
  report.unsupported = unsupported;

  const blockTranslation: LegacyBlockTranslation = translateLegacyBlocks(blocks);
  const mapTranslation: LegacyMapTranslation = translateLegacyMaps(maps, io, filesDir);
  const rewriteTranslation: LegacyRewriteTranslation = translateLegacyRewrites(rewrites, io, filesDir);
  report.mitm = {
    blocks: blockTranslation.patterns,
    maps: mapTranslation.entries,
    rewrites: rewriteTranslation.lines
  };
  report.blocks = blockTranslation.patterns.length;
  report.maps = mapTranslation.entries.length;
  report.rewrites = rewriteTranslation.lines.length;
  const mergeTranslation = (from: string[], into: string[]): void => {
    for (let i = 0; i < from.length; i++) {
      into.push(from[i]);
    }
  };
  mergeTranslation(blockTranslation.skipped, report.skipped);
  mergeTranslation(blockTranslation.unsupported, report.unsupported);
  mergeTranslation(mapTranslation.skipped, report.skipped);
  mergeTranslation(rewriteTranslation.skipped, report.skipped);
  mergeTranslation(rewriteTranslation.unsupported, report.unsupported);

  // Documents with no kernel equivalent are reported with their enabled counts.
  const inert: string[] = ['request_breakpoint.json', 'request_crypto.json'];
  const reasons: string[] = ['断点（需请求挂起）', '正文加解密（需脚本）'];
  for (let i = 0; i < inert.length; i++) {
    const count: number = countEnabled(io.readText(`${filesDir}/${inert[i]}`));
    if (count < 0) {
      report.skipped.push(`legacy：${inert[i]} 不是合法 JSON`);
      continue;
    }
    if (count > 0) {
      report.unsupported.push(`${inert[i]}：${count} 条未迁移（${reasons[i]}）`);
    }
  }
  return report;
}
