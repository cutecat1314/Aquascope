/**
 * Filesystem adapter for ConfigReload / Subscription on the device.
 *
 * The reload workflow is IO-injected so the host test can run it in memory; this
 * class is the only place that touches @ohos.file.fs. Paths are absolute; the
 * caller passes the kernel home (`<filesDir>/mihomo`).
 */
import fs from '@ohos.file.fs';
import { ReloadIo } from '../config/ConfigReload';

export class DeviceReloadIo implements ReloadIo {
  writeText(path: string, text: string): void {
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  readText(path: string): string {
    try {
      return fs.readTextSync(path);
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  removeFile(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }
}

/** Kernel home directory: `<filesDir>/mihomo` (matches MihomoController). */
export function kernelHomeDir(filesDir: string): string {
  return `${filesDir}/mihomo`;
}

/** The file a kernel restart loads. */
export const MAIN_CONFIG_FILE: string = 'config.min.yaml';
