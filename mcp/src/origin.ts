/**
 * Origin policy for the optional Streamable HTTP transport.
 *
 * The HTTP transport is disabled by default (stdio is the primary delivery
 * shape). When enabled it must bind loopback only and reject untrusted
 * browser origins with 403.
 *
 * Dependency-free on purpose so the CI tests can import it without npm.
 */

export interface OriginDecision {
  allowed: boolean;
  status: number;
  reason?: string;
}

const ORIGIN_PATTERN = /^https?:\/\/[a-z0-9.\-[\]:]+(:\d{1,5})?$/i;

export function normalizeOrigin(value: string): string | null {
  const trimmed = (value ?? '').trim();
  if (trimmed.length === 0) return null;
  // Reject anything that is not a bare scheme://host[:port] origin.
  if (!ORIGIN_PATTERN.test(trimmed)) return null;
  try {
    const url = new URL(trimmed);
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return null;
    if (url.pathname !== '/' || url.search.length > 0 || url.hash.length > 0) return null;
    return url.origin;
  } catch {
    return null;
  }
}

export function parseAllowedOrigins(raw: string | undefined): string[] {
  const seen = new Set<string>();
  for (const part of (raw ?? '').split(',')) {
    const normalized = normalizeOrigin(part);
    if (normalized !== null) seen.add(normalized);
  }
  return [...seen];
}

/**
 * Browser requests carry an Origin header; command-line clients do not.
 * Missing Origin is accepted (non-browser client). Any present Origin must be
 * explicitly allowed, otherwise the caller must answer 403.
 */
export function decideOrigin(origin: string | undefined, allowed: string[]): OriginDecision {
  if (origin === undefined || origin === null || origin.length === 0) {
    return { allowed: true, status: 200 };
  }
  const normalized = normalizeOrigin(origin);
  if (normalized === null) {
    return { allowed: false, status: 403, reason: `malformed origin: ${origin.slice(0, 120)}` };
  }
  if (!allowed.includes(normalized)) {
    return { allowed: false, status: 403, reason: `origin not allowed: ${normalized}` };
  }
  return { allowed: true, status: 200 };
}
