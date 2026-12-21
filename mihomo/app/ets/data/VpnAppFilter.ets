/**
 * Per-application split tunnelling for the mihomo VPN.
 *
 * The platform accepts exactly one of two mutually exclusive lists on
 * `VpnConfig` (API 26, @ohos.net.vpnExtension.d.ts):
 *   - trustedApplications: only these bundles are proxied;
 *   - blockedApplications: every bundle except these is proxied.
 *
 * Aquascope itself must never be proxied, otherwise the controller and the
 * kernel's own outbound sockets would recurse through the TUN. In the default
 * ("off") and "block" modes it is appended to blockedApplications; in "allow"
 * mode it is simply absent from the trusted list. An allow/block filter with no
 * usable bundle falls back to "off" instead of handing the platform an empty
 * allow list, which would proxy nothing and look like a broken tunnel.
 *
 * This module is pure data: the UI and the VPN extension share it, and the node
 * test pins the platform limits (256 bundle names since API 23).
 */
export type VpnAppFilterMode = 'off' | 'allow' | 'block';

export interface VpnAppFilter {
  mode: VpnAppFilterMode;
  bundles: string[];
}

/** The list pair to put on VpnConfig, already reduced to one exclusive list. */
export interface VpnAppSelection {
  /** Effective mode: an empty allow/block filter reports 'off'. */
  mode: VpnAppFilterMode;
  trustedApplications: string[];
  blockedApplications: string[];
}

/** @ohos.net.vpnExtension: 256 trusted/blocked bundle names since API 23. */
export const VPN_APP_FILTER_LIMIT: number = 256;

const BUNDLE_NAME = /^[A-Za-z][A-Za-z0-9._-]*$/;

export function defaultVpnAppFilter(): VpnAppFilter {
  return { mode: 'off', bundles: [] };
}

export function normalizeVpnAppMode(value: string): VpnAppFilterMode {
  return value === 'allow' || value === 'block' ? value : 'off';
}

export function isBundleName(value: string): boolean {
  const name: string = value.trim();
  return name.length > 0 && name.length <= 200 && BUNDLE_NAME.test(name);
}

export function parseBundleList(text: string): string[] {
  const out: string[] = [];
  const parts: string[] = text.split(/[\s,;]+/);
  for (const raw of parts) {
    const name: string = raw.trim();
    if (!isBundleName(name)) continue;
    if (out.indexOf(name) < 0) out.push(name);
    if (out.length >= VPN_APP_FILTER_LIMIT) break;
  }
  return out;
}

export function formatBundleList(bundles: string[]): string {
  return bundles.join(' ');
}

export function sanitizeVpnAppFilter(mode: string, bundles: string[]): VpnAppFilter {
  const clean: string[] = [];
  for (const raw of bundles) {
    const name: string = raw.trim();
    if (!isBundleName(name)) continue;
    if (clean.indexOf(name) < 0) clean.push(name);
    if (clean.length >= VPN_APP_FILTER_LIMIT) break;
  }
  return { mode: normalizeVpnAppMode(mode), bundles: clean };
}

/** Maximum user-selected bundles for a mode (block reserves one slot for self). */
export function vpnAppFilterLimitForMode(mode: string, selfBundle: string): number {
  return normalizeVpnAppMode(mode) === 'block' && selfBundle.trim().length > 0
    ? VPN_APP_FILTER_LIMIT - 1
    : VPN_APP_FILTER_LIMIT;
}

/** Reduces a stored filter to the one list VpnConfig may carry. */
export function buildVpnAppSelection(filter: VpnAppFilter, selfBundle: string): VpnAppSelection {
  const self: string = selfBundle.trim();
  const mode: VpnAppFilterMode = normalizeVpnAppMode(filter.mode);
  // A block filter spends one slot on Aquascope itself.
  const cap: number = vpnAppFilterLimitForMode(mode, self);
  const selected: string[] = [];
  for (const raw of filter.bundles) {
    const name: string = raw.trim();
    if (!isBundleName(name) || name === self) continue;
    if (selected.indexOf(name) < 0) selected.push(name);
    if (selected.length >= cap) break;
  }
  if (mode === 'allow' && selected.length > 0) {
    return { mode: 'allow', trustedApplications: selected, blockedApplications: [] };
  }
  if (mode === 'block' && selected.length > 0) {
    const blocked: string[] = selected.slice();
    if (self.length > 0 && blocked.indexOf(self) < 0) blocked.push(self);
    return { mode: 'block', trustedApplications: [], blockedApplications: blocked };
  }
  return {
    mode: 'off',
    trustedApplications: [],
    blockedApplications: self.length > 0 ? [self] : []
  };
}
