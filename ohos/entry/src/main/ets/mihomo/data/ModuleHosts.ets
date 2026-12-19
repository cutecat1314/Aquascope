/**
 * Module `[Host]` merge — per-query DNS answers through the kernel `hosts:` map.
 *
 * The pinned kernel already consults `resolver.DefaultHosts` in the DNS middleware
 * before cache/upstream (`dns/middleware.go`), so a `[Host]` entry becomes a real
 * per-query rewrite without patching the kernel. This file only edits the
 * configuration text:
 *
 *   - every inserted line ends with `# module-hosts:<id>`, so a sync removes exactly
 *     what the previous pass wrote;
 *   - an existing `hosts.<domain>` wins (never overwritten), matching the `[DNS]`
 *     merge policy; a duplicate inside the modules is reported as skipped;
 *   - a missing `hosts:` block is created at the end of the document;
 *   - the result is compared with the input so an unchanged sync reports
 *     `changed: false`.
 *
 * Pure text work: no IO, no kernel call.
 */
export const MODULE_HOSTS_MARKER_PREFIX: string = '# module-hosts:';

export interface ModuleHostsSource {
  moduleId: string;
  enabled: boolean;
  /** Normalized `[Host]` entries (`"domain": value`). */
  lines: string[];
}

export interface ModuleHostsSync {
  ok: boolean;
  error: string;
  text: string;
  added: string[];
  skipped: string[];
  removed: string[];
  changed: boolean;
}

interface HostsBlock {
  found: boolean;
  error: string;
  start: number;
  end: number;
  childIndent: number;
}

interface HostsEntry {
  domain: string;
  values: string[];
  /** `domain: value` display form used in `added` / `removed` reports. */
  text: string;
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
  return clean.length > 0 ? `${MODULE_HOSTS_MARKER_PREFIX}${clean}` : '';
}

function unquote(text: string): string {
  return text.replace(/^["']|["']$/g, '');
}

function stripMarker(text: string): string {
  const at: number = text.lastIndexOf(MODULE_HOSTS_MARKER_PREFIX);
  if (at <= 0) {
    return text.replace(/\s+$/, '');
  }
  const before: string = text.substring(0, at);
  if (!/\s$/.test(before)) {
    return text.replace(/\s+$/, '');
  }
  return before.replace(/\s+$/, '');
}

/** Locates the top-level `hosts:` mapping; not found is not an error (it is created). */
function locateHostsBlock(lines: string[]): HostsBlock {
  const block: HostsBlock = { found: false, error: '', start: -1, end: -1, childIndent: 2 };
  let start: number = -1;
  let indented: boolean = false;
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (/^hosts\s*:/.test(line)) {
      if (start >= 0) {
        block.error = '配置中存在多个 hosts 段，无法安全合并模块 Host';
        return block;
      }
      start = i;
    } else if (/^\s+["']?hosts["']?\s*:/.test(line)) {
      indented = true;
    }
  }
  if (start < 0) {
    block.error = indented ? '配置中的 hosts 不是顶层键，无法安全合并模块 Host' : '';
    return block;
  }
  block.start = start;
  const line0: string = lines[start];
  const colon: number = line0.indexOf(':');
  const rest: string = line0.substring(colon + 1).replace(/#.*$/, '').trim();
  if (rest.length > 0) {
    block.found = true;
    block.error = '配置中的 hosts 是内联写法，无法安全合并模块 Host';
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
      block.error = '配置中的 hosts 段使用制表符缩进，无法安全合并模块 Host';
      return block;
    }
    const indent: number = leadingSpaces(line);
    block.childIndent = indent > 0 ? indent : 2;
    break;
  }
  return block;
}

function parseEntry(line: string): HostsEntry | null {
  const colon: number = line.indexOf(':');
  if (colon <= 0) {
    return null;
  }
  const domain: string = unquote(line.substring(0, colon).trim()).toLowerCase();
  const values: string[] = [];
  const parts: string[] = line.substring(colon + 1).replace(/#.*$/, '').split(',');
  for (let i = 0; i < parts.length; i++) {
    const value: string = parts[i].trim();
    if (value.length > 0) {
      values.push(value);
    }
  }
  if (domain.length === 0 || values.length === 0) {
    return null;
  }
  return { domain: domain, values: values, text: `${line.substring(0, colon).trim()}: ${values.join(', ')}` };
}

/** Index of the direct child of the hosts mapping with this domain, or -1. */
function findHost(lines: string[], block: HostsBlock, domain: string): number {
  for (let i = block.start + 1; i < block.end; i++) {
    const line: string = lines[i];
    const trimmed: string = line.trim();
    if (trimmed.length === 0 || trimmed.startsWith('#')) {
      continue;
    }
    if (leadingSpaces(line) !== block.childIndent) {
      continue;
    }
    const colon: number = trimmed.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    if (unquote(trimmed.substring(0, colon).trim()).toLowerCase() === domain) {
      return i;
    }
  }
  return -1;
}

export interface ModuleHostsStrip {
  text: string;
  removed: string[];
}

/** Strips every `# module-hosts:<id>` line inside the `hosts:` mapping. */
export function stripModuleHosts(configText: string): ModuleHostsStrip {
  const lines: string[] = configText.split('\n');
  const block: HostsBlock = locateHostsBlock(lines);
  const removed: string[] = [];
  if (!block.found || block.error.length > 0) {
    return { text: configText, removed: removed };
  }
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (i <= block.start || i >= block.end) {
      out.push(line);
      continue;
    }
    const at: number = line.lastIndexOf(MODULE_HOSTS_MARKER_PREFIX);
    if (at <= 0) {
      out.push(line);
      continue;
    }
    const before: string = line.substring(0, at);
    const after: string = line.substring(at + MODULE_HOSTS_MARKER_PREFIX.length).trim();
    if (!/\s$/.test(before) || !/^[A-Za-z0-9_-]+$/.test(after)) {
      out.push(line);
      continue;
    }
    const kept: string = stripMarker(line);
    const kids: string[] = [];
    let next: number = i + 1;
    while (next < block.end) {
      const child: string = lines[next];
      if (child.trim().length === 0 || leadingSpaces(child) <= leadingSpaces(line)) {
        break;
      }
      const item: string = child.trim();
      if (item.startsWith('- ')) {
        kids.push(item.substring(2).trim());
      }
      next++;
    }
    if (kept.trim().length > 0) {
      const colon: number = kept.trim().indexOf(':');
      const domain: string = colon > 0 ? unquote(kept.trim().substring(0, colon)) : kept.trim();
      removed.push(kids.length > 0 ? `${domain}: ${kids.join(', ')}` : kept.trim());
    }
    i = next - 1;
  }
  return { text: out.join('\n'), removed: removed };
}

/** Module ids whose `# module-hosts:<id>` marker is present inside `hosts:`. */
export function moduleHostsIdsInConfig(configText: string): string[] {
  const lines: string[] = configText.split('\n');
  const block: HostsBlock = locateHostsBlock(lines);
  const ids: string[] = [];
  if (!block.found || block.error.length > 0) {
    return ids;
  }
  for (let i = block.start + 1; i < block.end; i++) {
    const line: string = lines[i];
    const at: number = line.lastIndexOf(MODULE_HOSTS_MARKER_PREFIX);
    if (at <= 0) {
      continue;
    }
    const before: string = line.substring(0, at);
    const id: string = line.substring(at + MODULE_HOSTS_MARKER_PREFIX.length).trim();
    if (/\s$/.test(before) && /^[A-Za-z0-9_-]+$/.test(id) && ids.indexOf(id) < 0) {
      ids.push(id);
    }
  }
  return ids;
}

/**
 * Merges normalized module `[Host]` entries into a configuration text.
 * Existing entries are never overwritten.
 */
export function syncModuleHosts(configText: string, sources: ModuleHostsSource[]): ModuleHostsSync {
  const stripped: ModuleHostsStrip = stripModuleHosts(configText);
  const lines: string[] = stripped.text.split('\n');
  const added: string[] = [];
  const skipped: string[] = [];
  for (let m = 0; m < sources.length; m++) {
    const source: ModuleHostsSource = sources[m];
    if (!source.enabled || source.lines.length === 0) {
      continue;
    }
    const marker: string = markerOf(source.moduleId);
    if (marker.length === 0) {
      skipped.push('模块 id 无效，其 [Host] 未合并');
      continue;
    }
    for (let e = 0; e < source.lines.length; e++) {
      const entry: HostsEntry | null = parseEntry(source.lines[e]);
      if (entry === null) {
        skipped.push(`hosts：无法识别的 Host 条目：${source.lines[e]}`);
        continue;
      }
      let block: HostsBlock = locateHostsBlock(lines);
      if (block.error.length > 0) {
        return { ok: false, error: block.error, text: configText, added: [], skipped: skipped, removed: [], changed: false };
      }
      let insertAt: number;
      if (!block.found) {
        lines.push('hosts:');
        block = locateHostsBlock(lines);
        insertAt = lines.length;
      } else {
        insertAt = block.end;
        while (insertAt > block.start + 1 && lines[insertAt - 1].trim().length === 0) {
          insertAt--;
        }
      }
      const found: number = block.found ? findHost(lines, block, entry.domain) : -1;
      if (found >= 0) {
        skipped.push(`hosts.${entry.domain}：现有配置已有该映射，未覆盖`);
        continue;
      }
      const key: string = entry.domain.startsWith('*.') ? `"${entry.domain}"` : entry.domain;
      const blockLines: string[] = [spaces(block.childIndent) + key + ': ' + marker];
      for (let v = 0; v < entry.values.length; v++) {
        blockLines.push(spaces(block.childIndent + 2) + '- ' + entry.values[v]);
      }
      lines.splice(insertAt, 0, ...blockLines);
      added.push(entry.text);
    }
  }
  const text: string = lines.join('\n');
  const removed: string[] = [];
  for (let i = 0; i < stripped.removed.length; i++) {
    if (added.indexOf(stripped.removed[i]) < 0) {
      removed.push(stripped.removed[i]);
    }
  }
  return { ok: true, error: '', text: text, added: added, skipped: skipped, removed: removed, changed: text !== configText };
}
