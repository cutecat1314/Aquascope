/**
 * 任务类脚本（cron / event）的常驻宿主。
 *
 * 运行在 VPN 扩展进程（MihomoVpnAbility），隧道会话期间自动调度与触发：
 * - cron 由 CronScheduler 按声明时刻触发；
 * - event 由 `vpn-start` / `vpn-stop`（隧道启停）和 `network-change`（NetConnection）触发；
 * - 声明 = 脚本页保存的手动声明 + 已启用模块的 `[Script]` 任务类声明；
 * - `generic` 只由脚本页按钮手动触发，不在宿主调度范围内。
 *
 * 页面（UI 进程）只负责声明编辑、校验、引擎安装与手动试跑；它不再启动第二个调度器，
 * 也不订阅隧道/网络事件，因此不存在重复执行。
 */
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@ohos.base';
import { common } from '@kit.AbilityKit';
import { CONTROLLER_ENDPOINT_PORT } from '../core/MihomoController';
import { loadStoredSecret } from '../core/SecretStore';
import { loadEnabledModuleAdditions, loadScriptDeclarations, ModuleAdditions } from '../data/MitmHooks';
import { isTaskKind, parseScriptConfig, ScriptRule, SUPPORTED_EVENTS } from './ScriptDecl';
import { CronScheduler, CronSink } from './SurgeCron';
import { argumentForScriptPath, ControllerAccess, DeviceScriptIo, ScriptCacheIo, ScriptOutcome, ScriptRunResult, ScriptStore, runScriptFetched } from './ScriptRun';
import { DeviceScriptFetcher } from './ScriptRemote';
import { DeviceEngineIo, enginePath, enginePresent } from './ScriptEngine';
import { NetworkChange, NetworkChangeGate, NETWORK_DEBOUNCE_MS, networkTypeName, NetworkState } from './NetworkChange';

/** 任务类声明行（cron / event / generic）；模块 additions 里还可能有 HTTP 钩子行。 */
export function taskDeclarationLines(text: string): string[] {
  const lines: string[] = [];
  const parts = text.split('\n');
  for (let i = 0; i < parts.length; i++) {
    const line = parts[i].trim();
    if (line.startsWith('cron ') || line.startsWith('event ') || line.startsWith('generic ') ||
      line.startsWith('network-changed ')) {
      lines.push(line);
    }
  }
  return lines;
}

/** 手动声明 + 模块 additions 里的任务类行合并成一份声明文本。 */
export function mergeTaskDeclarations(base: string, additions: string): string {
  const taskLines = taskDeclarationLines(additions);
  if (taskLines.length === 0) {
    return base;
  }
  return `${base.trim()}\n${taskLines.join('\n')}`;
}

function scriptName(path: string): string {
  const parts = path.split('/');
  return parts.length === 0 ? path : parts[parts.length - 1];
}

/** 宿主依赖；设备实现见 `deviceTaskHostPort`，主机测试可注入内存实现。 */
export interface TaskHostPort {
  loadDeclarations(): Promise<string>;
  moduleAdditions(): ModuleAdditions;
  engineReady(): boolean;
 /** 把磁盘上的引擎装载进当前进程（每个进程需各自 dlopen）。 */
  loadEngine(): void;
  loadSecret(): Promise<string>;
  loadStore(): Promise<Map<string, string>>;
  mergeStore(updates: Map<string, string>): Promise<void>;
  execute(kind: string, rule: ScriptRule, event: Map<string, string> | undefined,
    store: Map<string, string>, secret: string,
    argument: Map<string, string> | undefined): Promise<ScriptRunResult>;
  /** `extra` 携带默认网络状态（network / connected / netId / source）。 */
  watchNetwork(fire: (name: string, detail: string, extra?: Map<string, string>) => void): () => void;
  log(line: string): void;
}

/** 读默认网络状态；没有默认网络或读取失败时给出安全值（不上报、不抛错）。 */
function readDefaultNetworkState(): NetworkState {
  try {
    if (!connection.hasDefaultNetSync()) {
      return { netId: 0, type: 'none', connected: false, vpn: false };
    }
    const handle = connection.getDefaultNetSync();
    const caps = connection.getNetCapabilitiesSync(handle);
    const bearers: number[] = caps.bearerTypes;
    let vpn = bearers.indexOf(connection.NetBearType.BEARER_VPN) >= 0;
    const capList = caps.networkCap;
    if (capList !== undefined && capList.indexOf(connection.NetCap.NET_CAPABILITY_NOT_VPN) < 0) {
      vpn = true;
    }
    return { netId: handle.netId, type: networkTypeName(bearers), connected: true, vpn: vpn };
  } catch (err) {
    return { netId: 0, type: 'unknown', connected: false, vpn: false };
  }
}

/**
 * 订阅网络变化 → `network-change`；返回取消订阅函数。
 *
 * 只上报「默认网络」的状态变化，并且经 `NetworkChangeGate` 去重 / 防抖 / 过滤 VPN：
 * 隧道自身成为默认网络不算网络变化，一次切换的多个回调只触发一次脚本。
 */
export function watchNetworkChanges(
  fire: (name: string, detail: string, extra?: Map<string, string>) => void
): () => void {
  let owned: connection.NetConnection | null = null;
  let gate: NetworkChangeGate | null = null;
  const observe = (source: string): void => {
    const current = gate;
    if (current === null) {
      return;
    }
    current.observe(readDefaultNetworkState(), source);
  };
  try {
    const conn = connection.createNetConnection();
    const active = new NetworkChangeGate(NETWORK_DEBOUNCE_MS, (change: NetworkChange): void => {
      const extra = new Map<string, string>();
      extra.set('network', change.state.type);
      extra.set('connected', change.state.connected ? 'true' : 'false');
      extra.set('netId', String(change.state.netId));
      extra.set('source', change.source);
      console.info(`mihomo-script network change: ${change.detail} (${change.source})`);
      fire('network-change', change.detail, extra);
    });
    active.seed(readDefaultNetworkState());
    gate = active;
    conn.on('netAvailable', (data: connection.NetHandle) => {
      observe(`netAvailable:${data.netId}`);
    });
    conn.on('netCapabilitiesChange', (data: connection.NetCapabilityInfo) => {
      observe(`netCapabilitiesChange:${data.netHandle.netId}`);
    });
    conn.on('netLost', (data: connection.NetHandle) => {
      observe(`netLost:${data.netId}`);
    });
    conn.register((err: BusinessError) => {
      if (err) {
        console.warn(`mihomo-script network watcher unavailable: ${err.message}`);
      }
    });
    owned = conn;
  } catch (err) {
    console.warn(`mihomo-script network watcher unavailable: ${err instanceof Error ? err.message : String(err)}`);
    if (gate !== null) {
      gate.dispose();
    }
    return (): void => {};
  }
  const conn = owned;
  const active = gate;
  return (): void => {
    if (active !== null) {
      active.dispose();
    }
    if (conn === null) {
      return;
    }
    try {
      conn.unregister((err: BusinessError) => {
        if (err) {
          console.warn(`mihomo-script network watcher stop failed: ${err.message}`);
        }
      });
    } catch (err) {
      console.warn(`mihomo-script network watcher stop failed: ${err instanceof Error ? err.message : String(err)}`);
    }
  };
}

export class ScriptTaskHost implements CronSink {
  private readonly port: TaskHostPort;
  private readonly scheduler: CronScheduler = new CronScheduler();
  private rules: ScriptRule[] = [];
  /** 启用模块脚本的 `$argument`（键为声明里的 script-path）。 */
  private argumentByPath: Record<string, Record<string, string>> = {};
  private unwatch: (() => void) | null = null;
  private started: boolean = false;
  private lastResult: string = '';
  private eventState: string = '未触发';

  constructor(port: TaskHostPort) {
    this.port = port;
  }

  isRunning(): boolean {
    return this.started;
  }

  lastStatus(): string {
    return this.lastResult;
  }

  lastEvent(): string {
    return this.eventState;
  }

  async start(): Promise<void> {
    if (this.started) {
      return;
    }
    const base = await this.port.loadDeclarations();
    const additions: ModuleAdditions = this.port.moduleAdditions();
    const merged = mergeTaskDeclarations(base, additions.declarations);
    this.argumentByPath = additions.scriptArguments;
    const parsed = parseScriptConfig(merged);
    if (!parsed.ok) {
      this.lastResult = `脚本声明无效：${parsed.error}`;
      this.port.log(`mihomo-script host not started: ${parsed.error}`);
      return;
    }
    this.started = true;
    // `enable=false` 的声明保留在文本里但不调度、不触发（与 Loon 一致）。
    const active: ScriptRule[] = parsed.rules.filter((rule: ScriptRule): boolean => rule.enabled !== false);
    this.rules = active;
    if (this.port.engineReady()) {
      this.port.loadEngine();
    } else {
      this.lastResult = '脚本引擎未安装（在脚本页下载）';
    }
    this.scheduler.start(active, this);
    this.unwatch = this.port.watchNetwork((name: string, detail: string, extra?: Map<string, string>): void => {
      void this.fireEvent(name, detail, extra);
    });
    this.port.log(`mihomo-script host started rules=${active.length} disabled=${parsed.rules.length - active.length} engine=${this.port.engineReady()}`);
    await this.fireEvent('vpn-start', 'started');
  }

  /** 隧道结束：停止定时器、退订网络事件，并尽力触发一次 `vpn-stop`。 */
  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    this.scheduler.stop();
    const unwatch = this.unwatch;
    this.unwatch = null;
    if (unwatch !== null) {
      unwatch();
    }
    void this.fireEvent('vpn-stop', 'stopped');
    this.port.log('mihomo-script host stopped');
  }

  onCron(rule: ScriptRule): void {
    void this.executeTask('cron', rule, undefined);
  }

  /** 触发所有匹配的 event 声明；声明非任务事件名时忽略。 */
  async fireEvent(name: string, detail: string, extra?: Map<string, string>): Promise<void> {
    if (SUPPORTED_EVENTS.indexOf(name) < 0) {
      return;
    }
    this.eventState = `最近事件：${name}（${detail}）`;
    const event = new Map<string, string>();
    if (extra !== undefined) {
      extra.forEach((value: string, key: string): void => {
        event.set(key, value);
      });
    }
    event.set('name', name);
    event.set('detail', detail);
    const snapshot = this.rules.slice();
    for (let i = 0; i < snapshot.length; i++) {
      const rule = snapshot[i];
      if (rule.kind === 'event' && rule.eventName === name) {
        await this.executeTask('event', rule, event);
      }
    }
  }

  private async executeTask(kind: string, rule: ScriptRule, event: Map<string, string> | undefined): Promise<void> {
    if (!isTaskKind(kind)) {
      return;
    }
    if (!this.port.engineReady()) {
      this.lastResult = '脚本引擎未安装（在脚本页下载）';
      this.port.log(`mihomo-script ${kind} skipped: engine not installed`);
      return;
    }
    try {
      const store = await this.port.loadStore();
      const secret = await this.port.loadSecret();
      const argument = argumentForScriptPath(this.argumentByPath, rule.scriptPath);
      const result = await this.port.execute(kind, rule, event, store, secret, argument);
      const outcome: ScriptOutcome = result.outcome;
      if (outcome.storeUpdates.size > 0) {
        await this.port.mergeStore(outcome.storeUpdates);
      }
      if (!result.ok) {
        this.lastResult = `执行失败：${outcome.error}`;
        this.port.log(`mihomo-script ${kind} failed: ${outcome.error}`);
        return;
      }
      this.lastResult = `${kind} 执行完成 kind=${outcome.kind} logs=${outcome.logs.length}`;
      this.port.log(`mihomo-script ${kind} done kind=${outcome.kind} logs=${outcome.logs.length}`);
    } catch (err) {
      this.lastResult = `执行异常：${err instanceof Error ? err.message : String(err)}`;
      this.port.log(`mihomo-script ${kind} crashed: ${err instanceof Error ? err.message : String(err)}`);
    }
  }
}

/** 设备实现：preferences 存储、fs 脚本读取、进程内 goja 引擎、NetConnection 事件。 */
class DeviceTaskHostPort implements TaskHostPort {
  private readonly context: common.Context;
  private readonly filesDir: string;
  private readonly store: ScriptStore;
  private readonly io: ScriptCacheIo = new DeviceScriptIo();
  private readonly fetcher: DeviceScriptFetcher = new DeviceScriptFetcher();
  private readonly engineIo: DeviceEngineIo = new DeviceEngineIo();

  constructor(context: common.Context) {
    this.context = context;
    this.filesDir = context.filesDir;
    this.store = new ScriptStore(context);
  }

  loadDeclarations(): Promise<string> {
    return loadScriptDeclarations(this.context);
  }

  moduleAdditions(): ModuleAdditions {
    return loadEnabledModuleAdditions(this.context);
  }

  engineReady(): boolean {
    return enginePresent(this.filesDir);
  }

  loadEngine(): void {
    const loaded = this.engineIo.install(enginePath(this.filesDir));
    if (!loaded.ok) {
      console.warn(`mihomo-script engine load failed: ${loaded.error}`);
    }
  }

  loadSecret(): Promise<string> {
    return loadStoredSecret(this.context);
  }

  loadStore(): Promise<Map<string, string>> {
    return this.store.load();
  }

  mergeStore(updates: Map<string, string>): Promise<void> {
    return this.store.merge(updates);
  }

  async execute(kind: string, rule: ScriptRule, event: Map<string, string> | undefined,
    values: Map<string, string>, secret: string,
    argument: Map<string, string> | undefined): Promise<ScriptRunResult> {
    const access: ControllerAccess = { port: CONTROLLER_ENDPOINT_PORT, secret };
    return runScriptFetched(this.io, kind, scriptName(rule.scriptPath), rule.scriptPath, this.filesDir, values,
      this.fetcher, undefined, access, event, argument);
  }

  watchNetwork(fire: (name: string, detail: string, extra?: Map<string, string>) => void): () => void {
    return watchNetworkChanges(fire);
  }

  log(line: string): void {
    console.info(line);
  }
}

export function deviceTaskHostPort(context: common.Context): TaskHostPort {
  return new DeviceTaskHostPort(context);
}
