/**
 * VPN 开关的唯一实现：仪表页与请求页都调用这里，避免两页各写一份启动/停止流程。
 *
 * 启动前必须先释放页面进程里残留的 MITM 监听（K22：扩展会绑定同一端口），
 * 启动后检查控制端口及 TUN 状态，失败时回收未完成的会话。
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

/** 最多探测 60 轮，每轮间隔 500 ms，另加控制端口请求耗时。 */
const READY_POLL_ROUNDS: number = 60;
const READY_POLL_INTERVAL_MS: number = 500;
let toggleGeneration: number = 0;

function cancelledStart(): VpnToggleOutcome {
  return { ok: false, state: '已取消', detail: '启动请求已被后续 VPN 操作取消' };
}

export async function startMihomoVpn(
  ctx: common.UIAbilityContext,
  api: MihomoApi
): Promise<VpnToggleOutcome> {
  const generation: number = ++toggleGeneration;
  let requested: boolean = false;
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
    if (generation !== toggleGeneration) return cancelledStart();
    await requestMihomo(ctx, true);
    if (generation !== toggleGeneration) return cancelledStart();
    requested = true;
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
    let ready: boolean = false;
    for (let i = 0; i < READY_POLL_ROUNDS; i++) {
      await new Promise<void>((done: () => void) => {
        setTimeout(done, READY_POLL_INTERVAL_MS);
      });
      if (generation !== toggleGeneration) return cancelledStart();
      const probe = await api.getVersion();
      if (probe.ok) {
        const config = await api.getConfigs();
        if (config.ok && config.data?.tun?.enable === true) {
          ready = true;
          break;
        }
      }
    }
    if (generation !== toggleGeneration) return cancelledStart();
    if (ready) {
      AppStorage.setOrCreate<boolean>('mihomoTunnelActive', true);
      return {
        ok: true,
        state: '运行中',
        detail: `${prefix}mihomo VPN 已启动；连接表随流量实时刷新`
      };
    }
    throw new Error(`${prefix}等待 VPN 就绪超时，控制端口或 TUN 未就绪`);
  } catch (err) {
    if (generation !== toggleGeneration) return cancelledStart();
    let detail: string = err instanceof Error ? err.message : String(err);
    if (requested) {
      AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
      try {
        await requestMihomo(ctx, false);
      } catch (cleanupError) {
        detail += `；回收 VPN 失败：${cleanupError instanceof Error ? cleanupError.message : String(cleanupError)}`;
      }
    }
    return {
      ok: false,
      state: '启动失败',
      detail: detail
    };
  }
}

export async function stopMihomoVpn(ctx: common.UIAbilityContext): Promise<VpnToggleOutcome> {
  ++toggleGeneration;
  try {
    await requestMihomo(ctx, false);
    AppStorage.setOrCreate<boolean>('mihomoTunnelActive', false);
    return {
      ok: true,
      state: '已停止',
      detail: '已停止 TUN 并结束 VPN 扩展'
    };
  } catch (err) {
    return {
      ok: false,
      state: '停止失败',
      detail: err instanceof Error ? err.message : String(err)
    };
  }
}
