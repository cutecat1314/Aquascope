import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

/** Keep the native proxy process alive while the separate VPN process runs. */
export class OhosBackground {
  private active: boolean = false;
  private stopping: boolean = false;
  private operation: Promise<void> = Promise.resolve();
  private cancelListener: (() => void) | null = null;
  private context: common.UIAbilityContext;
  private cancelled: () => void;

  constructor(context: common.UIAbilityContext, cancelled: () => void) {
    this.context = context;
    this.cancelled = cancelled;
  }

  start(): Promise<void> {
    const starting: Promise<void> = this.operation.then(() => this.startTask());
    this.operation = starting.catch(() => {});
    return starting;
  }

  stop(): Promise<void> {
    const stopping: Promise<void> = this.operation.then(() => this.stopTask());
    this.operation = stopping.catch(() => {});
    return stopping;
  }

  private async startTask(): Promise<void> {
    if (this.active) return;
    try {
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: this.context.abilityInfo.bundleName, abilityName: 'EntryAbility' }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      await backgroundTaskManager.startBackgroundRunning(this.context,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
    } catch (error) {
      throw new Error((error as Error).message);
    }
    this.active = true;
    // A callback already queued by the system can arrive after off(). Give
    // each task its own listener identity so it cannot cancel a replacement.
    const listener = (): void => {
      if (!this.active || this.cancelListener !== listener) return;
      this.active = false;
      this.detachListener();
      if (!this.stopping) this.cancelled();
    };
    this.cancelListener = listener;
    try {
      backgroundTaskManager.on('continuousTaskCancel', listener);
    } catch (error) {
      await this.stopTask().catch(() => {});
      throw new Error((error as Error).message);
    }
  }

  private async stopTask(): Promise<void> {
    if (!this.active) return;
    // Preserve active state on failure so a subsequent stop can retry.
    this.stopping = true;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (error) {
      throw new Error((error as Error).message);
    } finally {
      this.stopping = false;
    }
    this.active = false;
    this.detachListener();
  }

  private detachListener(): void {
    const listener = this.cancelListener;
    this.cancelListener = null;
    if (listener === null) return;
    try {
      backgroundTaskManager.off('continuousTaskCancel', listener);
    } catch (_) {
      // Unsubscription failure must not skip task release or VPN cancellation.
    }
  }
}
