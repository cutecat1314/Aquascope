/**
 * Preferences-backed persistence for Aquascope's runtime proxy preferences.
 * Uses @kit.ArkData preferences so no extra files are added to the frozen 26-path storage contract.
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import {
  DEFAULT_TEST_URL,
  ProxyPrefs,
  defaultProxyPrefs,
  sanitizeProxyPrefs
} from './ProxyPrefsModel';

export const PROXY_PREFS_STORE: string = 'aquascope.proxy.prefs';
const KEY_QUICK_RESPONSE: string = 'quickResponse';
const KEY_CLOSE_ON_SWITCH: string = 'closeOnSwitch';
const KEY_ONLY_STATS_PROXY: string = 'onlyStatisticsProxy';
const KEY_DELAY_HISTORY: string = 'delayHistory';
const KEY_TEST_URL: string = 'testUrl';
const KEY_AUTO_UPDATE_SUB: string = 'autoUpdateSubscription';
const KEY_AUTO_UPDATE_HOURS: string = 'autoUpdateHours';

export async function loadProxyPrefs(context: common.Context): Promise<ProxyPrefs> {
  try {
    const store = await preferences.getPreferences(context, PROXY_PREFS_STORE);
    const quickResponse = await store.get(KEY_QUICK_RESPONSE, true) as boolean;
    const closeOnSwitch = await store.get(KEY_CLOSE_ON_SWITCH, true) as boolean;
    const onlyStatisticsProxy = await store.get(KEY_ONLY_STATS_PROXY, false) as boolean;
    const delayHistory = await store.get(KEY_DELAY_HISTORY, true) as boolean;
    const testUrl = await store.get(KEY_TEST_URL, DEFAULT_TEST_URL) as string;
    const autoUpdateSubscription = await store.get(KEY_AUTO_UPDATE_SUB, false) as boolean;
    const autoUpdateHours = await store.get(KEY_AUTO_UPDATE_HOURS, 24) as number;
    return sanitizeProxyPrefs({
      quickResponse: quickResponse,
      closeOnSwitch: closeOnSwitch,
      onlyStatisticsProxy: onlyStatisticsProxy,
      delayHistory: delayHistory,
      testUrl: testUrl,
      autoUpdateSubscription: autoUpdateSubscription,
      autoUpdateHours: autoUpdateHours
    });
  } catch (_) {
    return defaultProxyPrefs();
  }
}

export async function saveProxyPrefs(context: common.Context, prefs: ProxyPrefs): Promise<ProxyPrefs> {
  const clean = sanitizeProxyPrefs(prefs);
  try {
    const store = await preferences.getPreferences(context, PROXY_PREFS_STORE);
    await store.put(KEY_QUICK_RESPONSE, clean.quickResponse);
    await store.put(KEY_CLOSE_ON_SWITCH, clean.closeOnSwitch);
    await store.put(KEY_ONLY_STATS_PROXY, clean.onlyStatisticsProxy);
    await store.put(KEY_DELAY_HISTORY, clean.delayHistory);
    await store.put(KEY_TEST_URL, clean.testUrl);
    await store.put(KEY_AUTO_UPDATE_SUB, clean.autoUpdateSubscription);
    await store.put(KEY_AUTO_UPDATE_HOURS, clean.autoUpdateHours);
    await store.flush();
    return clean;
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}
