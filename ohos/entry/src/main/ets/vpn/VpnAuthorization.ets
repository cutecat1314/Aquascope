type AuthorizationCallback = (granted: boolean) => void;

interface VpnAuthorizationObserver {
  onAuthorizationResult(callback: AuthorizationCallback): void;
  offAuthorizationResult(callback?: AuthorizationCallback): void;
}

interface VpnAuthorizationExports {
  createVpnObserver?: () => VpnAuthorizationObserver;
}

interface VpnAuthorizationModule extends VpnAuthorizationExports {
  default?: VpnAuthorizationExports;
  vpnExtension?: VpnAuthorizationExports;
}

/**
 * Process-lifetime retention of the system VpnObserver.
 *
 * The NAPI finalizer installed by `createVpnObserver` runs on the UI thread and
 * synchronously calls `EventManager::DeleteAllListener()`, which takes an
 * unbounded shared_mutex write lock. Releasing the last JS reference right
 * after the tunnel comes up lets an idle GC finalize the observer and freeze the
 * main thread: the 2026-12-12 device run produced `THREAD_BLOCK_6S` (7.2 s in
 * `uv_io_cb`) and the process was killed. One observer is therefore kept alive
 * for the whole process and reused by later sessions; only the authorization
 * callback is detached in `stop()`.
 */
let processObserver: VpnAuthorizationObserver | null = null;

/**
 * API 26 authorization observer loaded lazily. Dynamic import avoids both
 * static-namespace ArkTS errors and high-version warnings on API 20-25.
 * One instance belongs to the UI ability and callbacks are scoped by token.
 */
export class VpnAuthorization {
  private observer: VpnAuthorizationObserver | null = null;
  private callback: AuthorizationCallback | null = null;
  private generation: number = 0;
  private activeToken: number = -1;
  private attached: boolean = false;

  async start(token: number, onDenied: () => void): Promise<boolean> {
    this.stop();
    const generation: number = this.generation;
    let observer: VpnAuthorizationObserver | null = processObserver;
    if (observer === null) {
      observer = await this.createObserver(generation);
      if (observer === null) return false;
    }
    const callback: AuthorizationCallback = (granted: boolean): void => {
      if (token !== this.activeToken || granted) return;
      // Detach before notifying so a synchronous callback during registration
      // is also cleaned up exactly once.
      this.stop();
      onDenied();
    };
    // Publish the session before registration: the system may invoke the
    // callback synchronously from onAuthorizationResult.
    this.observer = observer;
    this.callback = callback;
    this.activeToken = token;
    this.attached = true;
    try {
      observer.onAuthorizationResult(callback);
    } catch (_) {
      if (this.observer === observer) this.stop();
      return false;
    }
    if (generation !== this.generation || this.activeToken !== token) {
      // A stop/restart superseded this session while registering; the retained
      // observer must not keep a callback that belongs to the stale session.
      if (this.attached) {
        this.attached = false;
        try {
          observer.offAuthorizationResult(callback);
        } catch (_) {
          // Ability teardown may already have released the system listener.
        }
      }
      return false;
    }
    return true;
  }

  stop(): void {
    this.generation++;
    this.activeToken = -1;
    const observer: VpnAuthorizationObserver | null = this.observer;
    const callback: AuthorizationCallback | null = this.callback;
    const attached: boolean = this.attached;
    this.observer = null;
    this.callback = null;
    this.attached = false;
    if (observer === null || !attached) return;
    try {
      observer.offAuthorizationResult(callback ?? undefined);
    } catch (_) {
      // Ability teardown may already have released the system observer.
    }
  }

  /**
   * Creates the single process observer. Returns the instance another start
   * already created instead of adding a second native observer whose eventual
   * finalizer would hit the same system lock.
   */
  private async createObserver(generation: number): Promise<VpnAuthorizationObserver | null> {
    try {
      const imported: Object = await import('@ohos.net.vpnExtension');
      if (generation !== this.generation) return null;
      const module: VpnAuthorizationModule = imported as VpnAuthorizationModule;
      const exports: VpnAuthorizationExports =
        typeof module.createVpnObserver === 'function' ? module :
        (module.default !== undefined ? module.default :
        (module.vpnExtension !== undefined ? module.vpnExtension : module));
      if (typeof exports.createVpnObserver !== 'function') return null;
      const existing: VpnAuthorizationObserver | null = processObserver;
      if (existing !== null) return existing;
      const created: VpnAuthorizationObserver = exports.createVpnObserver();
      processObserver = created;
      return created;
    } catch (_) {
      // API 20-25 or a restricted ability runtime keeps the legacy timeout path.
      return null;
    }
  }
}
