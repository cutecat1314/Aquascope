/**
 * Reads a text asset from resources/rawfile.
 *
 * readRawFileText is used instead of a hardcoded string so the shipped YAML is the
 * same file the host check uses (core/config/config.min.yaml), which keeps the
 * device and host configurations from drifting apart.
 */
import common from '@ohos.app.ability.common';
import util from '@ohos.util';
import fs from '@ohos.file.fs';

export interface KernelConfigTemplate {
  text: string;
  source: string;
}

/** Only a missing saved template permits the packaged first-run default. */
export async function loadKernelConfig(context: common.Context): Promise<KernelConfigTemplate> {
  try {
    const path: string = `${context.filesDir}/mihomo/config.min.yaml`;
    if (fs.accessSync(path)) {
      const text: string = fs.readTextSync(path);
      if (text.trim().length === 0) {
        throw new Error('saved mihomo config is empty');
      }
      if (!text.includes('__SECRET__') || !text.includes('__TUN_FD__')) {
        throw new Error('saved mihomo config lacks runtime placeholders');
      }
      return { text: text, source: 'persisted' };
    }
    return { text: await readRawFileText(context, 'config.min.yaml'), source: 'rawfile' };
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}

export async function readRawFileText(context: common.Context, name: string): Promise<string> {
  try {
    const rawFile: Uint8Array = await context.resourceManager.getRawFileContent(name);
    const decoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(rawFile);
  } catch (err) {
    throw err instanceof Error ? err : new Error(String(err));
  }
}
