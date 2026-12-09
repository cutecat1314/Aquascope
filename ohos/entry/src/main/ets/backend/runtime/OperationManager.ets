export type BudgetClass = 'ordinary' | 'compute' | 'network' | 'system_interaction';

export type OperationState = 'pending' | 'succeeded' | 'failed' | 'cancelled' | 'timed_out';

export interface OperationSnapshot {
  operationId: number;
  method: string;
  budget: BudgetClass;
  state: OperationState;
  submitted: boolean;
  cancelRequested: boolean;
  budgetMs: number;
  startedMs: number;
  pausedMs: number;
  pauseStartedMs: number;
  epoch: number;
  output: string;
  error: string;
}

const DEFAULT_BUDGET_MS: number = 45 * 1000;

export class OperationManager {
  private nextId: number = 1;
  private epoch: number = 1;
  private operations: Map<number, OperationSnapshot> = new Map<number, OperationSnapshot>();

  begin(method: string, budget: BudgetClass, nowMs: number,
        budgetMs: number = DEFAULT_BUDGET_MS): number {
    const operationId = this.nextId++;
    this.operations.set(operationId, {
      operationId: operationId,
      method: method,
      budget: budget,
      state: 'pending',
      submitted: false,
      cancelRequested: false,
      budgetMs: budgetMs > 0 ? budgetMs : DEFAULT_BUDGET_MS,
      startedMs: nowMs,
      pausedMs: 0,
      pauseStartedMs: -1,
      epoch: this.epoch,
      output: '',
      error: '',
    });
    return operationId;
  }

  submit(operationId: number, output: string): boolean {
    const operation = this.operations.get(operationId);
    if (!operation || operation.state !== 'pending') {
      return false;
    }
    operation.state = 'succeeded';
    operation.submitted = true;
    operation.output = output;
    return true;
  }

  fail(operationId: number, error: string): boolean {
    const operation = this.operations.get(operationId);
    if (!operation || operation.state !== 'pending') {
      return false;
    }
    operation.state = 'failed';
    operation.error = error;
    return true;
  }

  cancel(operationId: number): boolean {
    const operation = this.operations.get(operationId);
    if (!operation || operation.state !== 'pending') {
      return false;
    }
    operation.state = 'cancelled';
    operation.cancelRequested = true;
    return true;
  }

  pause(operationId: number, nowMs: number): boolean {
    const operation = this.operations.get(operationId);
    if (!operation || operation.state !== 'pending' ||
        operation.pauseStartedMs >= 0) {
      return false;
    }
    operation.pauseStartedMs = nowMs;
    return true;
  }

  resume(operationId: number, nowMs: number): boolean {
    const operation = this.operations.get(operationId);
    if (!operation || operation.state !== 'pending' ||
        operation.pauseStartedMs < 0) {
      return false;
    }
    if (nowMs > operation.pauseStartedMs) {
      operation.pausedMs += nowMs - operation.pauseStartedMs;
    }
    operation.pauseStartedMs = -1;
    return true;
  }

  snapshot(operationId: number): OperationSnapshot | null {
    return this.operations.get(operationId) ?? null;
  }

  remainingMs(operationId: number, nowMs: number): number {
    const operation = this.operations.get(operationId);
    if (!operation) {
      return 0;
    }
    const effectiveNow = operation.pauseStartedMs >= 0
      ? operation.pauseStartedMs : nowMs;
    const elapsed = effectiveNow - operation.startedMs - operation.pausedMs;
    return Math.max(0, operation.budgetMs - elapsed);
  }

  expire(nowMs: number): number {
    let expired = 0;
    for (const operation of this.operations.values()) {
      if (operation.state !== 'pending' || this.remainingMs(operation.operationId, nowMs) > 0) {
        continue;
      }
      operation.state = 'timed_out';
      operation.cancelRequested = true;
      operation.error = 'operation_timeout';
      expired += 1;
    }
    return expired;
  }

  currentEpoch(): number {
    return this.epoch;
  }
}