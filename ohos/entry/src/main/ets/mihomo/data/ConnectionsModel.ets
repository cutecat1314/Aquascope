/**
 * P3 live connection list: pure model over the kernel `/connections` contract
 * (`KernelConnectionsResponse`, ApiContracts.ets) shared by P3 page and P5 capture.
 *
 * The kernel WS pushes a full snapshot per tick (`{"downloadTotal":…,"connections":[…]}`).
 * Some builds may push single-connection deltas; `applyConnectionsFrame` accepts both and
 * never invents rows that the kernel did not send.
 *
 * The real v1.19.35 kernel sends `"connections": null` (not `[]`) while no connection is
 * open — observed against the kernel in `mihomo/tools/verify-connections-reconnect-host.cjs`.
 * That is an empty snapshot, not an unknown shape. Every other malformed frame is rejected
 * with `ok:false`, and no frame may throw into the WS callback: an exception there would
 * escape into the page every tick.
 */
import { KernelConnectionMeta } from './ApiContracts';

/** Raw connection object as pushed by the kernel; fields are optional on the wire. */
export interface ConnLike {
  id: string;
  metadata: KernelConnectionMeta;
  upload?: number;
  download?: number;
  start?: string;
  chains?: string[];
  rule?: string;
  rulePayload?: string;
}

export interface ConnectionRow {
  id: string;
  network: string;
  type: string;
  host: string;
  sourceIp: string;
  destinationIp: string;
  process: string;
  upload: number;
  download: number;
  startedAt: string;
  duration: string;
  chains: string;
  rule: string;
}

export interface ConnectionsFrame {
  downloadTotal: number;
  uploadTotal: number;
  memory: number;
  rows: ConnectionRow[];
  isSnapshot: boolean;
}

export interface ParseResult {
  ok: boolean;
  error: string;
  frame: ConnectionsFrame | null;
}

interface RawConnectionsFrame {
  downloadTotal?: number | null;
  uploadTotal?: number | null;
  memory?: number | null;
  connections?: ConnLike[] | null;
  id?: string | null;
  metadata?: KernelConnectionMeta | null;
  upload?: number | null;
  download?: number | null;
  start?: string | null;
  chains?: string[] | null;
  rule?: string | null;
  rulePayload?: string | null;
}

const MAX_ROWS = 200;

/** Wire numbers may be missing or null; anything else falls back to `fallback`. */
function numberOr(value: number | null | undefined, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}

/** Wire strings may be missing or null; anything else falls back to `fallback`. */
function textOr(value: string | null | undefined, fallback: string): string {
  return typeof value === 'string' ? value : fallback;
}

export function formatBytes(bytes: number, keepOneDecimal: boolean): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 B';
  }
  const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value: number = bytes;
  let unit: number = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value = value / 1024;
    unit = unit + 1;
  }
  if (unit === 0) {
    return `${Math.round(value)} B`;
  }
  const text: string = keepOneDecimal ? value.toFixed(1) : value.toFixed(0);
  return `${text} ${units[unit]}`;
}

export function formatDuration(startIso: string, nowMs: number): string {
  const startMs: number = Date.parse(startIso);
  if (!Number.isFinite(startMs) || startMs <= 0) {
    return '—';
  }
  let seconds: number = Math.floor((nowMs - startMs) / 1000);
  if (seconds < 0) {
    seconds = 0;
  }
  const hours: number = Math.floor(seconds / 3600);
  const minutes: number = Math.floor((seconds % 3600) / 60);
  const rest: number = seconds % 60;
  if (hours > 0) {
    return `${hours}h${minutes}m`;
  }
  if (minutes > 0) {
    return `${minutes}m${rest}s`;
  }
  return `${rest}s`;
}

/** process name, else basename of processPath, else em dash. */
export function processLabel(meta: KernelConnectionMeta): string {
  const process: string = textOr(meta.process, '');
  if (process.length > 0) {
    return process;
  }
  const path: string = textOr(meta.processPath, '');
  if (path.length === 0) {
    return '—';
  }
  const parts: string[] = path.split('/');
  const last: string = parts[parts.length - 1];
  return last.length === 0 ? '—' : last;
}

export function connectionHost(meta: KernelConnectionMeta): string {
  const host: string = textOr(meta.host, '');
  if (host.length > 0) {
    return host;
  }
  return textOr(meta.destinationIP, '—');
}

/** Masks credential material inside arbitrary displayed text (never the transport). */
export function maskSensitiveText(text: string): string {
  if (text.length === 0) {
    return text;
  }
  return text
    .replace(/(Authorization:)[^\n]*/gi, '$1 ***')
    .replace(/(Cookie:)[^\n]*/gi, '$1 ***')
    .replace(/([?&]token=)([^&\s]+)/gi, '$1***')
    .replace(/(secret[=:]\s*)([A-Za-z0-9_-]{8,})/gi, '$1***');
}

/** A connection without usable metadata still renders; unknown fields show an em dash. */
function metaOf(conn: ConnLike): KernelConnectionMeta {
  const meta: KernelConnectionMeta | null | undefined = conn.metadata;
  if (meta === undefined || meta === null || typeof meta !== 'object') {
    const blank: KernelConnectionMeta = { network: '—', type: '—' };
    return blank;
  }
  return meta;
}

function toRow(conn: ConnLike, nowMs: number): ConnectionRow {
  const meta: KernelConnectionMeta = metaOf(conn);
  const chains: string = conn.chains === undefined || conn.chains === null ? '' : conn.chains.join(' → ');
  const upload: number = numberOr(conn.upload, 0);
  const download: number = numberOr(conn.download, 0);
  const start: string = conn.start === undefined || conn.start === null ? '' : conn.start;
  const row: ConnectionRow = {
    id: conn.id,
    network: textOr(meta.network, '—'),
    type: textOr(meta.type, '—'),
    host: maskSensitiveText(connectionHost(meta)),
    sourceIp: textOr(meta.sourceIP, '—'),
    destinationIp: textOr(meta.destinationIP, '—'),
    process: maskSensitiveText(processLabel(meta)),
    upload: upload,
    download: download,
    startedAt: start,
    duration: formatDuration(start, nowMs),
    chains: chains.length === 0 ? '—' : maskSensitiveText(chains),
    rule: conn.rule === undefined || conn.rule === null ? '—' : maskSensitiveText(conn.rule)
  };
  return row;
}

/** Newest first, stable on start; capped so a long session stays memory bounded. */
export function buildConnectionRows(conns: ConnLike[], nowMs: number, limit: number): ConnectionRow[] {
  const rows: ConnectionRow[] = [];
  if (!Array.isArray(conns)) {
    return rows;
  }
  for (let i = 0; i < conns.length; i++) {
    const conn: ConnLike | null | undefined = conns[i];
    if (conn === undefined || conn === null || typeof conn !== 'object') {
      // A snapshot element that is not an object is not a connection; it is dropped rather
      // than rendered as a row with no identity.
      continue;
    }
    if (typeof conn.id !== 'string' || conn.id.length === 0) {
      // Without an id the row could never be closed (DELETE /connections/{id}) nor matched
      // against the next snapshot, so rendering it would invent a row the kernel cannot act on.
      continue;
    }
    rows.push(toRow(conn, nowMs));
  }
  rows.sort((a: ConnectionRow, b: ConnectionRow): number => {
    const ta: number = Date.parse(a.startedAt);
    const tb: number = Date.parse(b.startedAt);
    if (ta !== tb) {
      return ta < tb ? 1 : -1;
    }
    return a.id < b.id ? 1 : -1;
  });
  const cap: number = limit > MAX_ROWS ? MAX_ROWS : limit;
  return rows.slice(0, cap);
}

/**
 * Applies one WS frame. Full snapshots replace the list; a single-connection delta is
 * upserted and reported through `deltaId`. Unknown shapes return ok:false with the
 * reason instead of clearing the list, and no frame can throw: the WS callback runs inside
 * the UI thread, so a malformed field must never escape as an exception.
 */
export function applyConnectionsFrame(previous: ConnectionRow[], json: string, nowMs: number, limit: number): ParseResult {
  try {
    return parseFrame(previous, json, nowMs, limit);
  } catch (err) {
    return { ok: false, error: '帧处理失败', frame: null };
  }
}

function parseFrame(previous: ConnectionRow[], json: string, nowMs: number, limit: number): ParseResult {
  const empty: ParseResult = { ok: false, error: '空帧', frame: null };
  if (json.length === 0) {
    return empty;
  }
  let raw: RawConnectionsFrame;
  try {
    raw = JSON.parse(json) as RawConnectionsFrame;
  } catch (err) {
    return { ok: false, error: 'JSON 解析失败', frame: null };
  }
  const totalDown: number = numberOr(raw.downloadTotal, 0);
  const totalUp: number = numberOr(raw.uploadTotal, 0);
  const memory: number = numberOr(raw.memory, 0);
  if (raw.connections !== undefined) {
    // `null` is the kernel's idle snapshot; only a non-array non-null value is unknown.
    if (raw.connections !== null && !Array.isArray(raw.connections)) {
      return { ok: false, error: '未知帧结构', frame: null };
    }
    const list: ConnLike[] = raw.connections === null ? [] : raw.connections;
    const rows: ConnectionRow[] = buildConnectionRows(list, nowMs, limit);
    return {
      ok: true,
      error: '',
      frame: { downloadTotal: totalDown, uploadTotal: totalUp, memory: memory, rows: rows, isSnapshot: true }
    };
  }
  if (raw.id !== undefined && raw.id !== null && raw.metadata !== undefined && raw.metadata !== null) {
    const single: ConnectionRow = toRow(raw as ConnLike, nowMs);
    const merged: ConnectionRow[] = [];
    let replaced: boolean = false;
    for (let i = 0; i < previous.length; i++) {
      if (previous[i].id === single.id) {
        merged.push(single);
        replaced = true;
      } else {
        merged.push(previous[i]);
      }
    }
    if (!replaced) {
      merged.push(single);
    }
    merged.sort((a: ConnectionRow, b: ConnectionRow): number => {
      const ta: number = Date.parse(a.startedAt);
      const tb: number = Date.parse(b.startedAt);
      if (ta !== tb) {
        return ta < tb ? 1 : -1;
      }
      return a.id < b.id ? 1 : -1;
    });
    const cap: number = limit > MAX_ROWS ? MAX_ROWS : limit;
    return {
      ok: true,
      error: '',
      frame: {
        downloadTotal: totalDown,
        uploadTotal: totalUp,
        memory: memory,
        rows: merged.slice(0, cap),
        isSnapshot: false
      }
    };
  }
  return { ok: false, error: '未知帧结构', frame: null };
}

/** Applies a local close so the row disappears before the next kernel snapshot. */
export function removeConnection(rows: ConnectionRow[], id: string): ConnectionRow[] {
  const kept: ConnectionRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].id !== id) {
      kept.push(rows[i]);
    }
  }
  return kept;
}

/** Case-insensitive substring search across host, IPs, process, rule, type and chain. */
export function filterRows(rows: ConnectionRow[], query: string): ConnectionRow[] {
  const needle = query.trim().toLowerCase();
  if (needle.length === 0) {
    return rows;
  }
  const matched: ConnectionRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row = rows[i];
    if (row.host.toLowerCase().includes(needle) ||
      row.process.toLowerCase().includes(needle) ||
      row.rule.toLowerCase().includes(needle) ||
      row.network.toLowerCase().includes(needle) ||
      row.type.toLowerCase().includes(needle) ||
      row.sourceIp.toLowerCase().includes(needle) ||
      row.destinationIp.toLowerCase().includes(needle) ||
      row.chains.toLowerCase().includes(needle)) {
      matched.push(row);
    }
  }
  return matched;
}

/** Sorts live connection rows by 'time' (newest), 'traffic' (desc), 'download' (desc), or 'host' (asc). */
export function sortConnectionRows(rows: ConnectionRow[], sortBy: string): ConnectionRow[] {
  const copy = rows.slice();
  if (sortBy === 'traffic') {
    copy.sort((a: ConnectionRow, b: ConnectionRow): number => (b.upload + b.download) - (a.upload + a.download));
    return copy;
  }
  if (sortBy === 'download') {
    copy.sort((a: ConnectionRow, b: ConnectionRow): number => b.download - a.download);
    return copy;
  }
  if (sortBy === 'host') {
    copy.sort((a: ConnectionRow, b: ConnectionRow): number => a.host.localeCompare(b.host));
    return copy;
  }
  return copy;
}

/** RFC 4180 header for the streamed CSV export (no sensitive headers stored). */
export function connectionCsvHeader(): string {
  return 'time,host,type,network,source,destination,process,rule,chain,upload,download';
}

function csvCell(text: string): string {
  if (text.includes(',') || text.includes('"') || text.includes('\n') || text.includes('\r')) {
    return '"' + text.split('"').join('""') + '"';
  }
  return text;
}

/** One CSV row; all fields are the already-masked display values. */
export function toCsvLine(row: ConnectionRow): string {
  const cells: string[] = [
    row.startedAt, row.host, row.type, row.network, row.sourceIp,
    row.destinationIp, row.process, row.rule, row.chains,
    formatBytes(row.upload, false), formatBytes(row.download, false)
  ];
  const out: string[] = [];
  for (let i = 0; i < cells.length; i++) {
    out.push(csvCell(cells[i]));
  }
  return out.join(',');
}

/**
 * Parses Go core `getRequests` JSON array (`[]*statistic.TrackerInfo`) into
 * `ConnectionRow[]`, newest first, capped at `maxRows`.
 */
export function parseRequestsArray(raw: string, nowMs: number, maxRows: number = MAX_ROWS): ConnectionRow[] {
  if (raw.trim().length === 0) {
    return [];
  }
  try {
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const items = parsed as ConnLike[];
    const rows: ConnectionRow[] = [];
    for (let i = items.length - 1; i >= 0 && rows.length < maxRows; i--) {
      const item = items[i];
      if (item !== null && item !== undefined && typeof item === 'object' && typeof item.id === 'string') {
        rows.push(toRow(item, nowMs));
      }
    }
    return rows;
  } catch (_) {
    return [];
  }
}
