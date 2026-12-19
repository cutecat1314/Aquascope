/**
 * Endpoint and payload contracts for P1-P5.
 *
 * This file is deliberately types and constants only: it records *what the kernel
 * answers* (verified against .tools/src/mihomo/hub/route/*.go and the host REST run)
 * so the later phases code against one shared shape. It contains no client methods and
 * no fake implementations - a stub that returns invented data is worse than no stub,
 * because a page can accidentally believe it.
 *
 * Phase ownership and preconditions are spelled out in docs/P1-P5-INTERFACES.md; the
 * endpoints the app must never call from inside its own process are listed in
 * docs/INTERFACE-DELTA-P0.md (D1 /restart, D2 /upgrade*).
 */

/** Which phase is expected to consume an endpoint. */
export enum ApiPhase {
  P1_CONFIG = 'P1',
  P2_RULES = 'P2',
  P3_PANEL = 'P3',
  P4_OBSERVABILITY = 'P4',
  P5_CAPTURE = 'P5'
}

/** HTTP verbs the controller actually registers for that path. */
export enum ApiMethod {
  GET = 'GET',
  PUT = 'PUT',
  POST = 'POST',
  PATCH = 'PATCH',
  DELETE = 'DELETE',
  WEBSOCKET = 'WS'
}

export interface EndpointContract {
  /** Path relative to the controller root, with `{name}` placeholders. */
  path: string;
  method: ApiMethod;
  phase: ApiPhase;
  /**
   * What has to be true before the call can succeed. Empty means "works as soon as the
   * kernel serves the controller".
   */
  precondition: string;
  /** Where the kernel answers it. */
  source: string;
}

/**
 * The endpoints P1-P5 may use, with the preconditions that are easy to get wrong.
 * Anything not in this list is either unverified or forbidden (see DELTA-P0).
 */
export const ENDPOINTS: EndpointContract[] = [
  { path: '/version', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: '', source: 'hub/route/server.go:127' },
  { path: '/configs', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: '', source: 'hub/route/configs.go:27' },
  { path: '/configs?force=true', method: ApiMethod.PUT, phase: ApiPhase.P1_CONFIG, precondition: 'body is {"path":...} or {"payload":...}', source: 'hub/route/configs.go:29,416' },
  { path: '/configs', method: ApiMethod.PATCH, phase: ApiPhase.P1_CONFIG, precondition: 'single-field switch only; not a reload', source: 'hub/route/configs.go:31' },
  { path: '/configs/geo', method: ApiMethod.POST, phase: ApiPhase.P1_CONFIG, precondition: 'needs network + writable home; /upgrade/geo is forbidden', source: 'hub/route/configs.go:30' },
  { path: '/proxies', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: '', source: 'hub/route/proxies.go:26' },
  { path: '/proxies/{name}', method: ApiMethod.PUT, phase: ApiPhase.P1_CONFIG, precondition: 'group must be selectable', source: 'hub/route/proxies.go:32' },
  { path: '/proxies/{name}', method: ApiMethod.DELETE, phase: ApiPhase.P1_CONFIG, precondition: 'clears a fixed selection only', source: 'hub/route/proxies.go:33' },
  { path: '/proxies/{name}/delay', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: 'node reachable; url/timeout are query params', source: 'hub/route/proxies.go:31' },
  { path: '/group', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: '', source: 'hub/route/groups.go:21' },
  { path: '/group/{name}/delay', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: 'group exists', source: 'hub/route/groups.go:26' },
  { path: '/rules', method: ApiMethod.GET, phase: ApiPhase.P2_RULES, precondition: '', source: 'hub/route/rules.go:16' },
  { path: '/rules/disable', method: ApiMethod.PATCH, phase: ApiPhase.P2_RULES, precondition: 'body maps index to bool; lost on restart', source: 'hub/route/rules.go:18' },
  { path: '/providers/rules', method: ApiMethod.GET, phase: ApiPhase.P2_RULES, precondition: '', source: 'hub/route/provider.go:115' },
  { path: '/providers/rules/{name}', method: ApiMethod.PUT, phase: ApiPhase.P2_RULES, precondition: 'no single-provider GET, no healthcheck (DELTA-P0 D11)', source: 'hub/route/provider.go:118' },
  { path: '/providers/proxies', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: '', source: 'hub/route/provider.go:18' },
  { path: '/providers/proxies/{name}', method: ApiMethod.PUT, phase: ApiPhase.P1_CONFIG, precondition: 're-subscribes; needs network', source: 'hub/route/provider.go:23' },
  { path: '/providers/proxies/{name}/healthcheck', method: ApiMethod.GET, phase: ApiPhase.P1_CONFIG, precondition: 'subscription loaded', source: 'hub/route/provider.go:24' },
  { path: '/dns/query', method: ApiMethod.GET, phase: ApiPhase.P2_RULES, precondition: 'dns.enable=true else HTTP 500 "DNS section is disabled" (DELTA-P0 D4)', source: 'hub/route/dns.go:18,22' },
  { path: '/cache/dns/flush', method: ApiMethod.POST, phase: ApiPhase.P2_RULES, precondition: '', source: 'hub/route/cache.go:14' },
  { path: '/cache/fakeip/flush', method: ApiMethod.POST, phase: ApiPhase.P2_RULES, precondition: 'fake-ip mode enabled', source: 'hub/route/cache.go:13' },
  { path: '/connections', method: ApiMethod.GET, phase: ApiPhase.P5_CAPTURE, precondition: '', source: 'hub/route/connections.go:18' },
  { path: '/connections', method: ApiMethod.WEBSOCKET, phase: ApiPhase.P5_CAPTURE, precondition: 'interval defaults to 1000 ms; WS may pass ?token= (DELTA-P0 D5,D10)', source: 'hub/route/connections.go:25,36' },
  { path: '/connections/{id}', method: ApiMethod.DELETE, phase: ApiPhase.P3_PANEL, precondition: 'connection still open', source: 'hub/route/connections.go:20' },
  { path: '/traffic', method: ApiMethod.WEBSOCKET, phase: ApiPhase.P3_PANEL, precondition: 'WS preferred over polling', source: 'hub/route/server.go:125' },
  { path: '/memory', method: ApiMethod.WEBSOCKET, phase: ApiPhase.P4_OBSERVABILITY, precondition: 'inuse is bytes', source: 'hub/route/server.go:126' },
  { path: '/logs?level=&format=structured', method: ApiMethod.WEBSOCKET, phase: ApiPhase.P4_OBSERVABILITY, precondition: 'structured gives typed fields (DELTA-P0 D12)', source: 'hub/route/server.go:124,489' },
  { path: '/storage/{key}', method: ApiMethod.GET, phase: ApiPhase.P4_OBSERVABILITY, precondition: 'returns JSON "null" when unset', source: 'hub/route/storage.go:16' },
  { path: '/storage/{key}', method: ApiMethod.PUT, phase: ApiPhase.P4_OBSERVABILITY, precondition: 'body must be valid JSON, <= 1 MB; answers 204', source: 'hub/route/storage.go:17,41-52' }
];

/** `GET /version`. */
export interface KernelVersionInfo {
  version: string;
  meta: boolean;
  /** Present on some builds only; never required by the UI. */
  buildTime?: string;
}

/** `GET /configs`, narrowed to the fields P1 needs. */
export interface KernelConfigsInfo {
  port: number;
  'mixed-port': number;
  mode: string;
  'log-level': string;
  'allow-lan'?: boolean;
  ipv6?: boolean;
  tun?: Record<string, Object>;
}

export interface ProxyHistory {
  time: string;
  delay: number;
}

/** One entry of `GET /proxies`. Groups and nodes share the type. */
export interface KernelProxyEntry {
  name: string;
  type: string;
  udp?: boolean;
  /** Present on selector/url-test groups. */
  all?: string[];
  now?: string;
  history?: ProxyHistory[];
  /** Present on provider-backed nodes. */
  provider?: string;
}

export interface KernelProxiesResponse {
  proxies: Record<string, KernelProxyEntry>;
}

export interface KernelGroupEntry {
  name: string;
  type: string;
  now: string;
  all: string[];
}

/** `GET /rules` per-rule hit counters. */
export interface KernelRuleExtra {
  disabled?: boolean;
  hitCount?: number;
  missCount?: number;
}

/** `GET /rules`; `extra` carries the per-rule state P2 renders. */
export interface KernelRuleEntry {
  type: string;
  payload: string;
  proxy: string;
  size?: number;
  extra?: KernelRuleExtra;
}

export interface KernelRuleProviderEntry {
  name: string;
  type: string;
  vehicleType?: string;
  ruleCount: number;
  updatedAt?: string;
}

/** `GET /connections` -> `connections[]`. */
export interface KernelConnectionMeta {
  network: string;
  type: string;
  sourceIP?: string;
  destinationIP?: string;
  sourcePort?: string;
  destinationPort?: string;
  host?: string;
  dnsMode?: string;
  process?: string;
  processPath?: string;
}

export interface KernelConnection {
  id: string;
  metadata: KernelConnectionMeta;
  upload: number;
  download: number;
  start: string;
  chains: string[];
  rule: string;
  rulePayload: string;
}

export interface KernelConnectionsResponse {
  downloadTotal: number;
  uploadTotal: number;
  /** v1.19.35 sends null while no connection is open; callers map it to []. */
  connections: KernelConnection[] | null;
  memory?: number;
}

/** `/traffic` pushed frame. */
export interface KernelTrafficFrame {
  up: number;
  down: number;
  upTotal: number;
  downTotal: number;
}

/** `/memory` pushed frame. */
export interface KernelMemoryFrame {
  inuse: number;
  oslimit?: number;
}

/** `/logs?format=structured` pushed frame. */
export interface KernelLogField {
  key: string;
  value: string;
}

export interface KernelLogFrame {
  type: string;
  payload: string;
  time: string;
  fields: KernelLogField[];
}
