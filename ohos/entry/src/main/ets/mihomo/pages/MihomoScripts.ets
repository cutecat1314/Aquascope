/**
 * P4 script management entry: Surge 声明 + cron 调度 + 引擎执行。
 *
 * 引擎：HAP rawfile 内置 goja 引擎，EntryAbility 启动时后台安装到私有目录；
 * 页面也可手动“安装内置引擎”，或用 HTTPS + SHA-256 下载更新。未安装时执行
 * 直接报“引擎未安装”，不伪造成功。`$httpClient` 只允许访问本机
 * external-controller（127.0.0.1:9090），不开放任意外网出口。
 *
 * 后台执行走进程内 goja：cron 与 event 由 VPN 扩展进程里的 ScriptTaskHost 在隧道
 * 运行期间调度/触发（`network-change` 用 NetConnection，已获批
 * ohos.permission.GET_NETWORK_INFO）。本页额外提供任务书要求的 ArkWeb 运行时
 * （`ScriptWeb.ets` + `rawfile/web_runtime.html`）：本页打开时可把 generic 脚本交给
 * Web 引擎 `runJavaScript` 执行，桥接对象与 goja 侧保持同一套全局对象；VPN 扩展进程
 * 没有 UI，后台 cron/event 仍只能走 goja。
 */
import { CONTROLLER_ENDPOINT_PORT } from '../core/MihomoController';
import { isTaskKind, parseScriptConfig, ScriptRule } from '../script/ScriptDecl';
import { nextRun, parseCron } from '../script/CronExpr';
import { nextDueCron } from '../script/SurgeCron';
import { mergeTaskDeclarations } from '../script/ScriptTaskHost';
import {
  DeviceScriptIo,
  ScriptCacheIo,
  ScriptOutcome,
  ScriptStore,
  argumentForScriptPath,
  isRemoteScriptPath,
  parseScriptOutcome,
  parseStoreJson,
  resolveScriptPath,
  runScriptFetched,
  stageRemoteScript,
  storeToObjectJson
} from '../script/ScriptRun';
import {
  WEB_BRIDGE_METHODS,
  WEB_BRIDGE_NAME,
  WEB_RUNTIME_PAGE,
  WEB_RUN_TIMEOUT_MS,
  WebBridge,
  WebBridgePorts,
  WebHttpResult,
  webHttpPayload,
  webOutcomeJson,
  webResolveScript,
  webRunScript,
  webRuntimeUnavailable
} from '../script/ScriptWeb';
import { DeviceScriptFetcher } from '../script/ScriptRemote';
import http from '@ohos.net.http';
import { webview } from '@kit.ArkWeb';
import {
  DEFAULT_ENGINE_SHA256,
  DEFAULT_ENGINE_URL,
  DeviceBundledEngineIo,
  DeviceEngineIo,
  installBundledEngine,
  installEngine,
  loadPackagedEngine
} from '../script/ScriptEngine';
import { loadStoredSecret } from '../core/SecretStore';
import { loadEnabledModuleAdditions, loadScriptDeclarations, saveScriptDeclarations } from '../data/MitmHooks';
import { loadMitmPrefs, saveScriptSwitch } from '../data/MitmRoutes';
import { common } from '@kit.AbilityKit';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';

/** 与 MihomoController 的 external-controller 端口一致。 */

const SAMPLE = '# 示例：校验声明格式（实际执行需要脚本文件存在）\nhttp-response https://api.example.com/v1/user script-path=scripts/rewrite.js requires-body=1 max-size=1048576\ncron "30 8 * * *" script-path=scripts/morning.js\n# event vpn-start script-path=scripts/tunnel.js\n# generic script-path=scripts/manual.js';

function scriptName(path: string): string {
  const parts = path.split('/');
  return parts.length === 0 ? path : parts[parts.length - 1];
}

/** $httpClient 的 options JSON（与 goja ControllerHost 接受的字段一致）。 */
interface WebHttpOptions {
  url?: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string;
  timeout?: number;
}

@Entry
@Component
struct MihomoScripts {
  @State source: string = SAMPLE;
  @State summary: string = '';
  @State error: string = '';
  @State rules: ScriptRule[] = [];
  @State lastResult: string = '';
  @State storeSize: number = 0;
  @State engineReady: boolean = false;
  @State engineState: string = '未安装';
  @State engineUrl: string = DEFAULT_ENGINE_URL;
  @State engineSha: string = DEFAULT_ENGINE_SHA256;
  @State installing: boolean = false;
  @State installingBundled: boolean = false;
  private store: ScriptStore | null = null;
  private io: ScriptCacheIo = new DeviceScriptIo();
  private fetcher: DeviceScriptFetcher = new DeviceScriptFetcher();
  private filesDir: string = '';
  private appContext: common.Context | null = null;
  private webBridge: WebBridge = new WebBridge();
  private webController: webview.WebviewController = new webview.WebviewController();
  private webStore: Map<string, string> = new Map<string, string>();
  private webUpdates: Map<string, string> = new Map<string, string>();
  private webLogs: string[] = [];
  private webDone: boolean = false;
  private webError: string = '';
  @State webReady: boolean = false;
  @State webRunning: boolean = false;
  @State webResult: string = '';
  @State scriptsEnabled: boolean = true;
  @State switchNotice: string = '';

  aboutToAppear(): void {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        this.error = '页面上下文不可用（页面可能已销毁）';
        return;
      }
      this.filesDir = ctx.filesDir;
      this.appContext = ctx;
      this.store = new ScriptStore(ctx);
      void this.loadSwitch();
      this.attachWebPorts();
      this.engineReady = loadPackagedEngine().ok;
      this.engineState = this.engineReady ? '已内置（随应用提供）' : '不可用（安装包缺少引擎）';
      void this.refreshStoreSize();
      void this.loadDeclarations();
    } catch (err) {
      this.error = err instanceof Error ? err.message : String(err);
    }
  }

  /** 读取持久化的脚本总开关；读取失败时保持开启并给出提示，不伪造已关闭。 */
  private async loadSwitch(): Promise<void> {
    const ctx = this.appContext;
    if (ctx === null) {
      return;
    }
    try {
      const prefs = await loadMitmPrefs(ctx);
      this.scriptsEnabled = prefs.scriptsEnabled;
    } catch (err) {
      this.switchNotice = `读取脚本总开关失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  /** 持久化脚本总开关；保存失败时恢复原值并说明原因。 */
  private async toggleSwitch(on: boolean): Promise<void> {
    const ctx = this.appContext;
    if (ctx === null) {
      this.switchNotice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const previous = this.scriptsEnabled;
    try {
      await saveScriptSwitch(ctx, on);
      this.scriptsEnabled = on;
      this.switchNotice = on
        ? '已打开：下次 MITM 代理 / 隧道启动时恢复钩子与 cron/event 调度。'
        : '已关闭：下次 MITM 代理启动不再下发脚本快照（模块 [URL Rewrite] 也不生效），隧道启动不再调度 cron/event；本页的校验与手动试跑不受影响。';
    } catch (err) {
      this.scriptsEnabled = previous;
      this.switchNotice = `保存脚本总开关失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  /** 手动执行全部 generic 声明（按声明顺序逐个执行）。 */
  private runGeneric(): void {
    const parsed = parseScriptConfig(this.mergedDeclarations());
    if (!parsed.ok) {
      this.error = parsed.error;
      return;
    }
    let found = 0;
    for (let i = 0; i < parsed.rules.length; i++) {
      const rule = parsed.rules[i];
      if (rule.kind === 'generic') {
        found++;
        void this.executeTask('generic', rule);
      }
    }
    if (found === 0) {
      this.lastResult = '没有 generic 声明';
    }
  }

  private async refreshStoreSize(): Promise<void> {
    if (this.store === null) {
      return;
    }
    const store = await this.store.load();
    this.storeSize = store.size;
  }

  /** 恢复上次保存的声明，MITM 代理用同一份声明生成钩子快照。 */
  private async loadDeclarations(): Promise<void> {
    if (this.appContext === null) {
      return;
    }
    const saved = await loadScriptDeclarations(this.appContext);
    if (saved.trim().length > 0) {
      this.source = saved;
    }
  }

  private persistDeclarations(): void {
    if (this.appContext === null) {
      return;
    }
    void saveScriptDeclarations(this.appContext, this.source);
  }

  /** 脚本页声明 + 启用模块的任务类声明（模块脚本已由导入流程下载到模块目录）。 */
  private mergedDeclarations(): string {
    let merged = this.source;
    if (this.appContext !== null) {
      try {
        const additions = loadEnabledModuleAdditions(this.appContext);
        merged = mergeTaskDeclarations(merged, additions.declarations);
      } catch (err) {
        // 模块库不可读时仍按手动声明工作。
      }
    }
    return merged;
  }

  /** 启用模块脚本的 `$argument`；模块库不可读时按无参数处理。 */
  private moduleArguments(): Record<string, Record<string, string>> {
    if (this.appContext === null) {
      return {};
    }
    try {
      return loadEnabledModuleAdditions(this.appContext).scriptArguments;
    } catch (err) {
      return {};
    }
  }

  private async install(): Promise<void> {
    if (this.installing || this.filesDir.length === 0) {
      return;
    }
    this.installing = true;
    this.engineState = '下载并校验中…';
    try {
      const result = await installEngine(new DeviceEngineIo(), this.engineUrl, this.engineSha, this.filesDir);
      this.engineReady = result.ok;
      this.engineState = result.ok ? `已安装：${result.path}` : `安装失败：${result.error}`;
    } catch (err) {
      this.engineState = `安装异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.installing = false;
    }
  }

  /** 安装随 HAP 发布的引擎；不联网、不需要哈希，失败时保留原文件。 */
  private async installBundled(): Promise<void> {
    if (this.installingBundled || this.filesDir.length === 0 || this.appContext === null) {
      return;
    }
    this.installingBundled = true;
    this.engineState = '安装内置引擎中…';
    try {
      const result = await installBundledEngine(new DeviceBundledEngineIo(this.appContext), this.filesDir);
      this.engineReady = result.ok;
      this.engineState = result.ok ? `已安装内置引擎：${result.path}` : `内置引擎安装失败：${result.error}`;
    } catch (err) {
      this.engineState = `内置引擎安装异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.installingBundled = false;
    }
  }

  private async executeCron(rule: ScriptRule): Promise<void> {
    await this.executeTask('cron', rule);
  }

  /** 任务类脚本统一执行入口：cron / event / generic。 */
  private async executeTask(kind: string, rule: ScriptRule, event?: Map<string, string>): Promise<void> {
    if (!isTaskKind(kind)) {
      this.lastResult = `不是任务类脚本：${kind}`;
      return;
    }
    if (!this.engineReady) {
      this.lastResult = `脚本引擎未安装：先在页面下载并校验引擎，再执行 ${kind}`;
      return;
    }
    if (this.store === null || this.filesDir.length === 0) {
      this.lastResult = '运行环境未就绪（context 或存储不可用）';
      return;
    }
    const store = await this.store.load();
    const secret = this.appContext === null ? '' : await loadStoredSecret(this.appContext);
    const argument = argumentForScriptPath(this.moduleArguments(), rule.scriptPath);
    const result = await runScriptFetched(this.io, kind, scriptName(rule.scriptPath), rule.scriptPath, this.filesDir,
      store, this.fetcher, undefined, { port: CONTROLLER_ENDPOINT_PORT, secret }, event, argument);
    const outcome: ScriptOutcome = result.outcome;
    if (outcome.storeUpdates.size > 0) {
      await this.store.merge(outcome.storeUpdates);
      this.storeSize = (await this.store.load()).size;
    }
    if (!result.ok) {
      this.lastResult = `执行失败：${outcome.error}`;
      return;
    }
    const logs = outcome.logs.length === 0 ? '（无日志）' : outcome.logs.join(' / ');
    this.lastResult = `${kind} 执行完成 kind=${outcome.kind} logs=${logs}`;
  }

  /** 注册 ArkWeb 桥接端口：同步读写在内存表，HTTP 由页面异步发起后回填。 */
  private attachWebPorts(): void {
    const ports = new WebBridgePorts();
    ports.seed = (storeJson: string): void => {
      this.webStore = parseStoreJson(storeJson);
    };
    ports.storeRead = (key: string): string => {
      const value = this.webStore.get(key);
      if (value === undefined) {
        return '{"ok":true,"value":null}';
      }
      return `{"ok":true,"value":${JSON.stringify(value)}}`;
    };
    ports.storeWrite = (key: string, value: string): void => {
      this.webStore.set(key, value);
      this.webUpdates.set(key, value);
    };
    ports.http = (method: string, payloadJson: string, token: string): void => {
      void this.sendWebHttp(method, payloadJson, token);
    };
    ports.notify = (title: string, subtitle: string, body: string): void => {
      this.webLogs.push(`notification: ${title} ${subtitle} ${body}`.trim());
    };
    ports.log = (line: string): void => {
      if (this.webLogs.length < 200) {
        this.webLogs.push(line);
      }
    };
    ports.done = (payloadJson: string): void => {
      void this.finishWebRun(payloadJson);
    };
    ports.error = (message: string): void => {
      if (this.webError.length === 0) {
        this.webError = message;
      }
    };
    this.webBridge.ports = ports;
  }

  /** 手动把第一个 generic 声明交给页面内 ArkWeb 运行时执行（仅前台）。 */
  private async runGenericWeb(): Promise<void> {
    if (!this.webReady) {
      this.lastResult = webRuntimeUnavailable();
      return;
    }
    if (this.webRunning) {
      this.lastResult = 'ArkWeb 试跑正在进行';
      return;
    }
    const parsed = parseScriptConfig(this.mergedDeclarations());
    if (!parsed.ok) {
      this.error = parsed.error;
      return;
    }
    let rule: ScriptRule | null = null;
    for (let i = 0; i < parsed.rules.length; i++) {
      if (parsed.rules[i].kind === 'generic') {
        rule = parsed.rules[i];
        break;
      }
    }
    if (rule === null) {
      this.lastResult = '没有 generic 声明';
      return;
    }
    if (this.store === null || this.filesDir.length === 0) {
      this.lastResult = '运行环境未就绪（context 或存储不可用）';
      return;
    }
    this.webRunning = true;
    this.webResult = '';
    this.webError = '';
    this.webLogs = [];
    this.webUpdates = new Map<string, string>();
    this.lastResult = `ArkWeb 试跑：${scriptName(rule.scriptPath)}`;
    try {
      const text = await this.loadScriptText(rule.scriptPath);
      if (text === null) {
        this.webRunning = false;
        return;
      }
      this.webStore = await this.store.load();
      this.webDone = false;
      this.webError = '';
      await this.webController.runJavaScript(webRunScript(text, storeToObjectJson(this.webStore), '{}'));
    } catch (err) {
      this.webRunning = false;
      this.lastResult = `ArkWeb 运行失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  /** 读取脚本正文；远程 script-path 先下载/命中缓存。 */
  private async loadScriptText(scriptPath: string): Promise<string | null> {
    let local = scriptPath;
    if (isRemoteScriptPath(scriptPath)) {
      const staged = await stageRemoteScript(this.io, this.filesDir, scriptPath, this.fetcher);
      if (!staged.ok) {
        this.lastResult = `脚本准备失败：${staged.error}`;
        return null;
      }
      local = staged.path;
    }
    const resolved = resolveScriptPath(this.filesDir, local);
    if (resolved.length === 0) {
      this.lastResult = '脚本路径为空或不是本地文件';
      return null;
    }
    const read = this.io.readText(resolved);
    if (!read.ok) {
      this.lastResult = `读取脚本失败：${read.reason}`;
      return null;
    }
    return read.text;
  }

  /** ArkWeb 的 $httpClient：与 goja 侧同源策略，只访问本机 external-controller。 */
  private async sendWebHttp(method: string, payloadJson: string, token: string): Promise<void> {
    const result: WebHttpResult = { ok: false, error: '', status: 0, headers: '{}', body: '' };
    const origin = `http://127.0.0.1:${CONTROLLER_ENDPOINT_PORT}`;
    const parsed = JSON.parse(payloadJson.length === 0 ? '{}' : payloadJson) as WebHttpOptions;
    const url = parsed.url === undefined ? '' : parsed.url;
    result.error = this.validateWebRequest(url, method, origin);
    if (result.error.length === 0) {
      const headers: Record<string, string> = {};
      const headerMap = parsed.headers;
      if (headerMap !== undefined) {
        const names = Object.keys(headerMap);
        for (let i = 0; i < names.length; i++) {
          const value = headerMap[names[i]];
          if (value !== undefined) {
            headers[names[i]] = value;
          }
        }
      }
      if (this.appContext !== null && headers['Authorization'] === undefined) {
        const secret = await loadStoredSecret(this.appContext);
        if (secret.length > 0) {
          headers['Authorization'] = `Bearer ${secret}`;
        }
      }
      await this.dispatchWebHttp(method, url, headers, parsed.body === undefined ? '' : parsed.body, result);
    }
    try {
      await this.webController.runJavaScript(webResolveScript(token, webHttpPayload(result)));
    } catch (error) {
      this.lastResult = `ArkWeb 回填失败：${error instanceof Error ? error.message : String(error)}`;
    }
  }

  private validateWebRequest(url: string, method: string, origin: string): string {
    if (url.length === 0) {
      return '$httpClient 缺少 url';
    }
    if (!url.startsWith(origin + '/') && url !== origin) {
      return `$httpClient 只允许访问本机 external-controller（${origin}）`;
    }
    if (method === 'PATCH') {
      return '$httpClient 不支持 PATCH（@ohos.net.http 无该枚举）';
    }
    return '';
  }

  private async dispatchWebHttp(method: string, url: string, headers: Record<string, string>, body: string,
    result: WebHttpResult): Promise<void> {
    const client = http.createHttp();
    try {
      let verb: http.RequestMethod = http.RequestMethod.GET;
      if (method === 'POST') {
        verb = http.RequestMethod.POST;
      } else if (method === 'PUT') {
        verb = http.RequestMethod.PUT;
      } else if (method === 'DELETE') {
        verb = http.RequestMethod.DELETE;
      } else if (method === 'HEAD') {
        verb = http.RequestMethod.HEAD;
      }
      const response = await client.request(url, {
        method: verb,
        header: headers,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 5000,
        readTimeout: WEB_RUN_TIMEOUT_MS
      });
      result.ok = true;
      result.status = response.responseCode;
      result.headers = JSON.stringify(response.header);
      result.body = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
    } catch (err) {
      result.ok = false;
      result.error = `$httpClient 请求失败：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      client.destroy();
    }
  }

  /** $done 之后：把日志/store 写入/错误组装成 goja 相同的结果结构并落盘。 */
  private async finishWebRun(payloadJson: string): Promise<void> {
    if (this.webDone) {
      return;
    }
    this.webDone = true;
    const outcome = parseScriptOutcome(webOutcomeJson(this.webLogs, this.webUpdates, this.webError));
    if (this.store !== null && outcome.storeUpdates.size > 0) {
      await this.store.merge(outcome.storeUpdates);
      this.storeSize = (await this.store.load()).size;
    }
    this.webRunning = false;
    this.webResult = payloadJson;
    const logs = outcome.logs.length === 0 ? '（无日志）' : outcome.logs.join(' / ');
    if (outcome.kind === 'error') {
      this.lastResult = `ArkWeb 执行失败：${outcome.error}`;
      return;
    }
    this.lastResult = `ArkWeb generic 执行完成 logs=${logs}`;
  }

  private validate(): void {
    const parsed = parseScriptConfig(this.mergedDeclarations());
    this.error = parsed.ok ? '' : parsed.error;
    this.rules = parsed.rules;
    if (!parsed.ok) {
      this.summary = '';
      return;
    }
    this.persistDeclarations();
    const parts: string[] = [];
    for (let i = 0; i < parsed.rules.length; i++) {
      const rule = parsed.rules[i];
      if (rule.kind === 'cron') {
        const spec = parseCron(rule.cron);
        const at = spec === null ? null : nextRun(spec, new Date());
        parts.push(`cron ${rule.cron} → ${at === null ? '无有效下次时间' : at.toString()}`);
      } else if (rule.kind === 'event') {
        parts.push(`event ${rule.eventName} → ${rule.scriptPath}`);
      } else if (rule.kind === 'generic') {
        parts.push(`generic → ${rule.scriptPath}`);
      } else {
        parts.push(`${rule.kind} ${rule.urlPattern} requires-body=${rule.requiresBody ? 1 : 0} max-size=${rule.maxSize}`);
      }
    }
    this.summary = parts.join('\n');
  }

  @Builder
  chip(label: string, primary: boolean, enabled: boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.MICRO)
      .height(32)
      .padding({ left: 12, right: 12 })
      .enabled(enabled)
      .fontColor(primary ? Color.White : $r('app.color.native_text'))
      .backgroundColor(primary ? $r('app.color.native_primary') : $r('app.color.native_track'))
      .onClick(() => {
        if (enabled) {
          action();
        }
      })
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 10 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([$r('app.color.native_text')])
          }
            .width(40)
            .height(40)
            .backgroundColor(Color.Transparent)
            .accessibilityText('返回')
            .onClick(() => { this.getUIContext().getRouter().back(); })
          Column({ space: 2 }) {
            Text('脚本').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.native_text'))
            Text('声明、调度、引擎与手动试跑').fontSize(NativeUiTheme.CAPTION)
              .fontColor($r('app.color.native_muted'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          if (this.installing || this.installingBundled || this.webRunning) {
            LoadingProgress().width(22).height(22).color($r('app.color.native_primary'))
          }
        }.width('100%').alignItems(VerticalAlign.Center)

        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text('脚本总开关').fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text'))
            Blank()
            Toggle({ type: ToggleType.Switch, isOn: this.scriptsEnabled })
              .selectedColor($r('app.color.native_primary'))
              .onChange((on: boolean) => {
                if (on === this.scriptsEnabled) {
                  return;
                }
                void this.toggleSwitch(on);
              })
          }.width('100%').alignItems(VerticalAlign.Center)
          if (!this.scriptsEnabled) {
            Text('已关闭：MITM 钩子、模块 [URL Rewrite] 与 cron/event 任务都不运行（下次启动生效）。本页校验与试跑不受影响。')
              .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_error')).width('100%')
          }
          if (this.switchNotice.length > 0) {
            Text(this.switchNotice).fontSize(NativeUiTheme.MICRO)
              .fontColor($r('app.color.native_muted')).width('100%')
          }
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Text('脚本引擎').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.native_text'))
            Text(this.engineState).fontSize(NativeUiTheme.MICRO)
              .fontColor(this.engineReady ? $r('app.color.native_success') : $r('app.color.native_warning'))
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%').alignItems(VerticalAlign.Center)
          if (this.engineReady) {
            Text('引擎随应用打包，无需安装或下载。后台 cron / event 与手动试跑使用同一引擎。')
              .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          } else {
            TextInput({ placeholder: '引擎下载地址（https://…）', text: this.engineUrl })
              .fontSize(NativeUiTheme.CAPTION)
              .height(40)
              .borderRadius(12)
              .backgroundColor($r('app.color.native_track'))
              .onChange((value: string) => {
                this.engineUrl = value;
              })
            TextInput({ placeholder: '引擎 SHA-256（64 位十六进制）', text: this.engineSha })
              .fontSize(NativeUiTheme.CAPTION)
              .height(40)
              .borderRadius(12)
              .backgroundColor($r('app.color.native_track'))
              .onChange((value: string) => {
                this.engineSha = value;
              })
            Row({ space: 8 }) {
              this.chip(this.installingBundled ? '安装中…' : '安装内置引擎', true,
                !this.installingBundled && !this.installing, () => { void this.installBundled(); })
              this.chip(this.installing ? '安装中…' : '下载并安装', false,
                !this.installing && !this.installingBundled, () => { void this.install(); })
            }.width('100%')
          }
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Column({ space: 8 }) {
          Text('Surge 声明').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.native_text')).width('100%')
          TextArea({ placeholder: 'http-response … script-path=…  /  cron "…" …', text: this.source })
            .fontSize(NativeUiTheme.CAPTION)
            .height(110)
            .borderRadius(12)
            .backgroundColor($r('app.color.native_track'))
            .onChange((value: string) => {
              this.source = value;
            })
          Row({ space: 8 }) {
            this.chip('校验', true, true, () => this.validate())
            this.chip('执行下一个 cron', false, true, () => {
              const slot = nextDueCron(this.rules, new Date());
              if (slot === null) {
                this.lastResult = '没有可执行的 cron 声明';
                return;
              }
              void this.executeCron(slot.rule);
            })
            this.chip('执行 generic', false, true, () => this.runGeneric())
          }.width('100%')
          Text('cron / event 由 VPN 扩展在隧道运行期间自动调度；声明在隧道启动时读取，改动后需重启隧道。generic 只能在这里手动执行。')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        Column({ space: 6 }) {
          Row({ space: 8 }) {
            this.chip(this.webRunning ? 'ArkWeb 运行中…' : '在 ArkWeb 试跑 generic', false,
              !this.webRunning, () => { void this.runGenericWeb(); })
            Text(this.webReady ? 'ArkWeb 就绪（前台）' : 'ArkWeb 加载中…')
              .fontSize(NativeUiTheme.MICRO)
              .fontColor(this.webReady ? $r('app.color.native_success') : $r('app.color.native_muted'))
              .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.width('100%').alignItems(VerticalAlign.Center)
          Text('$httpClient 只允许本机 external-controller；$persistentStore 写入 preferences；两个运行时注入同一套 API。')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })

        if (this.error.length > 0) {
          Text(this.error).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_error')).width('100%')
        }
        if (this.summary.length > 0) {
          Text(this.summary).fontSize(NativeUiTheme.MICRO)
            .fontColor($r('app.color.native_muted')).width('100%')
        }
        Text(`$persistentStore：${this.storeSize} 项`).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).width('100%')
        if (this.lastResult.length > 0) {
          Text(this.lastResult).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_text')).width('100%')
        }
        // 页面内 ArkWeb 运行时：1×1 隐藏宿主，仅用于 runJavaScript 与桥接回调。
        Web({ src: $rawfile(WEB_RUNTIME_PAGE), controller: this.webController })
          .javaScriptAccess(true)
          .domStorageAccess(false)
          .fileAccess(false)
          .javaScriptProxy({
            object: this.webBridge,
            name: WEB_BRIDGE_NAME,
            methodList: WEB_BRIDGE_METHODS,
            controller: this.webController
          })
          .onPageEnd(() => {
            this.webReady = true;
          })
          .width(1)
          .height(1)
          .opacity(0.01)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
    .scrollBar(BarState.Off)
  }
}
