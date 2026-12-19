/**
 * Persistent history and favorites over mihomo `/connections` snapshots.
 *
 * The retired capture backend owned both libraries. A2 moved them to the
 * mihomo data plane: the VPN extension samples the controller every
 * `CONNECTION_SNAPSHOT_INTERVAL_MS`, merges the rows into a bounded JSON
 * document, and marks a row as ended when it disappears from the snapshot.
 * Favorites are the subset the user pins; they keep the exact row shown when
 * pinned and never invent traffic that the kernel did not report.
 *
 * All model functions are pure; only `load*` / `save*` / `recordHistorySnapshot`
 * touch the sandbox. Rows are already redacted by ConnectionsModel before they
 * reach this file, so no header, cookie or credential is persisted here.
 */
import fs from '@ohos.file.fs';
import { ConnectionRow } from './ConnectionsModel';

export const CONNECTION_HISTORY_FILE: string = 'mihomo/connection-history.json';
export const CONNECTION_FAVORITES_FILE: string = 'mihomo/connection-favorites.json';
export const CONNECTION_HISTORY_LIMIT: number = 500;
export const CONNECTION_FAVORITES_LIMIT: number = 200;
export const CONNECTION_SNAPSHOT_INTERVAL_MS: number = 15000;

export interface HistoryEntry {
  id: string;
  /** First snapshot that contained the connection. */
  firstSeenAt: string;
  /** Last snapshot that still contained it. */
  lastSeenAt: string;
  /** Empty while the connection is open; set when it disappears from a snapshot. */
  endedAt: string;
  row: ConnectionRow;
}

export interface HistoryState {
  version: number;
  entries: HistoryEntry[];
}

export interface FavoriteEntry {
  id: string;
  savedAt: string;
  row: ConnectionRow;
}

export interface FavoritesState {
  version: number;
  entries: FavoriteEntry[];
}

export interface HistoryLoad {
  ok: boolean;
  error: string;
  state: HistoryState;
}

export interface FavoritesLoad {
  ok: boolean;
  error: string;
  state: FavoritesState;
}

export interface LibraryWrite {
  ok: boolean;
  error: string;
}

export function emptyHistory(): HistoryState {
  return { version: 1, entries: [] };
}

export function emptyFavorites(): FavoritesState {
  return { version: 1, entries: [] };
}

function textOr(value: string | undefined, fallback: string): string {
  return typeof value === 'string' ? value : fallback;
}

/** A persisted row must carry the same shape the live table renders. */
function rowValid(row: ConnectionRow | null): boolean {
  if (row === null || row === undefined) {
    return false;
  }
  return typeof row.id === 'string' && row.id.length > 0 && row.id.length <= 128 &&
    typeof row.network === 'string' && typeof row.type === 'string' &&
    typeof row.host === 'string' && typeof row.sourceIp === 'string' &&
    typeof row.destinationIp === 'string' && typeof row.process === 'string' &&
    typeof row.startedAt === 'string' && typeof row.duration === 'string' &&
    typeof row.chains === 'string' && typeof row.rule === 'string' &&
    typeof row.upload === 'number' && Number.isFinite(row.upload) && row.upload >= 0 &&
    typeof row.download === 'number' && Number.isFinite(row.download) && row.download >= 0;
}

function readJsonObject(text: string): Object | null {
  try {
    const value: Object = JSON.parse(text) as Object;
    return value !== null && typeof value === 'object' ? value : null;
  } catch (_) {
    return null;
  }
}

function parseHistoryText(text: string): HistoryLoad {
  const raw: Object | null = readJsonObject(text);
  if (raw === null) {
    return { ok: false, error: '历史文件不是有效 JSON', state: emptyHistory() };
  }
  const file: HistoryState = raw as HistoryState;
  if (file.version !== 1 || !Array.isArray(file.entries)) {
    return { ok: false, error: '历史文件版本或结构不受支持', state: emptyHistory() };
  }
  const entries: HistoryEntry[] = [];
  for (let i = 0; i < file.entries.length && entries.length < CONNECTION_HISTORY_LIMIT; i++) {
    const item: HistoryEntry | null = file.entries[i];
    if (item === null || item === undefined) {
      continue;
    }
    const row: ConnectionRow | null = item.row === undefined ? null : item.row;
    if (!rowValid(row)) {
      continue;
    }
    const id: string = typeof item.id === 'string' && item.id.length > 0 ? item.id : (row as ConnectionRow).id;
    entries.push({
      id: id,
      firstSeenAt: textOr(item.firstSeenAt, textOr(item.lastSeenAt, '')),
      lastSeenAt: textOr(item.lastSeenAt, textOr(item.firstSeenAt, '')),
      endedAt: textOr(item.endedAt, ''),
      row: row as ConnectionRow
    });
  }
  return { ok: true, error: '', state: { version: 1, entries: entries } };
}

function parseFavoritesText(text: string): FavoritesLoad {
  const raw: Object | null = readJsonObject(text);
  if (raw === null) {
    return { ok: false, error: '收藏文件不是有效 JSON', state: emptyFavorites() };
  }
  const file: FavoritesState = raw as FavoritesState;
  if (file.version !== 1 || !Array.isArray(file.entries)) {
    return { ok: false, error: '收藏文件版本或结构不受支持', state: emptyFavorites() };
  }
  const entries: FavoriteEntry[] = [];
  for (let i = 0; i < file.entries.length && entries.length < CONNECTION_FAVORITES_LIMIT; i++) {
    const item: FavoriteEntry | null = file.entries[i];
    if (item === null || item === undefined) {
      continue;
    }
    const row: ConnectionRow | null = item.row === undefined ? null : item.row;
    if (!rowValid(row)) {
      continue;
    }
    entries.push({
      id: typeof item.id === 'string' && item.id.length > 0 ? item.id : (row as ConnectionRow).id,
      savedAt: textOr(item.savedAt, ''),
      row: row as ConnectionRow
    });
  }
  return { ok: true, error: '', state: { version: 1, entries: entries } };
}

function isOpen(entry: HistoryEntry): boolean {
  return entry.endedAt.length === 0;
}

/**
 * Merges one `/connections` snapshot. Rows that disappeared from the current
 * snapshot end exactly once; a row that is seen again keeps its first-seen
 * timestamp and becomes open again. Active rows sort before ended rows, then
 * by last-seen descending, and the document is capped.
 */
export function mergeHistory(state: HistoryState, rows: ConnectionRow[], nowMs: number,
  limit: number): HistoryState {
  const now: string = new Date(nowMs).toISOString();
  const seen: Map<string, ConnectionRow> = new Map<string, ConnectionRow>();
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].id.length > 0) {
      seen.set(rows[i].id, rows[i]);
    }
  }
  const entries: HistoryEntry[] = [];
  const kept: Set<string> = new Set<string>();
  for (let i = 0; i < state.entries.length; i++) {
    const previous: HistoryEntry = state.entries[i];
    const current: ConnectionRow | undefined = seen.get(previous.id);
    if (current !== undefined) {
      entries.push({
        id: previous.id,
        firstSeenAt: previous.firstSeenAt.length > 0 ? previous.firstSeenAt : now,
        lastSeenAt: now,
        endedAt: '',
        row: current
      });
      kept.add(previous.id);
    } else {
      entries.push({
        id: previous.id,
        firstSeenAt: previous.firstSeenAt,
        lastSeenAt: previous.lastSeenAt,
        endedAt: previous.endedAt.length > 0 ? previous.endedAt : now,
        row: previous.row
      });
    }
  }
  seen.forEach((row: ConnectionRow, id: string): void => {
    if (!kept.has(id)) {
      entries.push({ id: id, firstSeenAt: now, lastSeenAt: now, endedAt: '', row: row });
    }
  });
  entries.sort((a: HistoryEntry, b: HistoryEntry): number => {
    if (isOpen(a) !== isOpen(b)) {
      return isOpen(a) ? -1 : 1;
    }
    return Date.parse(b.lastSeenAt) - Date.parse(a.lastSeenAt);
  });
  const cap: number = limit > 0 && limit < entries.length ? limit : entries.length;
  return { version: 1, entries: entries.slice(0, cap) };
}

/** Adds an absent row or removes an existing favorite; savedAt is the first pin time. */
export function toggleFavorite(state: FavoritesState, row: ConnectionRow, nowMs: number,
  limit: number): FavoritesState {
  const existing: FavoriteEntry | undefined = state.entries.find((entry: FavoriteEntry) => entry.id === row.id);
  if (existing !== undefined) {
    return { version: 1, entries: state.entries.filter((entry: FavoriteEntry) => entry.id !== row.id) };
  }
  const entries: FavoriteEntry[] = [{ id: row.id, savedAt: new Date(nowMs).toISOString(), row: row }];
  for (let i = 0; i < state.entries.length; i++) {
    entries.push(state.entries[i]);
  }
  const cap: number = limit > 0 && limit < entries.length ? limit : entries.length;
  return { version: 1, entries: entries.slice(0, cap) };
}

export function hasFavorite(state: FavoritesState, id: string): boolean {
  return state.entries.some((entry: FavoriteEntry) => entry.id === id);
}

export function removeFavorite(state: FavoritesState, id: string): FavoritesState {
  return { version: 1, entries: state.entries.filter((entry: FavoriteEntry) => entry.id !== id) };
}

export function filterHistory(entries: HistoryEntry[], query: string): HistoryEntry[] {
  const needle: string = query.trim().toLowerCase();
  if (needle.length === 0) {
    return entries;
  }
  return entries.filter((entry: HistoryEntry): boolean => {
    const haystack: string = `${entry.row.host} ${entry.row.network} ${entry.row.type} ` +
      `${entry.row.rule} ${entry.row.process} ${entry.row.sourceIp} ${entry.row.destinationIp}`;
    return haystack.toLowerCase().includes(needle);
  });
}

export function filterFavorites(entries: FavoriteEntry[], query: string): FavoriteEntry[] {
  const needle: string = query.trim().toLowerCase();
  if (needle.length === 0) {
    return entries;
  }
  return entries.filter((entry: FavoriteEntry): boolean => {
    const haystack: string = `${entry.row.host} ${entry.row.network} ${entry.row.type} ` +
      `${entry.row.rule} ${entry.row.process} ${entry.row.sourceIp} ${entry.row.destinationIp}`;
    return haystack.toLowerCase().includes(needle);
  });
}

export function historyRows(entries: HistoryEntry[]): ConnectionRow[] {
  return entries.map((entry: HistoryEntry) => entry.row);
}

export function favoriteRows(entries: FavoriteEntry[]): ConnectionRow[] {
  return entries.map((entry: FavoriteEntry) => entry.row);
}

function libraryPath(filesDir: string, relative: string): string {
  return filesDir.length === 0 ? '' : `${filesDir}/${relative}`;
}

function readLibrary(path: string): string {
  if (path.length === 0) {
    return '';
  }
  try {
    if (!fs.accessSync(path)) {
      return '';
    }
    return fs.readTextSync(path);
  } catch (_) {
    return '';
  }
}

function writeLibrary(path: string, body: string): LibraryWrite {
  if (path.length === 0) {
    return { ok: false, error: '应用文件目录不可用' };
  }
  const cut: number = path.lastIndexOf('/');
  if (cut > 0) {
    const dir: string = path.substring(0, cut);
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
    } catch (_) {
      // mkdir races and "already exists" are both fine; open() reports a real failure.
    }
  }
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, body);
    } finally {
      fs.closeSync(file);
    }
    return { ok: true, error: '' };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  }
}

export function loadHistory(filesDir: string): HistoryLoad {
  const path: string = libraryPath(filesDir, CONNECTION_HISTORY_FILE);
  if (path.length === 0) {
    return { ok: false, error: '应用文件目录不可用', state: emptyHistory() };
  }
  const text: string = readLibrary(path);
  if (text.trim().length === 0) {
    return { ok: true, error: '', state: emptyHistory() };
  }
  return parseHistoryText(text);
}

export function saveHistory(filesDir: string, state: HistoryState): LibraryWrite {
  return writeLibrary(libraryPath(filesDir, CONNECTION_HISTORY_FILE), JSON.stringify(state));
}

export function loadFavorites(filesDir: string): FavoritesLoad {
  const path: string = libraryPath(filesDir, CONNECTION_FAVORITES_FILE);
  if (path.length === 0) {
    return { ok: false, error: '应用文件目录不可用', state: emptyFavorites() };
  }
  const text: string = readLibrary(path);
  if (text.trim().length === 0) {
    return { ok: true, error: '', state: emptyFavorites() };
  }
  return parseFavoritesText(text);
}

export function saveFavorites(filesDir: string, state: FavoritesState): LibraryWrite {
  return writeLibrary(libraryPath(filesDir, CONNECTION_FAVORITES_FILE), JSON.stringify(state));
}

/** One snapshot from the extension; malformed existing files are left untouched. */
export function recordHistorySnapshot(filesDir: string, rows: ConnectionRow[],
  nowMs: number): LibraryWrite {
  const loaded: HistoryLoad = loadHistory(filesDir);
  if (!loaded.ok) {
    return { ok: false, error: loaded.error };
  }
  return saveHistory(filesDir, mergeHistory(loaded.state, rows, nowMs, CONNECTION_HISTORY_LIMIT));
}
