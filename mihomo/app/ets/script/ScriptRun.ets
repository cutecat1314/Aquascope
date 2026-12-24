/**
 * P4 脚本执行：把 Surge cron/声明规则接到内核 goja 引擎（NAPI `scriptExec`）。
 *
 * 设计边界：
 * - 引擎在固定内核 v1.19.35 的 bridge 子模块里（`script/engine.go`），NAPI 只暴露
 *   `scriptExec(string): string`；本文件是 ArkTS 侧的输入构造与结果解析。
 * - `$persistentStore` 由 ArkTS 侧持久化（preferences），以 `store` 字段传入、
 *   `storeUpdates` 字段回传；引擎侧 MemHost 只做内存映射，不直接触碰设备存储。
 * - `$httpClient` 在试跑通道保持禁用（NopHost 语义）：未接 MITM 前不产生流量。
 * - script-path 支持本地文件与远程 URL。远程 URL 必须先经 `stageRemoteScript`
 *   下载到应用私有缓存（只接受 https://，带体积上限；下载失败时回退到已缓存副本），
 *   再由同步的 `runScript` 执行；`runScript` 本身仍只处理本地路径。
 */
import entry from 'libentry.so';
import { kernelHomeDir } from '../data/ConfigFiles';
import fs from '@ohos.file.fs';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export interface ScriptIoResult {
  ok: boolean;
  text: string;
  reason: string;
}

/** 同步文件读取抽象，便于主机测试注入内存实现。 */
export interface ScriptIo {
  readText(path: string): ScriptIoResult;
}

export interface ScriptOutcome {
  kind: string;
  error: string;
  logs: string[];
  storeUpdates: Map<string, string>;
}

export interface ScriptRunResult {
  ok: boolean;
  outcome: ScriptOutcome;
}

/** 执行器抽象：默认走 NAPI，主机测试注入假实现。 */
export interface ScriptExecResult {
  ok: boolean;
  value?: string;
  error: string;
}

export type ScriptExecutor = (input: string) => ScriptExecResult;

const STORE_PREF = 'mihomo_script_store';
const STORE_KEY = 'kv';

function emptyOutcome(): ScriptOutcome {
  return {
    kind: '',
    error: '',
    logs: [],
    storeUpdates: new Map<string, string>()
  };
}

/** 把 KV 映射写成 JSON 对象文本（ArkTS 不支持索引签名，手工拼）。 */
export function storeToObjectJson(store: Map<string, string>): string {
  const parts: string[] = [];
  store.forEach((value: string, key: string) => {
    parts.push(`${JSON.stringify(key)}:${JSON.stringify(value)}`);
  });
  return `{${parts.join(',')}}`;
}

/** 解析 preferences 里保存的 KV JSON；坏数据回落为空表。 */
export function parseStoreJson(raw: string): Map<string, string> {
  const store = new Map<string, string>();
  if (raw.trim().length === 0) {
    return store;
  }
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(raw) as Record<string, Object>;
  } catch (err) {
    return store;
  }
  for (const key of Object.keys(parsed)) {
    const value = parsed[key];
    if (value !== null && value !== undefined) {
      store.set(key, String(value));
    }
  }
  return store;
}

/** 合并 $persistentStore 写入并返回新的 JSON 文本。 */
export function mergeStoreJson(currentJson: string, updates: Map<string, string>): string {
  const store = parseStoreJson(currentJson);
  updates.forEach((value: string, key: string) => {
    store.set(key, value);
  });
  return storeToObjectJson(store);
}

/** 引擎 host 访问 external-controller 所需的最小凭据（0 表示不启用 $httpClient）。 */
export interface ControllerAccess {
  port: number;
  secret: string;
}

export function buildScriptInput(type: string, scriptName: string, scriptText: string, store: Map<string, string>,
  controller?: ControllerAccess, event?: Map<string, string>, argument?: Map<string, string>): string {
  const base = `{"type":${JSON.stringify(type)},"scriptName":${JSON.stringify(scriptName)},` +
    `"script":${JSON.stringify(scriptText)},"store":${storeToObjectJson(store)}`;
  // Task scripts read the trigger through $event; only sent when present.
  const eventPart = event === undefined || event.size === 0 ? '' : `,"event":${storeToObjectJson(event)}`;
  // Module [Argument] values reach the script as $argument; only sent when present.
  const argumentPart =
    argument === undefined || argument.size === 0 ? '' : `,"argument":${storeToObjectJson(argument)}`;
  if (controller !== undefined && controller.port > 0 && controller.secret.length > 0) {
    return `${base}${eventPart}${argumentPart},` +
      `"controllerPort":${controller.port},"secret":${JSON.stringify(controller.secret)}}`;
  }
  return `${base}${eventPart}${argumentPart}}`;
}

/**
 * 模块脚本的 `$argument`：按声明里的 script-path 取启用模块的参数表。
 * 手动声明没有对应条目，返回 undefined（脚本里 `$argument` 仍是空对象）。
 */
export function argumentForScriptPath(
  argumentsByPath: Record<string, Record<string, string>>,
  scriptPath: string
): Map<string, string> | undefined {
  const values: Record<string, string> | undefined = argumentsByPath[scriptPath];
  if (values === undefined) {
    return undefined;
  }
  const argument = new Map<string, string>();
  const keys = Object.keys(values);
  for (let i = 0; i < keys.length; i++) {
    argument.set(keys[i], values[keys[i]]);
  }
  return argument;
}

/** 解析引擎返回的 Decision JSON；非法输出统一成 error。 */
export function parseScriptOutcome(raw: string): ScriptOutcome {
  const outcome = emptyOutcome();
  if (raw.trim().length === 0) {
    outcome.kind = 'error';
    outcome.error = '引擎返回为空';
    return outcome;
  }
  let parsed: Record<string, Object>;
  try {
    parsed = JSON.parse(raw) as Record<string, Object>;
  } catch (err) {
    outcome.kind = 'error';
    outcome.error = '引擎返回不是合法 JSON';
    return outcome;
  }
  const kind = parsed['kind'];
  const error = parsed['error'];
  outcome.kind = kind === undefined || kind === null ? '' : String(kind);
  outcome.error = error === undefined || error === null ? '' : String(error);
  const logsRaw = parsed['logs'];
  if (logsRaw !== undefined && logsRaw !== null && Array.isArray(logsRaw)) {
    const list = logsRaw as Object[];
    for (const item of list) {
      outcome.logs.push(String(item));
    }
  }
  const updatesRaw = parsed['storeUpdates'];
  if (updatesRaw !== undefined && updatesRaw !== null && typeof updatesRaw === 'object') {
    const updates = updatesRaw as Record<string, Object>;
    for (const key of Object.keys(updates)) {
      const value = updates[key];
      if (value !== null && value !== undefined) {
        outcome.storeUpdates.set(key, String(value));
      }
    }
  }
  return outcome;
}

/**
 * 解析 script-path：`/` 开头为绝对路径；其余相对 `<kernelHome>`（与配置目录一致）。
 * 返回空串表示不支持（远程 URL 或空路径）。
 */
export function resolveScriptPath(filesDir: string, scriptPath: string): string {
  const trimmed = scriptPath.trim();
  if (trimmed.length === 0) {
    return '';
  }
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return '';
  }
  if (trimmed.startsWith('/')) {
    return trimmed;
  }
  return `${kernelHomeDir(filesDir)}/${trimmed}`;
}

export const REMOTE_SCRIPT_MAX_BYTES: number = 1024 * 1024;
export const REMOTE_SCRIPT_SUBDIR: string = 'scripts/remote';

/** 支持写入缓存的 IO（设备实现见 DeviceScriptIo，主机测试注入内存实现）。 */
export interface ScriptCacheIo extends ScriptIo {
  writeText(path: string, text: string): ScriptIoResult;
}

export interface ScriptFetchResult {
  ok: boolean;
  text: string;
  error: string;
}

/** 远程脚本下载器抽象（设备实现见 ScriptRemote.ets）。 */
export interface ScriptFetcher {
  fetch(url: string): Promise<ScriptFetchResult>;
}

export interface ScriptStageResult {
  ok: boolean;
  path: string;
  fromCache: boolean;
  error: string;
}

/** 是否远程 script-path（http/https URL）。 */
export function isRemoteScriptPath(scriptPath: string): boolean {
  const trimmed = scriptPath.trim();
  return trimmed.startsWith('http://') || trimmed.startsWith('https://');
}

/** URL → 稳定的缓存文件名（字符滚动哈希；不暴露 URL 原文与查询串）。 */
export function remoteScriptCacheName(url: string): string {
  let hash = 0;
  for (let i = 0; i < url.length; i++) {
    hash = ((hash << 5) - hash + url.charCodeAt(i)) | 0;
  }
  return `remote-${(hash >>> 0).toString(16).padStart(8, '0')}.js`;
}

/** 远程脚本缓存路径：`<kernelHome>/scripts/remote/remote-<hash>.js`。 */
export function remoteScriptCachePath(filesDir: string, url: string): string {
  return `${kernelHomeDir(filesDir)}/${REMOTE_SCRIPT_SUBDIR}/${remoteScriptCacheName(url.trim())}`;
}

/**
 * 下载远程脚本到缓存：成功则返回缓存路径；下载失败/为空/超限时尝试已有缓存，
 * 命中缓存也视为成功（离线可复用上次内容）。仅接受 https://。
 */
export async function stageRemoteScript(io: ScriptCacheIo, filesDir: string, url: string,
  fetcher: ScriptFetcher): Promise<ScriptStageResult> {
  const trimmed = url.trim();
  if (!trimmed.startsWith('https://')) {
    return { ok: false, path: '', fromCache: false, error: '远程 script-path 只支持 https://' };
  }
  const target = remoteScriptCachePath(filesDir, trimmed);
  let failure = '';
  try {
    const got = await fetcher.fetch(trimmed);
    if (!got.ok) {
      failure = got.error.length > 0 ? got.error : '下载失败';
    } else if (got.text.trim().length === 0) {
      failure = '远程脚本内容为空';
    } else if (got.text.length > REMOTE_SCRIPT_MAX_BYTES) {
      failure = `远程脚本超过 ${REMOTE_SCRIPT_MAX_BYTES} 字节上限`;
    } else {
      const written = io.writeText(target, got.text);
      if (!written.ok) {
        failure = written.reason.length > 0 ? written.reason : '脚本缓存写入失败';
      } else {
        return { ok: true, path: target, fromCache: false, error: '' };
      }
    }
  } catch (err) {
    failure = `下载异常：${err instanceof Error ? err.message : String(err)}`;
  }
  const cached = io.readText(target);
  if (cached.ok && cached.text.trim().length > 0) {
    return { ok: true, path: target, fromCache: true, error: '' };
  }
  return { ok: false, path: '', fromCache: false, error: `远程脚本不可用：${failure}` };
}

/** 批量预下载声明里用到的远程脚本；返回 URL → 失败原因的表。 */
export async function prefetchRemoteScripts(io: ScriptCacheIo, filesDir: string, scriptPaths: string[],
  fetcher: ScriptFetcher): Promise<Map<string, string>> {
  const failures = new Map<string, string>();
  const seen: string[] = [];
  for (let i = 0; i < scriptPaths.length; i++) {
    const scriptPath = scriptPaths[i];
    if (!isRemoteScriptPath(scriptPath) || seen.indexOf(scriptPath) >= 0) {
      continue;
    }
    seen.push(scriptPath);
    const staged = await stageRemoteScript(io, filesDir, scriptPath, fetcher);
    if (!staged.ok) {
      failures.set(scriptPath, staged.error);
    }
  }
  return failures;
}

/** 设备文件读取：script 只按文本读取，二进制脚本按 UTF-8 解析是显式取舍。 */
export class DeviceScriptIo implements ScriptCacheIo {
  readText(path: string): ScriptIoResult {
    try {
      const text = fs.readTextSync(path);
      return { ok: true, text, reason: '' };
    } catch (err) {
      return { ok: false, text: '', reason: `读取脚本失败：${err instanceof Error ? err.message : String(err)}` };
    }
  }

  writeText(path: string, text: string): ScriptIoResult {
    try {
      const dir = path.substring(0, path.lastIndexOf('/'));
      if (dir.length > 0 && !fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
      return { ok: true, text: '', reason: '' };
    } catch (err) {
      return { ok: false, text: '', reason: `写入脚本缓存失败：${err instanceof Error ? err.message : String(err)}` };
    }
  }
}

/** preferences 后备的持久化存储（$persistentStore）。 */
export class ScriptStore {
  private readonly context: common.Context;

  constructor(context: common.Context) {
    this.context = context;
  }

  async load(): Promise<Map<string, string>> {
    try {
      const prefs = await preferences.getPreferences(this.context, STORE_PREF);
      const raw = await prefs.get(STORE_KEY, '{}');
      return parseStoreJson(String(raw));
    } catch (err) {
      return new Map<string, string>();
    }
  }

  async merge(updates: Map<string, string>): Promise<void> {
    if (updates.size === 0) {
      return;
    }
    try {
      const prefs = await preferences.getPreferences(this.context, STORE_PREF);
      const raw = await prefs.get(STORE_KEY, '{}');
      const next = mergeStoreJson(String(raw), updates);
      await prefs.put(STORE_KEY, next);
      await prefs.flush();
    } catch (err) {
      // 写入失败不抛出：脚本已经被隔离执行过，存储失败由调用方提示。
    }
  }
}

/** 同步执行一次脚本：读文件 → 构造输入 → NAPI → 解析。 */
export function runScript(io: ScriptIo, type: string, scriptName: string, scriptPath: string,
  filesDir: string, store: Map<string, string>, executor?: ScriptExecutor,
  controller?: ControllerAccess, event?: Map<string, string>, argument?: Map<string, string>): ScriptRunResult {
  const path = resolveScriptPath(filesDir, scriptPath);
  if (path.length === 0) {
    const outcome = emptyOutcome();
    outcome.kind = 'error';
    outcome.error = scriptPath.trim().length === 0 ? 'script-path 为空' : '远程 script-path 暂不支持（需要联网下载，当前只用本地脚本）';
    return { ok: false, outcome };
  }
  const read = io.readText(path);
  if (!read.ok) {
    const outcome = emptyOutcome();
    outcome.kind = 'error';
    outcome.error = read.reason;
    return { ok: false, outcome };
  }
  const input = buildScriptInput(type, scriptName, read.text, store, controller, event, argument);
  const exec: ScriptExecutor = executor === undefined
    ? (payload: string): ScriptExecResult => entry.scriptExec(payload)
    : executor;
  const result = exec(input);
  if (!result.ok) {
    const outcome = emptyOutcome();
    outcome.kind = 'error';
    outcome.error = result.error.length > 0 ? result.error : 'scriptExec 调用失败';
    return { ok: false, outcome };
  }
  const raw = result.value === undefined ? '' : result.value;
  const outcome = parseScriptOutcome(raw);
  return { ok: outcome.kind !== 'error', outcome };
}

/** 远程感知的执行入口：远程 script-path 先下载/命中缓存，再走本地 runScript。 */
export async function runScriptFetched(io: ScriptCacheIo, type: string, scriptName: string, scriptPath: string,
  filesDir: string, store: Map<string, string>, fetcher: ScriptFetcher, executor?: ScriptExecutor,
  controller?: ControllerAccess, event?: Map<string, string>,
  argument?: Map<string, string>): Promise<ScriptRunResult> {
  let localPath = scriptPath;
  if (isRemoteScriptPath(scriptPath)) {
    const staged = await stageRemoteScript(io, filesDir, scriptPath, fetcher);
    if (!staged.ok) {
      const outcome = emptyOutcome();
      outcome.kind = 'error';
      outcome.error = staged.error;
      return { ok: false, outcome };
    }
    localPath = staged.path;
  }
  return runScript(io, type, scriptName, localPath, filesDir, store, executor, controller, event, argument);
}
