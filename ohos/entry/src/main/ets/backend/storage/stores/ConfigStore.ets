import fs from '@ohos.file.fs';

export interface PlatformDefaults {
  isDesktop: boolean;
  proxyPassDomains: string[];
}

export interface ConfigLoadResult {
  normalized: Record<string, Object | null>;
  unknownKeys: string[];
}

interface ExternalProxyConfig {
  enabled: boolean;
  capturePacket: boolean;
  host: string;
  port: number | null;
  username: string | null;
  password: string | null;
}

const KNOWN_KEYS: string[] = [
  'port', 'enableSsl', 'startup', 'enableSystemProxy', 'enableDesktop',
  'enableSocks5', 'proxyPassDomains', 'externalProxy', 'appWhitelist',
  'appWhitelistEnabled', 'appBlacklist', 'historyCacheTime', 'enabledHttp2',
  'whitelist', 'blacklist',
];

function asBool(value: Object | undefined, fallback: boolean): boolean {
  return typeof value === 'boolean' ? value as boolean : fallback;
}

function asInt(value: Object | undefined, fallback: number): number {
  return typeof value === 'number' ? Math.trunc(value as number) : fallback;
}

function asStrings(value: Object | undefined): string[] {
  if (!Array.isArray(value)) {
    return [];
  }
  const result: string[] = [];
  for (const item of value as Object[]) {
    if (typeof item === 'string') {
      result.push(item as string);
    }
  }
  return result;
}

function normalizeHostList(source: Object | undefined, defaultEnabled: boolean,
                           defaultPatterns: string[]): Record<string, Object> {
  if (!source || typeof source !== 'object') {
    return { 'list': defaultPatterns, 'enabled': defaultEnabled };
  }
  const record = source as Record<string, Object>;
  return { 'list': asStrings(record.list), 'enabled': record.enabled === true };
}

function normalizeExternalProxy(source: Object | undefined): ExternalProxyConfig | null {
  if (!source || typeof source !== 'object') {
    return null;
  }
  const record = source as Record<string, Object>;
  const proxy: ExternalProxyConfig = {
    enabled: record.enabled === true,
    capturePacket: asBool(record.capturePacket, true),
    host: typeof record.host === 'string' ? record.host as string : '127.0.0.1',
    port: typeof record.port === 'number' ? record.port as number : null,
    username: typeof record.username === 'string' ? record.username as string : null,
    password: typeof record.password === 'string' ? record.password as string : null,
  };
  return proxy;
}

export class ConfigStore {
  static load(text: string, defaults: PlatformDefaults): ConfigLoadResult {
    let raw: Record<string, Object>;
    try {
      raw = JSON.parse(text) as Record<string, Object>;
    } catch (error) {
      throw new Error('[parse_error] config is not valid json');
    }
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
      throw new Error('[parse_error] config is not an object');
    }

    const unknownKeys: string[] = [];
    for (const key of Object.keys(raw)) {
      if (KNOWN_KEYS.indexOf(key) < 0) {
        unknownKeys.push(key);
      }
    }

    const systemProxy = raw.enableSystemProxy !== undefined ? asBool(raw.enableSystemProxy, true)
      : (raw.enableDesktop !== undefined ? asBool(raw.enableDesktop, true) : true);
    const appBlacklist = Array.isArray(raw.appBlacklist) ? asStrings(raw.appBlacklist) : null;
    const passDomains = Array.isArray(raw.proxyPassDomains)
      ? asStrings(raw.proxyPassDomains) : defaults.proxyPassDomains;

    const normalized: Record<string, Object | null> = {
      'port': asInt(raw.port, 9099),
      'enableSsl': raw.enableSsl === true,
      'startup': asBool(raw.startup, defaults.isDesktop),
      'enableSystemProxy': systemProxy,
      'enableSocks5': asBool(raw.enableSocks5, true),
      'proxyPassDomains': passDomains,
      'externalProxy': normalizeExternalProxy(raw.externalProxy),
      'appWhitelist': asStrings(raw.appWhitelist),
      'appWhitelistEnabled': asBool(raw.appWhitelistEnabled, true),
      'appBlacklist': appBlacklist,
      'historyCacheTime': asInt(raw.historyCacheTime, 0),
      'enabledHttp2': asBool(raw.enabledHttp2, false),
      'whitelist': normalizeHostList(raw.whitelist, false, []),
      'blacklist': normalizeHostList(raw.blacklist, true, ['.*.apple.com', '.*.icloud.com']),
    };
    return { normalized, unknownKeys };
  }

  static serialize(result: ConfigLoadResult): string {
    return JSON.stringify(result.normalized);
  }

  static async loadFromFile(path: string, defaults: PlatformDefaults): Promise<ConfigLoadResult> {
    if (!fs.accessSync(path)) {
      return { normalized: ConfigStore.load('{}', defaults).normalized, unknownKeys: [] };
    }
    const content = fs.readTextSync(path);
    return ConfigStore.load(content, defaults);
  }
}