/**
 * System share panel for an exported MITM capture (task book P3 #5 / T3.6).
 *
 * The private export is always written first (`MitmApi.exportRecord`), so the
 * fallback path is exactly the file the page already shows. Handing that file
 * to the system share panel is an additive step: success, user cancel and an
 * unavailable panel each leave the private export in place and report what
 * happened.
 *
 * The panel takes a sandbox file URI instead of the JSON text, so a full
 * export (record + two 512 KiB bodies) never hits the ShareKit IPC size limit.
 */
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import fileUri from '@ohos.file.fileuri';
import { MitmExportResult, MitmRecord, exportFileName, exportRecord } from './MitmApi';

/** The user completed a share through the system panel. */
export const MITM_SHARE_SHARED: string = 'shared';
/** The user closed the system panel without sharing. */
export const MITM_SHARE_CANCELLED: string = 'cancelled';
/** ShareKit could not be used (or the export itself failed). */
export const MITM_SHARE_UNAVAILABLE: string = 'unavailable';
export const MITM_SHARE_VIA_SYSTEM: string = 'system';
export const MITM_SHARE_VIA_PRIVATE: string = 'private';

/**
 * Panel seam. `show` resolves with MITM_SHARE_SHARED or MITM_SHARE_CANCELLED
 * once the panel closes, and rejects when the panel cannot be opened.
 */
export interface MitmSharePanel {
  show(context: common.Context, path: string, title: string): Promise<string>;
}

/** A class, not an interface: ArkTS rejects untyped object-literal construction. */
export class MitmShareResult {
  ok: boolean = false;
  outcome: string = '';
  via: string = '';
  path: string = '';
  message: string = '';
}

/**
 * ShareKit adapter. `general.file` is `utd.UniformDataType.FILE`; the file URI
 * is produced from the private export path by `fileUri.getUriFromPath`.
 */
export class SystemSharePanel implements MitmSharePanel {
  show(context: common.Context, path: string, title: string): Promise<string> {
    if (!canIUse('SystemCapability.Collaboration.SystemShare')) {
      return Promise.reject(new Error('SystemCapability.Collaboration.SystemShare unavailable'));
    }
    return new Promise<string>((resolve: (value: string) => void,
      reject: (reason: Error) => void) => {
      let settled: boolean = false;
      let controller: systemShare.ShareController | null = null;
      const onShared = (result: systemShare.ShareOperationResult): void => {
        finish(MITM_SHARE_SHARED);
      };
      const onDismiss = (): void => {
        finish(MITM_SHARE_CANCELLED);
      };
      const cleanup = (): void => {
        if (controller === null) {
          return;
        }
        try {
          controller.off('shareCompleted', onShared);
        } catch (_) {
          // unregistering a listener on a closed panel is best effort
        }
        try {
          controller.off('dismiss', onDismiss);
        } catch (_) {
          // same as above
        }
      };
      const finish = (outcome: string): void => {
        if (settled) {
          return;
        }
        settled = true;
        cleanup();
        resolve(outcome);
      };
      try {
        const record: systemShare.SharedRecord = {
          utd: 'general.file',
          uri: fileUri.getUriFromPath(path),
          title: title
        };
        controller = new systemShare.ShareController(new systemShare.SharedData(record));
        controller.on('shareCompleted', onShared);
        controller.on('dismiss', onDismiss);
        controller.show(context as common.UIAbilityContext, {
          previewMode: systemShare.SharePreviewMode.DEFAULT,
          selectionMode: systemShare.SelectionMode.SINGLE
        }).catch((err: Error) => {
          if (settled) {
            return;
          }
          settled = true;
          cleanup();
          reject(err);
        });
      } catch (err) {
        if (!settled) {
          settled = true;
          cleanup();
          reject(err as Error);
        }
      }
    });
  }
}

/**
 * Shares an already written export. Never throws: success, cancel, panel
 * failure and export failure all return a result whose `message` names the
 * private export path.
 */
export async function shareExportedRecordWith(panel: MitmSharePanel, context: common.Context,
  exported: MitmExportResult, title: string): Promise<MitmShareResult> {
  const result = new MitmShareResult();
  result.path = exported.path;
  if (!exported.ok) {
    result.outcome = MITM_SHARE_UNAVAILABLE;
    result.via = MITM_SHARE_VIA_PRIVATE;
    result.message = exported.error;
    return result;
  }
  try {
    const outcome: string = await panel.show(context, exported.path, title);
    if (outcome === MITM_SHARE_SHARED) {
      result.ok = true;
      result.outcome = MITM_SHARE_SHARED;
      result.via = MITM_SHARE_VIA_SYSTEM;
      result.message = `已分享；导出文件保留在 ${exported.path}`;
      return result;
    }
    result.outcome = MITM_SHARE_CANCELLED;
    result.via = MITM_SHARE_VIA_SYSTEM;
    result.message = `已取消分享；导出文件保存在 ${exported.path}`;
    return result;
  } catch (err) {
    result.outcome = MITM_SHARE_UNAVAILABLE;
    result.via = MITM_SHARE_VIA_PRIVATE;
    result.message = `系统分享不可用，已导出到 ${exported.path}（${(err as Error).message}）`;
    return result;
  }
}

/** Exports then opens the system share panel; export failure still reports the error. */
export async function shareRecord(context: common.Context, filesDir: string,
  record: MitmRecord): Promise<MitmShareResult> {
  const exported: MitmExportResult = exportRecord(filesDir, record);
  return shareExportedRecordWith(new SystemSharePanel(), context, exported, exportFileName(record));
}
