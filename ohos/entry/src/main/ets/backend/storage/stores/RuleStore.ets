export type RuleLayout = 'set' | 'list';

export interface RuleIssue {
  index: number;
  code: string;
  detail: string;
}

export interface RuleDocument {
  ok: boolean;
  error: string;
  layout: RuleLayout;
  itemsKey: string;
  enabled: boolean;
  items: Object[];
  extras: Map<string, Object>;
  issues: RuleIssue[];
  unknownKeys: string[];
}

export interface SidecarPlan {
  ok: boolean;
  error: string;
  sidecarRelative: string;
  sidecarContent: string;
  indexJson: string;
}

const IDENTIFIER_PATTERN: RegExp = /^[A-Za-z0-9._-]{1,64}$/;

function validItem(item: Object, required: string[]): boolean {
  if (!item || typeof item !== 'object' || Array.isArray(item)) {
    return false;
  }
  const record = item as Record<string, Object>;
  for (const field of required) {
    const value = record[field];
    if (typeof value !== 'string' || value === '') {
      return false;
    }
  }
  return true;
}

export class RuleStore {
  static load(text: string, layout: RuleLayout, itemsKey: string,
              required: string[], extraKeys: string[]): RuleDocument {
    let source: Object;
    try {
      source = JSON.parse(text) as Object;
    } catch (error) {
      return RuleStore.failed(layout, itemsKey, 'parse_error');
    }

    let rawItems: Object[] = [];
    let enabled = true;
    const extras = new Map<string, Object>();
    const unknownKeys: string[] = [];
    if (layout === 'list') {
      if (!Array.isArray(source)) {
        return RuleStore.failed(layout, itemsKey, 'ruleset_not_array');
      }
      rawItems = source as Object[];
    } else {
      if (!source || typeof source !== 'object' || Array.isArray(source)) {
        return RuleStore.failed(layout, itemsKey, 'ruleset_not_object');
      }
      const record = source as Record<string, Object>;
      enabled = record.enabled === true;
      const list = record[itemsKey];
      if (list !== undefined && !Array.isArray(list)) {
        return RuleStore.failed(layout, itemsKey, 'ruleset_items_not_array');
      }
      rawItems = (list as Object[]) ?? [];
      for (const key of extraKeys) {
        extras.set(key, record[key] ?? []);
      }
      const known = new Set<string>(['enabled', itemsKey]);
      for (const key of extraKeys) {
        known.add(key);
      }
      for (const key of Object.keys(record)) {
        if (!known.has(key)) {
          unknownKeys.push(key);
        }
      }
    }

    const items: Object[] = [];
    const issues: RuleIssue[] = [];
    for (let index = 0; index < rawItems.length; index++) {
      const item = rawItems[index];
      if (validItem(item, required)) {
        items.push(item);
      } else {
        issues.push({ index, code: 'missing_field', detail: required.length > 0 ? required[0] : '' });
      }
    }
    return {
      ok: true,
      error: '',
      layout,
      itemsKey,
      enabled,
      items,
      extras,
      issues,
      unknownKeys,
    };
  }

  static serialize(document: RuleDocument): string {
    if (document.layout === 'list') {
      return JSON.stringify(document.items);
    }
    const root: Record<string, Object> = { 'enabled': document.enabled };
    root[document.itemsKey] = document.items;
    document.extras.forEach((value: Object, key: string) => {
      root[key] = value;
    });
    return JSON.stringify(root);
  }

  static planSidecarCommit(indexJson: string, itemsKey: string, itemIndex: number,
                           sidecarDir: string, itemId: string, contentHash: string,
                           referenceField: string): SidecarPlan {
    const empty: SidecarPlan = {
      ok: false, error: '', sidecarRelative: '', sidecarContent: '', indexJson: '',
    };
    if (!IDENTIFIER_PATTERN.test(itemId) || !IDENTIFIER_PATTERN.test(contentHash) ||
        !referenceField || sidecarDir.indexOf('..') >= 0 || sidecarDir.indexOf('\\') >= 0) {
      empty.error = 'invalid_arguments';
      return empty;
    }
    let index: Record<string, Object>;
    try {
      index = JSON.parse(indexJson) as Record<string, Object>;
    } catch (error) {
      empty.error = 'parse_error';
      return empty;
    }
    const items = index[itemsKey];
    if (!Array.isArray(items) || itemIndex < 0 || itemIndex >= (items as Object[]).length) {
      empty.error = 'item_index_out_of_range';
      return empty;
    }
    const hash = contentHash.substring(0, 16);
    const relative = sidecarDir + '/' + itemId + '.' + hash + '.json';
    const item = (items as Object[])[itemIndex] as Record<string, Object>;
    item[referenceField] = relative;
    return {
      ok: true,
      error: '',
      sidecarRelative: relative,
      sidecarContent: '',
      indexJson: JSON.stringify(index),
    };
  }

  private static failed(layout: RuleLayout, itemsKey: string, error: string): RuleDocument {
    return {
      ok: false,
      error,
      layout,
      itemsKey,
      enabled: false,
      items: [],
      extras: new Map<string, Object>(),
      issues: [],
      unknownKeys: [],
    };
  }
}