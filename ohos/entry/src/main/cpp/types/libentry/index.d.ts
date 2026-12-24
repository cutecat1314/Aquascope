export interface ScriptBridgeResult {
  ok: boolean;
  error: string;
  value?: string;
}

export const sendTunFd: (sockPath: string, fd: number, timeoutMs?: number) => number;
export const quickStart: (initParams: string, params: string, stateParams: string, port?: number) => boolean;
export const invokeAction: (json: string, port?: number) => boolean;
export const invokeActionBuffered: (json: string) => boolean;
export const pollEvents: () => string;
export const setRemoteMode: (on: number | boolean) => boolean;
export const startListener: () => boolean;
export const stopListener: () => boolean;
export const getConfig: (jsonOrPath: string) => string;
export const getTraffic: () => string;
export const getTotalTraffic: () => string;
export const setState: (json: string) => boolean;
export const getRunTime: () => string;
export const getCurrentProfileName: () => string;
export const getAndroidVpnOptions: () => string;
export const updateDns: (dnsList: string) => boolean;
export const networkChanged: () => boolean;
export const suspend: (suspended: boolean | number) => boolean;
export const setScreenState: (on: boolean | number) => boolean;
export const forceGc: () => boolean;
export const updateNetworkKey: (key: string) => boolean;
export const stopTun: () => boolean;
export const listenTunBridge: (sockPath: string) => number;
export const startTUN: (fd: number, protectCallback?: (fd: number) => void) => boolean;
export const freeCString: (ptr: number) => void;
export const onCoreEvent: (callback: (frame: string) => void) => boolean;
export const offCoreEvent: () => boolean;
export const scriptInstall: (enginePath: string) => ScriptBridgeResult;
export const scriptExec: (input: string) => ScriptBridgeResult;
export const isCoreAvailable: () => boolean;
export const getCoreLoadError: () => string;

interface EntryNativeModule {
  sendTunFd: (sockPath: string, fd: number, timeoutMs?: number) => number;
  quickStart: (initParams: string, params: string, stateParams: string, port?: number) => boolean;
  invokeAction: (json: string, port?: number) => boolean;
  invokeActionBuffered: (json: string) => boolean;
  pollEvents: () => string;
  setRemoteMode: (on: number | boolean) => boolean;
  startListener: () => boolean;
  stopListener: () => boolean;
  getConfig: (jsonOrPath: string) => string;
  getTraffic: () => string;
  getTotalTraffic: () => string;
  setState: (json: string) => boolean;
  getRunTime: () => string;
  getCurrentProfileName: () => string;
  getAndroidVpnOptions: () => string;
  updateDns: (dnsList: string) => boolean;
  networkChanged: () => boolean;
  suspend: (suspended: boolean | number) => boolean;
  setScreenState: (on: boolean | number) => boolean;
  forceGc: () => boolean;
  updateNetworkKey: (key: string) => boolean;
  stopTun: () => boolean;
  listenTunBridge: (sockPath: string) => number;
  startTUN: (fd: number, protectCallback?: (fd: number) => void) => boolean;
  freeCString: (ptr: number) => void;
  onCoreEvent: (callback: (frame: string) => void) => boolean;
  offCoreEvent: () => boolean;
  scriptInstall: (enginePath: string) => ScriptBridgeResult;
  scriptExec: (input: string) => ScriptBridgeResult;
  isCoreAvailable: () => boolean;
  getCoreLoadError: () => string;
}

declare const entry: EntryNativeModule;
export default entry;
