/**
 * Pure-ArkTS runtime proxy preferences model (no platform imports so host Node tests
 * and HarmonyOS UI share the exact same validation & serialization logic).
 */
import { validateImportUrl } from './ImportGuard';

export interface ProxyPrefs {
  /** Reset connections & DNS resolvers automatically when physical network changes. */
  quickResponse: boolean;
  /** Close active connections of a proxy group immediately after switching its selected node. */
  closeOnSwitch: boolean;
  /** Count only proxied traffic (exclude DIRECT) in statistics. */
  onlyStatisticsProxy: boolean;
  /** Record historical proxy delay samples for stability ranking. */
  delayHistory: boolean;
  /** HTTP/HTTPS URL used for single-node and whole-group latency tests. */
  testUrl: string;
  /** Automatically refresh stale URL subscriptions when opening the app. */
  autoUpdateSubscription: boolean;
  /** Auto-update interval in hours (6 / 12 / 24 / 72). */
  autoUpdateHours: number;
}

export const AUTO_UPDATE_HOUR_OPTIONS: number[] = [6, 12, 24, 72];

export interface TestUrlPreset {
  label: string;
  url: string;
}

export const DEFAULT_TEST_URL: string = 'https://www.gstatic.com/generate_204';

export const TEST_URL_PRESETS: TestUrlPreset[] = [
  { label: 'gstatic', url: 'https://www.gstatic.com/generate_204' },
  { label: 'Cloudflare', url: 'https://cp.cloudflare.com/generate_204' },
  { label: 'GitHub', url: 'https://github.com/favicon.ico' }
];

export function defaultProxyPrefs(): ProxyPrefs {
  return {
    quickResponse: true,
    closeOnSwitch: true,
    onlyStatisticsProxy: false,
    delayHistory: true,
    testUrl: DEFAULT_TEST_URL,
    autoUpdateSubscription: false,
    autoUpdateHours: 24
  };
}

export function normalizeAutoUpdateHours(hours: number): number {
  return AUTO_UPDATE_HOUR_OPTIONS.indexOf(hours) >= 0 ? hours : 24;
}

export function isProfileDueForUpdate(updatedAtMs: number, nowMs: number, intervalHours: number): boolean {
  const hours = normalizeAutoUpdateHours(intervalHours);
  if (!Number.isFinite(updatedAtMs) || updatedAtMs <= 0) {
    return true;
  }
  return nowMs - updatedAtMs >= hours * 3600 * 1000;
}

export function normalizeTestUrl(raw: string): string {
  const checked = validateImportUrl(raw, false);
  return checked.ok ? checked.normalized : DEFAULT_TEST_URL;
}

export function sanitizeProxyPrefs(input: Partial<ProxyPrefs> | null | undefined): ProxyPrefs {
  const def = defaultProxyPrefs();
  if (input === null || input === undefined) {
    return def;
  }
  return {
    quickResponse: typeof input.quickResponse === 'boolean' ? input.quickResponse : def.quickResponse,
    closeOnSwitch: typeof input.closeOnSwitch === 'boolean' ? input.closeOnSwitch : def.closeOnSwitch,
    onlyStatisticsProxy: typeof input.onlyStatisticsProxy === 'boolean'
      ? input.onlyStatisticsProxy : def.onlyStatisticsProxy,
    delayHistory: typeof input.delayHistory === 'boolean' ? input.delayHistory : def.delayHistory,
    testUrl: typeof input.testUrl === 'string' ? normalizeTestUrl(input.testUrl) : def.testUrl,
    autoUpdateSubscription: typeof input.autoUpdateSubscription === 'boolean'
      ? input.autoUpdateSubscription : def.autoUpdateSubscription,
    autoUpdateHours: typeof input.autoUpdateHours === 'number'
      ? normalizeAutoUpdateHours(input.autoUpdateHours) : def.autoUpdateHours
  };
}
