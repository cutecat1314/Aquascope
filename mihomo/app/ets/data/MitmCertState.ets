/**
 * MITM certificate wizard state (task book P3 #6): export -> trust check ->
 * install guide -> remove guide -> reset.
 *
 * Everything here is pure and every IO is injected, so the host tests can pin
 * the decisions and the wording without a device. The honest states are the
 * point: the trust check only reports "present" when the user certificate store
 * was read and the CA's fingerprint was found in it. Anything else - no CA yet,
 * no permission, an unreadable store, an entry that could not be read - is
 * "unknown", and the page says so instead of guessing.
 *
 * Platform facts this module relies on (API 26 SDK):
 *   - certificateManager.getAllUserTrustedCertificates / getUserTrustedCertificate
 *     need ohos.permission.ACCESS_CERT_MANAGER (normal, system_grant);
 *   - installing or removing a user CA needs ohos.permission.ACCESS_USER_TRUSTED_CERT
 *     (system_core), so the app can only describe the system settings path.
 */

/** The user CA store was read and holds this CA. */
export const CA_TRUST_PRESENT: string = 'present';
/** The user CA store was read in full and does not hold this CA. */
export const CA_TRUST_ABSENT: string = 'absent';
/** Found in the store, but the system flags it as not enabled. */
export const CA_TRUST_DISABLED: string = 'disabled';
/** Could not be determined; `reason` says why. Never rendered as trusted or untrusted. */
export const CA_TRUST_UNKNOWN: string = 'unknown';

export const CA_CERT_FILE: string = 'ca.crt';
export const CA_KEY_FILE: string = 'ca.key';
export const CA_EXPORT_FILE_NAME: string = 'aquascope-mitm-ca.pem';
/** Subject CN of the CA the proxy generates (mihomo/mitm/ca.go). */
export const CA_SUBJECT_CN: string = 'Aquascope MITM CA';

export const PINNING_NOTE: string =
  '证书被系统信任不代表所有流量都能解密：启用了 SSL Pinning 的应用会拒绝被替换的证书，本功能不绕过 SSL Pinning。';

/** One user CA as the wizard needs it: fingerprint plus the system's enabled flag. */
export interface CaStoreEntry {
  fingerprintSha256: string;
  state: boolean;
}

/** The part of the user certificate store the wizard reads. */
export interface CaStoreIo {
  /** URIs of the user-trusted CA certificates; throws when the store cannot be read. */
  listUserCaUris(): Promise<string[]>;
  /** One user CA; throws when that entry cannot be read. */
  readUserCa(uri: string): Promise<CaStoreEntry>;
}

/** What computing the app's own fingerprint needs from the platform. */
export interface CaDigestIo {
  base64Decode(text: string): Uint8Array;
  sha256Hex(bytes: Uint8Array): Promise<string>;
}

/** Deletes the CA files; `remove` throws when the file cannot be deleted. */
export interface CaFilesIo {
  exists(path: string): boolean;
  remove(path: string): void;
}

export interface MitmCaTrust {
  state: string;
  reason: string;
  checkedAt: number;
  /** How many user CAs the store holds; 0 when it could not be read. */
  storeSize: number;
}

export interface MitmCaReset {
  ok: boolean;
  removedKey: boolean;
  removedCert: boolean;
  error: string;
}

const PEM_CERT_BEGIN: string = '-----BEGIN CERTIFICATE-----';
const PEM_CERT_END: string = '-----END CERTIFICATE-----';

/** Lowercase hex without separators, so any system format compares equal. */
export function normalizeFingerprint(text: string): string {
  return text.replace(/[^0-9a-fA-F]/g, '').toLowerCase();
}

/**
 * Base64 body of the first CERTIFICATE block, or '' when the text is not a
 * certificate. A key never counts: the wizard must not be able to fingerprint,
 * display or hand on private key material by accident.
 */
export function certificatePemBody(pem: string): string {
  if (pem.indexOf('PRIVATE KEY') >= 0) {
    return '';
  }
  const start = pem.indexOf(PEM_CERT_BEGIN);
  const end = pem.indexOf(PEM_CERT_END);
  if (start < 0 || end < start) {
    return '';
  }
  return pem.substring(start + PEM_CERT_BEGIN.length, end).replace(/[^A-Za-z0-9+/=]/g, '');
}

/** SHA-256 over the DER (normalized hex), the value the system shows for the same certificate. */
export async function pemFingerprint(pem: string, io: CaDigestIo): Promise<string> {
  const body = certificatePemBody(pem);
  if (body.length === 0) {
    return '';
  }
  return normalizeFingerprint(await io.sha256Hex(io.base64Decode(body)));
}

function trustResult(stateName: string, reason: string, storeSize: number): MitmCaTrust {
  const result: MitmCaTrust = { state: stateName, reason: reason, checkedAt: Date.now(), storeSize: storeSize };
  return result;
}

function describeError(err: Object): string {
  return err instanceof Error ? err.message : String(err);
}

/**
 * Looks the CA up in the user certificate store. "absent" needs the whole store
 * to be readable; one unreadable entry is enough to answer "unknown", because
 * that entry could be the one that was installed.
 */
export async function checkCaTrust(io: CaStoreIo, caFingerprint: string): Promise<MitmCaTrust> {
  const wanted: string = normalizeFingerprint(caFingerprint);
  if (wanted.length === 0) {
    return trustResult(CA_TRUST_UNKNOWN, 'CA 尚未生成：启动一次抓包代理后再检查', 0);
  }
  let uris: string[] = [];
  try {
    uris = await io.listUserCaUris();
  } catch (err) {
    return trustResult(CA_TRUST_UNKNOWN, `无法读取用户证书库：${describeError(err as Error)}`, 0);
  }
  let unreadable: number = 0;
  for (let i = 0; i < uris.length; i++) {
    let entry: CaStoreEntry;
    try {
      entry = await io.readUserCa(uris[i]);
    } catch (err) {
      unreadable++;
      continue;
    }
    if (normalizeFingerprint(entry.fingerprintSha256) !== wanted) {
      continue;
    }
    if (!entry.state) {
      return trustResult(CA_TRUST_DISABLED, '', uris.length);
    }
    return trustResult(CA_TRUST_PRESENT, '', uris.length);
  }
  if (unreadable > 0) {
    return trustResult(CA_TRUST_UNKNOWN, `用户证书库中有 ${unreadable} 项无法读取，不能断定未信任`, uris.length);
  }
  return trustResult(CA_TRUST_ABSENT, '', uris.length);
}

export function trustHeadline(trust: MitmCaTrust): string {
  if (trust.state === CA_TRUST_PRESENT) {
    return '系统用户证书库中已有本 CA';
  }
  if (trust.state === CA_TRUST_DISABLED) {
    return '用户证书库中有本 CA，但被系统标记为未启用';
  }
  if (trust.state === CA_TRUST_ABSENT) {
    return '系统用户证书库中没有本 CA';
  }
  return '无法检测证书信任状态';
}

export function trustDetail(trust: MitmCaTrust): string {
  if (trust.state === CA_TRUST_PRESENT) {
    return '这只说明系统证书库信任本 CA；浏览器或应用是否信任用户 CA 由各自决定，以实际抓包结果为准。';
  }
  if (trust.state === CA_TRUST_DISABLED) {
    return '请在系统设置的证书管理中确认它的状态；本页不会替你启用。';
  }
  if (trust.state === CA_TRUST_ABSENT) {
    return '请先「导出 CA」，再按下方步骤在系统设置中安装，然后回到这里重新检查。';
  }
  return `${trust.reason}；请在系统设置中自行确认，本页不会替你判定。`;
}

/** Fingerprint in colon-separated upper-case groups, the layout system detail pages use. */
export function formatFingerprint(fingerprint: string): string {
  const hex: string = normalizeFingerprint(fingerprint);
  const groups: string[] = [];
  for (let i = 0; i + 1 < hex.length; i += 2) {
    groups.push(hex.substring(i, i + 2).toUpperCase());
  }
  return groups.join(':');
}

/**
 * Installing a user CA is a system-settings action (the install API needs a
 * system_core permission). The menu path differs between system versions, so
 * the steps name the common locations and the search fallback.
 */
export function installGuideSteps(): string[] {
  return [
    `1. 点「导出 CA…」，把 ${CA_EXPORT_FILE_NAME} 保存到「下载」或「文件管理」里记得住的位置。`,
    '2. 打开系统设置，进入「隐私和安全 → 证书与凭据」（部分版本在「安全 → 更多安全设置 → 加密和凭据」；找不到时在设置顶部搜索「证书」）。',
    `3. 选择「从存储设备安装」→「CA 证书」，选取刚保存的 ${CA_EXPORT_FILE_NAME}。`,
    '4. 系统会要求确认锁屏凭据，并提示该证书可用于监视网络流量——这正是 MITM 抓包的原理，确认后继续。',
    '5. 回到本页点「重新检查」。显示「已有本 CA」只代表系统证书库已收录；具体应用是否信任用户 CA 由各应用决定。'
  ];
}

/** Removing the CA is a system-settings action for the same reason as installing. */
export function removeGuideSteps(): string[] {
  return [
    '1. 打开系统设置，进入「隐私和安全 → 证书与凭据」（找不到时在设置顶部搜索「证书」）。',
    `2. 在「用户」或「CA 证书 → 用户」列表中找到「${CA_SUBJECT_CN}」。`,
    '3. 点开该证书并选择「删除 / 移除」，按系统提示确认。',
    '4. 回到本页点「重新检查」；显示「没有本 CA」即表示已移除。应用没有系统级权限替你移除证书。'
  ];
}

export function caCertPath(caDir: string): string {
  return `${caDir}/${CA_CERT_FILE}`;
}

export function caKeyPath(caDir: string): string {
  return `${caDir}/${CA_KEY_FILE}`;
}

/**
 * Deletes the CA private key and certificate. The key goes first; if that fails
 * nothing else is touched, so the pair on disk is never left half-deleted in a
 * way that keeps a key without its certificate. `ok` additionally requires both
 * paths to be gone afterwards: a remove that silently kept the file is not a
 * reset. The proxy generates a fresh CA on its next start.
 */
export function resetCaFiles(io: CaFilesIo, caDir: string): MitmCaReset {
  const keyPath: string = caKeyPath(caDir);
  const certPath: string = caCertPath(caDir);
  const result: MitmCaReset = { ok: false, removedKey: false, removedCert: false, error: '' };
  if (io.exists(keyPath)) {
    try {
      io.remove(keyPath);
      result.removedKey = true;
    } catch (err) {
      result.error = `删除 CA 私钥失败：${describeError(err as Error)}`;
      return result;
    }
  }
  if (io.exists(certPath)) {
    try {
      io.remove(certPath);
      result.removedCert = true;
    } catch (err) {
      result.error = `删除 CA 证书失败：${describeError(err as Error)}`;
      return result;
    }
  }
  if (io.exists(keyPath) || io.exists(certPath)) {
    result.error = 'CA 文件仍然存在，重置未完成';
    return result;
  }
  result.ok = true;
  return result;
}

/** Shown in the confirmation dialog before the CA is reset. */
export function resetWarning(kernelRunning: boolean, pageProxyRunning: boolean): string {
  let when: string = '下次启动抓包代理时会生成新的 CA。';
  if (kernelRunning) {
    when = 'VPN 运行中：扩展进程里的代理仍在使用旧 CA，重启 VPN 后才会生成并使用新 CA。';
  } else if (pageProxyRunning) {
    when = '本页启动的代理会被停止；重新打开开关即以新 CA 启动。';
  }
  return `将删除当前 CA 证书与私钥（私钥只存在于应用沙箱，删除后不可恢复）。${when}` +
    '已安装到系统证书库的旧 CA 不会自动移除，需要按「移除」步骤手动删除；已导出的旧证书与它签发过的站点证书全部作废。';
}

/** After the proxy restarted: did the CA really change? */
export function caRotated(previous: string, current: string): string {
  if (current.length === 0) {
    return '新 CA 尚未生成：启动一次抓包代理后再检查';
  }
  if (previous.length === 0) {
    return `当前 CA 指纹 ${formatFingerprint(current)}（没有重置前的指纹可比对）`;
  }
  if (normalizeFingerprint(previous) === normalizeFingerprint(current)) {
    return '当前 CA 与重置前指纹相同：重置没有生效，请确认代理已重新启动';
  }
  return `CA 已重置，新指纹 ${formatFingerprint(current)}`;
}

/** The CA file to read: the running proxy's path, else the sandbox path (KNOWN-ISSUES K22). */
export function caPathFor(filesDir: string, caSubdir: string, runningCaPath: string): string {
  if (runningCaPath.length > 0) {
    return runningCaPath;
  }
  return `${filesDir}/mihomo/${caSubdir}/${CA_CERT_FILE}`;
}
