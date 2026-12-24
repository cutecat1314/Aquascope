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
   * Takes the allow list from a file instead of `allowHosts` (mitm/allowfile.go).
   * Capture now runs in "every host" mode (`allowHosts: []`), so the app does
   * not set this; the field stays for the proxy's own config contract.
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
  /** Optional loopback read-only admin listener for MCP inspection. */
  adminListen?: string;
  adminSecret?: string;
}

export interface MitmTlsFallback {
  count: number;
  activeHosts: number;
  lastHost?: string;
  lastReason?: string;
  lastAt?: number;
}

export interface MitmStatus {
  running: boolean;
  addr: string;
  caPath: string;
  startedAt: number;
  records: number;
  tlsFallback?: MitmTlsFallback;
}

/** Negotiated TLS state of one client/origin leg (mitm.tlsSessionSnapshot). */
export interface MitmTlsSession {
  version: string;
  cipherSuite: string;
  alpn: string;
  serverName: string;
  peerSubject: string;
  peerIssuer: string;
  peerSha256: string;
}

/** Capabilities offered before a client handshake completed or was rejected. */
export interface MitmClientHello {
  serverName: string;
  alpn: Array<string>;
  versions: Array<string>;
}

/** One captured exchange, field-for-field with mitm.sessionRecord (capture.go). */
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
  /** Actual protocols negotiated on the two independent HTTP legs. */
  clientProtocol?: string;
  originProtocol?: string;
  /** TLS state; absent on old records, plaintext HTTP and blind tunnels. */
  clientTls?: MitmTlsSession;
  originTls?: MitmTlsSession;
  /** Offered capabilities retained when a client rejects the proxy certificate. */
  clientHello?: MitmClientHello;
  /** Stage breakdown of the origin leg; absent on records written by older builds. */
  timing?: MitmTiming;
  /** Machine-readable failing leg of a failed exchange (`dial`, `tls`, `client-tls`, ...). */
  stage?: string;
  error?: string;
  /** Non-empty when this tunnel was automatically downgraded to raw TLS passthrough. */
  passthroughReason?: string;
}

/**
 * Stage breakdown of one exchange, field-for-field with mitm.sessionTiming
 * (mihomo/mitm/capture.go). A zero stage either took under a millisecond or
 * never ran (a reused connection has no connect/TLS stage), so the UI lists the
 * stages that ran instead of inventing durations.
 */
export interface MitmTiming {
  dnsMs: number;
  connectMs: number;
  tlsMs: number;
  uploadMs: number;
  waitMs: number;
  downloadMs: number;
  hooksMs: number;
  totalMs: number;
  reused?: boolean;
}

export const MITM_PORT: number = 8899;
export const MITM_ADMIN_PORT: number = 8898;
export const MITM_CA_SUBDIR: string = 'mitm/ca';
export const MITM_CAPTURE_SUBDIR: string = 'mitm/capture';
export const MITM_SCRIPTS_SUBDIR: string = 'mitm/scripts';
export const MITM_MAX_BODY_BYTES: number = 1 << 20;
export const MITM_MAX_RECORDS: number = 200;
export const MITM_EXPORT_SUBDIR: string = 'mitm/exports';
/** Legacy allow-list file path; capture no longer restricts hosts and never writes it. */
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
  readBody?(path: string, encoding: string, contentType: string, maxBytes: number): string;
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

  readBody(path: string, encoding: string, contentType: string, maxBytes: number): string {
    if (path.length === 0) return '';
    const preview: MitmBodyPreview = bodyPreviewOf(path, encoding, contentType, maxBytes);
    if (preview.ok && preview.kind !== BODY_KIND_ERROR && preview.text.length > 0) {
      return preview.text;
    }
    return this.readText(path, maxBytes);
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

/**
 * Creates `<filesDir>/mihomo/mitm/ca/ca.crt` + `ca.key` if missing (or replaces
 * an incomplete pair) without binding any listener port. An invalid existing
 * pair is kept and reported for explicit reset; a trusted CA is never rotated.
 */
export function ensureCa(filesDir: string): MitmResult {
  try {
    const dir: string = `${filesDir}/mihomo/${MITM_CA_SUBDIR}`;
    return mitm.ensureCa(dir) as MitmResult;
  } catch (err) {
    const failed: MitmResult = {
      ok: false,
      error: err instanceof Error ? err.message : String(err)
    };
    return failed;
  }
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

// --- readable body previews -------------------------------------------------

/** Preview kinds, mirroring bodyKind* in mihomo/mitm/bodypreview.go. */
export const BODY_KIND_EMPTY: string = 'empty';
export const BODY_KIND_TEXT: string = 'text';
export const BODY_KIND_JSON: string = 'json';
/** application/x-www-form-urlencoded, rendered one `key = value` per line. */
export const BODY_KIND_FORM: string = 'form';
/** multipart/form-data fields and file uploads. */
export const BODY_KIND_MULTIPART: string = 'multipart';
/** Protobuf / gRPC wire-format decoded fields. */
export const BODY_KIND_PROTOBUF: string = 'protobuf';
/** Indented XML document. */
export const BODY_KIND_XML: string = 'xml';
export const BODY_KIND_BINARY: string = 'binary';
export const BODY_KIND_ERROR: string = 'error';

/** Byte budget for the body panel; the bridge caps anything larger. */
export const MITM_BODY_PREVIEW_LIMIT: number = 8192;
/** Expanded byte budget when the user taps "展开更多" on a truncated body. */
export const MITM_BODY_PREVIEW_EXPANDED_LIMIT: number = 64 * 1024;

/** Request document for mitm.bodyPreviewJson (field names match the Go JSON tags). */
interface MitmBodyPreviewRequest {
  path: string;
  encoding: string;
  contentType: string;
  maxBytes: number;
}

/**
 * One decoded body, field-for-field with mitm.bodyPreviewResult. `kind` decides
 * how the page renders it (plain text, pretty JSON, hex dump) and `reason` is
 * only meaningful for `error` / `binary`.
 */
export class MitmBodyPreview {
  ok: boolean = false;
  kind: string = BODY_KIND_EMPTY;
  /** Content-Encoding that was actually unwrapped, e.g. `br,gzip`. */
  encoding: string = '';
  /** Charset the text was decoded from; empty for binary previews. */
  charset: string = '';
  text: string = '';
  reason: string = '';
  bytesIn: number = 0;
  bytesOut: number = 0;
  /** The preview hit its byte budget. */
  truncated: boolean = false;
  /** The captured stream itself was cut short, so the text is incomplete. */
  partial: boolean = false;
  /**
   * The body is not actually wrapped in the Content-Encoding the headers claim,
   * so it was previewed as-is. Worth saying out loud: it usually means the origin
   * or an intermediary rewrote one of the two.
   */
  encodingMismatch: boolean = false;
  /** Form fields listed when `kind` is `form`. */
  fields: number = 0;
  /** Non-destructive decoded previews of embedded Base64 JSON / JWT payloads. */
  decoded: Array<string> = [];
}

function emptyPreview(): MitmBodyPreview {
  return new MitmBodyPreview();
}

function errorPreview(reason: string): MitmBodyPreview {
  const preview = new MitmBodyPreview();
  preview.kind = BODY_KIND_ERROR;
  preview.reason = reason;
  return preview;
}

/**
 * Decodes one captured body into a readable preview.
 *
 * The proxy stores bodies exactly as they crossed the wire (it disables origin
 * decompression so the capture stays faithful), so a gzip/br/zstd response is a
 * compressed file. Reading it as text — which is what this function used to do —
 * produced mojibake. The native side now unwraps Content-Encoding, decodes the
 * charset, pretty prints JSON and hex dumps anything genuinely binary, all in
 * one call so a large body never crosses the bridge as text.
 */
export function bodyPreviewOf(filePath: string, encoding: string, contentType: string,
  maxBytes: number): MitmBodyPreview {
  if (filePath.length === 0) return emptyPreview();
  const document: MitmBodyPreviewRequest = {
    path: filePath,
    encoding: encoding,
    contentType: contentType,
    maxBytes: maxBytes
  };
  const request: string = JSON.stringify(document);
  let result: MitmResult;
  try {
    result = mitm.bodyPreviewJson(request) as MitmResult;
  } catch (err) {
    return errorPreview(`预览不可用：${err instanceof Error ? err.message : String(err)}`);
  }
  if (!result.ok || result.value === undefined) {
    return errorPreview(result.error.length > 0 ? result.error : '预览不可用');
  }
  try {
    const parsed = JSON.parse(result.value) as MitmBodyPreview;
    // A document missing a field must not read as "unreadable": `kind` alone
    // decides how the page renders the text, so an absent one means plain text.
    if (typeof parsed.kind !== 'string' || parsed.kind.length === 0) {
      parsed.kind = BODY_KIND_TEXT;
    }
    if (typeof parsed.text !== 'string') parsed.text = '';
    if (typeof parsed.reason !== 'string') parsed.reason = '';
    if (typeof parsed.encoding !== 'string') parsed.encoding = '';
    if (typeof parsed.charset !== 'string') parsed.charset = '';
    if (typeof parsed.encodingMismatch !== 'boolean') parsed.encodingMismatch = false;
    if (typeof parsed.fields !== 'number') parsed.fields = 0;
    if (!Array.isArray(parsed.decoded)) {
      parsed.decoded = [];
    } else {
      const cleanDecoded: Array<string> = [];
      for (let i = 0; i < parsed.decoded.length; i++) {
        if (typeof parsed.decoded[i] === 'string') {
          cleanDecoded.push(parsed.decoded[i]);
        }
      }
      parsed.decoded = cleanDecoded;
    }
    return parsed;
  } catch (err) {
    return errorPreview('预览解析失败');
  }
}

/**
 * Reads the header the proxy recorded for one body. Go canonicalises header
 * names, so `content-encoding` arrives as `Content-Encoding`; the lookup stays
 * case-insensitive because older captures may predate that.
 */
export function headerValue(headers: Record<string, Array<string>>, name: string): string {
  const wanted: string = name.toLowerCase();
  const names: string[] = Object.keys(headers);
  for (const key of names) {
    if (key.toLowerCase() !== wanted) continue;
    const values: Array<string> | undefined = headers[key];
    if (values === undefined || values.length === 0) return '';
    return values.join(', ');
  }
  return '';
}

/**
 * Decodes one side of a captured record. The headers carry what the decoder
 * needs (Content-Encoding says which stream wrapper to unwrap, Content-Type the
 * charset and whether the payload is JSON), so pages never guess from the bytes.
 */
export function recordBodyPreview(record: MitmRecord, kind: string,
  maxBytes: number = MITM_BODY_PREVIEW_LIMIT): MitmBodyPreview {
  const file: string | undefined = kind === 'request' ? record.reqBodyFile : record.respBodyFile;
  if (file === undefined || file.length === 0) {
    return emptyPreview();
  }
  const headers: Record<string, Array<string>> = kind === 'request' ? record.reqHeaders : record.respHeaders;
  return bodyPreviewOf(file, headerValue(headers, 'Content-Encoding'),
    headerValue(headers, 'Content-Type'), maxBytes);
}

/** Short format badge rendered next to the body section header. */
export function bodyKindBadge(kind: string): string {
  switch (kind) {
    case BODY_KIND_JSON:
      return 'JSON';
    case BODY_KIND_FORM:
      return 'FORM';
    case BODY_KIND_MULTIPART:
      return 'MULTIPART';
    case BODY_KIND_PROTOBUF:
      return 'PROTOBUF';
    case BODY_KIND_XML:
      return 'XML';
    case BODY_KIND_TEXT:
      return 'TEXT';
    case BODY_KIND_BINARY:
      return 'HEX';
    case BODY_KIND_ERROR:
      return 'ERR';
    default:
      return '';
  }
}

/** Next preview byte budget when expanding a truncated body (8 KiB -> 64 KiB -> 512 KiB). */
export function nextPreviewBudget(current: number): number {
  if (current < MITM_BODY_PREVIEW_EXPANDED_LIMIT) {
    return MITM_BODY_PREVIEW_EXPANDED_LIMIT;
  }
  return MITM_EXPORT_BODY_LIMIT;
}

/**
 * One line saying what the decoder did: which encoding was unwrapped, which
 * charset the text came from, how the byte count shrank, and whether the view is
 * cut short. Empty for a plain body, so a normal request adds no noise.
 */
export function bodyCaption(preview: MitmBodyPreview): string {
  const parts: string[] = [];
  if (preview.encoding.length > 0) {
    parts.push(`已解压 ${preview.encoding}`);
  }
  if (preview.encodingMismatch) {
    parts.push('声明的压缩格式与实际内容不符，按原文显示');
  }
  if (preview.charset.length > 0) {
    parts.push(preview.charset);
  }
  if (preview.fields > 0) {
    parts.push(`${preview.fields} 个字段`);
  }
  if (preview.bytesIn > 0) {
    parts.push(`${preview.bytesIn} B → ${preview.bytesOut} B`);
  }
  if (preview.truncated) {
    parts.push('仅显示前段');
  }
  if (preview.partial) {
    parts.push('原始报文被截断');
  }
  return parts.join(' · ');
}

/**
 * What to say instead of body text: the failure reason, why there is nothing to
 * show, or why the text below is a hex dump. Empty when `text` speaks for itself.
 */
export function bodyNotice(preview: MitmBodyPreview, emptyLabel: string): string {
  if (preview.kind === BODY_KIND_ERROR) {
    return preview.reason.length > 0 ? preview.reason : '预览不可用';
  }
  if (preview.kind === BODY_KIND_EMPTY) {
    return emptyLabel;
  }
  if (preview.kind === BODY_KIND_BINARY) {
    return preview.reason.length > 0 ? preview.reason : '二进制内容，以下为十六进制预览';
  }
  return '';
}

/**
 * Builds the config for the app-private directories under `filesDir/mihomo`.
 * `upstream` is the optional chain of the origin leg; the document leaves the
 * key out while it is empty, so the default config is unchanged. `allowHosts`
 * is always empty: an empty allow list means "every host" to the proxy, which
 * is the capture-all mode the app runs in.
 */
export function buildConfig(filesDir: string, scriptsEnabled: boolean,
  upstream: string = '', adminSecret: string = ''): MitmConfig {
  const cfg: MitmConfig = {
    listen: `127.0.0.1:${MITM_PORT}`,
    caDir: `${filesDir}/mihomo/${MITM_CA_SUBDIR}`,
    captureDir: `${filesDir}/mihomo/${MITM_CAPTURE_SUBDIR}`,
    scriptsDir: scriptsEnabled ? `${filesDir}/mihomo/${MITM_SCRIPTS_SUBDIR}` : '',
    allowHosts: [],
    maxBodyBytes: MITM_MAX_BODY_BYTES,
    maxRecords: MITM_MAX_RECORDS,
    upstreamCaPaths: upstreamTrustPaths()
  };
  const chain: string = upstream.trim();
  if (chain.length > 0) {
    cfg.upstream = chain;
  }
  const secret: string = adminSecret.trim();
  if (secret.length > 0) {
    cfg.adminListen = `127.0.0.1:${MITM_ADMIN_PORT}`;
    cfg.adminSecret = secret;
  }
  return cfg;
}

/**
 * Starts (or restarts) the proxy in capture-all mode: every host is
 * intercepted, no host allow-list or allow-list file is used.
 */
export function startProxyCaptureAll(filesDir: string, scriptsEnabled: boolean,
  upstream: string, adminSecret: string = ''): MitmResult {
  return startProxy(buildConfig(filesDir, scriptsEnabled, upstream, adminSecret));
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

function readExportBody(io: MitmExportIo, filePath: string | undefined,
  headers: Record<string, Array<string>> | undefined): string {
  if (filePath === undefined || filePath.length === 0) return '';
  if (io.readBody !== undefined) {
    const encoding: string = headers !== undefined && headers !== null
      ? headerValue(headers, 'content-encoding') : '';
    const contentType: string = headers !== undefined && headers !== null
      ? headerValue(headers, 'content-type') : '';
    return io.readBody(filePath, encoding, contentType, MITM_EXPORT_BODY_LIMIT);
  }
  return io.readText(filePath, MITM_EXPORT_BODY_LIMIT);
}

/**
 * Builds the self-contained export document: the record plus both captured bodies
 * (decoded through the body preview pipeline when available and capped at
 * MITM_EXPORT_BODY_LIMIT each). Header masking has already happened in the proxy,
 * so what is on disk is safe to hand to the operator.
 */
export function buildExportDocument(record: MitmRecord, io: MitmExportIo): string {
  const requestBody = readExportBody(io, record.reqBodyFile, record.reqHeaders);
  const responseBody = readExportBody(io, record.respBodyFile, record.respHeaders);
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
