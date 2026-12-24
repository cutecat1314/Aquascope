/**
 * MITM 报文的磁盘读取与匹配（会话详情页用）。
 *
 * 代理运行在启动它的那个进程里（隧道开启时是 VPN 扩展进程，隧道关闭时是 UI 页面），
 * 两个进程各有一份库实例，内存里的报文互相看不见。代理每完成一次交换都会把记录
 * 写成 `<captureDir>/<id>.json`，所以页面只读捕获目录，不调用本进程的 recentRecords()。
 *
 * 本模块的解析、匹配与排序都是纯函数，文件访问走 RecordIo 缝，便于在 Node 下测试。
 */
import fs from '@ohos.file.fs';
import { MITM_CAPTURE_SUBDIR, MitmClientHello, MitmRecord, MitmTiming, MitmTlsSession } from './MitmApi';

export const MITM_RECORD_LIMIT: number = 200;

export interface RecordIo {
  list(dir: string): string[];
  readText(path: string): string;
}

class FsRecordIo implements RecordIo {
  list(dir: string): string[] {
    try {
      return fs.listFileSync(dir);
    } catch (_) {
      return [];
    }
  }

  readText(path: string): string {
    try {
      return fs.readTextSync(path);
    } catch (_) {
      return '';
    }
  }
}

/** 应用私有捕获目录，与 MitmApi.buildConfig 写入的目录一致。 */
export function captureDir(filesDir: string): string {
  return `${filesDir}/mihomo/${MITM_CAPTURE_SUBDIR}`;
}

/**
 * 主机名归一化：去端口、去尾点、转小写。带方括号的 IPv6 字面量去掉方括号，
 * 只出现一个冒号的写法按 `host:port` 处理。
 */
export function normalizeHost(host: string): string {
  let value = host.trim().toLowerCase();
  if (value.length === 0) {
    return '';
  }
  if (value.endsWith('.')) {
    value = value.substring(0, value.length - 1);
  }
  if (value.startsWith('[')) {
    const close = value.indexOf(']');
    if (close > 0) {
      return value.substring(1, close);
    }
  }
  const colon = value.lastIndexOf(':');
  if (colon > 0 && value.indexOf(':') === colon) {
    value = value.substring(0, colon);
  }
  return value;
}

/** 记录主机与连接主机是否同一个主机（端口与大小写不敏感）。 */
export function hostMatches(recordHost: string, rowHost: string): boolean {
  const left = normalizeHost(recordHost);
  const right = normalizeHost(rowHost);
  return left.length > 0 && left === right;
}

function stringField(raw: Record<string, Object>, key: string): string {
  const value: Object | undefined = raw[key];
  return typeof value === 'string' ? value as string : '';
}

function optionalString(raw: Record<string, Object>, key: string): string | undefined {
  const value = stringField(raw, key);
  return value.length > 0 ? value : undefined;
}

function numberField(raw: Record<string, Object>, key: string): number {
  const value: Object | undefined = raw[key];
  return typeof value === 'number' && Number.isFinite(value as number) ? value as number : 0;
}

function booleanField(raw: Record<string, Object>, key: string): boolean {
  const value: Object | undefined = raw[key];
  return value === true;
}

/** Stage breakdown of a record document; null when the build that wrote it had none. */
function timingField(raw: Record<string, Object>, key: string): MitmTiming | undefined {
  const value: Object | undefined = raw[key];
  if (value === undefined || value === null || typeof value !== 'object') {
    return undefined;
  }
  const source = value as Record<string, Object>;
  const timing: MitmTiming = {
    dnsMs: numberField(source, 'dnsMs'),
    connectMs: numberField(source, 'connectMs'),
    tlsMs: numberField(source, 'tlsMs'),
    uploadMs: numberField(source, 'uploadMs'),
    waitMs: numberField(source, 'waitMs'),
    downloadMs: numberField(source, 'downloadMs'),
    hooksMs: numberField(source, 'hooksMs'),
    totalMs: numberField(source, 'totalMs'),
    reused: booleanField(source, 'reused')
  };
  return timing;
}

function stringArrayField(raw: Record<string, Object>, key: string): Array<string> {
  const out: Array<string> = [];
  const value: Object | undefined = raw[key];
  if (!Array.isArray(value)) {
    return out;
  }
  const items = value as Array<Object>;
  for (const item of items) {
    if (typeof item === 'string') {
      out.push(item as string);
    }
  }
  return out;
}

function tlsSessionField(raw: Record<string, Object>, key: string): MitmTlsSession | undefined {
  const value: Object | undefined = raw[key];
  if (value === undefined || value === null || typeof value !== 'object') {
    return undefined;
  }
  const source = value as Record<string, Object>;
  const session: MitmTlsSession = {
    version: stringField(source, 'version'),
    cipherSuite: stringField(source, 'cipherSuite'),
    alpn: stringField(source, 'alpn'),
    serverName: stringField(source, 'serverName'),
    peerSubject: stringField(source, 'peerSubject'),
    peerIssuer: stringField(source, 'peerIssuer'),
    peerSha256: stringField(source, 'peerSha256')
  };
  return session;
}

function clientHelloField(raw: Record<string, Object>, key: string): MitmClientHello | undefined {
  const value: Object | undefined = raw[key];
  if (value === undefined || value === null || typeof value !== 'object') {
    return undefined;
  }
  const source = value as Record<string, Object>;
  const hello: MitmClientHello = {
    serverName: stringField(source, 'serverName'),
    alpn: stringArrayField(source, 'alpn'),
    versions: stringArrayField(source, 'versions')
  };
  return hello;
}

function headersField(raw: Record<string, Object>, key: string): Record<string, Array<string>> {
  const out: Record<string, Array<string>> = {};
  const value: Object | undefined = raw[key];
  if (value === undefined || value === null || typeof value !== 'object') {
    return out;
  }
  const source = value as Record<string, Object>;
  const names: string[] = Object.keys(source);
  for (const name of names) {
    const entry: Object | undefined = source[name];
    if (Array.isArray(entry)) {
      const list: Array<string> = [];
      const items = entry as Array<Object>;
      for (const item of items) {
        if (typeof item === 'string') {
          list.push(item as string);
        }
      }
      out[name] = list;
    } else if (typeof entry === 'string') {
      out[name] = [entry as string];
    }
  }
  return out;
}

/** 解析一条记录文档；JSON 非法或缺 id / host 时返回 null（调用方跳过该文件）。 */
export function parseRecordDocument(text: string): MitmRecord | null {
  if (text.length === 0) {
    return null;
  }
  let raw: Record<string, Object>;
  try {
    const parsed: Object | null = JSON.parse(text) as Object | null;
    if (parsed === null || typeof parsed !== 'object') {
      return null;
    }
    raw = parsed as Record<string, Object>;
  } catch (err) {
    return null;
  }
  const id = stringField(raw, 'id');
  const host = stringField(raw, 'host');
  if (id.length === 0 || host.length === 0) {
    return null;
  }
  const record: MitmRecord = {
    id: id,
    startedAt: numberField(raw, 'startedAt'),
    durationMs: numberField(raw, 'durationMs'),
    host: host,
    method: stringField(raw, 'method'),
    path: stringField(raw, 'path'),
    status: numberField(raw, 'status'),
    tunneled: booleanField(raw, 'tunneled'),
    truncated: booleanField(raw, 'truncated'),
    reqBytes: numberField(raw, 'reqBytes'),
    respBytes: numberField(raw, 'respBytes'),
    reqHeaders: headersField(raw, 'reqHeaders'),
    respHeaders: headersField(raw, 'respHeaders'),
    reqBodyFile: optionalString(raw, 'reqBodyFile'),
    respBodyFile: optionalString(raw, 'respBodyFile'),
    clientProtocol: optionalString(raw, 'clientProtocol'),
    originProtocol: optionalString(raw, 'originProtocol'),
    clientTls: tlsSessionField(raw, 'clientTls'),
    originTls: tlsSessionField(raw, 'originTls'),
    clientHello: clientHelloField(raw, 'clientHello'),
    timing: timingField(raw, 'timing'),
    stage: optionalString(raw, 'stage'),
    error: optionalString(raw, 'error'),
    passthroughReason: optionalString(raw, 'passthroughReason')
  };
  return record;
}

/** 按主机筛选并按开始时间倒序（新的在前）。 */
export function matchRecords(records: MitmRecord[], rowHost: string): MitmRecord[] {
  const out: MitmRecord[] = [];
  for (const record of records) {
    if (hostMatches(record.host, rowHost)) {
      out.push(record);
    }
  }
  out.sort((a: MitmRecord, b: MitmRecord) => b.startedAt - a.startedAt);
  return out;
}

/** 在已加载的记录里按方法、域名、路径或状态码做大小写不敏感筛选。 */
export function filterRecords(records: MitmRecord[], query: string): MitmRecord[] {
  const needle: string = query.trim().toLowerCase();
  if (needle.length === 0) {
    return records;
  }
  const out: MitmRecord[] = [];
  for (const record of records) {
    const haystack: string = `${record.method} ${record.host} ${record.path} ${record.status}`.toLowerCase();
    if (haystack.indexOf(needle) >= 0) {
      out.push(record);
    }
  }
  return out;
}

/** 把多值头展平成 `Name: v1, v2`，按名字排序，便于逐行渲染。 */
export function headerLines(headers: Record<string, Array<string>>): string[] {
  const names: string[] = Object.keys(headers);
  names.sort();
  const lines: string[] = [];
  for (const name of names) {
    const values: Array<string> | undefined = headers[name];
    lines.push(`${name}: ${values === undefined ? '' : values.join(', ')}`);
  }
  return lines;
}

function safeDecodeQueryToken(raw: string): string {
  const spaced: string = raw.replace(/\+/g, ' ');
  try {
    return decodeURIComponent(spaced);
  } catch (_) {
    return spaced;
  }
}

/** 解析请求路径中的 Query 参数为 `key = value` 行，容忍非法百分号编码。 */
export function parseQueryParams(path: string): string[] {
  const qIndex: number = path.indexOf('?');
  if (qIndex < 0 || qIndex >= path.length - 1) {
    return [];
  }
  let query: string = path.substring(qIndex + 1);
  const hashIndex: number = query.indexOf('#');
  if (hashIndex >= 0) {
    query = query.substring(0, hashIndex);
  }
  if (query.length === 0) {
    return [];
  }
  const pairs: string[] = query.split('&');
  const out: string[] = [];
  const limit: number = 100;
  for (let i = 0; i < pairs.length; i++) {
    const pair: string = pairs[i];
    if (pair.length === 0) {
      continue;
    }
    if (out.length >= limit) {
      out.push(`… (其余 ${pairs.length - i} 项已省略)`);
      break;
    }
    const eq: number = pair.indexOf('=');
    if (eq < 0) {
      out.push(`${safeDecodeQueryToken(pair)} = `);
    } else {
      const key: string = safeDecodeQueryToken(pair.substring(0, eq));
      const value: string = safeDecodeQueryToken(pair.substring(eq + 1));
      out.push(`${key} = ${value}`);
    }
  }
  return out;
}

/** 列表行响应内容类型短标签（JSON / HTML / XML / PB / IMG 等），无明确类型返回空串。 */
export function contentTypeBadge(record: MitmRecord): string {
  if (record.tunneled || record.method === 'CONNECT') {
    return '';
  }
  const names: string[] = Object.keys(record.respHeaders);
  let ct: string = '';
  for (let i = 0; i < names.length; i++) {
    if (names[i].toLowerCase() === 'content-type') {
      const vals: Array<string> | undefined = record.respHeaders[names[i]];
      if (vals !== undefined && vals.length > 0) {
        ct = vals[0].toLowerCase();
      }
      break;
    }
  }
  if (ct.length === 0) {
    return '';
  }
  if (ct.indexOf('json') >= 0) return 'JSON';
  if (ct.indexOf('protobuf') >= 0 || ct.indexOf('grpc') >= 0) return 'PB';
  if (ct.indexOf('event-stream') >= 0) return 'SSE';
  if (ct.indexOf('html') >= 0) return 'HTML';
  if (ct.indexOf('xml') >= 0) return 'XML';
  if (ct.indexOf('javascript') >= 0 || ct.indexOf('ecmascript') >= 0) return 'JS';
  if (ct.indexOf('css') >= 0) return 'CSS';
  if (ct.indexOf('image/') >= 0) return 'IMG';
  if (ct.indexOf('video/') >= 0 || ct.indexOf('audio/') >= 0) return 'MEDIA';
  if (ct.indexOf('pdf') >= 0) return 'PDF';
  if (ct.indexOf('text/') >= 0) return 'TEXT';
  if (ct.indexOf('octet-stream') >= 0) return 'BIN';
  return '';
}

/** 报文体文件路径；kind 为 `request` 或 `response`，没有体时返回空串。 */
export function bodyFile(record: MitmRecord, kind: string): string {
  const file = kind === 'request' ? record.reqBodyFile : record.respBodyFile;
  return file === undefined ? '' : file;
}

/** 只有完成客户端 TLS 握手并拿到明文 HTTP 请求，才算成功解密。 */
export function isDecryptedRecord(record: MitmRecord): boolean {
  return !record.tunneled && record.method !== 'CONNECT' &&
    (record.error === undefined || record.error.length === 0);
}

/** 列表中的捕获状态：CONNECT 与自动直通都不能冒充解密成功。 */
export function captureStateLabel(record: MitmRecord): string {
  if (record.tunneled) {
    return record.passthroughReason !== undefined && record.passthroughReason.length > 0 ? '自动直通' : '隧道';
  }
  return isDecryptedRecord(record) ? '解密' : '解密失败';
}

/** 列表里的一行标题；隧道、自动直通与握手失败都如实标注未解密。 */
export function recordLabel(record: MitmRecord): string {
  if (record.tunneled) {
    if (record.passthroughReason !== undefined && record.passthroughReason.length > 0) {
      return `CONNECT ${record.host}（自动直通，未解密）`;
    }
    return `CONNECT ${record.host}（隧道，未解密）`;
  }
  if (record.method === 'CONNECT') {
    const reason: string = record.stage === 'client-tls' ? '客户端拒绝代理证书' : '未解密';
    return `CONNECT ${record.host}（${reason}）`;
  }
  const method = record.method.length > 0 ? record.method : '—';
  const path = record.path.length > 0 ? record.path : '/';
  const status = record.status > 0 ? ` · ${record.status}` : '';
  return `${method} ${path}${status}`;
}

/**
 * 失败阶段的中文名。阶段由 Go 侧写入记录（stage 字段），页面只做翻译，
 * 不去猜错误文本——同一个 `dial:` 前缀既可能是源站不可达，也可能是上游链断了。
 */
export function stageLabel(stage: string): string {
  switch (stage) {
    case 'request':
      return '读取请求体';
    case 'request-hooks':
      return '应用请求改写';
    case 'dial':
      return '连接源站';
    case 'tls':
      return '源站 TLS 握手';
    case 'timeout':
      return '等待源站超时';
    case 'rejected':
      return '上游拒绝连接';
    case 'origin':
      return '源站读写';
    case 'response':
      return '读取响应';
    case 'response-hooks':
      return '应用响应改写';
    case 'client':
      return '写回客户端';
    case 'client-tls':
      return '客户端拒绝代理证书';
    default:
      return '';
  }
}

/** 失败阶段的一句话说明；没有阶段（成功或旧记录）时返回空串。 */
export function stageSummary(record: MitmRecord): string {
  const stage: string | undefined = record.stage;
  if (stage === undefined || stage.length === 0) {
    return '';
  }
  const label: string = stageLabel(stage);
  return label.length > 0 ? `失败于：${label}（${stage}）` : `失败于：${stage}`;
}

/** 失败阶段与代理保存的实际错误，解释为何拿不到明文，而不是笼统显示失败。 */
export function recordFailureDetail(record: MitmRecord): string {
  const stage: string = stageSummary(record);
  if (record.error === undefined || record.error.length === 0) return stage;
  return stage.length > 0 ? `${stage}：${record.error}` : record.error;
}

/** 列表里的双向 HTTP 协议摘要；旧记录不补猜 HTTP/1.1。 */
export function protocolSummary(record: MitmRecord): string {
  const client: string = record.clientProtocol === undefined ? '' : record.clientProtocol;
  const origin: string = record.originProtocol === undefined ? '' : record.originProtocol;
  if (client.length > 0 && origin.length > 0) {
    return `${client} → ${origin}`;
  }
  if (client.length > 0) {
    return `客户端 ${client}`;
  }
  return origin.length > 0 ? `源站 ${origin}` : '';
}

function appendTlsSessionLines(lines: string[], label: string, session: MitmTlsSession): void {
  const negotiated: string[] = [];
  if (session.version.length > 0) negotiated.push(session.version);
  if (session.cipherSuite.length > 0) negotiated.push(session.cipherSuite);
  if (session.alpn.length > 0) negotiated.push(`ALPN ${session.alpn}`);
  if (negotiated.length > 0) lines.push(`${label}：${negotiated.join(' · ')}`);
  if (session.serverName.length > 0) lines.push(`${label} SNI：${session.serverName}`);
  if (session.peerSubject.length > 0) lines.push(`${label}证书主题：${session.peerSubject}`);
  if (session.peerIssuer.length > 0) lines.push(`${label}证书签发者：${session.peerIssuer}`);
  if (session.peerSha256.length > 0) lines.push(`${label}证书 SHA-256：${session.peerSha256}`);
}

function passthroughReasonLabel(reason: string): string {
  if (reason === 'tls_passthrough_after_certificate_rejection') {
    return '客户端曾拒绝代理证书/Pinning，已自动直通 10 分钟';
  }
  if (reason === 'tls_passthrough_client_hello_fallback') {
    return '握手前协议不兼容，已原样回放 ClientHello 直通';
  }
  return reason;
}

/**
 * 详情里的完整解密证据。客户端与源站是两条独立 TLS 连接，不能拿一方的
 * 版本/ALPN 代替另一方；握手失败则展示 ClientHello，而不是伪造协商结果。
 */
export function tlsMetadataLines(record: MitmRecord): string[] {
  const lines: string[] = [];
  if (record.passthroughReason !== undefined && record.passthroughReason.length > 0) {
    lines.push(`直通降级：${passthroughReasonLabel(record.passthroughReason)}`);
  }
  if (record.clientProtocol !== undefined || record.originProtocol !== undefined) {
    const client: string = record.clientProtocol === undefined || record.clientProtocol.length === 0
      ? '—' : record.clientProtocol;
    const origin: string = record.originProtocol === undefined || record.originProtocol.length === 0
      ? '—' : record.originProtocol;
    lines.push(`HTTP 协议：客户端 ${client} · 源站 ${origin}`);
  }
  const hello: MitmClientHello | undefined = record.clientHello;
  if (hello !== undefined) {
    lines.push(`ClientHello SNI：${hello.serverName.length > 0 ? hello.serverName : '（未发送）'}`);
    lines.push(`ClientHello ALPN：${hello.alpn.length > 0 ? hello.alpn.join(', ') : '（未声明）'}`);
    lines.push(`ClientHello 版本：${hello.versions.length > 0 ? hello.versions.join(', ') : '（未知）'}`);
  }
  if (record.clientTls !== undefined) appendTlsSessionLines(lines, '客户端 TLS', record.clientTls);
  if (record.originTls !== undefined) appendTlsSessionLines(lines, '源站 TLS', record.originTls);
  return lines;
}

/** 链路分段的一段：名字与毫秒数，零值段不进列表。 */
export interface TimingSegment {
  label: string;
  ms: number;
}

/**
 * 有耗时的链路分段，按发生顺序排列。零值段被跳过：复用连接没有连接/TLS 段，
 * 明文 http:// 源站没有 TLS 段，把它们显示成 `0ms` 会让人以为那一步真的跑了。
 */
export function timingSegments(timing: MitmTiming | undefined): TimingSegment[] {
  const out: TimingSegment[] = [];
  if (timing === undefined) {
    return out;
  }
  const add = (label: string, ms: number): void => {
    if (ms > 0) {
      out.push({ label: label, ms: ms });
    }
  };
  add('DNS', timing.dnsMs);
  add('连接', timing.connectMs);
  add('TLS', timing.tlsMs);
  add('上传', timing.uploadMs);
  add('等待', timing.waitMs);
  add('下载', timing.downloadMs);
  add('脚本', timing.hooksMs);
  return out;
}

/** 分段耗时的一行摘要；没有分段时返回空串。 */
export function timingSummary(timing: MitmTiming | undefined): string {
  const segments: TimingSegment[] = timingSegments(timing);
  const parts: string[] = [];
  for (const segment of segments) {
    parts.push(`${segment.label} ${segment.ms}ms`);
  }
  return parts.join(' · ');
}

/**
 * 最耗时的分段，用来在列表里一眼看出这条请求卡在哪：等待高是源站慢，
 * 连接/TLS 高是网络或握手慢，下载高是响应体大。
 */
export function slowestSegment(timing: MitmTiming | undefined): TimingSegment | null {
  const segments: TimingSegment[] = timingSegments(timing);
  let best: TimingSegment | null = null;
  for (const segment of segments) {
    if (best === null || segment.ms > best.ms) {
      best = segment;
    }
  }
  return best;
}

/**
 * 列表行的链路提示：成功时给出最慢的一段，失败时给出失败阶段。
 * 旧记录（无 timing/stage）返回空串，列表保持原来的样子。
 */
export function chainHint(record: MitmRecord): string {
  const failed: string = stageSummary(record);
  if (failed.length > 0) {
    return failed;
  }
  const slowest: TimingSegment | null = slowestSegment(record.timing);
  if (slowest === null) {
    return '';
  }
  return `最慢：${slowest.label} ${slowest.ms}ms`;
}

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

/** 本地时钟 `HH:mm:ss`；没有开始时间时返回 `—`。 */
export function formatClock(startedAt: number): string {
  if (startedAt <= 0) {
    return '—';
  }
  const date = new Date(startedAt);
  return `${pad2(date.getHours())}:${pad2(date.getMinutes())}:${pad2(date.getSeconds())}`;
}

/**
 * 通过 IO 缝读取目录里的记录文档：目录不存在、文件损坏、读取失败都只是被跳过，
 * 返回按开始时间倒序的记录（最多 limit 条，limit <= 0 表示不限）。
 */
export function loadRecordsWith(io: RecordIo, dir: string, limit: number): MitmRecord[] {
  const out: MitmRecord[] = [];
  let names: string[] = [];
  try {
    names = io.list(dir);
  } catch (err) {
    return out;
  }
  const candidates: string[] = [];
  for (const name of names) {
    if (!name.endsWith('.json')) {
      continue;
    }
    candidates.push(name);
  }
  // The documents are named `<startedAtMilli>-<seq>.json`. When the caller only
  // needs the newest N, read those first and stop after N valid documents; the
  // capture page refreshes every few seconds and must not parse all 200 files.
  if (limit > 0) {
    candidates.sort((a: string, b: string): number => fileMillis(b) - fileMillis(a));
  }
  for (const name of candidates) {
    let text = '';
    try {
      text = io.readText(`${dir}/${name}`);
    } catch (err) {
      continue;
    }
    const record = parseRecordDocument(text);
    if (record !== null) {
      out.push(record);
      if (limit > 0 && out.length >= limit) {
        break;
      }
    }
  }
  out.sort((a: MitmRecord, b: MitmRecord) => b.startedAt - a.startedAt);
  return out;
}

/** 读取应用私有捕获目录里的 MITM 报文（跨进程可见）。 */
export function loadRecordsFromDisk(filesDir: string, limit: number): MitmRecord[] {
  return loadRecordsWith(new FsRecordIo(), captureDir(filesDir), limit);
}

/**
 * Unions the records of this process's proxy with the documents on disk, keyed
 * by id, oldest first (the order the capture page lists). While the tunnel is up
 * the listener belongs to the VPN extension, so the in-memory list is empty and
 * the disk is the only source; with the page's own listener the disk holds the
 * same records, so nothing is duplicated. `limit` <= 0 keeps everything.
 */
export function mergeRecords(memory: MitmRecord[], disk: MitmRecord[], limit: number): MitmRecord[] {
  const seen = new Set<string>();
  const out: MitmRecord[] = [];
  const add = (list: MitmRecord[]): void => {
    for (let i = 0; i < list.length; i++) {
      if (seen.has(list[i].id)) {
        continue;
      }
      seen.add(list[i].id);
      out.push(list[i]);
    }
  };
  add(memory);
  // Disk records arrive newest first; the merged list is sorted again below.
  add(disk);
  out.sort((a: MitmRecord, b: MitmRecord) => a.startedAt - b.startedAt);
  if (limit > 0 && out.length > limit) {
    return out.slice(out.length - limit);
  }
  return out;
}

/** Body files (`<id>.req` / `<id>.resp`) of the capture directory. */
export interface BodyFileIo {
  list(dir: string): string[];
  /** Returns false when the file could not be removed; it must not throw for a missing file. */
  remove(path: string): boolean;
}

class FsBodyFileIo implements BodyFileIo {
  list(dir: string): string[] {
    try {
      return fs.listFileSync(dir);
    } catch (_) {
      return [];
    }
  }

  remove(path: string): boolean {
    try {
      fs.unlinkSync(path);
      return true;
    } catch (err) {
      return false;
    }
  }
}

function fileMillis(name: string): number {
  const base: string = name.split('.').slice(0, -1).join('.');
  const cut: number = base.lastIndexOf('-');
  const parsed: number = Number(cut > 0 ? base.substring(0, cut) : '');
  return Number.isFinite(parsed) ? parsed : 0;
}

/**
 * Keeps the newest `keep` body files and removes the rest. "Newest" follows the
 * creation timestamp in the file name (`<unixMilli>-<seq>.req`), not directory
 * order or mtime, so two processes sharing the directory agree on what is old.
 * Returns how many files were removed; record documents are never touched.
 */
export function cleanBodiesWith(io: BodyFileIo, dir: string, keep: number): number {
  if (keep < 0) {
    return 0;
  }
  const names: string[] = io.list(dir).filter((name: string): boolean => name.endsWith('.req') || name.endsWith('.resp'));
  names.sort((a: string, b: string): number => {
    const difference: number = fileMillis(a) - fileMillis(b);
    return difference !== 0 ? difference : (a < b ? -1 : (a > b ? 1 : 0));
  });
  let removed: number = 0;
  for (let i = 0; i < names.length - keep; i++) {
    if (io.remove(`${dir}/${names[i]}`)) {
      removed++;
    }
  }
  return removed;
}

/**
 * Cleans the body files the capture directory holds. The proxy's own
 * `cleanBodies` only reaches a listener in *this* process; with the tunnel up the
 * files were written by the extension's proxy, so this is the path that works
 * for the page. A missing directory simply means there is nothing to clean.
 */
export function cleanBodiesOnDisk(filesDir: string, keep: number): number {
  try {
    return cleanBodiesWith(new FsBodyFileIo(), captureDir(filesDir), keep);
  } catch (err) {
    return 0;
  }
}

export type MitmRecordFacet = 'all' | 'decrypted' | 'errors' | 'post';

/** Filters records by facet chip and text query. */
export function filterRecordsByFacet(records: MitmRecord[], query: string, facet: MitmRecordFacet): MitmRecord[] {
  const base: MitmRecord[] = filterRecords(records, query);
  if (facet === 'all') {
    return base;
  }
  const out: MitmRecord[] = [];
  for (let i = 0; i < base.length; i++) {
    const rec: MitmRecord = base[i];
    if (facet === 'decrypted' && isDecryptedRecord(rec)) {
      out.push(rec);
    } else if (facet === 'errors' && ((rec.error !== undefined && rec.error.length > 0) || rec.status >= 400)) {
      out.push(rec);
    } else if (facet === 'post' && rec.method.toUpperCase() === 'POST') {
      out.push(rec);
    }
  }
  return out;
}

function shellEscape(value: string): string {
  return `'${value.replace(/'/g, "'\\''")}'`;
}

/** Formats one captured exchange as a reproducible cURL command (masked headers stay masked). */
export function recordToCurl(rec: MitmRecord, reqBody: string = ''): string {
  const scheme: string = rec.tunneled ? 'https' : 'https';
  const pathPart: string = rec.path.startsWith('/') ? rec.path : `/${rec.path}`;
  const url: string = `${scheme}://${rec.host}${pathPart}`;
  const parts: string[] = ['curl', '-X', rec.method.toUpperCase(), shellEscape(url)];
  const keys: string[] = Object.keys(rec.reqHeaders).sort();
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    const lower: string = key.toLowerCase();
    if (lower === 'host' || lower === 'content-length') {
      continue;
    }
    const values: string[] = rec.reqHeaders[key] ?? [];
    for (let j = 0; j < values.length; j++) {
      parts.push('-H', shellEscape(`${key}: ${values[j]}`));
    }
  }
  if (reqBody.length > 0) {
    parts.push('--data-raw', shellEscape(reqBody));
  }
  return parts.join(' ');
}

interface HarNameValue {
  name: string;
  value: string;
}

interface HarContent {
  size: number;
  mimeType: string;
}

interface HarRequest {
  method: string;
  url: string;
  httpVersion: string;
  headers: HarNameValue[];
  queryString: HarNameValue[];
  cookies: HarNameValue[];
  headersSize: number;
  bodySize: number;
}

interface HarResponse {
  status: number;
  statusText: string;
  httpVersion: string;
  headers: HarNameValue[];
  cookies: HarNameValue[];
  content: HarContent;
  redirectURL: string;
  headersSize: number;
  bodySize: number;
}

interface HarTimings {
  dns: number;
  connect: number;
  ssl: number;
  send: number;
  wait: number;
  receive: number;
}

interface HarEmptyCache {}

interface HarEntry {
  startedDateTime: string;
  time: number;
  request: HarRequest;
  response: HarResponse;
  cache: HarEmptyCache;
  timings: HarTimings;
  /** HAR 1.2 has no TLS fields; underscore-prefixed extensions preserve them. */
  _originHttpVersion?: string;
  _clientTls?: MitmTlsSession;
  _originTls?: MitmTlsSession;
  _clientHello?: MitmClientHello;
  _passthroughReason?: string;
}

interface HarCreator {
  name: string;
  version: string;
}

interface HarLog {
  version: string;
  creator: HarCreator;
  entries: HarEntry[];
}

interface HarDocument {
  log: HarLog;
}

function headersToHar(headers: Record<string, Array<string>>): HarNameValue[] {
  const out: HarNameValue[] = [];
  const keys: string[] = Object.keys(headers).sort();
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    const values: string[] = headers[key] ?? [];
    for (let j = 0; j < values.length; j++) {
      const nv: HarNameValue = { name: key, value: values[j] };
      out.push(nv);
    }
  }
  return out;
}

/** Exports captured MITM records as a standard HAR 1.2 JSON document. */
export function recordsToHar(records: MitmRecord[]): string {
  const entries: HarEntry[] = [];
  for (let i = 0; i < records.length; i++) {
    const rec: MitmRecord = records[i];
    const pathPart: string = rec.path.startsWith('/') ? rec.path : `/${rec.path}`;
    const content: HarContent = { size: rec.respBytes, mimeType: '' };
    const httpVersion: string = rec.clientProtocol !== undefined && rec.clientProtocol.length > 0
      ? rec.clientProtocol : 'HTTP/1.1';
    const req: HarRequest = {
      method: rec.method,
      url: `https://${rec.host}${pathPart}`,
      httpVersion: httpVersion,
      headers: headersToHar(rec.reqHeaders),
      queryString: [],
      cookies: [],
      headersSize: -1,
      bodySize: rec.reqBytes
    };
    const resp: HarResponse = {
      status: rec.status,
      statusText: '',
      httpVersion: httpVersion,
      headers: headersToHar(rec.respHeaders),
      cookies: [],
      content: content,
      redirectURL: '',
      headersSize: -1,
      bodySize: rec.respBytes
    };
    const timings: HarTimings = {
      dns: rec.timing !== undefined ? rec.timing.dnsMs : -1,
      connect: rec.timing !== undefined ? rec.timing.connectMs : -1,
      ssl: rec.timing !== undefined ? rec.timing.tlsMs : -1,
      send: rec.timing !== undefined ? rec.timing.uploadMs : 0,
      wait: rec.timing !== undefined ? rec.timing.waitMs : 0,
      receive: rec.timing !== undefined ? rec.timing.downloadMs : 0
    };
    const cache: HarEmptyCache = {};
    const entry: HarEntry = {
      startedDateTime: new Date(rec.startedAt).toISOString(),
      time: rec.durationMs,
      request: req,
      response: resp,
      cache: cache,
      timings: timings
    };
    if (rec.originProtocol !== undefined && rec.originProtocol.length > 0) {
      entry._originHttpVersion = rec.originProtocol;
    }
    if (rec.clientTls !== undefined) entry._clientTls = rec.clientTls;
    if (rec.originTls !== undefined) entry._originTls = rec.originTls;
    if (rec.clientHello !== undefined) entry._clientHello = rec.clientHello;
    if (rec.passthroughReason !== undefined && rec.passthroughReason.length > 0) {
      entry._passthroughReason = rec.passthroughReason;
    }
    entries.push(entry);
  }
  const creator: HarCreator = { name: 'Aquascope', version: '1.1.0' };
  const log: HarLog = { version: '1.2', creator: creator, entries: entries };
  const har: HarDocument = { log: log };
  return JSON.stringify(har, null, 2);
}
