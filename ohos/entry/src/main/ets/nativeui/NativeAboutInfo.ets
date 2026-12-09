import { bundleManager } from '@kit.AbilityKit';

export class NativeAppVersion {
  versionName: string; versionCode: number;
  constructor(name: string, code: number) { this.versionName = name; this.versionCode = code; }
  display(): string { return `${this.versionName} (${this.versionCode})`; }
}
export class NativeAboutInfo {
  static readableLicense(raw: string): string {
    return raw.replace(/\r\n?/g,'\n').trim().split(/\n[ \t]*\n/).map((paragraph: string, index: number) =>
      paragraph.split('\n').map((line: string) => line.trim()).join(index === 0 ? '\n' : ' ')).join('\n\n');
  }
  static async load(): Promise<NativeAppVersion> {
    const info = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    if (typeof info.versionName !== 'string' || info.versionName.length === 0 || info.versionName.length > 128 ||
      !Number.isSafeInteger(info.versionCode) || info.versionCode < 0) throw new Error('invalid_app_version');
    return new NativeAppVersion(info.versionName,info.versionCode);
  }
}
