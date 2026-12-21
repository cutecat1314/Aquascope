import core from 'libaquascope_core.so';
import certificateManager from '@ohos.security.certManager';

export interface NativeDispatchResult {
  ok: boolean;
  output: string;
  error: string;
}

export interface NativeCommandPush {
  id: number;
  enabled: boolean;
}

export class NativeCore {
  private static ready: boolean = false;
  private static initializationError: string = '';
  /** Advanced by shutdown() so an initialization that lands late is discarded. */
  private static epoch: number = 0;

  private static certificateDirectory(): string {
    // The certificate store path exists since API 18, below the API 20 floor.
    // Guard anyway so an older or trimmed system keeps the default OpenSSL
    // trust paths instead of failing the whole native initialization.
    let caDirectory: string = '';
    if (typeof certificateManager.getCertificateStorePath === 'function') {
      try {
        caDirectory = certificateManager.getCertificateStorePath({
          certType: certificateManager.CertType.CA_CERT_SYSTEM
        });
      } catch (error) {
        caDirectory = '';
      }
    }
    return caDirectory;
  }

  private static accept(raw: string): boolean {
    const result: NativeDispatchResult = JSON.parse(raw) as NativeDispatchResult;
    NativeCore.ready = result.ok;
    NativeCore.initializationError = result.ok ? '' : (result.error || 'native_initialization_failed');
    return result.ok;
  }

  static initialize(supportRoot: string): boolean {
    if (NativeCore.ready) {
      return true;
    }
    if (supportRoot.length === 0) {
      return false;
    }
    try {
      return NativeCore.accept(core.initialize(supportRoot, NativeCore.certificateDirectory()) as string);
    } catch (error) {
      NativeCore.ready = false;
      NativeCore.initializationError = (error as Error).message || 'native_initialization_failed';
      return false;
    }
  }

  /**
   * Builds the native backend on the N-API worker thread. The brand launch
   * motion is the first frame and must not wait for the backend's storage
   * recovery, so the UI thread only awaits the result. Cores without the async
   * export fall back to the synchronous initializer.
   */
  static initializeAsync(supportRoot: string): Promise<boolean> {
    if (NativeCore.ready) {
      return Promise.resolve(true);
    }
    if (supportRoot.length === 0) {
      return Promise.resolve(false);
    }
    const nativeCore = core as Record<string, Object>;
    if (typeof nativeCore.initializeAsync !== 'function') {
      return Promise.resolve(NativeCore.initialize(supportRoot));
    }
    const epoch: number = NativeCore.epoch;
    try {
      const pending: Promise<string> =
        nativeCore.initializeAsync(supportRoot, NativeCore.certificateDirectory()) as Promise<string>;
      return pending.then((raw: string): boolean => {
        if (epoch !== NativeCore.epoch) return false;
        return NativeCore.accept(raw);
      }).catch((error: Error): boolean => {
        if (epoch !== NativeCore.epoch) return false;
        NativeCore.ready = false;
        NativeCore.initializationError = error.message || 'native_initialization_failed';
        return false;
      });
    } catch (error) {
      NativeCore.ready = false;
      NativeCore.initializationError = (error as Error).message || 'native_initialization_failed';
      return Promise.resolve(false);
    }
  }

  static available(): boolean {
    return NativeCore.ready;
  }

  static invoke(method: string, payload: string): NativeDispatchResult {
    if (!NativeCore.ready) {
      return { ok: false, output: '', error: NativeCore.initializationError || 'native_not_initialized' };
    }
    try {
      const raw: string = core.dispatch(method, payload) as string;
      return JSON.parse(raw) as NativeDispatchResult;
    } catch (error) {
      return { ok: false, output: '', error: 'native_dispatch_failed' };
    }
  }

  static async invokeAsync(method: string, payload: string): Promise<NativeDispatchResult> {
    if (!NativeCore.ready) {
      return { ok: false, output: '', error: NativeCore.initializationError || 'native_not_initialized' };
    }
    try {
      const raw: string = await core.dispatchAsync(method, payload) as string;
      return JSON.parse(raw) as NativeDispatchResult;
    } catch (error) {
      return { ok: false, output: '', error: 'native_dispatch_failed' };
    }
  }

  static setCommandListener(listener: ((command: NativeCommandPush) => void) | null): boolean {
    if (!NativeCore.ready) return false;
    try {
      // The native module keeps at most one TSFN. null releases it. Older
      // packaged cores without this export simply fall back to snapshot polls.
      const nativeCore = core as Record<string, Object>;
      if (typeof nativeCore.setCommandListener !== 'function') return false;
      const raw: string = listener === null
        ? (nativeCore.setCommandListener(null) as string)
        : (nativeCore.setCommandListener((command: NativeCommandPush): void => {
            try {
              listener(command);
            } catch (error) {
              // A listener failure must not unwind into the N-API callback.
            }
          }) as string);
      const result = JSON.parse(raw) as NativeDispatchResult;
      return result.ok;
    } catch (error) {
      return false;
    }
  }

  static shutdown(): void {
    NativeCore.epoch++;
    if (NativeCore.ready) {
      try {
        core.shutdown();
      } catch (error) {
      }
    }
    NativeCore.ready = false;
    // Clear a failed initialization diagnostic too, otherwise the next retry
    // can observe the previous failure before initialize() updates it.
    NativeCore.initializationError = '';
  }
}
