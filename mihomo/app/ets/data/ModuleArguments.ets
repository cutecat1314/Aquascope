/**
 * Stored `[Argument]` values for a module, and the pure rules that turn
 * "declared + stored" into the `$argument` object a module script sees.
 *
 * Values stay strings: Surge and Loon both hand scripts string values, and a
 * switch is read as `"true"` / `"false"`. Nothing here touches the filesystem —
 * the caller injects an `ArgumentIo`, so the same rules run on device and in
 * the node tests. The engine (`mihomo-bridge/script`) validates the map again
 * before a script runs; the limits below mirror it so the app never writes a
 * manifest the proxy would refuse.
 */
import {
  MODULE_ARGUMENT_MAX_KEY_LENGTH,
  ModuleArgument,
  isModuleArgumentNumber
} from './ModulePackage';

/** Mirrors `MaxArgumentValueLen` in mihomo/core/mihomo-bridge/script/engine.go. */
export const ARGUMENT_MAX_VALUE_LENGTH: number = 4096;
/** Mirrors `MaxArgumentKeyLen`. */
export const ARGUMENT_MAX_KEY_LENGTH: number = MODULE_ARGUMENT_MAX_KEY_LENGTH;
/** Mirrors `MaxArgumentKeys`; `MODULE_MAX_ARGUMENTS` (32) is the tighter app-side cap. */
export const ARGUMENT_MAX_KEYS: number = 64;

export interface ArgumentIo {
  readText(path: string): string | null;
  writeText(path: string, text: string): void;
}

export interface ArgumentNormalization {
  /** One entry per declared key; rejected values fall back to the default. */
  values: Record<string, string>;
  /** Declared keys whose stored value was not acceptable. */
  rejected: string[];
}

export function defaultArgumentValues(args: ModuleArgument[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (let i = 0; i < args.length; i++) {
    out[args[i].key] = args[i].defaultValue;
  }
  return out;
}

/** Canonical value, or null when `value` is not acceptable for `arg`. */
export function normalizeArgumentValue(arg: ModuleArgument, value: string): string | null {
  if (value.length > ARGUMENT_MAX_VALUE_LENGTH) {
    return null;
  }
  if (arg.type === 'boolean') {
    const normalized: string = value.trim().toLowerCase();
    return normalized === 'true' || normalized === 'false' ? normalized : null;
  }
  if (arg.kind === 'select') {
    return arg.options.indexOf(value) >= 0 ? value : null;
  }
  if (arg.type === 'number') {
    return isModuleArgumentNumber(value) ? value.trim() : null;
  }
  return value;
}

/** '' when acceptable, otherwise the reason shown next to the field. */
export function validateArgumentValue(arg: ModuleArgument, value: string): string {
  if (value.length > ARGUMENT_MAX_VALUE_LENGTH) {
    return `超过 ${ARGUMENT_MAX_VALUE_LENGTH} 字符上限`;
  }
  if (arg.type === 'boolean') {
    const normalized: string = value.trim().toLowerCase();
    return normalized === 'true' || normalized === 'false' ? '' : '只能是 true 或 false';
  }
  if (arg.kind === 'select') {
    return arg.options.indexOf(value) >= 0 ? '' : `不在选项内（${arg.options.join(' | ')}）`;
  }
  if (arg.type === 'number') {
    return isModuleArgumentNumber(value) ? '' : '必须是数字';
  }
  return '';
}

/**
 * Declared + stored -> effective values. Only declared keys survive, so a
 * module update that drops an argument also drops its stale value; a stored
 * value that no longer fits the declaration falls back to the default and is
 * reported through `rejected` instead of failing the whole module.
 */
export function normalizeArgumentValues(
  args: ModuleArgument[],
  stored: Record<string, string>
): ArgumentNormalization {
  const values: Record<string, string> = {};
  const rejected: string[] = [];
  for (let i = 0; i < args.length; i++) {
    const arg: ModuleArgument = args[i];
    if (arg.key.length > ARGUMENT_MAX_KEY_LENGTH) {
      rejected.push(arg.key);
      continue;
    }
    const raw: string | undefined = stored[arg.key];
    if (raw === undefined) {
      values[arg.key] = arg.defaultValue;
      continue;
    }
    const normalized: string | null = normalizeArgumentValue(arg, raw);
    if (normalized === null) {
      rejected.push(arg.key);
      values[arg.key] = arg.defaultValue;
      continue;
    }
    values[arg.key] = normalized;
  }
  return { values: values, rejected: rejected };
}

/** '' when the map is safe for the engine, otherwise the reason. */
export function validateArgumentMap(values: Record<string, string>): string {
  const keys: string[] = Object.keys(values);
  if (keys.length > ARGUMENT_MAX_KEYS) {
    return `参数超过 ${ARGUMENT_MAX_KEYS} 个上限`;
  }
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    if (key.trim().length === 0) {
      return '参数键名不能为空';
    }
    if (key.length > ARGUMENT_MAX_KEY_LENGTH) {
      return `参数键名 ${key} 超过 ${ARGUMENT_MAX_KEY_LENGTH} 字符`;
    }
    const value: string | undefined = values[key];
    if (value !== undefined && value.length > ARGUMENT_MAX_VALUE_LENGTH) {
      return `参数 ${key} 的值超过 ${ARGUMENT_MAX_VALUE_LENGTH} 字符`;
    }
  }
  return '';
}

/**
 * Tolerant reader for `arguments.json`: anything that is not an object of
 * string / number / boolean values yields an empty map rather than an error,
 * because a damaged file must never stop the module from loading.
 */
export function parseArgumentDocument(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  let parsed: Record<string, Object> | null = null;
  try {
    parsed = JSON.parse(text) as Record<string, Object>;
  } catch (_) {
    return out;
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return out;
  }
  const keys: string[] = Object.keys(parsed);
  for (let i = 0; i < keys.length; i++) {
    const raw: Object | undefined = parsed[keys[i]];
    if (typeof raw === 'string') {
      out[keys[i]] = raw as string;
    } else if (typeof raw === 'number' || typeof raw === 'boolean') {
      out[keys[i]] = String(raw);
    }
  }
  return out;
}

export function serializeArgumentDocument(values: Record<string, string>): string {
  return JSON.stringify(values);
}

/** Next to the module's downloaded scripts: `<filesDir>/mihomo/modules/<id>/arguments.json`. */
export function argumentStorePath(filesDir: string, id: string): string {
  return `${filesDir}/mihomo/modules/${id}/arguments.json`;
}

export function loadArgumentValues(io: ArgumentIo, path: string): Record<string, string> {
  const text: string | null = io.readText(path);
  return text === null ? {} : parseArgumentDocument(text);
}

export function saveArgumentValues(io: ArgumentIo, path: string, values: Record<string, string>): void {
  io.writeText(path, serializeArgumentDocument(values));
}

/** One row of the argument form. */
export interface ArgumentField {
  arg: ModuleArgument;
  value: string;
  /** Non-empty when the stored value was rejected and the default restored. */
  hint: string;
}

/** Form model: declared arguments with their effective values. */
export function buildArgumentFields(
  args: ModuleArgument[],
  stored: Record<string, string>
): ArgumentField[] {
  const normalized: ArgumentNormalization = normalizeArgumentValues(args, stored);
  const fields: ArgumentField[] = [];
  for (let i = 0; i < args.length; i++) {
    const arg: ModuleArgument = args[i];
    const effective: string | undefined = normalized.values[arg.key];
    fields.push({
      arg: arg,
      value: effective === undefined ? arg.defaultValue : effective,
      hint: normalized.rejected.indexOf(arg.key) >= 0 ? '保存的值不合法，已恢复默认值' : ''
    });
  }
  return fields;
}

/** One message per unacceptable field; empty when the form can be saved. */
export function validateArgumentFields(fields: ArgumentField[]): string[] {
  const errors: string[] = [];
  for (let i = 0; i < fields.length; i++) {
    const reason: string = validateArgumentValue(fields[i].arg, fields[i].value);
    if (reason.length > 0) {
      errors.push(`${fields[i].arg.key}：${reason}`);
    }
  }
  return errors;
}

export function collectArgumentValues(fields: ArgumentField[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (let i = 0; i < fields.length; i++) {
    const key: string = fields[i].arg.key;
    if (key.length <= ARGUMENT_MAX_KEY_LENGTH) {
      out[key] = fields[i].value;
    }
  }
  return out;
}
