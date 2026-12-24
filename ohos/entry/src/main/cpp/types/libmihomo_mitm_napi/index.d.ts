export interface MitmBridgeResult {
  ok: boolean;
  error: string;
  value?: string;
}

export const start: (configJson: string) => MitmBridgeResult;
export const stop: () => MitmBridgeResult;
export const statusJson: () => MitmBridgeResult;
export const recentJson: (limit: number) => MitmBridgeResult;
export const ensureCa: (caDir: string) => MitmBridgeResult;
export const caPath: () => MitmBridgeResult;
export const cleanBodies: (keep: number) => MitmBridgeResult;
export const bodyPreviewJson: (requestJson: string) => MitmBridgeResult;
export const lastError: () => MitmBridgeResult;

interface MitmNativeModule {
  start: (configJson: string) => MitmBridgeResult;
  stop: () => MitmBridgeResult;
  statusJson: () => MitmBridgeResult;
  recentJson: (limit: number) => MitmBridgeResult;
  ensureCa: (caDir: string) => MitmBridgeResult;
  caPath: () => MitmBridgeResult;
  cleanBodies: (keep: number) => MitmBridgeResult;
  bodyPreviewJson: (requestJson: string) => MitmBridgeResult;
  lastError: () => MitmBridgeResult;
}

declare const mitm: MitmNativeModule;
export default mitm;
