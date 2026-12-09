export type ExportFormat = 'har' | 'zip' | 'request' | 'response' | 'combined' |
  'body' | 'frame' | 'media';

export type JobState = 'running' | 'completed' | 'cancelled' | 'failed';

export interface JobSnapshot {
  jobId: number;
  kind: string;
  state: JobState;
  processed: number;
  total: number;
  progress: number;
  resultPath: string;
  error: string;
}

export interface RedactionConfig {
  enabled: boolean;
  replacement: string;
  headerNames: string[];
  bodyLiterals: string[];
}

export class ExportService {
  private jobs: Map<number, JobSnapshot> = new Map<number, JobSnapshot>();
  private nextId: number = 1;

  start(kind: string, total: number): number {
    const jobId = this.nextId++;
    this.jobs.set(jobId, {
      jobId: jobId,
      kind: kind,
      state: 'running',
      processed: 0,
      total: total,
      progress: 0,
      resultPath: '',
      error: '',
    });
    return jobId;
  }

  progress(jobId: number, processed: number): boolean {
    const job = this.jobs.get(jobId);
    if (!job || job.state !== 'running') {
      return false;
    }
    job.processed = Math.min(processed, job.total);
    job.progress = job.total === 0 ? 1 : job.processed / job.total;
    return true;
  }

  cancel(jobId: number): boolean {
    const job = this.jobs.get(jobId);
    if (!job || job.state !== 'running') {
      return false;
    }
    job.state = 'cancelled';
    job.resultPath = '';
    return true;
  }

  complete(jobId: number, resultPath: string): boolean {
    const job = this.jobs.get(jobId);
    if (!job || job.state !== 'running') {
      return false;
    }
    job.state = 'completed';
    job.processed = job.total;
    job.progress = 1;
    job.resultPath = resultPath;
    return true;
  }

  fail(jobId: number, error: string): boolean {
    const job = this.jobs.get(jobId);
    if (!job || job.state !== 'running') {
      return false;
    }
    job.state = 'failed';
    job.error = error;
    return true;
  }

  snapshot(jobId: number): JobSnapshot | null {
    return this.jobs.get(jobId) ?? null;
  }

  remove(jobId: number): boolean {
    return this.jobs.delete(jobId);
  }

  static redactText(text: string, config: RedactionConfig): string {
    if (!config.enabled || text.length === 0) {
      return text;
    }
    let output = text;
    for (const literal of config.bodyLiterals) {
      if (literal.length === 0) {
        continue;
      }
      output = output.split(literal).join(config.replacement);
    }
    return output;
  }

  static redactHeaders(headers: Object[], config: RedactionConfig): Object[] {
    if (!config.enabled) {
      return headers;
    }
    const sensitive = new Set<string>();
    for (const name of config.headerNames) {
      sensitive.add(name.toLowerCase());
    }
    return headers.map((header): Record<string, Object> => {
      const record = header as Record<string, Object>;
      const name = typeof record['name'] === 'string' ? record['name'] as string : '';
      if (!sensitive.has(name.toLowerCase())) {
        return record;
      }
      const redacted: Record<string, Object> = {
        'name': name,
        'value': config.replacement,
      };
      return redacted;
    });
  }

  static exportCertificateJson(certificate: Object): string {
    return JSON.stringify(certificate);
  }

  static isCancelled(snapshot: JobSnapshot): boolean {
    return snapshot.state === 'cancelled';
  }

  static isSuccess(snapshot: JobSnapshot): boolean {
    return snapshot.state === 'completed' && snapshot.resultPath.length > 0;
  }
}