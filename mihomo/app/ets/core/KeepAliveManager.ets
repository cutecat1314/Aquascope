/**
 * Pure-ArkTS continuous background task manager & 30s watchdog for Stage UIAbility.
 *
 *  - Preferred mode: taskKeeping (compute long task, no 10-min LiveView progress quota)
 *  - Fallback mode: dataTransfer (when taskKeeping ACL is unavailable)
 *  - Never attaches dataTransfer onto taskKeeping/audioPlayback simultaneously
 *  - Listens to continuousTaskCancel for second-level re-application (budget = 3)
 *  - Runs a 30s watchdog timer and EntryAbility.onBackground() recovery hook
 */
import { bundleManager, common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'KeepAliveManager';

export const MODE_TASK_KEEPING = 'taskKeeping';
export const MODE_DATA_TRANSFER = 'dataTransfer';
export const MODE_AUDIO_PLAYBACK = 'audioPlayback';

const REASON_DATA_TRANSFER_FATAL: number[] = [4, 12];
const KEEPALIVE_REAPPLY_BUDGET = 3;
const WATCHDOG_INTERVAL_MS = 30000;
const BG_TASK_CALL_TIMEOUT_MS = 3000;
const BG_TASK_QUERY_TIMEOUT_MS = 2000;

function withTimeout<T>(task: Promise<T>, ms: number, label: string): Promise<T> {
  return new Promise<T>((resolve: (v: T) => void, reject: (e: Error) => void) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        reject(new Error(`${label} timeout after ${ms}ms`));
      }
    }, ms);
    task.then((val: T) => {
      if (!settled) {
        settled = true;
        clearTimeout(timer);
        resolve(val);
      }
    }).catch((err: Error) => {
      if (!settled) {
        settled = true;
        clearTimeout(timer);
        reject(err);
      }
    });
  });
}

export class KeepAliveManager {
  private static instance: KeepAliveManager | null = null;
  private desired: boolean = false;
  private activeModes: string[] = [MODE_TASK_KEEPING];
  private reapplyBudget: number = KEEPALIVE_REAPPLY_BUDGET;
  private watchdogTimer: number = -1;
  private listenerRegistered: boolean = false;
  private reapplying: boolean = false;
  private context: common.UIAbilityContext | null = null;

  static getInstance(): KeepAliveManager {
    if (KeepAliveManager.instance === null) {
      KeepAliveManager.instance = new KeepAliveManager();
    }
    return KeepAliveManager.instance;
  }

  isDesired(): boolean {
    return this.desired;
  }

  async start(context: common.UIAbilityContext, preferredModes?: string[]): Promise<string[]> {
    this.context = context;
    this.desired = true;
    this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
    const requested = preferredModes && preferredModes.length > 0 ? preferredModes : [MODE_TASK_KEEPING];

    const running = await this.queryRunningModes(context);
    if (!this.desired) {
      return [];
    }
    let effective = running;
    if (running.length === 0) {
      effective = await this.startWithFallback(context, requested);
    }
    if (!this.desired) {
      await this.stop(context);
      return [];
    }
    this.activeModes = effective;
    this.registerCancelListener();
    this.startWatchdog();
    return effective;
  }

  async stop(context?: common.UIAbilityContext): Promise<void> {
    this.desired = false;
    this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
    this.stopWatchdog();
    if (this.listenerRegistered) {
      try {
        backgroundTaskManager.off('continuousTaskCancel');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'continuousTaskCancel listener removal skipped: %{public}s', JSON.stringify(e));
      }
      this.listenerRegistered = false;
    }
    const ctx = context ?? this.context;
    if (ctx === null) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(ctx);
      hilog.warn(DOMAIN, TAG, 'stopBackgroundRunning completed');
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'stopBackgroundRunning skipped: %{public}s', JSON.stringify(e));
    }
  }

  /** Invoked from EntryAbility.onBackground() to guarantee continuous task survival. */
  async ensureFromBackground(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    if (!this.desired) {
      return;
    }
    const running = await this.queryRunningModes(context);
    if (running.length > 0) {
      return;
    }
    try {
      const effective = await this.startWithFallback(context, this.activeModes);
      this.activeModes = effective;
      this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
      hilog.warn(DOMAIN, TAG, 'onBackground keep-alive restored: %{public}s', JSON.stringify(effective));
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'onBackground keep-alive restore failed: %{public}s', JSON.stringify(err));
    }
  }

  async queryRunningModes(context: common.UIAbilityContext): Promise<string[]> {
    try {
      const tasks = await withTimeout(
        backgroundTaskManager.getAllContinuousTasks(context),
        BG_TASK_QUERY_TIMEOUT_MS,
        'getAllContinuousTasks'
      );
      for (let i = 0; i < tasks.length; i++) {
        const modes = tasks[i].backgroundModes ?? [];
        if (modes.includes(MODE_TASK_KEEPING) ||
          modes.includes(MODE_DATA_TRANSFER) ||
          modes.includes(MODE_AUDIO_PLAYBACK)) {
          return modes;
        }
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'queryRunningModes failed: %{public}s', JSON.stringify(err));
    }
    return [];
  }

  private async startWithFallback(context: common.UIAbilityContext, requested: string[]): Promise<string[]> {
    const candidates: string[][] = [requested];
    if (!requested.includes(MODE_TASK_KEEPING)) {
      candidates.push([MODE_TASK_KEEPING]);
    }
    if (!requested.includes(MODE_DATA_TRANSFER)) {
      candidates.push([MODE_DATA_TRANSFER]);
    }
    let lastError: Error | null = null;
    for (let i = 0; i < candidates.length; i++) {
      const modes = candidates[i];
      const timeout = modes.length === 1 && modes[0] === MODE_TASK_KEEPING ? 1500 : BG_TASK_CALL_TIMEOUT_MS;
      try {
        await this.startTaskOnContext(context, modes, timeout);
        this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
        hilog.warn(DOMAIN, TAG, 'background task started, modes: %{public}s', JSON.stringify(modes));
        return modes;
      } catch (err) {
        lastError = err instanceof Error ? err : new Error(String(err));
        hilog.warn(DOMAIN, TAG, 'start background task %{public}s failed: %{public}s',
          JSON.stringify(modes), lastError.message);
        const running = await this.queryRunningModes(context);
        if (running.length > 0) {
          this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
          return running;
        }
      }
    }
    throw lastError ?? new Error('start background task failed');
  }

  private async startTaskOnContext(
    context: common.UIAbilityContext,
    modes: string[],
    timeoutMs: number
  ): Promise<void> {
    let bundleName = context.abilityInfo?.bundleName ?? '';
    if (bundleName.length === 0) {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      );
      bundleName = info.name;
    }
    const wantInfo: wantAgent.WantAgentInfo = {
      wants: [{ bundleName: bundleName, abilityName: 'EntryAbility' }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    try {
      const agent = await withTimeout(wantAgent.getWantAgent(wantInfo), BG_TASK_QUERY_TIMEOUT_MS, 'getWantAgent');
      await withTimeout(
        backgroundTaskManager.startBackgroundRunning(context, modes, agent),
        timeoutMs,
        `startBackgroundRunning(${modes.join('+')})`
      );
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  private registerCancelListener(): void {
    if (this.listenerRegistered) {
      return;
    }
    try {
      backgroundTaskManager.on('continuousTaskCancel', (info: backgroundTaskManager.ContinuousTaskCancelInfo) => {
        hilog.warn(DOMAIN, TAG, 'continuousTaskCancel id=%{public}d reason=%{public}d', info.id, info.reason);
        if (!this.desired || this.reapplyBudget <= 0) {
          return;
        }
        if (REASON_DATA_TRANSFER_FATAL.includes(info.reason)) {
          this.activeModes = [MODE_TASK_KEEPING];
        }
        this.reapplyBudget -= 1;
        setTimeout(() => {
          void this.reapplyIfNeeded('cancel-event');
        }, 800);
      });
      this.listenerRegistered = true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'continuousTaskCancel listener unavailable: %{public}s', JSON.stringify(e));
    }
  }

  private startWatchdog(): void {
    if (this.watchdogTimer >= 0) {
      return;
    }
    this.watchdogTimer = setInterval(() => {
      void this.reapplyIfNeeded('watchdog-30s');
    }, WATCHDOG_INTERVAL_MS);
  }

  private stopWatchdog(): void {
    if (this.watchdogTimer >= 0) {
      clearInterval(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
  }

  private async reapplyIfNeeded(trigger: string): Promise<void> {
    if (!this.desired || this.reapplying || this.context === null) {
      return;
    }
    this.reapplying = true;
    try {
      const running = await this.queryRunningModes(this.context);
      if (running.length > 0) {
        this.reapplyBudget = KEEPALIVE_REAPPLY_BUDGET;
        return;
      }
      if (this.reapplyBudget <= 0) {
        hilog.warn(DOMAIN, TAG, 'keep-alive reapply budget exhausted (trigger=%{public}s)', trigger);
        return;
      }
      const effective = await this.startWithFallback(this.context, this.activeModes);
      this.activeModes = effective;
      hilog.warn(DOMAIN, TAG, 'keep-alive reapplied (%{public}s): %{public}s', trigger, JSON.stringify(effective));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'keep-alive reapply failed (%{public}s): %{public}s', trigger, JSON.stringify(e));
    } finally {
      this.reapplying = false;
    }
  }
}
