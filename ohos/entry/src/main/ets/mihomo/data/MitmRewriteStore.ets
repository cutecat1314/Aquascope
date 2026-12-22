/**
 * Persistent user-defined declarative MITM rewrite rules.
 *
 * Stored at `<filesDir>/mihomo/mitm/user-rewrites.json` and compiled into
 * `manifest.json` (`rewrites`, `headerRewrites`, `bodyRewrites`) which the
 * Go MITM proxy hot-reloads within 500ms without restarting the VPN.
 */
import fs from '@ohos.file.fs';

export type UserRewriteKind = 'reject' | 'header' | 'body' | 'redirect';
export type UserRewritePhase = 'request' | 'response';

export interface ManifestHeaderRewrite {
  phase: string;
  pattern: string;
  action: string;
  name: string;
  value?: string;
  match?: string;
}

export interface ManifestBodyRewrite {
  phase: string;
  pattern: string;
  match: string;
  replacement: string;
}

export interface UserRewriteRule {
  id: string;
  enabled: boolean;
  kind: UserRewriteKind;
  pattern: string;
  phase: UserRewritePhase;
  action: string;
  target: string;
  value: string;
}

export interface CompiledUserRewrites {
  rewrites: string[];
  headerRewrites: ManifestHeaderRewrite[];
  bodyRewrites: ManifestBodyRewrite[];
}

export const USER_REWRITES_SUBDIR: string = 'mihomo/mitm';
export const USER_REWRITES_FILE: string = 'user-rewrites.json';
export const MAX_USER_REWRITES: number = 64;

export function userRewritesPath(filesDir: string): string {
  return `${filesDir}/${USER_REWRITES_SUBDIR}/${USER_REWRITES_FILE}`;
}

export function validateUserRewrite(rule: UserRewriteRule): string {
  const pattern: string = rule.pattern.trim();
  if (pattern.length === 0) {
    return 'URL 正则不能为空';
  }
  try {
    new RegExp(pattern);
  } catch (_) {
    return 'URL 正则语法无效';
  }
  if (rule.kind === 'reject') {
    const act: string = rule.action.trim().toLowerCase();
    if (act !== 'reject' && act !== 'reject-200' && act !== 'reject-img' &&
      act !== 'reject-dict' && act !== 'reject-array') {
      return '拒绝类型须为 reject / reject-200 / reject-img / reject-dict / reject-array';
    }
    return '';
  }
  if (rule.kind === 'redirect') {
    if (rule.target.trim().length === 0) {
      return '重定向目标 URL 不能为空';
    }
    return '';
  }
  if (rule.kind === 'header') {
    if (rule.target.trim().length === 0) {
      return 'Header 名称不能为空';
    }
    const act: string = rule.action.trim().toLowerCase();
    if (act !== 'set' && act !== 'add' && act !== 'del') {
      return 'Header 动作须为 set / add / del';
    }
    return '';
  }
  if (rule.kind === 'body') {
    if (rule.target.trim().length === 0) {
      return 'Body 匹配正则不能为空';
    }
    try {
      new RegExp(rule.target.trim());
    } catch (_) {
      return 'Body 匹配正则语法无效';
    }
    return '';
  }
  return '未知规则类型';
}

export function compileUserRewrites(rules: UserRewriteRule[]): CompiledUserRewrites {
  const rewrites: string[] = [];
  const headerRewrites: ManifestHeaderRewrite[] = [];
  const bodyRewrites: ManifestBodyRewrite[] = [];
  for (let i = 0; i < rules.length; i++) {
    const rule: UserRewriteRule = rules[i];
    if (!rule.enabled) {
      continue;
    }
    const pattern: string = rule.pattern.trim();
    if (pattern.length === 0) {
      continue;
    }
    if (rule.kind === 'reject') {
      const act: string = rule.action.trim().length > 0 ? rule.action.trim() : 'reject-200';
      rewrites.push(`${pattern} ${act} 302`);
    } else if (rule.kind === 'redirect') {
      const target: string = rule.target.trim();
      const status: string = rule.action.trim() === '307' ? '307' : '302';
      if (target.length > 0) {
        rewrites.push(`${pattern} ${target} ${status}`);
      }
    } else if (rule.kind === 'header') {
      const name: string = rule.target.trim();
      const act: string = rule.action.trim().toLowerCase();
      if (name.length > 0 && (act === 'set' || act === 'add' || act === 'del')) {
        const entry: ManifestHeaderRewrite = {
          phase: rule.phase === 'request' ? 'request' : 'response',
          pattern: pattern,
          action: act,
          name: name,
          value: rule.value
        };
        headerRewrites.push(entry);
      }
    } else if (rule.kind === 'body') {
      const match: string = rule.target.trim();
      if (match.length > 0) {
        const entry: ManifestBodyRewrite = {
          phase: rule.phase === 'request' ? 'request' : 'response',
          pattern: pattern,
          match: match,
          replacement: rule.value
        };
        bodyRewrites.push(entry);
      }
    }
  }
  const out: CompiledUserRewrites = {
    rewrites: rewrites,
    headerRewrites: headerRewrites,
    bodyRewrites: bodyRewrites
  };
  return out;
}

export function describeUserRewrite(rule: UserRewriteRule): string {
  if (rule.kind === 'reject') {
    return `[拒绝:${rule.action}] ${rule.pattern}`;
  }
  if (rule.kind === 'redirect') {
    return `[重定向:${rule.action}] ${rule.pattern} → ${rule.target}`;
  }
  if (rule.kind === 'header') {
    const phaseLabel: string = rule.phase === 'request' ? '请求头' : '响应头';
    return `[${phaseLabel}:${rule.action}] ${rule.target}${rule.action === 'del' ? '' : '=' + rule.value} · ${rule.pattern}`;
  }
  const bodyPhase: string = rule.phase === 'request' ? '请求体' : '响应体';
  return `[${bodyPhase}替换] /${rule.target}/ → "${rule.value}" · ${rule.pattern}`;
}

export function loadUserRewrites(filesDir: string): UserRewriteRule[] {
  const path: string = userRewritesPath(filesDir);
  try {
    if (!fs.accessSync(path)) {
      return [];
    }
    const raw: string = fs.readTextSync(path);
    const parsed: Object = JSON.parse(raw) as Object;
    if (!Array.isArray(parsed)) {
      return [];
    }
    const items: UserRewriteRule[] = parsed as UserRewriteRule[];
    const out: UserRewriteRule[] = [];
    for (let i = 0; i < items.length && out.length < MAX_USER_REWRITES; i++) {
      const item: UserRewriteRule = items[i];
      if (item !== null && item !== undefined && typeof item.id === 'string' && typeof item.pattern === 'string') {
        const clean: UserRewriteRule = {
          id: item.id,
          enabled: item.enabled !== false,
          kind: item.kind,
          pattern: item.pattern,
          phase: item.phase === 'request' ? 'request' : 'response',
          action: typeof item.action === 'string' ? item.action : 'set',
          target: typeof item.target === 'string' ? item.target : '',
          value: typeof item.value === 'string' ? item.value : ''
        };
        out.push(clean);
      }
    }
    return out;
  } catch (_) {
    return [];
  }
}

export function saveUserRewrites(filesDir: string, rules: UserRewriteRule[]): boolean {
  const dir: string = `${filesDir}/${USER_REWRITES_SUBDIR}`;
  const path: string = userRewritesPath(filesDir);
  try {
    try {
      fs.mkdirSync(dir, true);
    } catch (_) {
      // Directory already exists.
    }
    const limited: UserRewriteRule[] = rules.slice(0, MAX_USER_REWRITES);
    const payload: string = JSON.stringify(limited);
    const handle = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(handle.fd, payload);
    } finally {
      fs.closeSync(handle);
    }
    return true;
  } catch (_) {
    return false;
  }
}
