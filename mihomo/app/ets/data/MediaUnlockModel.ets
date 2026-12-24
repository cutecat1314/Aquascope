/**
 * Pure-ArkTS model and response classifiers for streaming & AI unlock checks.
 * Covers OpenAI/ChatGPT, Claude, Google Gemini, Netflix, YouTube Premium, TikTok, Spotify, Disney+.
 */

export type UnlockStatus = 'idle' | 'testing' | 'unlocked' | 'originals' | 'blocked' | 'error';

export interface MediaPlatformSpec {
  id: string;
  name: string;
  category: string;
  probeUrl: string;
  kind: string;
}

export interface MediaUnlockRow {
  id: string;
  name: string;
  category: string;
  status: UnlockStatus;
  region: string;
  detail: string;
  latencyMs: number;
}

export const MEDIA_PLATFORM_SPECS: MediaPlatformSpec[] = [
  { id: 'openai', name: 'ChatGPT / OpenAI', category: 'AI', probeUrl: 'https://chatgpt.com/cdn-cgi/trace', kind: 'cf-trace-ai' },
  { id: 'claude', name: 'Claude', category: 'AI', probeUrl: 'https://claude.ai/cdn-cgi/trace', kind: 'cf-trace-ai' },
  { id: 'gemini', name: 'Google Gemini', category: 'AI', probeUrl: 'https://gemini.google.com/', kind: 'gemini' },
  { id: 'youtube', name: 'YouTube Premium', category: 'Stream', probeUrl: 'https://www.youtube.com/premium', kind: 'youtube' },
  { id: 'netflix', name: 'Netflix', category: 'Stream', probeUrl: 'https://www.netflix.com/title/80018499', kind: 'netflix' },
  { id: 'disney', name: 'Disney+', category: 'Stream', probeUrl: 'https://www.disneyplus.com/', kind: 'disney' },
  { id: 'tiktok', name: 'TikTok', category: 'Stream', probeUrl: 'https://www.tiktok.com/api/v1/item/list/', kind: 'tiktok' },
  { id: 'spotify', name: 'Spotify', category: 'Stream', probeUrl: 'https://open.spotify.com/', kind: 'spotify' }
];

const AI_BLOCKED_REGIONS: string[] = ['CN', 'HK', 'MO', 'RU', 'BY', 'IR', 'KP', 'SY', 'CU'];

export function initialMediaUnlockRows(): MediaUnlockRow[] {
  const out: MediaUnlockRow[] = [];
  for (let i = 0; i < MEDIA_PLATFORM_SPECS.length; i++) {
    const s = MEDIA_PLATFORM_SPECS[i];
    out.push({
      id: s.id,
      name: s.name,
      category: s.category,
      status: 'idle',
      region: '',
      detail: '未检测',
      latencyMs: 0
    });
  }
  return out;
}

/** Extracts `loc=XX` from Cloudflare `/cdn-cgi/trace` response body. */
export function parseCloudflareTraceLoc(body: string): string {
  const match = /(?:^|\r?\n)loc=([A-Za-z]{2})\b/.exec(body);
  return match !== null ? match[1].toUpperCase() : '';
}

/** Classifies an HTTP status + response body for a platform spec into a MediaUnlockRow. */
export function classifyMediaProbe(
  spec: MediaPlatformSpec,
  statusCode: number,
  body: string,
  latencyMs: number
): MediaUnlockRow {
  const base: MediaUnlockRow = {
    id: spec.id,
    name: spec.name,
    category: spec.category,
    status: 'error',
    region: '',
    detail: `HTTP ${statusCode}`,
    latencyMs: Math.max(0, Math.round(latencyMs))
  };

  if (statusCode <= 0) {
    base.detail = '连接超时或不可达';
    return base;
  }

  if (spec.kind === 'cf-trace-ai') {
    const loc = parseCloudflareTraceLoc(body);
    if (loc.length === 0) {
      base.status = statusCode === 403 ? 'blocked' : 'error';
      base.detail = statusCode === 403 ? '地区受限 / 拦截' : `未解析到地区 (HTTP ${statusCode})`;
      return base;
    }
    base.region = loc;
    if (AI_BLOCKED_REGIONS.indexOf(loc) >= 0) {
      base.status = 'blocked';
      base.detail = `不支持地区 (${loc})`;
    } else {
      base.status = 'unlocked';
      base.detail = `已解锁 (${loc})`;
    }
    return base;
  }

  if (spec.kind === 'gemini') {
    if (statusCode === 200) {
      const restricted = body.includes('Gemini is not available') || body.includes('not supported in your country');
      const regionMatch = /"([A-Z]{2})","https:\/\/gemini\.google\.com/.exec(body);
      base.region = regionMatch !== null ? regionMatch[1] : '';
      base.status = restricted ? 'blocked' : 'unlocked';
      base.detail = restricted ? '地区不可用' : (base.region.length > 0 ? `已解锁 (${base.region})` : '已解锁');
      return base;
    }
    base.status = statusCode === 403 ? 'blocked' : 'error';
    base.detail = `HTTP ${statusCode}`;
    return base;
  }

  if (spec.kind === 'youtube') {
    if (body.includes('YouTube Premium is not available in your country')) {
      base.status = 'blocked';
      base.detail = '地区不支持';
      return base;
    }
    const glMatch = /"GL":"([A-Z]{2})"/.exec(body) ?? /"countryCode":"([A-Z]{2})"/.exec(body);
    const region = glMatch !== null ? glMatch[1] : '';
    base.region = region;
    if (statusCode === 200 && (body.includes('Premium') || region.length > 0)) {
      base.status = region === 'CN' ? 'blocked' : 'unlocked';
      base.detail = region === 'CN' ? '地区不支持 (CN)' : (region.length > 0 ? `已解锁 (${region})` : '已解锁');
      return base;
    }
    base.status = statusCode === 403 ? 'blocked' : 'error';
    base.detail = `HTTP ${statusCode}`;
    return base;
  }

  if (spec.kind === 'netflix') {
    if (statusCode === 200) {
      const locMatch = /"country":"([A-Z]{2})"/.exec(body) ?? /data-country="([A-Z]{2})"/.exec(body);
      base.region = locMatch !== null ? locMatch[1] : '';
      base.status = 'unlocked';
      base.detail = base.region.length > 0 ? `完整解锁 (${base.region})` : '完整解锁';
      return base;
    }
    if (statusCode === 404) {
      base.status = 'originals';
      base.detail = '仅自制剧 (Originals)';
      return base;
    }
    base.status = 'blocked';
    base.detail = `未解锁 (HTTP ${statusCode})`;
    return base;
  }

  if (spec.kind === 'disney') {
    if (statusCode === 200 && !body.includes('not available in your region') && !body.includes('unavailable')) {
      base.status = 'unlocked';
      base.detail = '可访问 / 解锁';
      return base;
    }
    base.status = statusCode === 403 || statusCode === 451 ? 'blocked' : 'error';
    base.detail = statusCode === 403 || statusCode === 451 ? '地区受限' : `HTTP ${statusCode}`;
    return base;
  }

  if (spec.kind === 'tiktok') {
    const regionMatch = /"region":"([A-Z]{2})"/.exec(body);
    if (regionMatch !== null) {
      base.region = regionMatch[1];
      base.status = regionMatch[1] === 'CN' ? 'blocked' : 'unlocked';
      base.detail = regionMatch[1] === 'CN' ? '受限 (CN)' : `已解锁 (${regionMatch[1]})`;
      return base;
    }
    if (statusCode === 200) {
      base.status = 'unlocked';
      base.detail = '可访问';
      return base;
    }
    base.status = statusCode === 403 || statusCode === 451 ? 'blocked' : 'error';
    base.detail = `HTTP ${statusCode}`;
    return base;
  }

  // Spotify and generic streaming fallback
  if (statusCode === 200) {
    const notAvail = body.includes('not available in your country');
    base.status = notAvail ? 'blocked' : 'unlocked';
    base.detail = notAvail ? '地区不可用' : '可访问 / 解锁';
    return base;
  }
  base.status = statusCode === 403 || statusCode === 451 ? 'blocked' : 'error';
  base.detail = `HTTP ${statusCode}`;
  return base;
}

export function mediaStatusBadgeText(row: MediaUnlockRow): string {
  if (row.status === 'testing') return '检测中…';
  if (row.status === 'idle') return '未检测';
  return row.latencyMs > 0 ? `${row.detail} · ${row.latencyMs}ms` : row.detail;
}
