/**
 * Multi-profile & subscription store for Aquascope.
 *
 * Persists named Clash YAML profiles under `<filesDir>/mihomo/profiles/`:
 *   - `index.json`: ordered metadata list + activeProfileId
 *   - `<id>.yaml`: raw profile text (validated via looksLikeClashYaml)
 *
 * Enforces ImportGuard security boundaries (http/https URL whitelist, redacted
 * display host, path traversal rejection on profile names/ids) and uses an
 * injectable IO interface so host Node tests verify every path deterministically.
 */
import fs from '@ohos.file.fs';
import { kernelHomeDir } from './ConfigFiles';
import { redactUrlForLog, validateImportUrl, validateSafeFileName } from './ImportGuard';
import { looksLikeClashYaml, SubscriptionUserInfo } from './Subscription';

export const PROFILES_SUBDIR: string = 'profiles';
export const PROFILES_INDEX_FILE: string = 'index.json';
export const MAX_PROFILES: number = 32;

export interface ProfileRecord {
  id: string;
  name: string;
  /** Original subscription URL (empty for pasted/local profiles). */
  url: string;
  /** Redacted display source ("https://host" or "local"). */
  sourceHost: string;
  bytes: number;
  updatedAt: number;
  userInfo?: SubscriptionUserInfo;
}

export interface ProfileIndex {
  activeId: string;
  items: ProfileRecord[];
}

export interface ProfileIo {
  exists(path: string): boolean;
  readText(path: string): string;
  writeText(path: string, text: string): void;
  remove(path: string): void;
}

export interface ProfileSaveInput {
  id?: string;
  name: string;
  url?: string;
  content: string;
  now?: number;
  userInfo?: SubscriptionUserInfo;
}

export interface ProfileSaveOutcome {
  ok: boolean;
  error: string;
  record?: ProfileRecord;
}

export class DeviceProfileIo implements ProfileIo {
  exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (_) {
      return false;
    }
  }

  readText(path: string): string {
    try {
      return fs.readTextSync(path);
    } catch (err) {
      throw new Error(err instanceof Error ? err.message : String(err));
    }
  }

  writeText(path: string, text: string): void {
    try {
      const slash = path.lastIndexOf('/');
      if (slash > 0) {
        const dir = path.substring(0, slash);
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      }
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      throw new Error(err instanceof Error ? err.message : String(err));
    }
  }

  remove(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (_) {
      // Best-effort cleanup
    }
  }
}

export function profilesDir(filesDir: string): string {
  return `${kernelHomeDir(filesDir)}/${PROFILES_SUBDIR}`;
}

export function profileIndexPath(filesDir: string): string {
  return `${profilesDir(filesDir)}/${PROFILES_INDEX_FILE}`;
}

export function profileFilePath(filesDir: string, id: string): string {
  return `${profilesDir(filesDir)}/${id}.yaml`;
}

export function sanitizeProfileId(raw: string): string {
  const cleaned = raw.trim().toLowerCase().replace(/[^a-z0-9_-]/g, '');
  if (cleaned.length === 0 || cleaned.length > 48) {
    return '';
  }
  return cleaned;
}

export function deriveProfileName(explicitName: string, url: string, fallbackIndex: number): string {
  const trimmed = explicitName.trim();
  if (trimmed.length > 0) {
    return trimmed;
  }
  if (url.trim().length > 0) {
    const redacted = redactUrlForLog(url);
    const stripped = redacted.replace(/^https?:\/\//i, '').replace(/[^a-zA-Z0-9._-]/g, '_');
    if (stripped.length > 0 && validateSafeFileName(stripped).length === 0) {
      return stripped;
    }
  }
  return `profile-${fallbackIndex}`;
}

export function loadProfileIndex(io: ProfileIo, filesDir: string): ProfileIndex {
  const path = profileIndexPath(filesDir);
  if (!io.exists(path)) {
    return { activeId: '', items: [] };
  }
  try {
    const raw = JSON.parse(io.readText(path)) as Record<string, Object>;
    const activeId = typeof raw['activeId'] === 'string' ? (raw['activeId'] as string) : '';
    const itemsRaw = Array.isArray(raw['items']) ? (raw['items'] as Object[]) : [];
    const items: ProfileRecord[] = [];
    for (let i = 0; i < itemsRaw.length; i++) {
      const entry = itemsRaw[i] as Record<string, Object>;
      const id = typeof entry['id'] === 'string' ? sanitizeProfileId(entry['id'] as string) : '';
      const name = typeof entry['name'] === 'string' ? (entry['name'] as string) : '';
      if (id.length === 0 || name.length === 0) {
        continue;
      }
      const url = typeof entry['url'] === 'string' ? (entry['url'] as string) : '';
      const sourceHost = typeof entry['sourceHost'] === 'string'
        ? (entry['sourceHost'] as string)
        : (url.length > 0 ? redactUrlForLog(url) : 'local');
      const bytes = typeof entry['bytes'] === 'number' && Number.isFinite(entry['bytes'] as number)
        ? (entry['bytes'] as number)
        : 0;
      const updatedAt = typeof entry['updatedAt'] === 'number' && Number.isFinite(entry['updatedAt'] as number)
        ? (entry['updatedAt'] as number)
        : 0;
      let userInfo: SubscriptionUserInfo | undefined = undefined;
      const uiRaw = entry['userInfo'] as Record<string, Object> | undefined;
      if (uiRaw !== undefined && uiRaw !== null && typeof uiRaw === 'object') {
        const up = typeof uiRaw['upload'] === 'number' && Number.isFinite(uiRaw['upload'] as number) ? (uiRaw['upload'] as number) : 0;
        const dn = typeof uiRaw['download'] === 'number' && Number.isFinite(uiRaw['download'] as number) ? (uiRaw['download'] as number) : 0;
        const tot = typeof uiRaw['total'] === 'number' && Number.isFinite(uiRaw['total'] as number) ? (uiRaw['total'] as number) : 0;
        const exp = typeof uiRaw['expire'] === 'number' && Number.isFinite(uiRaw['expire'] as number) ? (uiRaw['expire'] as number) : 0;
        if (tot > 0 || up > 0 || dn > 0 || exp > 0) {
          userInfo = { upload: up, download: dn, total: tot, expire: exp };
        }
      }
      items.push({
        id: id,
        name: name,
        url: url,
        sourceHost: sourceHost,
        bytes: bytes,
        updatedAt: updatedAt,
        userInfo: userInfo
      });
    }
    return { activeId: activeId, items: items };
  } catch (_) {
    return { activeId: '', items: [] };
  }
}

export function persistProfileIndex(io: ProfileIo, filesDir: string, index: ProfileIndex): void {
  io.writeText(profileIndexPath(filesDir), JSON.stringify(index, null, 2));
}

export function saveProfile(io: ProfileIo, filesDir: string, input: ProfileSaveInput): ProfileSaveOutcome {
  const index = loadProfileIndex(io, filesDir);
  const url = (input.url ?? '').trim();
  let sourceHost = 'local';
  if (url.length > 0) {
    const checked = validateImportUrl(url, false);
    if (!checked.ok) {
      return { ok: false, error: checked.reason };
    }
    sourceHost = checked.redacted;
  }

  const name = deriveProfileName(input.name, url, index.items.length + 1);
  const nameErr = validateSafeFileName(name);
  if (nameErr.length > 0) {
    return { ok: false, error: nameErr };
  }
  if (!looksLikeClashYaml(input.content)) {
    return { ok: false, error: '配置内容不是有效的 Clash YAML' };
  }

  const now = input.now ?? Date.now();
  let id = input.id !== undefined ? sanitizeProfileId(input.id) : '';
  if (id.length === 0) {
    if (index.items.length >= MAX_PROFILES) {
      return { ok: false, error: `最多保存 ${MAX_PROFILES} 个配置` };
    }
    id = `p_${now}_${index.items.length + 1}`;
  }

  const record: ProfileRecord = {
    id: id,
    name: name,
    url: url,
    sourceHost: sourceHost,
    bytes: input.content.length,
    updatedAt: now,
    userInfo: input.userInfo
  };

  try {
    io.writeText(profileFilePath(filesDir, id), input.content);
    let updated = false;
    for (let i = 0; i < index.items.length; i++) {
      if (index.items[i].id === id) {
        index.items[i] = record;
        updated = true;
        break;
      }
    }
    if (!updated) {
      index.items.unshift(record);
    }
    if (index.activeId.length === 0) {
      index.activeId = id;
    }
    persistProfileIndex(io, filesDir, index);
    return { ok: true, error: '', record: record };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) };
  }
}

export function readProfileContent(io: ProfileIo, filesDir: string, id: string): string {
  const safeId = sanitizeProfileId(id);
  if (safeId.length === 0) {
    return '';
  }
  const path = profileFilePath(filesDir, safeId);
  if (!io.exists(path)) {
    return '';
  }
  try {
    return io.readText(path);
  } catch (_) {
    return '';
  }
}

export function markActiveProfile(io: ProfileIo, filesDir: string, id: string): boolean {
  const safeId = sanitizeProfileId(id);
  if (safeId.length === 0) {
    return false;
  }
  const index = loadProfileIndex(io, filesDir);
  let exists = false;
  for (let i = 0; i < index.items.length; i++) {
    if (index.items[i].id === safeId) {
      exists = true;
      break;
    }
  }
  if (!exists) {
    return false;
  }
  index.activeId = safeId;
  persistProfileIndex(io, filesDir, index);
  return true;
}

export function renameProfile(
  io: ProfileIo,
  filesDir: string,
  id: string,
  nextName: string,
  now?: number
): ProfileSaveOutcome {
  const safeId = sanitizeProfileId(id);
  if (safeId.length === 0) {
    return { ok: false, error: '配置标识无效' };
  }
  const trimmed = nextName.trim();
  if (trimmed.length === 0) {
    return { ok: false, error: '配置名称不能为空' };
  }
  const nameErr = validateSafeFileName(trimmed);
  if (nameErr.length > 0) {
    return { ok: false, error: nameErr };
  }
  const index = loadProfileIndex(io, filesDir);
  for (let i = 0; i < index.items.length; i++) {
    if (index.items[i].id === safeId) {
      const updated: ProfileRecord = {
        id: index.items[i].id,
        name: trimmed,
        url: index.items[i].url,
        sourceHost: index.items[i].sourceHost,
        bytes: index.items[i].bytes,
        updatedAt: now ?? Date.now(),
        userInfo: index.items[i].userInfo
      };
      index.items[i] = updated;
      persistProfileIndex(io, filesDir, index);
      return { ok: true, error: '', record: updated };
    }
  }
  return { ok: false, error: '未找到指定配置' };
}

export function deleteProfile(io: ProfileIo, filesDir: string, id: string): boolean {
  const safeId = sanitizeProfileId(id);
  if (safeId.length === 0) {
    return false;
  }
  const index = loadProfileIndex(io, filesDir);
  const next: ProfileRecord[] = [];
  let removed = false;
  for (let i = 0; i < index.items.length; i++) {
    if (index.items[i].id === safeId) {
      removed = true;
    } else {
      next.push(index.items[i]);
    }
  }
  if (!removed) {
    return false;
  }
  io.remove(profileFilePath(filesDir, safeId));
  index.items = next;
  if (index.activeId === safeId) {
    index.activeId = next.length > 0 ? next[0].id : '';
  }
  persistProfileIndex(io, filesDir, index);
  return true;
}
