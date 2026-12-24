/**
 * Pure-ArkTS data model for persistent core traffic statistics
 * (Go toolbox.HandleGetTrafficStats / HandleClearTrafficStats).
 */

export interface TrafficRankRow {
  name: string;
  up: number;
  down: number;
  total: number;
  hits: number;
}

export interface TrafficStatsSummary {
  ok: boolean;
  up: number;
  down: number;
  proxyUp: number;
  proxyDown: number;
  ruleHits: number;
  since: string;
  hosts: TrafficRankRow[];
  nodes: TrafficRankRow[];
  rules: TrafficRankRow[];
}

export function buildTrafficStatsRequest(top: number = 20): string {
  const capped = Number.isInteger(top) && top > 0 && top <= 100 ? top : 20;
  return JSON.stringify({ start: '', end: '', top: capped, host: '' });
}

function parseRankItems(raw: Object | undefined): TrafficRankRow[] {
  if (!Array.isArray(raw)) {
    return [];
  }
  const out: TrafficRankRow[] = [];
  const arr = raw as Object[];
  for (let i = 0; i < arr.length; i++) {
    const item = arr[i] as Record<string, Object>;
    if (item === null || typeof item !== 'object') {
      continue;
    }
    const name = typeof item['name'] === 'string' ? (item['name'] as string) : '';
    if (name.length === 0) {
      continue;
    }
    const up = typeof item['up'] === 'number' && Number.isFinite(item['up'] as number) ? (item['up'] as number) : 0;
    const down = typeof item['down'] === 'number' && Number.isFinite(item['down'] as number) ? (item['down'] as number) : 0;
    const hits = typeof item['hits'] === 'number' && Number.isFinite(item['hits'] as number) ? (item['hits'] as number) : 0;
    out.push({
      name: name,
      up: up,
      down: down,
      total: up + down,
      hits: hits
    });
  }
  return out;
}

export function parseTrafficStatsJson(raw: string): TrafficStatsSummary {
  const empty: TrafficStatsSummary = {
    ok: false,
    up: 0,
    down: 0,
    proxyUp: 0,
    proxyDown: 0,
    ruleHits: 0,
    since: '',
    hosts: [],
    nodes: [],
    rules: []
  };
  if (raw.trim().length === 0) {
    return empty;
  }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    return {
      ok: true,
      up: typeof obj['up'] === 'number' ? (obj['up'] as number) : 0,
      down: typeof obj['down'] === 'number' ? (obj['down'] as number) : 0,
      proxyUp: typeof obj['proxy-up'] === 'number' ? (obj['proxy-up'] as number) : 0,
      proxyDown: typeof obj['proxy-down'] === 'number' ? (obj['proxy-down'] as number) : 0,
      ruleHits: typeof obj['rule-hits'] === 'number' ? (obj['rule-hits'] as number) : 0,
      since: typeof obj['since'] === 'string' ? (obj['since'] as string) : '',
      hosts: parseRankItems(obj['hosts']),
      nodes: parseRankItems(obj['nodes']),
      rules: parseRankItems(obj['rules'])
    };
  } catch (_) {
    return empty;
  }
}
