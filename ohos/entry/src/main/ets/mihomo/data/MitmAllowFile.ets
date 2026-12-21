/**
 * The allow list as a file, and the live update behind saving the host list.
 *
 * The proxy runs in whichever process started it (the VPN extension while a
 * tunnel is up) and the page that edits the list is another process with its
 * own library instance, so the list cannot be handed to the proxy by a call.
 * It travels through a file instead: the page writes it (a temporary file that
 * then replaces the old one, so the proxy never reads a half-written list) and
 * the proxy re-reads it within a second (mitm/allowfile.go).
 *
 * Saving the list while a tunnel runs is two changes that must agree - the
 * proxy's list and the kernel rules that route hosts to it - so `updateAllowList`
 * orders them and puts the previous list back when the second one fails:
 *
 *   1. the file: the proxy follows it on its own, in any process;
 *   2. the kernel rules: a candidate the kernel parses before it applies
 *      anything (ConfigReload.ets); a rejected candidate leaves the running
 *      rules untouched;
 *   3. the stored list for the next VPN start, only once 1 and 2 hold.
 *
 * A failure after step 1 rolls the file (and, after step 2, the routes) back to
 * the previous list, so what runs and what is stored never disagree silently.
 * While no tunnel runs only the file and the stored list change.
 *
 * The IO and the two effects are injected, so the host test pins the ordering
 * and the rollback without a filesystem or a kernel.
 */
import fs from '@ohos.file.fs';
import { parseHosts } from './MitmRoutes';

/** IO seam for the allow-list file. */
export interface AllowListIo {
  readText(path: string): string;
  /** Writes a new file; throws when the write fails. */
  writeText(path: string, text: string): void;
  /** Moves `from` onto `to`, replacing it; throws when it fails. */
  replace(from: string, to: string): void;
}

export class DeviceAllowListIo implements AllowListIo {
  readText(path: string): string {
    try {
      if (path.length === 0 || !fs.accessSync(path)) { return ''; }
      return fs.readTextSync(path);
    } catch (err) {
      return '';
    }
  }

  writeText(path: string, text: string): void {
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        try {
          fs.closeSync(file.fd);
        } catch (_) {
          // Best-effort close on unwind.
        }
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  replace(from: string, to: string): void {
    try {
      // 1: an existing destination is replaced.
      fs.moveFileSync(from, to, 1);
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }
}

export interface RoutesOutcome {
  ok: boolean;
  error: string;
}

export interface AllowListDeps {
  io: AllowListIo;
  /** Path of the allow-list file the running proxy follows. */
  path: string;
  /** True while a tunnel runs with capture on: the kernel routes are replaced too. */
  tunnelRunning: boolean;
  /** Writes `hosts` into the running kernel rules. */
  applyRoutes: (hosts: string[]) => Promise<RoutesOutcome>;
  /** Stores `hosts` for the next VPN start. */
  persist: (hosts: string[]) => Promise<void>;
}

export interface AllowListUpdate {
  ok: boolean;
  /** The running kernel rules now carry the new list. */
  routesApplied: boolean;
  /** No tunnel was running: only the file and the stored list changed. */
  deferred: boolean;
  /** The previous list was put back after a failure. */
  rolledBack: boolean;
  error: string;
}

export function sameHosts(a: string[], b: string[]): boolean {
  if (a.length !== b.length) { return false; }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) { return false; }
  }
  return true;
}

/** File content for a list: one host per line, trailing newline; empty for none. */
export function allowListText(hosts: string[]): string {
  return hosts.length === 0 ? '' : `${hosts.join('\n')}\n`;
}

/** The hosts a list file carries, through the same parser the page uses. */
export function readAllowList(io: AllowListIo, path: string): string[] {
  return parseHosts(io.readText(path));
}

/** Writes the list as `<path>.tmp` first and then moves it onto `path`. */
export function writeAllowList(io: AllowListIo, path: string, hosts: string[]): void {
  const temporary: string = `${path}.tmp`;
  io.writeText(temporary, allowListText(hosts));
  io.replace(temporary, path);
}

function describe(err: Object | null | undefined): string {
  return err instanceof Error ? err.message : String(err);
}

function outcome(ok: boolean, routesApplied: boolean, deferred: boolean, rolledBack: boolean,
  error: string): AllowListUpdate {
  const result: AllowListUpdate = {
    ok: ok,
    routesApplied: routesApplied,
    deferred: deferred,
    rolledBack: rolledBack,
    error: error
  };
  return result;
}

function rolledBack(routesWereApplied: boolean, error: string): AllowListUpdate {
  return outcome(false, false, false, true, error);
}

/**
 * Applies `next` in place of `previous` without a VPN restart; see the module
 * comment for the order and the rollback.
 */
export async function updateAllowList(deps: AllowListDeps, previous: string[],
  next: string[]): Promise<AllowListUpdate> {
  // 1. The file. Nothing else moves until it holds the new list.
  try {
    writeAllowList(deps.io, deps.path, next);
  } catch (err) {
    return outcome(false, false, false, false, `名单文件写入失败：${describe(err as Object)}`);
  }

  if (!deps.tunnelRunning) {
    try {
      await deps.persist(next);
      return outcome(true, false, true, false, '');
    } catch (err) {
      // Nothing routes by the file alone, but the next start would read a list
      // that was not stored: put the previous one back.
      restoreFile(deps, previous);
      return outcome(false, false, true, true, `名单保存失败：${describe(err as Object)}`);
    }
  }

  // 2. The kernel rules. A rejected candidate has left the running rules alone.
  let routes: RoutesOutcome;
  try {
    routes = await deps.applyRoutes(next);
  } catch (err) {
    routes = { ok: false, error: describe(err as Object) };
  }
  if (!routes.ok) {
    const problem: string = `内核路由未更新：${routes.error}`;
    try {
      writeAllowList(deps.io, deps.path, previous);
    } catch (err) {
      return outcome(false, false, false, false,
        `${problem}；名单文件恢复失败：${describe(err as Object)}`);
    }
    return rolledBack(false, problem);
  }

  // 3. The stored list, so that the next VPN start runs what runs now.
  try {
    await deps.persist(next);
    return outcome(true, true, false, false, '');
  } catch (err) {
    const problem: string = `名单保存失败：${describe(err as Object)}`;
    let back: RoutesOutcome;
    try {
      back = await deps.applyRoutes(previous);
    } catch (backErr) {
      back = { ok: false, error: describe(backErr as Object) };
    }
    restoreFile(deps, previous);
    if (!back.ok) {
      return outcome(false, true, false, false, `${problem}；内核路由恢复失败：${back.error}`);
    }
    return rolledBack(false, problem);
  }
}

/** Best effort: puts the previous list back into the file. */
function restoreFile(deps: AllowListDeps, previous: string[]): void {
  try {
    writeAllowList(deps.io, deps.path, previous);
  } catch (err) {
    // Reported through the returned outcome of the caller where it matters.
  }
}

/** One-line outcome, in the wording the page shows. */
export function describeAllowListUpdate(update: AllowListUpdate, hosts: string[]): string {
  const count: string = `${hosts.length} 个域名`;
  if (update.ok && update.routesApplied) {
    return `名单已热更新（${count}）：代理名单与内核路由已生效，无需重启 VPN`;
  }
  if (update.ok) {
    return `名单已保存（${count}）；下次启动 VPN 生效`;
  }
  if (update.rolledBack) {
    return `名单未更新：${update.error}；已恢复原名单`;
  }
  if (update.error.startsWith('名单文件写入失败')) {
    // Nothing was changed, so there was nothing to put back.
    return `名单未更新：${update.error}`;
  }
  return `名单未更新：${update.error}；原名单未能恢复，请重启 VPN`;
}
