export interface MitmBridgeResult<T> {
  ok: boolean;
  error: string;
  value?: T;
}
export const start: (configJson: string) => MitmBridgeResult<string>;
export const stop: () => MitmBridgeResult<void>;
export const statusJson: () => MitmBridgeResult<string>;
export const recentJson: (limit: number) => MitmBridgeResult<string>;
export const caPath: () => MitmBridgeResult<string>;
export const cleanBodies: (keep: number) => MitmBridgeResult<number>;
export const lastError: () => MitmBridgeResult<string>;
