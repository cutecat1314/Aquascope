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
import { MITM_CAPTURE_SUBDIR, MitmRecord } from './MitmApi';

export const MITM_RECORD_LIMIT: number = 200;
export const MITM_BODY_PREVIEW_BYTES: number = 8192;

export interface RecordIo {
  list(dir: string): string[];
  readText(path: string): string;
}

class FsRecordIo implements RecordIo {
  list(dir: string): string[] {
    return fs.listFileSync(dir);
  }

  readText(path: string): string {
    return fs.readTextSync(path);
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
    error: optionalString(raw, 'error')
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

/** 报文体文件路径；kind 为 `request` 或 `response`，没有体时返回空串。 */
export function bodyFile(record: MitmRecord, kind: string): string {
  const file = kind === 'request' ? record.reqBodyFile : record.respBodyFile;
  return file === undefined ? '' : file;
}

/** 列表里的一行标题；隧道记录如实标注未解密，不冒充方法与状态。 */
export function recordLabel(record: MitmRecord): string {
  if (record.tunneled) {
    return `CONNECT ${record.host}（隧道，未解密）`;
  }
  const method = record.method.length > 0 ? record.method : '—';
  const path = record.path.length > 0 ? record.path : '/';
  const status = record.status > 0 ? ` · ${record.status}` : '';
  return `${method} ${path}${status}`;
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
  for (const name of names) {
    if (!name.endsWith('.json')) {
      continue;
    }
    let text = '';
    try {
      text = io.readText(`${dir}/${name}`);
    } catch (err) {
      continue;
    }
    const record = parseRecordDocument(text);
    if (record !== null) {
      out.push(record);
    }
  }
  out.sort((a: MitmRecord, b: MitmRecord) => b.startedAt - a.startedAt);
  if (limit > 0 && out.length > limit) {
    return out.slice(0, limit);
  }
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
    return fs.listFileSync(dir);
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

function bodyNameMillis(name: string): number {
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
    const difference: number = bodyNameMillis(a) - bodyNameMillis(b);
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
