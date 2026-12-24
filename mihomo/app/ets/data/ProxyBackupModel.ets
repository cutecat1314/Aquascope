/**
 * Pure-ArkTS serializer & validator for full proxy backup and recovery bundles
 * (profiles, runtime ProxyPrefs, and per-app VpnAppFilter).
 */
import { ProxyPrefs, defaultProxyPrefs, sanitizeProxyPrefs } from './ProxyPrefsModel';
import { VpnAppFilter, defaultVpnAppFilter, sanitizeVpnAppFilter } from './VpnAppFilter';
import { validateImportUrl } from './ImportGuard';

export const BACKUP_FORMAT_VERSION = 1;

export interface BackupProfileItem {
  name: string;
  url: string;
  content: string;
  active: boolean;
}

export interface ProxyBackupBundle {
  version: number;
  exportedAt: number;
  proxyPrefs: ProxyPrefs;
  appFilter: VpnAppFilter;
  profiles: BackupProfileItem[];
}

export interface ProxyBackupParseResult {
  ok: boolean;
  bundle: ProxyBackupBundle | null;
  error: string;
}

export function serializeProxyBackup(
  proxyPrefs: ProxyPrefs,
  appFilter: VpnAppFilter,
  profiles: BackupProfileItem[],
  now: number = Date.now()
): string {
  const payload: ProxyBackupBundle = {
    version: BACKUP_FORMAT_VERSION,
    exportedAt: now,
    proxyPrefs: sanitizeProxyPrefs(proxyPrefs),
    appFilter: sanitizeVpnAppFilter(appFilter.mode, appFilter.bundles),
    profiles: profiles
  };
  return JSON.stringify(payload, null, 2);
}

export function parseProxyBackupJson(raw: string): ProxyBackupParseResult {
  if (raw.trim().length === 0) {
    return { ok: false, bundle: null, error: '备份文件内容为空' };
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    if (obj === null || typeof obj !== 'object') {
      return { ok: false, bundle: null, error: '备份 JSON 结构无效' };
    }
    const version = typeof obj['version'] === 'number' ? (obj['version'] as number) : 0;
    if (version !== BACKUP_FORMAT_VERSION) {
      return { ok: false, bundle: null, error: `不支持的备份版本：${version}` };
    }
    const prefsRaw = obj['proxyPrefs'] as Partial<ProxyPrefs> | undefined;
    const prefs = sanitizeProxyPrefs(prefsRaw ?? defaultProxyPrefs());

    const filterRaw = obj['appFilter'] as Record<string, Object> | undefined;
    let filter = defaultVpnAppFilter();
    if (filterRaw !== undefined && filterRaw !== null && typeof filterRaw === 'object') {
      const mode = typeof filterRaw['mode'] === 'string' ? (filterRaw['mode'] as string) : 'off';
      const rawBundles = Array.isArray(filterRaw['bundles']) ? (filterRaw['bundles'] as Object[]) : [];
      const bundles: string[] = [];
      for (let i = 0; i < rawBundles.length; i++) {
        if (typeof rawBundles[i] === 'string') {
          bundles.push(rawBundles[i] as string);
        }
      }
      filter = sanitizeVpnAppFilter(mode, bundles);
    }

    const rawProfiles = Array.isArray(obj['profiles']) ? (obj['profiles'] as Object[]) : [];
    const profiles: BackupProfileItem[] = [];
    for (let i = 0; i < rawProfiles.length; i++) {
      const item = rawProfiles[i] as Record<string, Object>;
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const name = typeof item['name'] === 'string' ? (item['name'] as string).trim() : '';
      const content = typeof item['content'] === 'string' ? (item['content'] as string) : '';
      if (name.length === 0 || content.trim().length === 0) {
        continue;
      }
      let url = typeof item['url'] === 'string' ? (item['url'] as string).trim() : '';
      if (url.length > 0 && !validateImportUrl(url, false).ok) {
        url = '';
      }
      profiles.push({
        name: name,
        url: url,
        content: content,
        active: item['active'] === true
      });
    }

    return {
      ok: true,
      bundle: {
        version: version,
        exportedAt: typeof obj['exportedAt'] === 'number' ? (obj['exportedAt'] as number) : 0,
        proxyPrefs: prefs,
        appFilter: filter,
        profiles: profiles
      },
      error: ''
    };
  } catch (e) {
    return {
      ok: false,
      bundle: null,
      error: `备份 JSON 解析失败：${e instanceof Error ? e.message : String(e)}`
    };
  }
}
