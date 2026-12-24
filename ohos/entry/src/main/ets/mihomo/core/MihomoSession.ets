/**
 * Unified VPN session persistence & start/stop entrypoint backed by CoreManager
 * (main-process libmeta.so + AquascopeVpnAbility abstract-socket TUN fd handover).
 */
import { preferences } from '@kit.ArkData';
import { vpnExtension } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { CoreManager } from './CoreManager';

const RUN_REQUESTED = 'mihomo.run.requested';
let generation: number = 0;
let operation: Promise<void> = Promise.resolve();
let requestedRunning: boolean = false;

/** Last persisted run intent issued (or restored) by this process; synchronous UI hint. */
export function mihomoRequested(): boolean {
  return requestedRunning;
}

/** API 26 capability probe: VPN extension control stays optional below the floor. */
function extensionAvailable(): boolean {
  return typeof vpnExtension.startVpnExtensionAbility === 'function' &&
    typeof vpnExtension.stopVpnExtensionAbility === 'function';
}

/** Persist intent before IPC: an explicit stop wins even if stopping the extension fails. */
export async function requestMihomo(context: common.UIAbilityContext, running: boolean): Promise<void> {
  const token: number = ++generation;
  requestedRunning = running;
  const next: Promise<void> = operation.then(async (): Promise<void> => {
    const store = await preferences.getPreferences(context, 'mihomo');
    await store.put(RUN_REQUESTED, running ? 'true' : 'false');
    await store.flush();
    if (!extensionAvailable()) { throw new Error('vpn_extension_unavailable'); }
    if (token !== generation && running) { return; }
    if (running) {
      await CoreManager.getInstance().startVpn(context);
    } else {
      await CoreManager.getInstance().stopVpn(context);
    }
  });
  operation = next.catch(() => {});
  return next;
}

/** Called only on an ordinary application launch; never after a developer command. */
export async function restoreMihomo(context: common.UIAbilityContext): Promise<boolean> {
  const token: number = generation;
  const next: Promise<boolean> = operation.then(async (): Promise<boolean> => {
    const store = await preferences.getPreferences(context, 'mihomo');
    const requested = await store.get(RUN_REQUESTED, 'false');
    if (token !== generation || requested !== 'true') { return false; }
    requestedRunning = true;
    if (!extensionAvailable()) { throw new Error('vpn_extension_unavailable'); }
    await CoreManager.getInstance().startVpn(context);
    return true;
  });
  operation = next.then(() => {}).catch(() => {});
  return next;
}
