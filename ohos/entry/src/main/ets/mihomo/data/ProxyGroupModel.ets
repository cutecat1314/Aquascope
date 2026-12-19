/**
 * Proxy-group view model.
 *
 * The controller's GET /proxies answers a map of *all* proxies: real nodes carry
 * type/history, groups carry `all` (members) and `now` (selected member). The page
 * only needs the groups, so this module turns the raw map into stable sorted rows
 * and owns the mutations the UI performs: selecting a member (PUT /proxies/{g}),
 * writing a measured delay back into the row, and folding a whole-group delay map
 * (GET /group/{g}/delay) into per-member delay texts.
 *
 * Kept pure (no SDK imports) so the host test pins the filtering and ordering.
 */
import { KernelProxyNode } from './MihomoApi';

/** Text used for a member that did not answer inside the kernel's timeout. */
export const DELAY_TIMEOUT_TEXT: string = '超时';

export interface ProxyGroupRow {
  name: string;
  type: string;
  now: string;
  nodes: string[];
  /** Latest measured delay text of the group's current target, e.g. "128ms" or "超时". */
  delay: string;
  /**
   * Per-member delay text from the last group test. Members that timed out keep
   * `超时`; members never measured are absent. Optional so rows built by older
   * callers (and the host tests' literal rows) stay valid.
   */
  nodeDelays?: Record<string, string>;
}

function isGroup(node: KernelProxyNode): boolean {
  return node.all !== undefined && node.all.length > 0;
}

/**
 * Groups sorted by name, GLOBAL excluded: it mirrors every node/group and selecting
 * inside it is not a durable choice (the kernel rebuilds it on every reload), while
 * the real Selector/URLTest/Fallback groups are what a user switches between.
 */
export function buildProxyGroups(proxies: Record<string, KernelProxyNode>): ProxyGroupRow[] {
  const rows: ProxyGroupRow[] = [];
  const names: string[] = Object.keys(proxies);
  names.sort();
  for (let i = 0; i < names.length; i++) {
    const name: string = names[i];
    const node: KernelProxyNode = proxies[name];
    if (name === 'GLOBAL' || !isGroup(node)) {
      continue;
    }
    rows.push({
      name: name,
      type: node.type === undefined ? 'Unknown' : node.type,
      now: node.now === undefined ? '' : node.now,
      nodes: node.all === undefined ? [] : node.all,
      delay: '',
      nodeDelays: {}
    });
  }
  return rows;
}

function delaysOf(row: ProxyGroupRow): Record<string, string> {
  return row.nodeDelays === undefined ? {} : row.nodeDelays;
}

/** Delay text of one member; '' when it was never measured. */
export function nodeDelayText(row: ProxyGroupRow, node: string): string {
  const text: string | undefined = delaysOf(row)[node];
  return text === undefined ? '' : text;
}

function copyDelays(row: ProxyGroupRow): Record<string, string> {
  const next: Record<string, string> = {};
  const current: Record<string, string> = delaysOf(row);
  const keys: string[] = Object.keys(current);
  for (let i = 0; i < keys.length; i++) {
    next[keys[i]] = current[keys[i]];
  }
  return next;
}

function withNodeDelay(row: ProxyGroupRow, node: string, text: string): Record<string, string> {
  const next: Record<string, string> = copyDelays(row);
  if (node !== '') {
    next[node] = text;
  }
  return next;
}

/** Row whose `delay` is derived from the per-member text of the selected member. */
function rowWithDelays(row: ProxyGroupRow, now: string, delays: Record<string, string>): ProxyGroupRow {
  let delay: string = '';
  if (row.nodes.indexOf(now) >= 0) {
    const text: string | undefined = delays[now];
    delay = text === undefined ? '' : text;
  }
  return { name: row.name, type: row.type, now: now, nodes: row.nodes, delay: delay, nodeDelays: delays };
}

/**
 * Marks `name` as the selected member of `group`; unknown groups stay untouched.
 * The row delay follows the newly selected member: a member measured by an earlier
 * group test keeps its text, anything else shows '' (the stale text must not survive
 * a switch, because it belonged to the previous member).
 */
export function applySelection(rows: ProxyGroupRow[], group: string, name: string): ProxyGroupRow[] {
  const next: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: ProxyGroupRow = rows[i];
    if (row.name === group) {
      next.push(rowWithDelays(row, name, copyDelays(row)));
    } else {
      next.push(row);
    }
  }
  return next;
}

/**
 * Writes the measured delay text into one row (single-node test of `delayTarget`).
 * The text is also recorded for that member, so a later member ordering and a
 * switch back to it show the same measurement.
 */
export function setRowDelay(rows: ProxyGroupRow[], group: string, delay: string): ProxyGroupRow[] {
  const next: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: ProxyGroupRow = rows[i];
    if (row.name === group) {
      const delays: Record<string, string> = withNodeDelay(row, delayTarget(row), delay);
      next.push({ name: row.name, type: row.type, now: row.now, nodes: row.nodes, delay: delay, nodeDelays: delays });
    } else {
      next.push(row);
    }
  }
  return next;
}

/** Writes one member's delay text; the row delay follows when it is the selected member. */
export function setNodeDelay(rows: ProxyGroupRow[], group: string, node: string, delay: string): ProxyGroupRow[] {
  const next: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: ProxyGroupRow = rows[i];
    if (row.name === group) {
      const delays: Record<string, string> = withNodeDelay(row, node, delay);
      const rowDelay: string = row.now === node ? delay : row.delay;
      next.push({ name: row.name, type: row.type, now: row.now, nodes: row.nodes, delay: rowDelay, nodeDelays: delays });
    } else {
      next.push(row);
    }
  }
  return next;
}

function measuredDelayText(value: number | undefined): string {
  if (value === undefined || !Number.isFinite(value) || value <= 0) {
    return DELAY_TIMEOUT_TEXT;
  }
  return `${Math.round(value)}ms`;
}

/**
 * Folds a whole-group delay result into the row.
 *
 * GET /group/{g}/delay answers a *bare* map of the members that answered
 * (`outboundgroup.GroupBase.URLTest` only records members whose test returned no
 * error, and a group where nothing answered becomes 504). So every member of the
 * group that is missing from `measured` timed out; keys that are not members are
 * ignored; an empty map marks every member as timed out. Unknown groups are a no-op.
 */
export function applyGroupDelays(rows: ProxyGroupRow[], group: string,
  measured: Record<string, number>): ProxyGroupRow[] {
  const next: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: ProxyGroupRow = rows[i];
    if (row.name !== group) {
      next.push(row);
      continue;
    }
    const delays: Record<string, string> = {};
    for (let j = 0; j < row.nodes.length; j++) {
      const node: string = row.nodes[j];
      const value: number | undefined = measured[node];
      delays[node] = measuredDelayText(value);
    }
    next.push(rowWithDelays(row, row.now, delays));
  }
  return next;
}

/**
 * Re-reads the kernel's `now` for one group after a group delay test: for a
 * URLTest/Fallback group the kernel may re-select the fastest member, and the row
 * delay must follow. A `now` that is not a member leaves the row untouched.
 */
export function applyGroupNow(rows: ProxyGroupRow[], group: string, now: string): ProxyGroupRow[] {
  const next: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: ProxyGroupRow = rows[i];
    if (row.name === group && row.nodes.indexOf(now) >= 0) {
      next.push(rowWithDelays(row, now, copyDelays(row)));
    } else {
      next.push(row);
    }
  }
  return next;
}

/** The node a delay test should target: the selected one, else the first member. */
export function delayTarget(row: ProxyGroupRow): string {
  if (row.now !== '' && row.nodes.indexOf(row.now) >= 0) {
    return row.now;
  }
  return row.nodes.length > 0 ? row.nodes[0] : '';
}

function delayValue(text: string): number {
  if (text.length === 0 || !text.endsWith('ms')) {
    return Number.MAX_SAFE_INTEGER;
  }
  const value = parseInt(text);
  return value >= 0 ? value : Number.MAX_SAFE_INTEGER;
}

/**
 * Members ordered by measured delay ascending, untested and timed-out members last.
 * The insertion sort is stable by construction, so equal members keep kernel order
 * regardless of the engine's Array.prototype.sort stability.
 */
export function orderedNodes(row: ProxyGroupRow): string[] {
  const names: string[] = [];
  const values: number[] = [];
  for (let i = 0; i < row.nodes.length; i++) {
    names.push(row.nodes[i]);
    values.push(delayValue(nodeDelayText(row, row.nodes[i])));
  }
  for (let i = 1; i < names.length; i++) {
    const name: string = names[i];
    const value: number = values[i];
    let j: number = i - 1;
    while (j >= 0 && values[j] > value) {
      names[j + 1] = names[j];
      values[j + 1] = values[j];
      j--;
    }
    names[j + 1] = name;
    values[j + 1] = value;
  }
  return names;
}

/** Rows ordered by measured delay ascending; untested and timed-out rows go last. */
export function sortByDelay(rows: ProxyGroupRow[]): ProxyGroupRow[] {
  const source: ProxyGroupRow[] = [];
  const values: number[] = [];
  for (let i = 0; i < rows.length; i++) {
    source.push(rows[i]);
    values.push(delayValue(rows[i].delay));
  }
  for (let i = 0; i < source.length; i++) {
    const row: ProxyGroupRow = source[i];
    const value: number = values[i];
    let j: number = i - 1;
    while (j >= 0 && values[j] > value) {
      source[j + 1] = source[j];
      values[j + 1] = values[j];
      j--;
    }
    source[j + 1] = row;
    values[j + 1] = value;
  }
  return source;
}

/** The chip that shows every group; always the first entry of the chip row. */
export const GROUP_CATEGORY_ALL: string = '全部';

/** Label used for a group whose name matches no category keyword. */
export const GROUP_CATEGORY_OTHER: string = '其它';

/**
 * Chip order is fixed so the row never reshuffles when groups are re-read.
 * Categories are derived from the group *name* only: the kernel reports no
 * category of its own, and guessing from member nodes would invent a
 * classification the configuration never declared.
 */
const CATEGORY_ORDER: string[] = ['地区', '媒体', '广告', '苹果'];

function categoryKeywords(label: string): string[] {
  if (label === '地区') {
    return ['area', 'region', 'country', '地区', '国家', '区域'];
  }
  if (label === '媒体') {
    return ['media', 'stream', 'netflix', 'youtube', 'disney', 'spotify', '媒体', '流媒体', '奈飞', '油管'];
  }
  if (label === '广告') {
    return ['adblock', 'advert', 'ads', '广告', '去广告'];
  }
  if (label === '苹果') {
    return ['apple', 'ios', '苹果'];
  }
  return [];
}

/** Category of one group name; an unmatched name falls into `其它`. */
export function groupCategory(name: string): string {
  const lower: string = name.toLowerCase();
  for (let i = 0; i < CATEGORY_ORDER.length; i++) {
    const label: string = CATEGORY_ORDER[i];
    const keys: string[] = categoryKeywords(label);
    for (let j = 0; j < keys.length; j++) {
      if (lower.includes(keys[j])) {
        return label;
      }
    }
  }
  return GROUP_CATEGORY_OTHER;
}

/**
 * Chips for the current rows: `全部` first, then every category that has at
 * least one group, in the fixed order. An empty row list yields `全部` alone
 * instead of a row of chips that filter everything away.
 */
export function groupCategories(rows: ProxyGroupRow[]): string[] {
  const labels: string[] = [];
  for (let i = 0; i < CATEGORY_ORDER.length; i++) {
    labels.push(CATEGORY_ORDER[i]);
  }
  labels.push(GROUP_CATEGORY_OTHER);
  const chips: string[] = [GROUP_CATEGORY_ALL];
  for (let i = 0; i < labels.length; i++) {
    for (let j = 0; j < rows.length; j++) {
      if (groupCategory(rows[j].name) === labels[i]) {
        chips.push(labels[i]);
        break;
      }
    }
  }
  return chips;
}

/** Rows of one category; `全部` keeps every row. */
export function filterByCategory(rows: ProxyGroupRow[], category: string): ProxyGroupRow[] {
  if (category === GROUP_CATEGORY_ALL) {
    return rows;
  }
  const kept: ProxyGroupRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    if (groupCategory(rows[i].name) === category) {
      kept.push(rows[i]);
    }
  }
  return kept;
}
