/**
 * DEBUG-only HTTPS probe for the MITM device acceptance (96-mitm-device.ps1).
 *
 * One GET to an https URL, issued from the app process so the request goes
 * through the TUN interface, the kernel and - for an allow-listed host - the
 * `type: http` outbound into the MITM proxy. That is the device-side proof of
 * the "kernel -> proxy" hop: a curl sent through a forwarded loopback port
 * reaches the proxy directly and bypasses the kernel.
 *
 * The outcome is reported, not judged: with the user CA installed the proxy
 * decrypts the exchange; without it the client refuses the proxy certificate
 * and the proxy records a refused handshake. Both are evidence; neither is
 * turned into a pass here.
 *
 * Not a controller client: no secret, no loopback URL, and refused entirely in
 * a release build (BuildProfile.DEBUG), like every other developer entry.
 */
import http from '@ohos.net.http';
import BuildProfile from 'BuildProfile';

const PROBE_MAX_URL: number = 2048;
const PROBE_CONNECT_MS: number = 15000;
const PROBE_READ_MS: number = 20000;

export interface MitmProbeResult {
  url: string;
  status: number;
  error: string;
  ms: number;
  bytes: number;
}

/** The URL if it is a plain https URL the probe may fetch, '' otherwise. */
export function probeHttpsUrl(raw: string): string {
  const text: string = raw.trim();
  if (text.length === 0 || text.length > PROBE_MAX_URL || !text.startsWith('https://')) {
    return '';
  }
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) {
      return '';
    }
  }
  return text;
}

/** Fetches one https URL and reports what happened; never throws. */
export async function probeHttps(raw: string): Promise<MitmProbeResult> {
  const result: MitmProbeResult = { url: raw, status: 0, error: '', ms: 0, bytes: 0 };
  if (!BuildProfile.DEBUG) {
    result.error = 'not a debug build';
    return result;
  }
  const url: string = probeHttpsUrl(raw);
  if (url.length === 0) {
    result.error = 'only a plain https:// URL can be probed';
    return result;
  }
  result.url = url;
  const startedAt: number = Date.now();
  let client: http.HttpRequest | null = null;
  try {
    client = http.createHttp();
    const response: http.HttpResponse = await client.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: PROBE_CONNECT_MS,
      readTimeout: PROBE_READ_MS
    });
    result.status = response.responseCode;
    const body: Object = response.result;
    result.bytes = typeof body === 'string' ? (body as string).length : 0;
  } catch (err) {
    result.error = err instanceof Error ? err.message : String(err);
  }
  if (client !== null) {
    try {
      client.destroy();
    } catch (err) {
      // best effort; the answer is already known
    }
  }
  result.ms = Date.now() - startedAt;
  return result;
}
