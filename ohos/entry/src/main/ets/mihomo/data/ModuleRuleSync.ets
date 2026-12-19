/**
 * Rebuilds the module-owned part of the kernel configuration.
 *
 * ModuleRules.ets edits one module at a time. This file answers the question the
 * pages actually ask: "given every stored module and its enabled flag, what should
 * the configuration look like?". It therefore
 *   1. drops every line that carries a `# module:<id>` marker, whatever its id, and
 *   2. merges the `[Rule]` lines of the enabled modules again, in store order.
 *
 * Doing it in two steps keeps one invariant that single-module edits cannot: the
 * configuration never keeps rules of a module that was deleted, renamed (an update
 * that changes the id), disabled, or whose body no longer declares the rule. The
 * result is compared with the input, so a sync that changes nothing reports
 * `changed: false` and the caller does not reload the kernel.
 *
 * Pure text work: no IO, no kernel call. The caller (ModuleRuleApply.ets) decides
 * what to do with the text.
 */
import {
  MODULE_MARKER_PREFIX,
  ModuleRuleInput,
  ModuleRuleMerge,
  mergeModuleRules,
  moduleRuleLines,
  removeModuleRules
} from './ModuleRules';

export interface ModuleRuleSource {
  moduleId: string;
  enabled: boolean;
  /** Original module body; `[Rule]` lines are read from it. */
  raw: string;
}

export interface ModuleRuleSync {
  /** False when the configuration could not be edited safely; `text` is then the input. */
  ok: boolean;
  error: string;
  text: string;
  /** Normalized rules this sync inserted. */
  added: string[];
  /** `line：reason` for every rejected or already-present rule. */
  skipped: string[];
  /** Rules that were in the configuration and are gone after this sync. */
  removed: string[];
  /** True when `text` differs from the input. */
  changed: boolean;
}

/** Module ids whose marker is present in the configuration, in document order. */
export function moduleIdsInConfig(configText: string): string[] {
  const lines: string[] = configText.split('\n');
  const ids: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line: string = lines[i];
    if (!/^\s*-\s/.test(line)) {
      continue;
    }
    const at: number = line.lastIndexOf(MODULE_MARKER_PREFIX);
    if (at <= 0) {
      continue;
    }
    const before: string = line.substring(0, at);
    if (before.trim().length === 0 || !/\s$/.test(before)) {
      continue;
    }
    const id: string = line.substring(at + MODULE_MARKER_PREFIX.length).trim();
    if (id.length > 0 && ids.indexOf(id) < 0) {
      ids.push(id);
    }
  }
  return ids;
}

/** `[Rule]` lines of every enabled module, in store order. */
export function moduleRuleInputs(sources: ModuleRuleSource[]): ModuleRuleInput[] {
  const inputs: ModuleRuleInput[] = [];
  for (let i = 0; i < sources.length; i++) {
    const source: ModuleRuleSource = sources[i];
    if (!source.enabled) {
      continue;
    }
    const lines: string[] = moduleRuleLines(source.raw);
    for (let j = 0; j < lines.length; j++) {
      inputs.push({ moduleId: source.moduleId, line: lines[j] });
    }
  }
  return inputs;
}

/** Strips every module-owned line and merges the rules of the enabled modules again. */
export function syncModuleRules(configText: string, sources: ModuleRuleSource[]): ModuleRuleSync {
  let stripped: string = configText;
  const strippedRules: string[] = [];
  const ids: string[] = moduleIdsInConfig(configText);
  for (let i = 0; i < ids.length; i++) {
    const removal = removeModuleRules(stripped, ids[i]);
    stripped = removal.text;
    for (let j = 0; j < removal.removed.length; j++) {
      strippedRules.push(removal.removed[j]);
    }
  }

  const merge: ModuleRuleMerge = mergeModuleRules(stripped, moduleRuleInputs(sources));
  // Stripping and merging again is what makes the result independent of the previous
  // state; a rule that came back is not "removed", only one that did not.
  const removed: string[] = [];
  for (let i = 0; i < strippedRules.length; i++) {
    if (merge.added.indexOf(strippedRules[i]) < 0) {
      removed.push(strippedRules[i]);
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
