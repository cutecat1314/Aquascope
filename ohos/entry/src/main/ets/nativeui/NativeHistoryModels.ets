export class NativeHistoryArchive {
  token: string = ''; name: string = ''; createdAt: number = 0; count: number = 0; bytes: number = -1;
}
export class NativeHistoryRequest {
  index: number = 0; time: string = ''; method: string = ''; url: string = ''; status: number = 0; duration: number = 0;
}
export class NativeHistoryHeader { name: string = ''; value: string = ''; }
export class NativeHistoryBody { text: string = ''; kind: string = 'text'; truncated: boolean = false; }
export class NativeHistoryRecord extends NativeHistoryRequest {
  requestHeaders: NativeHistoryHeader[] = []; responseHeaders: NativeHistoryHeader[] = [];
  requestBody: NativeHistoryBody = new NativeHistoryBody(); responseBody: NativeHistoryBody = new NativeHistoryBody(); headersLimited: boolean = false;
}
export class NativeHistoryState {
  version: number = 1; feature: string = 'history'; mode: string = 'archives';
  archives: NativeHistoryArchive[] = []; requests: NativeHistoryRequest[] = [];
  archive: NativeHistoryArchive | null = null; record: NativeHistoryRecord | null = null;
  offset: number = 0; total: number = 0; hasMore: boolean = false; skipped: number = 0;
}
export class NativeHistoryQuery {
  feature: string = 'history'; action: string; token: string; offset: number; target: string = ''; recordIndex: number;
  constructor(action: string, token: string = '', offset: number = 0, recordIndex: number = 0) {
    this.action = action; this.token = token; this.offset = offset; this.recordIndex = recordIndex;
  }
}
export class NativeHistoryCodec {
  static parse(raw: Object | null): NativeHistoryState {
    if (typeof raw !== 'string' || raw.length > 1024*1024) throw new Error('invalid_history_state');
    const value = JSON.parse(raw) as NativeHistoryState;
    if (value === null || value.version !== 1 || value.feature !== 'history' || !['archives','requests','record'].includes(value.mode) ||
      !Array.isArray(value.archives) || value.archives.length > 50 || !Array.isArray(value.requests) || value.requests.length > 50 ||
      !NativeHistoryCodec.integer(value.offset) || !NativeHistoryCodec.integer(value.total) || !NativeHistoryCodec.integer(value.skipped) || typeof value.hasMore !== 'boolean') throw new Error('invalid_history_state');
    for (const entry of value.archives) NativeHistoryCodec.archive(entry);
    for (const entry of value.requests) NativeHistoryCodec.request(entry);
    if (value.mode !== 'archives') NativeHistoryCodec.archive(value.archive);
    if (value.mode === 'record') {
      const record = value.record;
      NativeHistoryCodec.request(record);
      if (record === null || !Array.isArray(record.requestHeaders) || !Array.isArray(record.responseHeaders) || record.requestHeaders.length > 100 || record.responseHeaders.length > 100 || typeof record.headersLimited !== 'boolean') throw new Error('invalid_history_record');
      for (const header of [...record.requestHeaders,...record.responseHeaders]) if (header === null || !NativeHistoryCodec.text(header.name,512) || !NativeHistoryCodec.text(header.value,2048)) throw new Error('invalid_history_headers');
      for (const body of [record.requestBody,record.responseBody]) if (body === null || !NativeHistoryCodec.text(body.text,65536) || !['text','hex','base64'].includes(body.kind) || typeof body.truncated !== 'boolean') throw new Error('invalid_history_body');
    }
    return value;
  }
  private static integer(value: number): boolean { return Number.isSafeInteger(value) && value >= 0; }
  private static text(value: string, maximum: number): boolean { return typeof value === 'string' && value.length <= maximum; }
  private static archive(entry: NativeHistoryArchive | null): void {
    if (entry === null || entry === undefined || typeof entry.token !== 'string' || !/^[a-f0-9]{64}$/.test(entry.token) ||
      !NativeHistoryCodec.text(entry.name,512) || !Number.isSafeInteger(entry.createdAt) || !NativeHistoryCodec.integer(entry.count) || !Number.isSafeInteger(entry.bytes) || entry.bytes < -1) throw new Error('invalid_history_archive');
  }
  private static request(entry: NativeHistoryRequest | null): void {
    if (entry === null || entry === undefined || !NativeHistoryCodec.integer(entry.index) || !NativeHistoryCodec.text(entry.time,128) ||
      !NativeHistoryCodec.text(entry.method,64) || !NativeHistoryCodec.text(entry.url,8192) || !NativeHistoryCodec.integer(entry.status) || entry.status > 999 || !Number.isFinite(entry.duration)) throw new Error('invalid_history_request');
  }
  static time(value: number | string, precise: boolean = false): string {
    const date = new Date(value);
    if ((typeof value === 'number' && value <= 0) || !Number.isFinite(date.getTime())) return '—';
    const pad = (value: number, size: number = 2): string => String(value).padStart(size,'0');
    return `${date.getFullYear()}-${pad(date.getMonth()+1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}${precise ? '.'+pad(date.getMilliseconds(),3) : ''}`;
  }
  static size(bytes: number): string {
    return bytes < 0 ? '—' : bytes < 1024 ? `${bytes} B` : bytes < 1048576 ? `${(bytes/1024).toFixed(1)} KB` : `${(bytes/1048576).toFixed(1)} MB`;
  }
}
