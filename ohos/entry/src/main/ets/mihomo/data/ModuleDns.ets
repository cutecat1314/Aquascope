/**
 * Module `[DNS]` merge — approach A, second batch (K22).
 *
 * A Surge module may carry a `[DNS]` section. The kernel is not modified and this
 * app does not observe per-query hooks, so a module can only contribute to the
 * `dns:` mapping of the main configuration (a configuration-level merge):
 *
 *   - every line this file inserts ends with `# module-dns:<id>`, so a sync removes
 *     exactly what a previous module contributed (disabled, deleted or updated
 *     module) and writes the enabled modules again in store order;
 *   - an existing `dns.<key>` set by the user, the template or a subscription is
 *     never overwritten: list keys (nameserver, fallback, …) only receive new
 *     entries (de-duplicated), a key that does not exist is inserted as a block, any
 *     other shape is skipped with a reason the page shows;
 *   - the result is compared with the input, so an unchanged sync reports
 *     `changed: false` and the caller does not reload the kernel.
 *
 * Pure text work: no IO, no kernel call. The caller (ModuleRuleApply.ets) decides
 * what to do with the text.
 */
export const MODULE_DNS_MARKER_PREFIX: string = '# module-dns:';

export interface ModuleDnsSource {
  moduleId: string;
  enabled: boolean;
  /** Normalized `[DNS]` lines (see parseModuleText().dns). */
  lines: string[];
}

export interface ModuleDnsInput {
  moduleId: string;
  lines: string[];
}

export interface ModuleDnsMerge {
  ok: boolean;
  error: string;
  text: string;
  /** Trimmed text of every inserted line (marker excluded), in insertion order. */
  added: string[];
  /** `dns.<key>：reason` for every rejected or already-present entry. */
  skipped: string[];
}

export interface ModuleDnsStrip {
  text: string;
  removed: string[];
}

export interface ModuleDnsSync {
  /** False when the configuration could not be edited safely; `text` is then the input. */
  ok: boolean;
  error: string;
  text: string;
  added: string[];
  skipped: string[];
  removed: string[];
  changed: boolean;
}

interface DnsEntry {
  key: string;
  /** Normalized lines: index 0 is the top-level `key: …` line. */
  lines: string[];
}

interface DnsBlock {
  found: boolean;
  error: string;
  inline: boolean;
  start: number;
  /** Exclusive end of the `dns:` mapping in the line array. */
  end: number;
  childIndent: number;
}

function leadingSpaces(line: string): number {
  let n: number = 0;
  while (n < line.length && line.charCodeAt(n) === 32) {
    n++;
  }
  return n;
}

function spaces(count: number): string {
  let out: string = '';
  for (let i = 0; i < count; i++) {
    out += ' ';
  }
  return out;
}

function markerOf(moduleId: string): string {
  const clean: string = moduleId.replace(/[^A-Za-z0-9_-]/g, '');
  return clean.length > 0 ? `${MODULE_DNS_MARKER_PREFIX}${clean}` : '';
}

function unquote(text: string): string {
  return text.replace(/^["']|["']$/g, '');
}

/** Line text without a trailing ` # module-dns:<id>` marker, trailing blanks trimmed. */
function stripMarker(text: string): string {
  const at: number = text.lastIndexOf(MODULE_DNS_MARKER_PREFIX);
  if (at <= 0) {
    return text.replace(/\s+$/, '');
  }
  const before: string = text.substring(0, at);
  if (!/\s$/.test(before)) {
    return text.replace(/\s+$/, '');
  }
  return before.replace(/\s+$/, '');
}

/** Locates the top-level `dns:` mapping and its extent, or explains why it cannot be used. */
function locateDnsBlock(lines: string[]): DnsBlock {
  const block: DnsBlock = { found: false, error: '', inline: false, start: -1, end: -1, childIndent: 2 };
  let start: number = -1;
  let indented: boolean = false;
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (/^dns\s*:/.test(line)) {
      if (start >= 0) {
        block.error = '配置中存在多个 dns 段，无法安全合并模块 DNS';
        return block;
      }
      start = i;
    } else if (/^\s+["']?dns["']?\s*:/.test(line)) {
      indented = true;
    }
  }
  if (start < 0) {
    block.error = indented ? '配置中的 dns 不是顶层键，无法安全合并模块 DNS' : '配置中没有 dns 段，无法合并模块 DNS';
    return block;
  }
  block.start = start;
  const line0: string = lines[start];
  const colon: number = line0.indexOf(':');
  const rest: string = line0.substring(colon + 1).replace(/#.*$/, '').trim();
  if (rest.length > 0) {
    block.found = true;
    block.inline = true;
    block.error = '配置中的 dns 段是内联写法，无法安全合并模块 DNS';
    return block;
  }
  let end: number = start + 1;
  while (end < lines.length) {
    const line: string = lines[end];
    if (line.trim().length === 0 || line.startsWith(' ') || line.startsWith('\t') || line.startsWith('#')) {
      end++;
      continue;
    }
    break;
  }
  if (end < lines.length && /^-\s/.test(lines[end])) {
    block.error = '配置中的 dns 段使用了零缩进序列，无法安全合并模块 DNS';
    return block;
  }
  block.found = true;
  block.end = end;
  for (let i = start + 1; i < end; i++) {
    const line: string = lines[i];
    const trimmed: string = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    if (line.startsWith('\t')) {
      block.found = false;
      block.error = '配置中的 dns 段使用制表符缩进，无法安全合并模块 DNS';
      return block;
    }
    const indent: number = leadingSpaces(line);
    block.childIndent = indent > 0 ? indent : 2;
    break;
  }
  return block;
}

/** Extent of the block value starting at `foundIdx`, capped by the end of the dns mapping. */
function keyBlockEnd(lines: string[], foundIdx: number, keyIndent: number, limit: number): number {
  let end: number = foundIdx + 1;
  while (end < limit) {
    const line: string = lines[end];
    const trimmed: string = line.trim();
    if (trimmed.length === 0) {
      end++;
      continue;
    }
    const indent: number = leadingSpaces(line);
    if (indent > keyIndent) {
      end++;
      continue;
    }
    if (indent === keyIndent && /^-(\s|$)/.test(trimmed)) {
      end++;
      continue;
    }
    break;
  }
  return end;
}

/** Index of the direct child of the dns mapping with this key, or -1. */
function findDnsKey(lines: string[], block: DnsBlock, keyLower: string): number {
  for (let i = block.start + 1; i < block.end; i++) {
    const line: string = lines[i];
    const trimmed: string = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#') || trimmed.startsWith('-')) {
      continue;
    }
    if (leadingSpaces(line) !== block.childIndent) {
      continue;
    }
    const colon: number = trimmed.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    if (unquote(trimmed.substring(0, colon).trim()).toLowerCase() === keyLower) {
      return i;
    }
  }
  return -1;
}

/** Split a normalized `[DNS]` section into top-level keys and their body lines. */
function parseDnsEntries(lines: string[]): DnsEntry[] {
  const entries: DnsEntry[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i].replace(/\s+$/, '');
    const trimmed: string = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    if (leadingSpaces(line) === 0) {
      const colon: number = trimmed.indexOf(':');
      const key: string = colon > 0 ? unquote(trimmed.substring(0, colon).trim()) : trimmed;
      entries.push({ key: key, lines: [line] });
    } else if (entries.length > 0) {
      entries[entries.length - 1].lines.push(line);
    }
  }
  return entries;
}

function listItemTexts(lines: string[], from: number, to: number, indent: number): string[] {
  const items: string[] = [];
  for (let i = from; i < to; i++) {
    const line: string = lines[i];
    const trimmed: string = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#') || leadingSpaces(line) !== indent) {
      continue;
    }
    if (!/^-(\s|$)/.test(trimmed)) {
      continue;
    }
    items.push(stripMarker(trimmed).trim());
  }
  return items;
}

/** Strips every `# module-dns:<id>` line inside the `dns:` mapping. */
export function stripModuleDns(configText: string): ModuleDnsStrip {
  const lines: string[] = configText.split('\n');
  const block: DnsBlock = locateDnsBlock(lines);
  const removed: string[] = [];
  if (block.error.length > 0) {
    return { text: configText, removed: removed };
  }
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (i <= block.start || i >= block.end) {
      out.push(line);
      continue;
    }
    const at: number = line.lastIndexOf(MODULE_DNS_MARKER_PREFIX);
    if (at <= 0) {
      out.push(line);
      continue;
    }
    const before: string = line.substring(0, at);
    const after: string = line.substring(at + MODULE_DNS_MARKER_PREFIX.length).trim();
    if (!/\s$/.test(before) || !/^[A-Za-z0-9_-]+$/.test(after)) {
      out.push(line);
      continue;
    }
    const kept: string = before.replace(/\s+$/, '');
    if (kept.trim().length > 0) {
      removed.push(kept.trim());
    }
  }
  return { text: out.join('\n'), removed: removed };
}

/** Module ids whose `# module-dns:<id>` marker is present inside the `dns:` mapping. */
export function moduleDnsIdsInConfig(configText: string): string[] {
  const lines: string[] = configText.split('\n');
  const block: DnsBlock = locateDnsBlock(lines);
  const ids: string[] = [];
  if (block.error.length > 0) {
    return ids;
  }
  for (let i = block.start + 1; i < block.end; i++) {
    const line: string = lines[i];
    const at: number = line.lastIndexOf(MODULE_DNS_MARKER_PREFIX);
    if (at <= 0) {
      continue;
    }
    const before: string = line.substring(0, at);
    const id: string = line.substring(at + MODULE_DNS_MARKER_PREFIX.length).trim();
    if (/\s$/.test(before) && /^[A-Za-z0-9_-]+$/.test(id) && ids.indexOf(id) < 0) {
      ids.push(id);
    }
  }
  return ids;
}

/** `[DNS]` lines of every enabled module, in store order. */
export function moduleDnsInputs(sources: ModuleDnsSource[]): ModuleDnsInput[] {
  const inputs: ModuleDnsInput[] = [];
  for (let i = 0; i < sources.length; i++) {
    const source: ModuleDnsSource = sources[i];
    if (!source.enabled || source.lines.length === 0) {
      continue;
    }
    inputs.push({ moduleId: source.moduleId, lines: source.lines });
  }
  return inputs;
}

/**
 * Merges normalized module `[DNS]` entries into a configuration text.
 * Existing keys are never overwritten; see the header comment for the rules.
 */
export function mergeModuleDns(configText: string, inputs: ModuleDnsInput[]): ModuleDnsMerge {
  const lines: string[] = configText.split('\n');
  const added: string[] = [];
  const skipped: string[] = [];
  for (let m = 0; m < inputs.length; m++) {
    const input: ModuleDnsInput = inputs[m];
    const marker: string = markerOf(input.moduleId);
    if (marker.length === 0) {
      skipped.push('模块 id 无效，其 [DNS] 未合并');
      continue;
    }
    const entries: DnsEntry[] = parseDnsEntries(input.lines);
    for (let e = 0; e < entries.length; e++) {
      const entry: DnsEntry = entries[e];
      const block: DnsBlock = locateDnsBlock(lines);
      if (block.error.length > 0) {
        return { ok: false, error: block.error, text: configText, added: [], skipped: skipped };
      }
      const foundIdx: number = findDnsKey(lines, block, entry.key.toLowerCase());
      if (foundIdx < 0) {
        let insertAt: number = block.end;
        while (insertAt > block.start + 1 && lines[insertAt - 1].trim().length === 0) {
          insertAt--;
        }
        for (let j = 0; j < entry.lines.length; j++) {
          lines.splice(insertAt + j, 0, spaces(block.childIndent) + entry.lines[j] + ' ' + marker);
          added.push(entry.lines[j].trim());
        }
        continue;
      }
      const existingLine: string = lines[foundIdx];
      const colon: number = existingLine.indexOf(':');
      const rest: string = existingLine.substring(colon + 1).replace(/#.*$/, '').trim();
      if (rest.length > 0) {
        skipped.push(`dns.${entry.key}：现有配置已有该键，未覆盖`);
        continue;
      }
      const valueEnd: number = keyBlockEnd(lines, foundIdx, block.childIndent, block.end);
      let firstChild: number = -1;
      let valueIndent: number = -1;
      for (let i = foundIdx + 1; i < valueEnd; i++) {
        const trimmed: string = lines[i].trim();
        if (trimmed.length === 0 || trimmed.startsWith('#')) {
          continue;
        }
        firstChild = i;
        valueIndent = leadingSpaces(lines[i]);
        break;
      }
      const moduleIsList: boolean = entry.lines.length > 1 && /^-(\s|$)/.test(entry.lines[1].trim());
      const existingIsList: boolean = firstChild >= 0 && /^-(\s|$)/.test(lines[firstChild].trim());
      if (!moduleIsList || (firstChild >= 0 && !existingIsList)) {
        skipped.push(`dns.${entry.key}：现有配置已有该键，未覆盖`);
        continue;
      }
      if (valueIndent < 0) {
        valueIndent = block.childIndent + leadingSpaces(entry.lines[1]);
      }
      const existingItems: string[] = listItemTexts(lines, foundIdx + 1, valueEnd, valueIndent);
      let insertAt: number = valueEnd;
      while (insertAt > foundIdx + 1 && lines[insertAt - 1].trim().length === 0) {
        insertAt--;
      }
      const itemIndent: number = leadingSpaces(entry.lines[1]);
      let j: number = 1;
      while (j < entry.lines.length) {
        const head: string = entry.lines[j];
        if (head.trim().length === 0 || leadingSpaces(head) !== itemIndent ||
          !/^-(\s|$)/.test(head.trim())) {
          j++;
          continue;
        }
        // One list item together with its continuation lines.
        let end: number = j + 1;
        while (end < entry.lines.length) {
          const next: string = entry.lines[end];
          if (next.trim().length === 0 || leadingSpaces(next) > itemIndent) {
            end++;
            continue;
          }
          break;
        }
        let last: number = end - 1;
        while (last > j && entry.lines[last].trim().length === 0) {
          last--;
        }
        const itemText: string = stripMarker(head.trim()).trim();
        if (existingItems.indexOf(itemText) >= 0) {
          skipped.push(`dns.${entry.key}：条目已存在：${itemText}`);
          j = end;
          continue;
        }
        existingItems.push(itemText);
        for (let k = j; k <= last; k++) {
          const sourceLine: string = entry.lines[k];
          const text: string = sourceLine.trim().length === 0 ? '' :
            spaces(valueIndent + leadingSpaces(sourceLine) - itemIndent) + sourceLine.trim() + ' ' + marker;
          lines.splice(insertAt, 0, text);
          insertAt++;
        }
        added.push(itemText);
        j = end;
      }
    }
  }
  return { ok: true, error: '', text: lines.join('\n'), added: added, skipped: skipped };
}

/** Strips every module-owned dns line and merges the `[DNS]` of the enabled modules again. */
export function syncModuleDns(configText: string, sources: ModuleDnsSource[]): ModuleDnsSync {
  const stripped: ModuleDnsStrip = stripModuleDns(configText);
  const merge: ModuleDnsMerge = mergeModuleDns(stripped.text, moduleDnsInputs(sources));
  // A line that came back is not "removed", only one that did not.
  const removed: string[] = [];
  for (let i = 0; i < stripped.removed.length; i++) {
    if (merge.added.indexOf(stripped.removed[i]) < 0) {
      removed.push(stripped.removed[i]);
    }
  }
  if (!merge.ok) {
    return {
      ok: false,
      error: merge.error,
      text: configText,
      added: [],
      skipped: merge.skipped,
      removed: [],
      changed: false
    };
  }
  return {
    ok: true,
    error: '',
    text: merge.text,
    added: merge.added,
    skipped: merge.skipped,
    removed: removed,
    changed: merge.text !== configText
  };
}
