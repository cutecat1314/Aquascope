export interface RecoveryPorts {
  healthy: () => Promise<boolean>;
  recover: () => Promise<boolean>;
  exhausted: () => void;
}

/** Two consecutive failed probes, at most three rebuilds per extension lifetime. */
export class KernelRecovery {
  private cancelled: boolean = false;
  private pending: boolean = false;
  private failures: number = 0;
  private attempts: number = 0;
  private readonly ports: RecoveryPorts;
  constructor(ports: RecoveryPorts) { this.ports = ports; }

  cancel(): void { this.cancelled = true; }

  async poll(): Promise<void> {
    if (this.cancelled || this.pending) { return; }
    this.pending = true;
    try {
      let healthy: boolean = false;
      try { healthy = await this.ports.healthy(); } catch (_) {}
      if (this.cancelled) { return; }
      if (healthy) { this.failures = 0; return; }
      this.failures++;
      if (this.failures < 2) { return; }
      if (this.attempts >= 3) {
        this.cancelled = true;
        this.ports.exhausted();
        return;
      }
      this.attempts++;
      let recovered: boolean = false;
      try { recovered = await this.ports.recover(); } catch (_) {}
      if (this.cancelled) { return; }
      this.failures = recovered ? 0 : 1;
    } finally { this.pending = false; }
  }
}
