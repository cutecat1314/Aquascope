export interface BridgeResult<T> {
  ok: boolean;
  error: string;
  value?: T;
}
export const version: () => BridgeResult<string>;
export const buildInfo: () => BridgeResult<string>;
export const init: (homeDir: string) => BridgeResult<void>;
export const start: (configYaml: string) => BridgeResult<void>;
export const stop: () => BridgeResult<void>;
export const isRunning: () => BridgeResult<boolean>;
export const setLogLevel: (level: number) => BridgeResult<void>;
export const scriptExec: (input: string) => BridgeResult<string>;
export const scriptInstall: (enginePath: string) => BridgeResult<void>;
