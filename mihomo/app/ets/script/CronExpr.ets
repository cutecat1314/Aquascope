/**
 * Minimal 5-field cron evaluator for Surge `cron "m h dom mon dow"` declarations.
 *
 * Supports star, star-over-step, single values, ranges, range-over-step and comma
 * lists — the subset Surge
 * modules use in practice. Weekly and monthly semantics follow cron: day-of-month
 * and day-of-week are OR-ed by `nextRun`, like Vixie cron.
 */

export interface CronSpec {
  minutes: number[];
  hours: number[];
  daysOfMonth: number[];
  months: number[];
  daysOfWeek: number[];
  domRestricted: boolean;
  dowRestricted: boolean;
}

function parseField(field: string, min: number, max: number): number[] | null {
  const values: number[] = [];
  const parts = field.split(',');
  for (let p = 0; p < parts.length; p++) {
    const part = parts[p].trim();
    if (part.length === 0) {
      return null;
    }
    let step = 1;
    let range = part;
    const slash = part.indexOf('/');
    if (slash >= 0) {
      step = Number.parseInt(part.substring(slash + 1), 10);
      range = part.substring(0, slash);
      if (Number.isNaN(step) || step <= 0) {
        return null;
      }
    }
    let from = min;
    let to = max;
    if (range !== '*') {
      const dash = range.indexOf('-');
      if (dash > 0) {
        from = Number.parseInt(range.substring(0, dash), 10);
        to = Number.parseInt(range.substring(dash + 1), 10);
      } else {
        from = Number.parseInt(range, 10);
        to = from;
      }
      if (Number.isNaN(from) || Number.isNaN(to) || from < min || to > max || from > to) {
        return null;
      }
    }
    for (let value = from; value <= to; value += step) {
      if (values.indexOf(value) < 0) {
        values.push(value);
      }
    }
  }
  return values.length === 0 ? null : values;
}

export function parseCron(expr: string): CronSpec | null {
  const fields = expr.trim().split(/\s+/);
  if (fields.length !== 5) {
    return null;
  }
  const minutes = parseField(fields[0], 0, 59);
  const hours = parseField(fields[1], 0, 23);
  const daysOfMonth = parseField(fields[2], 1, 31);
  const months = parseField(fields[3], 1, 12);
  let daysOfWeek = parseField(fields[4], 0, 7);
  if (minutes === null || hours === null || daysOfMonth === null || months === null || daysOfWeek === null) {
    return null;
  }
  const dow: number[] = [];
  for (let i = 0; i < daysOfWeek.length; i++) {
    const value = daysOfWeek[i] === 7 ? 0 : daysOfWeek[i];
    if (dow.indexOf(value) < 0) {
      dow.push(value);
    }
  }
  return {
    minutes: minutes,
    hours: hours,
    daysOfMonth: daysOfMonth,
    months: months,
    daysOfWeek: dow,
    domRestricted: fields[2].trim() !== '*',
    dowRestricted: fields[4].trim() !== '*'
  };
}

function accepts(list: number[], value: number): boolean {
  return list.indexOf(value) >= 0;
}

function dayMatches(spec: CronSpec, month: number, day: number, weekday: number): boolean {
  const dom = accepts(spec.daysOfMonth, day);
  const dow = accepts(spec.daysOfWeek, weekday);
  if (spec.domRestricted && spec.dowRestricted) {
    return dom || dow;
  }
  return dom && dow;
}

/** Local-time next occurrence strictly after `from`; null when none within 400 days. */
export function nextRun(spec: CronSpec, from: Date): Date | null {
  const cursor = new Date(from.getTime());
  cursor.setSeconds(0, 0);
  cursor.setMinutes(cursor.getMinutes() + 1);
  const limit = from.getTime() + 400 * 24 * 3600 * 1000;
  while (cursor.getTime() <= limit) {
    if (!accepts(spec.months, cursor.getMonth() + 1)) {
      cursor.setMonth(cursor.getMonth() + 1);
      cursor.setDate(1);
      cursor.setHours(0, 0, 0, 0);
      continue;
    }
    if (!dayMatches(spec, cursor.getMonth() + 1, cursor.getDate(), cursor.getDay())) {
      cursor.setDate(cursor.getDate() + 1);
      cursor.setHours(0, 0, 0, 0);
      continue;
    }
    if (!accepts(spec.hours, cursor.getHours())) {
      cursor.setHours(cursor.getHours() + 1, 0, 0, 0);
      continue;
    }
    if (!accepts(spec.minutes, cursor.getMinutes())) {
      cursor.setMinutes(cursor.getMinutes() + 1);
      continue;
    }
    return new Date(cursor.getTime());
  }
  return null;
}
