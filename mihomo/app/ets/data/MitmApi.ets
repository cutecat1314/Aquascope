/**
 * ArkTS wrapper over the MITM proxy NAPI bridge (mitm/napi/mitm_bridge.cpp).
 *
 * The proxy is a separate Go c-shared library (libmihomo_mitm.so) that the
 * bridge dlopen()s, so a proxy rebuild never needs the bridge relinked and a
 * missing library yields a readable error. Every call returns MitmResult
 * instead of throwing, mirroring the kernel bridge.
 */
import mitm from 'libmihomo_mitm_napi.so';
import fs from '@ohos.file.fs';
import { DeviceAllowListIo, writeAllowList } from './MitmAllowFile';
import socket from '@ohos.net.socket';
import certificateManager from '@ohos.security.certManager';

export interface MitmResult {
  ok: boolean;
  error: string;
  value?: string;
}

/** Config document understood by mitm.Config (mitm/proxy.go). */
export interface MitmConfig {
  listen: string;
  caDir: string;
  captureDir: string;
  scriptsDir: string;
  allowHosts: string[];
  /**
   * Takes the allow list from a file instead of `allowHosts` (mitm/allowfile.go):
   * the page edits the file and a proxy owned by another process follows it
   * without a restart. An empty file intercepts no host. Written by
   * `startProxyWithAllowList`; exclusive with a non-empty `allowHosts`.
   */
  allowHostsFile?: string;
  maxBodyBytes: number;
  maxRecords: number;
  upstreamCaPaths: string[];
  /**
   * Optional chain for the origin leg of decrypted traffic (Config.Upstream in
   * mitm/proxy.go): `http(s)://[user:pass@]host:port` or `socks5://...`. Absent
   * means the origin is dialed directly, which is the default.
   */
  upstream?: string;
}

export interface MitmStatus {
  running: boolean;
  addr: string;
  caPath: string;
  startedAt: number;
  records: number;
}

/** One captured exchange, field-for-field with mitm.Session (capture.go). */
export interface MitmRecord {
  id: string;
  startedAt: number;
  durationMs: number;
  host: string;
  method: string;
  path: string;
  status: number;
  tunneled: boolean;
  truncated: boolean;
  reqBytes: number;
  respBytes: number;
  reqHeaders: Record<string, Array<string>>;
  respHeaders: Record<string, Array<string>>;
  reqBodyFile?: string;
  respBodyFile?: string;
  error?: string;
}

export const MITM_PORT: number = 8899;
export const MITM_CA_SUBDIR: string = 'mitm/ca';
export const MITM_CAPTURE_SUBDIR: string = 'mitm/capture';
export const MITM_SCRIPTS_SUBDIR: string = 'mitm/scripts';
export const MITM_MAX_BODY_BYTES: number = 1 << 20;
export const MITM_MAX_RECORDS: number = 200;
export const MITM_EXPORT_SUBDIR: string = 'mitm/exports';
/** The allow-list file the running proxy follows, under `filesDir/mihomo`. */
export const MITM_ALLOW_FILE: string = 'mitm/allow.txt';
export const MITM_EXPORT_BODY_LIMIT: number = 512 * 1024;

/** A class, not an interface: ArkTS rejects untyped object-literal construction. */
export class MitmExportResult {
  ok: boolean = false;
  path: string = '';
  bytes: number = 0;
  error: string = '';
}

/** IO seam so the export document can be tested without a device filesystem. */
export interface MitmExportIo {
  readText(path: string, maxBytes: number): string;
  writeText(path: string, text: string): boolean;
  ensureDir(path: string): void;
}

class FsExportIo implements MitmExportIo {
  readText(path: string, maxBytes: number): string {
    try {
      if (path.length === 0 || !fs.accessSync(path)) return '';
      const text = fs.readTextSync(path);
      return text.length > maxBytes ? text.substring(0, maxBytes) : text;
    } catch (err) {
      return '';
    }
  }

  writeText(path: string, text: string): boolean {
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
        return true;
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  ensureDir(path: string): void {
    try {
      fs.mkdirSync(path, true);
    } catch (err) {
      // Already exists is the normal case; a real failure surfaces when writing.
    }
  }
}

/** Starts (or restarts) the loopback proxy; returns the status JSON on success. */
export function startProxy(cfg: MitmConfig): MitmResult {
  return mitm.start(JSON.stringify(cfg)) as MitmResult;
}

export function stopProxy(): MitmResult {
  return mitm.stop() as MitmResult;
}

/** Null when the proxy is not running or the bridge is unavailable. */
export function proxyStatus(): MitmStatus | null {
  const result = mitm.statusJson() as MitmResult;
  if (!result.ok || result.value === undefined) return null;
  return JSON.parse(result.value) as MitmStatus;
}

export function recentRecords(limit: number): MitmRecord[] {
  const result = mitm.recentJson(limit) as MitmResult;
  if (!result.ok || result.value === undefined) return [];
  return JSON.parse(result.value) as MitmRecord[];
}

export function caPath(): string {
  const result = mitm.caPath() as MitmResult;
  return result.ok && result.value !== undefined ? result.value : '';
}

export function cleanBodies(keep: number): number {
  const result = mitm.cleanBodies(keep) as MitmResult;
  return result.ok && result.value !== undefined ? Number(result.value) : 0;
}

export function lastProxyError(): string {
  const result = mitm.lastError() as MitmResult;
  return result.ok && result.value !== undefined ? result.value : result.error;
}

/** First `maxBytes` characters of a captured body file ('' on any failure). */
export function bodyPreview(filePath: string, maxBytes: number): string {
  if (filePath.length === 0) return '';
  try {
    if (!fs.accessSync(filePath)) return '';
    const text = fs.readTextSync(filePath);
    return text.length > maxBytes ? text.substring(0, maxBytes) + '\n… (truncated)' : text;
  } catch (err) {
    return '';
  }
}

/** Path of the allow-list file the running proxy follows. */
export function allowListPath(filesDir: string): string {
  return `${filesDir}/mihomo/${MITM_ALLOW_FILE}`;
}

/**
 * Builds the config for the app-private directories under `filesDir/mihomo`.
 * `upstream` is the optional chain of the origin leg; the document leaves the
 * key out while it is empty, so the default config is unchanged. With
 * `allowFile` the proxy takes the list from that file and `allowHosts` is
 * left empty.
 */
export function buildConfig(filesDir: string, allowHosts: string[], scriptsEnabled: boolean,
  upstream: string = '', allowFile: string = ''): MitmConfig {
  const cfg: MitmConfig = {
    listen: `127.0.0.1:${MITM_PORT}`,
    caDir: `${filesDir}/mihomo/${MITM_CA_SUBDIR}`,
    captureDir: `${filesDir}/mihomo/${MITM_CAPTURE_SUBDIR}`,
    scriptsDir: scriptsEnabled ? `${filesDir}/mihomo/${MITM_SCRIPTS_SUBDIR}` : '',
    allowHosts: allowHosts,
    maxBodyBytes: MITM_MAX_BODY_BYTES,
    maxRecords: MITM_MAX_RECORDS,
    upstreamCaPaths: upstreamTrustPaths()
  };
  const chain: string = upstream.trim();
  if (chain.length > 0) {
    cfg.upstream = chain;
  }
  if (allowFile.length > 0) {
    cfg.allowHosts = [];
    cfg.allowHostsFile = allowFile;
  }
  return cfg;
}

/**
 * Starts (or restarts) the proxy with `hosts` as a list the page can change
 * while it runs: the list is written to the allow-list file first and the
 * proxy follows that file. When the file cannot be written the proxy starts
 * with the plain list instead (it then needs a restart for a change) and the
 * result says so through `console.warn`.
 */
export function startProxyWithAllowList(filesDir: string, hosts: string[], scriptsEnabled: boolean,
  upstream: string): MitmResult {
  const path: string = allowListPath(filesDir);
  let allowFile: string = '';
  try {
    writeAllowList(new DeviceAllowListIo(), path, hosts);
    allowFile = path;
  } catch (err) {
    console.warn(`mihomo-mitm allow-list file not written: ${err instanceof Error ? err.message : String(err)}`);
  }
  return startProxy(buildConfig(filesDir, allowFile.length > 0 ? [] : hosts, scriptsEnabled, upstream, allowFile));
}

/**
 * Trust anchors for the origin-facing side of the MITM proxy. HarmonyOS keeps
 * system CAs in a store directory that Go's x509.SystemCertPool does not scan,
 * so the directory is passed to the native proxy explicitly. An empty list is
 * allowed: intercepted TLS origins then fail verification with a visible x509
 * error instead of being trusted blindly.
 */
export function upstreamTrustPaths(): string[] {
  const paths: string[] = [];
  try {
    if (typeof certificateManager.getCertificateStorePath === 'function') {
      const path: string = certificateManager.getCertificateStorePath({
        certType: certificateManager.CertType.CA_CERT_SYSTEM
      });
      if (path.length > 0) {
        paths.push(path);
      }
    }
  } catch (err) {
    // Leave the list empty; the native proxy remains fail-closed.
  }
  return paths;
}

/** File name for one exported exchange; ids come from the proxy and are already simple. */
export function exportFileName(record: MitmRecord): string {
  const safe = record.id.replace(/[^A-Za-z0-9._-]/g, '_');
  return `${safe.length === 0 ? 'record' : safe}.json`;
}

/**
 * Builds the self-contained export document: the record plus both captured bodies
 * (capped at MITM_EXPORT_BODY_LIMIT each). Header masking has already happened in
 * the proxy, so what is on disk is safe to hand to the operator.
 */
export function buildExportDocument(record: MitmRecord, io: MitmExportIo): string {
  const requestBody = record.reqBodyFile !== undefined ? io.readText(record.reqBodyFile, MITM_EXPORT_BODY_LIMIT) : '';
  const responseBody = record.respBodyFile !== undefined ? io.readText(record.respBodyFile, MITM_EXPORT_BODY_LIMIT) : '';
  // Built by concatenation rather than an object literal: ArkTS rejects untyped
  // literals (arkts-no-untyped-obj), and JSON.stringify handles the escaping.
  const recordJson = JSON.stringify(record);
  return `{"exportedAt":${Date.now()},"record":${recordJson},"requestBody":${JSON.stringify(requestBody)},"responseBody":${JSON.stringify(responseBody)}}`;
}

/** Export through an explicit IO seam (tests). */
export function exportRecordWith(io: MitmExportIo, filesDir: string, record: MitmRecord): MitmExportResult {
  const dir = `${filesDir}/mihomo/${MITM_EXPORT_SUBDIR}`;
  const path = `${dir}/${exportFileName(record)}`;
  try {
    io.ensureDir(dir);
    const text = buildExportDocument(record, io);
    io.writeText(path, text);
    const result = new MitmExportResult();
    result.ok = true;
    result.path = path;
    result.bytes = text.length;
    return result;
  } catch (err) {
    const result = new MitmExportResult();
    result.error = `export failed: ${(err as Error).message}`;
    return result;
  }
}

/** Export one captured exchange under `filesDir/mihomo/mitm/exports`. */
export function exportRecord(filesDir: string, record: MitmRecord): MitmExportResult {
  return exportRecordWith(new FsExportIo(), filesDir, record);
}

/**
 * True when something accepts connections on the loopback MITM port.
 *
 * The listener lives in whichever process started it (the VPN extension at start,
 * or this page while the tunnel is down), and the two hold separate NAPI instances,
 * so `status()` of one process says nothing about the other. A connect probe is the
 * only cross-process answer, and it is what keeps a route restore from pointing
 * allow-listed hosts at a port nothing is listening on (see MitmRestore).
 */
export async function isMitmListenerUp(port: number): Promise<boolean> {
  const tcp = socket.constructTCPSocketInstance();
  try {
    await tcp.connect({ address: { address: '127.0.0.1', port: port }, timeout: 1000 });
    return true;
  } catch (err) {
    return false;
  } finally {
    try {
      await tcp.close();
    } catch (err) {
      // closing a probe socket is best effort; the answer is already known
    }
  }
}
