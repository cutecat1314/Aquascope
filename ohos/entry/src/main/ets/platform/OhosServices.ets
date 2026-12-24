import { common, bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileUri } from '@kit.CoreFileKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { systemShare } from '@kit.ShareKit';
import { scanBarcode, scanCore, detectBarcode } from '@kit.ScanKit';
import { validateImportUrl } from '../mihomo/data/ImportGuard';

export interface ShareOutcome {
  status: string;
  target: string;
}

export class OhosServices {
  private context: common.UIAbilityContext;
  private sharing: boolean = false;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  canLaunchUrl(url: string): boolean {
    if (!validateImportUrl(url, false).ok) {
      return false;
    }
    try {
      return bundleManager.canOpenLink(url);
    } catch (error) {
      return false;
    }
  }

  async launchUrl(url: string): Promise<boolean> {
    const checked = validateImportUrl(url, false);
    if (!checked.ok) {
      return false;
    }
    try {
      await this.context.startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: checked.normalized
      });
      return true;
    } catch (error) {
      return false;
    }
  }

  async scanCode(): Promise<string | null> {
    if (canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
      if (typeof scanBarcode.startScanForResult !== 'function') {
        throw new Error('scan_unavailable');
      }
      try {
        const options: scanBarcode.ScanOptions = {
          scanTypes: [scanCore.ScanType.QR_CODE],
          enableAlbum: true
        };
        const found: scanBarcode.ScanResult =
          await scanBarcode.startScanForResult(this.context, options);
        return found.originalValue;
      } catch (error) {
        const failure = error as BusinessError;
        if (failure.code === 1000500002) {
          return null;
        }
        throw new Error(`${failure.code}: ${failure.message}`);
      }
    }
    throw new Error('scan_unavailable');
  }

  async scanImage(path: string): Promise<string | null> {
    if (canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
      if (typeof detectBarcode.decode !== 'function') {
        throw new Error('scan_unavailable');
      }
      try {
        const options: scanBarcode.ScanOptions = {
          scanTypes: [scanCore.ScanType.QR_CODE],
          enableAlbum: true
        };
        const found: scanBarcode.ScanResult[] = await detectBarcode.decode(
          { uri: fileUri.getUriFromPath(path) }, options);
        return found.length > 0 ? found[0].originalValue : null;
      } catch (error) {
        const failure = error as BusinessError;
        if (failure.code === 1000500002) {
          return null;
        }
        throw new Error(`${failure.code}: ${failure.message}`);
      }
    }
    throw new Error('scan_unavailable');
  }

  async share(text: string | null, title: string, isUrl: boolean,
              paths: string[]): Promise<ShareOutcome> {
    if (!canIUse('SystemCapability.Collaboration.SystemShare')) {
      throw new Error('share_unavailable');
    }
    if (this.sharing) {
      throw new Error('share_already_active: A share panel is already open');
    }
    this.sharing = true;
    let controller: systemShare.ShareController | null = null;
    let finished: boolean = false;
    let onDismiss: () => void = (): void => {};
    const cleanup = (): boolean => {
      if (finished) {
        return false;
      }
      finished = true;
      this.sharing = false;
      controller?.off('dismiss', onDismiss);
      controller?.off('shareCompleted');
      return true;
    };
    try {
      const records: systemShare.SharedRecord[] = [];
      if (text !== null && text.length > 0) {
        records.push({
          utd: isUrl ? 'general.hyperlink' : 'general.plain-text',
          content: text,
          title: title
        });
      }
      for (const path of paths) {
        let type: string = 'general.file';
        const extensionAt: number = path.lastIndexOf('.');
        if (extensionAt > path.lastIndexOf('/')) {
          try {
            type = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(
              path.substring(extensionAt).toLowerCase(), 'general.file') ||
              'general.file';
          } catch (error) {
          }
        }
        records.push({
          utd: type,
          uri: fileUri.getUriFromPath(path),
          title: title
        });
      }
      if (records.length === 0 || records.length > 500) {
        throw new Error('Share between 1 and 500 records');
      }
      const data: systemShare.SharedData = new systemShare.SharedData(records[0]);
      for (let index: number = 1; index < records.length; index++) {
        data.addRecord(records[index]);
      }
      controller = new systemShare.ShareController(data);
      const outcome: Promise<ShareOutcome> = new Promise<ShareOutcome>(
        (resolve, reject) => {
          const finish = (status: string, target: string): void => {
            if (!cleanup()) {
              return;
            }
            resolve({ status: status, target: target });
          };
          onDismiss = (): void => finish('dismissed', '');
          controller!.on('dismiss', onDismiss);
          controller!.on('shareCompleted',
            (info: systemShare.ShareOperationResult) =>
              finish('success', info.targetAbilityInfo.name));
        });
      await controller.show(this.context, {});
      return await outcome;
    } catch (error) {
      if (!cleanup()) {
        return { status: 'failed', target: '' };
      }
      const failure = error as BusinessError;
      throw new Error(`${failure.code ?? 'share_failed'}: ${failure.message ?? ''}`);
    }
  }
}
