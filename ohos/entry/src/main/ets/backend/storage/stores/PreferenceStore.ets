import fs from '@ohos.file.fs';

export interface PreferenceLoadResult {
  known: Record<string, Object | null>;
  unknown: Record<string, Object | null>;
}

const PREFERENCE_DEFAULTS: Record<string, Object | null> = {
  'upgradeNoticeV40': true,
  'pipEnabled': false,
  'pipIcon': false,
  'headerViewMode': 'table',
  'bottomNavigation': true,
  'memoryCleanupThreshold': null,
  'autoReadEnabled': true,
  'clearConfirm': false,
  'windowSize': null,
  'windowPosition': null,
  'windowPositionScale': null,
  'panelRatio': 0.3,
  'minimizeToTray': null,
  'mcpEnabled': false,
  'mcpRedactEnabled': true,
  'mcpToken': null,
  'mcpBindAddress': '0.0.0.0',
  'mcpPort': null,
  'toolbarPins': ['requestRewrite', 'requestMap', 'script'],
  'themeMode': 'system',
  'useMaterial3': true,
  'color': 'Blue',
  'language': null,
};

export class PreferenceStore {
  static defaults(): Record<string, Object | null> {
    return JSON.parse(JSON.stringify(PREFERENCE_DEFAULTS)) as Record<string, Object | null>;
  }

  static load(text: string): PreferenceLoadResult {
    let raw: Record<string, Object>;
    try {
      raw = JSON.parse(text) as Record<string, Object>;
    } catch (error) {
      throw new Error('[parse_error] ui_config is not valid json');
    }
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
      throw new Error('[parse_error] ui_config is not an object');
    }

    const known: Record<string, Object | null> = PreferenceStore.defaults();
    const unknown: Record<string, Object | null> = {};
    const defaultKeys: string[] = Object.keys(known);
    for (const key of Object.keys(raw)) {
      if (defaultKeys.indexOf(key) >= 0) {
        known[key] = raw[key];
      } else {
        unknown[key] = raw[key];
      }
    }
    return { known, unknown };
  }

  static serialize(result: PreferenceLoadResult): string {
    const merged: Record<string, Object | null> = {};
    for (const key of Object.keys(result.known)) {
      merged[key] = result.known[key];
    }
    for (const key of Object.keys(result.unknown)) {
      merged[key] = result.unknown[key];
    }
    return JSON.stringify(merged);
  }

  static async loadFromFile(path: string): Promise<PreferenceLoadResult> {
    if (!fs.accessSync(path)) {
      return { known: PreferenceStore.defaults(), unknown: {} };
    }
    const content = fs.readTextSync(path);
    return PreferenceStore.load(content);
  }
}