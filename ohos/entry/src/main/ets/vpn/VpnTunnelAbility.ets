import { Want, common } from '@kit.AbilityKit';
import { VpnExtensionAbility } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VpnTunnel, VpnTunnelParams } from './VpnTunnel';
import { VpnStateStore } from './VpnState';

const LOG_DOMAIN: number = 0x0701;
const LOG_TAG: string = 'VpnTunnelAbility';

class VpnParamsRaw {
  startToken: number = 0;
  proxyHost: string = '';
  proxyPort: number = 0;
  allowApps: string[] = [];
  disallowApps: string[] = [];
  proxyPassDomains: string[] = [];
  ownBundleName: string = '';
}

export default class VpnTunnelAbility extends VpnExtensionAbility {
  private tunnel: VpnTunnel | null = null;

  onCreate(want: Want): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'onCreate');
    const params: VpnTunnelParams = this.parseParams(want);
    VpnStateStore.initialize(this.context.filesDir);
    if (!VpnStateStore.adoptStart(params.startToken)) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'ignoring stale VPN start token');
      return;
    }
    this.tunnel = new VpnTunnel(this.context, params);
    this.tunnel.start();
  }

  onDestroy(): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'onDestroy');
    if (this.tunnel !== null) {
      this.tunnel.stop();
      this.tunnel = null;
    }
  }

  private parseParams(want: Want): VpnTunnelParams {
    const params: VpnTunnelParams = new VpnTunnelParams();
    let jsonText: string = '';
    const rawParams = want.parameters;
    if (rawParams !== undefined) {
      const raw: Object = rawParams['vpnParams'];
      if (typeof raw === 'string') {
        jsonText = raw;
      }
    }
    if (jsonText === '') {
      jsonText = VpnTunnelAbility.readParamsFile(this.context);
    }
    if (jsonText === '') {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'no vpn params found, using defaults');
      return params;
    }
    try {
      const rawObj: VpnParamsRaw = JSON.parse(jsonText) as VpnParamsRaw;
      if (typeof rawObj.startToken === 'number') params.startToken = rawObj.startToken;
      if (typeof rawObj.proxyHost === 'string' && rawObj.proxyHost.length > 0) {
        params.proxyHost = rawObj.proxyHost;
      }
      if (typeof rawObj.proxyPort === 'number' && rawObj.proxyPort > 0 && rawObj.proxyPort < 65536) {
        params.proxyPort = rawObj.proxyPort;
      }
      params.allowApps = VpnTunnelAbility.copyStringList(rawObj.allowApps);
      params.disallowApps = VpnTunnelAbility.copyStringList(rawObj.disallowApps);
      params.proxyPassDomains = VpnTunnelAbility.copyStringList(rawObj.proxyPassDomains);
      if (typeof rawObj.ownBundleName === 'string' && rawObj.ownBundleName.length > 0) {
        params.ownBundleName = rawObj.ownBundleName;
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'vpn params parsed, proxy: %{public}s:%{public}d',
        params.proxyHost, params.proxyPort);
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'failed to parse vpn params');
    }
    return params;
  }

  private static copyStringList(source: string[]): string[] {
    const list: string[] = [];
    if (!Array.isArray(source)) {
      return list;
    }
    for (const item of source) {
      if (typeof item === 'string' && item.length > 0) {
        list.push(item);
      }
    }
    return list;
  }

  private static readParamsFile(context: common.VpnExtensionContext): string {
    try {
      const path: string = `${context.cacheDir}/vpn_tunnel_config.json`;
      const stat: fs.Stat = fs.statSync(path);
      const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
      let filled: number = 0;
      try {
        // A single readSync may return a short read; a truncated JSON body would
        // silently fall back to the default proxy parameters.
        while (filled < stat.size) {
          const chunk: ArrayBuffer = buffer.slice(filled);
          const count: number = fs.readSync(file.fd, chunk);
          if (!(count > 0)) break;
          new Uint8Array(buffer).set(new Uint8Array(chunk, 0, count), filled);
          filled += count;
        }
      } finally {
        fs.closeSync(file);
      }
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      return decoder.decodeToString(new Uint8Array(buffer, 0, filled));
    } catch (e) {
      return '';
    }
  }
}
