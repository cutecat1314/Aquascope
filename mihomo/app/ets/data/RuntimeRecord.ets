/**
 * Kernel runtime record: the values a whole-config hot reload needs but that only
 * exist while the kernel is running.
 *
 * The persisted config keeps `__SECRET__` / `__TUN_FD__`, so a candidate handed to
 * `PUT /configs {path}` has to be rendered first (see ConfigReload). The secret is
 * readable from the asset store in any process, but the tun fd is a number only
 * the VPN extension process knows: it is the fd `VpnConnection.create()` returned
 * and the one `listener.LastTunConf` currently holds. A candidate carrying a
 * different fd makes `listener.ReCreateTun` tear the TUN down and reopen it on a
 * foreign descriptor, so the extension writes the live fd here at every start and
 * the UI reads it back before it renders a candidate.
 *
 * The record is intentionally not a secret: it holds no credential, only an fd
 * number and a timestamp. A missing or unreadable record means "no hot reload",
 * never "guess a value".
 */
import { ReloadIo } from '../config/ConfigReload';

export interface KernelRuntimeRecord {
  /** tun.file-descriptor of the running kernel. */
  tunFd: number;
  /** Epoch millis of the session that owns the fd. */
  writtenAt: number;
}

export const RUNTIME_RECORD_FILE: string = 'runtime.json';

export function runtimeRecordPath(home: string): string {
  return home.endsWith('/') ? `${home}${RUNTIME_RECORD_FILE}` : `${home}/${RUNTIME_RECORD_FILE}`;
}

export function encodeRuntimeRecord(record: KernelRuntimeRecord): string {
  return JSON.stringify({ tunFd: record.tunFd, writtenAt: record.writtenAt });
}

/** Null for anything that is not a positive integer fd; callers must not guess. */
export function decodeRuntimeRecord(text: string): KernelRuntimeRecord | null {
  let parsed: Record<string, Object> | null = null;
  try {
    parsed = JSON.parse(text) as Record<string, Object>;
  } catch (_) {
    return null;
  }
  if (parsed === null) {
    return null;
  }
  const rawFd: Object | undefined = parsed['tunFd'];
  if (typeof rawFd !== 'number') {
    return null;
  }
  const fd: number = rawFd as number;
  if (!Number.isInteger(fd) || fd <= 0) {
    return null;
  }
  const rawAt: Object | undefined = parsed['writtenAt'];
  const writtenAt: number = typeof rawAt === 'number' ? rawAt as number : 0;
  const record: KernelRuntimeRecord = { tunFd: fd, writtenAt: writtenAt };
  return record;
}

/** Returns false when the record could not be written; the caller only warns. */
export function writeRuntimeRecord(io: ReloadIo, home: string, record: KernelRuntimeRecord): boolean {
  try {
    io.writeText(runtimeRecordPath(home), encodeRuntimeRecord(record));
    return true;
  } catch (_) {
    return false;
  }
}

export function readRuntimeRecord(io: ReloadIo, home: string): KernelRuntimeRecord | null {
  let text: string = '';
  try {
    const path: string = runtimeRecordPath(home);
    if (!io.exists(path)) {
      return null;
    }
    text = io.readText(path);
  } catch (_) {
    return null;
  }
  return decodeRuntimeRecord(text);
}

export function clearRuntimeRecord(io: ReloadIo, home: string): void {
  try {
    io.removeFile(runtimeRecordPath(home));
  } catch (_) {
    return;
  }
}
