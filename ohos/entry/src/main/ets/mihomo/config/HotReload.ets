/**
 * Hot-reload prerequisites for the UI process.
 *
 * A whole-config reload (module rules, subscription, DNS edit) has to hand the
 * kernel a candidate with the runtime placeholders already rendered, and the tun
 * block of that candidate must be identical to the running one. The secret comes
 * from the asset store; the tun fd comes from the runtime record the VPN
 * extension writes at every start (data/RuntimeRecord.ets).
 *
 * When either is missing the caller must not reload: the kernel would answer 400
 * for an unrendered `__TUN_FD__`, or tear the TUN down for a changed fd. The
 * caller reports `reason` and leaves the running configuration alone.
 */
import { common } from '@kit.AbilityKit';
import {
  ReloadOptions,
  SECRET_PLACEHOLDER,
  TUN_FD_PLACEHOLDER
} from './ConfigReload';
import { KernelRuntimeRecord, readRuntimeRecord } from '../data/RuntimeRecord';
import { DeviceReloadIo, kernelHomeDir } from '../data/ConfigFiles';
import { loadControllerSecret } from '../core/MihomoController';

export interface HotReload {
  ok: boolean;
  reason: string;
  options: ReloadOptions;
}

/** Same substitution MihomoController.renderConfig applies before mihomo_start. */
export function renderCandidate(text: string, secret: string, tunFd: number): string {
  return text
    .replaceAll(SECRET_PLACEHOLDER, secret)
    .replaceAll(TUN_FD_PLACEHOLDER, `${tunFd}`);
}

export function hotReloadOptions(secret: string, record: KernelRuntimeRecord | null): HotReload {
  if (secret.length === 0) {
    const missingSecret: HotReload = {
      ok: false,
      reason: '未找到控制器 secret，热加载需要重启 VPN',
      options: {}
    };
    return missingSecret;
  }
  if (record === null) {
    const missingRecord: HotReload = {
      ok: false,
      reason: '未找到内核运行信息（tun fd），热加载需要重启 VPN',
      options: {}
    };
    return missingRecord;
  }
  const tunFd: number = record.tunFd;
  const options: ReloadOptions = {
    render: (text: string): string => renderCandidate(text, secret, tunFd)
  };
  const ready: HotReload = { ok: true, reason: '', options: options };
  return ready;
}

export async function loadHotReload(context: common.Context): Promise<HotReload> {
  let secret: string = '';
  try {
    secret = await loadControllerSecret(context);
  } catch (_) {
    secret = '';
  }
  const record: KernelRuntimeRecord | null = readRuntimeRecord(new DeviceReloadIo(),
    kernelHomeDir(context.filesDir));
  return hotReloadOptions(secret, record);
}
