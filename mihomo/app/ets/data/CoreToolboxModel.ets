/**
 * Pure-ArkTS request builders and response parsers for Go core diagnostic tools:
 *  - dnsQuery (domain + record type + follow/system mode)
 *  - routeTrace (domain/IP + tcp/udp + port -> matched rule + outbound chain)
 *  - getMemory / forceGc / flushFakeIP / flushDnsCache
 */

export interface DnsAnswerRow {
  type: string;
  data: string;
  ttl: number;
}

export interface DnsQuerySummary {
  ok: boolean;
  domain: string;
  recordType: string;
  rcode: string;
  route: string;
  outbound: string;
  elapsedMs: number;
  answers: DnsAnswerRow[];
  hosts: string[];
  error: string;
}

export interface RouteTraceSummary {
  ok: boolean;
  host: string;
  mode: string;
  matchedRule: string;
  matchedAdapter: string;
  chainText: string;
  resolvedIps: string[];
  checked: number;
  total: number;
  elapsedMs: number;
  error: string;
}

export function buildDnsQueryRequest(domain: string, recordType: string = 'A', mode: string = 'follow'): string {
  const cleanDomain = domain.trim();
  const cleanType = recordType.trim().toUpperCase();
  const cleanMode = mode === 'system' ? 'system' : 'follow';
  return JSON.stringify({
    domain: cleanDomain,
    type: cleanType.length > 0 ? cleanType : 'A',
    mode: cleanMode,
    server: ''
  });
}

export function parseDnsQueryResult(raw: string): DnsQuerySummary {
  const empty: DnsQuerySummary = {
    ok: false,
    domain: '',
    recordType: 'A',
    rcode: '',
    route: '',
    outbound: '',
    elapsedMs: 0,
    answers: [],
    hosts: [],
    error: '解析结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const answersRaw = Array.isArray(obj['answers']) ? (obj['answers'] as Object[]) : [];
    const answers: DnsAnswerRow[] = [];
    for (let i = 0; i < answersRaw.length; i++) {
      const a = answersRaw[i] as Record<string, Object>;
      if (a !== null && typeof a === 'object') {
        answers.push({
          type: typeof a['type'] === 'string' ? (a['type'] as string) : '',
          data: typeof a['data'] === 'string' ? (a['data'] as string) : '',
          ttl: typeof a['ttl'] === 'number' ? (a['ttl'] as number) : 0
        });
      }
    }
    const hostsRaw = Array.isArray(obj['hosts']) ? (obj['hosts'] as Object[]) : [];
    const hosts: string[] = [];
    for (let i = 0; i < hostsRaw.length; i++) {
      if (typeof hostsRaw[i] === 'string') {
        hosts.push(hostsRaw[i] as string);
      }
    }
    return {
      ok: err.length === 0,
      domain: typeof obj['domain'] === 'string' ? (obj['domain'] as string) : '',
      recordType: typeof obj['type'] === 'string' ? (obj['type'] as string) : 'A',
      rcode: typeof obj['rcode'] === 'string' ? (obj['rcode'] as string) : '',
      route: typeof obj['route'] === 'string' ? (obj['route'] as string) : '',
      outbound: typeof obj['outbound'] === 'string' ? (obj['outbound'] as string) : '',
      elapsedMs: typeof obj['elapsed'] === 'number' ? Math.round((obj['elapsed'] as number) * 10) / 10 : 0,
      answers: answers,
      hosts: hosts,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'JSON 解析失败';
    return empty;
  }
}

export function buildRouteTraceRequest(target: string, network: string = 'tcp', port: number = 443): string {
  const validPort = Number.isInteger(port) && port >= 1 && port <= 65535 ? port : 443;
  return JSON.stringify({
    target: target.trim(),
    network: network === 'udp' ? 'udp' : 'tcp',
    port: validPort
  });
}

export function parseRouteTraceResult(raw: string): RouteTraceSummary {
  const empty: RouteTraceSummary = {
    ok: false,
    host: '',
    mode: '',
    matchedRule: '',
    matchedAdapter: '',
    chainText: '',
    resolvedIps: [],
    checked: 0,
    total: 0,
    elapsedMs: 0,
    error: '追踪结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const matched = obj['matched'] as Record<string, Object> | undefined;
    let matchedRule = '';
    let matchedAdapter = '';
    if (matched !== undefined && matched !== null && typeof matched === 'object') {
      const rType = typeof matched['type'] === 'string' ? (matched['type'] as string) : '';
      const rPayload = typeof matched['payload'] === 'string' ? (matched['payload'] as string) : '';
      const rIndex = typeof matched['index'] === 'number' ? (matched['index'] as number) : -1;
      matchedAdapter = typeof matched['adapter'] === 'string' ? (matched['adapter'] as string) : '';
      const prefix = rIndex >= 0 ? `#${rIndex} ` : '';
      matchedRule = rPayload.length > 0 ? `${prefix}${rType}(${rPayload})` : `${prefix}${rType}`;
    }
    const chainsRaw = Array.isArray(obj['chains']) ? (obj['chains'] as Object[]) : [];
    const chainNames: string[] = [];
    for (let i = 0; i < chainsRaw.length; i++) {
      const c = chainsRaw[i] as Record<string, Object>;
      if (c !== null && typeof c === 'object' && typeof c['name'] === 'string') {
        chainNames.push(c['name'] as string);
      }
    }
    const ipsRaw = Array.isArray(obj['resolved-ips']) ? (obj['resolved-ips'] as Object[]) : [];
    const resolvedIps: string[] = [];
    for (let i = 0; i < ipsRaw.length; i++) {
      if (typeof ipsRaw[i] === 'string') {
        resolvedIps.push(ipsRaw[i] as string);
      }
    }
    return {
      ok: err.length === 0,
      host: typeof obj['host'] === 'string' ? (obj['host'] as string) : '',
      mode: typeof obj['mode'] === 'string' ? (obj['mode'] as string) : '',
      matchedRule: matchedRule,
      matchedAdapter: matchedAdapter,
      chainText: chainNames.join(' → '),
      resolvedIps: resolvedIps,
      checked: typeof obj['checked'] === 'number' ? (obj['checked'] as number) : 0,
      total: typeof obj['total'] === 'number' ? (obj['total'] as number) : 0,
      elapsedMs: typeof obj['match-time'] === 'number' ? Math.round((obj['match-time'] as number) * 10) / 10 : 0,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'JSON 解析失败';
    return empty;
  }
}

export interface DnsTraceSummary {
  ok: boolean;
  domain: string;
  enhancedMode: string;
  route: string;
  stage: string;
  policyMatch: string;
  fakeIp: string;
  ips: string[];
  rule: string;
  chainText: string;
  elapsedMs: number;
  error: string;
}

export interface MrsMatchRow {
  kind: string;
  name: string;
  file: string;
  count: number;
  via: string;
  referenced: boolean;
}

export interface MrsLookupSummary {
  ok: boolean;
  target: string;
  ips: string[];
  matches: MrsMatchRow[];
  elapsedMs: number;
  error: string;
}

export function buildDnsTraceRequest(domain: string): string {
  return JSON.stringify({ domain: domain.trim() });
}

export function parseDnsTraceResult(raw: string): DnsTraceSummary {
  const empty: DnsTraceSummary = {
    ok: false,
    domain: '',
    enhancedMode: '',
    route: '',
    stage: '',
    policyMatch: '',
    fakeIp: '',
    ips: [],
    rule: '',
    chainText: '',
    elapsedMs: 0,
    error: 'DNS 追踪结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const ipsRaw = Array.isArray(obj['ips']) ? (obj['ips'] as Object[]) : [];
    const ips: string[] = [];
    for (let i = 0; i < ipsRaw.length; i++) {
      if (typeof ipsRaw[i] === 'string') {
        ips.push(ipsRaw[i] as string);
      }
    }
    const chainsRaw = Array.isArray(obj['chains']) ? (obj['chains'] as Object[]) : [];
    const chains: string[] = [];
    for (let i = 0; i < chainsRaw.length; i++) {
      const c = chainsRaw[i] as Record<string, Object>;
      if (c !== null && typeof c === 'object' && typeof c['name'] === 'string') {
        chains.push(c['name'] as string);
      }
    }
    return {
      ok: err.length === 0,
      domain: typeof obj['domain'] === 'string' ? (obj['domain'] as string) : '',
      enhancedMode: typeof obj['enhanced-mode'] === 'string' ? (obj['enhanced-mode'] as string) : '',
      route: typeof obj['route'] === 'string' ? (obj['route'] as string) : '',
      stage: typeof obj['stage'] === 'string' ? (obj['stage'] as string) : '',
      policyMatch: typeof obj['policy-match'] === 'string' ? (obj['policy-match'] as string) : '',
      fakeIp: typeof obj['fake-ip'] === 'string' ? (obj['fake-ip'] as string) : '',
      ips: ips,
      rule: typeof obj['rule'] === 'string' ? (obj['rule'] as string) : '',
      chainText: chains.join(' → '),
      elapsedMs: typeof obj['elapsed'] === 'number' ? Math.round((obj['elapsed'] as number) * 10) / 10 : 0,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'JSON 解析失败';
    return empty;
  }
}

export function buildMrsLookupRequest(target: string, resolve: boolean = true): string {
  return JSON.stringify({ target: target.trim(), resolve: resolve });
}

export function parseMrsLookupResult(raw: string): MrsLookupSummary {
  const empty: MrsLookupSummary = {
    ok: false,
    target: '',
    ips: [],
    matches: [],
    elapsedMs: 0,
    error: 'MRS 查询结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const ipsRaw = Array.isArray(obj['ips']) ? (obj['ips'] as Object[]) : [];
    const ips: string[] = [];
    for (let i = 0; i < ipsRaw.length; i++) {
      if (typeof ipsRaw[i] === 'string') {
        ips.push(ipsRaw[i] as string);
      }
    }
    const matchesRaw = Array.isArray(obj['matches']) ? (obj['matches'] as Object[]) : [];
    const matches: MrsMatchRow[] = [];
    for (let i = 0; i < matchesRaw.length; i++) {
      const m = matchesRaw[i] as Record<string, Object>;
      if (m !== null && typeof m === 'object') {
        matches.push({
          kind: typeof m['kind'] === 'string' ? (m['kind'] as string) : '',
          name: typeof m['name'] === 'string' ? (m['name'] as string) : '',
          file: typeof m['file'] === 'string' ? (m['file'] as string) : '',
          count: typeof m['count'] === 'number' ? (m['count'] as number) : 0,
          via: typeof m['via'] === 'string' ? (m['via'] as string) : '',
          referenced: m['referenced'] === true
        });
      }
    }
    return {
      ok: err.length === 0,
      target: typeof obj['target'] === 'string' ? (obj['target'] as string) : '',
      ips: ips,
      matches: matches,
      elapsedMs: typeof obj['elapsed'] === 'number' ? Math.round((obj['elapsed'] as number) * 10) / 10 : 0,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'JSON 解析失败';
    return empty;
  }
}

export function formatCoreMemoryBytes(raw: string): string {
  const bytes = Number.parseInt(raw.trim(), 10);
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '-';
  }
  if (bytes >= 1024 * 1024) {
    return `${(bytes / (1024 * 1024)).toFixed(1)} MiB`;
  }
  if (bytes >= 1024) {
    return `${(bytes / 1024).toFixed(1)} KiB`;
  }
  return `${bytes} B`;
}

export interface CoreStatusSummary {
  ok: boolean;
  physicalBytes: number;
  inUseBytes: number;
  reclaimableBytes: number;
  goroutines: number;
  heapObjects: number;
  rules: number;
  proxies: number;
  proxyGroups: number;
  ruleProviders: number;
  proxyProviders: number;
  geodataUse: string;
}

export function parseCoreStatusJson(raw: string): CoreStatusSummary {
  const empty: CoreStatusSummary = {
    ok: false,
    physicalBytes: 0,
    inUseBytes: 0,
    reclaimableBytes: 0,
    goroutines: 0,
    heapObjects: 0,
    rules: 0,
    proxies: 0,
    proxyGroups: 0,
    ruleProviders: 0,
    proxyProviders: 0,
    geodataUse: 'None'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    return {
      ok: true,
      physicalBytes: typeof obj['physical'] === 'number' ? (obj['physical'] as number) : 0,
      inUseBytes: typeof obj['in-use'] === 'number' ? (obj['in-use'] as number) : 0,
      reclaimableBytes: typeof obj['reclaimable'] === 'number' ? (obj['reclaimable'] as number) : 0,
      goroutines: typeof obj['goroutines'] === 'number' ? (obj['goroutines'] as number) : 0,
      heapObjects: typeof obj['heap-objects'] === 'number' ? (obj['heap-objects'] as number) : 0,
      rules: typeof obj['rules'] === 'number' ? (obj['rules'] as number) : 0,
      proxies: typeof obj['proxies'] === 'number' ? (obj['proxies'] as number) : 0,
      proxyGroups: typeof obj['proxy-groups'] === 'number' ? (obj['proxy-groups'] as number) : 0,
      ruleProviders: typeof obj['rule-providers'] === 'number' ? (obj['rule-providers'] as number) : 0,
      proxyProviders: typeof obj['proxy-providers'] === 'number' ? (obj['proxy-providers'] as number) : 0,
      geodataUse: typeof obj['geodata-use'] === 'string' ? (obj['geodata-use'] as string) : 'None'
    };
  } catch (_) {
    return empty;
  }
}

export interface StunTestSummary {
  ok: boolean;
  server: string;
  natType: string;
  mapping: string;
  filtering: string;
  externalAddress: string;
  outboundChain: string;
  latencyMs: number;
  jitterMs: number;
  packetLossPct: number;
  error: string;
}

export function buildStunTestRequest(server: string = 'stun.cloudflare.com:3478', proxy: string = ''): string {
  return JSON.stringify({ server: server.trim(), proxy: proxy.trim() });
}

export function parseStunTestResult(raw: string): StunTestSummary {
  const empty: StunTestSummary = {
    ok: false,
    server: '',
    natType: 'unknown',
    mapping: '',
    filtering: '',
    externalAddress: '',
    outboundChain: '',
    latencyMs: -1,
    jitterMs: 0,
    packetLossPct: -1,
    error: 'STUN 测试结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const extIp = typeof obj['external-ip'] === 'string' ? (obj['external-ip'] as string) : '';
    const extPort = typeof obj['external-port'] === 'number' ? (obj['external-port'] as number) : 0;
    const outboundObj = obj['outbound'] as Record<string, Object> | undefined;
    let chain = '';
    if (outboundObj !== undefined && outboundObj !== null && Array.isArray(outboundObj['chains'])) {
      const arr = outboundObj['chains'] as Object[];
      const names: string[] = [];
      for (let i = 0; i < arr.length; i++) {
        if (typeof arr[i] === 'string') {
          names.push(arr[i] as string);
        }
      }
      chain = names.join(' → ');
    }
    const lossRaw = typeof obj['packet-loss'] === 'number' ? (obj['packet-loss'] as number) : -1;
    const latRaw = typeof obj['latency'] === 'number' ? (obj['latency'] as number) : -1;
    const jitRaw = typeof obj['jitter'] === 'number' ? (obj['jitter'] as number) : 0;
    return {
      ok: err.length === 0,
      server: typeof obj['server'] === 'string' ? (obj['server'] as string) : '',
      natType: typeof obj['nat-type'] === 'string' ? (obj['nat-type'] as string) : 'unknown',
      mapping: typeof obj['mapping'] === 'string' ? (obj['mapping'] as string) : '',
      filtering: typeof obj['filtering'] === 'string' ? (obj['filtering'] as string) : '',
      externalAddress: extIp.length > 0 ? (extPort > 0 ? `${extIp}:${extPort}` : extIp) : '',
      outboundChain: chain,
      latencyMs: latRaw >= 0 ? Math.round(latRaw * 10) / 10 : -1,
      jitterMs: Math.round(jitRaw * 10) / 10,
      packetLossPct: lossRaw >= 0 ? Math.round(lossRaw * 1000) / 10 : -1,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'STUN JSON 解析失败';
    return empty;
  }
}

export interface LocalPingSummary {
  ok: boolean;
  target: string;
  address: string;
  protocol: string;
  port: number;
  sent: number;
  received: number;
  lossPct: number;
  minMs: number;
  avgMs: number;
  maxMs: number;
  error: string;
}

export function buildLocalPingRequest(
  target: string,
  protocol: string = 'tcp',
  port: number = 443,
  count: number = 4
): string {
  const proto = protocol === 'udp' || protocol === 'icmp' ? protocol : 'tcp';
  const validPort = Number.isInteger(port) && port >= 1 && port <= 65535 ? port : (proto === 'udp' ? 53 : 443);
  const validCount = Number.isInteger(count) && count >= 1 && count <= 20 ? count : 4;
  return JSON.stringify({
    target: target.trim(),
    protocol: proto,
    port: proto === 'icmp' ? 0 : validPort,
    count: validCount,
    interval: 300,
    size: 32
  });
}

export function parseLocalPingResult(raw: string): LocalPingSummary {
  const empty: LocalPingSummary = {
    ok: false,
    target: '',
    address: '',
    protocol: 'tcp',
    port: 0,
    sent: 0,
    received: 0,
    lossPct: 100,
    minMs: 0,
    avgMs: 0,
    maxMs: 0,
    error: 'Ping 结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const repliesRaw = Array.isArray(obj['replies']) ? (obj['replies'] as Object[]) : [];
    const sent = typeof obj['sent'] === 'number' ? (obj['sent'] as number) : repliesRaw.length;
    let received = 0;
    let minMs = Number.MAX_SAFE_INTEGER;
    let maxMs = 0;
    let sumMs = 0;
    for (let i = 0; i < repliesRaw.length; i++) {
      const r = repliesRaw[i] as Record<string, Object>;
      if (r === null || typeof r !== 'object') {
        continue;
      }
      const status = typeof r['status'] === 'string' ? (r['status'] as string) : '';
      const rtt = typeof r['rtt'] === 'number' ? (r['rtt'] as number) : 0;
      if (status === 'ok' || status === 'closed') {
        received++;
        if (rtt < minMs) minMs = rtt;
        if (rtt > maxMs) maxMs = rtt;
        sumMs += rtt;
      }
    }
    const lossPct = sent > 0 ? Math.round(((sent - received) / sent) * 1000) / 10 : 100;
    return {
      ok: err.length === 0,
      target: typeof obj['target'] === 'string' ? (obj['target'] as string) : '',
      address: typeof obj['address'] === 'string' ? (obj['address'] as string) : '',
      protocol: typeof obj['protocol'] === 'string' ? (obj['protocol'] as string) : 'tcp',
      port: typeof obj['port'] === 'number' ? (obj['port'] as number) : 0,
      sent: sent,
      received: received,
      lossPct: lossPct,
      minMs: received > 0 ? Math.round(minMs * 10) / 10 : 0,
      avgMs: received > 0 ? Math.round((sumMs / received) * 10) / 10 : 0,
      maxMs: received > 0 ? Math.round(maxMs * 10) / 10 : 0,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'Ping JSON 解析失败';
    return empty;
  }
}

export interface TracerouteHopRow {
  ttl: number;
  addrs: string;
  avgMs: number;
  lossPct: number;
}

export interface TracerouteSummary {
  ok: boolean;
  target: string;
  address: string;
  reached: number;
  hops: TracerouteHopRow[];
  error: string;
}

export function buildTracerouteRequest(target: string, maxHops: number = 20, count: number = 2): string {
  const validHops = Number.isInteger(maxHops) && maxHops >= 1 && maxHops <= 64 ? maxHops : 20;
  const validCount = Number.isInteger(count) && count >= 1 && count <= 10 ? count : 2;
  return JSON.stringify({
    target: target.trim(),
    'max-hops': validHops,
    count: validCount,
    interval: 500
  });
}

export function parseTracerouteResult(raw: string): TracerouteSummary {
  const empty: TracerouteSummary = {
    ok: false,
    target: '',
    address: '',
    reached: 0,
    hops: [],
    error: 'Traceroute 结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const hopsRaw = Array.isArray(obj['hops']) ? (obj['hops'] as Object[]) : [];
    const hops: TracerouteHopRow[] = [];
    for (let i = 0; i < hopsRaw.length; i++) {
      const h = hopsRaw[i] as Record<string, Object>;
      if (h === null || typeof h !== 'object') {
        continue;
      }
      const addrsRaw = Array.isArray(h['addrs']) ? (h['addrs'] as Object[]) : [];
      const addrs: string[] = [];
      for (let j = 0; j < addrsRaw.length; j++) {
        if (typeof addrsRaw[j] === 'string') {
          addrs.push(addrsRaw[j] as string);
        }
      }
      const sent = typeof h['sent'] === 'number' ? (h['sent'] as number) : 0;
      const received = typeof h['received'] === 'number' ? (h['received'] as number) : 0;
      const avg = typeof h['avg'] === 'number' ? (h['avg'] as number) : 0;
      hops.push({
        ttl: typeof h['ttl'] === 'number' ? (h['ttl'] as number) : i + 1,
        addrs: addrs.length > 0 ? addrs.join(', ') : '*',
        avgMs: Math.round(avg * 10) / 10,
        lossPct: sent > 0 ? Math.round(((sent - received) / sent) * 100) : 100
      });
    }
    return {
      ok: err.length === 0,
      target: typeof obj['target'] === 'string' ? (obj['target'] as string) : '',
      address: typeof obj['address'] === 'string' ? (obj['address'] as string) : '',
      reached: typeof obj['reached'] === 'number' ? (obj['reached'] as number) : 0,
      hops: hops,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'Traceroute JSON 解析失败';
    return empty;
  }
}

export interface DelayRankRow {
  name: string;
  score: number;
  medianMs: number;
  successRatePct: number;
  samples: number;
}

interface DelayRankMemberInput {
  name: string;
  proxy: string;
  url: string;
}

export function buildDelayRankingRequest(members: string[], testUrl: string = ''): string {
  const list: DelayRankMemberInput[] = [];
  for (let i = 0; i < members.length; i++) {
    const m = members[i].trim();
    if (m.length > 0) {
      list.push({ name: m, proxy: m, url: testUrl });
    }
  }
  return JSON.stringify({ members: list });
}

export function parseDelayRankingJson(raw: string): DelayRankRow[] {
  if (raw.trim().length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as Object[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: DelayRankRow[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, Object>;
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const name = typeof item['name'] === 'string' ? (item['name'] as string) : '';
      const stats = item['stats'] as Record<string, Object> | undefined;
      if (name.length === 0 || stats === undefined || stats === null) {
        continue;
      }
      const score = typeof stats['score'] === 'number' ? (stats['score'] as number) : -1;
      const median = typeof stats['median'] === 'number' ? (stats['median'] as number) : 0;
      const availability = typeof stats['availability'] === 'number' ? (stats['availability'] as number) : 0;
      const samples = typeof stats['samples'] === 'number' ? (stats['samples'] as number) : 0;
      if (score >= 0 || samples > 0) {
        out.push({
          name: name,
          score: Math.round(score),
          medianMs: Math.round(median),
          successRatePct: Math.round(availability * 100),
          samples: samples
        });
      }
    }
    return out;
  } catch (_) {
    return [];
  }
}

export interface SpeedTestSummary {
  ok: boolean;
  provider: string;
  protocol: string;
  phase: string;
  progress: number;
  liveSpeedBps: number;
  downloadBps: number;
  uploadBps: number;
  latencyMs: number;
  jitterMs: number;
  downloadLatencyMs: number;
  uploadLatencyMs: number;
  exitIp: string;
  serverLabel: string;
  outboundChain: string;
  bytes: number;
  error: string;
}

export interface SpeedTestServerRow {
  host: string;
  name: string;
  cc: string;
  sponsor: string;
  latencyMs: number;
  label: string;
}

export function buildSpeedTestServersRequest(proxy: string = '', search: string = ''): string {
  return JSON.stringify({ proxy: proxy.trim(), search: search.trim() });
}

export function parseSpeedTestServersJson(raw: string): SpeedTestServerRow[] {
  if (raw.trim().length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as Object[];
    if (!Array.isArray(arr)) {
      return [];
    }
    const out: SpeedTestServerRow[] = [];
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, Object>;
      if (item === null || typeof item !== 'object') {
        continue;
      }
      const host = typeof item['host'] === 'string' ? (item['host'] as string).trim() : '';
      if (host.length === 0) {
        continue;
      }
      const name = typeof item['name'] === 'string' ? (item['name'] as string).trim() : '';
      const cc = typeof item['cc'] === 'string' ? (item['cc'] as string).trim() : '';
      const sponsor = typeof item['sponsor'] === 'string' ? (item['sponsor'] as string).trim() : '';
      const latRaw = typeof item['latency'] === 'number' && Number.isFinite(item['latency'] as number)
        ? Math.round(item['latency'] as number)
        : 0;
      const title = sponsor.length > 0 ? `${sponsor} (${name || cc || host})` : (name.length > 0 ? name : host);
      const label = latRaw > 0 ? `${title} · ${latRaw}ms` : title;
      out.push({
        host: host,
        name: name,
        cc: cc,
        sponsor: sponsor,
        latencyMs: latRaw,
        label: label
      });
    }
    return out;
  } catch (_) {
    return [];
  }
}

export function buildSpeedTestRequest(
  provider: string = 'cloudflare',
  protocol: string = 'h2',
  duration: number = 8,
  streams: number = 8,
  proxy: string = '',
  server: SpeedTestServerRow | null = null
): string {
  const validProvider = provider === 'apple' || provider === 'speedtest' ? provider : 'cloudflare';
  const validProtocol = protocol === 'h1' || protocol === 'h3' ? protocol : 'h2';
  const validDuration = Math.max(5, Math.min(30, Math.round(duration)));
  const validStreams = Math.max(1, Math.min(16, Math.round(streams)));
  const payload: Record<string, Object> = {
    'provider': validProvider,
    'lang': 'zh',
    'proxy': proxy.trim(),
    'duration': validDuration,
    'protocol': validProtocol,
    'streams': validStreams,
    'use-system-dns': false
  };
  if (validProvider === 'speedtest' && server !== null && server.host.length > 0) {
    const srv: Record<string, Object> = {
      'host': server.host,
      'name': server.name,
      'cc': server.cc,
      'sponsor': server.sponsor,
      'latency': server.latencyMs
    };
    payload['server'] = srv;
  }
  return JSON.stringify(payload);
}

function parseSpeedTestObject(obj: Record<string, Object>): SpeedTestSummary {
  const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
  const serverObj = obj['server'] as Record<string, Object> | undefined;
  let serverLabel = '';
  if (serverObj !== undefined && serverObj !== null && typeof serverObj === 'object') {
    const parts: string[] = [];
    const city = typeof serverObj['city'] === 'string' ? (serverObj['city'] as string).trim() : '';
    const country = typeof serverObj['country'] === 'string' ? (serverObj['country'] as string).trim() : '';
    const colo = typeof serverObj['colo'] === 'string' ? (serverObj['colo'] as string).trim() : '';
    const host = typeof serverObj['host'] === 'string' ? (serverObj['host'] as string).trim() : '';
    if (city.length > 0) parts.push(city);
    if (country.length > 0 && country !== city) parts.push(country);
    if (colo.length > 0) parts.push(colo);
    serverLabel = parts.length > 0 ? parts.join(' · ') : host;
  }
  const outboundObj = obj['outbound'] as Record<string, Object> | undefined;
  let chain = '';
  if (outboundObj !== undefined && outboundObj !== null && Array.isArray(outboundObj['chains'])) {
    const arr = outboundObj['chains'] as Object[];
    const names: string[] = [];
    for (let i = 0; i < arr.length; i++) {
      if (typeof arr[i] === 'string') {
        names.push(arr[i] as string);
      }
    }
    chain = names.join(' → ');
  }
  const round1 = (v: Object | undefined): number =>
    typeof v === 'number' && Number.isFinite(v as number) && (v as number) >= 0
      ? Math.round((v as number) * 10) / 10 : 0;
  const num = (v: Object | undefined): number =>
    typeof v === 'number' && Number.isFinite(v as number) && (v as number) > 0 ? (v as number) : 0;
  const rawProgress = typeof obj['progress'] === 'number' ? (obj['progress'] as number) : 0;
  const progress = Math.max(0, Math.min(1, Number.isFinite(rawProgress) ? rawProgress : 0));

  return {
    ok: err.length === 0,
    provider: typeof obj['provider'] === 'string' ? (obj['provider'] as string) : '',
    protocol: typeof obj['protocol'] === 'string' ? (obj['protocol'] as string) : '',
    phase: typeof obj['phase'] === 'string' ? (obj['phase'] as string) : '',
    progress: progress,
    liveSpeedBps: num(obj['speed']),
    downloadBps: num(obj['download']),
    uploadBps: num(obj['upload']),
    latencyMs: round1(obj['latency']),
    jitterMs: round1(obj['jitter']),
    downloadLatencyMs: round1(obj['download-latency']),
    uploadLatencyMs: round1(obj['upload-latency']),
    exitIp: typeof obj['exit-ip'] === 'string' ? (obj['exit-ip'] as string) : '',
    serverLabel: serverLabel,
    outboundChain: chain,
    bytes: num(obj['bytes']),
    error: err
  };
}

export function parseSpeedTestResult(raw: string): SpeedTestSummary {
  const empty: SpeedTestSummary = {
    ok: false,
    provider: '',
    protocol: '',
    phase: '',
    progress: 0,
    liveSpeedBps: 0,
    downloadBps: 0,
    uploadBps: 0,
    latencyMs: 0,
    jitterMs: 0,
    downloadLatencyMs: 0,
    uploadLatencyMs: 0,
    exitIp: '',
    serverLabel: '',
    outboundChain: '',
    bytes: 0,
    error: '测速结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    return parseSpeedTestObject(obj);
  } catch (e) {
    empty.error = e instanceof Error ? e.message : '测速结果解析失败';
    return empty;
  }
}

/** Parses live `speedTest` event pushed via CoreManager message channel. */
export function parseLiveSpeedTestMessage(payload: string): SpeedTestSummary | null {
  if (payload.trim().length === 0) {
    return null;
  }
  try {
    const envelope = JSON.parse(payload) as Record<string, Object>;
    if (envelope['type'] !== 'speedTest') {
      return null;
    }
    const data = envelope['data'] as Record<string, Object> | undefined;
    if (data === undefined || data === null || typeof data !== 'object') {
      return null;
    }
    return parseSpeedTestObject(data);
  } catch (_) {
    return null;
  }
}

export function formatBitsPerSecond(bps: number): string {
  if (!Number.isFinite(bps) || bps <= 0) {
    return '0 Mbps';
  }
  if (bps >= 1_000_000_000) {
    return `${(bps / 1_000_000_000).toFixed(2)} Gbps`;
  }
  if (bps >= 1_000_000) {
    return `${(bps / 1_000_000).toFixed(1)} Mbps`;
  }
  if (bps >= 1_000) {
    return `${(bps / 1_000).toFixed(0)} Kbps`;
  }
  return `${Math.round(bps)} bps`;
}

export function sanitizeExportFileName(rawName: string): string {
  const cleaned = rawName.trim().replace(/[^A-Za-z0-9._-]+/g, '_').replace(/^[._-]+/, '');
  const base = cleaned.length > 0 ? cleaned : 'aquascope-profile';
  return base.toLowerCase().endsWith('.yaml') || base.toLowerCase().endsWith('.yml')
    ? base : `${base}.yaml`;
}

export interface ExitProbeSummary {
  ok: boolean;
  exitIp: string;
  country: string;
  city: string;
  isp: string;
  outboundChain: string;
  serverLabel: string;
  error: string;
}

/** Parses Go toolbox.HandleProbeSpeedTest() response (exit-ip + ip-api exit-info + outbound). */
export function parseExitProbeResult(raw: string): ExitProbeSummary {
  const empty: ExitProbeSummary = {
    ok: false,
    exitIp: '',
    country: '',
    city: '',
    isp: '',
    outboundChain: '',
    serverLabel: '',
    error: '出口检测结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const base = parseSpeedTestObject(obj);
    let ip = base.exitIp;
    let country = '';
    let city = '';
    let isp = '';
    const exitInfoRaw = obj['exit-info'];
    if (exitInfoRaw !== undefined && exitInfoRaw !== null && typeof exitInfoRaw === 'object') {
      const info = exitInfoRaw as Record<string, Object>;
      if (ip.length === 0 && typeof info['query'] === 'string') {
        ip = info['query'] as string;
      }
      const countryName = typeof info['country'] === 'string' ? (info['country'] as string) : '';
      const countryCode = typeof info['countryCode'] === 'string' ? (info['countryCode'] as string) : '';
      country = countryName.length > 0 && countryCode.length > 0
        ? `${countryName} (${countryCode})`
        : (countryName.length > 0 ? countryName : countryCode);
      city = typeof info['city'] === 'string' ? (info['city'] as string) : '';
      isp = typeof info['isp'] === 'string'
        ? (info['isp'] as string)
        : (typeof info['org'] === 'string' ? (info['org'] as string) : '');
    }
    return {
      ok: base.ok && (ip.length > 0 || base.serverLabel.length > 0),
      exitIp: ip,
      country: country,
      city: city,
      isp: isp,
      outboundChain: base.outboundChain,
      serverLabel: base.serverLabel,
      error: base.error.length > 0 ? base.error : (ip.length === 0 ? '未获取到出口公网 IP' : '')
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : '出口检测 JSON 解析失败';
    return empty;
  }
}

export interface IperfClientSummary {
  ok: boolean;
  direction: string;
  uploadBps: number;
  downloadBps: number;
  error: string;
}

export interface IperfServerSummary {
  ok: boolean;
  port: number;
  udp: boolean;
  error: string;
}

export function buildIperfClientRequest(
  host: string,
  port: number = 5201,
  protocol: string = 'tcp',
  direction: string = 'bidir',
  parallel: number = 2,
  duration: number = 5
): string {
  const validPort = Number.isInteger(port) && port >= 1 && port <= 65535 ? port : 5201;
  const validProto = protocol === 'udp' ? 'udp' : 'tcp';
  const validDir = direction === 'upload' || direction === 'download' ? direction : 'bidir';
  const validParallel = Math.max(1, Math.min(8, Math.round(parallel)));
  const validDuration = Math.max(1, Math.min(30, Math.round(duration)));
  return JSON.stringify({
    hosts: [host.trim()],
    port: validPort,
    protocol: validProto,
    direction: validDir,
    parallel: validParallel,
    duration: validDuration,
    bandwidth: 0
  });
}

export function parseIperfClientResult(raw: string): IperfClientSummary {
  const empty: IperfClientSummary = {
    ok: false,
    direction: '',
    uploadBps: 0,
    downloadBps: 0,
    error: 'iPerf3 测速结果为空'
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const readBitrate = (key: string): number => {
      const flow = obj[key] as Record<string, Object> | undefined;
      if (flow !== undefined && flow !== null && typeof flow === 'object' && typeof flow['bitrate'] === 'number') {
        const bps = flow['bitrate'] as number;
        return Number.isFinite(bps) && bps > 0 ? bps : 0;
      }
      return 0;
    };
    return {
      ok: err.length === 0,
      direction: typeof obj['direction'] === 'string' ? (obj['direction'] as string) : '',
      uploadBps: readBitrate('upload-result'),
      downloadBps: readBitrate('download-result'),
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'iPerf3 JSON 解析失败';
    return empty;
  }
}

export function buildIperfServerRequest(port: number = 5201): string {
  const validPort = Number.isInteger(port) && port >= 1 && port <= 65535 ? port : 5201;
  return JSON.stringify({ port: validPort });
}

export function parseIperfServerInfo(raw: string): IperfServerSummary {
  const empty: IperfServerSummary = { ok: false, port: 0, udp: false, error: '服务返回为空' };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    return {
      ok: err.length === 0,
      port: typeof obj['port'] === 'number' ? (obj['port'] as number) : 0,
      udp: obj['udp'] === true,
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'iPerf3 服务端 JSON 解析失败';
    return empty;
  }
}

export interface AgeKeyPairSummary {
  ok: boolean;
  publicKey: string;
  secretKey: string;
  error: string;
}

export interface AgeCryptSummary {
  ok: boolean;
  data: string;
  error: string;
}

export function parseAgeKeyPairResult(raw: string): AgeKeyPairSummary {
  const empty: AgeKeyPairSummary = { ok: false, publicKey: '', secretKey: '', error: '密钥生成返回为空' };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const pub = typeof obj['public-key'] === 'string' ? (obj['public-key'] as string) : '';
    const sec = typeof obj['secret-key'] === 'string' ? (obj['secret-key'] as string) : '';
    if (pub.length === 0 || sec.length === 0) {
      return { ok: false, publicKey: '', secretKey: '', error: '返回密钥字段不完整' };
    }
    return { ok: true, publicKey: pub, secretKey: sec, error: '' };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : '密钥 JSON 解析失败';
    return empty;
  }
}

export function buildAgeCryptRequest(mode: string, data: string, keys: string[]): string {
  const cleanKeys: string[] = [];
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i].trim();
    if (k.length > 0) {
      cleanKeys.push(k);
    }
  }
  return JSON.stringify({
    mode: mode === 'encrypt' ? 'encrypt' : 'decrypt',
    data: data,
    keys: cleanKeys
  });
}

export function parseAgeCryptResult(raw: string): AgeCryptSummary {
  const empty: AgeCryptSummary = { ok: false, data: '', error: 'Age 处理结果为空' };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    return {
      ok: err.length === 0,
      data: typeof obj['data'] === 'string' ? (obj['data'] as string) : '',
      error: err
    };
  } catch (e) {
    empty.error = e instanceof Error ? e.message : 'Age JSON 解析失败';
    return empty;
  }
}

export interface DelayHistoryUsageSummary {
  sizeBytes: number;
  points: number;
}

export function parseDelayHistoryUsageJson(raw: string): DelayHistoryUsageSummary {
  if (raw.trim().length === 0) {
    return { sizeBytes: 0, points: 0 };
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    return {
      sizeBytes: typeof obj['size'] === 'number' && (obj['size'] as number) > 0 ? (obj['size'] as number) : 0,
      points: typeof obj['points'] === 'number' && (obj['points'] as number) > 0 ? (obj['points'] as number) : 0
    };
  } catch (_) {
    return { sizeBytes: 0, points: 0 };
  }
}

export interface DelayHistoryDetail {
  ok: boolean;
  samples: number;
  tests: number;
  availabilityPct: number;
  medianMs: number;
  swingMs: number;
  spikeRatePct: number;
  score: number;
  rank: number;
  rankTotal: number;
  pointCount: number;
}

export function buildDelayHistoryRequest(nodeName: string, testUrl: string, members: string[]): string {
  const list: DelayRankMemberInput[] = [];
  for (let i = 0; i < members.length; i++) {
    const m = members[i].trim();
    if (m.length > 0) {
      list.push({ name: m, proxy: m, url: testUrl });
    }
  }
  return JSON.stringify({
    name: nodeName.trim(),
    url: testUrl,
    member: nodeName.trim(),
    members: list
  });
}

export function parseDelayHistoryJson(raw: string): DelayHistoryDetail {
  const empty: DelayHistoryDetail = {
    ok: false,
    samples: 0,
    tests: 0,
    availabilityPct: 0,
    medianMs: 0,
    swingMs: 0,
    spikeRatePct: 0,
    score: -1,
    rank: 0,
    rankTotal: 0,
    pointCount: 0
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const stats = obj['stats'] as Record<string, Object> | undefined;
    if (stats === undefined || stats === null || typeof stats !== 'object') {
      return empty;
    }
    const pts = Array.isArray(obj['points']) ? (obj['points'] as Object[]).length : 0;
    const avail = typeof stats['availability'] === 'number' ? (stats['availability'] as number) : 0;
    const spike = typeof stats['spike-rate'] === 'number' ? (stats['spike-rate'] as number) : 0;
    return {
      ok: true,
      samples: typeof stats['samples'] === 'number' ? (stats['samples'] as number) : 0,
      tests: typeof stats['tests'] === 'number' ? (stats['tests'] as number) : 0,
      availabilityPct: Math.round(avail * 100),
      medianMs: typeof stats['median'] === 'number' ? Math.round(stats['median'] as number) : 0,
      swingMs: typeof stats['swing'] === 'number' ? Math.round(stats['swing'] as number) : 0,
      spikeRatePct: Math.round(spike * 100),
      score: typeof stats['score'] === 'number' ? Math.round(stats['score'] as number) : -1,
      rank: typeof obj['rank'] === 'number' ? (obj['rank'] as number) : 0,
      rankTotal: typeof obj['rank-total'] === 'number' ? (obj['rank-total'] as number) : 0,
      pointCount: pts
    };
  } catch (_) {
    return empty;
  }
}

export interface NodeCheckSummary {
  ok: boolean;
  delayMs: number;
  error: string;
}

export function buildTestNodeRequest(proxy: Record<string, Object>, dialer: string = ''): string {
  return JSON.stringify({ proxy: proxy, dialer: dialer.trim() });
}

export function parseTestNodeResult(raw: string): NodeCheckSummary {
  if (raw.trim().length === 0) {
    return { ok: false, delayMs: 0, error: '测活返回为空' };
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    const err = typeof obj['error'] === 'string' ? (obj['error'] as string) : '';
    const delay = typeof obj['delay'] === 'number' ? Math.round(obj['delay'] as number) : 0;
    return { ok: err.length === 0 && delay > 0, delayMs: delay, error: err };
  } catch (e) {
    return { ok: false, delayMs: 0, error: e instanceof Error ? e.message : '测活 JSON 解析失败' };
  }
}

export function buildSideLoadProviderRequest(providerName: string, data: string): string {
  return JSON.stringify({ providerName: providerName.trim(), data: data });
}

export function buildDecryptAgeConfigRequest(data: string, secretKey: string): string {
  return JSON.stringify({
    data: data,
    'age-secret-key': secretKey.trim()
  });
}
