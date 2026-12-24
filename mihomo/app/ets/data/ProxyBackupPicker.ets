/**
 * HarmonyOS native DocumentViewPicker helper for exporting and importing full proxy backups (.json).
 */
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';
import util from '@ohos.util';
import { validateSafeFileName } from './ImportGuard';

const MAX_BACKUP_BYTES = 8 * 1024 * 1024;

export interface BackupPickerReadResult {
  ok: boolean;
  cancelled: boolean;
  text: string;
  error: string;
}

export interface BackupPickerWriteResult {
  ok: boolean;
  cancelled: boolean;
  error: string;
}

function extractFileName(uri: string): string {
  const decoded = decodeURIComponent(uri);
  const slash = Math.max(decoded.lastIndexOf('/'), decoded.lastIndexOf('\\'));
  const tail = slash >= 0 ? decoded.substring(slash + 1) : decoded;
  const q = tail.indexOf('?');
  return (q >= 0 ? tail.substring(0, q) : tail).trim();
}

export async function exportBackupToPicker(jsonText: string): Promise<BackupPickerWriteResult> {
  try {
    const now = new Date();
    const pad = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    const stamp = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}-${pad(now.getHours())}${pad(now.getMinutes())}`;
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [`aquascope-backup-${stamp}.json`];
    const docPicker = new picker.DocumentViewPicker();
    const uris = await docPicker.save(options);
    if (uris.length === 0) {
      return { ok: false, cancelled: true, error: '已取消导出备份' };
    }
    const handle = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, jsonText);
    } finally {
      fs.closeSync(handle);
    }
    return { ok: true, cancelled: false, error: '' };
  } catch (err) {
    return {
      ok: false,
      cancelled: false,
      error: `导出备份失败：${err instanceof Error ? err.message : String(err)}`
    };
  }
}

export async function importBackupFromPicker(): Promise<BackupPickerReadResult> {
  try {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.json'];
    const docPicker = new picker.DocumentViewPicker();
    const uris = await docPicker.select(options);
    if (uris.length === 0) {
      return { ok: false, cancelled: true, text: '', error: '已取消选择备份文件' };
    }
    const uri = uris[0];
    const nameErr = validateSafeFileName(extractFileName(uri));
    if (nameErr.length > 0) {
      return { ok: false, cancelled: false, text: '', error: `文件名不合法：${nameErr}` };
    }
    const handle = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(handle.fd);
      if (stat.size <= 0) {
        return { ok: false, cancelled: false, text: '', error: '备份文件为空' };
      }
      if (stat.size > MAX_BACKUP_BYTES) {
        return { ok: false, cancelled: false, text: '', error: '备份文件超过 8 MiB 上限' };
      }
      const buf = new ArrayBuffer(stat.size);
      const len = fs.readSync(handle.fd, buf);
      const decoder = util.TextDecoder.create('utf-8');
      return {
        ok: true,
        cancelled: false,
        text: decoder.decodeToString(new Uint8Array(buf, 0, len)),
        error: ''
      };
    } finally {
      fs.closeSync(handle);
    }
  } catch (err) {
    return {
      ok: false,
      cancelled: false,
      text: '',
      error: `读取备份失败：${err instanceof Error ? err.message : String(err)}`
    };
  }
}
