export interface FavoriteFrame {
  payloadData: string;
  time: number;
  requestSide: boolean;
}

interface FavoriteFrameJson {
  payloadData: string;
  time: number;
}

export interface FavoriteRecord {
  name: string;
  requestId: string;
  request: Object;
  response: Object | null;
  requestFrames: FavoriteFrame[];
  responseFrames: FavoriteFrame[];
  truncatedFrames: number;
  truncatedBytes: number;
}

export interface TrimReport {
  trimmed: boolean;
  framesRemoved: number;
  bytesRemoved: number;
}

export interface FavoriteAddResult {
  ok: boolean;
  inserted: boolean;
  updated: boolean;
  error: string;
  truncatedFrames: number;
  truncatedBytes: number;
}

export interface BatchItemResult {
  requestId: string;
  ok: boolean;
  error: string;
}

export interface ImportReport {
  ok: boolean;
  error: string;
  imported: number;
  skipped: number;
  invalid: number;
}

export class FavoriteStore {
  static readonly maxFrames: number = 200;
  static readonly maxPayloadBytes: number = 1024 * 1024;

  private items: FavoriteRecord[] = [];

  add(favorite: FavoriteRecord): FavoriteAddResult {
    const result: FavoriteAddResult = {
      ok: false,
      inserted: false,
      updated: false,
      error: '',
      truncatedFrames: 0,
      truncatedBytes: 0,
    };
    if (!favorite.requestId) {
      result.error = 'missing_request_id';
      return result;
    }
    const trim = FavoriteStore.trim(favorite);
    for (let index = 0; index < this.items.length; index++) {
      const current = this.items[index];
      if (current.requestId !== favorite.requestId) {
        continue;
      }
      if (favorite.name) {
        current.name = favorite.name;
      }
      current.request = favorite.request;
      current.response = favorite.response;
      current.requestFrames = favorite.requestFrames;
      current.responseFrames = favorite.responseFrames;
      current.truncatedFrames += trim.framesRemoved;
      current.truncatedBytes += trim.bytesRemoved;
      result.ok = true;
      result.updated = true;
      result.truncatedFrames = current.truncatedFrames;
      result.truncatedBytes = current.truncatedBytes;
      return result;
    }
    this.items.unshift(favorite);
    result.ok = true;
    result.inserted = true;
    result.truncatedFrames = favorite.truncatedFrames;
    result.truncatedBytes = favorite.truncatedBytes;
    return result;
  }

  remove(requestId: string): boolean {
    const index = this.items.findIndex((item) => item.requestId === requestId);
    if (index < 0) {
      return false;
    }
    this.items.splice(index, 1);
    return true;
  }

  rename(index: number, name: string): boolean {
    if (index < 0 || index >= this.items.length) {
      return false;
    }
    this.items[index].name = name;
    return true;
  }

  find(requestId: string): FavoriteRecord | null {
    for (const item of this.items) {
      if (item.requestId === requestId) {
        return item;
      }
    }
    return null;
  }

  importFavorites(document: Object[]): ImportReport {
    const report: ImportReport = {
      ok: true,
      error: '',
      imported: 0,
      skipped: 0,
      invalid: 0,
    };
    if (!Array.isArray(document)) {
      report.ok = false;
      report.error = 'favorites_not_array';
      return report;
    }
    const known = new Set<string>();
    for (const item of this.items) {
      known.add(item.requestId);
    }
    const imported: FavoriteRecord[] = [];
    for (const element of document) {
      if (!element || typeof element !== 'object' || Array.isArray(element)) {
        report.invalid += 1;
        continue;
      }
      const record = FavoriteStore.fromJson(element as Object);
      if (!record.requestId) {
        report.invalid += 1;
        continue;
      }
      if (known.has(record.requestId)) {
        report.skipped += 1;
        continue;
      }
      FavoriteStore.trim(record);
      known.add(record.requestId);
      imported.push(record);
    }
    this.items = imported.concat(this.items);
    report.imported = imported.length;
    return report;
  }

  export(): Object[] {
    const output: Object[] = [];
    for (const item of this.items) {
      output.push(FavoriteStore.toJson(item));
    }
    return output;
  }

  batchAdd(records: FavoriteRecord[]): BatchItemResult[] {
    const results: BatchItemResult[] = [];
    for (const record of records) {
      const added = this.add(record);
      results.push({
        requestId: record.requestId,
        ok: added.ok,
        error: added.error,
      });
    }
    return results;
  }

  batchRemove(requestIds: string[]): BatchItemResult[] {
    const results: BatchItemResult[] = [];
    for (const requestId of requestIds) {
      const removed = this.remove(requestId);
      results.push({
        requestId: requestId,
        ok: removed,
        error: removed ? '' : 'not_found',
      });
    }
    return results;
  }

  static trim(favorite: FavoriteRecord,
              maxFrames: number = FavoriteStore.maxFrames,
              maxBytes: number = FavoriteStore.maxPayloadBytes): TrimReport {
    const report: TrimReport = {
      trimmed: false,
      framesRemoved: 0,
      bytesRemoved: 0,
    };
    const refs: FavoriteFrame[] = favorite.requestFrames.concat(favorite.responseFrames);
    if (refs.length === 0) {
      return report;
    }
    refs.sort((left, right) => left.time - right.time);
    let totalBytes = 0;
    for (const frame of refs) {
      totalBytes += FavoriteStore.payloadBytes(frame.payloadData);
    }
    if (refs.length <= maxFrames && totalBytes <= maxBytes) {
      return report;
    }
    const kept: FavoriteFrame[] = [];
    let keptBytes = 0;
    for (let index = refs.length - 1; index >= 0; index--) {
      const frame = refs[index];
      const bytes = FavoriteStore.payloadBytes(frame.payloadData);
      const hitFrames = kept.length >= maxFrames;
      const hitBytes = kept.length > 0 && keptBytes + bytes > maxBytes;
      if (hitFrames || hitBytes) {
        continue;
      }
      kept.push(frame);
      keptBytes += bytes;
      if (kept.length >= maxFrames) {
        break;
      }
    }
    kept.sort((left, right) => left.time - right.time);
    favorite.requestFrames = kept.filter((frame) => frame.requestSide);
    favorite.responseFrames = kept.filter((frame) => !frame.requestSide);
    report.trimmed = true;
    report.framesRemoved = refs.length - kept.length;
    report.bytesRemoved = totalBytes - keptBytes;
    favorite.truncatedFrames += report.framesRemoved;
    favorite.truncatedBytes += report.bytesRemoved;
    return report;
  }

  static payloadBytes(encoded: string): number {
    let length = 0;
    let padding = 0;
    for (const ch of encoded) {
      if (ch === '\r' || ch === '\n') {
        continue;
      }
      if (ch === '=') {
        padding += 1;
      }
      length += 1;
    }
    if (length === 0 || length % 4 !== 0) {
      return 0;
    }
    return length / 4 * 3 - padding;
  }

  static defaultName(nowMs: number): string {
    const date = new Date(nowMs);
    const pad = (value: number): string => value.toString().padStart(2, '0');
    return `${pad(date.getMonth() + 1)}-${pad(date.getDate())} ` +
      `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
  }

  static fromJson(element: Object): FavoriteRecord {
    const record = element as Record<string, Object>;
    const request = record['request'] as Object;
    const response = record['response'] as Object | null;
    const requestId = request ? (request as Record<string, Object>)['_id'] as string : '';
    const fallback: Record<string, Object> = {};
    return {
      name: typeof record['name'] === 'string' ? record['name'] as string : '',
      requestId: requestId ?? '',
      request: request ?? fallback,
      response: response,
      requestFrames: FavoriteStore.framesOf(request, true),
      responseFrames: FavoriteStore.framesOf(response, false),
      truncatedFrames: 0,
      truncatedBytes: 0,
    };
  }

  static toJson(favorite: FavoriteRecord): Object {
    const request = FavoriteStore.withFrames(favorite.request, favorite.requestFrames);
    let response: Object | null = null;
    if (favorite.response) {
      response = FavoriteStore.withFrames(favorite.response, favorite.responseFrames);
    }
    const json: Record<string, Object | null> = {
      'name': favorite.name.length > 0 ? favorite.name : null,
      'request': request,
      'response': response,
    };
    return json;
  }

  private static framesOf(message: Object | null, requestSide: boolean): FavoriteFrame[] {
    if (!message) {
      return [];
    }
    const messages = (message as Record<string, Object>)['messages'];
    if (!Array.isArray(messages)) {
      return [];
    }
    const frames: FavoriteFrame[] = [];
    for (const item of messages as Object[]) {
      const record = item as Record<string, Object>;
      frames.push({
        payloadData: typeof record['payloadData'] === 'string' ? record['payloadData'] as string : '',
        time: typeof record['time'] === 'number' ? record['time'] as number : 0,
        requestSide: requestSide,
      });
    }
    return frames;
  }

  private static withFrames(message: Object, frames: FavoriteFrame[]): Object {
    const copy = JSON.parse(JSON.stringify(message)) as Record<string, Object>;
    const messages: FavoriteFrameJson[] = frames.map((frame): FavoriteFrameJson => ({
      payloadData: frame.payloadData,
      time: frame.time,
    }));
    copy['messages'] = messages;
    return copy;
  }
}