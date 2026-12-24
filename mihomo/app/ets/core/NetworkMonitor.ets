/**
 * Pure-ArkTS physical network monitor & system DNS discovery.
 *
 *  - Watches physical networks (INTERNET + NOT_VPN, cellular/Wi-Fi/Bluetooth/Ethernet)
 *  - Attaches listeners BEFORE register() and triggers an immediate initial probe
 *  - Excludes vNIC interfaces ("vpn" name, 198.51.100.0/24, fdfe:dcba:9876::/126)
 *  - Formats physical DNS as "host:53" / "[ipv6]:53" to avoid system DNS loop
 */
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'NetworkMonitor';

export const VNIC_IPV4_PREFIX = '198.51.100.';
export const VNIC_IPV6_PREFIX = 'fdfe:dcba:9876';
const LEGACY_VNIC_IPV4_PREFIX = '172.19.0.';

export interface PhysicalNetworkInfo {
  type: string;
  interface: string;
  ip: string;
  gateway: string;
  dns: string[];
}

export type PhysicalNetworkCallback = (systemDns: string) => void;

export function isVnicInterfaceOrAddress(interfaceName: string, addresses: string[]): boolean {
  const lower = interfaceName.toLowerCase();
  if (lower.includes('vpn') || lower.includes('tun')) {
    return true;
  }
  for (let i = 0; i < addresses.length; i++) {
    const addr = addresses[i];
    if (addr.startsWith(VNIC_IPV4_PREFIX) ||
      addr.startsWith(VNIC_IPV6_PREFIX) ||
      addr.startsWith(LEGACY_VNIC_IPV4_PREFIX)) {
      return true;
    }
  }
  return false;
}

export function formatSystemDnsEntry(address: string, family?: number): string {
  const trimmed = address.trim();
  if (trimmed.length === 0 ||
    trimmed.startsWith(VNIC_IPV4_PREFIX) ||
    trimmed.startsWith(VNIC_IPV6_PREFIX) ||
    trimmed.startsWith('127.') ||
    trimmed === '::1') {
    return '';
  }
  const isIpv6 = family === 2 || trimmed.includes(':');
  return isIpv6 ? `[${trimmed}]:53` : `${trimmed}:53`;
}

export function stripDnsPort(text: string): string {
  const value = text.trim();
  if (value.startsWith('[')) {
    const end = value.indexOf(']');
    return end > 0 ? value.substring(1, end) : '';
  }
  const colon = value.indexOf(':');
  return colon > 0 ? value.substring(0, colon) : value;
}

export class NetworkMonitor {
  private static instance: NetworkMonitor | null = null;
  private netConnection: connection.NetConnection | null = null;
  private registering: boolean = false;
  private listeners: PhysicalNetworkCallback[] = [];

  static getInstance(): NetworkMonitor {
    if (NetworkMonitor.instance === null) {
      NetworkMonitor.instance = new NetworkMonitor();
    }
    return NetworkMonitor.instance;
  }

  addListener(cb: PhysicalNetworkCallback): void {
    if (!this.listeners.includes(cb)) {
      this.listeners.push(cb);
    }
  }

  removeListener(cb: PhysicalNetworkCallback): void {
    this.listeners = this.listeners.filter((item: PhysicalNetworkCallback) => item !== cb);
  }

  start(): void {
    if (this.netConnection !== null || this.registering) {
      return;
    }
    this.registering = true;
    try {
      const specifier: connection.NetSpecifier = {
        netCapabilities: {
          networkCap: [
            connection.NetCap.NET_CAPABILITY_INTERNET,
            connection.NetCap.NET_CAPABILITY_NOT_VPN
          ],
          bearerTypes: [
            connection.NetBearType.BEARER_CELLULAR,
            connection.NetBearType.BEARER_WIFI,
            connection.NetBearType.BEARER_BLUETOOTH,
            connection.NetBearType.BEARER_ETHERNET
          ]
        }
      };
      const netConn = connection.createNetConnection(specifier);
      const notify = (): void => {
        void this.emitNetworkChange();
      };
      // Attach listeners BEFORE register() so zero early transitions are missed.
      netConn.on('netAvailable', (_handle: connection.NetHandle): void => notify());
      netConn.on('netLost', (_handle: connection.NetHandle): void => notify());
      netConn.on('netCapabilitiesChange', (_info: connection.NetCapabilityInfo): void => notify());
      netConn.register((err: BusinessError) => {
        this.registering = false;
        if (err) {
          hilog.warn(DOMAIN, TAG, 'register network callback failed: %{public}s', JSON.stringify(err));
          return;
        }
        this.netConnection = netConn;
        hilog.info(DOMAIN, TAG, 'physical network callback registered');
        notify();
      });
    } catch (e) {
      this.registering = false;
      hilog.warn(DOMAIN, TAG, 'createNetConnection error: %{public}s', JSON.stringify(e));
    }
  }

  stop(): void {
    this.registering = false;
    const netConn = this.netConnection;
    this.netConnection = null;
    if (netConn === null) {
      return;
    }
    try {
      netConn.unregister((_err: BusinessError) => {});
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'unregister error: %{public}s', JSON.stringify(e));
    }
  }

  private async emitNetworkChange(): Promise<void> {
    try {
      const dns = await this.getSystemDns();
      hilog.info(DOMAIN, TAG, 'physical system dns updated: %{public}s', dns);
      const snapshot = this.listeners.slice();
      for (let i = 0; i < snapshot.length; i++) {
        snapshot[i](dns);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'emitNetworkChange failed: %{public}s', JSON.stringify(e));
    }
  }

  private isVpnProperties(props: connection.ConnectionProperties): boolean {
    const name = props.interfaceName ?? '';
    const links = props.linkAddresses ?? [];
    const addrs: string[] = [];
    for (let i = 0; i < links.length; i++) {
      const addr = links[i].address?.address ?? '';
      if (addr.length > 0) {
        addrs.push(addr);
      }
    }
    return isVnicInterfaceOrAddress(name, addrs);
  }

  async collectPhysicalProperties(): Promise<connection.ConnectionProperties[]> {
    const properties: connection.ConnectionProperties[] = [];
    try {
      const nets = await connection.getAllNets();
      for (let i = 0; i < nets.length; i++) {
        try {
          const props = await connection.getConnectionProperties(nets[i]);
          if (!this.isVpnProperties(props)) {
            properties.push(props);
          }
        } catch (_) {
          // Skip transient network handles that disappeared mid-enumeration.
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'getAllNets failed: %{public}s', JSON.stringify(e));
    }
    return properties;
  }

  async getLocalIpAddresses(): Promise<string[]> {
    const addresses: string[] = [];
    const properties = await this.collectPhysicalProperties();
    for (let i = 0; i < properties.length; i++) {
      const links = properties[i].linkAddresses ?? [];
      for (let j = 0; j < links.length; j++) {
        const address = links[j].address?.address ?? '';
        if (address.length === 0 || address.includes(':') || address.startsWith('127.')) {
          continue;
        }
        if (!addresses.includes(address)) {
          addresses.push(address);
        }
      }
    }
    return addresses;
  }

  async getLocalGateways(): Promise<string[]> {
    const gateways: string[] = [];
    const properties = await this.collectPhysicalProperties();
    for (let i = 0; i < properties.length; i++) {
      const routes = properties[i].routes ?? [];
      for (let j = 0; j < routes.length; j++) {
        const route = routes[j];
        const isDefault = route.isDefaultRoute === true || route.destination?.prefixLength === 0;
        if (!isDefault) {
          continue;
        }
        const gateway = route.gateway?.address ?? '';
        if (gateway.length === 0 || gateway.includes(':') || gateway.startsWith('127.') || gateway === '0.0.0.0') {
          continue;
        }
        if (!gateways.includes(gateway)) {
          gateways.push(gateway);
        }
      }
    }
    return gateways;
  }

  async getSystemDns(): Promise<string> {
    const dnsList: string[] = [];
    const properties = await this.collectPhysicalProperties();
    for (let i = 0; i < properties.length; i++) {
      const dnses = properties[i].dnses ?? [];
      for (let j = 0; j < dnses.length; j++) {
        const formatted = formatSystemDnsEntry(dnses[j].address ?? '', dnses[j].family);
        if (formatted.length > 0 && !dnsList.includes(formatted)) {
          dnsList.push(formatted);
        }
      }
    }
    return dnsList.join(',');
  }

  async getNetworkInfo(): Promise<PhysicalNetworkInfo> {
    const type = await this.getNetworkType();
    const properties = await this.getPrimaryPhysicalProperties();
    const addresses = await this.getLocalIpAddresses();
    const gateways = await this.getLocalGateways();
    const dns: string[] = [];
    const dnsText = await this.getSystemDns();
    if (dnsText.length > 0) {
      const parts = dnsText.split(',');
      for (let i = 0; i < parts.length; i++) {
        const bare = stripDnsPort(parts[i]);
        if (bare.length > 0 && !dns.includes(bare)) {
          dns.push(bare);
        }
      }
    }
    return {
      type: type,
      interface: properties?.interfaceName ?? '',
      ip: addresses.length > 0 ? addresses[0] : '',
      gateway: gateways.length > 0 ? gateways[0] : '',
      dns: dns
    };
  }

  private async getPrimaryPhysicalProperties(): Promise<connection.ConnectionProperties | null> {
    const properties = await this.collectPhysicalProperties();
    let fallback: connection.ConnectionProperties | null = null;
    for (let i = 0; i < properties.length; i++) {
      const props = properties[i];
      if (fallback === null) {
        fallback = props;
      }
      const routes = props.routes ?? [];
      for (let j = 0; j < routes.length; j++) {
        if (routes[j].isDefaultRoute === true || routes[j].destination?.prefixLength === 0) {
          return props;
        }
      }
    }
    return fallback;
  }

  private async getNetworkType(): Promise<string> {
    try {
      const net = await connection.getDefaultNet();
      const t = await this.readBearerType(net);
      if (t.length > 0) {
        return t;
      }
    } catch (_) {}
    try {
      const nets = await connection.getAllNets();
      for (let i = 0; i < nets.length; i++) {
        const t = await this.readBearerType(nets[i]);
        if (t.length > 0) {
          return t;
        }
      }
    } catch (_) {}
    return '';
  }

  private async readBearerType(net: connection.NetHandle): Promise<string> {
    try {
      const caps = await connection.getNetCapabilities(net);
      const bearers = caps.bearerTypes ?? [];
      for (let i = 0; i < bearers.length; i++) {
        if (bearers[i] === connection.NetBearType.BEARER_WIFI) {
          return 'Wi-Fi';
        }
        if (bearers[i] === connection.NetBearType.BEARER_CELLULAR) {
          return 'Cellular';
        }
        if (bearers[i] === connection.NetBearType.BEARER_ETHERNET) {
          return 'Ethernet';
        }
      }
    } catch (_) {}
    return '';
  }
}
