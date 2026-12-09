import { OperationManager } from './OperationManager';

export interface UiMethodInfo {
  method: string;
  inputKind: string;
  outputKind: string;
  timeoutClass: string;
  releaseMethod: string;
}

export interface DispatchResult {
  ok: boolean;
  navigation: boolean;
  output: string;
  error: string;
}

export type DispatchHandler = (method: string, payload: string) => DispatchResult;

const METHODS: UiMethodInfo[] = [
  { method: 'getSnapshot', inputKind: 'none', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'setCapture', inputKind: 'bool', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'clear', inputKind: 'none', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'getDetail', inputKind: 'string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: 'releaseDetail' },
  { method: 'getJsonDocument', inputKind: 'json_string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: 'releaseDetail' },
  { method: 'getBody', inputKind: 'json_string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: 'releaseDetail' },
  { method: 'getFrames', inputKind: 'json_string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: 'releaseDetail' },
  { method: 'exportBody', inputKind: 'json_string', outputKind: 'plain', timeoutClass: 'system_interaction', releaseMethod: '' },
  { method: 'exportHar', inputKind: 'json_string', outputKind: 'json_string', timeoutClass: 'system_interaction', releaseMethod: '' },
  { method: 'releaseDetail', inputKind: 'string', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'releaseLibrary', inputKind: 'string', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'copyText', inputKind: 'string', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'runTool', inputKind: 'json_string', outputKind: 'json_string', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'structure', inputKind: 'json_string', outputKind: 'json_string', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'editor', inputKind: 'json_string', outputKind: 'json_string', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'saveNativeImage', inputKind: 'bytes', outputKind: 'plain', timeoutClass: 'system_interaction', releaseMethod: '' },
  { method: 'releaseAdvanced', inputKind: 'string', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'getConfig', inputKind: 'none', outputKind: 'json_string', timeoutClass: 'ordinary', releaseMethod: 'releaseLibrary' },
  { method: 'setConfig', inputKind: 'json_string', outputKind: 'json_string', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'openFeature', inputKind: 'string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'openSection', inputKind: 'string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'openRequest', inputKind: 'string', outputKind: 'plain', timeoutClass: 'ordinary', releaseMethod: '' },
  { method: 'copyUrl', inputKind: 'string', outputKind: 'bool', timeoutClass: 'ordinary', releaseMethod: '' },
];

function failure(error: string): DispatchResult {
  return { ok: false, navigation: false, output: '', error: error };
}

export class BackendRouter {
  private handler: DispatchHandler | null = null;
  private allowFallback: boolean = true;
  readonly operations: OperationManager = new OperationManager();

  static methods(): UiMethodInfo[] {
    return METHODS.slice();
  }

  static find(method: string): UiMethodInfo | null {
    for (const item of METHODS) {
      if (item.method === method) {
        return item;
      }
    }
    return null;
  }

  setHandler(handler: DispatchHandler | null): void {
    this.handler = handler;
  }

  setAllowFallback(allow: boolean): void {
    this.allowFallback = allow;
  }

  dispatch(method: string, payload: string): DispatchResult {
    const info = BackendRouter.find(method);
    if (!info) {
      return failure('unknown_method');
    }
    if (method === 'openFeature' || method === 'openSection' ||
        method === 'openRequest') {
      if (!this.allowFallback) {
        return failure('native_route_required');
      }
      return { ok: true, navigation: true, output: '', error: '' };
    }
    if (info.inputKind === 'none' && payload.length > 0) {
      return failure('invalid_arguments');
    }
    if (info.inputKind === 'bool' && payload !== 'true' && payload !== 'false') {
      return failure('invalid_arguments');
    }
    if (info.inputKind === 'json_string') {
      try {
        JSON.parse(payload);
      } catch (error) {
        return failure('invalid_json_arguments');
      }
    }
    if (info.inputKind === 'bytes' &&
        (payload.length === 0 || payload.length > 4 * 1024 * 1024)) {
      return failure('invalid_arguments');
    }
    if (!this.handler) {
      return failure('route_unavailable');
    }
    return this.handler(method, payload);
  }
}