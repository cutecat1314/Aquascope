/**
 * Controller secret storage.
 *
 * Primary: the HarmonyOS Asset Store (`@kit.AssetStoreKit`), which keeps the
 * credential in the OS-managed keystore instead of app preferences. The old
 * plain-preferences value is migrated on first read and then deleted, so
 * upgrades keep working.
 *
 * Fallback: if the keystore is unavailable (older devices, simulator, or a
 * transient OS error), the secret stays in `mihomo` preferences exactly as
 * before. The VPN never refuses to start because the keystore rejected a
 * request, and no secret is ever logged by either path.
 */

import { asset } from '@kit.AssetStoreKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export const SECRET_PREFS_NAME = 'mihomo';
export const SECRET_PREFS_KEY = 'mihomo.controller.secret';
export const SECRET_ALIAS = 'aquascope.controller.secret';
export const SECRET_MIN_LENGTH = 32;

/** ASCII-only encoding: the secret alphabet is [A-Za-z0-9]; no util dependency. */
function bytesOf(text: string): Uint8Array {
  const bytes = new Uint8Array(text.length);
  for (let i = 0; i < text.length; i++) {
    bytes[i] = text.charCodeAt(i) & 0xff;
  }
  return bytes;
}

function textOf(value: asset.Value | undefined): string {
  if (value instanceof Uint8Array) {
    let text = '';
    for (let i = 0; i < value.length; i++) {
      text += String.fromCharCode(value[i]);
    }
    return text;
  }
  return '';
}

interface SecretBackend {
  load(): Promise<string>;
  save(value: string): Promise<void>;
  clear(): Promise<void>;
}

class AssetSecretBackend implements SecretBackend {
  async load(): Promise<string> {
    const query: Map<asset.Tag, asset.Value> = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, bytesOf(SECRET_ALIAS));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const rows: Array<asset.AssetMap> = await asset.query(query);
      if (rows.length === 0) {
        return '';
      }
      return textOf(rows[0].get(asset.Tag.SECRET));
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  async save(value: string): Promise<void> {
    await this.clear();
    const attrs: Map<asset.Tag, asset.Value> = new Map<asset.Tag, asset.Value>();
    attrs.set(asset.Tag.ALIAS, bytesOf(SECRET_ALIAS));
    attrs.set(asset.Tag.SECRET, bytesOf(value));
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    try {
      await asset.add(attrs);
    } catch (err) {
      throw err instanceof Error ? err : new Error(String(err));
    }
  }

  async clear(): Promise<void> {
    const query: Map<asset.Tag, asset.Value> = new Map<asset.Tag, asset.Value>();
    query.set(asset.Tag.ALIAS, bytesOf(SECRET_ALIAS));
    try {
      await asset.remove(query);
    } catch (err) {
      // Not found is fine: `save` calls clear first and remove is best effort.
    }
  }
}

async function readPref(context: common.Context): Promise<string> {
  try {
    const store = await preferences.getPreferences(context, SECRET_PREFS_NAME);
    return (await store.get(SECRET_PREFS_KEY, '') as string);
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

async function clearPref(context: common.Context): Promise<void> {
  try {
    const store = await preferences.getPreferences(context, SECRET_PREFS_NAME);
    const stored = await store.get(SECRET_PREFS_KEY, '') as string;
    if (stored.length > 0) {
      await store.delete(SECRET_PREFS_KEY);
      await store.flush();
    }
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

/** Returns the persisted secret or '' when none exists yet; migrates legacy preferences. */
export async function loadStoredSecret(context: common.Context): Promise<string> {
  const backend = new AssetSecretBackend();
  try {
    const fromAsset = await backend.load();
    if (fromAsset.length > 0) {
      return fromAsset;
    }
  } catch (err) {
    const reason = err instanceof Error ? err.message : JSON.stringify(err);
    console.warn(`mihomo secret: asset store unavailable (${reason}); using preferences fallback`);
  }
  const fromPref = await readPref(context);
  if (fromPref.length === 0) {
    return '';
  }
  try {
    await backend.save(fromPref);
    await clearPref(context);
    console.info('mihomo secret: migrated preferences value into Asset Store');
  } catch (err) {
    const reason = err instanceof Error ? err.message : JSON.stringify(err);
    console.warn(`mihomo secret: asset migration failed (${reason}); keeping preferences fallback`);
  }
  return fromPref;
}

/** Persists a (usually freshly generated) secret, preferring the Asset Store. */
export async function persistSecret(context: common.Context, value: string): Promise<void> {
  const backend = new AssetSecretBackend();
  try {
    await backend.save(value);
    await clearPref(context);
    return;
  } catch (err) {
    const reason = err instanceof Error ? err.message : JSON.stringify(err);
    console.warn(`mihomo secret: asset save failed (${reason}); using preferences fallback`);
  }
  try {
    const store = await preferences.getPreferences(context, SECRET_PREFS_NAME);
    await store.put(SECRET_PREFS_KEY, value);
    await store.flush();
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

/** Removes the secret from both stores; used by an explicit reset flow. */
export async function clearStoredSecret(context: common.Context): Promise<void> {
  try {
    await new AssetSecretBackend().clear();
  } catch (err) {
    const reason = err instanceof Error ? err.message : JSON.stringify(err);
    console.warn(`mihomo secret: asset clear failed (${reason})`);
  }
  await clearPref(context);
}
