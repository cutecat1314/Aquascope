/**
 * Whole-configuration reload with backup and rollback.
 *
 * The PATCH path (ConfigPatch) only covers the keys the kernel exposes through
 * configSchema. Everything else (dns, rules, proxies, long-tail YAML edits) has to
 * go through a full reload: the kernel parses the candidate file first and only
 * applies it when the parse succeeds (hub/route/configs.go updateConfigs answers
 * 400 on a bad file and leaves the running config untouched).
 *
 * The order here matters:
 *   1. candidate is written to disk but is NOT the file a restart would load;
 *   2. the kernel is asked to reload the candidate (PUT /configs {path});
 *   3. only a successful reload promotes the candidate over the main config and
 *      keeps the previous main file as config.previous.yaml for rollback.
 * A failed reload therefore never leaves the app pointed at a broken config, and
 * the backup is always the last configuration the kernel accepted.
 *
 * The module is IO-injected so the host test can pin the ordering without fs/http.
 *
 * Runtime placeholders: the persisted main config keeps `__SECRET__` and
 * `__TUN_FD__` (MihomoController renders them only in memory right before
 * mihomo_start). A whole-config reload therefore cannot hand the persisted text
 * to the kernel as-is:
 *   - `tun.file-descriptor` is an int in the kernel (config/config.go), so an
 *     unrendered `__TUN_FD__` fails the parse and the reload is answered with 400
 *     (hub/route/configs.go updateConfigs parses before it applies anything);
 *   - a candidate without the `tun:` block makes ApplyConfig -> updateTun ->
 *     listener.ReCreateTun close the running TUN, because the new tun config no
 *     longer equals listener.LastTunConf (listener/listener.go).
 * Both are refused here instead, and the kernel-facing candidate is rendered
 * through ReloadOptions.render while the promoted main file keeps the
 * placeholders, so the next start still renders a fresh secret and fd.
 */

export interface ReloadIo {
  writeText(path: string, text: string): void;
  readText(path: string): string;
  removeFile(path: string): void;
  exists(path: string): boolean;
}

export interface ReloadOutcome {
  ok: boolean;
  status: number;
  error: string;
  promoted: boolean;
}

export interface ReloadAttempt {
  ok: boolean;
  status: number;
  error: string;
}

export interface ReloadOptions {
  /**
   * Renders the kernel-facing candidate (placeholders -> runtime values). The
   * promoted main file always keeps the placeholders.
   */
  render?: (text: string) => string;
}

/** File names inside the kernel home directory. */
export const CANDIDATE_FILE: string = 'config.candidate.yaml';
export const PREVIOUS_FILE: string = 'config.previous.yaml';

/** Placeholders MihomoController substitutes in memory; never valid kernel YAML. */
export const SECRET_PLACEHOLDER: string = '__SECRET__';
export const TUN_FD_PLACEHOLDER: string = '__TUN_FD__';

export const UNRENDERED_PLACEHOLDER_ERROR: string =
  '候选配置含未渲染占位符（__SECRET__/__TUN_FD__），热加载需要内核运行信息';
export const MISSING_TUN_SECTION_ERROR: string =
  '候选配置缺少 tun 段，整份替换会关闭 TUN；请改用合并导入';

/** True while the text still carries a placeholder the kernel cannot parse. */
export function hasUnrenderedPlaceholders(text: string): boolean {
  return text.indexOf(SECRET_PLACEHOLDER) >= 0 || text.indexOf(TUN_FD_PLACEHOLDER) >= 0;
}

/** True when the document declares a top-level `tun:` key. */
export function hasTunSection(text: string): boolean {
  const lines: string[] = text.split('\n');
  for (const line of lines) {
    if (/^tun\s*:/.test(line)) {
      return true;
    }
  }
  return false;
}

/**
 * Reads the current main file for the guards. A missing or unreadable file is
 * not an error here: the reload itself decides what happens without a main.
 */
function readMainForGuard(io: ReloadIo, mainPath: string): string {
  try {
    if (!io.exists(mainPath)) {
      return '';
    }
    return io.readText(mainPath);
  } catch (_) {
    return '';
  }
}

function joinPath(dir: string, name: string): string {
  if (dir.endsWith('/')) {
    return `${dir}${name}`;
  }
  return `${dir}/${name}`;
}

/** Strips a UTF-8 BOM and guarantees a trailing newline (YAML parsers are picky). */
export function normalizeConfigText(text: string): string {
  const withoutBom: string = text.startsWith('\uFEFF') ? text.substring(1) : text;
  if (withoutBom === '') {
    return '';
  }
  return withoutBom.endsWith('\n') ? withoutBom : `${withoutBom}\n`;
}

/**
 * Writes the candidate, asks the kernel to reload it, and promotes it on success.
 *
 * @param reload injected PUT /configs call; returns 200/204 on success.
 * @param mainName name of the file a restart loads (typically config.min.yaml).
 * @param options optional renderer for the kernel-facing candidate.
 */
export async function applyConfigText(io: ReloadIo, dir: string, mainName: string, text: string,
  reload: (path: string) => Promise<ReloadAttempt>,
  options?: ReloadOptions): Promise<ReloadOutcome> {
  const normalized: string = normalizeConfigText(text);
  if (normalized.trim() === '') {
    return { ok: false, status: 0, error: '配置为空', promoted: false };
  }
  const candidatePath: string = joinPath(dir, CANDIDATE_FILE);
  const mainPath: string = joinPath(dir, mainName);
  const previousPath: string = joinPath(dir, PREVIOUS_FILE);

  const candidate: string = normalizeConfigText(options?.render ? options.render(normalized) : normalized);
  if (hasUnrenderedPlaceholders(candidate)) {
    return { ok: false, status: 0, error: UNRENDERED_PLACEHOLDER_ERROR, promoted: false };
  }
  const currentMain: string = readMainForGuard(io, mainPath);
  if (currentMain.length > 0 && hasTunSection(currentMain) && !hasTunSection(candidate)) {
    return { ok: false, status: 0, error: MISSING_TUN_SECTION_ERROR, promoted: false };
  }

  io.writeText(candidatePath, candidate);
  let attempt: ReloadAttempt;
  try {
    attempt = await reload(candidatePath);
  } catch (err) {
    attempt = { ok: false, status: 0, error: err instanceof Error ? err.message : String(err) };
  }
  if (!attempt.ok) {
    io.removeFile(candidatePath);
    return { ok: false, status: attempt.status, error: attempt.error, promoted: false };
  }

  try {
    if (io.exists(mainPath)) {
      io.writeText(previousPath, io.readText(mainPath));
    }
    // The persisted file keeps the placeholders: a restart renders them again.
    io.writeText(mainPath, normalized);
    io.removeFile(candidatePath);
  } catch (err) {
    // The kernel already runs the new config; surface the persistence failure so the
    // caller can tell the user a restart would fall back to the previous file.
    return { ok: true, status: attempt.status, error: err instanceof Error ? err.message : String(err),
      promoted: false };
  }
  return { ok: true, status: attempt.status, error: '', promoted: true };
}

/**
 * Restores config.previous.yaml as the main config and reloads it.
 * Returns the reload outcome; the caller keeps both files untouched on failure.
 */
export async function rollbackConfig(io: ReloadIo, dir: string, mainName: string,
  reload: (path: string) => Promise<ReloadAttempt>,
  options?: ReloadOptions): Promise<ReloadOutcome> {
  const mainPath: string = joinPath(dir, mainName);
  const previousPath: string = joinPath(dir, PREVIOUS_FILE);
  const candidatePath: string = joinPath(dir, CANDIDATE_FILE);
  if (!io.exists(previousPath)) {
    return { ok: false, status: 0, error: '没有可回滚的配置备份', promoted: false };
  }
  let text: string;
  try {
    text = io.readText(previousPath);
  } catch (err) {
    return { ok: false, status: 0, error: err instanceof Error ? err.message : String(err), promoted: false };
  }
  if (options?.render) {
    // Rendered path: reload a candidate first and only then replace the main
    // file, so a rejected rollback leaves both files as they were.
    const candidate: string = normalizeConfigText(options.render(normalizeConfigText(text)));
    if (hasUnrenderedPlaceholders(candidate)) {
      return { ok: false, status: 0, error: UNRENDERED_PLACEHOLDER_ERROR, promoted: false };
    }
    io.writeText(candidatePath, candidate);
    let rendered: ReloadAttempt;
    try {
      rendered = await reload(candidatePath);
    } catch (err) {
      rendered = { ok: false, status: 0, error: err instanceof Error ? err.message : String(err) };
    }
    if (!rendered.ok) {
      io.removeFile(candidatePath);
      return { ok: false, status: rendered.status, error: rendered.error, promoted: false };
    }
    try {
      io.writeText(mainPath, normalizeConfigText(text));
      io.removeFile(candidatePath);
    } catch (err) {
      return { ok: true, status: rendered.status, error: err instanceof Error ? err.message : String(err),
        promoted: false };
    }
    return { ok: true, status: rendered.status, error: '', promoted: true };
  }
  if (hasUnrenderedPlaceholders(text)) {
    return { ok: false, status: 0, error: UNRENDERED_PLACEHOLDER_ERROR, promoted: false };
  }
  io.writeText(mainPath, text);
  const attempt: ReloadAttempt = await reload(mainPath);
  if (!attempt.ok) {
    return { ok: false, status: attempt.status, error: attempt.error, promoted: false };
  }
  return { ok: true, status: attempt.status, error: '', promoted: true };
}
