/**
 * 脚本引擎装载：引擎随 HAP 以 `libs/arm64-v8a/libmihomo_script.so` 发布。
 *
 * HarmonyOS 只允许 dlopen 应用签名 libs 下的 .so：把引擎复制到 filesDir 会得到
 * “Error loading shared library ... No error information”，即使文件是 0755。
 * 因此内置引擎直接按包名装载；下载更新入口保留给允许私有目录 dlopen 的环境，
 * 当前真机不可用。
 *
 * 安全边界：
 * - 下载只接受 `https://`，不做明文 HTTP，且必须显式给出 64 位 SHA-256；
 * - 内置引擎来自本 HAP，不校验哈希，但同样只写入应用私有目录；
 * - 引擎只被 `dlopen` 到 VPN 进程内，不写系统目录、不改 libs。
 */
import http from '@ohos.net.http';
import fs from '@ohos.file.fs';
import fileio from '@ohos.fileio';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { scriptInstall } from '../core/MihomoBridge';

export const ENGINE_FILE_NAME = 'libmihomo_script.so';
/** Engine packaged under entry/libs; HarmonyOS only dlopens app-signed libs. */
export const PACKAGED_ENGINE_NAME = 'libmihomo_script.so';
export const ENGINE_DIR = 'engine';
/** HAP rawfile 内的引擎路径（构建时从 mihomo/core 的 Release 产物复制）。 */
export const BUNDLED_ENGINE_PATH = 'engine/libmihomo_script.so';

/** 内置引擎已覆盖正常安装；下载地址仅供更新/调试，留空即禁用。 */
export const DEFAULT_ENGINE_URL = '';
export const DEFAULT_ENGINE_SHA256 = '';

export interface EngineDownload {
  ok: boolean;
  data: ArrayBuffer;
  error: string;
}

export interface EngineIo {
  request(url: string): Promise<EngineDownload>;
  write(path: string, data: ArrayBuffer): boolean;
  sha256(data: ArrayBuffer): Promise<string>;
  install(path: string): EngineInstallCall;
}

/** 内置引擎只需要“读 rawfile → 落盘 → 装载”。 */
export interface EngineResourceIo {
  readBundled(): Promise<ArrayBuffer>;
  write(path: string, data: ArrayBuffer): boolean;
  install(path: string): EngineInstallCall;
}

export interface EngineInstallCall {
  ok: boolean;
  error: string;
}

export interface EngineInstallResult {
  ok: boolean;
  path: string;
  error: string;
}

export function enginePath(filesDir: string): string {
  return `${filesDir}/${ENGINE_DIR}/${ENGINE_FILE_NAME}`;
}

/**
 * The loader maps the engine with PROT_EXEC; a 0600 file is rejected by the
 * kernel even though the bytes are valid, so make the private copy executable.
 */
export function makeEngineExecutable(path: string): void {
  try {
    fileio.chmodSync(path, 0o755);
  } catch (err) {
    console.warn(`mihomo-script engine chmod failed: ${err instanceof Error ? err.message : String(err)}`);
  }
}

export function engineUrlAllowed(url: string): boolean {
  return /^https:\/\/[^\s]+$/i.test(url);
}

export function normalizeSha256(value: string): string {
  return value.trim().toLowerCase();
}

export function verifyEngineHash(expected: string, actual: string): boolean {
  const want = normalizeSha256(expected);
  const got = normalizeSha256(actual);
  if (want.length !== 64 || got.length !== 64) return false;
  return want === got;
}

/** 引擎文件落盘：目录不存在则创建，失败返回 false。 */
export function writeEngineFile(path: string, data: ArrayBuffer): boolean {
  try {
    const dir = path.substring(0, path.lastIndexOf('/'));
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, data);
    fs.closeSync(file);
    makeEngineExecutable(path);
    return true;
  } catch (err) {
    return false;
  }
}

export function loadEngine(path: string): EngineInstallCall {
  try {
    const result = scriptInstall(path);
    return { ok: result.ok, error: result.ok ? '' : result.error };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  }
}

/** Loads the engine shipped in the HAP's native lib directory. */
export function loadPackagedEngine(): EngineInstallCall {
  return loadEngine(PACKAGED_ENGINE_NAME);
}

/**
 * 下载→校验→落盘→装载。顺序固定：哈希不过不写盘，写盘失败不装载，
 * 装载失败保留文件但仍报错（下次可直接重试装载）。
 */
export async function installEngine(io: EngineIo, url: string, expectedSha256: string, filesDir: string): Promise<EngineInstallResult> {
  if (!engineUrlAllowed(url)) {
    return { ok: false, path: '', error: '脚本引擎地址必须是 https://' };
  }
  const expected = normalizeSha256(expectedSha256);
  if (expected.length !== 64) {
    return { ok: false, path: '', error: '缺少 64 位 SHA-256 校验值' };
  }
  const downloaded = await io.request(url);
  if (!downloaded.ok) {
    return { ok: false, path: '', error: downloaded.error };
  }
  const actual = await io.sha256(downloaded.data);
  if (!verifyEngineHash(expected, actual)) {
    return { ok: false, path: '', error: `SHA-256 不匹配：期望 ${expected}，实际 ${actual}` };
  }
  const target = enginePath(filesDir);
  if (!io.write(target, downloaded.data)) {
    return { ok: false, path: target, error: '写入脚本引擎文件失败' };
  }
  const loaded = io.install(target);
  if (!loaded.ok) {
    return { ok: false, path: target, error: `装载失败：${loaded.error}` };
  }
  return { ok: true, path: target, error: '' };
}

/** 安装 HAP 内置引擎：读 rawfile → 落盘 → 装载；不依赖网络与外部托管。 */
export async function installBundledEngine(io: EngineResourceIo, filesDir: string): Promise<EngineInstallResult> {
  let data: ArrayBuffer;
  try {
    data = await io.readBundled();
  } catch (err) {
    return { ok: false, path: '', error: `读取内置引擎失败：${err instanceof Error ? err.message : String(err)}` };
  }
  if (data.byteLength === 0) {
    return { ok: false, path: '', error: '内置脚本引擎为空' };
  }
  const target = enginePath(filesDir);
  if (!io.write(target, data)) {
    return { ok: false, path: target, error: '写入脚本引擎文件失败' };
  }
  const loaded = io.install(target);
  if (!loaded.ok) {
    return { ok: false, path: target, error: `装载失败：${loaded.error}` };
  }
  return { ok: true, path: target, error: '' };
}

/** 真机 IO：http 二进制下载 + fs 落盘 + cryptoFramework SHA-256 + NAPI 装载。 */
export class DeviceEngineIo implements EngineIo {
  async request(url: string): Promise<EngineDownload> {
    const client = http.createHttp();
    try {
      const response = await client.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000,
      });
      if (response.responseCode !== 200) {
        return { ok: false, data: new ArrayBuffer(0), error: `下载失败：HTTP ${response.responseCode}` };
      }
      const data = response.result as ArrayBuffer;
      if (data.byteLength === 0) {
        return { ok: false, data: new ArrayBuffer(0), error: '下载内容为空' };
      }
      return { ok: true, data: data, error: '' };
    } catch (err) {
      return { ok: false, data: new ArrayBuffer(0), error: `下载异常：${String(err)}` };
    } finally {
      client.destroy();
    }
  }

  write(path: string, data: ArrayBuffer): boolean {
    return writeEngineFile(path, data);
  }

  /*
   * The crypto syscap tags of createMd/update/digest carry `[since ...]` version
   * ranges, so the compiler cannot match its literal canIUse() guard to the syscap
   * name. compatibleSdkVersion is API 20 and the MessageDigest syscap exists since
   * API 12; the guard below still refuses to call the API when it is missing.
   */
  @SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
  async sha256(data: ArrayBuffer): Promise<string> {
    if (canIUse('SystemCapability.Security.CryptoFramework.MessageDigest')) {
      try {
        const md = cryptoFramework.createMd('SHA256');
        await md.update({ data: new Uint8Array(data) });
        const digest = await md.digest();
        let hex = '';
        for (let i = 0; i < digest.data.length; i++) {
          hex += digest.data[i].toString(16).padStart(2, '0');
        }
        return hex;
      } catch (err) {
        throw err instanceof Error ? err : new Error(String(err));
      }
    }
    throw new Error('sha256_unavailable');
  }

  install(path: string): EngineInstallCall {
    return loadEngine(path);
  }
}

/** 读 HAP rawfile 的引擎并复用同一套落盘/装载实现。 */
export class DeviceBundledEngineIo implements EngineResourceIo {
  private context: common.Context;

  constructor(context: common.Context) {
    this.context = context;
  }

  async readBundled(): Promise<ArrayBuffer> {
    // getRawFileContent 是 @throws API：失败时原样抛给 installBundledEngine 的日志路径。
    let data: Uint8Array;
    try {
      data = await this.context.resourceManager.getRawFileContent(BUNDLED_ENGINE_PATH);
    } catch (err) {
      throw err as Error;
    }
    const copy = new Uint8Array(data.length);
    copy.set(data);
    return copy.buffer as ArrayBuffer;
  }

  write(path: string, data: ArrayBuffer): boolean {
    return writeEngineFile(path, data);
  }

  install(path: string): EngineInstallCall {
    return loadEngine(path);
  }
}

/** 引擎文件是否已存在（只做存在性判断，不代替哈希校验）。 */
export function enginePresent(filesDir: string): boolean {
  try {
    return fs.accessSync(enginePath(filesDir));
  } catch (err) {
    return false;
  }
}
