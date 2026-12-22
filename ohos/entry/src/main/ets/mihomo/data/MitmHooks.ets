/**
 * Script-hook snapshot for the MITM proxy.
 *
 * The proxy (mihomo/mitm) runs the same goja engine as the app and reads its
 * scripts from `<filesDir>/mihomo/mitm/scripts/manifest.json`. This module
 * turns the app's Surge-style declarations into that snapshot: only
 * `http-request` / `http-response` rules are included (cron stays in-app), each
 * `script-path` is read from the kernel home, and a missing/unreadable script
 * is reported instead of silently dropping the hook.
 *
 * Declarations are persisted in `mihomo.scripts` so the VPN ability can build
 * the same snapshot without the scripts page being open.
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import fs from '@ohos.file.fs';
import { parseScriptConfig } from '../script/ScriptDecl';
import {
  ScriptIo,
  ScriptCacheIo,
  DeviceScriptIo,
  isRemoteScriptPath,
  prefetchRemoteScripts,
  remoteScriptCachePath,
  resolveScriptPath
} from '../script/ScriptRun';
import { DeviceScriptFetcher } from '../script/ScriptRemote';
import { ModuleIo, StoredModule, loadModules, moduleDir } from './ModuleStore';
import { parseModuleText } from './ModulePackage';
import {
  ArgumentIo,
  argumentStorePath,
  loadArgumentValues,
  normalizeArgumentValues,
  validateArgumentMap
} from './ModuleArguments';
import { ScriptRule } from '../script/ScriptDecl';
import { ManifestBodyRewrite, ManifestHeaderRewrite } from './MitmRewriteStore';

export const SCRIPT_PREF_STORE: string = 'mihomo.scripts';
const KEY_DECLARATIONS: string = 'script.declarations';
export const MANIFEST_SUBDIR: string = 'mihomo/mitm/scripts';
export const MANIFEST_FILE: string = 'manifest.json';
export const MANIFEST_MAX_SCRIPTS: number = 32;
export const MANIFEST_MAX_SCRIPT_BYTES: number = 16 * 1024;

interface HookEntry {
  name: string;
  phase: string;
  code: string;
  requiresBody: boolean;
  /** Effective `$argument` for a module script; absent for user declarations. */
  argument?: Record<string, string>;
}

export interface HookSnapshot {
  ok: boolean;
  json: string;
  scripts: number;
  error: string;
}

/** Enabled-module declarations that the MITM proxy can execute. */
export interface ModuleAdditions {
  rewrites: string[];
  hosts: string[];
  declarations: string;
  /** Effective `$argument` values per module script-path (declared keys only). */
  scriptArguments: Record<string, Record<string, string>>;
}

/** Map Local entry; headers stay JSON text so ArkTS never builds a dynamic object. */
export interface MitmMapEntry {
  pattern: string;
  status: number;
  headersJson: string;
  body: string;
}

/** URL-level rules migrated from the legacy documents, executed by the proxy. */
export interface MitmRuleAdditions {
  blocks: string[];
  maps: MitmMapEntry[];
}

/** User-defined declarative header/body rewrites compiled from MitmRewriteStore. */
export interface MitmDeclarativeAdditions {
  headerRewrites: ManifestHeaderRewrite[];
  bodyRewrites: ManifestBodyRewrite[];
}

interface HookManifestBase {
  scripts: HookEntry[];
  rewrites: string[];
  blocks: string[];
  maps: MitmMapEntry[];
}

interface HookManifestWithDeclarative extends HookManifestBase {
  headerRewrites: ManifestHeaderRewrite[];
  bodyRewrites: ManifestBodyRewrite[];
}

/** Pure builder: declaration text + injected reader -> manifest JSON. */
export function buildHookManifest(
  declarations: string,
  filesDir: string,
  io: ScriptIo,
  rewrites: string[],
  scriptArguments?: Record<string, Record<string, string>>,
  rules?: MitmRuleAdditions | null,
  declarative?: MitmDeclarativeAdditions | null
): HookSnapshot {
  const parsed = parseScriptConfig(declarations);
  if (!parsed.ok) {
    return { ok: false, json: '', scripts: 0, error: parsed.error };
  }
  const entries: HookEntry[] = [];
  const errors: string[] = [];
  for (const rule of parsed.rules) {
    if (rule.kind !== 'http-request' && rule.kind !== 'http-response') {
      continue;
    }
    if (entries.length >= MANIFEST_MAX_SCRIPTS) {
      errors.push(`脚本数量超过 ${MANIFEST_MAX_SCRIPTS} 个上限`);
      break;
    }
    const remote = isRemoteScriptPath(rule.scriptPath);
    const path = remote ? remoteScriptCachePath(filesDir, rule.scriptPath) : resolveScriptPath(filesDir, rule.scriptPath);
    if (path.length === 0) {
      errors.push(`${rule.scriptPath}：不支持的 script-path`);
      continue;
    }
    const read = io.readText(path);
    if (!read.ok) {
      errors.push(`${rule.scriptPath}：${remote ? '远程脚本未下载成功' : read.reason}`);
      continue;
    }
    if (read.text.length > MANIFEST_MAX_SCRIPT_BYTES) {
      errors.push(`${rule.scriptPath}：超过 ${MANIFEST_MAX_SCRIPT_BYTES} 字节`);
      continue;
    }
    const entry: HookEntry = {
      name: rule.scriptPath,
      phase: rule.kind === 'http-request' ? 'request' : 'response',
      code: read.text,
      requiresBody: rule.requiresBody
    };
    const argument: Record<string, string> | undefined =
      scriptArguments === undefined ? undefined : scriptArguments[rule.scriptPath];
    if (argument !== undefined) {
      const reason: string = validateArgumentMap(argument);
      if (reason.length > 0) {
        errors.push(`${rule.scriptPath}：${reason}`);
        continue;
      }
      entry.argument = argument;
    }
    entries.push(entry);
  }
  const blocks: string[] = rules === undefined || rules === null ? [] : rules.blocks;
  const maps: MitmMapEntry[] = rules === undefined || rules === null ? [] : rules.maps;
  const headerRewrites: ManifestHeaderRewrite[] =
    declarative === undefined || declarative === null ? [] : declarative.headerRewrites;
  const bodyRewrites: ManifestBodyRewrite[] =
    declarative === undefined || declarative === null ? [] : declarative.bodyRewrites;
  let json: string;
  if (headerRewrites.length > 0 || bodyRewrites.length > 0) {
    const doc: HookManifestWithDeclarative = {
      scripts: entries,
      rewrites: rewrites,
      blocks: blocks,
      maps: maps,
      headerRewrites: headerRewrites,
      bodyRewrites: bodyRewrites
    };
    json = JSON.stringify(doc);
  } else {
    const doc: HookManifestBase = {
      scripts: entries,
      rewrites: rewrites,
      blocks: blocks,
      maps: maps
    };
    json = JSON.stringify(doc);
  }
  return { ok: errors.length === 0, json: json, scripts: entries.length, error: errors.join('; ') };
}

/** Writes the snapshot unless it is empty; returns the manifest path. */
export function writeHookManifest(filesDir: string, json: string): string {
  const dir = `${filesDir}/${MANIFEST_SUBDIR}`;
  const file = `${dir}/${MANIFEST_FILE}`;
  try {
    fs.mkdirSync(dir, true);
  } catch (err) {
    // Already exists or cannot be created; the write below reports the failure.
  }
  try {
    const handle = fs.openSync(file, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, json);
    } finally {
      fs.closeSync(handle);
    }
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
  return file;
}

/** Convenience for callers that only have a context. */
export function buildAndWriteHookManifest(
  context: common.Context,
  declarations: string,
  rewrites: string[],
  scriptArguments?: Record<string, Record<string, string>>,
  rules?: MitmRuleAdditions | null,
  declarative?: MitmDeclarativeAdditions | null
): HookSnapshot {
  const snapshot = buildHookManifest(declarations, context.filesDir, new DeviceScriptIo(), rewrites,
    scriptArguments, rules, declarative);
  if (snapshot.ok) {
    writeHookManifest(context.filesDir, snapshot.json);
  }
  return snapshot;
}

/**
 * 异步版本：HTTP 钩子声明里的远程 script-path 先下载到缓存（失败则回退缓存），
 * 再按同步的 buildHookManifest 生成快照。下载失败的条目会作为错误出现在快照里。
 */
export async function buildAndWriteHookManifestAsync(
  context: common.Context,
  declarations: string,
  rewrites: string[],
  scriptArguments?: Record<string, Record<string, string>>,
  rules?: MitmRuleAdditions | null,
  declarative?: MitmDeclarativeAdditions | null
): Promise<HookSnapshot> {
  const parsed = parseScriptConfig(declarations);
  if (!parsed.ok) {
    return { ok: false, json: '', scripts: 0, error: parsed.error };
  }
  const io: ScriptCacheIo = new DeviceScriptIo();
  const remotePaths: string[] = [];
  for (const rule of parsed.rules) {
    if ((rule.kind === 'http-request' || rule.kind === 'http-response') && isRemoteScriptPath(rule.scriptPath)) {
      remotePaths.push(rule.scriptPath);
    }
  }
  await prefetchRemoteScripts(io, context.filesDir, remotePaths, new DeviceScriptFetcher());
  const snapshot = buildHookManifest(declarations, context.filesDir, io, rewrites,
    scriptArguments, rules, declarative);
  if (snapshot.ok) {
    writeHookManifest(context.filesDir, snapshot.json);
  }
  return snapshot;
}

/** One downloaded module script as a declaration with a local script-path. */
export function moduleScriptDeclaration(rule: ScriptRule, relative: string): string {
  // `enable=false` must survive the round trip, otherwise a disabled module line
  // would be re-enabled as soon as the additions are rebuilt.
  const disabled = rule.enabled === false ? ' enable=false' : '';
  if (rule.kind === 'cron') {
    return `cron "${rule.cron}" script-path=${relative}${disabled}`;
  }
  if (rule.kind === 'event') {
    return `event ${rule.eventName} script-path=${relative}${disabled}`;
  }
  if (rule.kind === 'generic') {
    return `generic script-path=${relative}${disabled}`;
  }
  const requiresBody = rule.requiresBody ? ' requires-body=1' : '';
  const maxSize = rule.maxSize > 0 ? ` max-size=${rule.maxSize}` : '';
  return `${rule.kind} ${rule.urlPattern} script-path=${relative}${requiresBody}${maxSize}${disabled}`;
}

/**
 * Pure builder: enabled modules + script-file existence probe -> additions.
 * Hooks (`http-request`/`http-response`) feed the MITM manifest; task kinds
 * (`cron`/`event`/`generic`) feed the script page scheduler.
 */
export function collectModuleAdditions(
  modules: StoredModule[],
  hasScript: (relative: string) => boolean,
  argumentValues?: (id: string) => Record<string, string>
): ModuleAdditions {
  const additions: ModuleAdditions = { rewrites: [], hosts: [], declarations: '', scriptArguments: {} };
  const declarationLines: string[] = [];
  for (const module of modules) {
    if (!module.enabled) {
      continue;
    }
    const parsed = parseModuleText(module.raw);
    if (!parsed.ok) {
      continue;
    }
    for (const line of parsed.rewrites) {
      if (additions.rewrites.indexOf(line) < 0) {
        additions.rewrites.push(line);
      }
    }
    for (const host of parsed.mitmHosts) {
      if (additions.hosts.indexOf(host) < 0) {
        additions.hosts.push(host);
      }
    }
    let values: Record<string, string> | null = null;
    if (parsed.arguments.length > 0) {
      const stored: Record<string, string> = argumentValues === undefined ? {} : argumentValues(module.id);
      values = normalizeArgumentValues(parsed.arguments, stored).values;
    }
    for (let i = 0; i < parsed.scripts.length; i++) {
      const rule: ScriptRule = parsed.scripts[i];
      const relative = `modules/${module.id}/scripts/script-${i}.js`;
      if (!hasScript(relative)) {
        continue;
      }
      const line = moduleScriptDeclaration(rule, relative);
      if (declarationLines.indexOf(line) < 0) {
        declarationLines.push(line);
      }
      if (values !== null) {
        additions.scriptArguments[relative] = values;
      }
    }
  }
  additions.declarations = declarationLines.join('\n');
  return additions;
}

/** Reads enabled module packages and extracts URL Rewrite + [MITM] hostnames + script declarations. */
export function loadEnabledModuleAdditions(context: common.Context): ModuleAdditions {
  try {
    const io = new ReadOnlyModuleIo();
    const modules = loadModules(io, moduleDir(context.filesDir));
    return collectModuleAdditions(modules, (relative: string): boolean => {
      try {
        return fs.accessSync(`${context.filesDir}/mihomo/${relative}`);
      } catch (err) {
        return false;
      }
    }, (id: string): Record<string, string> => {
      return loadArgumentValues(new DeviceArgumentIo(), argumentStorePath(context.filesDir, id));
    });
  } catch (err) {
    // A broken module store must not block capture; the caller sees an empty set.
    return { rewrites: [], hosts: [], declarations: '', scriptArguments: {} };
  }
}

/** Joins user declarations with module-derived ones; empty lines are dropped. */
export function mergeHookDeclarations(base: string, extra: string): string {
  return [base.trim(), extra.trim()].filter((part) => part.length > 0).join('\n');
}

class ReadOnlyModuleIo implements ModuleIo {
  readText(path: string): string | null {
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      return fs.readTextSync(path);
    } catch (err) {
      return null;
    }
  }

  writeText(path: string, text: string): void {
    // Read-only: the module store is owned by the modules page.
  }

  remove(path: string): void {
    // Read-only.
  }
}

/** Read-only view of a module's stored `[Argument]` values. */
class DeviceArgumentIo implements ArgumentIo {
  readText(path: string): string | null {
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      return fs.readTextSync(path);
    } catch (err) {
      return null;
    }
  }

  writeText(path: string, text: string): void {
    // Read-only: the modules page owns the argument store.
  }
}

export async function loadScriptDeclarations(context: common.Context): Promise<string> {
  try {
    const store = await preferences.getPreferences(context, SCRIPT_PREF_STORE);
    const raw = await store.get(KEY_DECLARATIONS, '');
    return String(raw);
  } catch (err) {
    return '';
  }
}

export async function saveScriptDeclarations(context: common.Context, declarations: string): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, SCRIPT_PREF_STORE);
    await store.put(KEY_DECLARATIONS, declarations);
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}
