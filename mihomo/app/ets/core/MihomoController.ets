/**
 * Controller endpoint port and OS Asset-Store-backed controller secret helpers.
 *
 * The controller secret lives in the OS Asset Store (preferences only as a
 * migration/fallback path), never in the YAML on disk. A fresh 32-character
 * secret is generated on first launch with the system CSPRNG (cryptoFramework
 * Random, @since 10, inside the API 20 floor).
 */
import common from '@ohos.app.ability.common';
import cryptoFramework from '@ohos.security.cryptoFramework';
import { SuppressWarnings, SuppressWarningsType } from '@kit.BasicServicesKit';
import { loadStoredSecret, persistSecret } from './SecretStore';

const SECRET_LENGTH = 32;
const CONTROLLER_PORT = 9090;
const SECRET_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

/** Maps CSPRNG bytes onto the URL/header-safe alphabet; pure so the host test pins it. */
export function mapSecretBytes(bytes: number[]): string {
  let text = '';
  for (let i = 0; i < bytes.length && text.length < SECRET_LENGTH; i++) {
    text += SECRET_ALPHABET.charAt(bytes[i] % SECRET_ALPHABET.length);
  }
  return text;
}

@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })
function generateSecret(): string {
  try {
    if (canIUse('SystemCapability.Security.CryptoFramework.Rand')) {
      const random = cryptoFramework.createRandom();
      const blob = random.generateRandomSync(SECRET_LENGTH);
      const mapped = mapSecretBytes(Array.from(blob.data));
      if (mapped.length >= SECRET_LENGTH) {
        return mapped;
      }
    } else {
      console.warn('mihomo secret: crypto random unavailable, falling back to Math.random');
    }
  } catch (_) {
    console.warn('mihomo secret: crypto random unavailable, falling back to Math.random');
  }
  let fallback = '';
  for (let i = 0; i < SECRET_LENGTH; i++) {
    fallback += SECRET_ALPHABET.charAt(Math.floor(Math.random() * SECRET_ALPHABET.length));
  }
  return fallback;
}

export async function loadControllerSecret(context: common.Context): Promise<string> {
  const stored = await loadStoredSecret(context);
  if (stored.length >= SECRET_LENGTH) {
    return stored;
  }
  const generated = generateSecret();
  await persistSecret(context, generated);
  return generated;
}

export const CONTROLLER_ENDPOINT_PORT = CONTROLLER_PORT;
