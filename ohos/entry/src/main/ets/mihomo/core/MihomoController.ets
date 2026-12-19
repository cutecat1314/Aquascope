/**
 * Starts and stops the kernel, and owns the two values that must not be baked
 * into the YAML on disk: the external-controller secret and the TUN fd.
 *
 * Order matters (see docs/INTERFACE-DELTA-P0.md and task book P0 item 4): init the
 * home directory, apply the config, and only then let the UI poll the REST
 * endpoints. stop() is safe to call when nothing is running, so a failed start
 * never leaves the ability stuck.
 *
 * Every stage is timed and recorded twice: as a `mihomo-p0 stage=` console line
 * (what tools/device/30-stage-timing.ps1 greps out of hilog) and as a JSON blob
 * under <filesDir>/mihomo/p0-stages.json plus the kernel's own /storage/p0-stages
 * key (what the same script reads back over the forwarded controller port).
 * Neither copy contains the secret.
 */
import { loadStoredSecret, persistSecret } from './SecretStore';
import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { MihomoApi } from '../data/MihomoApi';
import * as core from './MihomoBridge';

const SECRET_LENGTH = 32;
const CONTROLLER_PORT = 9090;
const STAGES_FILE = 'p0-stages.json';
const STAGES_STORAGE_KEY = 'p0-stages';

/** One measured stage of MihomoController.start(). */
export interface StageTiming {
  name: string;
  ms: number;
}

export interface StartOutcome {
  ok: boolean;
  stage: string;
  error: string;
  elapsedMs: number;
  /** Per-stage timings, always in execution order, even when the run failed. */
  stages: StageTiming[];
  /** Absolute path of the JSON record, empty when it could not be written. */
  recordPath: string;
}

export class MihomoController {
  private readonly context: common.Context;
  private api: MihomoApi | null = null;
  private running: boolean = false;
  private stages: StageTiming[] = [];

  constructor(context: common.Context) {
    this.context = context;
  }

  private async loadSecret(): Promise<string> {
    return loadControllerSecret(this.context);
  }

  /** Substitutes __SECRET__ / __TUN_FD__; the template itself stays read-only. */
  renderConfig(template: string, secret: string, tunFd: number): string {
    return template
      .replaceAll('__SECRET__', secret)
      .replaceAll('__TUN_FD__', `${tunFd}`);
  }

  /**
   * Runs one stage, records its duration and logs it. `console.info` is the only
   * logging surface the extension ability has, so the device scripts key on the
   * exact prefix `mihomo-p0 stage=`.
   */
  private async runStage<T>(name: string, work: () => Promise<T> | T): Promise<T> {
    const startedAt = Date.now();
    try {
      return await work();
    } finally {
      const ms = Date.now() - startedAt;
      this.stages.push({ name: name, ms: ms });
      console.info(`mihomo-p0 stage=${name} ms=${ms}`);
    }
  }

  async start(template: string, tunFd: number): Promise<StartOutcome> {
    const startedAt = Date.now();
    this.stages = [];
    const homeDir = `${this.context.filesDir}/mihomo`;
    let stage = 'init';

    const initResult = await this.runStage('init', () => core.kernelInit(homeDir));
    if (!initResult.ok) {
      return this.outcome(false, stage, initResult.error, startedAt);
    }
    // Persist the template, never the injected secret or the process-local fd.
    try {
      const configPath: string = `${homeDir}/config.min.yaml`;
      if (!fs.accessSync(configPath)) {
        const file = fs.openSync(configPath,
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        try { fs.writeSync(file.fd, template); } finally { fs.closeSync(file); }
      }
    } catch (err) {
      return this.outcome(false, stage, describe(err as Object), startedAt);
    }

    stage = 'secret';
    let secret = '';
    try {
      secret = await this.runStage('secret', () => this.loadSecret());
    } catch (err) {
      return this.outcome(false, stage, describe(err as Object), startedAt);
    }

    stage = 'render';
    const yaml = await this.runStage('render', () => this.renderConfig(template, secret, tunFd));

    stage = 'start';
    const startResult = await this.runStage('start', () => core.kernelStart(yaml));
    if (!startResult.ok) {
      return this.outcome(false, stage, startResult.error, startedAt);
    }

    stage = 'verify';
    this.api = new MihomoApi(CONTROLLER_PORT, secret);
    const api = this.api;
    const version = await this.runStage('verify', () => api.getVersion());
    if (!version.ok || version.data === undefined) {
      core.kernelStop();
      this.api = null;
      return this.outcome(false, stage, version.error, startedAt);
    }

    this.running = true;
    const outcome = this.outcome(true, 'ready', '', startedAt);
    outcome.recordPath = await this.recordStages(homeDir, version.data.version, startedAt);
    return outcome;
  }

  async stop(): Promise<StartOutcome> {
    const startedAt = Date.now();
    this.stages = [];
    const result = await this.runStage('stop', () => core.kernelStop());
    this.running = false;
    this.api = null;
    return {
      ok: result.ok,
      stage: 'stop',
      error: result.error,
      elapsedMs: Date.now() - startedAt,
      stages: this.stages.slice(),
      recordPath: ''
    };
  }

  isRunning(): boolean {
    return this.running && core.kernelIsRunning();
  }

  /** Null until start() succeeded; pages must handle that. */
  apiClient(): MihomoApi | null {
    return this.api;
  }

  private outcome(ok: boolean, stage: string, error: string, startedAt: number): StartOutcome {
    return {
      ok: ok,
      stage: stage,
      error: error,
      elapsedMs: Date.now() - startedAt,
      stages: this.stages.slice(),
      recordPath: ''
    };
  }

  /**
   * Writes the timing record the device acceptance scripts read: a file the shell
   * can cat, and the same JSON inside the kernel so it can be read over REST.
   */
  private async recordStages(homeDir: string, kernelVersion: string, startedAt: number): Promise<string> {
    const payload = JSON.stringify({
      totalMs: Date.now() - startedAt,
      kernelVersion: kernelVersion,
      stages: this.stages
    });
    const path = `${homeDir}/${STAGES_FILE}`;
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, payload);
      } finally {
        fs.closeSync(file);
      }
      console.info(`mihomo-p0 stages recorded at ${path}`);
    } catch (err) {
      console.error(`mihomo-p0 stages file failed: ${describe(err as Object)}`);
      return '';
    }
    const api = this.api;
    if (api !== null) {
      const stored = await api.putStorage(STAGES_STORAGE_KEY, payload);
      if (!stored.ok) {
        console.warn(`mihomo-p0 stages storage failed: ${stored.status} ${stored.error}`);
      }
    }
    return path;
  }
}

function describe(err: Object): string {
  return err instanceof Error ? err.message : JSON.stringify(err);
}

/**
 * The controller secret lives in the OS Asset Store (preferences only as a
 * migration/fallback path), never in the YAML on disk. A fresh 32-character
 * secret is generated on first launch with the system CSPRNG (cryptoFramework
 * Random, @since 10, inside the API 20 floor). It is deliberately not shown in
 * the UI nor logged by production paths; device scripts obtain it from the
 * debug-only `mihomo-dev secret=` marker of an explicit debug launch.
 */
const SECRET_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

/** Maps CSPRNG bytes onto the URL/header-safe alphabet; pure so the host test pins it. */
export function mapSecretBytes(bytes: number[]): string {
  let text = '';
  for (let i = 0; i < bytes.length && text.length < SECRET_LENGTH; i++) {
    text += SECRET_ALPHABET.charAt(bytes[i] % SECRET_ALPHABET.length);
  }
  return text;
}

/*
 * createRandom/generateRandomSync carry `[since ...]` syscap ranges, so the literal
 * canIUse() guard cannot be matched by the compiler. compatibleSdkVersion is API 20
 * and the Rand syscap exists since before that; the guard still falls back when it
 * is reported missing.
 */
@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
function generateSecret(): string {
  try {
    if (canIUse('SystemCapability.Security.CryptoFramework.Rand')) {
      const random = cryptoFramework.createRandom();
      const blob = random.generateRandomSync(SECRET_LENGTH);
      const mapped = mapSecretBytes(Array.from(blob.data));
      if (mapped.length >= SECRET_LENGTH) {
        return mapped;
      }
    } else {
      console.warn('mihomo secret: crypto random unavailable, falling back to Math.random');
    }
  } catch (err) {
    console.warn('mihomo secret: crypto random unavailable, falling back to Math.random');
  }
  let fallback = '';
  for (let i = 0; i < SECRET_LENGTH; i++) {
    fallback += SECRET_ALPHABET.charAt(Math.floor(Math.random() * SECRET_ALPHABET.length));
  }
  return fallback;
}

export async function loadControllerSecret(context: common.Context): Promise<string> {
  const stored = await loadStoredSecret(context);
  if (stored.length >= SECRET_LENGTH) {
    return stored;
  }
  const generated = generateSecret();
  await persistSecret(context, generated);
  return generated;
}

export const CONTROLLER_ENDPOINT_PORT = CONTROLLER_PORT;
