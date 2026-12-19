/**
 * WS client for `GET /connections` (P3).
 *
 * The path is a constructor argument that defaults to `/connections`: the dashboard's
 * `/traffic` socket reuses this client with an empty query, because that route pushes one
 * frame per second on its own (`hub/route/server.go:371`) and takes no `interval`.
 *
 * ArkTS `@ohos.net.webSocket` cannot attach the `Authorization` header on all API levels,
 * so the URL carries `?token=` — the kernel accepts it for WS upgrades (DELTA-P0 D5).
 * `interval=1000` matches the kernel default. Reconnect backs off 1s→10s, `stop()` pauses
 * on page hide so a backgrounded app does not keep pulling snapshots.
 *
 * One failed attempt can report itself three times (`connect()` rejection, `error`, `close`),
 * so reconnect is single-flight: a pending timer is never stacked, and every socket instance
 * carries a generation so callbacks of an abandoned socket can neither emit state nor
 * schedule another attempt. Without that a refused connection opened three sockets at once
 * (duplicate frame streams) and tripled the backoff.
 */
import webSocket from '@ohos.net.webSocket';
import { BusinessError } from '@ohos.base';

export interface ConnectionsSink {
  onFrame(json: string): void;
  onState(state: string, detail: string): void;
}

const MAX_BACKOFF_MS = 10000;

export class ConnectionsSocket {
  private readonly url: string;
  private readonly sink: ConnectionsSink;
  private ws: webSocket.WebSocket | null = null;
  private stopped: boolean = true;
  private attempt: number = 0;
  private reconnectTimer: number = -1;
  /** Bumped whenever a socket instance stops being the current one. */
  private generation: number = 0;

  /**
   * @param path kernel WS path, `/connections` by default
   * @param query extra query string without a leading `?` or `&`; `/connections` needs
   *   `interval=1000`, `/traffic` needs none
   */
  constructor(port: number, secret: string, sink: ConnectionsSink, path: string = '/connections',
    query: string = 'interval=1000') {
    const token: string = encodeURIComponent(secret);
    const suffix: string = query.length > 0 ? `&${query}` : '';
    this.url = `ws://127.0.0.1:${port}${path}?token=${token}${suffix}`;
    this.sink = sink;
  }

  isRunning(): boolean {
    return !this.stopped;
  }

  start(): void {
    if (!this.stopped) {
      return;
    }
    this.stopped = false;
    this.attempt = 0;
    this.open();
  }

  stop(): void {
    if (this.stopped) {
      return;
    }
    this.stopped = true;
    this.generation = this.generation + 1;
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    const ws: webSocket.WebSocket | null = this.ws;
    this.ws = null;
    if (ws !== null) {
      try {
        ws.close();
      } catch (err) {
        // already closed
      }
    }
    this.sink.onState('paused', '已暂停更新');
  }

  private open(): void {
    const ws: webSocket.WebSocket = webSocket.createWebSocket();
    this.generation = this.generation + 1;
    const generation: number = this.generation;
    this.ws = ws;
    this.sink.onState('connecting', `正在连接（第 ${this.attempt + 1} 次）`);
    ws.on('open', (err: BusinessError) => {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.attempt = 0;
      this.sink.onState('open', '实时连接已建立');
    });
    ws.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
      if (!this.isCurrent(generation)) {
        return;
      }
      if (typeof value === 'string') {
        this.sink.onFrame(value);
      } else {
        this.sink.onState('error', '收到二进制帧（内核默认应推送文本帧）');
      }
    });
    ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.sink.onState('closed', `连接关闭（${closeCode(value)}）`);
      this.scheduleReconnect();
    });
    ws.on('error', (err: BusinessError) => {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.sink.onState('error', errorText(err));
      this.scheduleReconnect();
    });
    ws.connect(this.url).catch((err: BusinessError) => {
      if (!this.isCurrent(generation)) {
        return;
      }
      this.sink.onState('error', errorText(err));
      this.scheduleReconnect();
    });
  }

  private isCurrent(generation: number): boolean {
    return !this.stopped && generation === this.generation;
  }

  private scheduleReconnect(): void {
    if (this.stopped || this.reconnectTimer >= 0) {
      return;
    }
    this.attempt = this.attempt + 1;
    let delay: number = 1000 * Math.pow(2, this.attempt - 1);
    if (delay > MAX_BACKOFF_MS) {
      delay = MAX_BACKOFF_MS;
    }
    // The failed socket may still be half-open (an `error` without `close`); abandon it
    // so its late callbacks cannot emit state or schedule a second attempt.
    this.generation = this.generation + 1;
    const stale: webSocket.WebSocket | null = this.ws;
    this.ws = null;
    if (stale !== null) {
      try {
        stale.close();
      } catch (err) {
        // already closed
      }
    }
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (!this.stopped) {
        this.open();
      }
    }, delay);
  }
}

function errorText(err: BusinessError): string {
  const message: string = err === undefined || err === null || err.message === undefined ? '' : err.message;
  return message.length === 0 ? '连接错误' : message;
}

function closeCode(value: webSocket.CloseResult): number {
  return value === undefined || value === null || value.code === undefined ? 0 : value.code;
}
