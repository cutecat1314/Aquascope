/**
 * HarmonyOS native @kit.NetworkKit HTTP prober for Media Unlock checks.
 * Routes requests through the local Mihomo mixed port (`127.0.0.1:<mixedPort>`)
 * using native `http.HttpProxy` so checks reflect the active proxy outbound.
 */
import { http } from '@kit.NetworkKit';
import {
  MediaPlatformSpec,
  MediaUnlockRow,
  classifyMediaProbe
} from './MediaUnlockModel';

const BROWSER_UA = 'Mozilla/5.0 (Linux; HarmonyOS; Aquascope) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
const PROBE_TIMEOUT_MS = 8000;

export async function probeMediaPlatform(
  spec: MediaPlatformSpec,
  mixedPort: number
): Promise<MediaUnlockRow> {
  const client = http.createHttp();
  const startedAt = Date.now();
  try {
    const proxyCfg: boolean | http.HttpProxy = mixedPort > 0
      ? { host: '127.0.0.1', port: mixedPort, exclusionList: [] }
      : false;
    const headers: Record<string, string> = {
      'User-Agent': BROWSER_UA,
      'Accept-Language': 'en-US,en;q=0.9'
    };
    const resp = await client.request(spec.probeUrl, {
      method: http.RequestMethod.GET,
      header: headers,
      connectTimeout: PROBE_TIMEOUT_MS,
      readTimeout: PROBE_TIMEOUT_MS,
      expectDataType: http.HttpDataType.STRING,
      usingProxy: proxyCfg
    });
    const body = typeof resp.result === 'string' ? resp.result : '';
    return classifyMediaProbe(spec, resp.responseCode, body, Date.now() - startedAt);
  } catch (err) {
    return {
      id: spec.id,
      name: spec.name,
      category: spec.category,
      status: 'error',
      region: '',
      detail: err instanceof Error ? err.message : '请求失败',
      latencyMs: Date.now() - startedAt
    };
  } finally {
    client.destroy();
  }
}
