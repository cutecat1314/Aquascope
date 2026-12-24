import { vpnExtension, VpnExtensionAbility, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import entry from 'libentry.so';

const DOMAIN = 0x0001;
const TAG = 'AquascopeVpnAbility';
export const DEFAULT_SELF_BUNDLE = 'com.aquascope.app';

export const EVENT_VPN_TUN_CREATED = 'com.aquascope.app.VPN_TUN_CREATED';
export const EVENT_VPN_START_FAILED = 'com.aquascope.app.VPN_START_FAILED';
export const EVENT_VPN_STOPPED = 'com.aquascope.app.VPN_STOPPED';

/** Official @ohos.net.vpnExtension.VpnConfig.mtu valid range: [576, 1500]. */
export const MTU_MIN = 576;
export const MTU_MAX = 1500;
export const MTU_DEFAULT = 1500;

const FAMILY_IPV4 = 1;
const FAMILY_IPV6 = 2;

export const DEFAULT_IPV4_ADDRESS = '198.51.100.1';
export const DEFAULT_IPV4_PREFIX = 30;
export const DEFAULT_IPV6_PREFIX = 126;
export const DEFAULT_DNS_ADDRESS = '198.51.100.2';
const VPN_INTERFACE = 'vpn-tun';

/** TUN fd handover retry budget: 25s total, <=2.5s per native poll, 500ms async yield. */
const TRANSFER_TIMEOUT_MS = 25000;
const TRANSFER_ATTEMPT_MS = 2500;
const TRANSFER_RETRY_INTERVAL_MS = 500;

export interface AccessControlJson {
  enable?: boolean;
  mode?: string;
  acceptList?: string[];
  rejectList?: string[];
}

export interface VpnOptionsJson {
  enable?: boolean;
  port?: number;
  ipv4Address?: string;
  ipv6Address?: string;
  accessControl?: AccessControlJson;
  routeAddress?: string[];
  routeMode?: string;
  dnsServerAddress?: string;
  mtu?: number;
}

export interface Cidr {
  address: string;
  prefixLength: number;
  family: number;
}

export function parseCidr(value: string, defaultPrefix: number): Cidr | null {
  const text = value.trim();
  if (text.length === 0) {
    return null;
  }
  const parts = text.split('/');
  const address = parts[0].trim();
  let family = 0;
  let maxPrefix = 0;
  if (address.indexOf(':') >= 0) {
    family = FAMILY_IPV6;
    maxPrefix = 128;
  } else if (address.indexOf('.') >= 0) {
    family = FAMILY_IPV4;
    maxPrefix = 32;
  } else {
    return null;
  }
  let prefixLength = defaultPrefix;
  if (parts.length > 1) {
    const parsed = Number.parseInt(parts[1].trim(), 10);
    if (!Number.isNaN(parsed)) {
      prefixLength = parsed;
    } else {
      return null;
    }
  }
  if (prefixLength < 0 || prefixLength > maxPrefix) {
    prefixLength = defaultPrefix;
  }
  return { address: address, prefixLength: prefixLength, family: family };
}

function buildRoute(cidr: Cidr, gateway: string): connection.RouteInfo {
  return {
    interface: VPN_INTERFACE,
    destination: {
      address: { address: cidr.address, family: cidr.family },
      prefixLength: cidr.prefixLength
    },
    gateway: { address: gateway, family: cidr.family },
    hasGateway: true,
    isDefaultRoute: cidr.prefixLength === 0
  };
}

/** Pure VpnConfig builder so host unit tests can verify every IPv4/IPv6/MTU/route/app-filter rule. */
export function assembleVpnConfig(options: VpnOptionsJson, selfBundle: string = DEFAULT_SELF_BUNDLE): vpnExtension.VpnConfig {
  const parsedIpv4 = parseCidr(options.ipv4Address ?? DEFAULT_IPV4_ADDRESS, DEFAULT_IPV4_PREFIX);
  const ipv4: Cidr = parsedIpv4 !== null && parsedIpv4.family === FAMILY_IPV4
    ? parsedIpv4
    : { address: DEFAULT_IPV4_ADDRESS, prefixLength: DEFAULT_IPV4_PREFIX, family: FAMILY_IPV4 };

  // Enable IPv6 on vNIC ONLY when core explicitly enabled IPv6 and provided ipv6Address.
  let ipv6: Cidr | null = null;
  const ipv6Option = (options.ipv6Address ?? '').trim();
  if (ipv6Option.length > 0) {
    const parsed = parseCidr(ipv6Option, DEFAULT_IPV6_PREFIX);
    if (parsed !== null && parsed.family === FAMILY_IPV6) {
      ipv6 = parsed;
    }
  }

  const addresses: connection.LinkAddress[] = [
    { address: { address: ipv4.address, family: FAMILY_IPV4 }, prefixLength: ipv4.prefixLength }
  ];
  if (ipv6 !== null) {
    addresses.push({
      address: { address: ipv6.address, family: FAMILY_IPV6 },
      prefixLength: ipv6.prefixLength
    });
  }

  const ipv4Routes: connection.RouteInfo[] = [];
  const ipv6Routes: connection.RouteInfo[] = [];
  const configured = options.routeAddress ?? [];
  for (let i = 0; i < configured.length; i++) {
    const item = configured[i];
    if (item.indexOf('/') < 0) {
      continue;
    }
    const cidr = parseCidr(item, -1);
    if (cidr === null || cidr.prefixLength < 0) {
      continue;
    }
    if (cidr.family === FAMILY_IPV4) {
      ipv4Routes.push(buildRoute(cidr, ipv4.address));
    } else if (ipv6 !== null) {
      ipv6Routes.push(buildRoute(cidr, ipv6.address));
    }
  }
  if (ipv4Routes.length === 0) {
    ipv4Routes.push(buildRoute({ address: '0.0.0.0', prefixLength: 0, family: FAMILY_IPV4 }, ipv4.address));
  }
  if (ipv6 !== null && ipv6Routes.length === 0) {
    ipv6Routes.push(buildRoute({ address: '::', prefixLength: 0, family: FAMILY_IPV6 }, ipv6.address));
  }
  const routes: connection.RouteInfo[] = ipv4Routes.concat(ipv6Routes);

  const dnsAddress = (options.dnsServerAddress ?? '').trim();
  const dnsAddr: string[] = dnsAddress.length > 0 ? [dnsAddress] : [DEFAULT_DNS_ADDRESS];

  const requestedMtu = options.mtu ?? 0;
  const mtu = requestedMtu >= MTU_MIN && requestedMtu <= MTU_MAX ? requestedMtu : MTU_DEFAULT;

  let trustedApps: string[] | undefined = undefined;
  let blockedApps: string[] | undefined = undefined;
  const bundle = selfBundle.length > 0 ? selfBundle : DEFAULT_SELF_BUNDLE;

  if (options.accessControl?.enable === true) {
    const acceptList = options.accessControl.acceptList ?? [];
    const rejectList = options.accessControl.rejectList ?? [];
    if (options.accessControl.mode === 'acceptSelected' && acceptList.length > 0) {
      const filtered = acceptList.filter((b: string) => b !== bundle);
      if (filtered.length > 0) {
        trustedApps = filtered;
      } else {
        blockedApps = [bundle];
      }
    } else if (options.accessControl.mode === 'rejectSelected' && rejectList.length > 0) {
      const list = rejectList.slice();
      if (!list.includes(bundle)) {
        list.push(bundle);
      }
      blockedApps = list;
    } else {
      blockedApps = [bundle];
    }
  } else {
    blockedApps = [bundle];
  }

  return {
    addresses: addresses,
    routes: routes,
    mtu: mtu,
    dnsAddresses: dnsAddr,
    trustedApplications: trustedApps,
    blockedApplications: blockedApps,
    isIPv4Accepted: true,
    isIPv6Accepted: ipv6 !== null,
    isBlocking: false
  };
}

export default class AquascopeVpnAbility extends VpnExtensionAbility {
  private vpnConnection: vpnExtension.VpnConnection | null = null;

  private selfBundleName(): string {
    const name = this.context?.applicationInfo?.name ?? '';
    return name.length > 0 ? name : DEFAULT_SELF_BUNDLE;
  }

  async onCreate(want: Want): Promise<void> {
    hilog.info(DOMAIN, TAG, 'AquascopeVpnAbility onCreate');
    const bundleName = this.selfBundleName();
    try {
      this.vpnConnection = vpnExtension.createVpnConnection(this.context);

      const configParam = want.parameters?.['vpnConfig'] as string | undefined;
      if (!configParam || configParam.length === 0) {
        hilog.warn(DOMAIN, TAG, 'onCreate: missing vpnConfig parameter');
        await this.destroyConnection();
        this.publishStartFailed(bundleName, 'vpnConfig parameter is missing');
        return;
      }

      const sockPath = (want.parameters?.['sockPath'] as string | undefined) ?? '';
      if (sockPath.length === 0 || !sockPath.startsWith('@')) {
        hilog.warn(DOMAIN, TAG, 'onCreate: missing or non-abstract sockPath');
        await this.destroyConnection();
        this.publishStartFailed(bundleName, 'abstract sockPath parameter is required');
        return;
      }

      const options: VpnOptionsJson = JSON.parse(configParam) as VpnOptionsJson;
      const config = assembleVpnConfig(options, bundleName);

      const protectedBefore = await this.tryProtectProcessNet();
      if (!protectedBefore) {
        hilog.warn(DOMAIN, TAG, 'protectProcessNet before create failed, will retry after create');
      }

      const tunFd = await this.vpnConnection.create(config);
      hilog.info(DOMAIN, TAG,
        'VPN TUN created, tunFd=%{public}d mtu=%{public}d routes=%{public}d ipv6=%{public}s',
        tunFd, config.mtu ?? MTU_DEFAULT, config.routes?.length ?? 0,
        config.isIPv6Accepted ? 'on' : 'off');

      if (!Number.isInteger(tunFd) || tunFd <= 2) {
        throw new Error(`invalid tunFd returned by VpnConnection.create: ${tunFd}`);
      }

      if (!protectedBefore && !(await this.tryProtectProcessNet())) {
        hilog.error(DOMAIN, TAG, 'protectProcessNet unavailable: relying on blockedApplications loop guard');
      }

      const transferRes = await this.transferTunFd([sockPath], tunFd);
      if (transferRes !== 0) {
        throw new Error(`transfer tun fd failed, code=${transferRes}`);
      }

      commonEventManager.publish(EVENT_VPN_TUN_CREATED, {
        bundleName: bundleName,
        code: tunFd,
        data: tunFd.toString()
      }, (err: BusinessError | null) => {
        if (err) {
          hilog.error(DOMAIN, TAG, 'publish TUN_CREATED error: %{public}s', JSON.stringify(err));
        }
      });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      hilog.error(DOMAIN, TAG, 'setup VPN failed: %{public}s', msg);
      await this.destroyConnection();
      this.publishStartFailed(bundleName, msg);
    }
  }

  private async transferTunFd(candidates: string[], tunFd: number): Promise<number> {
    const deadline = Date.now() + TRANSFER_TIMEOUT_MS;
    let lastResult = -1;
    while (Date.now() < deadline) {
      for (let i = 0; i < candidates.length; i++) {
        if (Date.now() >= deadline) {
          break;
        }
        const candidate = candidates[i];
        const result = entry.sendTunFd(candidate, tunFd, TRANSFER_ATTEMPT_MS);
        hilog.info(DOMAIN, TAG, 'sendTunFd %{private}s result: %{public}d', candidate, result);
        if (result === 0) {
          return 0;
        }
        lastResult = result;
      }
      if (Date.now() < deadline) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(resolve, TRANSFER_RETRY_INTERVAL_MS);
        });
      }
    }
    return lastResult;
  }

  private async tryProtectProcessNet(): Promise<boolean> {
    const conn = this.vpnConnection;
    if (!conn) {
      return false;
    }
    try {
      await conn.protectProcessNet();
      hilog.info(DOMAIN, TAG, 'protectProcessNet succeeded');
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'protectProcessNet error: %{public}s', JSON.stringify(e));
      return false;
    }
  }

  private async destroyConnection(): Promise<void> {
    const conn = this.vpnConnection;
    this.vpnConnection = null;
    if (!conn) {
      return;
    }
    try {
      await conn.destroy();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'destroy vpnConnection failed: %{public}s', JSON.stringify(e));
    }
  }

  private publishStartFailed(bundleName: string, message: string): void {
    commonEventManager.publish(EVENT_VPN_START_FAILED, {
      bundleName: bundleName,
      code: -1,
      data: message
    }, (err: BusinessError | null) => {
      if (err) {
        hilog.error(DOMAIN, TAG, 'publish START_FAILED error: %{public}s', JSON.stringify(err));
      }
    });
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'AquascopeVpnAbility onDestroy');
    const bundleName = this.selfBundleName();
    if (this.vpnConnection) {
      this.vpnConnection.destroy().catch((err: Error) => {
        hilog.error(DOMAIN, TAG, 'destroy vpnConnection failed: %{public}s', err.message);
      });
      this.vpnConnection = null;
    }
    commonEventManager.publish(EVENT_VPN_STOPPED, {
      bundleName: bundleName,
      code: 0,
      data: 'STOPPED'
    }, (_err: BusinessError | null) => {});
  }
}
