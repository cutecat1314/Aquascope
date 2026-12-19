/**
 * P4 任务类脚本的 ArkWeb 运行时（页面内，仅前台）。
 *
 * 任务书要求 event / cron / generic 在 App 侧用 ArkWeb `runJavaScript` 执行，并注入与
 * goja 相同的全局对象（`$persistentStore` / `$httpClient` / `$notification` / `$done`）。
 * 这里的约束是：
 * - WebView 只能在 UIAbility 页面里，VPN 扩展进程没有 UI，所以后台 cron/event 仍由
 *   `ScriptTaskHost`（扩展进程内 goja）负责；本运行时只服务脚本页打开时的试跑与
 *   `generic` 手动执行（页面关闭即停止）。
 * - ArkTS 不能执行动态 JS；脚本正文由 `runJavaScript` 交给 Web 引擎执行，执行结果经
 *   `javaScriptProxy` 桥接回 ArkTS。`persistentStore` 的读写在页面内存表里同步完成，
 *   `$done` 后统一交给 `ScriptStore` 落盘，语义与 goja 侧的 `storeUpdates` 一致。
 * - `$httpClient` 仍按 goja `ControllerHost` 的同源策略限制（只允许本机
 *   external-controller 的 origin），由页面用 `@ohos.net.http` 发起，避免 WebView 的
 *   CORS 差异。
 */

/** 页面 `Web` 组件注册的桥接对象名，必须与 `javaScriptProxy` 的 name 一致。 */
export const WEB_BRIDGE_NAME: string = '__mihomoWebBridge';

/** 页面上 Web 组件的 rawfile 入口（HTML 内的全局对象见文件注释）。 */
export const WEB_RUNTIME_PAGE: string = 'web_runtime.html';

/** 与 goja 侧一致：一次脚本最多 15 s（超时按空完成处理，由页面记一条错误日志）。 */
export const WEB_RUN_TIMEOUT_MS: number = 15000;

/** 桥接对象暴露给 Web 引擎的方法名（与 `javaScriptProxy.methodList` 一致）。 */
export const WEB_BRIDGE_METHODS: string[] = ['seed', 'read', 'write', 'http', 'notify', 'log', 'done', 'error'];

export interface WebHttpResult {
  ok: boolean;
  error: string;
  status: number;
  headers: string;
  body: string;
}

/**
 * 构造“执行脚本”的 runJavaScript 代码：JSON 序列化脚本正文、store、event，
 * 避免脚本里的引号/换行破坏注入文本。
 */
export function webRunScript(code: string, storeJson: string, eventJson: string): string {
  const store = storeJson.length === 0 ? '{}' : storeJson;
  const event = eventJson.length === 0 ? '{}' : eventJson;
  return `window.__mihomoRun(${JSON.stringify(code)},${JSON.stringify(store)},${JSON.stringify(event)});`;
}

/** 构造“回填 \$httpClient 结果”的 runJavaScript 代码给挂起的 Promise 回调。 */
export function webResolveScript(token: string, payloadJson: string): string {
  const payload = payloadJson.length === 0 ? '{}' : payloadJson;
  return `window.__mihomoResolve(${JSON.stringify(token)},${JSON.stringify(payload)});`;
}

/** 把 `@ohos.net.http` 的结果压成桥接回填 JSON；`error` 为空表示成功。 */
export function webHttpPayload(result: WebHttpResult): string {
  const headers = result.headers.length === 0 ? '{}' : result.headers;
  return `{"error":${JSON.stringify(result.error)},"response":{"status":${result.status},"headers":${headers}},` +
    `"body":${JSON.stringify(result.body)}}`;
}

/**
 * 把 ArkWeb 运行时的 日志 / store 写入 / 错误 组装成 goja `parseScriptOutcome` 认识的
 * JSON（kind / error / logs / storeUpdates），页面据此复用同一套结果展示。
 */
export function webOutcomeJson(logs: string[], storeUpdates: Map<string, string>, error: string): string {
  const logParts: string[] = [];
  for (let i = 0; i < logs.length; i++) {
    logParts.push(JSON.stringify(logs[i]));
  }
  const storeParts: string[] = [];
  storeUpdates.forEach((value: string, key: string) => {
    storeParts.push(`${JSON.stringify(key)}:${JSON.stringify(value)}`);
  });
  const kind = error.length === 0 ? 'done' : 'error';
  return `{"kind":${JSON.stringify(kind)},"error":${JSON.stringify(error)},` +
    `"logs":[${logParts.join(',')}],"storeUpdates":{${storeParts.join(',')}}}`;
}

/** `runJavaScript` 注入失败（页面未加载/控制器未绑定）时的统一提示。 */
export function webRuntimeUnavailable(): string {
  return `ArkWeb 运行时未就绪：请等脚本页加载完成（${WEB_RUNTIME_PAGE}）后再试`;
}

/** 页面侧桥接端口：同步读写在内存表，异步请求由页面驱动。 */
export class WebBridgePorts {
  seed: (storeJson: string) => void = (storeJson: string): void => {
  };
  storeRead: (key: string) => string = (key: string): string => '{"ok":false}';
  storeWrite: (key: string, value: string) => void = (key: string, value: string): void => {
  };
  http: (method: string, payloadJson: string, token: string) => void =
    (method: string, payloadJson: string, token: string): void => {
    };
  notify: (title: string, subtitle: string, body: string) => void =
    (title: string, subtitle: string, body: string): void => {
    };
  log: (line: string) => void = (line: string): void => {
  };
  done: (payloadJson: string) => void = (payloadJson: string): void => {
  };
  error: (message: string) => void = (message: string): void => {
  };
}

/**
 * `javaScriptProxy` 的 ArkTS 对象：方法被 Web 引擎同步调用，返回字符串给脚本。
 * 端口为空时（页面未就绪）返回保守值，避免把异常抛进 Web 引擎。
 */
export class WebBridge {
  ports: WebBridgePorts | null = null;
  private nextToken: number = 1;

  seed(storeJson: string): string {
    if (this.ports !== null) {
      this.ports.seed(storeJson);
    }
    return '';
  }

  read(key: string): string {
    if (this.ports === null) {
      return '{"ok":false}';
    }
    return this.ports.storeRead(key);
  }

  write(key: string, value: string): string {
    if (this.ports !== null) {
      this.ports.storeWrite(key, value);
    }
    return '';
  }

  http(method: string, payloadJson: string): string {
    const token = String(this.nextToken);
    this.nextToken++;
    if (this.ports !== null) {
      this.ports.http(method, payloadJson, token);
    }
    return token;
  }

  notify(title: string, subtitle: string, body: string): string {
    if (this.ports !== null) {
      this.ports.notify(title, subtitle, body);
    }
    return '';
  }

  log(line: string): string {
    if (this.ports !== null) {
      this.ports.log(line);
    }
    return '';
  }

  done(payloadJson: string): string {
    if (this.ports !== null) {
      this.ports.done(payloadJson);
    }
    return '';
  }

  error(message: string): string {
    if (this.ports !== null) {
      this.ports.error(message);
    }
    return '';
  }
}
