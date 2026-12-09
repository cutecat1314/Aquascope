import { PATH_RULES } from './PathRules.generated';
import type { PathRootName } from './PathRules.generated';

const PLACEHOLDER_PATTERN: RegExp = /^[A-Za-z0-9._-]{1,128}$/;
const DRIVE_PATTERN: RegExp = /^[A-Za-z]:/;

export class PathResolver {
  private readonly supportRoot: string;
  private readonly proxyConfigRoot: string;

  constructor(supportRoot: string, proxyConfigRoot: string) {
    if (!supportRoot || !proxyConfigRoot) {
      throw new Error('[invalid_root] roots must not be empty');
    }
    this.supportRoot = supportRoot.replace(/[\\/]+$/, '');
    this.proxyConfigRoot = proxyConfigRoot.replace(/[\\/]+$/, '');
  }

  resolve(logical: string, placeholder?: string): string {
    const rule = PATH_RULES.find((item) => item.logical === logical);
    if (!rule) {
      throw new Error(`[unknown_logical] ${logical}`);
    }
    let relative = rule.relative;
    if (relative.indexOf('<') >= 0) {
      if (!placeholder) {
        throw new Error(`[placeholder_required] ${logical}`);
      }
      if (!PLACEHOLDER_PATTERN.test(placeholder) || placeholder === '.' || placeholder === '..') {
        throw new Error(`[invalid_path] ${placeholder}`);
      }
      relative = relative.replace(/<[^>]+>/, placeholder);
    } else if (placeholder) {
      throw new Error(`[invalid_path] ${logical}`);
    }
    return this.join(this.root(rule.root), relative);
  }

  resolveStored(stored: string, base: PathRootName, allowAbsolute: boolean): string {
    if (!stored) {
      throw new Error('[invalid_path] empty path');
    }
    if (stored.startsWith('//') || stored.startsWith('\\\\') || DRIVE_PATTERN.test(stored)) {
      throw new Error(`[outside_root] ${stored}`);
    }
    if (allowAbsolute) {
      for (const root of [this.proxyConfigRoot, this.supportRoot]) {
        if (stored === root) {
          throw new Error(`[invalid_path] ${stored}`);
        }
        if (stored.startsWith(root + '/') || stored.startsWith(root + '\\')) {
          return this.join(root, stored.substring(root.length));
        }
      }
      throw new Error(`[outside_root] ${stored}`);
    }
    return this.join(this.root(base), stored);
  }

  resolveHistory(stored: string): string {
    const separator = Math.max(stored.lastIndexOf('/'), stored.lastIndexOf('\\'));
    const basename = separator >= 0 ? stored.substring(separator + 1) : stored;
    if (!basename || basename === '.' || basename === '..' || basename.length > 255) {
      throw new Error(`[invalid_path] ${stored}`);
    }
    return this.join(this.supportRoot, 'history/' + basename);
  }

  private root(name: PathRootName): string {
    return name === 'support' ? this.supportRoot : this.proxyConfigRoot;
  }

  private join(root: string, relative: string): string {
    const parts: string[] = relative.split(/[\\/]+/);
    const kept: string[] = [];
    for (const part of parts) {
      if (!part || part === '.') {
        continue;
      }
      if (part === '..') {
        throw new Error(`[traversal] ${relative}`);
      }
      kept.push(part);
    }
    if (kept.length === 0) {
      throw new Error(`[invalid_path] ${relative}`);
    }
    return root + '/' + kept.join('/');
  }
}