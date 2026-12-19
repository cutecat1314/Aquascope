/**
 * Downloads `[Script]` bodies declared by imported Surge modules.
 *
 * A module only carries `script-path=` URLs; the MITM proxy needs the body at a
 * local path so its hook snapshot can compile it. Fetched scripts are stored
 * under `<filesDir>/mihomo/modules/<id>/scripts/script-<n>.js`, which resolves
 * through `resolveScriptPath` for the hook manifest.
 */
import fs from '@ohos.file.fs';
import { ModuleParseResult } from './ModulePackage';
import { ScriptRule } from '../script/ScriptDecl';
import { fetchSubscriptionText } from './Subscription';

export const MODULE_SCRIPT_MAX_CHARS = 128 * 1024;

export interface ModuleScriptFetchResult {
  ok: boolean;
  stored: number;
  errors: string[];
}

export function moduleScriptsDir(filesDir: string, id: string): string {
  return `${filesDir}/mihomo/modules/${id}/scripts`;
}

/** Relative to `<filesDir>/mihomo`, matching `resolveScriptPath`. */
export function moduleScriptRelativePath(id: string, index: number): string {
  return `modules/${id}/scripts/script-${index}.js`;
}

function isFetchable(url: string): boolean {
  return url.startsWith('https://') && url.indexOf('@') < 0;
}

function resolveScriptUrl(scriptPath: string, moduleSource: string): string {
  const path = scriptPath.trim();
  if (path.startsWith('https://')) {
    return path;
  }
  if (!moduleSource.startsWith('https://')) {
    return '';
  }
  const cut = moduleSource.lastIndexOf('/');
  const base = cut < 0 ? moduleSource : moduleSource.substring(0, cut + 1);
  return base + path;
}

function writeScript(path: string, text: string): void {
  try {
    const handle = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, text);
    } finally {
      fs.closeSync(handle);
    }
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

/**
 * Fetches every `[Script]` body of one module (hook kinds and task kinds).
 * Failures are collected instead of aborting: a module with one bad script
 * still keeps the rest, and the page shows the error list.
 */
export async function fetchModuleScripts(
  parsed: ModuleParseResult,
  moduleSource: string,
  filesDir: string,
  id: string
): Promise<ModuleScriptFetchResult> {
  const result: ModuleScriptFetchResult = { ok: true, stored: 0, errors: [] };
  const dir = moduleScriptsDir(filesDir, id);
  try {
    fs.mkdirSync(dir, true);
  } catch (err) {
    // Already exists or cannot be created; the writes below report the failure.
  }
  for (let i = 0; i < parsed.scripts.length; i++) {
    const rule: ScriptRule = parsed.scripts[i];
    const url = resolveScriptUrl(rule.scriptPath, moduleSource);
    if (!isFetchable(url)) {
      result.ok = false;
      result.errors.push(`script-${i}：脚本地址不是可下载的 https 资源`);
      continue;
    }
    const fetched = await fetchSubscriptionText(url);
    if (!fetched.ok || fetched.text === undefined) {
      result.ok = false;
      result.errors.push(`script-${i}：${fetched.error}`);
      continue;
    }
    if (fetched.text.length > MODULE_SCRIPT_MAX_CHARS) {
      result.ok = false;
      result.errors.push(`script-${i}：超过 ${MODULE_SCRIPT_MAX_CHARS} 字符上限`);
      continue;
    }
    try {
      writeScript(`${dir}/script-${i}.js`, fetched.text);
      result.stored++;
    } catch (err) {
      result.ok = false;
      result.errors.push(`script-${i}：${err instanceof Error ? err.message : String(err)}`);
    }
  }
  return result;
}
