/**
 * P2 schema-driven form model: the headless half of the settings renderer.
 *
 * The ArkUI page owns no field knowledge. It asks this model for one row per
 * CONFIG_SCHEMA field, calls setValue() on every edit (validation included), and
 * on save takes buildPatch() — which is exactly the PATCH body contract tested by
 * test/ohos_mihomo_config_form_test.cjs. Keeping the state machine out of the
 * @Component also lets the host tests cover it without an ArkUI runtime.
 */
import { ConfigField, CONFIG_SCHEMA, findConfigField, validateConfigValue } from './ConfigSchema';
import {
  ConfigUpdate,
  ConfigPatchResult,
  KernelConfigValues,
  buildConfigPatch,
  valueForField
} from './ConfigPatch';

/** One rendered row; `error` is the message shown under the input. */
export interface ConfigRow {
  key: string;
  title: string;
  type: string;
  value: string;
  error: string;
  options: string[];
  /** 'patch' rows are editable in this form; 'reload' rows are shown read-only. */
  apply: string;
}

export class ConfigFormModel {
  private values: Map<string, string> = new Map<string, string>();
  private initial: Map<string, string> = new Map<string, string>();
  private errors: Map<string, string> = new Map<string, string>();

  constructor(values: KernelConfigValues) {
    this.load(values);
  }

  private load(values: KernelConfigValues): void {
    for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
      const field: ConfigField = CONFIG_SCHEMA[i];
      const value: string = valueForField(field.key, values);
      this.values.set(field.key, value);
      this.initial.set(field.key, value);
    }
  }

  /** Re-reads the kernel state (after a save or a restart); drops pending edits. */
  reload(values: KernelConfigValues): void {
    this.values = new Map<string, string>();
    this.initial = new Map<string, string>();
    this.errors = new Map<string, string>();
    this.load(values);
  }

  rows(): ConfigRow[] {
    const rows: ConfigRow[] = [];
    for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
      const field: ConfigField = CONFIG_SCHEMA[i];
      const value: string | undefined = this.values.get(field.key);
      const error: string | undefined = this.errors.get(field.key);
      rows.push({
        key: field.key,
        title: field.title,
        type: field.type,
        value: value === undefined ? field.defaultValue : value,
        error: error === undefined ? '' : error,
        options: field.options,
        apply: field.apply
      });
    }
    return rows;
  }

  /**
   * Validates and stores one edit. Returns '' on success, otherwise the reason
   * (also attached to the row so the page can show it).
   */
  setValue(key: string, raw: string): string {
    const field: ConfigField | null = findConfigField(key);
    if (field === null) {
      return `未知配置项：${key}`;
    }
    if (field.apply !== 'patch') {
      this.errors.set(key, `${field.title}需要整份配置重载，暂不支持直接修改`);
      return `${field.title}需要整份配置重载，暂不支持直接修改`;
    }
    const checked = validateConfigValue(field, raw);
    if (!checked.ok) {
      this.errors.set(key, checked.reason);
      return checked.reason;
    }
    this.values.set(key, checked.value);
    this.errors.delete(key);
    return '';
  }

  hasChanges(): boolean {
    return this.dirty().length > 0;
  }

  /** Changed fields in schema order, each already validated by setValue(). */
  dirty(): ConfigUpdate[] {
    const updates: ConfigUpdate[] = [];
    for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
      const field: ConfigField = CONFIG_SCHEMA[i];
      const current: string | undefined = this.values.get(field.key);
      const initial: string | undefined = this.initial.get(field.key);
      if (current !== undefined && initial !== undefined && current !== initial) {
        updates.push({ key: field.key, value: current });
      }
    }
    return updates;
  }

  /** Drops edits back to the last loaded kernel values. */
  reset(): void {
    this.values = new Map<string, string>();
    for (let i = 0; i < CONFIG_SCHEMA.length; i++) {
      const field: ConfigField = CONFIG_SCHEMA[i];
      const initial: string | undefined = this.initial.get(field.key);
      if (initial !== undefined) {
        this.values.set(field.key, initial);
      }
    }
    this.errors = new Map<string, string>();
  }

  /** PATCH body for the current edits; ok=false when nothing changed or invalid. */
  buildPatch(): ConfigPatchResult {
    return buildConfigPatch(this.dirty());
  }
}
