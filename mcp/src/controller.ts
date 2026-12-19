/**
 * REST client for the mihomo external-controller.
 *
 * Security rules enforced here (task book section 4):
 * - the controller is only reachable over loopback; any other host is rejected;
 * - the secret is mandatory and only ever sent as an Authorization header;
 * - no secret is included in thrown errors or returned payloads.
 */

export interface ControllerConfig {
  baseUrl: string;
  secret: string;
  timeoutMs?: number;
  fetchImpl?: typeof fetch;
}

export interface ControllerError extends Error {
  status: number;
  hint: string;
}

const LOOPBACK_HOSTS = new Set(['127.0.0.1', 'localhost', '[::1]', '::1']);

export function normalizeBaseUrl(input: string): string {
  const value = (input ?? '').trim().replace(/\/+$/, '');
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error(`controller url is not a valid URL: ${value || '(empty)'}`);
  }
  if (url.protocol !== 'http:') {
    throw new Error(`controller url must use http:// (got ${url.protocol})`);
  }
  const host = url.hostname.toLowerCase();
  if (!LOOPBACK_HOSTS.has(host) && !LOOPBACK_HOSTS.has(url.host)) {
    throw new Error(`controller url must point at loopback (127.0.0.1/localhost), got ${url.host}`);
  }
  if (url.pathname !== '/' && url.pathname !== '') {
    throw new Error('controller url must not contain a path; use the host:port only');
  }
  return `${url.protocol}//${url.host}`;
}

function errorOf(status: number, body: string): ControllerError {
  let detail = body;
  try {
    const parsed = JSON.parse(body) as { message?: unknown };
    if (typeof parsed.message === 'string' && parsed.message.length > 0) detail = parsed.message;
  } catch {
    /* body is plain text */
  }
  const hint = status === 401 || status === 403
    ? 'the controller secret is missing or rejected; re-check the secret in Aquascope settings'
    : status === 404
      ? 'the requested controller endpoint or proxy/group name does not exist; call list_proxies to see valid names'
      : status === 400
        ? 'the controller rejected the request payload; check the arguments'
        : 'the controller returned an unexpected error; check that the VPN core is running';
  const err = new Error(`controller ${status}: ${detail.slice(0, 300)}`) as ControllerError;
  err.status = status;
  err.hint = hint;
  return err;
}

export class ControllerClient {
  private readonly baseUrl: string;
  private readonly secret: string;
  private readonly timeoutMs: number;
  private readonly fetchImpl: typeof fetch;

  constructor(config: ControllerConfig) {
    this.baseUrl = normalizeBaseUrl(config.baseUrl);
    this.secret = (config.secret ?? '').trim();
    if (this.secret.length === 0) {
      throw new Error('controller secret is empty; configure the secret in Aquascope settings first');
    }
    this.timeoutMs = Math.min(Math.max(config.timeoutMs ?? 15000, 1000), 60000);
    this.fetchImpl = config.fetchImpl ?? fetch;
  }

  private async request(method: string, path: string, query: Record<string, string> = {}, body?: unknown): Promise<unknown> {
    const params = new URLSearchParams();
    for (const [key, value] of Object.entries(query)) params.set(key, value);
    const suffix = params.toString().length > 0 ? `?${params.toString()}` : '';
    const response = await this.fetchImpl(`${this.baseUrl}${path}${suffix}`, {
      method,
      headers: {
        Authorization: `Bearer ${this.secret}`,
        Accept: 'application/json',
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' })
      },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(this.timeoutMs)
    });
    const text = await response.text();
    if (!response.ok) throw errorOf(response.status, text);
    if (text.length === 0) return null;
    try {
      return JSON.parse(text) as unknown;
    } catch {
      throw new Error(`controller returned non-JSON payload for ${method} ${path}`);
    }
  }

  async getVersion(): Promise<{ version: string }> {
    const raw = (await this.request('GET', '/version')) as { version?: unknown };
    return { version: typeof raw.version === 'string' ? raw.version : 'unknown' };
  }

  async getProxies(): Promise<{ proxies: unknown }> {
    return (await this.request('GET', '/proxies')) as { proxies: unknown };
  }

  async getConnections(): Promise<Record<string, unknown>> {
    return (await this.request('GET', '/connections')) as Record<string, unknown>;
  }

  async selectProxy(group: string, name: string): Promise<void> {
    await this.request('PUT', `/proxies/${encodeURIComponent(group)}`, {}, { name });
  }

  async testDelay(name: string, url: string, timeoutMs: number): Promise<{ delay: number }> {
    const raw = (await this.request('GET', `/proxies/${encodeURIComponent(name)}/delay`, {
      url,
      timeout: String(timeoutMs)
    })) as { delay?: unknown };
    return { delay: typeof raw.delay === 'number' ? raw.delay : 0 };
  }

  async testGroupDelay(group: string, url: string, timeoutMs: number): Promise<Record<string, unknown>> {
    return (await this.request('GET', `/group/${encodeURIComponent(group)}/delay`, {
      url,
      timeout: String(timeoutMs)
    })) as Record<string, unknown>;
  }

  async updateSubscription(name: string): Promise<void> {
    await this.request('PUT', `/providers/proxies/${encodeURIComponent(name)}`);
  }
}
