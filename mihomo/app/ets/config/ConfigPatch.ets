/**
 * P2 PATCH /configs field mapping: schema key -> request body, and GET /configs
 * JSON -> current form values. Pure module (no ArkUI, no http) so the host node
 * tests and the entry copy exercise exactly the same code.
 *
 * The kernel's PATCH schema is a fixed subset of the config
 * (mihomo/.tools/src/mihomo/hub/route/configs.go configSchema): flat keys such as
 * "mode"/"mixed-port" and the nested "tun" object; dns is not part of it, so a
 * dns field can never be shipped through this builder. The UI never assembles
 * that JSON by hand.
 */
import { ConfigField, CONFIG_SCHEMA, findConfigField, validateConfigValue } from './ConfigSchema';

export interface ConfigUpdate {
  key: string;
  value: string;
}

export interface ConfigPatchResult {
  ok: boolean;
  /** PATCH /configs body when ok. */
  body: string;
  /** Rejection reason when not ok. */
  reason: string;
}

/** Values the renderer shows in the form; numbers/booleans stay typed. */
export interface KernelConfigValues {
  mode: string;
  mixedPort: number;
  allowLan: boolean;
  ipv6: boolean;
  logLevel: string;
  tunEnable: boolean;
  tunStack: string;
  tunMtu: number;
  dnsNameserver: string;
}

export interface KernelConfigParse {
  ok: boolean;
  values?: KernelConfigValues;
  reason: string;
}

function reject(reason: string): ConfigPatchResult {
  return { ok: false, body: '', reason: reason };
}

function encodedValue(field: ConfigField, value: string): string {
  if (field.type === 'number' || field.type === 'boolean') {
    return value;
  }
  return JSON.stringify(value);
}

function schemaDefault(key: string): string {
  for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
    if (CONFIG_SCHEMA[i].key === key) { return CONFIG_SCHEMA[i].defaultValue; }
  }
  return '';
}

function readString(value: Object | undefined, fallback: string): string {
  if (value !== undefined && value !== null && typeof value === 'string') {
    return value as string;
  }
  return fallback;
}

function readNumber(value: Object | undefined, fallback: number): number {
  if (value !== undefined && value !== null && typeof value === 'number') {
    return value as number;
  }
  return fallback;
}

function readBoolean(value: Object | undefined, fallback: boolean): boolean {
  if (value !== undefined && value !== null && typeof value === 'boolean') {
    return value as boolean;
  }
  return fallback;
}

/**
 * Turns validated edits into one PATCH /configs body.
 *
 * Shape rules the kernel enforces: the body is a partial config, flat keys stay
 * flat ({"mixed-port":7890}) and dotted keys nest one level ({"tun":{"mtu":1400}}).
 * Every key must be a schema field whose `apply` is 'patch'; anything else is
 * rejected before an HTTP call, so a typo or a reload-only field cannot silently
 * reach the kernel.
 */
export function buildConfigPatch(updates: ConfigUpdate[]): ConfigPatchResult {
  if (updates.length === 0) {
    return reject('没有需要提交的修改');
  }
  const tops: string[] = [];
  const groupKeys: Map<string, string[]> = new Map<string, string[]>();
  const groupValues: Map<string, string[]> = new Map<string, string[]>();
  const groupFields: Map<string, ConfigField[]> = new Map<string, ConfigField[]>();
  const seen: Set<string> = new Set<string>();

  for (let i = 0; i < updates.length; i++) {
    const update = updates[i];
    if (seen.has(update.key)) {
      return reject(`重复的配置项：${update.key}`);
    }
    seen.add(update.key);
    const field = findConfigField(update.key);
    if (field === null) {
      return reject(`未知配置项：${update.key}`);
    }
    if (field.apply !== 'patch') {
      return reject(`${field.title}需要整份配置重载，表单不能直接 PATCH`);
    }
    const checked = validateConfigValue(field, update.value);
    if (!checked.ok) {
      return reject(checked.reason);
    }
    const dot: number = update.key.indexOf('.');
    const top: string = dot < 0 ? update.key : update.key.substring(0, dot);
    let keys: string[] | undefined = groupKeys.get(top);
    let values: string[] | undefined = groupValues.get(top);
    let fields: ConfigField[] | undefined = groupFields.get(top);
    if (keys === undefined || values === undefined || fields === undefined) {
      keys = [];
      values = [];
      fields = [];
      groupKeys.set(top, keys);
      groupValues.set(top, values);
      groupFields.set(top, fields);
      tops.push(top);
    }
    keys.push(update.key);
    values.push(checked.value);
    fields.push(field);
  }

  let body: string = '{';
  let firstTop: boolean = true;
  for (let t = 0; t < tops.length; t++) {
    const top: string = tops[t];
    const keys: string[] | undefined = groupKeys.get(top);
    const values: string[] | undefined = groupValues.get(top);
    const fields: ConfigField[] | undefined = groupFields.get(top);
    if (keys === undefined || values === undefined || fields === undefined) {
      continue;
    }
    if (!firstTop) { body += ','; }
    firstTop = false;
    if (keys.length === 1 && keys[0].indexOf('.') < 0) {
      body += JSON.stringify(keys[0]) + ':' + encodedValue(fields[0], values[0]);
    } else {
      body += JSON.stringify(top) + ':{';
      for (let k = 0; k < keys.length; k++) {
        const dot: number = keys[k].indexOf('.');
        const sub: string = dot < 0 ? keys[k] : keys[k].substring(dot + 1);
        if (k > 0) { body += ','; }
        body += JSON.stringify(sub) + ':' + encodedValue(fields[k], values[k]);
      }
      body += '}';
    }
  }
  body += '}';
  return { ok: true, body: body, reason: '' };
}

/**
 * Parses the GET /configs JSON into the typed values the form needs.
 *
 * The response is a plain JSON object whose top-level keys contain hyphens
 * ("mixed-port"), which ArkTS cannot read through a declared interface property
 * access; a Record view keeps the parse implementation-defined-free. Missing or
 * mismatched values fall back to the schema default instead of failing the page.
 */
export function parseKernelConfigText(text: string): KernelConfigParse {
  let raw: Record<string, Object>;
  try {
    raw = JSON.parse(text) as Record<string, Object>;
  } catch (err) {
    return { ok: false, reason: '控制器返回的配置不是合法 JSON' };
  }

  let tun: Record<string, Object> | null = null;
  const tunRaw: Object | undefined = raw['tun'];
  if (tunRaw !== undefined && tunRaw !== null && typeof tunRaw === 'object') {
    tun = tunRaw as Record<string, Object>;
  }

  let dns: Record<string, Object> | null = null;
  const dnsRaw: Object | undefined = raw['dns'];
  if (dnsRaw !== undefined && dnsRaw !== null && typeof dnsRaw === 'object') {
    dns = dnsRaw as Record<string, Object>;
  }

  let nameserver: string = schemaDefault('dns.nameserver');
  if (dns !== null) {
    const servers: Object | undefined = dns['nameserver'];
    if (servers !== undefined && servers !== null && Array.isArray(servers)) {
      const joined: string = (servers as Object[]).join(',');
      if (joined.length > 0) { nameserver = joined; }
    }
  }

  const values: KernelConfigValues = {
    mode: readString(raw['mode'], schemaDefault('mode')),
    mixedPort: readNumber(raw['mixed-port'], parseInt(schemaDefault('mixed-port'), 10)),
    allowLan: readBoolean(raw['allow-lan'], schemaDefault('allow-lan') === 'true'),
    ipv6: readBoolean(raw['ipv6'], schemaDefault('ipv6') === 'true'),
    logLevel: readString(raw['log-level'], schemaDefault('log-level')),
    tunEnable: readBoolean(tun === null ? undefined : tun['enable'],
      schemaDefault('tun.enable') === 'true'),
    tunStack: readString(tun === null ? undefined : tun['stack'], schemaDefault('tun.stack')),
    tunMtu: readNumber(tun === null ? undefined : tun['mtu'], parseInt(schemaDefault('tun.mtu'), 10)),
    dnsNameserver: nameserver
  };
  return { ok: true, values: values, reason: '' };
}

/** One schema key -> its string form for the form renderer. */
export function valueForField(key: string, values: KernelConfigValues): string {
  switch (key) {
    case 'mode': return values.mode;
    case 'mixed-port': return String(values.mixedPort);
    case 'allow-lan': return values.allowLan ? 'true' : 'false';
    case 'ipv6': return values.ipv6 ? 'true' : 'false';
    case 'log-level': return values.logLevel;
    case 'tun.enable': return values.tunEnable ? 'true' : 'false';
    case 'tun.stack': return values.tunStack;
    case 'tun.mtu': return String(values.tunMtu);
    case 'dns.nameserver': return values.dnsNameserver;
    default: return '';
  }
}

/**
 * Raw HTTP/1.1 request for the local controller.
 *
 * Why a hand-written request instead of http.request: the ArkTS http module only
 * exposes RequestMethod.PATCH from API 26, while this app must keep compiling and
 * running at the API 20 floor. A loopback request to 127.0.0.1 is fully inside our
 * sandbox, so the wire format is assembled here (and covered by the host test)
 * instead of depending on a controller API the floor cannot use.
 * Every field that reaches this builder is ASCII: enum values, numbers and the
 * DNS pattern in ConfigSchema; body.length is therefore also the byte length.
 */
export function buildPatchRequest(host: string, port: number, path: string, secret: string,
  body: string): string {
  return `PATCH ${path} HTTP/1.1\r\n` +
    `Host: ${host}:${port}\r\n` +
    `Authorization: Bearer ${secret}\r\n` +
    'Content-Type: application/json\r\n' +
    `Content-Length: ${body.length}\r\n` +
    'Connection: close\r\n\r\n' +
    body;
}

/** Status code of the first response line, 0 when the line is not HTTP/1.x. */
export function parseHttpStatus(line: string): number {
  const parts: string[] = line.split(' ');
  if (parts.length < 2 || !parts[0].startsWith('HTTP/1.')) {
    return 0;
  }
  const code: number = parseInt(parts[1], 10);
  return Number.isNaN(code) ? 0 : code;
}
