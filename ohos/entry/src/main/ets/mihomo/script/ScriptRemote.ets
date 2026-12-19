/**
 * 远程 script-path 下载器（设备实现）。
 *
 * 只接受 https:// 的远程脚本，整份以文本（UTF-8）读入；大小上限与缓存回退
 * 由 `stageRemoteScript` 在 ScriptRun.ets 里统一判定。超时与失败都转成
 * 明确错误文本返回，不抛给调用方。
 */
import http from '@ohos.net.http';
import { ScriptFetcher, ScriptFetchResult } from './ScriptRun';

export const REMOTE_SCRIPT_CONNECT_TIMEOUT_MS: number = 15000;
export const REMOTE_SCRIPT_READ_TIMEOUT_MS: number = 30000;

export class DeviceScriptFetcher implements ScriptFetcher {
  async fetch(url: string): Promise<ScriptFetchResult> {
    if (!url.trim().startsWith('https://')) {
      return { ok: false, text: '', error: '远程 script-path 只支持 https://' };
    }
    const client = http.createHttp();
    try {
      const response = await client.request(url.trim(), {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: REMOTE_SCRIPT_CONNECT_TIMEOUT_MS,
        readTimeout: REMOTE_SCRIPT_READ_TIMEOUT_MS,
      });
      if (response.responseCode !== 200) {
        return { ok: false, text: '', error: `下载失败：HTTP ${response.responseCode}` };
      }
      const result = response.result;
      if (typeof result !== 'string') {
        return { ok: false, text: '', error: '下载内容不是文本' };
      }
      if (result.length === 0) {
        return { ok: false, text: '', error: '下载内容为空' };
      }
      return { ok: true, text: result, error: '' };
    } catch (err) {
      return { ok: false, text: '', error: `下载异常：${err instanceof Error ? err.message : String(err)}` };
    } finally {
      client.destroy();
    }
  }
}
