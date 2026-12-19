/**
 * Device IO for the MITM certificate wizard: the user certificate store, the
 * SHA-256 of the app's own CA, and the two CA files in the sandbox. Every
 * decision and every sentence shown to the user lives in MitmCertState.ets;
 * this file only adapts platform APIs and normalises what they throw.
 *
 * Platform facts (API 26 SDK, @ohos.security.certManager.d.ts): both calls
 * need ohos.permission.ACCESS_CERT_MANAGER (normal level, system_grant), so the
 * check works once the permission is declared in module.json5; without it the
 * store call rejects with 201 and the wizard answers "unknown".
 */
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import certificateManager from '@ohos.security.certManager';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { CaDigestIo, CaFilesIo, CaStoreEntry, CaStoreIo } from './MitmCertState';

function asError(err: Object): Error {
  return err instanceof Error ? err : new Error(String(err));
}

/** The user-trusted CA store as the wizard reads it. */
export class DeviceCaStoreIo implements CaStoreIo {
  async listUserCaUris(): Promise<string[]> {
    // Both calls sit below the API 20 floor, but an older image without them
    // must still produce an honest "unknown" rather than a crash.
    if (typeof certificateManager.getAllUserTrustedCertificates !== 'function') {
      throw new Error('当前系统不支持读取用户证书库');
    }
    let list: Array<certificateManager.CertAbstract> | undefined = undefined;
    try {
      const result: certificateManager.CMResult =
        await certificateManager.getAllUserTrustedCertificates(certificateManager.CertScope.CURRENT_USER);
      list = result.certList;
    } catch (err) {
      throw asError(err as Error);
    }
    const uris: string[] = [];
    if (list !== undefined) {
      for (let i = 0; i < list.length; i++) {
        uris.push(list[i].uri);
      }
    }
    return uris;
  }

  async readUserCa(uri: string): Promise<CaStoreEntry> {
    let info: certificateManager.CertInfo | undefined = undefined;
    try {
      const result: certificateManager.CMResult = await certificateManager.getUserTrustedCertificate(uri);
      info = result.certInfo;
    } catch (err) {
      throw asError(err as Error);
    }
    if (info === undefined) {
      throw new Error('证书详情为空');
    }
    const entry: CaStoreEntry = { fingerprintSha256: info.fingerprintSha256, state: info.state };
    return entry;
  }
}

/** SHA-256 over DER bytes and base64 decoding, both from the platform. */
export class PlatformCaDigestIo implements CaDigestIo {
  base64Decode(text: string): Uint8Array {
    try {
      return new util.Base64Helper().decodeSync(text);
    } catch (err) {
      throw asError(err as Error);
    }
  }

  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
  async sha256Hex(bytes: Uint8Array): Promise<string> {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
      await md.update({ data: bytes });
      const digest: cryptoFramework.DataBlob = await md.digest();
      let hex: string = '';
      for (let i = 0; i < digest.data.length; i++) {
        hex += digest.data[i].toString(16).padStart(2, '0');
      }
      return hex;
    } catch (err) {
      throw asError(err as Error);
    }
  }
}

/** The CA certificate and key in the app sandbox. Existence only: the key is never opened. */
export class DeviceCaFilesIo implements CaFilesIo {
  exists(path: string): boolean {
    return existsFile(path);
  }

  remove(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (err) {
      throw asError(err as Error);
    }
  }
}

function existsFile(path: string): boolean {
  try {
    return fs.accessSync(path);
  } catch (err) {
    return false;
  }
}

/** The CA PEM from disk, '' when the file is missing or unreadable. */
export function readCaPem(caPath: string): string {
  try {
    if (caPath.length === 0 || !fs.accessSync(caPath)) {
      return '';
    }
    return fs.readTextSync(caPath);
  } catch (err) {
    return '';
  }
}
