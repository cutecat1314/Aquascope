/**
 * Thin ArkTS wrapper over the NAPI bridge (bridge/napi/mihomo_bridge.cpp).
 *
 * Every call returns a BridgeResult instead of throwing, so the UI and the VPN
 * ability can show the kernel's own error text (for example a YAML parse
 * failure) rather than an opaque NAPI exception.
 */
import bridge from 'libmihomo_napi.so';

export interface BridgeResult<T> {
  ok: boolean;
  error: string;
  value?: T;
}

/** Kernel version reported by the .so, e.g. "v1.19.35 meta=true". */
export function kernelVersion(): BridgeResult<string> {
  return bridge.version() as BridgeResult<string>;
}

/** Version plus build time and the build tag, for the diagnostics page. */
export function kernelBuildInfo(): BridgeResult<string> {
  return bridge.buildInfo() as BridgeResult<string>;
}

/** Prepares the kernel home directory. Must succeed before start(). */
export function kernelInit(homeDir: string): BridgeResult<void> {
  return bridge.init(homeDir) as BridgeResult<void>;
}

/** Applies a full YAML document; calling it again hot-reloads. */
export function kernelStart(configYaml: string): BridgeResult<void> {
  return bridge.start(configYaml) as BridgeResult<void>;
}

/** Shuts the kernel down (listeners, TUN, providers). */
export function kernelStop(): BridgeResult<void> {
  return bridge.stop() as BridgeResult<void>;
}

/** True while a configuration is applied. */
export function kernelIsRunning(): boolean {
  const result = bridge.isRunning() as BridgeResult<boolean>;
  return result.ok && result.value === true;
}

/** 0=info 1=warning 2=error 3=debug 4=silent. */
export function kernelSetLogLevel(level: number): BridgeResult<void> {
  return bridge.setLogLevel(level) as BridgeResult<void>;
}

/**
 * Runs one Surge-compatible script against a request/response model.
 *
 * The kernel has no MITM and no script config section, so this is an isolated
 * contract trial: the caller supplies the model JSON and receives a decision
 * JSON. It never touches the tunnel. `$httpClient` is disabled inside this
 * path (see script.NopHost) so a trial cannot bypass the proxy.
 */
export function scriptExec(input: string): BridgeResult<string> {
  return bridge.scriptExec(input) as BridgeResult<string>;
}

/**
 * Loads the on-demand script engine (libmihomo_script.so) from an absolute
 * path. The ArkTS side downloads the file and verifies its SHA-256 first; until
 * this succeeds every scriptExec returns "script engine not installed".
 */
export function scriptInstall(enginePath: string): BridgeResult<void> {
  return bridge.scriptInstall(enginePath) as BridgeResult<void>;
}
