/**
 * User-facing copy for the VPN state machine (design document §文案规范·状态文案).
 *
 * The kernel/VpnControl states stay untouched: `运行中` / `启动中` / `检查中` /
 * `已停止` / `启动失败` / `停止失败` / `错误` are implementation values that other
 * modules and logs already depend on. Only the dashboard renders this vocabulary.
 */

export type VpnTone = 'success' | 'warning' | 'error' | 'idle';

/** Maps an internal state to the documented user-facing label. */
export function vpnStatusLabel(state: string): string {
  if (state === '运行中') {
    return '已连接';
  }
  if (state === '启动中') {
    return '正在连接';
  }
  if (state === '已停止') {
    return '未连接';
  }
  if (state === '检查中') {
    return '正在检查配置';
  }
  if (state === '启动失败') {
    return '连接失败';
  }
  // The spec has no dedicated copy for a failed teardown; "断开失败" is added
  // rather than reusing "连接失败", which would describe the opposite action.
  if (state === '停止失败') {
    return '断开失败';
  }
  if (state === '错误') {
    return '状态异常';
  }
  return state;
}

/** Tone used for the state text; colours come from the existing theme tokens. */
export function vpnTone(state: string): VpnTone {
  if (state === '运行中') {
    return 'success';
  }
  if (state === '启动中' || state === '检查中') {
    return 'warning';
  }
  if (state === '启动失败' || state === '停止失败' || state === '错误') {
    return 'error';
  }
  return 'idle';
}

/**
 * Brand pulse phase for the connect button, following the documented state
 * table. `transferring` and `disconnecting` come from the live traffic and
 * from the teardown request; the kernel states are the existing ones.
 */
export function vpnPulsePhase(state: string, transferring: boolean, disconnecting: boolean): string {
  if (disconnecting) {
    return 'disconnecting';
  }
  if (state === '运行中') {
    return transferring ? 'transfer' : 'standby';
  }
  if (state === '启动中' || state === '检查中') {
    return 'connecting';
  }
  if (state === '启动失败' || state === '停止失败' || state === '错误') {
    return 'error';
  }
  return 'idle';
}
