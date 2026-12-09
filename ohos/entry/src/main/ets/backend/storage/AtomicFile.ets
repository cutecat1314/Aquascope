import fs from '@ohos.file.fs';

export class AtomicFile {
  static writeAtomic(path: string, content: string, keepBackup: boolean): void {
    const temporary = path + '.tmp.' + Date.now().toString(36);
    const file = fs.openSync(temporary,
      fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, content);
      fs.fsyncSync(file.fd);
    } finally {
      fs.closeSync(file);
    }
    if (keepBackup && fs.accessSync(path)) {
      fs.copyFileSync(path, path + '.bak');
    }
    if (fs.accessSync(path)) {
      fs.unlinkSync(path);
    }
    fs.renameSync(temporary, path);
  }

  static read(path: string): string | null {
    if (!fs.accessSync(path)) {
      return null;
    }
    return fs.readTextSync(path);
  }

  static ensureDirectory(path: string): void {
    if (!fs.accessSync(path)) {
      fs.mkdirSync(path, true);
    }
  }
}