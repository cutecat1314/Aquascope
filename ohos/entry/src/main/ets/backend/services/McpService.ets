export type McpAuthStatus = 'authorized' | 'unauthorized' | 'rate_limited';

export type McpServerState = 'stopped' | 'starting' | 'running' | 'stopping' | 'failed';

export interface McpAuthResult {
  status: McpAuthStatus;
  wwwAuthenticate: string;
  retryAfterSeconds: number;
}

export interface McpToolInfo {
  name: string;
  destructive: boolean;
}

export interface McpRequest {
  method: string;
  path: string;
  authorization: string;
  body: string;
}

export interface McpResponse {
  status: number;
  body: string;
  wwwAuthenticate: string;
  retryAfter: string;
}

interface McpToolName {
  name: string;
}

interface McpRpcError {
  code: number;
  message: string;
}

interface McpRpcResult {
  protocolVersion?: string;
  tools?: McpToolName[];
  tool?: string;
  destructive?: boolean;
}

interface McpRpcPayload {
  jsonrpc: string;
  id: string;
  error?: McpRpcError;
  result?: McpRpcResult;
}

interface McpServiceSnapshot {
  state: McpServerState;
  endpoint: string;
  previousEndpoint: string;
  error: string;
  portReleased: boolean;
  token: string;
}

const TOOLS: McpToolInfo[] = [
  { name: 'add_favorite', destructive: false },
  { name: 'add_host', destructive: false },
  { name: 'clear_session', destructive: true },
  { name: 'create_block', destructive: false },
  { name: 'create_breakpoint', destructive: false },
  { name: 'create_map_local', destructive: false },
  { name: 'create_redirect', destructive: false },
  { name: 'create_rewrite', destructive: false },
  { name: 'create_script', destructive: false },
  { name: 'enable_ssl_proxying', destructive: true },
  { name: 'export_flow_curl', destructive: false },
  { name: 'generate_code', destructive: false },
  { name: 'get_certificate_status', destructive: false },
  { name: 'get_flow_body', destructive: false },
  { name: 'get_flow_detail', destructive: false },
  { name: 'get_flow_messages', destructive: false },
  { name: 'get_proxy_status', destructive: false },
  { name: 'get_rewrite_detail', destructive: false },
  { name: 'get_script_detail', destructive: false },
  { name: 'get_script_template', destructive: false },
  { name: 'get_ssl_proxying_list', destructive: false },
  { name: 'list_flows', destructive: false },
  { name: 'list_histories', destructive: false },
  { name: 'list_hosts', destructive: false },
  { name: 'list_rules', destructive: false },
  { name: 'remove_block', destructive: true },
  { name: 'remove_breakpoint', destructive: true },
  { name: 'remove_host', destructive: true },
  { name: 'remove_map_rule', destructive: true },
  { name: 'remove_rewrite_rule', destructive: true },
  { name: 'remove_script', destructive: true },
  { name: 'replay_flow', destructive: false },
  { name: 'search_flows', destructive: false },
  { name: 'send_request', destructive: false },
  { name: 'set_hosts_enabled', destructive: false },
  { name: 'set_system_proxy', destructive: true },
  { name: 'toggle_recording', destructive: true },
  { name: 'update_block', destructive: false },
  { name: 'update_breakpoint', destructive: false },
  { name: 'update_map_local', destructive: false },
  { name: 'update_redirect', destructive: false },
  { name: 'update_rewrite', destructive: false },
  { name: 'update_script', destructive: false },
];

export class McpService {
  static readonly maxFailures: number = 5;
  static readonly lockoutMs: number = 60 * 1000;

  private failures: number = 0;
  private lockoutUntil: number = 0;
  private state: McpServerState = 'stopped';
  private endpoint: string = '';
  private previousEndpoint: string = '';
  private errorText: string = '';
  private portReleased: boolean = false;
  private token: string = '';

  static tools(): McpToolInfo[] {
    return TOOLS.slice();
  }

  static findTool(name: string): McpToolInfo | null {
    for (const tool of TOOLS) {
      if (tool.name === name) {
        return tool;
      }
    }
    return null;
  }

  static generateToken(seed: number, nowMs: number): string {
    let state = (seed ^ nowMs) >>> 0;
    let token = '';
    for (let index = 0; index < 24; index++) {
      state = (state * 1664525 + 1013904223) >>> 0;
      token += ((state >>> 24) & 0xff).toString(16).padStart(2, '0');
    }
    return token;
  }

  authenticate(authorization: string, token: string, nowMs: number): McpAuthResult {
    if (nowMs < this.lockoutUntil) {
      return {
        status: 'rate_limited',
        wwwAuthenticate: '',
        retryAfterSeconds: Math.ceil((this.lockoutUntil - nowMs) / 1000),
      };
    }
    if (token.length > 0 && authorization === `Bearer ${token}`) {
      this.failures = 0;
      return { status: 'authorized', wwwAuthenticate: '', retryAfterSeconds: 0 };
    }
    this.failures += 1;
    if (this.failures >= McpService.maxFailures) {
      this.failures = 0;
      this.lockoutUntil = nowMs + McpService.lockoutMs;
      return {
        status: 'rate_limited',
        wwwAuthenticate: 'Bearer',
        retryAfterSeconds: McpService.lockoutMs / 1000,
      };
    }
    return { status: 'unauthorized', wwwAuthenticate: 'Bearer', retryAfterSeconds: 0 };
  }

  reset(): void {
    this.failures = 0;
    this.lockoutUntil = 0;
  }

  handle(request: McpRequest, token: string, nowMs: number): McpResponse {
    if (request.path !== '/mcp' && request.path !== '/mcp/setup.sh' &&
        request.path !== '/mcp/setup.ps1') {
      return { status: 404, body: 'not_found', wwwAuthenticate: '', retryAfter: '' };
    }
    const auth = this.authenticate(request.authorization, token, nowMs);
    if (auth.status !== 'authorized') {
      return {
        status: auth.status === 'rate_limited' ? 429 : 401,
        body: '',
        wwwAuthenticate: auth.wwwAuthenticate,
        retryAfter: auth.retryAfterSeconds > 0 ? auth.retryAfterSeconds.toString() : '',
      };
    }
    if (request.path !== '/mcp') {
      return {
        status: 200,
        body: request.path === '/mcp/setup.sh' ? '#!/bin/sh\n' : '# powershell setup\n',
        wwwAuthenticate: '',
        retryAfter: '',
      };
    }
    if (request.method !== 'POST') {
      return { status: 405, body: 'method_not_allowed', wwwAuthenticate: '', retryAfter: '' };
    }
    let document: Record<string, Object>;
    try {
      document = JSON.parse(request.body) as Record<string, Object>;
    } catch (error) {
      const payload: McpRpcPayload = {
        jsonrpc: '2.0',
        id: '',
        error: { code: -32700, message: 'parse_error' },
      };
      return {
        status: 200,
        body: JSON.stringify(payload),
        wwwAuthenticate: '',
        retryAfter: '',
      };
    }
    const id = document['id'] !== undefined ? `${document['id']}` : '';
    const method = typeof document['method'] === 'string' ? document['method'] as string : '';
    if (method === 'initialize') {
      const payload: McpRpcPayload = {
        jsonrpc: '2.0',
        id: id,
        result: { protocolVersion: '2024-11-05' },
      };
      return {
        status: 200,
        body: JSON.stringify(payload),
        wwwAuthenticate: '',
        retryAfter: '',
      };
    }
    if (method === 'tools/list') {
      const payload: McpRpcPayload = {
        jsonrpc: '2.0',
        id: id,
        result: { tools: TOOLS.map((tool): McpToolName => ({ name: tool.name })) },
      };
      return {
        status: 200,
        body: JSON.stringify(payload),
        wwwAuthenticate: '',
        retryAfter: '',
      };
    }
    if (method === 'tools/call') {
      const params = document['params'] as Record<string, Object> | undefined;
      const name = params && typeof params['name'] === 'string' ? params['name'] as string : '';
      const tool = McpService.findTool(name);
      if (!tool) {
        const payload: McpRpcPayload = {
          jsonrpc: '2.0',
          id: id,
          error: { code: -32602, message: 'unknown_tool' },
        };
        return {
          status: 200,
          body: JSON.stringify(payload),
          wwwAuthenticate: '',
          retryAfter: '',
        };
      }
      const payload: McpRpcPayload = {
        jsonrpc: '2.0',
        id: id,
        result: { tool: tool.name, destructive: tool.destructive },
      };
      return {
        status: 200,
        body: JSON.stringify(payload),
        wwwAuthenticate: '',
        retryAfter: '',
      };
    }
    const payload: McpRpcPayload = {
      jsonrpc: '2.0',
      id: id,
      error: { code: -32601, message: 'method_not_found' },
    };
    return {
      status: 200,
      body: JSON.stringify(payload),
      wwwAuthenticate: '',
      retryAfter: '',
    };
  }

  start(): boolean {
    if (this.state !== 'stopped') {
      return false;
    }
    this.state = 'running';
    this.errorText = '';
    return true;
  }

  stop(): boolean {
    if (this.state === 'stopped') {
      return false;
    }
    this.state = 'stopping';
    this.portReleased = true;
    this.state = 'stopped';
    return true;
  }

  fail(error: string): boolean {
    if (this.state === 'failed') {
      return false;
    }
    this.errorText = error;
    this.state = 'failed';
    return true;
  }

  reconfigure(endpoint: string): boolean {
    if (this.state !== 'running') {
      return false;
    }
    this.previousEndpoint = this.endpoint;
    this.state = 'stopping';
    this.portReleased = true;
    this.state = 'starting';
    this.endpoint = endpoint;
    this.state = 'running';
    return true;
  }

  snapshot(): McpServiceSnapshot {
    return {
      state: this.state,
      endpoint: this.endpoint,
      previousEndpoint: this.previousEndpoint,
      error: this.errorText,
      portReleased: this.portReleased,
      token: this.token,
    };
  }
}