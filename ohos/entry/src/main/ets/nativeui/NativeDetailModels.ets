export class NativeDetailQuery {
  id: string = '';
  side: string = 'response';
  offset: number = 0;
  mode: string = 'auto';
  frame: number | undefined = undefined;
}
export class NativeHeaderValue {
  name: string = '';
  value: string = '';
  clipped: boolean = false;
}
export class NativeDetailMeta {
  version: number = 1;
  id: string = '';
  side: string = 'response';
  available: boolean = false;
  method: string = '';
  url: string = '';
  protocol: string = '';
  connection: string = '';
  status: number = 0;
  reason: string = '';
  time: string = '';
  headers: NativeHeaderValue[] = [];
  headerOffset: number = 0;
  headerNext: number = 0;
  headerTotal: number = 0;
  bodyBytes: number = 0;
  frames: number = 0;
  streaming: boolean = false;
  signature: string = '';
}
export class NativeBodyPage {
  version: number = 1;
  id: string = '';
  side: string = 'response';
  mode: string = 'text';
  text: string = '';
  offset: number = 0;
  next: number = 0;
  total: number = 0;
  sourceTotal: number = 0;
  clipped: boolean = false;
  rawEncoding: boolean = false;
  encoding: string = '';
  available: boolean = false;
  streaming: boolean = false;
}
export class NativeFrameValue {
  index: number = 0;
  opcode: number = 0;
  fin: boolean = true;
  fromClient: boolean = false;
  time: string = '';
  bytes: number = 0;
  text: string = '';
  clipped: boolean = false;
}
export class NativeFramePage {
  version: number = 1;
  id: string = '';
  side: string = 'response';
  offset: number = 0;
  next: number = 0;
  total: number = 0;
  items: NativeFrameValue[] = [];
}
export class NativeConfigRule {
  id: string = '';
  enabled: boolean = false;
  count: number = 0;
}
export class NativeConfigState {
  version: number = 1;
  port: number = 9099;
  https: boolean = false;
  theme: string = 'system';
  locale: string = '';
  clearConfirm: boolean = true;
  rules: NativeConfigRule[] = [];
}
export class NativeConfigChange {
  id: string;
  enabled: boolean;
  constructor(id: string, enabled: boolean) { this.id = id; this.enabled = enabled; }
}
export class NativeToolQuery {
  operation: string;
  input: string;
  constructor(operation: string, input: string) { this.operation = operation; this.input = input; }
}
export class NativeToolResult {
  version: number = 1;
  operation: string = '';
  output: string = '';
}

/** Parse before mutating ArkUI state; response identity must match the active query. */
export class NativeDetailCodec {
  private static source(raw: Object | null): string {
    if (typeof raw !== 'string' || raw.length > 1024 * 1024) throw new Error('Invalid detail payload');
    return raw;
  }
  private static count(value: number): boolean { return Number.isSafeInteger(value) && value >= 0; }
  private static text(value: string, max: number): boolean { return typeof value === 'string' && value.length <= max; }
  private static identity(version: number, id: string, side: string, query: NativeDetailQuery): boolean {
    return version === 1 && id === query.id && side === query.side;
  }
  static meta(raw: Object | null, query: NativeDetailQuery): NativeDetailMeta {
    const data = JSON.parse(NativeDetailCodec.source(raw)) as NativeDetailMeta;
    data.connection = data.connection ?? '';
    if (!NativeDetailCodec.text(data.connection, 4097)) throw new Error('Invalid connection metadata');
    if (!NativeDetailCodec.identity(data.version, data.id, data.side, query) ||
      typeof data.available !== 'boolean' || typeof data.streaming !== 'boolean' ||
      !NativeDetailCodec.text(data.url, 16385) || !NativeDetailCodec.text(data.method, 32) ||
      !NativeDetailCodec.text(data.protocol, 128) || !NativeDetailCodec.text(data.reason, 4097) ||
      !NativeDetailCodec.text(data.time, 64) || !NativeDetailCodec.text(data.signature, 1025) ||
      !Number.isInteger(data.status) || data.status < -999 || data.status > 999 ||
      !NativeDetailCodec.count(data.bodyBytes) || !NativeDetailCodec.count(data.frames) ||
      !NativeDetailCodec.count(data.headerOffset) || !NativeDetailCodec.count(data.headerNext) ||
      !NativeDetailCodec.count(data.headerTotal) || data.headerOffset > data.headerNext || data.headerNext > data.headerTotal ||
      !Array.isArray(data.headers) || data.headers.length > 32) throw new Error('Invalid detail metadata');
    for (const header of data.headers) {
      if (!NativeDetailCodec.text(header.name, 513) || !NativeDetailCodec.text(header.value, 4097) ||
        typeof header.clipped !== 'boolean') throw new Error('Invalid header');
    }
    return data;
  }
  /**
   * True when a polled page repeats exactly what the screen already shows.
   * The detail screen rewrites @State meta every second otherwise, which
   * rebuilds the whole page even while a completed request is being read.
   */
  static sameMeta(current: NativeDetailMeta, next: NativeDetailMeta): boolean {
    if (current.id !== next.id || current.side !== next.side || current.available !== next.available ||
      current.method !== next.method || current.url !== next.url || current.protocol !== next.protocol ||
      current.connection !== next.connection || current.status !== next.status || current.reason !== next.reason ||
      current.time !== next.time || current.headerOffset !== next.headerOffset ||
      current.headerNext !== next.headerNext || current.headerTotal !== next.headerTotal ||
      current.bodyBytes !== next.bodyBytes || current.frames !== next.frames ||
      current.streaming !== next.streaming || current.signature !== next.signature) return false;
    if (current.headers.length !== next.headers.length) return false;
    for (let index: number = 0; index < current.headers.length; index++) {
      const shown: NativeHeaderValue = current.headers[index];
      const incoming: NativeHeaderValue = next.headers[index];
      if (shown.name !== incoming.name || shown.value !== incoming.value || shown.clipped !== incoming.clipped) return false;
    }
    return true;
  }
  static body(raw: Object | null, query: NativeDetailQuery): NativeBodyPage {
    const data = JSON.parse(NativeDetailCodec.source(raw)) as NativeBodyPage;
    if (!NativeDetailCodec.identity(data.version, data.id, data.side, query) ||
      !['text', 'hex', 'json'].includes(data.mode) || !NativeDetailCodec.text(data.text, 128 * 1024) ||
      !NativeDetailCodec.text(data.encoding, 4096) || !NativeDetailCodec.count(data.offset) ||
      !NativeDetailCodec.count(data.next) || !NativeDetailCodec.count(data.total) ||
      !NativeDetailCodec.count(data.sourceTotal) || data.offset > data.next || data.next > data.total ||
      typeof data.clipped !== 'boolean' || typeof data.rawEncoding !== 'boolean' ||
      typeof data.available !== 'boolean' || typeof data.streaming !== 'boolean') throw new Error('Invalid body page');
    return data;
  }
  static frames(raw: Object | null, query: NativeDetailQuery): NativeFramePage {
    const data = JSON.parse(NativeDetailCodec.source(raw)) as NativeFramePage;
    if (!NativeDetailCodec.identity(data.version, data.id, data.side, query) ||
      !NativeDetailCodec.count(data.offset) || !NativeDetailCodec.count(data.next) || !NativeDetailCodec.count(data.total) ||
      data.offset > data.next || data.next > data.total || !Array.isArray(data.items) || data.items.length > 50) throw new Error('Invalid frame page');
    for (const item of data.items) {
      if (!NativeDetailCodec.count(item.index) || item.index >= data.total || !Number.isInteger(item.opcode) ||
        item.opcode < 0 || item.opcode > 15 || typeof item.fin !== 'boolean' || typeof item.fromClient !== 'boolean' ||
        !NativeDetailCodec.text(item.time, 64) || !NativeDetailCodec.count(item.bytes) ||
        !NativeDetailCodec.text(item.text, 4096) || typeof item.clipped !== 'boolean') throw new Error('Invalid frame');
    }
    return data;
  }
  static config(raw: Object | null): NativeConfigState {
    const data = JSON.parse(NativeDetailCodec.source(raw)) as NativeConfigState;
    if (data.version !== 1 || !Number.isInteger(data.port) || data.port < 0 || data.port > 65535 ||
      typeof data.https !== 'boolean' || typeof data.clearConfirm !== 'boolean' ||
      !['system', 'light', 'dark'].includes(data.theme) || !NativeDetailCodec.text(data.locale, 64) ||
      !Array.isArray(data.rules) || data.rules.length > 6) throw new Error('Invalid configuration');
    const ids: Set<string> = new Set();
    for (const rule of data.rules) {
      if (!['block', 'rewrite', 'map', 'crypto', 'scripts', 'breakpoint'].includes(rule.id) || ids.has(rule.id) ||
        typeof rule.enabled !== 'boolean' || !NativeDetailCodec.count(rule.count)) throw new Error('Invalid rule state');
      ids.add(rule.id);
    }
    return data;
  }
  static tool(raw: Object | null, operation: string): NativeToolResult {
    const data = JSON.parse(NativeDetailCodec.source(raw)) as NativeToolResult;
    if (data.version !== 1 || data.operation !== operation || !NativeDetailCodec.text(data.output, 512 * 1024)) {
      throw new Error('Invalid tool result');
    }
    return data;
  }
}
