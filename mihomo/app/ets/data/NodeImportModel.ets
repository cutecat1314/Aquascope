/**
 * Pure-ArkTS helpers for importing single/batch proxy share links (via Go core parseNodes)
 * and Cloudflare WARP registrations (via Go core registerWarp) into complete Clash YAML profiles.
 */

export interface ParsedNodesOutcome {
  ok: boolean;
  proxies: Record<string, Object>[];
  invalid: number;
  error: string;
}

export interface WarpRegisterOutcome {
  ok: boolean;
  proxy: Record<string, Object> | null;
  serverSummary: string;
  error: string;
}

/** Parses Go handleParseNodes(text) JSON response. */
export function parseNodesResponse(raw: string): ParsedNodesOutcome {
  const empty: ParsedNodesOutcome = { ok: false, proxies: [], invalid: 0, error: '解析结果为空' };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const invalid = typeof obj['invalid'] === 'number' ? (obj['invalid'] as number) : 0;
    const rawList = Array.isArray(obj['proxies']) ? (obj['proxies'] as Object[]) : [];
    const proxies: Record<string, Object>[] = [];
    for (let i = 0; i < rawList.length; i++) {
      const item = rawList[i];
      if (item !== null && typeof item === 'object' && !Array.isArray(item)) {
        proxies.push(item as Record<string, Object>);
      }
    }
    if (err.length > 0 || proxies.length === 0) {
      return {
        ok: false,
        proxies: [],
        invalid: invalid,
        error: err.length > 0 ? err : '未识别到有效代理节点'
      };
    }
    return { ok: true, proxies: proxies, invalid: invalid, error: '' };
  } catch (e) {
    return {
      ok: false,
      proxies: [],
      invalid: 0,
      error: e instanceof Error ? e.message : '节点解析 JSON 异常'
    };
  }
}

/** Parses Go toolbox.HandleRegisterWarp() JSON response without leaking credentials. */
export function parseWarpResponse(raw: string): WarpRegisterOutcome {
  const empty: WarpRegisterOutcome = { ok: false, proxy: null, serverSummary: '', error: '注册返回为空' };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const proxyRaw = obj['proxy'];
    if (err.length > 0 || proxyRaw === null || proxyRaw === undefined || typeof proxyRaw !== 'object') {
      return {
        ok: false,
        proxy: null,
        serverSummary: '',
        error: err.length > 0 ? err : 'Cloudflare WARP 注册未返回节点配置'
      };
    }
    const proxy = proxyRaw as Record<string, Object>;
    const server = typeof proxy['server'] === 'string' ? (proxy['server'] as string) : 'engage.cloudflareclient.com';
    const port = typeof proxy['port'] === 'number' ? (proxy['port'] as number) : 2408;
    return {
      ok: true,
      proxy: proxy,
      serverSummary: `${server}:${port}`,
      error: ''
    };
  } catch (e) {
    return {
      ok: false,
      proxy: null,
      serverSummary: '',
      error: e instanceof Error ? e.message : 'WARP 响应解析失败'
    };
  }
}

/**
 * Builds a complete, Mihomo-compatible YAML profile from parsed proxy node objects.
 * Because JSON is valid YAML 1.2, each proxy entry is serialized cleanly as a flow mapping
 * line so nested TLS/reality/ws/wireguard objects stay lossless without hand-rolled YAML formatting.
 */
export function buildProfileYamlFromProxies(
  proxies: Record<string, Object>[],
  testUrl: string = 'https://www.gstatic.com/generate_204'
): string {
  const names: string[] = [];
  const used: Set<string> = new Set<string>(['DIRECT', 'REJECT', 'PROXY', 'AUTO', 'GLOBAL']);
  const proxyLines: string[] = [];

  for (let i = 0; i < proxies.length; i++) {
    const src = proxies[i];
    const keys = Object.keys(src);
    const cloned: Record<string, Object> = {};
    for (let k = 0; k < keys.length; k++) {
      cloned[keys[k]] = src[keys[k]];
    }
    const rawName = typeof cloned['name'] === 'string' ? (cloned['name'] as string).trim() : '';
    let baseName = rawName.length > 0 ? rawName : `Node-${i + 1}`;
    let finalName = baseName;
    let suffix = 2;
    while (used.has(finalName)) {
      finalName = `${baseName}-${suffix}`;
      suffix++;
    }
    used.add(finalName);
    cloned['name'] = finalName;
    names.push(finalName);
    proxyLines.push(`  - ${JSON.stringify(cloned)}`);
  }

  const selectorMembers = names.length > 1
    ? ['AUTO', ...names, 'DIRECT']
    : [...names, 'DIRECT'];
  const quotedSelector = selectorMembers.map((n: string) => `      - ${JSON.stringify(n)}`).join('\n');
  const quotedAuto = names.map((n: string) => `      - ${JSON.stringify(n)}`).join('\n');

  const lines: string[] = [
    'mixed-port: 7890',
    'allow-lan: false',
    'mode: rule',
    'log-level: info',
    'ipv6: true',
    'dns:',
    '  enable: true',
    '  enhanced-mode: fake-ip',
    '  fake-ip-range: 198.18.0.1/16',
    '  nameserver:',
    '    - 223.5.5.5',
    '    - 119.29.29.29',
    'proxies:',
    ...proxyLines,
    'proxy-groups:',
    '  - name: "PROXY"',
    '    type: select',
    '    proxies:',
    quotedSelector
  ];

  if (names.length > 1) {
    lines.push(
      '  - name: "AUTO"',
      '    type: url-test',
      `    url: ${JSON.stringify(testUrl)}`,
      '    interval: 300',
      '    tolerance: 50',
      '    proxies:',
      quotedAuto
    );
  }

  lines.push(
    'rules:',
    '  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve',
    '  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve',
    '  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve',
    '  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve',
    '  - GEOIP,CN,DIRECT',
    '  - MATCH,PROXY'
  );
  return lines.join('\n') + '\n';
}
