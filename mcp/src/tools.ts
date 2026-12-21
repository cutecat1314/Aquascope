/**
 * MCP tool catalogue for Aquascope.
 *
 * Every tool is a thin, validated wrapper over the loopback external-controller.
 * Handlers return plain JSON-serialisable payloads; the MCP layer stringifies
 * and redacts them. Errors carry a self-correcting hint.
 */

import { type ControllerClient } from './controller.ts';
import { redactDeep } from './redact.ts';

export interface ToolResult {
  content: Array<{ type: 'text'; text: string }>;
  isError?: boolean;
}

export interface ToolDefinition {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  handler: (client: ControllerClient, args: Record<string, unknown>) => Promise<unknown>;
  /** Corrective guidance appended to errors raised by the handler. */
  recovery: string;
}

const DELAY_URL = 'https://www.gstatic.com/generate_204';

interface ProxyEntry {
  name?: string;
  type?: string;
  now?: string;
  all?: unknown[];
  alive?: boolean;
  history?: Array<{ time?: string; delay?: number }>;
}

function asRecord(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === 'object' ? (value as Record<string, unknown>) : {};
}

function lastDelay(entry: ProxyEntry): number {
  const history = Array.isArray(entry.history) ? entry.history : [];
  for (let i = history.length - 1; i >= 0; i -= 1) {
    const delay = history[i]?.delay;
    if (typeof delay === 'number') return delay;
  }
  return 0;
}

function fail(message: string, recovery: string): never {
  const err = new Error(`${message}. ${recovery}`) as Error & { recovery: string };
  err.recovery = recovery;
  throw err;
}

function requireString(args: Record<string, unknown>, key: string, recovery: string): string {
  const value = args[key];
  if (typeof value !== 'string' || value.trim().length === 0) {
    fail(`argument "${key}" must be a non-empty string`, recovery);
  }
  return value.trim();
}

function optionalInt(args: Record<string, unknown>, key: string, min: number, max: number, fallback: number): number {
  const value = args[key];
  if (value === undefined || value === null) return fallback;
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    fail(`argument "${key}" must be an integer`, `expected an integer between ${min} and ${max}`);
  }
  if (value < min || value > max) fail(`argument "${key}" must be between ${min} and ${max}`, `re-send ${key} within range`);
  return value;
}

function normalizeDelayUrl(args: Record<string, unknown>): string {
  const value = args.url;
  if (value === undefined || value === null) return DELAY_URL;
  if (typeof value !== 'string' || !/^https?:\/\/[^\s]+$/.test(value.trim())) {
    fail('argument "url" must be an http(s) URL', 'omit "url" to use the default connectivity check URL');
  }
  return value.trim();
}

export const TOOL_DEFINITIONS: ToolDefinition[] = [
  {
    name: 'list_proxies',
    description: '列出代理节点与策略组（含当前选中、存活状态和最近一次延迟）。',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    recovery: 'list_proxies takes no arguments; call it as-is to inspect proxy names before select_proxy.',
    async handler(client) {
      const raw = asRecord(await client.getProxies());
      const proxies = asRecord(raw.proxies);
      const groups: unknown[] = [];
      const nodes: unknown[] = [];
      const memberNames = new Set<string>();
      for (const value of Object.values(proxies)) {
        const entry = asRecord(value) as ProxyEntry;
        if (Array.isArray(entry.all)) for (const member of entry.all) memberNames.add(String(member));
      }
      for (const [name, value] of Object.entries(proxies)) {
        const entry = asRecord(value) as ProxyEntry;
        const members = Array.isArray(entry.all) ? entry.all.map(String) : [];
        if (members.length > 0) {
          groups.push({
            name,
            type: entry.type ?? 'unknown',
            now: entry.now ?? '',
            members: members.map((member) => {
              const child = asRecord(proxies[member]) as ProxyEntry;
              return { name: member, type: child.type ?? 'unknown', alive: child.alive !== false, lastDelay: lastDelay(child) };
            })
          });
        } else if (!memberNames.has(name)) {
          nodes.push({ name, type: entry.type ?? 'unknown', alive: entry.alive !== false, lastDelay: lastDelay(entry) });
        }
      }
      return { groups, nodes };
    }
  },
  {
    name: 'get_version',
    description: '返回内核版本与 MCP 服务版本。',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    recovery: 'get_version takes no arguments.',
    async handler(client) {
      const version = await client.getVersion();
      return { kernel: version.version, mcp: 'aquascope-mcp/0.1.0' };
    }
  },
  {
    name: 'get_recent_connections',
    description: '返回最近的连接记录（按开始时间倒序），用于总结流量与异常线索。',
    inputSchema: {
      type: 'object',
      properties: {
        limit: { type: 'integer', minimum: 1, maximum: 200, description: '返回条数，默认 20' },
        since: { type: 'integer', description: '只返回重试之间不早于该毫秒时间戳的记录' }
      },
      additionalProperties: false
    },
    recovery: 'use limit<=200 and an optional millisecond "since" timestamp.',
    async handler(client, args) {
      const limit = optionalInt(args, 'limit', 1, 200, 20);
      const since = args.since === undefined ? 0 : optionalInt(args, 'since', 0, Number.MAX_SAFE_INTEGER, 0);
      const raw = await client.getConnections();
      const list = Array.isArray(raw.connections) ? (raw.connections as Array<Record<string, unknown>>) : [];
      const filtered = list
        .map((entry) => {
          const metadata = asRecord(entry.metadata);
          return {
            id: entry.id,
            start: entry.start,
            host: metadata.host ?? metadata.destinationIP ?? '',
            network: metadata.network ?? '',
            type: metadata.type ?? '',
            rule: entry.rule ?? '',
            rulePayload: entry.rulePayload ?? '',
            chains: entry.chains ?? [],
            upload: entry.upload ?? 0,
            download: entry.download ?? 0,
            source: `${String(metadata.sourceIP ?? '')}:${String(metadata.sourcePort ?? '')}`,
            destination: `${String(metadata.destinationIP ?? '')}:${String(metadata.destinationPort ?? '')}`,
            processPath: metadata.processPath ?? ''
          };
        })
        .filter((entry) => typeof entry.start === 'string' && Date.parse(entry.start) >= since)
        .sort((a, b) => Date.parse(String(b.start)) - Date.parse(String(a.start)))
        .slice(0, limit);
      return { total: list.length, returned: filtered.length, connections: filtered };
    }
  },
  {
    name: 'get_traffic',
    description: '返回累计上下行流量、内存占用与当前连接数。',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    recovery: 'get_traffic takes no arguments.',
    async handler(client) {
      const raw = await client.getConnections();
      const list = Array.isArray(raw.connections) ? raw.connections : [];
      return {
        uploadTotal: raw.uploadTotal ?? 0,
        downloadTotal: raw.downloadTotal ?? 0,
        memory: raw.memory ?? 0,
        connections: list.length
      };
    }
  },
  {
    name: 'select_proxy',
    description: '在策略组内切换到指定节点，并回读确认内核已生效。',
    inputSchema: {
      type: 'object',
      properties: {
        group: { type: 'string', description: '策略组名' },
        name: { type: 'string', description: '组内节点名' }
      },
      required: ['group', 'name'],
      additionalProperties: false
    },
    recovery: 'call list_proxies first; use the group name and one of its member names exactly as returned.',
    async handler(client, args) {
      const group = requireString(args, 'group', 'call list_proxies to get a group name');
      const name = requireString(args, 'name', 'call list_proxies to list member names of the group');
      const before = asRecord((await client.getProxies()).proxies);
      const entry = asRecord(before[group]) as ProxyEntry;
      const members = Array.isArray(entry.all) ? entry.all.map(String) : [];
      if (members.length === 0) {
        fail(`group "${group}" does not exist or is not a selector group`, 'call list_proxies and pick a name from its "groups" list');
      }
      if (!members.includes(name)) {
        fail(`proxy "${name}" is not a member of group "${group}"`, `valid members: ${members.join(', ')}`);
      }
      await client.selectProxy(group, name);
      const after = asRecord((await client.getProxies()).proxies);
      const now = (asRecord(after[group]) as ProxyEntry).now;
      if (now !== name) {
        fail(`group "${group}" still points at "${String(now ?? '')}" after the switch`, 'retry once; if it persists the controller rejected the selection');
      }
      return { group, name, applied: true };
    }
  },
  {
    name: 'test_delay',
    description: '测试单个节点延迟（默认连通性检查 URL）。',
    inputSchema: {
      type: 'object',
      properties: {
        name: { type: 'string', description: '节点名' },
        url: { type: 'string', description: '可选 http(s) 检查地址' },
        timeoutMs: { type: 'integer', minimum: 1000, maximum: 30000, description: '超时毫秒，默认 5000' }
      },
      required: ['name'],
      additionalProperties: false
    },
    recovery: 'use a proxy name from list_proxies; omit "url" to use the default 204 check.',
    async handler(client, args) {
      const name = requireString(args, 'name', 'call list_proxies to get a proxy name');
      const url = normalizeDelayUrl(args);
      const timeout = optionalInt(args, 'timeoutMs', 1000, 30000, 5000);
      const result = await client.testDelay(name, url, timeout);
      return { name, delay: result.delay, healthy: result.delay > 0 && result.delay < timeout };
    }
  },
  {
    name: 'test_group_delay',
    description: '并发测试策略组内全部节点的延迟。',
    inputSchema: {
      type: 'object',
      properties: {
        group: { type: 'string', description: '策略组名' },
        url: { type: 'string', description: '可选 http(s) 检查地址' },
        timeoutMs: { type: 'integer', minimum: 1000, maximum: 30000, description: '超时毫秒，默认 5000' }
      },
      required: ['group'],
      additionalProperties: false
    },
    recovery: 'use a group name from list_proxies (entries with members).',
    async handler(client, args) {
      const group = requireString(args, 'group', 'call list_proxies to get a group name');
      const url = normalizeDelayUrl(args);
      const timeout = optionalInt(args, 'timeoutMs', 1000, 30000, 5000);
      const raw = asRecord(await client.testGroupDelay(group, url, timeout));
      const results = Object.entries(raw).map(([name, delay]) => ({
        name,
        delay: typeof delay === 'number' ? delay : 0,
        healthy: typeof delay === 'number' && delay > 0 && delay < timeout
      }));
      results.sort((a, b) => a.delay - b.delay);
      return { group, results };
    }
  },
  {
    name: 'update_subscription',
    description: '触发指定订阅（provider）更新，不修改内核配置。',
    inputSchema: {
      type: 'object',
      properties: { name: { type: 'string', description: '订阅 provider 名' } },
      required: ['name'],
      additionalProperties: false
    },
    recovery: 'use the provider name shown in the subscription section; call list_proxies if unsure.',
    async handler(client, args) {
      const name = requireString(args, 'name', 'pass the subscription provider name');
      await client.updateSubscription(name);
      return { name, updated: true };
    }
  },
  {
    name: 'get_rules',
    description: '返回当前内核生效的路由规则列表（支持按关键字过滤和条数上限）。',
    inputSchema: {
      type: 'object',
      properties: {
        query: { type: 'string', description: '可选过滤关键字（匹配规则类型/载荷/策略）' },
        limit: { type: 'integer', minimum: 1, maximum: 500, description: '返回条数上限，默认 100' }
      },
      additionalProperties: false
    },
    recovery: 'use limit<=500 and an optional string "query".',
    async handler(client, args) {
      const limit = optionalInt(args, 'limit', 1, 500, 100);
      const q = typeof args.query === 'string' ? args.query.trim().toLowerCase() : '';
      const raw = await client.getRules();
      const all = Array.isArray(raw.rules) ? (raw.rules as Array<Record<string, unknown>>) : [];
      const filtered = q.length === 0
        ? all
        : all.filter((r) => `${String(r.type ?? '')} ${String(r.payload ?? '')} ${String(r.proxy ?? '')}`.toLowerCase().includes(q));
      return { total: all.length, returned: Math.min(filtered.length, limit), rules: filtered.slice(0, limit) };
    }
  },
  {
    name: 'close_connection',
    description: '强制断开指定 ID 的活跃连接。',
    inputSchema: {
      type: 'object',
      properties: { id: { type: 'string', description: '活跃连接 ID（来自 get_recent_connections）' } },
      required: ['id'],
      additionalProperties: false
    },
    recovery: 'call get_recent_connections first to obtain a live connection id.',
    async handler(client, args) {
      const id = requireString(args, 'id', 'call get_recent_connections to get a connection id');
      await client.closeConnection(id);
      return { id, closed: true };
    }
  },
  {
    name: 'get_configs',
    description: '返回当前内核运行模式、端口与日志级别等只读配置摘要（已脱敏）。',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    recovery: 'get_configs takes no arguments.',
    async handler(client) {
      return await client.getConfigs();
    }
  },
  {
    name: 'mitm_status',
    description: '返回 MITM 解密代理运行状态、记录数、加载的钩子与上游链（需转发 8898 端口）。',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    recovery: 'ensure MITM is enabled and forward port 8898 (hdc fport tcp:8898 tcp:8898) or set AQUASCOPE_MITM_ADMIN_URL.',
    async handler(client) {
      return await client.getMitmStatus();
    }
  },
  {
    name: 'mitm_list_requests',
    description: '列出最近的 MITM 抓包记录（已脱敏，支持按 host/method/status/errorsOnly 筛选）。',
    inputSchema: {
      type: 'object',
      properties: {
        limit: { type: 'integer', minimum: 1, maximum: 200, description: '返回条数，默认 30' },
        host: { type: 'string', description: '按主机名子串筛选' },
        method: { type: 'string', description: '按 HTTP 方法筛选（GET/POST 等）' },
        status: { type: 'integer', minimum: 100, maximum: 599, description: '按状态码筛选' },
        errorsOnly: { type: 'boolean', description: '仅返回失败或 >=400 的记录' }
      },
      additionalProperties: false
    },
    recovery: 'ensure MITM is running and port 8898 is forwarded; check filter argument types.',
    async handler(client, args) {
      const limit = optionalInt(args, 'limit', 1, 200, 30);
      const query: Record<string, string> = { limit: String(limit) };
      if (typeof args.host === 'string' && args.host.trim().length > 0) query.host = args.host.trim();
      if (typeof args.method === 'string' && args.method.trim().length > 0) query.method = args.method.trim().toUpperCase();
      if (args.status !== undefined) query.status = String(optionalInt(args, 'status', 100, 599, 200));
      if (args.errorsOnly === true) query.errorsOnly = '1';
      return await client.listMitmRecords(query);
    }
  },
  {
    name: 'mitm_get_request_detail',
    description: '查看单条 MITM 抓包记录的脱敏请求/响应头、阶段耗时与解码后的正文预览。',
    inputSchema: {
      type: 'object',
      properties: { id: { type: 'string', description: '抓包记录 ID（来自 mitm_list_requests）' } },
      required: ['id'],
      additionalProperties: false
    },
    recovery: 'call mitm_list_requests first to get a valid record id.',
    async handler(client, args) {
      const id = requireString(args, 'id', 'call mitm_list_requests to get a record id');
      return await client.getMitmRecordDetail(id);
    }
  }
];

export function findTool(name: string): ToolDefinition | undefined {
  return TOOL_DEFINITIONS.find((tool) => tool.name === name);
}

export function serializeForMcp(payload: unknown): string {
  return JSON.stringify(redactDeep(payload), null, 2);
}

/**
 * Origin policy for a future Streamable HTTP transport: only the configured
 * trusted origins are accepted; everything else must get 403.
 */
export function originAllowed(origin: string | undefined, allowed: string[]): boolean {
  return typeof origin === 'string' && allowed.includes(origin);
}
