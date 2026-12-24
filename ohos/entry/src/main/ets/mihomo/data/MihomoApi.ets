/**
 * Client for the kernel's external-controller.
 *
 * P0 covers the three read-only endpoints used by the smoke page plus the single
 * write P0 needs (storing the stage-timing record), so the request plumbing
 * (bearer auth, timeout, structured errors) lives here once instead of per page.
 * Later phases add the remaining endpoints from 完整方案 §6.3-6.7 on top of
 * request(); see docs/INTERFACE-DELTA-P0.md for the paths that are *not* safe to
 * call from inside the app process (D1 /restart, D2 /upgrade*).
 */
import http from '@ohos.net.http';
import socket from '@ohos.net.socket';
import { BusinessError } from '@ohos.base';
import { buildPatchRequest, parseHttpStatus } from '../config/ConfigPatch';
import { KernelConnectionsResponse } from './ApiContracts';

export interface KernelVersion {
  meta: boolean;
  version: string;
}

export interface KernelTun {
  enable: boolean;
  stack: string;
}

export interface KernelConfigs {
  port: number;
  'mixed-port': number;
  mode: string;
  'log-level': string;
  tun?: KernelTun;
}

export interface KernelProxyNode {
  name: string;
  type: string;
  udp?: boolean;
  history?: Object[];
  now?: string;
  all?: string[];
}

export interface KernelProxies {
  proxies: Record<string, KernelProxyNode>;
}

export interface ProxyDelay {
  delay: number;
}

export interface KernelRuleExtra {
  disabled: boolean;
  hitCount: number;
}

export interface KernelRule {
  index: number;
  type: string;
  payload: string;
  proxy: string;
  size: number;
  extra?: KernelRuleExtra;
}

export interface KernelRules {
  rules: KernelRule[];
}

export interface ApiResult<T> {
  ok: boolean;
  status: number;
  error: string;
  data?: T;
}

export class MihomoApi {
  private readonly baseUrl: string;
  private readonly secret: string;
  private readonly port: number;

  constructor(port: number, secret: string) {
    this.baseUrl = `http://127.0.0.1:${port}`;
    this.secret = secret;
    this.port = port;
  }

  /**
   * One HTTP exchange, raw body. GET /configs is read through this so the schema
   * form can parse keys containing hyphens itself (ConfigPatch.parseKernelConfigText)
   * instead of forcing them through a typed interface property access.
   */
  private async requestText(method: http.RequestMethod, path: string,
    body?: string, timeoutMs?: number): Promise<ApiResult<string>> {
    const client = http.createHttp();
    try {
      // Delay tests are the only calls whose kernel-side timeout exceeds the default
      // 3 s window; without this override the client aborts before the kernel answers
      // its own 504/200 and a slow-but-reachable node is reported as timed out.
      const budget: number = timeoutMs === undefined ? 3000 : timeoutMs;
      const options: http.HttpRequestOptions = {
        method: method,
        header: { 'Authorization': `Bearer ${this.secret}` },
        connectTimeout: budget,
        readTimeout: budget,
        expectDataType: http.HttpDataType.STRING
      };
      if (body !== undefined) {
        options.header = { 'Authorization': `Bearer ${this.secret}`, 'Content-Type': 'application/json' };
        options.extraData = body;
      }
      const response = await client.request(`${this.baseUrl}${path}`, options);
      const status = response.responseCode;
      // The kernel answers 204 for writes (hub/route/storage.go:52 render.NoContent).
      if (status === 204) {
        return { ok: true, status: status, error: '' };
      }
      if (status !== 200) {
        return { ok: false, status: status, error: `HTTP ${status}` };
      }
      return { ok: true, status: status, error: '', data: response.result as string };
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      return { ok: false, status: 0, error: message };
    } finally {
      client.destroy();
    }
  }

  private async request<T>(method: http.RequestMethod, path: string, body?: string,
    timeoutMs?: number): Promise<ApiResult<T>> {
    const raw = await this.requestText(method, path, body, timeoutMs);
    if (!raw.ok) {
      return { ok: false, status: raw.status, error: raw.error };
    }
    const text: string | undefined = raw.data;
    if (text === undefined || text === '') {
      return { ok: true, status: raw.status, error: '' };
    }
    return { ok: true, status: raw.status, error: '', data: JSON.parse(text) as T };
  }

  /** Raw GET /configs body for the P2 schema form. */
  async getConfigsJson(): Promise<ApiResult<string>> {
    return this.requestText(http.RequestMethod.GET, '/configs');
  }

  /** DELETE /connections/{id} — 204 on success (hub/route/connections.go:20). */
  async closeConnection(id: string): Promise<ApiResult<void>> {
    return this.request<void>(http.RequestMethod.DELETE, `/connections/${encodeURIComponent(id)}`);
  }

  /** DELETE /connections — closes all active connections (204 on success). */
  async closeAllConnections(): Promise<ApiResult<void>> {
    return this.request<void>(http.RequestMethod.DELETE, '/connections');
  }

  /**
   * PATCH /configs with the partial body built by ConfigPatch.buildConfigPatch().
   * The kernel maps it through hub/route/configs.go configSchema and answers 204.
   *
   * Transport: http.RequestMethod.PATCH only exists from API 26 while the app keeps
   * an API 20 floor (the compatibility gate rejects the symbol outright), so the
   * loopback request is written by hand over TCPSocket (API 7+). The bytes are
   * produced by ConfigPatch.buildPatchRequest and pinned by the host test; the
   * whole config-file reload path (safeReloadConfig) stays on the http module.
   */
  async patchConfigs(body: string): Promise<ApiResult<void>> {
    return this.patchJson('/configs', body);
  }

  /** PATCH any controller path over the same hand-written TCPSocket transport. */
  private async patchJson(path: string, body: string): Promise<ApiResult<void>> {
    const tcp = socket.constructTCPSocketInstance();
    try {
      await tcp.connect({
        address: { address: '127.0.0.1', port: this.port },
        timeout: 3000
      });
      const status: number = await this.exchange(tcp,
        buildPatchRequest('127.0.0.1', this.port, path, this.secret, body));
      if (status === 200 || status === 204) {
        return { ok: true, status: status, error: '' };
      }
      return { ok: false, status: status, error: `HTTP ${status}` };
    } catch (err) {
      const message: string = err instanceof Error ? err.message : String(err);
      return { ok: false, status: 0, error: message };
    } finally {
      try {
        await tcp.close();
      } catch (err) {
        // closing a failed socket is best effort; the result already carries the cause
      }
    }
  }

  /**
   * GET /connections, used by the extension-side history sampler. The kernel
   * answers `connections: null` while idle (verified on the device), so callers
   * must treat null as an empty snapshot rather than a malformed response.
   */
  async getConnections(): Promise<ApiResult<KernelConnectionsResponse>> {
    return this.request<KernelConnectionsResponse>(http.RequestMethod.GET, '/connections');
  }

  /** GET /rules: every rule with index/type/payload/proxy and the disable/hit counters. */
  async getRules(): Promise<ApiResult<KernelRules>> {
    return this.request<KernelRules>(http.RequestMethod.GET, '/rules');
  }

  /**
   * PATCH /rules/disable: the body is a map {ruleIndex: disabled} and the kernel
   * answers 204 (hub/route/rules.go:76 disableRules).
   */
  async patchRulesDisabled(body: string): Promise<ApiResult<void>> {
    return this.patchJson('/rules/disable', body);
  }

  /** Sends one request and resolves with the status code of the first response line. */
  private exchange(tcp: socket.TCPSocket, request: string): Promise<number> {
    return new Promise<number>((resolve, reject) => {
      let settled: boolean = false;
      const finish = (status: number): void => {
        if (!settled) {
          settled = true;
          resolve(status);
        }
      };
      const fail = (reason: string): void => {
        if (!settled) {
          settled = true;
          reject(new Error(reason));
        }
      };
      setTimeout(() => fail('controller patch timeout'), 3000);
      tcp.on('error', (err: BusinessError) => fail(err.message));
      tcp.on('message', (info: socket.SocketMessageInfo) => {
        const bytes = new Uint8Array(info.message);
        let head = '';
        for (let i = 0; i < bytes.length && i < 64; i++) {
          head += String.fromCharCode(bytes[i]);
        }
        finish(parseHttpStatus(head.split('\r\n')[0]));
      });
      tcp.send({ data: request }).catch((err: BusinessError) => fail(err.message));
    });
  }

  /**
   * PUT /configs {"path": <absolute path>}: full-configuration reload.
   * The kernel parses the file before it applies anything (configs.go updateConfigs)
   * and answers 400 for a bad file, so a rejected reload leaves the running
   * configuration untouched. ConfigReload writes the candidate and only promotes it
   * after this call returned ok.
   */
  async reloadConfig(path: string): Promise<ApiResult<void>> {
    return this.request<void>(http.RequestMethod.PUT, '/configs', JSON.stringify({ path: path }));
  }

  async getVersion(): Promise<ApiResult<KernelVersion>> {
    return this.request<KernelVersion>(http.RequestMethod.GET, '/version');
  }

  async getConfigs(): Promise<ApiResult<KernelConfigs>> {
    return this.request<KernelConfigs>(http.RequestMethod.GET, '/configs');
  }

  async getProxies(): Promise<ApiResult<KernelProxies>> {
    return this.request<KernelProxies>(http.RequestMethod.GET, '/proxies');
  }

  /**
   * PUT /storage/{key}. The body goes out as the raw string the kernel stores, so a
   * JSON record must be serialized by the caller. Response is 204 in the kernel,
   * which this P0 client therefore treats as "no data".
   */
  async putStorage(key: string, value: string): Promise<ApiResult<void>> {
    return this.request<void>(http.RequestMethod.PUT, `/storage/${key}`, value);
  }

  async getStorage(key: string): Promise<ApiResult<Object>> {
    return this.request<Object>(http.RequestMethod.GET, `/storage/${key}`);
  }

  /**
   * PUT /proxies/{group} with {"name": target}. Selecting a node in a select group
   * goes through here; with profile.store-selected the kernel records the choice in
   * its cache DB under the kernel home, so a restart or a supervisor recovery keeps
   * it (component/profile/cachefile SetSelected, re-applied in hub/executor).
   */
  async selectProxy(group: string, target: string): Promise<ApiResult<void>> {
    return this.request<void>(http.RequestMethod.PUT, `/proxies/${encodeURIComponent(group)}`,
      JSON.stringify({ name: target }));
  }

  /** GET /proxies/{name}: one proxy or group, including the select group's `now`. */
  async getProxy(name: string): Promise<ApiResult<KernelProxyNode>> {
    return this.request<KernelProxyNode>(http.RequestMethod.GET, `/proxies/${encodeURIComponent(name)}`);
  }

  /**
   * GET /proxies/{name}/delay?timeout=…&url=…: measured delay in ms.
   * The kernel answers {"delay": N}, or 504 when the node did not finish within the
   * timeout (hub/route/proxies.go:106 getProxyDelay). The client waits longer than
   * the kernel timeout so the kernel's own answer (200 or 504) is what the page sees.
   */
  async getProxyDelay(name: string, testUrl: string, timeoutMs: number): Promise<ApiResult<ProxyDelay>> {
    const query: string = `?timeout=${timeoutMs}&url=${encodeURIComponent(testUrl)}`;
    return this.request<ProxyDelay>(http.RequestMethod.GET,
      `/proxies/${encodeURIComponent(name)}/delay${query}`, undefined, timeoutMs + 2000);
  }

  /**
   * GET /group/{name}/delay?timeout=…&url=…: every member tested concurrently.
   *
   * The kernel answers a *bare* map of the members that answered, e.g.
   * {"nodeA": 123, "nodeB": 456} — members whose test failed are absent, not 0
   * (outboundgroup/groupbase.go GroupBase.URLTest), and a group where nothing
   * answered is 504. A URLTest/Fallback group may re-select its member during the
   * test (hub/route/groups.go getGroupDelay), so callers re-read `now` afterwards.
   */
  async getGroupDelay(group: string, testUrl: string,
    timeoutMs: number): Promise<ApiResult<Record<string, number>>> {
    const query: string = `?timeout=${timeoutMs}&url=${encodeURIComponent(testUrl)}`;
    return this.request<Record<string, number>>(http.RequestMethod.GET,
      `/group/${encodeURIComponent(group)}/delay${query}`, undefined, timeoutMs + 2000);
  }
}
