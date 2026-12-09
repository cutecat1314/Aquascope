export interface ShutdownStageResult {
  stage: string;
  ok: boolean;
  error: string;
}

export type ShutdownStageRunner = (stage: string) => Promise<void>;

export class OhosShutdown {
  private readonly run: ShutdownStageRunner;
  private stageIndex: number = 0;

  constructor(run: ShutdownStageRunner) {
    this.run = run;
  }

  async quiesce(): Promise<ShutdownStageResult> {
    return this.stage('quiesce');
  }

  async drain(): Promise<ShutdownStageResult> {
    return this.stage('drain');
  }

  async flush(): Promise<ShutdownStageResult> {
    return this.stage('flush');
  }

  async dispose(): Promise<ShutdownStageResult> {
    return this.stage('dispose');
  }

  async shutdown(): Promise<ShutdownStageResult[]> {
    const results: ShutdownStageResult[] = [];
    for (const stage of ['quiesce', 'drain', 'flush', 'dispose']) {
      const result = await this.stage(stage);
      results.push(result);
      if (!result.ok) {
        break;
      }
    }
    return results;
  }

  acceptingWrites(): boolean {
    return this.stageIndex === 0;
  }

  private async stage(stage: string): Promise<ShutdownStageResult> {
    try {
      await this.run(stage);
      this.stageIndex++;
      return { stage, ok: true, error: '' };
    } catch (error) {
      return { stage, ok: false, error: (error as Error).message };
    }
  }
}