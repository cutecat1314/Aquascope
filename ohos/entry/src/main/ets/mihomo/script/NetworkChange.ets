/**
 * network-change 触发门（纯逻辑，不依赖 NetworkKit，主机 node 测试可直接跑）。
 *
 * 设备侧只负责把「默认网络状态」读出来喂给这里；去重、防抖和 VPN 过滤都在这里：
 * - 去重：同一状态（类型 + 是否连接 + netId）不重复触发；
 * - 防抖：一次切换会连着发 netAvailable / netCapabilitiesChange / netLost，合并成一次；
 * - 过滤：本应用自己的 TUN（VPN）成为默认网络时不上报，否则隧道一开脚本就自触发。
 *
 * 定时器通过参数注入：设备用 setTimeout，测试用可手动推进的假定时器。
 * 过期回调靠代数（generation）作废，因此不依赖定时器句柄的类型。
 */

export interface NetworkState {
  /** 默认网络的 netId；没有默认网络时为 0。 */
  netId: number;
  /** wifi / cellular / ethernet / bluetooth / vpn / other / none / unknown。 */
  type: string;
  connected: boolean;
  /** 默认网络是 VPN 承载，或能力列表里没有 NOT_VPN。 */
  vpn: boolean;
}

export interface NetworkChange {
  state: NetworkState;
  /** 触发这次上报的 NetConnection 回调（仅用于日志）。 */
  source: string;
  /** `<type>:<connected|disconnected>:<netId>`。 */
  detail: string;
}

export type NetworkTimer = (fn: () => void, delayMs: number) => void;

/** 默认防抖窗口：一次切换的多个回调通常在几十毫秒内到齐。 */
export const NETWORK_DEBOUNCE_MS: number = 500;

const BEARER_CELLULAR: number = 0;
const BEARER_WIFI: number = 1;
const BEARER_BLUETOOTH: number = 2;
const BEARER_ETHERNET: number = 3;
const BEARER_VPN: number = 4;

/**
 * bearerTypes → 稳定的网络类型名。
 * 同时有多种承载时按 wifi > cellular > ethernet > bluetooth > vpn 取第一个。
 */
export function networkTypeName(bearerTypes: number[]): string {
  if (bearerTypes.length === 0) {
    return 'none';
  }
  if (bearerTypes.indexOf(BEARER_WIFI) >= 0) {
    return 'wifi';
  }
  if (bearerTypes.indexOf(BEARER_CELLULAR) >= 0) {
    return 'cellular';
  }
  if (bearerTypes.indexOf(BEARER_ETHERNET) >= 0) {
    return 'ethernet';
  }
  if (bearerTypes.indexOf(BEARER_BLUETOOTH) >= 0) {
    return 'bluetooth';
  }
  if (bearerTypes.indexOf(BEARER_VPN) >= 0) {
    return 'vpn';
  }
  return 'other';
}

export function networkStateKey(state: NetworkState): string {
  return `${state.type}|${state.connected ? '1' : '0'}|${state.netId}`;
}

export function networkStateDetail(state: NetworkState): string {
  return `${state.type}:${state.connected ? 'connected' : 'disconnected'}:${state.netId}`;
}

/** 本应用自己的隧道不算「网络变化」。 */
export function isReportableNetworkState(state: NetworkState): boolean {
  return !state.vpn;
}

export class NetworkChangeGate {
  private readonly delayMs: number;
  private readonly fire: (change: NetworkChange) => void;
  private readonly timer: NetworkTimer;
  private lastKey: string = '';
  private pending: NetworkChange | null = null;
  private pendingKey: string = '';
  /** 每次重新排队都自增；过期的定时器回调据此直接作废。 */
  private generation: number = 0;
  private fired: number = 0;

  constructor(delayMs: number, fire: (change: NetworkChange) => void, timer?: NetworkTimer) {
    this.delayMs = delayMs;
    this.fire = fire;
    this.timer = timer ?? ((fn: () => void, delay: number): void => {
      setTimeout(fn, delay);
    });
  }

  /**
   * 记录一次观察到的默认网络状态；返回它是否会被上报（已排队或已触发）。
   * VPN 状态、与上次相同的状态都返回 false。
   */
  observe(state: NetworkState, source: string): boolean {
    if (!isReportableNetworkState(state)) {
      return false;
    }
    const key = networkStateKey(state);
    if (key === this.lastKey) {
      return false;
    }
    if (this.pending !== null && key === this.pendingKey) {
      return true;
    }
    this.pending = { state: state, source: source, detail: networkStateDetail(state) };
    this.pendingKey = key;
    this.generation = this.generation + 1;
    const token = this.generation;
    this.timer((): void => {
      if (token !== this.generation) {
        return;
      }
      const next = this.pending;
      this.pending = null;
      this.pendingKey = '';
      if (next === null) {
        return;
      }
      const nextKey = networkStateKey(next.state);
      if (nextKey === this.lastKey) {
        return;
      }
      this.lastKey = nextKey;
      this.fired = this.fired + 1;
      this.fire(next);
    }, this.delayMs);
    return true;
  }

  /** 记录起始状态但不触发（订阅开始时调用，避免把「本来就如此」当成变化）。 */
  seed(state: NetworkState): void {
    this.generation = this.generation + 1;
    this.pending = null;
    this.pendingKey = '';
    this.lastKey = networkStateKey(state);
  }

  /** 丢弃待触发项；已排队的回调会因代数过期而作废。 */
  dispose(): void {
    this.generation = this.generation + 1;
    this.pending = null;
    this.pendingKey = '';
  }

  /** 已触发次数（测试与日志用）。 */
  fireCount(): number {
    return this.fired;
  }

  /** 是否还有待触发项（测试用）。 */
  hasPending(): boolean {
    return this.pending !== null;
  }
}
