/**
 * Rule-list view model.
 *
 * GET /rules returns every rule with an optional extra block carrying the timed
 * disable state (hub/route/rules.go:42 getRules). The page shows a bounded slice and
 * flips one rule at a time through PATCH /rules/disable, whose body is a map
 * {index: disabled} — so both the slice and the request body are pinned here.
 */
import { KernelRule } from './MihomoApi';

export interface RuleRow {
  index: number;
  type: string;
  payload: string;
  proxy: string;
  disabled: boolean;
}

/** First `limit` rules (<=0 keeps all); disabled comes from extra.disabled. */
export function buildRuleRows(rules: KernelRule[], limit: number): RuleRow[] {
  const rows: RuleRow[] = [];
  const count: number = limit <= 0 || limit > rules.length ? rules.length : limit;
  for (let i = 0; i < count; i++) {
    const rule: KernelRule = rules[i];
    let disabled = false;
    if (rule.extra !== undefined) {
      disabled = rule.extra.disabled;
    }
    rows.push({
      index: rule.index,
      type: rule.type,
      payload: rule.payload,
      proxy: rule.proxy,
      disabled: disabled
    });
  }
  return rows;
}

export function setRuleDisabled(rows: RuleRow[], index: number, disabled: boolean): RuleRow[] {
  const next: RuleRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const row: RuleRow = rows[i];
    if (row.index === index) {
      next.push({ index: row.index, type: row.type, payload: row.payload, proxy: row.proxy, disabled: disabled });
    } else {
      next.push(row);
    }
  }
  return next;
}

/** Body of PATCH /rules/disable for one rule, e.g. '{"12":true}'. */
export function ruleDisableBody(index: number, disabled: boolean): string {
  return `{"${index}":${disabled ? 'true' : 'false'}}`;
}
