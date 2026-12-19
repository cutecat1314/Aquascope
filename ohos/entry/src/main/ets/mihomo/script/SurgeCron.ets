/**
 * Cron scheduler for Surge `cron` declarations.
 *
 * The scheduler only decides *when* to fire; what a fired script does is outside
 * this module, because the pinned kernel has no script engine yet (see
 * docs/P4-SCRIPT-ENGINE-20261217.md). Keeping that split means the same scheduler
 * can drive goja later without changing the declaration format.
 */
import { ScriptRule } from './ScriptDecl';
import { CronSpec, nextRun, parseCron } from './CronExpr';

export interface CronSlot {
  rule: ScriptRule;
  at: Date;
}

export interface CronSink {
  onCron(rule: ScriptRule): void;
}

/** Earliest cron rule due after `now`, ignoring rules whose expression is invalid. */
export function nextDueCron(rules: ScriptRule[], now: Date): CronSlot | null {
  let best: CronSlot | null = null;
  for (let i = 0; i < rules.length; i++) {
    const rule = rules[i];
    if (rule.kind !== 'cron') {
      continue;
    }
    const spec: CronSpec | null = parseCron(rule.cron);
    if (spec === null) {
      continue;
    }
    const at = nextRun(spec, now);
    if (at === null) {
      continue;
    }
    if (best === null || at.getTime() < best.at.getTime()) {
      best = { rule: rule, at: at };
    }
  }
  return best;
}

const MIN_ARM_DELAY_MS = 1000;

/**
 * Timer wrapper: re-arms itself for the next due rule. `setTimeout` is used instead
 * of `setInterval` so a long delay cannot drift into a burst of fires.
 */
export class CronScheduler {
  private timer: number = -1;
  private rules: ScriptRule[] = [];
  private sink: CronSink | null = null;

  start(rules: ScriptRule[], sink: CronSink): void {
    this.stop();
    this.rules = rules;
    this.sink = sink;
    this.arm();
  }

  stop(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  isRunning(): boolean {
    return this.timer >= 0;
  }

  private arm(): void {
    const slot = nextDueCron(this.rules, new Date());
    if (slot === null) {
      return;
    }
    const delay = Math.max(MIN_ARM_DELAY_MS, slot.at.getTime() - Date.now());
    const rule = slot.rule;
    this.timer = setTimeout(() => {
      this.timer = -1;
      const current = this.sink;
      if (current !== null) {
        current.onCron(rule);
      }
      this.arm();
    }, delay);
  }
}
