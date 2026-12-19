/**
 * Who may own the MITM listener (KNOWN-ISSUES K22).
 *
 * The loopback proxy lives behind an NAPI bridge whose records are per process, so a
 * listener started by the UI process is invisible to the VPN extension and vice versa.
 * Only the extension can inject the kernel rules that point at the listener, and it can
 * only do that while it starts the kernel. Two rules keep the port from being held by the
 * wrong process:
 *
 *   * the page never starts its own listener while the kernel is reachable - the
 *     extension owns the listener for a running tunnel and the preference is applied on
 *     the next VPN start (`defer`);
 *   * the page releases its own listener before it asks for a VPN session, because the
 *     extension cannot bind the port otherwise and would silently inject no rule.
 *   * a listener found in the UI process while a tunnel is already running is released
 *     on page load and on refresh, which covers VPN sessions the page did not start
 *     itself (extension self-recovery).
 *
 * Everything here is pure so the host tests can pin the behaviour without a device.
 */

/** Start a standalone listener in the UI process (no tunnel is running). */
export const MITM_ACTION_START: string = 'start';
/** Persist the preference only; the extension owns the listener of a running tunnel. */
export const MITM_ACTION_DEFER: string = 'defer';
/** Stop the page's own listener. */
export const MITM_ACTION_STOP: string = 'stop';

/**
 * The action a toggle takes. `kernelRunning` is "the controller answered", i.e. a
 * tunnel session owns (or is about to own) the listener.
 */
export function pageToggleAction(on: boolean, kernelRunning: boolean): string {
  if (!on) {
    return MITM_ACTION_STOP;
  }
  return kernelRunning ? MITM_ACTION_DEFER : MITM_ACTION_START;
}

/** The status line for an action; `kernelRunning` only changes the stop wording. */
export function toggleActionMessage(action: string, kernelRunning: boolean): string {
  if (action === MITM_ACTION_START) {
    return '代理已启动；规则在下一次重启 VPN 后生效';
  }
  if (action === MITM_ACTION_DEFER) {
    return '已保存；VPN 运行中，代理由 VPN 扩展托管，重启 VPN 后生效';
  }
  return kernelRunning
    ? '已保存；VPN 运行中的代理由扩展托管，重启 VPN 后停止解密'
    : '代理已停止';
}

/**
 * True when the page has to stop its own listener before requesting a VPN session:
 * the extension binds the same port and would otherwise fail to start its proxy and
 * inject no rule at all.
 */
export function releaseBeforeVpnStart(proxyRunning: boolean): boolean {
  return proxyRunning;
}

/** Extra wording when a deferred toggle finds the page's own listener still running. */
export function deferHint(pageProxyRunning: boolean): string {
  return pageProxyRunning ? '；页面代理会在下次启动 VPN 前释放端口' : '';
}

/**
 * True when a listener left over in the UI process has to be given back because a
 * tunnel is running: it holds the port the extension needs, so the extension could not
 * have injected its rules. This covers VPN sessions the page did not start itself
 * (extension self-recovery), where `releaseBeforeVpnStart` never ran.
 */
export function shouldReleaseForKernel(kernelRunning: boolean, pageProxyRunning: boolean): boolean {
  return kernelRunning && pageProxyRunning;
}

/** Notice shown after the page gave its port back to a running tunnel. */
export function reconcileMessage(): string {
  return '检测到 VPN 运行中，已释放页面代理端口（代理由 VPN 扩展托管）';
}

/** Nobody listens on the MITM port. */
export const MITM_OWNER_NONE: string = 'none';
/** The page's own proxy (this process) listens. */
export const MITM_OWNER_PAGE: string = 'page';
/** The VPN extension's proxy listens: the page can neither stop nor restart it. */
export const MITM_OWNER_EXTENSION: string = 'extension';
/** Both processes hold the port; the page has to release its listener. */
export const MITM_OWNER_CONFLICT: string = 'conflict';

/**
 * Who holds the listener, from the three facts the page can observe: its own
 * proxy (this process's NAPI instance), whether a tunnel session answers, and
 * whether the loopback port accepts connections - the only signal that crosses
 * the process boundary. A tunnel without a listener is capture switched off.
 */
export function listenerOwner(kernelRunning: boolean, pageProxyRunning: boolean,
  listenerUp: boolean): string {
  if (pageProxyRunning) {
    return kernelRunning ? MITM_OWNER_CONFLICT : MITM_OWNER_PAGE;
  }
  return kernelRunning && listenerUp ? MITM_OWNER_EXTENSION : MITM_OWNER_NONE;
}

/**
 * The standing notice for an owner state. The extension-owned case is a
 * read-only degrade: the page cannot stop a listener in another process, so it
 * says who holds it and how capture is switched off.
 */
export function ownershipNotice(owner: string): string {
  if (owner === MITM_OWNER_EXTENSION) {
    return 'VPN 运行中：解密监听由 VPN 扩展进程托管，本页不能启停它；要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。';
  }
  if (owner === MITM_OWNER_CONFLICT) {
    return '页面代理与 VPN 扩展争用同一端口，正在释放页面代理。';
  }
  return '';
}

/** Status line while the extension holds the listener ('' otherwise). */
export function ownedStatusLine(owner: string, port: number): string {
  return owner === MITM_OWNER_EXTENSION ? `运行中 127.0.0.1:${port}（VPN 扩展进程托管）` : '';
}
