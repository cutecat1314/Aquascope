import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import buffer from '@ohos.buffer';
import { LIST_IDENTIFIER, PREF_PREFIX, PREF_RULES } from './PreferenceKeys.generated';

const BIG_INTEGER_PREFIX: string = 'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBCaWdJbnRlZ2Vy';

export class LegacyPreferenceAdapter {
  static readonly STORE_NAME: string = 'FlutterSharedPreferences';

  private readonly store: preferences.Preferences;

  constructor(context: common.Context) {
    this.store = preferences.getPreferencesSync(context, { name: LegacyPreferenceAdapter.STORE_NAME });
  }

  snapshot(): Map<string, Object> {
    const raw = this.store.getAllSync() as Record<string, Object>;
    const entries = Object.entries(raw);
    const result = new Map<string, Object>();
    for (const entry of entries) {
      result.set(entry[0], entry[1]);
    }
    return result;
  }

  unknownKeys(): string[] {
    const known = new Set<string>(PREF_RULES.map((rule) => rule.physical));
    const result: string[] = [];
    for (const key of this.snapshot().keys()) {
      if (key.startsWith(PREF_PREFIX) && !known.has(key)) {
        result.push(key);
      }
    }
    return result;
  }

  getString(logical: string): string | null {
    const value = this.store.getSync(this.physical(logical), '');
    return typeof value === 'string' ? value : null;
  }

  getBool(logical: string, fallback: boolean): boolean {
    const value = this.store.getSync(this.physical(logical), fallback);
    return typeof value === 'boolean' ? value : fallback;
  }

  getInt(logical: string, fallback: number): number {
    const value = this.store.getSync(this.physical(logical), fallback);
    return typeof value === 'number' ? value : fallback;
  }

  getStringList(logical: string): string[] | null {
    const value = this.getString(logical);
    if (value === null || !value.startsWith(LIST_IDENTIFIER)) {
      return null;
    }
    try {
      const json = buffer.from(value.substring(LIST_IDENTIFIER.length), 'base64').toString('utf8');
      const parsed = JSON.parse(json) as string[];
      return Array.isArray(parsed) ? parsed : null;
    } catch (error) {
      return null;
    }
  }

  putString(logical: string, value: string): void {
    if (value.startsWith(LIST_IDENTIFIER) || value.startsWith(BIG_INTEGER_PREFIX)) {
      throw new Error('reserved_string_prefix');
    }
    this.put(this.physical(logical), value);
  }

  putBool(logical: string, value: boolean): void {
    this.put(this.physical(logical), value);
  }

  putInt(logical: string, value: number): void {
    this.put(this.physical(logical), value);
  }

  putStringList(logical: string, values: string[]): void {
    const json = JSON.stringify(values);
    const encoded = LIST_IDENTIFIER + buffer.from(json).toString('base64');
    this.put(this.physical(logical), encoded);
  }

  remove(logical: string): void {
    this.store.deleteSync(this.physical(logical));
    this.store.flushSync();
  }

  private physical(logical: string): string {
    if (!logical || logical.length > 128) {
      throw new Error('invalid_key');
    }
    if (logical.startsWith(PREF_PREFIX)) {
      throw new Error('double_prefix');
    }
    return PREF_PREFIX + logical;
  }

  private put(key: string, value: string | boolean | number): void {
    this.store.putSync(key, value);
    this.store.flushSync();
  }
}