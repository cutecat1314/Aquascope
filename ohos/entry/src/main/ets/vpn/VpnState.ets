import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';

class VpnControl {
  token: number = 0;
}

class VpnStatus {
  token: number = 0;
  running: boolean = false;
  starting: boolean = false;
  error: string = '';
}

/** The VPN extension has its own process. Share small, atomic status files in
 * application storage; only the UI process writes the authoritative token. */
type VpnStateListener = () => void;

export class VpnStateStore {
  static running: boolean = false;
  static starting: boolean = false;
  static token: number = 0;
  static error: string = '';
  private static listeners: Set<VpnStateListener> = new Set();
  private static directory: string = '';

  static initialize(directory: string): void {
    if (typeof directory !== 'string' || directory.length === 0) return;
    VpnStateStore.directory = directory;
    VpnStateStore.refresh();
  }

  static adoptStart(token: number): boolean {
    if (VpnStateStore.directory.length > 0 && VpnStateStore.controlToken() !== token) return false;
    VpnStateStore.token = token;
    VpnStateStore.starting = true;
    VpnStateStore.running = false;
    VpnStateStore.error = '';
    return VpnStateStore.publish();
  }

  static refresh(): void {
    if (VpnStateStore.directory.length === 0) return;
    const current: number = VpnStateStore.controlToken();
    if (current < VpnStateStore.token) return;
    try {
      const status: VpnStatus = JSON.parse(fileIo.readTextSync(
        `${VpnStateStore.directory}/vpn-state-${current}.json`)) as VpnStatus;
      if (status.token !== current || typeof status.running !== 'boolean' || typeof status.starting !== 'boolean' ||
        typeof status.error !== 'string') return;
      const changed: boolean = VpnStateStore.token !== current || VpnStateStore.running !== status.running ||
        VpnStateStore.starting !== status.starting || VpnStateStore.error !== status.error;
      VpnStateStore.token = current;
      VpnStateStore.running = status.running;
      VpnStateStore.starting = status.starting;
      VpnStateStore.error = status.error;
      if (changed) VpnStateStore.notify();
    } catch (_) {
      if (current > VpnStateStore.token) {
        VpnStateStore.token = current;
        VpnStateStore.running = false;
        VpnStateStore.starting = false;
        VpnStateStore.error = '';
        VpnStateStore.notify();
      }
    }
  }

  private static controlToken(): number {
    try {
      const control: VpnControl = JSON.parse(fileIo.readTextSync(
        `${VpnStateStore.directory}/vpn-control.json`)) as VpnControl;
      return typeof control.token === 'number' && Number.isInteger(control.token) && control.token >= 0 ? control.token : 0;
    } catch (_) { return 0; }
  }

  private static writeControl(): boolean {
    const control = new VpnControl();
    control.token = VpnStateStore.token;
    return VpnStateStore.write('vpn-control.json', JSON.stringify(control));
  }

  private static publish(): boolean {
    const status = new VpnStatus();
    status.token = VpnStateStore.token;
    status.running = VpnStateStore.running;
    status.starting = VpnStateStore.starting;
    status.error = VpnStateStore.error;
    return VpnStateStore.write(`vpn-state-${status.token}.json`, JSON.stringify(status));
  }

  private static write(name: string, text: string): boolean {
    if (VpnStateStore.directory.length === 0) return true;
    const path: string = `${VpnStateStore.directory}/${name}`;
    try {
      const file = fileIo.openSync(`${path}.tmp`, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        const bytes = new util.TextEncoder().encodeInto(text);
        let offset: number = 0;
        while (offset < bytes.length) {
          const count: number = fileIo.writeSync(file.fd, bytes.buffer.slice(bytes.byteOffset + offset, bytes.byteOffset + bytes.length));
          if (count <= 0) throw new Error('Incomplete VPN state write');
          offset += count;
        }
      } finally { fileIo.closeSync(file); }
      fileIo.renameSync(`${path}.tmp`, path);
      return true;
    } catch (_) { return false; }
  }

  static addListener(listener: VpnStateListener): void { VpnStateStore.listeners.add(listener); }
  static removeListener(listener: VpnStateListener): void { VpnStateStore.listeners.delete(listener); }

  private static notify(): void {
    VpnStateStore.listeners.forEach((listener: VpnStateListener) => {
      try { listener(); } catch (_) {}
    });
  }

  static beginStart(): number {
    VpnStateStore.token = Math.max(VpnStateStore.token, VpnStateStore.controlToken()) + 1;
    VpnStateStore.running = false;
    VpnStateStore.starting = true;
    VpnStateStore.error = '';
    if (!VpnStateStore.writeControl()) {
      VpnStateStore.starting = false;
      VpnStateStore.error = 'Could not write VPN start state';
    }
    VpnStateStore.notify();
    return VpnStateStore.token;
  }

  static cancelStart(): void {
    if (VpnStateStore.starting) {
      VpnStateStore.token++;
      VpnStateStore.starting = false;
      VpnStateStore.running = false;
      VpnStateStore.writeControl();
      VpnStateStore.notify();
    }
  }

  static started(token: number): boolean {
    if (token !== VpnStateStore.token) return false;
    if (VpnStateStore.directory.length > 0 && VpnStateStore.controlToken() !== token) return false;
    VpnStateStore.starting = false;
    VpnStateStore.running = true;
    VpnStateStore.error = '';
    if (!VpnStateStore.publish()) {
      VpnStateStore.running = false;
      VpnStateStore.error = 'Could not publish VPN running state';
      return false;
    }
    VpnStateStore.notify();
    return true;
  }

  static stopped(token: number, error: string = ''): void {
    if (token !== VpnStateStore.token) return;
    VpnStateStore.starting = false;
    VpnStateStore.running = false;
    VpnStateStore.error = error;
    VpnStateStore.publish();
    VpnStateStore.notify();
  }
}
