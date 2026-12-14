import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

/** Keep the native proxy process alive while the separate VPN process runs. */
export class OhosBackground {
  private active: boolean = false;
  private stopping: boolean = false;
  // MCP and VPN may each request the same DATA_TRANSFER task. The system only
  // exposes one start/stop pair, so ownership is tracked by name; a duplicate
  // release from one owner cannot drop another owner's hold.
  private owners: Set<string> = new Set();
  private operation: Promise<void> = Promise.resolve();
  private cancelListener: (() => void) | null = null;
  private context: common.UIAbilityContext;
  private cancelled: () => void;

  constructor(context: common.UIAbilityContext, cancelled: () => void) {
    this.context = context;
    this.cancelled = cancelled;
  }

  /** Add an owner hold; the task keeps running until every owner releases. */
  async acquire(owner: string): Promise<void> {
    if (this.owners.has(owner)) return this.start();
    this.owners.add(owner);
    try {
      await this.start();
    } catch (error) {
      // A failed start never became a hold. Remove only this new request; an
      // older owner may still need the task and must not be dropped.
      this.owners.delete(owner);
      if (this.owners.size === 0 && this.active) await this.stop().catch(() => {});
      throw error instanceof Error ? error : new Error('background_start_failed');
    }
  }

  /** Remove one owner hold. The system task stops after the last owner. */
  release(owner: string): Promise<void> {
    this.owners.delete(owner);
    if (this.owners.size > 0) return Promise.resolve();
    return this.stop();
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
    if (typeof backgroundTaskManager.startBackgroundRunning !== 'function') {
      throw new Error('background_unavailable');
    }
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
      this.owners.clear();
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
    // start() and stop() are serialized. Re-check active here, after an older
    // pending start has finished, so stopping during startup cannot leave a
    // newly active system task behind.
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
