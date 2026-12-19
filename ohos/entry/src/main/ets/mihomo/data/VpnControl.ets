/**
 * VPN 开关的唯一实现：仪表页与请求页都调用这里，避免两页各写一份启动/停止流程。
 *
 * 启动前必须先释放页面进程里残留的 MITM 监听（K22：扩展会绑定同一端口），
 * 启动后轮询控制端口 /version 直到内核以同一 secret 应答。
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from './MihomoApi';
import { requestMihomo } from '../core/MihomoSession';
import { proxyStatus, stopProxy } from './MitmApi';
import { releaseBeforeVpnStart } from './MitmOwnership';

export interface VpnToggleOutcome {
  ok: boolean;
  /** 页面状态文案：运行中 / 启动中 / 已停止 / 启动失败 / 停止失败。 */
  state: string;
  detail: string;
}

/** 内核应答 /version 的最长等待：60 × 500 ms = 30 s。 */
const READY_POLL_ROUNDS: number = 60;
const READY_POLL_INTERVAL_MS: number = 500;

export async function startMihomoVpn(
  ctx: common.UIAbilityContext,
  api: MihomoApi
): Promise<VpnToggleOutcome> {
  try {
    const own = proxyStatus();
    let prefix: string = '';
    if (releaseBeforeVpnStart(own !== null && own.running)) {
      const stopped = stopProxy();
      if (!stopped.ok) {
        throw new Error(`页面 MITM 代理停止失败：${stopped.error}`);
      }
      prefix = '已释放页面 MITM 代理端口，';
    }
    await requestMihomo(ctx, true);
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', true);
    let ready: boolean = false;
    for (let i = 0; i < READY_POLL_ROUNDS; i++) {
      await new Promise<void>((done: () => void) => {
        setTimeout(done, READY_POLL_INTERVAL_MS);
      });
      const probe = await api.getVersion();
      if (probe.ok) {
        ready = true;
        break;
      }
    }
    if (ready) {
      return {
        ok: true,
        state: '运行中',
        detail: `${prefix}mihomo VPN 已启动；连接表随流量实时刷新`
      };
    }
    return {
      ok: true,
      state: '启动中',
      detail: `${prefix}内核尚未应答控制端口（扩展可能还在初始化），稍后自动刷新`
    };
  } catch (err) {
    return {
      ok: false,
      state: '启动失败',
      detail: err instanceof Error ? err.message : String(err)
    };
  }
}

export async function stopMihomoVpn(ctx: common.UIAbilityContext): Promise<VpnToggleOutcome> {
  try {
    await requestMihomo(ctx, false);
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
    return {
      ok: true,
      state: '已停止',
      detail: '已请求停止 VPN；扩展在 onDestroy 中停止内核'
    };
  } catch (err) {
    return {
      ok: false,
      state: '停止失败',
      detail: err instanceof Error ? err.message : String(err)
    };
  }
}
