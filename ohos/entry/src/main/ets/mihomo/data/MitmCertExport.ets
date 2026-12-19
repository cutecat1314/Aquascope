/**
 * Exports the MITM certificate authority so the user can install it.
 *
 * The proxy CA lives in the app sandbox, which the system certificate manager
 * cannot browse. This helper copies the PEM through the system document picker
 * (user picks the destination), which is the supported way to hand a file to
 * "从存储设备安装" in the certificate manager.
 */
import fs from '@ohos.file.fs';
import picker from '@ohos.file.picker';
import { certificatePemBody } from './MitmCertState';

export interface CaExportResult {
  ok: boolean;
  uri: string;
  error: string;
}

export async function exportCaToPicker(caPath: string, fileName: string): Promise<CaExportResult> {
  const result: CaExportResult = { ok: false, uri: '', error: '' };
  if (caPath.length === 0) {
    result.error = 'CA 尚未生成（先启动一次抓包代理）';
    return result;
  }
  let pem = '';
  try {
    pem = fs.readTextSync(caPath);
  } catch (err) {
    result.error = `读取 CA 失败：${err instanceof Error ? err.message : String(err)}`;
    return result;
  }
  // Only a certificate ever leaves the sandbox: a path that points at
  // anything else (the key, an empty or truncated file) is refused here,
  // before the picker is even opened.
  if (certificatePemBody(pem).length === 0) {
    result.error = '导出失败：该文件不是 CA 证书（只导出证书，不导出私钥或其他内容）';
    return result;
  }
  try {
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [fileName];
    const documentPicker = new picker.DocumentViewPicker();
    const uris = await documentPicker.save(options);
    if (uris.length === 0) {
      result.error = '已取消保存';
      return result;
    }
    const handle = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, pem);
    } finally {
      fs.closeSync(handle);
    }
    result.ok = true;
    result.uri = uris[0];
    return result;
  } catch (err) {
    result.error = `导出 CA 失败：${err instanceof Error ? err.message : String(err)}`;
    return result;
  }
}
