/**
 * Output redaction for MCP tool results.
 *
 * The controller payloads contain proxy urls (subscription links with tokens),
 * cookies and other credentials. Every value that leaves the server goes
 * through redactDeep/redactText first.
 */

const SENSITIVE_KEY = /(secret|password|passwd|token|authorization|cookie|api[-_]?key|uuid|private[-_]?key)/i;
const SENSITIVE_QUERY = /(token|key|secret|password|passwd|uuid|auth|signature|sig|sub|url)/i;

export function redactText(input: string): string {
  let text = input;
  // Bearer / token values.
  text = text.replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/g, '$1 [redacted]');
  // key=value pairs with sensitive keys.
  text = text.replace(/\b([A-Za-z0-9_.-]*(?:secret|password|passwd|token|key|uuid)[A-Za-z0-9_.-]*)=([^\s&"'\\]+)/gi, '$1=[redacted]');
  // Credentials embedded in URLs: scheme://user:pass@host
  text = text.replace(/([a-z][a-z0-9+.-]*:\/\/)[^/\s:@]+:[^/\s@]+@/gi, '$1[redacted]@');
  return text;
}

export function redactUrl(input: string): string {
  let url: URL;
  try {
    url = new URL(input);
  } catch {
    return redactText(input);
  }
  if (url.username.length > 0 || url.password.length > 0) {
    url.username = '[redacted]';
    url.password = '';
  }
  const kept = new URLSearchParams();
  for (const [key, value] of url.searchParams.entries()) {
    kept.set(key, SENSITIVE_QUERY.test(key) ? '[redacted]' : value);
  }
  url.search = kept.toString();
  return url.toString();
}

export function redactDeep(value: unknown): unknown {
  if (typeof value === 'string') {
    if (/^[a-z][a-z0-9+.-]*:\/\//i.test(value)) return redactUrl(value);
    return redactText(value);
  }
  if (Array.isArray(value)) return value.map((entry) => redactDeep(entry));
  if (value !== null && typeof value === 'object') {
    const result: Record<string, unknown> = {};
    for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
      result[key] = SENSITIVE_KEY.test(key) ? '[redacted]' : redactDeep(entry);
    }
    return result;
  }
  return value;
}
