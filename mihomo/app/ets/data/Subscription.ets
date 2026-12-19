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
import {
  applyConfigText,
  ReloadAttempt,
  ReloadIo,
  ReloadOptions,
  ReloadOutcome
} from '../config/ConfigReload';
import { mergeSubscriptionConfig, needsMerge } from './SubscriptionMerge';

export interface SubscriptionFetch {
  ok: boolean;
  status: number;
  error: string;
  text?: string;
}

export interface SubscriptionOutcome extends ReloadOutcome {
  /** Fetched byte length when the fetch succeeded; 0 otherwise. */
  bytes: number;
  /** True when the subscription was spliced into the main config instead of replacing it. */
  merged: boolean;
}

/**
 * Fetches a subscription URL. 30s read timeout because subscription endpoints are
 * often far away and the kernel reload itself has no timeout issue; a body that is
 * not 200 is reported as-is so the UI can show the status code.
 */
export async function fetchSubscriptionText(url: string): Promise<SubscriptionFetch> {
  const client = http.createHttp();
  try {
    const response = await client.request(url, {
      method: http.RequestMethod.GET,
      connectTimeout: 15000,
      readTimeout: 30000,
      expectDataType: http.HttpDataType.STRING
    });
    if (response.responseCode !== 200) {
      return { ok: false, status: response.responseCode, error: `HTTP ${response.responseCode}` };
    }
    return { ok: true, status: 200, error: '', text: response.result as string };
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
  let fetch: SubscriptionFetch;
  try {
    fetch = await fetcher(url);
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
  return { ok: outcome.ok, status: outcome.status, error: outcome.error, promoted: outcome.promoted,
    bytes: text.length, merged: merged };
}
