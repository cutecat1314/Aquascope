/**
 * HarmonyOS native DocumentViewPicker helper for importing and exporting Clash YAML profiles.
 * Enforces ImportGuard path-traversal filename validation and size limits before touching ProfileStore.
 */
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';
import util from '@ohos.util';
import { validateSafeFileName } from './ImportGuard';
import { sanitizeExportFileName } from './CoreToolboxModel';

const MAX_IMPORT_BYTES = 4 * 1024 * 1024;

export interface ProfilePickerImportResult {
  ok: boolean;
  cancelled: boolean;
  fileName: string;
  content: string;
  error: string;
}

export interface ProfilePickerExportResult {
  ok: boolean;
  cancelled: boolean;
  error: string;
}

function extractUriFileName(uri: string): string {
  const decoded = decodeURIComponent(uri);
  const slash = Math.max(decoded.lastIndexOf('/'), decoded.lastIndexOf('\\'));
  const tail = slash >= 0 ? decoded.substring(slash + 1) : decoded;
  const query = tail.indexOf('?');
  return (query >= 0 ? tail.substring(0, query) : tail).trim();
}

export async function importProfileFromPicker(): Promise<ProfilePickerImportResult> {
  try {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.yaml', '.yml', '.txt'];
    const documentPicker = new picker.DocumentViewPicker();
    const uris = await documentPicker.select(options);
    if (uris.length === 0) {
      return { ok: false, cancelled: true, fileName: '', content: '', error: '已取消选择文件' };
    }
    const uri = uris[0];
    const fileName = extractUriFileName(uri);
    const nameErr = validateSafeFileName(fileName);
    if (nameErr.length > 0) {
      return { ok: false, cancelled: false, fileName: '', content: '', error: `文件名校验未通过：${nameErr}` };
    }
    const handle = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(handle.fd);
      if (stat.size <= 0) {
        return { ok: false, cancelled: false, fileName: fileName, content: '', error: '所选配置文件为空' };
      }
      if (stat.size > MAX_IMPORT_BYTES) {
        return { ok: false, cancelled: false, fileName: fileName, content: '', error: '配置文件超过 4 MiB 限制' };
      }
      const buf = new ArrayBuffer(stat.size);
      const readLen = fs.readSync(handle.fd, buf);
      const decoder = util.TextDecoder.create('utf-8');
      const content = decoder.decodeToString(new Uint8Array(buf, 0, readLen));
      return {
        ok: true,
        cancelled: false,
        fileName: fileName,
        content: content,
        error: ''
      };
    } finally {
      fs.closeSync(handle);
    }
  } catch (err) {
    return {
      ok: false,
      cancelled: false,
      fileName: '',
      content: '',
      error: `读取本地文件失败：${err instanceof Error ? err.message : String(err)}`
    };
  }
}

export async function exportProfileToPicker(profileName: string, content: string): Promise<ProfilePickerExportResult> {
  if (content.trim().length === 0) {
    return { ok: false, cancelled: false, error: '配置内容为空，无法导出' };
  }
  try {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [sanitizeExportFileName(profileName)];
    const documentPicker = new picker.DocumentViewPicker();
    const uris = await documentPicker.save(options);
    if (uris.length === 0) {
      return { ok: false, cancelled: true, error: '已取消导出' };
    }
    const handle = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, content);
    } finally {
      fs.closeSync(handle);
    }
    return { ok: true, cancelled: false, error: '' };
  } catch (err) {
    return {
      ok: false,
      cancelled: false,
      error: `导出文件失败：${err instanceof Error ? err.message : String(err)}`
    };
  }
}
