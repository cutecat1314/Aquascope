/**
 * Subscription merge import.
 *
 * A subscription is a complete Clash document, but the persisted main config also
 * carries device-only runtime information: the `tun:` block (with the `__TUN_FD__`
 * placeholder) and the `secret: __SECRET__` placeholder. Replacing the whole file
 * with a subscription therefore loses both, and the kernel either refuses the
 * candidate (unrendered `__TUN_FD__` -> 400) or tears the TUN down (no `tun:`
 * block -> listener.ReCreateTun), see ConfigReload.
 *
 * Instead of a whole replacement this module splices only the traffic sections of
 * the subscription into the main document:
 *
 *   taken from the subscription : proxies, proxy-groups, rules,
 *                                 proxy-providers, rule-providers
 *   kept from the main config   : everything else (tun, secret, ports,
 *                                 external-controller, dns, mode, sniffer, ...)
 *
 * The splice is line based on purpose: the candidate is still validated by the
 * kernel (PUT /configs parses before it applies), and a rejected candidate is
 * rolled back by ConfigReload, so this module never has to be a YAML parser. It
 * only has to be conservative:
 *   - a top-level key is recognised at column 0 only, so an indented key inside a
 *     block can never be mistaken for a section of its own;
 *   - only the whitelisted keys are taken, and only the first occurrence of each;
 *   - a subscription without any of those keys is refused instead of silently
 *     producing a candidate that changes nothing.
 *
 * The merge is used only when the main config actually needs protecting (it has a
 * `tun:` block or runtime placeholders); a plain main config keeps the historical
 * whole-replacement behaviour.
 */
import { hasTunSection, hasUnrenderedPlaceholders } from '../config/ConfigReload';

/** Sections a subscription is allowed to replace or add. */
export const MERGE_KEYS: string[] = ['proxies', 'proxy-groups', 'rules', 'proxy-providers', 'rule-providers'];

export const NOTHING_TO_MERGE_ERROR: string =
  '订阅内容没有可合并的节点或规则段（proxies / proxy-groups / rules）';

interface ConfigBlock {
  key: string;
  lines: string[];
}

interface ParsedDocument {
  header: string[];
  blocks: ConfigBlock[];
}

export interface SubscriptionMergeResult {
  ok: boolean;
  text: string;
  error: string;
  /** Whitelisted keys that replaced an existing section of the main config. */
  replaced: string[];
  /** Whitelisted keys the main config did not have and that were appended. */
  appended: string[];
}

/** A top-level mapping key: column 0, no indentation, no comment marker. */
const KEY_PATTERN: RegExp = /^([A-Za-z0-9_.-]+)\s*:/;

/**
 * True when a whole replacement would drop device-only runtime information, i.e.
 * the main config has a `tun:` block or still carries a placeholder.
 */
export function needsMerge(mainText: string): boolean {
  return hasTunSection(mainText) || hasUnrenderedPlaceholders(mainText);
}

function trimTrailingBlank(lines: string[]): string[] {
  let end: number = lines.length;
  while (end > 1 && lines[end - 1].trim() === '') {
    end--;
  }
  const out: string[] = [];
  for (let i = 0; i < end; i++) {
    out.push(lines[i]);
  }
  return out;
}

/**
 * Splits a document into a header (leading comments, blank lines, `---`) and its
 * top-level blocks. Lines that are not a column-0 key belong to the block that is
 * currently open, which keeps comments and indented continuations with their key.
 */
export function splitTopLevelBlocks(text: string): ParsedDocument {
  const withoutBom: string = text.startsWith('\uFEFF') ? text.substring(1) : text;
  const lines: string[] = withoutBom.replace(/\r\n/g, '\n').split('\n');
  const header: string[] = [];
  const blocks: ConfigBlock[] = [];
  let current: ConfigBlock | null = null;
  for (const line of lines) {
    const match: RegExpExecArray | null = KEY_PATTERN.exec(line);
    if (match !== null) {
      const block: ConfigBlock = { key: match[1], lines: [line] };
      blocks.push(block);
      current = block;
    } else if (current === null) {
      header.push(line);
    } else {
      current.lines.push(line);
    }
  }
  return { header: header, blocks: blocks };
}

function findBlock(blocks: ConfigBlock[], key: string): ConfigBlock | null {
  for (const block of blocks) {
    if (block.key === key) {
      return block;
    }
  }
  return null;
}

/**
 * Splices the whitelisted sections of `subscriptionText` into `mainText`.
 *
 * The result keeps the main document's key order and every section the
 * subscription is not allowed to touch, so `tun:`, `secret:` and the ports
 * survive a subscription update.
 */
export function mergeSubscriptionConfig(mainText: string, subscriptionText: string): SubscriptionMergeResult {
  const main: ParsedDocument = splitTopLevelBlocks(mainText);
  const sub: ParsedDocument = splitTopLevelBlocks(subscriptionText);
  const replaced: string[] = [];
  const appended: string[] = [];

  const incoming: ConfigBlock[] = [];
  for (const block of sub.blocks) {
    // Document order of the subscription, first occurrence of each key only.
    if (MERGE_KEYS.indexOf(block.key) >= 0 && findBlock(incoming, block.key) === null) {
      incoming.push(block);
    }
  }
  if (incoming.length === 0) {
    return { ok: false, text: '', error: NOTHING_TO_MERGE_ERROR, replaced: replaced, appended: appended };
  }

  const used: string[] = [];
  const outBlocks: ConfigBlock[] = [];
  for (const block of main.blocks) {
    const candidate: ConfigBlock | null = findBlock(incoming, block.key);
    if (candidate !== null && used.indexOf(candidate.key) < 0) {
      used.push(candidate.key);
      outBlocks.push({ key: candidate.key, lines: trimTrailingBlank(candidate.lines) });
      replaced.push(candidate.key);
    } else {
      outBlocks.push({ key: block.key, lines: block.lines });
    }
  }
  for (const candidate of incoming) {
    if (used.indexOf(candidate.key) < 0) {
      used.push(candidate.key);
      outBlocks.push({ key: candidate.key, lines: trimTrailingBlank(candidate.lines) });
      appended.push(candidate.key);
    }
  }

  const out: string[] = [];
  for (const line of main.header) {
    if (line.trim() !== '') {
      out.push(line);
    }
  }
  for (const block of outBlocks) {
    for (const line of trimTrailingBlank(block.lines)) {
      out.push(line);
    }
  }
  const body: string = out.join('\n');
  return { ok: true, text: body.endsWith('\n') ? body : `${body}\n`, error: '', replaced: replaced,
    appended: appended };
}
