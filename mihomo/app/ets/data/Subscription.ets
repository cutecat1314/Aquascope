/**
 * Subscription import / update.
 *
 * A subscription is just a URL that answers a Clash-compatible YAML. The kernel
 * validates it during reload (hub/route/configs.go updateConfigs parses before it
 * applies anything), so this module only has to:
 *   1. fetch the URL and reject obvious non-YAML answers (HTML error pages);
 *   2. splice it into the main config when the main config carries device-only
 *      runtime information (tun block / placeholders), so a subscription update
 *      cannot tear the TUN down or drop the placeholders a restart renders;
 *   3. hand the text to ConfigReload.applyConfigText, which writes a candidate,
 *      reloads it and promotes it only when the kernel accepted it.
 *
 * The fetch and file access are injected so the host test can pin the rejection
 * paths without a network or a device.
 */
import http from '@ohos.net.http';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  applyConfigText,
  ReloadAttempt,
  ReloadIo,
  ReloadOptions,
  ReloadOutcome
} from '../config/ConfigReload';
import { validateImportUrl, validateSafeFileName } from './ImportGuard';
import { mergeSubscriptionConfig, needsMerge } from './SubscriptionMerge';

export interface SubscriptionUserInfo {
  upload: number;
  download: number;
  total: number;
  /** Unix epoch seconds (0 if unlimited / unspecified). */
  expire: number;
}

export interface SubscriptionFetch {
  ok: boolean;
  status: number;
  error: string;
  text?: string;
  userInfo?: SubscriptionUserInfo;
  suggestedName?: string;
  updateIntervalHours?: number;
}

export interface SubscriptionOutcome extends ReloadOutcome {
  /** Fetched byte length when the fetch succeeded; 0 otherwise. */
  bytes: number;
  /** True when the subscription was spliced into the main config instead of replacing it. */
  merged: boolean;
  /** Parsed `Subscription-Userinfo` traffic quota metadata when provided by server. */
  userInfo?: SubscriptionUserInfo;
  /** Safe profile title extracted from `Content-Disposition` when provided. */
  suggestedName?: string;
  /** Server-recommended update interval in hours (`Profile-Update-Interval`). */
  updateIntervalHours?: number;
}

/**
 * Parses standard Clash `Subscription-Userinfo` header:
 * `upload=123; download=456; total=107374182400; expire=1798761600`.
 */
export function parseSubscriptionUserInfo(raw: string): SubscriptionUserInfo | undefined {
  if (raw.trim().length === 0) {
    return undefined;
  }
  let upload = 0;
  let download = 0;
  let total = 0;
  let expire = 0;
  let found = false;
  const parts = raw.split(';');
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i].trim();
    const eq = seg.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    const key = seg.substring(0, eq).trim().toLowerCase();
    const val = Number.parseInt(seg.substring(eq + 1).trim(), 10);
    if (!Number.isFinite(val) || val < 0) {
      continue;
    }
    if (key === 'upload') {
      upload = val;
      found = true;
    } else if (key === 'download') {
      download = val;
      found = true;
    } else if (key === 'total') {
      total = val;
      found = true;
    } else if (key === 'expire') {
      expire = val;
      found = true;
    }
  }
  if (!found || (total === 0 && upload === 0 && download === 0 && expire === 0)) {
    return undefined;
  }
  return { upload: upload, download: download, total: total, expire: expire };
}

function readHeaderIgnoreCase(headerObj: Object | undefined, name: string): string {
  if (headerObj === undefined || headerObj === null || typeof headerObj !== 'object') {
    return '';
  }
  const target = name.toLowerCase();
  const rec = headerObj as Record<string, Object>;
  const keys = Object.keys(rec);
  for (let i = 0; i < keys.length; i++) {
    if (keys[i].toLowerCase() === target) {
      const val = rec[keys[i]];
      if (typeof val === 'string') {
        return val;
      }
      if (Array.isArray(val) && (val as Object[]).length > 0 && typeof (val as Object[])[0] === 'string') {
        return (val as Object[])[0] as string;
      }
    }
  }
  return '';
}

function formatQuotaBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) {
    return '0 B';
  }
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let v = bytes;
  let u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v = v / 1024;
    u++;
  }
  return u === 0 ? `${Math.round(v)} B` : `${v.toFixed(1)} ${units[u]}`;
}

export function formatSubscriptionQuota(info: SubscriptionUserInfo): string {
  const used = Math.max(0, info.upload + info.download);
  const parts: string[] = [];
  if (info.total > 0) {
    parts.push(`已用 ${formatQuotaBytes(used)} / ${formatQuotaBytes(info.total)}`);
  } else if (used > 0) {
    parts.push(`已用 ${formatQuotaBytes(used)}`);
  }
  if (info.expire > 0) {
    const d = new Date(info.expire * 1000);
    const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
    parts.push(`到期 ${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`);
  }
  return parts.join(' · ');
}

export function subscriptionUsedPercent(info: SubscriptionUserInfo): number {
  if (info.total <= 0) {
    return 0;
  }
  const used = Math.max(0, info.upload + info.download);
  return Math.max(0, Math.min(100, Math.round((used / info.total) * 100)));
}

/**
 * Extracts a safe profile name from `Content-Disposition` (`filename*=UTF-8''...`
 * or `filename="..."`), stripping `.yaml`/`.yml` and rejecting path traversal.
 */
export function parseContentDispositionName(raw: string): string {
  if (raw.trim().length === 0) {
    return '';
  }
  let candidate = '';
  const utf8Match = /filename\*\s*=\s*UTF-8''([^;]+)/i.exec(raw);
  if (utf8Match !== null) {
    try {
      candidate = decodeURIComponent(utf8Match[1].trim());
    } catch (_) {
      candidate = utf8Match[1].trim();
    }
  } else {
    const plainMatch = /filename\s*=\s*"?([^";]+)"?/i.exec(raw);
    if (plainMatch !== null) {
      candidate = plainMatch[1].trim();
    }
  }
  candidate = candidate.replace(/\.(yaml|yml|txt|conf)$/i, '').trim();
  if (candidate.length === 0 || candidate.length > 64) {
    return '';
  }
  if (validateSafeFileName(candidate).length > 0) {
    return '';
  }
  return candidate;
}

export function parseUpdateIntervalHours(raw: string): number {
  const n = Number.parseInt(raw.trim(), 10);
  if (!Number.isFinite(n) || n <= 0) {
    return 0;
  }
  return Math.min(720, n);
}

/**
 * Fetches a subscription URL. 30s read timeout because subscription endpoints are
 * often far away and the kernel reload itself has no timeout issue; a body that is
 * not 200 is reported as-is so the UI can show the status code.
 */
export async function fetchSubscriptionText(url: string): Promise<SubscriptionFetch> {
  const checked = validateImportUrl(url, false);
  if (!checked.ok) {
    return { ok: false, status: 0, error: checked.reason };
  }
  hilog.info(0x0001, 'Subscription', 'fetchSubscriptionText host=%{public}s', checked.redacted);
  const client = http.createHttp();
  try {
    const response = await client.request(checked.normalized, {
      method: http.RequestMethod.GET,
      header: { 'User-Agent': 'clash.meta/Aquascope' },
      connectTimeout: 15000,
      readTimeout: 30000,
      expectDataType: http.HttpDataType.STRING
    });
    if (response.responseCode !== 200) {
      return { ok: false, status: response.responseCode, error: `HTTP ${response.responseCode}` };
    }
    const rawUserInfo = readHeaderIgnoreCase(response.header, 'subscription-userinfo');
    const userInfo = parseSubscriptionUserInfo(rawUserInfo);
    const suggestedName = parseContentDispositionName(readHeaderIgnoreCase(response.header, 'content-disposition'));
    const updateIntervalHours = parseUpdateIntervalHours(readHeaderIgnoreCase(response.header, 'profile-update-interval'));
    return {
      ok: true,
      status: 200,
      error: '',
      text: response.result as string,
      userInfo: userInfo,
      suggestedName: suggestedName.length > 0 ? suggestedName : undefined,
      updateIntervalHours: updateIntervalHours > 0 ? updateIntervalHours : undefined
    };
  } catch (err) {
    return { ok: false, status: 0, error: err instanceof Error ? err.message : String(err) };
  } finally {
    client.destroy();
  }
}

/**
 * Rejects the two things a bad subscription commonly returns: an empty body and an
 * HTML page (captive portal, 404 page, login wall). A YAML document never starts
 * with '<', so this catches the mistake before the kernel reload.
 */
export function looksLikeClashYaml(text: string): boolean {
  const head: string = text.trimStart();
  if (head === '') {
    return false;
  }
  if (head.startsWith('<')) {
    return false;
  }
  return true;
}

export async function updateFromSubscription(fetcher: (url: string) => Promise<SubscriptionFetch>, io: ReloadIo,
  dir: string,
  mainName: string, url: string,
  reload: (path: string) => Promise<ReloadAttempt>,
  options?: ReloadOptions): Promise<SubscriptionOutcome> {
  const nameErr = validateSafeFileName(mainName);
  if (nameErr.length > 0) {
    return { ok: false, status: 0, error: nameErr, promoted: false, bytes: 0, merged: false };
  }
  const urlCheck = validateImportUrl(url, false);
  if (!urlCheck.ok) {
    return { ok: false, status: 0, error: urlCheck.reason, promoted: false, bytes: 0, merged: false };
  }
  let fetch: SubscriptionFetch;
  try {
    fetch = await fetcher(urlCheck.normalized);
  } catch (err) {
    return { ok: false, status: 0, error: err instanceof Error ? err.message : String(err), promoted: false,
      bytes: 0, merged: false };
  }
  if (!fetch.ok) {
    return { ok: false, status: fetch.status, error: fetch.error, promoted: false, bytes: 0, merged: false };
  }
  const text: string = fetch.text === undefined ? '' : fetch.text;
  if (!looksLikeClashYaml(text)) {
    return { ok: false, status: fetch.status, error: '订阅内容不是 Clash YAML', promoted: false,
      bytes: text.length, merged: false };
  }
  // A main config with a tun block or placeholders must not be replaced wholesale:
  // the subscription rarely carries them and the kernel would close the TUN or
  // refuse the candidate. Only the traffic sections are spliced in then.
  let candidateText: string = text;
  let merged: boolean = false;
  const mainPath: string = dir.endsWith('/') ? `${dir}${mainName}` : `${dir}/${mainName}`;
  let mainText: string = '';
  try {
    if (io.exists(mainPath)) {
      mainText = io.readText(mainPath);
    }
  } catch (_) {
    mainText = '';
  }
  if (mainText.trim() !== '' && needsMerge(mainText)) {
    const result = mergeSubscriptionConfig(mainText, text);
    if (!result.ok) {
      return { ok: false, status: 0, error: result.error, promoted: false, bytes: text.length,
        merged: false };
    }
    candidateText = result.text;
    merged = true;
  }
  const outcome: ReloadOutcome = await applyConfigText(io, dir, mainName, candidateText, reload, options);
  return {
    ok: outcome.ok,
    status: outcome.status,
    error: outcome.error,
    promoted: outcome.promoted,
    bytes: text.length,
    merged: merged,
    userInfo: fetch.userInfo,
    suggestedName: fetch.suggestedName,
    updateIntervalHours: fetch.updateIntervalHours
  };
}
