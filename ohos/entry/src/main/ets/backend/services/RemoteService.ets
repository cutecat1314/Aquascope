export interface RemoteDevice {
  host: string;
  port: number;
  os: string;
  hostname: string;
  ipProxy: boolean;
  connected: boolean;
}

export interface RemoteConnectResult {
  ok: boolean;
  error: string;
  device: RemoteDevice | null;
}

export interface SyncSelection {
  whitelist: boolean;
  blacklist: boolean;
  rewrite: boolean;
  scripts: boolean;
}

export interface SyncItemResult {
  name: string;
  ok: boolean;
  conflict: boolean;
  error: string;
}

export interface SyncReport {
  ok: boolean;
  error: string;
  items: SyncItemResult[];
}

export interface ShareResult {
  ok: boolean;
  error: string;
  batches: number;
}

interface SyncConfigEntry {
  name: string;
  selected: boolean;
}

interface HistorySharePayload {
  shareType: string;
  historyName: string;
  batchId: string;
  batchIndex: number;
  batchTotal: number;
  entries: Object[];
}

const MAX_DEVICES: number = 5;

export class RemoteService {
  private devices: RemoteDevice[] = [];
  private removed: Set<string> = new Set<string>();
  private currentDevice: RemoteDevice | null = null;

  private static copyDevice(device: RemoteDevice): RemoteDevice {
    return {
      host: device.host,
      port: device.port,
      os: device.os,
      hostname: device.hostname,
      ipProxy: device.ipProxy,
      connected: device.connected,
    };
  }

  list(): RemoteDevice[] {
    return this.devices.map((device): RemoteDevice => RemoteService.copyDevice(device));
  }

  current(): RemoteDevice | null {
    return this.currentDevice ? RemoteService.copyDevice(this.currentDevice) : null;
  }

  connect(host: string, port: number, ping: (host: string, port: number) => RemoteDevice | null): RemoteConnectResult {
    if (!host || port <= 0) {
      return { ok: false, error: 'invalid_remote_address', device: null };
    }
    if (this.removed.has(`${host}:${port}`)) {
      return { ok: false, error: 'device_removed', device: null };
    }
    const device = ping(host, port);
    if (!device) {
      return { ok: false, error: 'remote_unreachable', device: null };
    }
    this.currentDevice = RemoteService.copyDevice(device);
    this.currentDevice.host = host;
    this.currentDevice.port = port;
    this.currentDevice.connected = true;
    this.remember(this.currentDevice);
    return { ok: true, error: '', device: RemoteService.copyDevice(this.currentDevice) };
  }

  connectUri(uri: string, ping: (host: string, port: number) => RemoteDevice | null): RemoteConnectResult {
    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      return { ok: false, error: 'url_not_remote_device', device: null };
    }
    if (!uri.startsWith('aquascope://connect')) {
      return { ok: false, error: 'invalid_remote_uri', device: null };
    }
    const query = uri.substring(uri.indexOf('?') + 1);
    const params: Map<string, string> = new Map<string, string>();
    for (const pair of query.split('&')) {
      const index = pair.indexOf('=');
      if (index > 0) {
        params.set(pair.substring(0, index), pair.substring(index + 1));
      }
    }
    const host = params.get('host') ?? '';
    const port = Number(params.get('port') ?? '0');
    if (!host || !Number.isInteger(port) || port <= 0 || port > 65535) {
      return { ok: false, error: 'invalid_remote_uri', device: null };
    }
    return this.connect(host, port, ping);
  }

  disconnect(): void {
    if (this.currentDevice) {
      this.currentDevice.connected = false;
      for (const device of this.devices) {
        if (device.host === this.currentDevice.host && device.port === this.currentDevice.port) {
          device.connected = false;
        }
      }
    }
    this.currentDevice = null;
  }

  remove(host: string, port: number): boolean {
    const id = `${host}:${port}`;
    this.removed.add(id);
    const before = this.devices.length;
    this.devices = this.devices.filter((device) => `${device.host}:${device.port}` !== id);
    if (this.currentDevice && `${this.currentDevice.host}:${this.currentDevice.port}` === id) {
      this.disconnect();
    }
    return this.devices.length !== before;
  }

  allowReconnect(host: string, port: number): boolean {
    return this.removed.delete(`${host}:${port}`);
  }

  syncConfig(config: Object, selection: SyncSelection, localEpoch: number,
             remoteEpoch: number,
             apply: (name: string, value: Object) => boolean): SyncReport {
    const report: SyncReport = { ok: false, error: '', items: [] };
    const record = config as Record<string, Object>;
    const conflict = localEpoch !== remoteEpoch;
    const entries: SyncConfigEntry[] = [
      { name: 'whitelist', selected: selection.whitelist },
      { name: 'blacklist', selected: selection.blacklist },
      { name: 'requestRewrites', selected: selection.rewrite },
      { name: 'scripts', selected: selection.scripts },
    ];
    for (const entry of entries) {
      if (!entry.selected) {
        continue;
      }
      const item: SyncItemResult = { name: entry.name, ok: false, conflict: false, error: '' };
      if (record[entry.name] === undefined) {
        item.error = 'config_item_missing';
      } else if (conflict) {
        item.conflict = true;
        item.error = 'config_conflict_local_kept';
      } else if (!apply(entry.name, record[entry.name])) {
        item.error = 'config_apply_failed';
      } else {
        item.ok = true;
      }
      report.items.push(item);
    }
    report.ok = report.items.length > 0;
    return report;
  }

  shareEntries(entries: Object[], historyName: string,
               post: (payload: Object) => boolean, batchSize: number = 50): ShareResult {
    if (!this.currentDevice) {
      return { ok: false, error: 'not_connected', batches: 0 };
    }
    if (entries.length === 0) {
      return { ok: false, error: 'share_entries_empty', batches: 0 };
    }
    const size = batchSize > 0 ? batchSize : entries.length;
    const total = Math.ceil(entries.length / size);
    const batchId = `remote-${entries.length}`;
    let batches = 0;
    for (let index = 0; index < total; index++) {
      const payload: HistorySharePayload = {
        shareType: 'history',
        historyName: historyName,
        batchId: batchId,
        batchIndex: index + 1,
        batchTotal: total,
        entries: entries.slice(index * size, (index + 1) * size),
      };
      if (!post(payload)) {
        return { ok: false, error: 'share_rejected', batches: batches };
      }
      batches += 1;
    }
    return { ok: true, error: '', batches: batches };
  }

  private remember(device: RemoteDevice): void {
    this.devices = this.devices.filter((item) =>
      `${item.host}:${item.port}` !== `${device.host}:${device.port}`);
    this.devices.unshift(RemoteService.copyDevice(device));
    if (this.devices.length > MAX_DEVICES) {
      this.devices = this.devices.slice(0, MAX_DEVICES);
    }
  }
}