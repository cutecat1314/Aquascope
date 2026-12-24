/**
 * Security validation & log redaction for external subscription URLs and file picker names.
 *
 * Enforces Section 5 security requirements:
 *  - URL scheme whitelist: http / https only (no file://, javascript:, data:, etc.)
 *  - Log redaction: strips userinfo, path, query and fragment -> "scheme://host[:port]"
 *  - File name traversal protection: rejects ".", "..", "/", "\\", ":" and ASCII control chars
 */

export interface UrlCheckResult {
  ok: boolean;
  normalized: string;
  redacted: string;
  reason: string;
}

function hasControlChars(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code <= 0x1f || code === 0x7f) {
      return true;
    }
  }
  return false;
}

/** Validates an external import/subscription URL against the http/https whitelist. */
export function validateImportUrl(raw: string, requireHttps: boolean = false): UrlCheckResult {
  const trimmed = raw.trim();
  if (trimmed.length === 0) {
    return { ok: false, normalized: '', redacted: '', reason: 'URL 不能为空' };
  }
  if (trimmed.length > 4096 || hasControlChars(trimmed)) {
    return { ok: false, normalized: '', redacted: '', reason: 'URL 过长或包含非法控制字符' };
  }
  const match = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#\s]+)(\/[^#\s]*)?(\?[^#\s]*)?(#[^\s]*)?$/.exec(trimmed);
  if (match === null) {
    return { ok: false, normalized: '', redacted: '', reason: 'URL 格式无效' };
  }
  const scheme = match[1].toLowerCase();
  if (scheme !== 'http' && scheme !== 'https') {
    return { ok: false, normalized: '', redacted: '', reason: `不允许的协议：${scheme}（仅支持 http/https）` };
  }
  if (requireHttps && scheme !== 'https') {
    return { ok: false, normalized: '', redacted: '', reason: '仅允许 https:// 安全链接' };
  }
  const authority = match[2];
  // Strip any userinfo@ credentials before logging
  const atIndex = authority.lastIndexOf('@');
  const hostPort = atIndex >= 0 ? authority.substring(atIndex + 1) : authority;
  if (hostPort.length === 0 || hostPort.startsWith(':') || hostPort.includes('..')) {
    return { ok: false, normalized: '', redacted: '', reason: 'URL 缺少合法主机名' };
  }
  return {
    ok: true,
    normalized: trimmed,
    redacted: `${scheme}://${hostPort}`,
    reason: ''
  };
}

/** Redacts any URL or string containing a URL to "scheme://host[:port]" for safe logging. */
export function redactUrlForLog(raw: string): string {
  const checked = validateImportUrl(raw, false);
  if (checked.ok) {
    return checked.redacted;
  }
  const match = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#\s@]+@)?([^/?#\s]+)/.exec(raw.trim());
  if (match !== null) {
    return `${match[1].toLowerCase()}://${match[3]}`;
  }
  return '<redacted-uri>';
}

/** Validates a single-segment imported profile/file name against path traversal. */
export function validateSafeFileName(name: string): string {
  const trimmed = name.trim();
  if (trimmed.length === 0) {
    return '文件名不能为空';
  }
  if (trimmed.length > 128) {
    return '文件名过长';
  }
  if (trimmed === '.' || trimmed === '..' || trimmed.includes('..')) {
    return '拒绝路径穿越文件名';
  }
  if (trimmed.includes('/') || trimmed.includes('\\') || trimmed.includes(':')) {
    return '文件名不得包含路径分隔符';
  }
  if (hasControlChars(trimmed)) {
    return '文件名包含非法控制字符';
  }
  return '';
}
