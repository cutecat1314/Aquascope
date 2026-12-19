import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';

/** Ability wall time, including the first NAPI/Go call and TUN creation. */
export interface StartupMetrics {
  configSource: string;
  bridgeMs: number;
  configMs: number;
  tunMs: number;
  controllerMs: number;
  totalMs: number;
}

export function recordStartup(context: common.Context, metrics: StartupMetrics): void {
  const payload: string = JSON.stringify(metrics);
  try {
    const file = fs.openSync(`${context.filesDir}/mihomo/p1-startup.json`,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try { fs.writeSync(file.fd, payload); } finally { fs.closeSync(file); }
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
  console.info(`mihomo-p1 startup ${payload}`);
}
