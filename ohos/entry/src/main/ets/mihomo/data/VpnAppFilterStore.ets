/**
 * Persistence for the per-application VPN filter.
 *
 * Preferences, not a new file under `filesDir`: the storage contract freezes the
 * 26 path entries, and both the UI process and the VPN extension process can open
 * the same module-level preferences store. The extension reads it at every start,
 * so changing the filter takes effect on the next VPN start without touching the
 * kernel config template.
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import {
  VpnAppFilter,
  defaultVpnAppFilter,
  formatBundleList,
  parseBundleList,
  sanitizeVpnAppFilter
} from './VpnAppFilter';

export const VPN_APP_FILTER_STORE: string = 'aquascope.vpn.filter';
const KEY_MODE: string = 'filter.mode';
const KEY_BUNDLES: string = 'filter.bundles';

export async function loadVpnAppFilter(context: common.Context): Promise<VpnAppFilter> {
  try {
    const store = await preferences.getPreferences(context, VPN_APP_FILTER_STORE);
    const mode: string = await store.get(KEY_MODE, 'off') as string;
    const bundles: string = await store.get(KEY_BUNDLES, '') as string;
    return sanitizeVpnAppFilter(mode, parseBundleList(bundles));
  } catch (_) {
    // A missing or unreadable store must not block the tunnel: default to the
    // historical behaviour (nothing filtered, Aquascope excluded).
    return defaultVpnAppFilter();
  }
}

export async function saveVpnAppFilter(context: common.Context, filter: VpnAppFilter): Promise<void> {
  try {
    const clean: VpnAppFilter = sanitizeVpnAppFilter(filter.mode, filter.bundles);
    const store = await preferences.getPreferences(context, VPN_APP_FILTER_STORE);
    await store.put(KEY_MODE, clean.mode);
    await store.put(KEY_BUNDLES, formatBundleList(clean.bundles));
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}
