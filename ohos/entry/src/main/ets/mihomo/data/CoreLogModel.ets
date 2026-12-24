/**
 * Pure-ArkTS data model for real-time Go core logs (getLogs + live TSFN stream).
 */

export const MAX_CORE_LOGS: number = 500;
export const LOG_LEVEL_ALL: string = 'all';

export interface CoreLogEntry {
  id: number;
  level: string;
  payload: string;
  time: number;
}

let logSeq: number = 0;

/** Redacts query tokens / credentials inside any HTTP(S) URL echoed in log lines. */
export function sanitizeLogPayload(text: string): string {
  return text.replace(
    /\b(https?:\/\/)([^/?#\s@]+@)?([^/?#\s]+)(\/[^\s]*)?/gi,
    (_m: string, scheme: string, _auth: string, host: string): string => `${scheme.toLowerCase()}${host}/<redacted>`
  );
}

function normalizeLevel(raw: Object | undefined): string {
  if (typeof raw === 'string') {
    const low = raw.trim().toLowerCase();
    if (low === 'warn') return 'warning';
    if (low.length > 0) return low;
  }
  if (typeof raw === 'number') {
    if (raw === 0) return 'debug';
    if (raw === 1) return 'info';
    if (raw === 2) return 'warning';
    if (raw === 3) return 'error';
  }
  return 'info';
}

function entryFromObject(obj: Record<string, Object>): CoreLogEntry | null {
  const rawPayload = typeof obj['Payload'] === 'string'
    ? (obj['Payload'] as string)
    : (typeof obj['payload'] === 'string' ? (obj['payload'] as string) : '');
  if (rawPayload.length === 0) {
    return null;
  }
  const level = normalizeLevel(obj['LogLevel'] !== undefined ? obj['LogLevel'] : obj['type']);
  const time = typeof obj['time'] === 'number' && Number.isFinite(obj['time'] as number)
    ? (obj['time'] as number)
    : Date.now();
  return {
    id: ++logSeq,
    level: level,
    payload: sanitizeLogPayload(rawPayload),
    time: time
  };
}

/** Parses Go handleGetLogs() JSON array into bounded CoreLogEntry rows. */
export function parseCoreLogsJson(raw: string, limit: number = MAX_CORE_LOGS): CoreLogEntry[] {
  if (raw.trim().length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as Object[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: CoreLogEntry[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, Object>;
      if (item !== null && typeof item === 'object') {
        const parsed = entryFromObject(item);
        if (parsed !== null) {
          out.push(parsed);
        }
      }
    }
    return out.length > limit ? out.slice(out.length - limit) : out;
  } catch (_) {
    return [];
  }
}

/** Parses one live Go Message{type:"log", data:{...}} payload. */
export function parseLiveLogMessage(messagePayload: string): CoreLogEntry | null {
  try {
    const outer = JSON.parse(messagePayload) as Record<string, Object>;
    const msgType = typeof outer['type'] === 'string' ? (outer['type'] as string).toLowerCase() : '';
    if (msgType !== 'log') {
      return null;
    }
    const data = outer['data'] as Record<string, Object> | undefined;
    if (data === undefined || data === null || typeof data !== 'object') {
      return null;
    }
    return entryFromObject(data);
  } catch (_) {
    return null;
  }
}

export function appendCoreLog(rows: CoreLogEntry[], next: CoreLogEntry, limit: number = MAX_CORE_LOGS): CoreLogEntry[] {
  const copy = rows.slice();
  copy.push(next);
  return copy.length > limit ? copy.slice(copy.length - limit) : copy;
}

export function filterCoreLogs(rows: CoreLogEntry[], level: string, query: string): CoreLogEntry[] {
  const wantLevel = level.trim().toLowerCase();
  const q = query.trim().toLowerCase();
  const out: CoreLogEntry[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    if (wantLevel.length > 0 && wantLevel !== LOG_LEVEL_ALL && row.level !== wantLevel) {
      continue;
    }
    if (q.length > 0 && !row.payload.toLowerCase().includes(q) && !row.level.includes(q)) {
      continue;
    }
    out.push(row);
  }
  return out;
}

export function formatLogClock(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) {
    return '--:--:--';
  }
  const d = new Date(ms);
  const pad = (v: number): string => v < 10 ? `0${v}` : `${v}`;
  return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
}
