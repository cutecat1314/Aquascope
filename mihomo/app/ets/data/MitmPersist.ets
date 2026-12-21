/**
 * Opt-in persistent MITM capture (task book T3.5 extension).
 *
 * The normal capture ring keeps the newest 200 records and deletes the body
 * files of everything it evicts. This module owns the second, deliberate
 * archive: the page writes `persist/rule.json` and the Go proxy appends every
 * exchange whose `METHOD host/path` matches the rule to `persist/archive.jsonl`.
 * The file is bounded by the proxy (oldest complete lines are dropped first).
 *
 * The rule and archive live under the same app-private capture directory as the
 * normal records, so the extension-owned listener sees a rule written by the UI
 * process without an IPC call or a VPN restart. There is no NAPI surface here:
 * the Go side reads the rule file for every finished exchange.
 *
 * The IO seam keeps JSON and path decisions testable under Node; the device
 * adapter is the only code that calls @ohos.file.fs.
 */
import fs from '@ohos.file.fs';
import { captureDir } from './MitmRecords';

export const PERSIST_SUBDIR: string = 'persist';
export const PERSIST_RULE_FILE: string = 'rule.json';
export const PERSIST_ARCHIVE_FILE: string = 'archive.jsonl';
export const PERSIST_DEFAULT_MAX_BYTES: number = 32 * 1024 * 1024;
export const PERSIST_MIN_MAX_BYTES: number = 1 * 1024 * 1024;
export const PERSIST_MAX_MAX_BYTES: number = 128 * 1024 * 1024;
export const PERSIST_PATTERN_LIMIT: number = 512;
/** The browser reads only the tail: an archive may be up to 128 MiB. */
export const PERSIST_ARCHIVE_TAIL_BYTES: number = 512 * 1024;
export const PERSIST_ARCHIVE_PREVIEW_LIMIT: number = 60;

export interface PersistRule {
  enabled: boolean;
  pattern: string;
  maxBytes: number;
}

/** IO seam; the real adapter is DevicePersistIo. */
export interface PersistIo {
  exists(path: string): boolean;
  readText(path: string): string;
  readTail(path: string, maxBytes: number): string;
  ensureDir(path: string): void;
  writeAtomic(path: string, text: string): void;
  size(path: string): number;
  remove(path: string): boolean;
}

export class DevicePersistIo implements PersistIo {
  exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (err) {
      return false;
    }
  }

  readText(path: string): string {
    try {
      return this.exists(path) ? fs.readTextSync(path) : '';
    } catch (err) {
      return '';
    }
  }

  readTail(path: string, maxBytes: number): string {
    try {
      const total: number = this.size(path);
      if (total <= 0 || maxBytes <= 0) {
        return '';
      }
      const length: number = Math.min(total, Math.max(1, Math.floor(maxBytes)));
      const offset: number = total - length;
      return fs.readTextSync(path, { offset: offset, length: length });
    } catch (err) {
      return '';
    }
  }

  ensureDir(path: string): void {
    try {
      fs.mkdirSync(path, true);
    } catch (err) {
      // Already existing is the normal case. A real failure surfaces on write.
    }
  }

  writeAtomic(path: string, text: string): void {
    const tmp: string = `${path}.tmp`;
    try {
      const file = fs.openSync(tmp, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        try {
          fs.closeSync(file.fd);
        } catch (_) {
          // Best-effort close on unwind.
        }
      }
      // Replace the old rule in one step so the proxy never reads half a rule.
      // moveFileSync's third argument 0 overwrites an existing destination.
      fs.moveFileSync(tmp, path, 0);
    } catch (err) {
      throw err as Error;
    }
  }

  size(path: string): number {
    try {
      return this.exists(path) ? Number(fs.statSync(path).size) : 0;
    } catch (err) {
      return 0;
    }
  }

  remove(path: string): boolean {
    if (!this.exists(path)) {
      return true;
    }
    try {
      fs.unlinkSync(path);
      return true;
    } catch (err) {
      return false;
    }
  }
}

export function persistRoot(filesDir: string): string {
  return `${captureDir(filesDir)}/${PERSIST_SUBDIR}`;
}

export function persistRulePath(filesDir: string): string {
  return `${persistRoot(filesDir)}/${PERSIST_RULE_FILE}`;
}

export function persistArchivePath(filesDir: string): string {
  return `${persistRoot(filesDir)}/${PERSIST_ARCHIVE_FILE}`;
}

export function defaultPersistRule(): PersistRule {
  return { enabled: false, pattern: '', maxBytes: PERSIST_DEFAULT_MAX_BYTES };
}

export function clampPersistBytes(value: number): number {
  if (!Number.isFinite(value)) {
    return PERSIST_DEFAULT_MAX_BYTES;
  }
  return Math.max(PERSIST_MIN_MAX_BYTES, Math.min(PERSIST_MAX_MAX_BYTES, Math.floor(value)));
}

/**
 * ArkTS uses JavaScript RegExp for its own rule editor, but the proxy uses Go
 * RE2. These are the common constructs RE2 rejects; catching them here avoids
 * a rule that the page accepts but the proxy silently disables.
 */
export function validatePersistPattern(pattern: string): string {
  const value: string = pattern.trim();
  if (value.length === 0) {
    return '启用持久归档时必须填写匹配正则';
  }
  if (value.length > PERSIST_PATTERN_LIMIT) {
    return `正则过长（最多 ${PERSIST_PATTERN_LIMIT} 字）`;
  }
  if (value.indexOf('(?=') >= 0 || value.indexOf('(?!') >= 0 ||
    value.indexOf('(?<=') >= 0 || value.indexOf('(?<!') >= 0) {
    return 'Go RE2 不支持前瞻/后顾；请改用字符类或分组';
  }
  if (/\\(?:[1-9])/.test(value)) {
    return 'Go RE2 不支持反向引用；请改用分组并调整匹配范围';
  }
  try {
    new RegExp(value);
  } catch (err) {
    return `正则无效：${err instanceof Error ? err.message : String(err)}`;
  }
  return '';
}

export function normalizePersistRule(rule: PersistRule): PersistRule {
  return {
    enabled: rule.enabled === true,
    pattern: typeof rule.pattern === 'string' ? rule.pattern.trim() : '',
    maxBytes: clampPersistBytes(rule.maxBytes)
  };
}

export function validatePersistRule(rule: PersistRule): string {
  const maxError: string = Number.isFinite(rule.maxBytes) &&
    rule.maxBytes >= PERSIST_MIN_MAX_BYTES && rule.maxBytes <= PERSIST_MAX_MAX_BYTES
    ? '' : `归档上限必须在 ${formatBytes(PERSIST_MIN_MAX_BYTES)} 到 ${formatBytes(PERSIST_MAX_MAX_BYTES)} 之间`;
  if (maxError.length > 0) {
    return maxError;
  }
  if (rule.enabled) {
    return validatePersistPattern(rule.pattern);
  }
  return '';
}

function stringField(raw: Record<string, Object>, key: string): string {
  const value: Object | undefined = raw[key];
  return typeof value === 'string' ? value as string : '';
}

function numberField(raw: Record<string, Object>, key: string, fallback: number): number {
  const value: Object | undefined = raw[key];
  return typeof value === 'number' && Number.isFinite(value as number) ? value as number : fallback;
}

/** Parses the rule document; malformed JSON falls back to a disabled rule. */
export function parsePersistRuleText(text: string): PersistRule {
  if (text.length === 0) {
    return defaultPersistRule();
  }
  let raw: Record<string, Object>;
  try {
    const parsed: Object | null = JSON.parse(text) as Object | null;
    if (parsed === null || typeof parsed !== 'object') {
      return defaultPersistRule();
    }
    raw = parsed as Record<string, Object>;
  } catch (err) {
    return defaultPersistRule();
  }
  return normalizePersistRule({
    enabled: raw['enabled'] === true,
    pattern: stringField(raw, 'pattern'),
    maxBytes: numberField(raw, 'maxBytes', PERSIST_DEFAULT_MAX_BYTES)
  });
}

export class PersistSaveResult {
  ok: boolean = false;
  error: string = '';
}

export class ArchivedRecord {
  id: string = '';
  savedAt: number = 0;
  method: string = '';
  host: string = '';
  path: string = '';
  status: number = 0;
  durationMs: number = 0;
  reqBytes: number = 0;
  respBytes: number = 0;
  tunneled: boolean = false;
  truncated: boolean = false;
}

export class PersistArchivePreview {
  records: ArchivedRecord[] = [];
  fileBytes: number = 0;
  truncated: boolean = false;
  error: string = '';
}

function boolField(raw: Record<string, Object>, key: string): boolean {
  return raw[key] === true;
}

function archivedRecord(raw: Record<string, Object>, savedAt: number): ArchivedRecord {
  const record = new ArchivedRecord();
  record.id = stringField(raw, 'id');
  record.savedAt = savedAt;
  record.method = stringField(raw, 'method');
  record.host = stringField(raw, 'host');
  record.path = stringField(raw, 'path');
  record.status = Math.floor(numberField(raw, 'status', 0));
  record.durationMs = numberField(raw, 'durationMs', 0);
  record.reqBytes = numberField(raw, 'reqBytes', 0);
  record.respBytes = numberField(raw, 'respBytes', 0);
  record.tunneled = boolField(raw, 'tunneled');
  record.truncated = boolField(raw, 'truncated');
  return record;
}

/**
 * Parses the newest complete JSONL lines from an archive tail. The caller may
 * pass only the file's tail: `truncated` drops the first (possibly partial)
 * line, and a line without a final newline is never treated as complete.
 */
export function parsePersistArchiveText(text: string, fileBytes: number, tailBytes: number,
  limit: number): PersistArchivePreview {
  const preview = new PersistArchivePreview();
  preview.fileBytes = Math.max(0, Math.floor(fileBytes));
  preview.truncated = preview.fileBytes > Math.max(0, Math.floor(tailBytes));
  if (text.length === 0) {
    return preview;
  }
  const lines: string[] = text.split('\n');
  if (preview.truncated && lines.length > 0) {
    lines.shift();
  }
  if (!text.endsWith('\n') && lines.length > 0) {
    lines.pop();
  }
  const max: number = limit > 0 ? Math.floor(limit) : PERSIST_ARCHIVE_PREVIEW_LIMIT;
  for (let i = lines.length - 1; i >= 0 && preview.records.length < max; i--) {
    const line: string = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    let raw: Record<string, Object>;
    try {
      const parsed: Object | null = JSON.parse(line) as Object | null;
      if (parsed === null || typeof parsed !== 'object') {
        continue;
      }
      raw = parsed as Record<string, Object>;
      const recordValue: Object | undefined = raw['record'];
      if (recordValue === undefined || recordValue === null || typeof recordValue !== 'object') {
        continue;
      }
      preview.records.push(archivedRecord(recordValue as Record<string, Object>,
        numberField(raw, 'savedAt', 0)));
    } catch (err) {
      // One torn line (for example after a crash) must not hide the rest.
    }
  }
  if (preview.records.length === 0) {
    preview.error = '归档尾部没有可解析的完整记录。';
  }
  return preview;
}

export function loadPersistArchivePreviewWith(io: PersistIo, filesDir: string,
  limit: number): PersistArchivePreview {
  const preview = new PersistArchivePreview();
  try {
    const path: string = persistArchivePath(filesDir);
    preview.fileBytes = io.size(path);
    if (preview.fileBytes <= 0) {
      return preview;
    }
    const tail: string = io.readTail(path, PERSIST_ARCHIVE_TAIL_BYTES);
    return parsePersistArchiveText(tail, preview.fileBytes, PERSIST_ARCHIVE_TAIL_BYTES, limit);
  } catch (err) {
    preview.error = `读取归档失败：${err instanceof Error ? err.message : String(err)}`;
    return preview;
  }
}

export function loadPersistRuleWith(io: PersistIo, filesDir: string): PersistRule {
  try {
    return parsePersistRuleText(io.readText(persistRulePath(filesDir)));
  } catch (err) {
    return defaultPersistRule();
  }
}

export function savePersistRuleWith(io: PersistIo, filesDir: string, rule: PersistRule): PersistSaveResult {
  const result = new PersistSaveResult();
  const normalized: PersistRule = normalizePersistRule(rule);
  const error: string = validatePersistRule(normalized);
  if (error.length > 0) {
    result.error = error;
    return result;
  }
  try {
    io.ensureDir(persistRoot(filesDir));
    io.writeAtomic(persistRulePath(filesDir), JSON.stringify(normalized));
    result.ok = true;
  } catch (err) {
    result.error = `保存归档规则失败：${err instanceof Error ? err.message : String(err)}`;
  }
  return result;
}

export function persistArchiveSizeWith(io: PersistIo, filesDir: string): number {
  try {
    return io.size(persistArchivePath(filesDir));
  } catch (err) {
    return 0;
  }
}

export function clearPersistArchiveWith(io: PersistIo, filesDir: string): boolean {
  try {
    const archive: string = persistArchivePath(filesDir);
    if (!io.exists(archive)) {
      return true;
    }
    return io.remove(archive);
  } catch (err) {
    return false;
  }
}

export function loadPersistRule(filesDir: string): PersistRule {
  return loadPersistRuleWith(new DevicePersistIo(), filesDir);
}

export function loadPersistArchivePreview(filesDir: string, limit: number): PersistArchivePreview {
  return loadPersistArchivePreviewWith(new DevicePersistIo(), filesDir, limit);
}

export function savePersistRule(filesDir: string, rule: PersistRule): PersistSaveResult {
  return savePersistRuleWith(new DevicePersistIo(), filesDir, rule);
}

export function persistArchiveSize(filesDir: string): number {
  return persistArchiveSizeWith(new DevicePersistIo(), filesDir);
}

export function clearPersistArchive(filesDir: string): boolean {
  return clearPersistArchiveWith(new DevicePersistIo(), filesDir);
}

export function formatBytes(bytes: number): string {
  const value: number = Number.isFinite(bytes) && bytes > 0 ? Math.floor(bytes) : 0;
  if (value < 1024) {
    return `${value} B`;
  }
  if (value < 1024 * 1024) {
    return `${(value / 1024).toFixed(1)} KiB`;
  }
  return `${(value / (1024 * 1024)).toFixed(1)} MiB`;
}
