/**
 * App-wide appearance preference.
 *
 * ArkUI resolves `$r('app.color.native_*')` against base/dark resources by the
 * current configuration, so forcing a ColorMode on the application context is
 * enough to switch the whole app. The choice is stored in its own preferences
 * file and re-applied on every cold start; "system" means COLOR_MODE_NOT_SET,
 * which hands control back to the system setting instead of forcing a value.
 */
import { preferences } from '@kit.ArkData';
import { common, ConfigurationConstant } from '@kit.AbilityKit';

export const APPEARANCE_STORE: string = 'mihomo.appearance';
const KEY_MODE: string = 'appearance.mode';
const KEY_REDUCE_MOTION: string = 'appearance.motion.reduce';
const KEY_LANGUAGE: string = 'appearance.language';
/** AppStorage key read by every animated component (see NativeUiTheme.duration). */
export const MOTION_STORAGE_KEY: string = 'nativeReduceMotion';
/** AppStorage key read by localized ArkUI components ('zh-Hans' | 'en-US'). */
export const LANGUAGE_STORAGE_KEY: string = 'nativeAppLanguage';

export type AppearanceMode = 'system' | 'light' | 'dark';
export type AppLanguage = 'zh-Hans' | 'en-US';
export const APP_LANGUAGES: AppLanguage[] = ['zh-Hans', 'en-US'];

export function parseAppLanguage(value: string): AppLanguage {
  const normalized: string = value.trim().toLowerCase();
  if (normalized === 'en' || normalized.startsWith('en-') || normalized.startsWith('en_')) {
    return 'en-US';
  }
  return 'zh-Hans';
}

export function languageLabel(lang: AppLanguage): string {
  return lang === 'en-US' ? 'English' : '简体中文';
}

export function localize(lang: AppLanguage, zh: string, en: string): string {
  return lang === 'en-US' ? en : zh;
}

export function parseAppearanceMode(value: string): AppearanceMode {
  if (value === 'light' || value === 'dark') {
    return value;
  }
  return 'system';
}

export function appearanceLabel(mode: AppearanceMode): string {
  if (mode === 'light') {
    return '浅色';
  }
  if (mode === 'dark') {
    return '深色';
  }
  return '跟随系统';
}

function colorModeOf(mode: AppearanceMode): ConfigurationConstant.ColorMode {
  if (mode === 'light') {
    return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  }
  if (mode === 'dark') {
    return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }
  return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
}

export async function loadAppearanceMode(context: common.Context): Promise<AppearanceMode> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    const value: string = await store.get(KEY_MODE, 'system') as string;
    return parseAppearanceMode(value);
  } catch (err) {
    return 'system';
  }
}

export async function saveAppearanceMode(context: common.Context, mode: AppearanceMode): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    await store.put(KEY_MODE, mode);
    await store.flush();
  } catch (err) {
    // A missing preference only costs the next cold start its remembered choice.
  }
}

/** Applies the mode immediately; failures leave the current appearance untouched. */
export function applyAppearanceMode(context: common.Context, mode: AppearanceMode): void {
  try {
    context.getApplicationContext().setColorMode(colorModeOf(mode));
  } catch (err) {
    // Older devices may not support per-application color mode; keep the system one.
  }
}

/** Stored reduce-motion preference; failures fall back to full motion. */
export async function loadReduceMotion(context: common.Context): Promise<boolean> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    const value: boolean = await store.get(KEY_REDUCE_MOTION, false) as boolean;
    return value === true;
  } catch (err) {
    return false;
  }
}

/**
 * Synchronous read used before the first build: the launch screen decides
 * whether the motion plays before it renders, so the timeline never waits for
 * an asynchronous preference read. A missing store means full motion.
 */
export function loadReduceMotionSync(context: common.Context): boolean {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(context, { name: APPEARANCE_STORE });
    return store.getSync(KEY_REDUCE_MOTION, false) === true;
  } catch (err) {
    return false;
  }
}

export async function saveReduceMotion(context: common.Context, reduce: boolean): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    await store.put(KEY_REDUCE_MOTION, reduce);
    await store.flush();
  } catch (err) {
    // The toggle still takes effect for this session; only the next start forgets it.
  }
}

/** Publishes the preference to all components without rebuilding the page. */
export function applyReduceMotion(reduce: boolean): void {
  AppStorage.setOrCreate<boolean>(MOTION_STORAGE_KEY, reduce);
}

export async function restoreReduceMotion(context: common.Context): Promise<boolean> {
  const reduce = await loadReduceMotion(context);
  applyReduceMotion(reduce);
  return reduce;
}

/** Stored language preference (only 'zh-Hans' and 'en-US'); defaults to 'zh-Hans'. */
export async function loadAppLanguage(context: common.Context): Promise<AppLanguage> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    const value: string = await store.get(KEY_LANGUAGE, 'zh-Hans') as string;
    return parseAppLanguage(value);
  } catch (err) {
    return 'zh-Hans';
  }
}

/** Synchronous read for cold start so the first frame uses the saved language. */
export function loadAppLanguageSync(context: common.Context): AppLanguage {
  try {
    const store: preferences.Preferences = preferences.getPreferencesSync(context, { name: APPEARANCE_STORE });
    const value: string = store.getSync(KEY_LANGUAGE, 'zh-Hans') as string;
    return parseAppLanguage(value);
  } catch (err) {
    return 'zh-Hans';
  }
}

export async function saveAppLanguage(context: common.Context, lang: AppLanguage): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, APPEARANCE_STORE);
    await store.put(KEY_LANGUAGE, lang);
    await store.flush();
  } catch (err) {
    // Keep the in-memory switch working even if persistence fails.
  }
}

/** Publishes language to AppStorage immediately and asks HarmonyOS to switch resources. */
export function applyAppLanguage(context: common.Context | null, lang: AppLanguage): void {
  AppStorage.setOrCreate<AppLanguage>(LANGUAGE_STORAGE_KEY, lang);
  if (context === null) {
    return;
  }
  try {
    context.getApplicationContext().setLanguage(lang);
  } catch (err) {
    // Older/mock runtimes without per-app setLanguage still update AppStorage strings.
  }
}

export async function restoreAppLanguage(context: common.Context): Promise<AppLanguage> {
  const lang = await loadAppLanguage(context);
  applyAppLanguage(context, lang);
  return lang;
}

/** Cold-start path: read the stored mode and hand it to the application context. */
export async function restoreAppearance(context: common.Context): Promise<AppearanceMode> {
  const mode = await loadAppearanceMode(context);
  applyAppearanceMode(context, mode);
  await restoreReduceMotion(context);
  return mode;
}
