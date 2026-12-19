/**
 * Module package store (P4 plugin packages).
 *
 * Each module is one file: `<filesDir>/mihomo/modules/<id>.mod`, whose first line
 * is a tab-separated header and whose remaining lines are the original module
 * text. `index.txt` lists the ids in insertion order. The IO object is injected
 * so host tests can pin save/load/toggle/remove without a device.
 */
import {
  ModuleCounts,
  ModuleMeta,
  ModuleParseResult,
  moduleCountsLine,
  moduleId,
  moduleSourceHash,
  parseModuleText
} from './ModulePackage';

export interface ModuleIo {
  readText(path: string): string | null;
  writeText(path: string, text: string): void;
  remove(path: string): void;
}

export interface StoredModule {
  id: string;
  meta: ModuleMeta;
  enabled: boolean;
  source: string;
  /** SHA-256 of `source`; empty for pasted modules and headers written before it existed. */
  sourceHash: string;
  /** Version pin: online updates must not replace this module. */
  pinned: boolean;
  updatedAt: number;
  counts: ModuleCounts;
  raw: string;
}

export interface ModuleRow {
  id: string;
  name: string;
  version: string;
  author: string;
  enabled: boolean;
  detail: string;
  source: string;
  /** First 12 hex characters of the source hash; empty when unknown. */
  sourceHash: string;
  pinned: boolean;
  /** Declared `[Argument]` entries; 0 when the module has none. */
  arguments: number;
}

export interface ModuleSaveResult {
  ok: boolean;
  error: string;
  module: StoredModule | null;
}

export const MODULE_INDEX_FILE = 'index.txt';
export const MODULE_EXT = '.mod';

export function moduleDir(filesDir: string): string {
  return filesDir + '/mihomo/modules';
}

function sanitizeField(value: string): string {
  return value.replace(/[\t\r\n]/g, ' ');
}

function emptyCounts(): ModuleCounts {
  return { scripts: 0, rules: 0, dns: 0, hosts: 0, rewrites: 0, mitmHosts: 0, arguments: 0, otherLines: 0 };
}

/** One-line header: id, enabled, source, updatedAt, counts, meta fields, source hash and pin. */
export function serializeModule(record: StoredModule): string {
  const header = [
    record.id,
    record.enabled ? '1' : '0',
    sanitizeField(record.source),
    record.updatedAt.toString(),
    record.counts.scripts.toString(),
    record.counts.rules.toString(),
    record.counts.rewrites.toString(),
    record.counts.mitmHosts.toString(),
    record.counts.otherLines.toString(),
    sanitizeField(record.meta.name),
    sanitizeField(record.meta.desc),
    sanitizeField(record.meta.author),
    sanitizeField(record.meta.version),
    // Appended after the 13 legacy fields so headers written before `dns` existed still load
    // (missing 14th field = 0 DNS entries) and older readers keep seeing the fields they know.
    // `hosts` follows the same rule as the 15th field.
    record.counts.dns.toString(),
    record.counts.hosts.toString(),
    // `arguments` is the 16th field; records written before it existed read 0.
    (record.counts.arguments === undefined ? 0 : record.counts.arguments).toString(),
    // 17th: SHA-256 of the download URL ('' when the module was pasted or predates the field).
    record.sourceHash === undefined ? '' : record.sourceHash,
    // 18th: '1' when the user pinned the version, so updates cannot replace it.
    record.pinned === true ? '1' : '0'
  ];
  return header.join('\t') + '\n' + record.raw;
}

function toInt(text: string): number {
  const value = Number.parseInt(text, 10);
  return Number.isNaN(value) ? 0 : value;
}

export function parseStoredModule(text: string): StoredModule | null {
  const newline = text.indexOf('\n');
  if (newline <= 0) {
    return null;
  }
  const fields = text.substring(0, newline).split('\t');
  if (fields.length < 13) {
    return null;
  }
  const counts = emptyCounts();
  counts.scripts = toInt(fields[4]);
  counts.rules = toInt(fields[5]);
  counts.rewrites = toInt(fields[6]);
  counts.mitmHosts = toInt(fields[7]);
  counts.otherLines = toInt(fields[8]);
  counts.dns = fields.length >= 14 ? toInt(fields[13]) : 0;
  counts.hosts = fields.length >= 15 ? toInt(fields[14]) : 0;
  counts.arguments = fields.length >= 16 ? toInt(fields[15]) : 0;
  return {
    id: fields[0],
    enabled: fields[1] === '1',
    source: fields[2],
    sourceHash: fields.length >= 17 ? fields[16].trim() : '',
    pinned: fields.length >= 18 && fields[17] === '1',
    updatedAt: toInt(fields[3]),
    counts: counts,
    meta: { name: fields[9], desc: fields[10], author: fields[11], version: fields[12] },
    raw: text.substring(newline + 1)
  };
}

export function readModuleIndex(io: ModuleIo, dir: string): string[] {
  const text = io.readText(dir + '/' + MODULE_INDEX_FILE);
  if (text === null) {
    return [];
  }
  const lines = text.split('\n');
  const ids: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const id = lines[i].trim();
    if (id.length > 0) {
      ids.push(id);
    }
  }
  return ids;
}

export function writeModuleIndex(io: ModuleIo, dir: string, ids: string[]): void {
  io.writeText(dir + '/' + MODULE_INDEX_FILE, ids.length === 0 ? '' : ids.join('\n') + '\n');
}

function modulePath(dir: string, id: string): string {
  return dir + '/' + id + MODULE_EXT;
}

/** Parses, stores and indexes one module body. Existing ids are overwritten (update). */
export function saveModule(
  io: ModuleIo,
  dir: string,
  raw: string,
  source: string,
  enabled: boolean,
  now: number,
  pinned?: boolean
): ModuleSaveResult {
  const parsed: ModuleParseResult = parseModuleText(raw);
  if (!parsed.ok) {
    return { ok: false, error: parsed.error, module: null };
  }
  const id = moduleId(parsed.meta, raw);
  const record: StoredModule = {
    id: id,
    meta: parsed.meta,
    enabled: enabled,
    source: source,
    sourceHash: moduleSourceHash(source),
    pinned: pinned === true,
    updatedAt: now,
    counts: parsed.counts,
    raw: raw
  };
  io.writeText(modulePath(dir, id), serializeModule(record));
  const ids = readModuleIndex(io, dir);
  if (ids.indexOf(id) < 0) {
    ids.push(id);
    writeModuleIndex(io, dir, ids);
  }
  return { ok: true, error: '', module: record };
}

export function loadModule(io: ModuleIo, dir: string, id: string): StoredModule | null {
  const text = io.readText(modulePath(dir, id));
  return text === null ? null : parseStoredModule(text);
}

export function loadModules(io: ModuleIo, dir: string): StoredModule[] {
  const ids = readModuleIndex(io, dir);
  const modules: StoredModule[] = [];
  for (let i = 0; i < ids.length; i++) {
    const module = loadModule(io, dir, ids[i]);
    if (module !== null) {
      modules.push(module);
    }
  }
  return modules;
}

export function setModuleEnabled(io: ModuleIo, dir: string, id: string, enabled: boolean): boolean {
  const module = loadModule(io, dir, id);
  if (module === null) {
    return false;
  }
  module.enabled = enabled;
  io.writeText(modulePath(dir, id), serializeModule(module));
  return true;
}

/** Toggles the version pin; a pinned module's online update is refused by the page. */
export function setModulePinned(io: ModuleIo, dir: string, id: string, pinned: boolean): boolean {
  const module = loadModule(io, dir, id);
  if (module === null) {
    return false;
  }
  module.pinned = pinned;
  io.writeText(modulePath(dir, id), serializeModule(module));
  return true;
}

export function removeModule(io: ModuleIo, dir: string, id: string): void {
  io.remove(modulePath(dir, id));
  const ids = readModuleIndex(io, dir).filter((value: string) => value !== id);
  writeModuleIndex(io, dir, ids);
}

export function buildModuleRows(modules: StoredModule[]): ModuleRow[] {
  const rows: ModuleRow[] = [];
  for (let i = 0; i < modules.length; i++) {
    const module = modules[i];
    rows.push({
      id: module.id,
      name: module.meta.name,
      version: module.meta.version,
      author: module.meta.author,
      enabled: module.enabled,
      detail: moduleCountsLine(module.counts),
      source: module.source,
      sourceHash: module.sourceHash === undefined ? '' : module.sourceHash,
      pinned: module.pinned === true,
      arguments: module.counts.arguments === undefined ? 0 : module.counts.arguments
    });
  }
  return rows;
}
