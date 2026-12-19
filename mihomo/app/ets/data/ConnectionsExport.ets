/**
 * Streaming CSV export for the live connection table.
 *
 * P3 asks the export to be streamed instead of building one large string; each
 * row is appended with writeSync so memory stays at O(row) regardless of table
 * size. Files live under `<filesDir>/exports/` in the app sandbox.
 *
 * P3 history-data retention: exports are kept only for the most recent
 * `RETAIN_EXPORTS` files (newest first by the timestamp in the filename) and
 * any older file older than `RETAIN_DAYS` is removed. The policy runs after
 * every successful export so the sandbox directory never grows without bound;
 * a cleanup failure never fails the export itself.
 */
import fs from '@ohos.file.fs';
import {
  ConnectionRow,
  connectionCsvHeader,
  toCsvLine
} from './ConnectionsModel';

export interface ExportResult {
  ok: boolean;
  path: string;
  error: string;
}

/** How many recent CSV exports to keep. */
export const RETAIN_EXPORTS = 20;
/** How many days an export may stay before it is pruned. */
export const RETAIN_DAYS = 7;

export interface CleanupResult {
  removed: number;
  kept: number;
  error: string;
}

function pad2(value: number): string {
  return value < 10 ? '0' + value.toString() : value.toString();
}

/** `connections-YYYYMMDD-HHMMSS.csv`; caller passes a Date for testability. */
export function exportFileName(now: Date): string {
  return 'connections-' + now.getFullYear().toString() + pad2(now.getMonth() + 1) +
    pad2(now.getDate()) + '-' + pad2(now.getHours()) + pad2(now.getMinutes()) +
    pad2(now.getSeconds()) + '.csv';
}

/** Parse the export timestamp back out of `connections-YYYYMMDD-HHMMSS.csv`. */
export function parseExportFileTime(fileName: string): number {
  const match = fileName.match(/^connections-(\d{8})-(\d{6})\.csv$/);
  if (!match) {
    return 0;
  }
  const d = match[1];
  const t = match[2];
  const year = Number(d.substring(0, 4));
  const month = Number(d.substring(4, 6)) - 1;
  const day = Number(d.substring(6, 8));
  const hour = Number(t.substring(0, 2));
  const minute = Number(t.substring(2, 4));
  const second = Number(t.substring(4, 6));
  return new Date(year, month, day, hour, minute, second).getTime();
}

/**
 * Enforce the export retention policy inside `<filesDir>/exports/`.
 * Keeps the newest `RETAIN_EXPORTS` files and removes anything older than
 * `RETAIN_DAYS` days. `nowMs` is injectable for tests.
 */
export function cleanupOldExports(filesDir: string, nowMs: number): CleanupResult {
  if (filesDir.length === 0) {
    return { removed: 0, kept: 0, error: '应用文件目录不可用' };
  }
  const targetDir = filesDir + '/exports';
  let removed = 0;
  let kept = 0;
  let error = '';
  try {
    if (!fs.accessSync(targetDir)) {
      return { removed: 0, kept: 0, error: '' };
    }
    const entries = fs.listFileSync(targetDir);
    // Newest first so the retention cap keeps the most recent exports.
    const csvFiles: string[] = [];
    for (let i = 0; i < entries.length; i++) {
      if (entries[i].endsWith('.csv')) {
        csvFiles.push(entries[i]);
      }
    }
    csvFiles.sort((a, b) => parseExportFileTime(b) - parseExportFileTime(a));
    const cutoffMs = nowMs - RETAIN_DAYS * 24 * 60 * 60 * 1000;
    for (let i = 0; i < csvFiles.length; i++) {
      const name = csvFiles[i];
      const timeMs = parseExportFileTime(name);
      const tooOld = timeMs > 0 && timeMs < cutoffMs;
      const beyondCap = i >= RETAIN_EXPORTS;
      if (tooOld || beyondCap) {
        try {
          fs.unlinkSync(targetDir + '/' + name);
          removed++;
        } catch (unlinkErr) {
          const msg = unlinkErr instanceof Error ? unlinkErr.message : String(unlinkErr);
          error = msg;
        }
      } else {
        kept++;
      }
    }
  } catch (listErr) {
    const msg = listErr instanceof Error ? listErr.message : String(listErr);
    error = msg;
  }
  return { removed, kept, error };
}

export function writeConnectionsCsv(rows: ConnectionRow[], filesDir: string, fileName: string): ExportResult {
  if (filesDir.length === 0) {
    return { ok: false, path: '', error: '应用文件目录不可用' };
  }
  const targetDir = filesDir + '/exports';
  try {
    if (!fs.accessSync(targetDir)) {
      fs.mkdirSync(targetDir);
    }
  } catch (mkdirErr) {
    // mkdir races and "already exists" are both fine; only a missing dir at open matters.
  }
  const path = targetDir + '/' + fileName;
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, connectionCsvHeader() + '\n');
      for (let i = 0; i < rows.length; i++) {
        fs.writeSync(file.fd, toCsvLine(rows[i]) + '\n');
      }
    } finally {
      fs.closeSync(file);
    }
    // Best effort: an export that succeeded is still a success when retention
    // cannot list/unlink older files.
    cleanupOldExports(filesDir, Date.now());
    return { ok: true, path: path, error: '' };
  } catch (writeErr) {
    const message = writeErr instanceof Error ? writeErr.message : String(writeErr);
    return { ok: false, path: path, error: message };
  }
}
