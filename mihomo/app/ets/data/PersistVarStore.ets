/**
 * Small literal variable store for the "data persistence" page.
 *
 * The input contract is intentionally narrow: one `name=value` line whose value
 * starts with the literal `pt_key=<non-empty>;pt_pin=<non-empty>;` pair. The
 * parser only applies the requested regular expression; it does not trim,
 * rewrite, or validate the cookie itself. A successful parse is persisted as
 * one `<name>.json` file containing exactly the two requested fields.
 *
 * IO is behind a seam so the parser and JSON document contract can be tested
 * with Node without starting an ArkUI page or touching a device filesystem.
 */
import fs from '@ohos.file.fs';
import { captureDir } from './MitmRecords';

export const PERSIST_VAR_PATTERN: string =
  '^(?<name>\\w+)=(?<value>pt_key=[^;]+;pt_pin=[^;]+;)$';
export const PERSIST_VAR_FORMAT_ERROR: string =
  '格式错误，要求：变量名=pt_key=xxx;pt_pin=xxx;';
export const PERSIST_VAR_SUBDIR: string = 'persist/vars';

export interface PersistVar {
  varName: string;
  varValue: string;
}

export interface PersistVarParseResult {
  ok: boolean;
  value: PersistVar | null;
  text: string;
}

export interface PersistVarApplyResult {
  ok: boolean;
  value: PersistVar | null;
  text: string;
  path: string;
}

/** IO seam; DevicePersistVarIo is the real adapter. */
export interface PersistVarIo {
  exists(path: string): boolean;
  ensureDir(path: string): void;
  writeText(path: string, text: string): void;
  readText(path: string): string;
  list(path: string): string[];
}

export class DevicePersistVarIo implements PersistVarIo {
  exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (err) {
      return false;
    }
  }

  ensureDir(path: string): void {
    try {
      fs.mkdirSync(path, true);
    } catch (err) {
      // An existing directory is the normal case; writeText surfaces a real error.
    }
  }

  writeText(path: string, text: string): void {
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
      // 0 replaces an existing destination; 1 would reject a second save.
      fs.moveFileSync(tmp, path, 0);
    } catch (err) {
      throw err as Error;
    }
  }

  readText(path: string): string {
    try {
      return this.exists(path) ? fs.readTextSync(path) : '';
    } catch (err) {
      return '';
    }
  }

  list(path: string): string[] {
    try {
      return fs.listFileSync(path);
    } catch (err) {
      return [];
    }
  }
}

export function persistVarRoot(filesDir: string): string {
  return `${captureDir(filesDir)}/${PERSIST_VAR_SUBDIR}`;
}

export function persistVarPath(filesDir: string, varName: string): string {
  return `${persistVarRoot(filesDir)}/${varName}.json`;
}

/**
 * Applies the literal named-group expression and returns either the exact JSON
 * document or the required one-line format error. No cookie validation is
 * performed here.
 */
export function parsePersistVar(input: string): PersistVarParseResult {
  const match: RegExpExecArray | null = new RegExp(PERSIST_VAR_PATTERN).exec(input);
  if (match === null || match.groups === undefined) {
    return { ok: false, value: null, text: PERSIST_VAR_FORMAT_ERROR };
  }
  // The expression's first two captures are the named `name` and `value`
  // groups. ArkTS forbids property access on RegExp's groups record, so use
  // the equivalent fixed capture positions.
  const name: string = match[1];
  const value: string = match[2];
  const parsed: PersistVar = { varName: name, varValue: value };
  return { ok: true, value: parsed, text: JSON.stringify(parsed) };
}

/**
 * Parses and, only when the expression matched, atomically writes one JSON
 * document. Parse failures never touch the filesystem.
 */
export function savePersistVarWith(io: PersistVarIo, filesDir: string, input: string): PersistVarApplyResult {
  const parsed: PersistVarParseResult = parsePersistVar(input);
  if (!parsed.ok || parsed.value === null) {
    return { ok: false, value: null, text: PERSIST_VAR_FORMAT_ERROR, path: '' };
  }
  const path: string = persistVarPath(filesDir, parsed.value.varName);
  try {
    io.ensureDir(persistVarRoot(filesDir));
    io.writeText(path, parsed.text);
  } catch (err) {
    return {
      ok: false,
      value: parsed.value,
      text: `保存失败：${err instanceof Error ? err.message : String(err)}`,
      path: ''
    };
  }
  return { ok: true, value: parsed.value, text: parsed.text, path: path };
}

export function savePersistVar(filesDir: string, input: string): PersistVarApplyResult {
  return savePersistVarWith(new DevicePersistVarIo(), filesDir, input);
}

function readPersistVar(text: string): PersistVar | null {
  if (text.length === 0) {
    return null;
  }
  let raw: Record<string, Object>;
  try {
    const parsed: Object | null = JSON.parse(text) as Object | null;
    if (parsed === null || typeof parsed !== 'object') {
      return null;
    }
    raw = parsed as Record<string, Object>;
  } catch (err) {
    return null;
  }
  const name: Object | undefined = raw['varName'];
  const value: Object | undefined = raw['varValue'];
  if (typeof name !== 'string' || typeof value !== 'string') {
    return null;
  }
  return { varName: name as string, varValue: value as string };
}

/** Lists valid saved documents by variable name; malformed files are ignored. */
export function loadPersistVarsWith(io: PersistVarIo, filesDir: string): PersistVar[] {
  const root: string = persistVarRoot(filesDir);
  const names: string[] = io.list(root);
  const result: PersistVar[] = [];
  for (let i = 0; i < names.length; i++) {
    const fileName: string = names[i];
    if (!fileName.endsWith('.json')) {
      continue;
    }
    const row: PersistVar | null = readPersistVar(io.readText(`${root}/${fileName}`));
    if (row !== null) {
      result.push(row);
    }
  }
  result.sort((a: PersistVar, b: PersistVar): number => a.varName.localeCompare(b.varName));
  return result;
}

export function loadPersistVars(filesDir: string): PersistVar[] {
  return loadPersistVarsWith(new DevicePersistVarIo(), filesDir);
}
