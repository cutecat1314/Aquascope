/**
 * Filesystem adapter for the module store on the device.
 *
 * ModuleStore.ets is IO-injected so host tests can run it in memory; this class is
 * the only place that touches @ohos.file.fs for module files. It is shared by the
 * module page and by the kernel page, which re-applies module rules after a
 * subscription update replaces the whole configuration.
 */
import fs from '@ohos.file.fs';
import { ModuleIo } from './ModuleStore';
import { ArgumentIo } from './ModuleArguments';

export class DeviceModuleIo implements ModuleIo {
  readText(path: string): string | null {
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      return fs.readTextSync(path);
    } catch (readErr) {
      return null;
    }
  }

  writeText(path: string, text: string): void {
    try {
      const slash: number = path.lastIndexOf('/');
      const dir: string = slash > 0 ? path.substring(0, slash) : '';
      if (dir.length > 0 && !fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  remove(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (removeErr) {
      // already gone
    }
  }
}

/** Read/write adapter for a module's stored `[Argument]` values (`arguments.json`). */
export class DeviceArgumentIo implements ArgumentIo {
  readText(path: string): string | null {
    try {
      if (!fs.accessSync(path)) {
        return null;
      }
      return fs.readTextSync(path);
    } catch (readErr) {
      return null;
    }
  }

  writeText(path: string, text: string): void {
    try {
      const slash: number = path.lastIndexOf('/');
      const dir: string = slash > 0 ? path.substring(0, slash) : '';
      if (dir.length > 0 && !fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }
}
