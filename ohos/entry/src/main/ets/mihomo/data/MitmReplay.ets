/**
 * Single-request HTTP/HTTPS replay helper for captured MITM records.
 */
import { http } from '@kit.NetworkKit';
import { MitmRecord } from './MitmApi';

export interface ReplayHeaderEntry {
  name: string;
  value: string;
}

export interface ReplayRequestPlan {
  url: string;
  method: string;
  headers: ReplayHeaderEntry[];
  body: string;
}

export interface MitmReplayResult {
  ok: boolean;
  status: number;
  durationMs: number;
  preview: string;
  error: string;
}

const SKIP_REPLAY_HEADERS: string[] = [
  'host',
  'content-length',
  'connection',
  'proxy-connection',
  'keep-alive',
  'transfer-encoding',
  'upgrade',
  'accept-encoding'
];

const REPLAY_PREVIEW_LIMIT: number = 4096;

export function buildReplayRequest(record: MitmRecord, reqBody: string): ReplayRequestPlan {
  const method: string = (record.method || 'GET').toUpperCase();
  const pathPart: string = record.path.length === 0 ? '/' : (record.path.startsWith('/') ? record.path : `/${record.path}`);
  const url: string = `https://${record.host}${pathPart}`;
  const headers: ReplayHeaderEntry[] = [];
  if (record.reqHeaders !== undefined && record.reqHeaders !== null) {
    const names: string[] = Object.keys(record.reqHeaders);
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (SKIP_REPLAY_HEADERS.indexOf(name.toLowerCase()) >= 0) {
        continue;
      }
      const values: string[] = record.reqHeaders[name];
      if (values !== undefined && values.length > 0) {
        const entry: ReplayHeaderEntry = { name: name, value: values.join(', ') };
        headers.push(entry);
      }
    }
  }
  const plan: ReplayRequestPlan = {
    url: url,
    method: method,
    headers: headers,
    body: reqBody
  };
  return plan;
}

function toHttpMethod(method: string): http.RequestMethod {
  switch (method.toUpperCase()) {
    case 'POST':
      return http.RequestMethod.POST;
    case 'PUT':
      return http.RequestMethod.PUT;
    case 'DELETE':
      return http.RequestMethod.DELETE;
    case 'HEAD':
      return http.RequestMethod.HEAD;
    case 'OPTIONS':
      return http.RequestMethod.OPTIONS;
    case 'TRACE':
      return http.RequestMethod.TRACE;
    default:
      return http.RequestMethod.GET;
  }
}

export async function replayMitmRecord(record: MitmRecord, reqBody: string): Promise<MitmReplayResult> {
  if (record.tunneled || record.method.toUpperCase() === 'CONNECT') {
    const skipped: MitmReplayResult = {
      ok: false,
      status: 0,
      durationMs: 0,
      preview: '',
      error: '仅支持重放已解密的 HTTP/HTTPS 请求（隧道记录无法重放）'
    };
    return skipped;
  }
  const plan: ReplayRequestPlan = buildReplayRequest(record, reqBody);
  const headerMap: Record<string, string> = {};
  for (let i = 0; i < plan.headers.length; i++) {
    headerMap[plan.headers[i].name] = plan.headers[i].value;
  }
  const client: http.HttpRequest = http.createHttp();
  const startedAt: number = Date.now();
  try {
    const options: http.HttpRequestOptions = {
      method: toHttpMethod(plan.method),
      header: headerMap,
      connectTimeout: 10000,
      readTimeout: 15000,
      expectDataType: http.HttpDataType.STRING
    };
    if (plan.body.length > 0 && plan.method !== 'GET' && plan.method !== 'HEAD') {
      options.extraData = plan.body;
    }
    const resp: http.HttpResponse = await client.request(plan.url, options);
    const durationMs: number = Math.max(0, Date.now() - startedAt);
    const raw: string = typeof resp.result === 'string' ? resp.result : JSON.stringify(resp.result);
    const preview: string = raw.length > REPLAY_PREVIEW_LIMIT
      ? `${raw.substring(0, REPLAY_PREVIEW_LIMIT)}… (已截断)`
      : raw;
    const out: MitmReplayResult = {
      ok: true,
      status: resp.responseCode,
      durationMs: durationMs,
      preview: preview,
      error: ''
    };
    return out;
  } catch (err) {
    const durationMs: number = Math.max(0, Date.now() - startedAt);
    const msg: string = err instanceof Error ? err.message : String(err);
    const failed: MitmReplayResult = {
      ok: false,
      status: 0,
      durationMs: durationMs,
      preview: '',
      error: msg
    };
    return failed;
  } finally {
    try {
      client.destroy();
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}
