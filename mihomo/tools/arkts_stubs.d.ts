// Type stubs for the static ArkTS check (tools/typecheck_arkts.ps1).
//
// These are NOT the HarmonyOS SDK declarations: they only describe the small
// surface the mihomo ArkTS layer touches, so `tsc` can catch our own mistakes
// (wrong field names, missing await, undefined helpers). Every member here was
// copied from the installed SDK d.ts files, so a method that does not exist in
// the SDK will not appear here either.

declare const console: {
  info(...args: Object[]): void;
  error(...args: Object[]): void;
  warn(...args: Object[]): void;
};
declare function setInterval(callback: () => void, delay: number): number;
declare function clearInterval(timer: number): void;
declare function setTimeout(callback: () => void, delay: number): number;
declare function clearTimeout(timer: number): void;
declare function canIUse(syscap: string): boolean;
// component/common_ts_ets_api.d.ts:29 (global AppStorage): only the two static
// members the non-UI layer touches (data/VpnControl.ets). setOrCreate returns
// void in the SDK; `set` is the one that returns boolean.
declare class AppStorage {
  static get<T>(propName: string): T | undefined;
  static setOrCreate<T>(propName: string, newValue: T): void;
}

// @ohos.base: only the error shape the socket callbacks receive.
declare module '@ohos.base' {
  export interface BusinessError extends Error {
    code: number;
  }
}

// @ohos.net.socket: the loopback PATCH path in data/MihomoApi.ets. Signatures
// copied from @ohos.net.socket.d.ts (TCPSocket:1888, connect:1995, send:2034,
// close:2057, on('message'):2221, TCPSendOptions:1795).
declare module '@ohos.net.socket' {
  namespace socket {
    interface NetAddress {
      address: string;
      port: number;
      family?: number;
    }
    interface TCPConnectOptions {
      address: NetAddress;
      timeout?: number;
    }
    interface TCPSendOptions {
      data: string | ArrayBuffer;
      encoding?: string;
    }
    interface SocketMessageInfo {
      message: ArrayBuffer;
      remoteInfo: NetAddress;
    }
    interface SocketError extends Error {
      code: number;
    }
    interface TCPSocket {
      connect(options: TCPConnectOptions): Promise<void>;
      send(options: TCPSendOptions): Promise<void>;
      close(): Promise<void>;
      on(type: 'error', callback: (err: SocketError) => void): void;
      on(type: 'message', callback: (info: SocketMessageInfo) => void): void;
    }
    function constructTCPSocketInstance(): TCPSocket;
  }
  export default socket;
}

// The NAPI module is declared with its exact surface instead of `any`, so the
// check also proves that every bridge call the ArkTS layer makes exists in
// bridge/napi/mihomo_bridge.cpp.
declare module 'libmihomo_napi.so' {
  interface BridgeResult<T> {
    ok: boolean;
    error: string;
    value?: T;
  }
  interface NativeBridge {
    version(): BridgeResult<string>;
    buildInfo(): BridgeResult<string>;
    init(homeDir: string): BridgeResult<void>;
    start(configYaml: string): BridgeResult<void>;
    stop(): BridgeResult<void>;
    isRunning(): BridgeResult<boolean>;
    setLogLevel(level: number): BridgeResult<void>;
    scriptExec(input: string): BridgeResult<string>;
    scriptInstall(enginePath: string): BridgeResult<void>;
  }
  const bridge: NativeBridge;
  export default bridge;
}

// MITM proxy bridge (mitm/napi/mitm_bridge.cpp). Same result envelope as the
// kernel bridge; `value` is JSON text for status/recent and a number for
// cleanBodies.
declare module 'libmihomo_mitm_napi.so' {
  interface MitmBridgeResult<T> {
    ok: boolean;
    error: string;
    value?: T;
  }
  interface MitmNativeBridge {
    start(configJson: string): MitmBridgeResult<string>;
    stop(): MitmBridgeResult<void>;
    statusJson(): MitmBridgeResult<string>;
    recentJson(limit: number): MitmBridgeResult<string>;
    caPath(): MitmBridgeResult<string>;
    cleanBodies(keep: number): MitmBridgeResult<number>;
    lastError(): MitmBridgeResult<string>;
  }
  const bridge: MitmNativeBridge;
  export default bridge;
}

declare module '@kit.NetworkKit' {
  export namespace vpnExtension {
    type VpnExtensionContext = AppContext;
    interface VpnConnection {
      create(config: VpnConfig): Promise<number>;
      destroy(): Promise<void>;
      protect(socketFd: number): Promise<void>;
      protectProcessNet(): Promise<void>;
    }
    interface LinkAddress {
      address: { address: string; family?: number };
      prefixLength: number;
    }
    interface RouteInfo {
      interface: string;
      destination: LinkAddress;
      gateway: { address: string; family?: number };
      hasGateway: boolean;
      isDefaultRoute: boolean;
    }
    interface VpnConfig {
      vpnId?: string;
      addresses: Array<LinkAddress>;
      routes?: Array<RouteInfo>;
      dnsAddresses?: Array<string>;
      blockedApplications?: Array<string>;
      searchDomains?: Array<string>;
      mtu?: number;
      isIPv4Accepted?: boolean;
      isIPv6Accepted?: boolean;
    }
    function createVpnConnection(context: VpnExtensionContext): VpnConnection;
    function startVpnExtensionAbility(want: StartWant): Promise<void>;
    function stopVpnExtensionAbility(want: StartWant): Promise<void>;
  }
  export class VpnExtensionAbility {
    context: AppContext;
  }
  // @ohos.net.connection: the network-change watcher used by the script
  // host (createNetConnection, on('netAvailable'|'netCapabilitiesChange'|
  // 'netLost'), register/unregister) and the default-network probe in
  // script/ScriptTaskHost.ets (hasDefaultNetSync:524, getDefaultNetSync:182,
  // getNetCapabilitiesSync:349; NetBearType.BEARER_VPN=4 @since 12,
  // NetCap.NET_CAPABILITY_NOT_VPN=15).
  export namespace connection {
    interface NetHandle {
      netId: number;
    }
    interface NetCapabilityInfo {
      netHandle: NetHandle;
    }
    interface NetCapabilities {
      networkCap?: Array<NetCap>;
      bearerTypes: Array<NetBearType>;
    }
    enum NetBearType {
      BEARER_VPN = 4
    }
    enum NetCap {
      NET_CAPABILITY_NOT_VPN = 15
    }
    interface NetConnection {
      on(type: 'netAvailable', callback: (data: NetHandle) => void): void;
      on(type: 'netLost', callback: (data: NetHandle) => void): void;
      on(type: 'netCapabilitiesChange', callback: (data: NetCapabilityInfo) => void): void;
      register(callback: (err: import('@ohos.base').BusinessError) => void): void;
      unregister(callback: (err: import('@ohos.base').BusinessError) => void): void;
    }
    function createNetConnection(): NetConnection;
    function hasDefaultNetSync(): boolean;
    function getDefaultNetSync(): NetHandle;
    function getNetCapabilitiesSync(netHandle: NetHandle): NetCapabilities;
  }
}

interface StartWant {
  deviceId?: string;
  bundleName: string;
  abilityName: string;
  // @ohos.app.ability.Want.d.ts:161
  parameters?: Record<string, Object>;
}

interface AppContext {
  filesDir: string;
  resourceManager: { getRawFileContent(name: string): Promise<Uint8Array> };
  terminateSelf(): Promise<void>;
  abilityInfo: { bundleName: string };
  applicationInfo: { name: string };
  // api/application/Context.d.ts:239 (ApplicationContext is modelled as AppContext:
  // only filesDir is read from it).
  getApplicationContext(): AppContext;
}

declare module '@kit.AbilityKit' {
  export namespace common {
    type Context = AppContext;
    type UIAbilityContext = AppContext;
  }
  export type Want = StartWant;
  // @ohos.app.ability.UIAbility.d.ts:303 (declare class UIAbility extends Ability)
  // and :313 (context: UIAbilityContext).
  export class UIAbility {
    context: common.UIAbilityContext;
  }
}

// @kit.BasicServicesKit: only the warning-suppression decorator used to keep the
// compiler's syscap/version hints explicit while the calls stay guarded by
// canIUse(). Declared as `any` because the real decorator is a compiler
// directive, not a runtime function with a typeable signature.
declare module '@kit.BasicServicesKit' {
  export const SuppressWarnings: any;
  export enum SuppressWarningsType {
    SYSCAP = 'syscap',
    COMPATIBILITY = 'compatibility'
  }
}

// hvigor-generated ohos/entry/build/default/generated/profile/default/BuildProfile.ets:
// only the members DevMihomoEntry.ets reads.
declare module 'BuildProfile' {
  export default class BuildProfile {
    static readonly BUNDLE_NAME: string;
    static readonly DEBUG: boolean;
  }
}

declare module '@kit.ArkData' {
  export namespace preferences {
    interface Preferences {
      get(key: string, defValue: string): Promise<string>;
      put(key: string, value: string): Promise<void>;
      delete(key: string): Promise<void>;
      flush(): Promise<void>;
    }
    function getPreferences(context: Object, name: string): Promise<Preferences>;
  }
}

declare module '@kit.AssetStoreKit' {
  export namespace asset {
    type Value = boolean | number | Uint8Array;
    type AssetMap = Map<Tag, Value>;
    enum Tag {
      SECRET = 0x01,
      ALIAS = 0x02,
      ACCESSIBILITY = 0x03,
      RETURN_TYPE = 0x40
    }
    enum Accessibility {
      DEVICE_POWERED_ON = 0,
      DEVICE_FIRST_UNLOCKED = 1,
      DEVICE_UNLOCKED = 2
    }
    enum ReturnType {
      ALL = 0,
      ATTRIBUTES = 1
    }
    function add(attributes: AssetMap): Promise<void>;
    function query(query: AssetMap): Promise<Array<AssetMap>>;
    function remove(query: AssetMap): Promise<void>;
  }
}

declare module '@ohos.net.http' {
  namespace http {
    enum RequestMethod {
      OPTIONS = 'OPTIONS',
      GET = 'GET',
      HEAD = 'HEAD',
      POST = 'POST',
      PUT = 'PUT',
      DELETE = 'DELETE',
      PATCH = 'PATCH',
      TRACE = 'TRACE',
      CONNECT = 'CONNECT'
    }
    enum HttpDataType {
      STRING = 0,
      OBJECT = 1,
      ARRAY_BUFFER = 2
    }
    interface HttpResponse {
      responseCode: number;
      result: string | Object | ArrayBuffer;
    }
    interface HttpRequestOptions {
      method?: RequestMethod;
      header?: Record<string, string>;
      connectTimeout?: number;
      readTimeout?: number;
      expectDataType?: HttpDataType;
      // Added after checking @ohos.net.http.d.ts: the write path (PUT /storage/{key})
      // sends its JSON body through extraData.
      extraData?: string | Object | ArrayBuffer;
    }
    interface HttpRequest {
      request(url: string, options?: HttpRequestOptions): Promise<HttpResponse>;
      destroy(): void;
    }
    function createHttp(): HttpRequest;
  }
  export default http;
}

declare module '@ohos.app.ability.common' {
  namespace common {
    type Context = AppContext;
    type UIAbilityContext = AppContext;
  }
  export default common;
}

declare module '@ohos.util' {
  namespace util {
    class TextDecoder {
      static create(encoding?: string): TextDecoder;
      decodeToString(input: Uint8Array): string;
    }
    // @ohos.util.d.ts (since 9): PEM body -> DER for MitmCertStore and the
    // DEBUG-only export pull in DevMihomoEntry (encodeToStringSync:1790,
    // TextEncoder.encodeInto:496).
    class TextEncoder {
      encodeInto(input: string): Uint8Array;
    }
    class Base64Helper {
      decodeSync(src: Uint8Array | string): Uint8Array;
      encodeToStringSync(src: Uint8Array): string;
    }
  }
  export default util;
}

// @ohos.file.fs: the synchronous calls MihomoController uses to write the stage-timing
// record plus the export retention calls (listFileSync @since 9, unlinkSync @since 9).
// Signatures copied from @ohos.file.fs.d.ts (openSync:2634, writeSync:3651,
// closeSync:416, unlinkSync:3506, listFileSync:1720, OpenMode:127-173,
// moveFileSync:2439 @since 9, for the allow-list file replace in MitmAllowFile).
declare module '@ohos.file.fs' {
  namespace fs {
    interface File {
      fd: number;
      path: string;
    }
    namespace OpenMode {
      const READ_WRITE: number;
      const CREATE: number;
      const TRUNC: number;
    }
    function accessSync(path: string): boolean;
    function mkdirSync(path: string, recursion?: boolean): void;
    function readTextSync(path: string): string;
    function listFileSync(path: string, options?: Object): string[];
    function openSync(path: string, mode?: number): File;
    function writeSync(fd: number, buffer: ArrayBuffer | string): number;
    function closeSync(file: number | File): void;
    function unlinkSync(path: string): void;
    function moveFileSync(src: string, dest: string, mode?: number): void;
  }
  export default fs;
}
// @ohos.security.cryptoFramework: only the CSPRNG surface used by the controller
// secret (createRandom:1126, generateRandomSync:1072 @since 10).
declare module '@ohos.security.cryptoFramework' {
  namespace cryptoFramework {
    interface DataBlob {
      data: Uint8Array;
    }
    interface Random {
      generateRandomSync(len: number): DataBlob;
    }
    // Digest surface for the on-demand engine SHA-256 check
    // (@ohos.security.cryptoFramework.d.ts createMd:6223, Md.update:2082,
    // Md.digest:2141; all API 9+).
    interface Md {
      update(input: DataBlob): Promise<void>;
      digest(): Promise<DataBlob>;
    }
    function createRandom(): Random;
    function createMd(algName: string): Md;
  }
  export default cryptoFramework;
}
// @ohos.security.certManager: the system CA store path lookup (MitmApi's
// upstream trust anchors) and the user-trusted CA listing the MITM certificate
// wizard reads (data/MitmCertStore.ets). The SDK exposes getCertificateStorePath
// since API 22; callers guard with typeof, so the stub keeps the shape used by
// data/MitmApi.ets. getAllUserTrustedCertificates(scope) is since 18 (the
// no-argument overload since 12) and getUserTrustedCertificate since 12; both
// need ohos.permission.ACCESS_CERT_MANAGER.
declare module '@ohos.security.certManager' {
  namespace certificateManager {
    enum CertType {
      CA_CERT_SYSTEM = 0
    }
    enum CertScope {
      CURRENT_USER = 1
    }
    interface CertStoreProperty {
      certType: CertType;
    }
    interface CertAbstract {
      uri: string;
      certAlias: string;
      state: boolean;
    }
    interface CertInfo {
      uri: string;
      certAlias: string;
      state: boolean;
      fingerprintSha256: string;
      cert: Uint8Array;
    }
    interface CMResult {
      certList?: Array<CertAbstract>;
      certInfo?: CertInfo;
    }
    function getCertificateStorePath(property: CertStoreProperty): string;
    function getAllUserTrustedCertificates(scope: CertScope): Promise<CMResult>;
    function getUserTrustedCertificate(certUri: string): Promise<CMResult>;
  }
  export default certificateManager;
}
// @ohos.net.webSocket: only what ConnectionsSocket uses (createWebSocket since 6).
declare module '@ohos.net.webSocket' {
  namespace webSocket {
    interface CloseResult {
      code: number;
      reason: string;
    }
    interface WebSocket {
      connect(url: string): Promise<boolean>;
      close(): Promise<boolean>;
      on(type: 'open', callback: (err: import('@ohos.base').BusinessError, value: Object) => void): void;
      on(type: 'message', callback: (err: import('@ohos.base').BusinessError, value: string | ArrayBuffer) => void): void;
      on(type: 'close', callback: (err: import('@ohos.base').BusinessError, value: CloseResult) => void): void;
      on(type: 'error', callback: (err: import('@ohos.base').BusinessError) => void): void;
      off(type: 'open'): void;
      off(type: 'message'): void;
      off(type: 'close'): void;
      off(type: 'error'): void;
    }
    function createWebSocket(): WebSocket;
  }
  export default webSocket;
}

declare module '@ohos.file.picker' {
  namespace picker {
    class DocumentSaveOptions {
      newFileNames?: string[];
      pickerMode?: number;
    }
    class DocumentViewPicker {
      save(option?: DocumentSaveOptions): Promise<string[]>;
    }
  }
  export default picker;
}

// @kit.ShareKit (hms/ets/kits/@kit.ShareKit.d.ts -> @hms.collaboration.systemShare.d.ts):
// only the surface data/MitmShare.ets uses (SharedData:38, SharedRecord:77,
// ShareController:719, show:744, on('shareCompleted'):759, on('dismiss'):790,
// off:774/802, SharePreviewMode:442, SelectionMode:516, ShareControllerOptions:543).
declare module '@kit.ShareKit' {
  export namespace systemShare {
    interface SharedRecord {
      utd: string;
      content?: string;
      uri?: string;
      title?: string;
      label?: string;
      description?: string;
    }
    class SharedData {
      constructor(record: SharedRecord);
      addRecord(record: SharedRecord): void;
      getRecords(): Array<SharedRecord>;
    }
    interface ShareOperationResult {
      targetAbilityInfo: Object;
    }
    enum SharePreviewMode {
      DEFAULT = 0,
      DETAIL = 1
    }
    enum SelectionMode {
      SINGLE = 0,
      BATCH = 1
    }
    interface ShareControllerOptions {
      selectionMode?: SelectionMode;
      anchor?: Object | string;
      previewMode?: SharePreviewMode;
    }
    class ShareController {
      constructor(data: SharedData);
      show(context: import('@kit.AbilityKit').common.UIAbilityContext, options: ShareControllerOptions): Promise<void>;
      on(type: 'shareCompleted', callback: (result: ShareOperationResult) => void): void;
      off(type: 'shareCompleted', callback?: (result: ShareOperationResult) => void): void;
      on(event: 'dismiss', callback: () => void): void;
      off(event: 'dismiss', callback?: () => void): void;
    }
  }
}

// @ohos.file.fileuri: getUriFromPath:162, used to hand the private export to ShareKit.
declare module '@ohos.file.fileuri' {
  namespace fileUri {
    function getUriFromPath(path: string): string;
  }
  export default fileUri;
}
