import { common } from '@kit.AbilityKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { NativeCore } from '../backend/native/NativeCore';
import { NativeEditorQuery, NativeEditorField, NativeAdvancedCodec } from '../nativeui/NativeAdvancedModels';
import { NativeFormCodec } from '../nativeui/NativeFormCodec';

export class PickedDocument {
  path: string = '';
  name: string = '';
  size: number = 0;
}

class NativeExportQuery {
  id: string = ''; side: string = 'response'; targetPath: string = '';
}

/** Selection export: the native side packs the HAR and the raw bodies. */
class NativeExportZipQuery {
  targetPath: string = '';
  format: string = 'zip';
  recordIds: string[] = [];
}

class NativeExportJobQuery {
  action: string = '';
  jobId: number = 0;
}

class NativeExportJob {
  version: number = 1;
  jobId: number = 0;
  kind: string = '';
  state: string = 'running';
  processed: number = 0;
  total: number = 0;
  progress: number = 0;
  resultPath: string = '';
  error: string = '';
}

const EXPORT_JOB_POLL_MS: number = 150;
const EXPORT_JOB_POLL_LIMIT: number = 2400;

// System document access and private staging, shared by all native file flows.
export class OhosDocuments {
  /** Types the native media branch accepts; kept in step with MediaMime in editor.cpp. */
  private static readonly MEDIA_EXTENSIONS: string[] = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic',
    'mp4', 'm4v', 'webm', 'mov', 'mkv'];
  private static readonly MEDIA_MAX_BYTES: number = 67108864;
  private context: common.UIAbilityContext;
  constructor(context: common.UIAbilityContext) { this.context = context; }

  /** accessSync reports some invalid paths by throwing, so treat any failure as absent. */
  private exists(path: string): boolean {
    try { return fileIo.accessSync(path); } catch (_) { return false; }
  }

  /** Staged export cleanup must never replace the original export error. */
  private removeStaged(path: string): void {
    try { if (this.exists(path)) fileIo.unlinkSync(path); } catch (_) {}
  }

  /** Closing a descriptor in a finally block must not mask the real failure. */
  private closeQuietly(handle: fileIo.File): void {
    try { fileIo.closeSync(handle); } catch (_) {}
  }

  private cleanPicked(files: PickedDocument[]): void {
    if (files.length === 0) return;
    // pickFiles owns one unique session directory containing all selected files.
    const folder = files[0].path.substring(0, files[0].path.lastIndexOf('/'));
    try { fileIo.rmdirSync(folder.substring(0, folder.lastIndexOf('/'))); } catch (_) {}
  }

  /** Remove the session directory of a picked file that was moved elsewhere. */
  private cleanSession(file: PickedDocument): void {
    const folder = file.path.substring(0, file.path.lastIndexOf('/'));
    try { fileIo.rmdirSync(folder); } catch (_) {}
    try { fileIo.rmdirSync(folder.substring(0, folder.lastIndexOf('/'))); } catch (_) {}
  }

  /** Keep only the newest staged previews so the support root cannot grow without bound. */
  private pruneMedia(folder: string, keep: string): void {
    try {
      const names: string[] = fileIo.listFileSync(folder).sort();
      const stale: string[] = names.filter((name: string) => `${folder}/${name}` !== keep);
      for (let index = 0; index < stale.length - 3; index++) {
        try { fileIo.unlinkSync(`${folder}/${stale[index]}`); } catch (_) {}
      }
    } catch (_) {}
  }

  async pickFiles(allowedExtensions: string[], multiple: boolean, storageRoot: string = this.context.filesDir,
                  maximum: number = 100, maximumBytes: number = 0): Promise<PickedDocument[]> {
    let directory: string = '';
    try {
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = multiple ? maximum : 1;
      if (allowedExtensions.length > 0) {
        options.fileSuffixFilters = [allowedExtensions.map(
          (extension: string) => `.${extension}`).join(',')];
      }
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.context);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return [];
      }
      directory = `${storageRoot}/imports/${Date.now()}-${Math.floor(Math.random() * 0x100000000)}`;
      fileIo.mkdirSync(directory, true);
      const files: PickedDocument[] = [];
      for (let index: number = 0; index < uris.length; index++) {
        const originalName: string = new fileUri.FileUri(uris[index]).name;
        const name: string = originalName.replace(/[\\/:*?"<>|]/g, '_');
        if (name.length === 0 || name === '.' || name === '..') {
          throw new Error('Invalid selected file name');
        }
        if (allowedExtensions.length > 0 &&
          !allowedExtensions.some((extension: string) =>
            name.toLowerCase().endsWith(`.${extension.toLowerCase()}`))) {
          throw new Error('Selected file does not match the allowed extensions');
        }
        const folder: string = `${directory}/${index}`;
        fileIo.mkdirSync(folder);
        const document: PickedDocument = new PickedDocument();
        document.path = `${folder}/${name}`;
        document.name = name;
        const source: fileIo.File = fileIo.openSync(uris[index], fileIo.OpenMode.READ_ONLY);
        try {
          if (maximumBytes > 0 && fileIo.statSync(source.fd).size > maximumBytes) {
            throw new Error('selected_file_too_large');
          }
          await fileIo.copyFile(source.fd, document.path);
          document.size = fileIo.statSync(document.path).size;
        } finally {
          this.closeQuietly(source);
        }
        files.push(document);
      }
      return files;
    } catch (error) {
      if (directory.length > 0) {
        try {
          fileIo.rmdirSync(directory);
        } catch (_) {
        }
      }
      throw new Error((error as Error).message ?? 'file_operation_failed');
    }
  }

  // Copy a native private file to a user-selected URI without loading the whole file into ArkTS.
  private async saveNativePath(path: string, name: string): Promise<string | null> {
    try {
      const options = new picker.DocumentSaveOptions(); options.newFileNames = [name];
      const uris = await new picker.DocumentViewPicker(this.context).save(options);
      if (uris.length === 0) return null;
      const source = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const target = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        try {
          const buffer = new ArrayBuffer(65536);
          let count = fileIo.readSync(source.fd, buffer);
          while (count > 0) {
            let written = 0;
            while (written < count) {
              const size = fileIo.writeSync(target.fd, buffer.slice(written, count));
              if (size <= 0) throw new Error('file_write_failed');
              written += size;
            }
            count = fileIo.readSync(source.fd, buffer);
          }
        } finally { this.closeQuietly(target); }
      } finally { this.closeQuietly(source); }
      return uris[0];
    } catch (error) {
      throw new Error((error as Error).message ?? 'file_operation_failed');
    }
  }

  async saveFile(bytes: Uint8Array, fileName: string): Promise<string | null> {
    try {
      const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(this.context);
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0) {
        return null;
      }
      const arrayBuffer: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
      new Uint8Array(arrayBuffer).set(bytes);
      const file = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        let written: number = 0;
        while (written < arrayBuffer.byteLength) {
          const count: number = fileIo.writeSync(file.fd, arrayBuffer.slice(written));
          if (count <= 0) {
            throw new Error('Failed to write file');
          }
          written += count;
        }
      } finally {
        this.closeQuietly(file);
      }
      return uris[0];
    } catch (error) {
      throw new Error((error as Error).message ?? 'file_operation_failed');
    }
  }

  async exportNativeFile(method: string, payload: string): Promise<string | null> {
    try {
      const folder = `${this.context.filesDir}/exports`;
      if (!this.exists(folder)) fileIo.mkdirSync(folder);
      const name = method === 'exportHar' ? 'capture.har' : 'body.bin';
      const query = payload.length > 0 ? JSON.parse(payload) as NativeExportQuery : new NativeExportQuery();
      const path = `${folder}/${Date.now()}-${name}`;
      query.targetPath = path;
      try {
        const result = await NativeCore.invokeAsync(method, JSON.stringify(query));
        if (!result.ok) throw new Error(result.error);
        return await this.saveNativePath(path, name);
      } finally { this.removeStaged(path); }
    } catch (error) {
      throw new Error((error as Error).message ?? 'file_operation_failed');
    }
  }

  /**
   * Selected-record zip export. The native job runs off the dispatch thread,
   * so this polls JobManager through the same exportHar entry point, forwards
   * progress and cancels cooperatively before copying the finished bundle to
   * the user-picked location.
   */
  async exportZip(recordIds: string[], progress: (ratio: number) => void,
                  cancelled: () => boolean): Promise<string | null> {
    if (recordIds.length === 0) return null;
    const folder = `${this.context.filesDir}/exports`;
    if (!this.exists(folder)) {
      try {
        fileIo.mkdirSync(folder);
      } catch (error) {
        throw new Error((error as Error).message ?? 'file_operation_failed');
      }
    }
    const name = 'capture.zip';
    const path = `${folder}/${Date.now()}-${name}`;
    let jobId: number = 0;
    let settled: boolean = false;
    try {
      const query = new NativeExportZipQuery();
      query.targetPath = path;
      query.recordIds = recordIds;
      const started = await NativeCore.invokeAsync('exportHar', JSON.stringify(query));
      if (!started.ok) throw new Error(started.error);
      jobId = (JSON.parse(started.output) as NativeExportJob).jobId;
      if (!Number.isSafeInteger(jobId) || jobId <= 0) throw new Error('invalid_argument');
      for (let attempt: number = 0; attempt < EXPORT_JOB_POLL_LIMIT; attempt++) {
        if (cancelled()) await this.exportJobAction('cancel', jobId);
        const status = await NativeCore.invokeAsync('exportHar',
          JSON.stringify(this.exportJobQuery('status', jobId)));
        if (!status.ok) throw new Error(status.error);
        const snapshot = JSON.parse(status.output) as NativeExportJob;
        progress(snapshot.progress);
        if (snapshot.state === 'completed') {
          settled = true;
          return await this.saveNativePath(path, name);
        }
        if (snapshot.state === 'cancelled') { settled = true; return null; }
        if (snapshot.state === 'failed') {
          settled = true;
          throw new Error(snapshot.error.length > 0 ? snapshot.error : 'export_unavailable');
        }
        await new Promise<void>((resolve: () => void) => { setTimeout(resolve, EXPORT_JOB_POLL_MS); });
      }
      throw new Error('busy');
    } catch (error) {
      throw new Error((error as Error).message ?? 'file_operation_failed');
    } finally {
      if (jobId > 0) {
        if (!settled) await this.exportJobAction('cancel', jobId);
        await this.exportJobAction('release', jobId);
      }
      this.removeStaged(path);
    }
  }

  private exportJobQuery(action: string, jobId: number): NativeExportJobQuery {
    const query = new NativeExportJobQuery();
    query.action = action;
    query.jobId = jobId;
    return query;
  }

  private async exportJobAction(action: string, jobId: number): Promise<void> {
    try {
      await NativeCore.invokeAsync('exportHar', JSON.stringify(this.exportJobQuery(action, jobId)));
    } catch (_) {}
  }

  async certificateFile(payload: string): Promise<string | null> {
    const query = JSON.parse(payload) as NativeEditorQuery;
    const root = this.context.getApplicationContext().filesDir;
    if (query.feature !== 'certificates') throw new Error('invalid_certificate_query');
    if (query.action !== 'export_ca') throw new Error('invalid_certificate_action');
    const name = 'aquascope-ca.crt';
    const path = `${root}/exports/${Date.now()}-${Math.floor(Math.random() * 0x100000000)}-${name}`;
    query.target = path;
    try {
      const result = await NativeCore.invokeAsync('editor', JSON.stringify(query));
      if (!result.ok) throw new Error(result.error);
      return await this.saveNativePath(path, name) === null ? null : result.output;
    } finally { this.removeStaged(path); }
  }

  async configurationFile(payload: string): Promise<string | null> {
    const query = JSON.parse(payload) as NativeEditorQuery;
    if (!NativeFormCodec.fileFeature(query.feature) || !['import','export'].includes(query.action)) throw new Error('invalid_configuration_action');
    if (query.action === 'import') {
      const files = await this.pickFiles(['json','cnf'],false,this.context.getApplicationContext().filesDir,1,524288);
      if (files.length === 0) return null;
      try {
        if (files[0].size > 524288) throw new Error('configuration_file_too_large');
        let document: string = '';
        try {
          document = fileIo.readTextSync(files[0].path);
        } catch (error) {
          throw new Error((error as Error).message ?? 'file_operation_failed');
        }
        // Parse before invoking the production editor; malformed files cannot mutate settings.
        JSON.parse(document);
        const field = new NativeEditorField(); field.id = NativeFormCodec.isRule(query.feature) ? 'rule' : 'document'; field.value = document;
        query.fields = [field];
        const result = await NativeCore.invokeAsync('editor',JSON.stringify(query));
        if (!result.ok) throw new Error(result.error);
        return result.output;
      } finally {
        this.cleanPicked(files);
      }
    }
    const result = await NativeCore.invokeAsync('editor',JSON.stringify(query));
    if (!result.ok) throw new Error(result.error);
    const state = NativeAdvancedCodec.parse(result.output,query.feature);
    const destination = await this.saveFile(new util.TextEncoder().encodeInto(state.output),`aquascope-${query.feature}.json`);
    if (destination === null) return null;
    state.output = ''; return JSON.stringify(state);
  }

  /**
   * Stage a picked image or video under the support root and let the native
   * editor validate it. The staged file stays readable so ArkUI can preview it.
   */
  async mediaFile(payload: string): Promise<string | null> {
    const query = JSON.parse(payload) as NativeEditorQuery;
    if (query.feature !== 'media' || query.action !== 'pick') throw new Error('invalid_media_action');
    const root = this.context.getApplicationContext().filesDir;
    const files = await this.pickFiles(OhosDocuments.MEDIA_EXTENSIONS, false, root, 1, OhosDocuments.MEDIA_MAX_BYTES);
    if (files.length === 0) return null;
    const folder = `${root}/media`;
    try {
      if (!this.exists(folder)) fileIo.mkdirSync(folder, true);
      const path = `${folder}/${Date.now()}-${files[0].name}`;
      fileIo.renameSync(files[0].path, path);
      this.pruneMedia(folder, path);
      const field = new NativeEditorField(); field.id = 'path'; field.value = path;
      query.fields = [field];
      const result = await NativeCore.invokeAsync('editor', JSON.stringify(query));
      if (!result.ok) throw new Error(result.error);
      return result.output;
    } catch (error) {
      throw new Error((error as Error).message ?? 'file_operation_failed');
    } finally {
      this.cleanSession(files[0]);
    }
  }

  async historyFile(payload: string): Promise<string | null> {
    const query = JSON.parse(payload) as NativeEditorQuery;
    if (query.feature !== 'history') throw new Error('invalid_history_action');
    const root = this.context.getApplicationContext().filesDir;
    if (query.action === 'history_import') {
      const files = await this.pickFiles(['har','json'],false,root,1,67108864);
      if (files.length === 0) return null;
      try {
        query.target = files[0].path;
        const result = await NativeCore.invokeAsync('editor',JSON.stringify(query));
        if (!result.ok) throw new Error(result.error);
        return result.output;
      } finally {
        this.cleanPicked(files);
      }
    }
    if (query.action !== 'history_export') throw new Error('invalid_history_action');
    const path = `${root}/exports/history-${Date.now()}-${Math.floor(Math.random()*0x100000000)}.har`;
    query.target = path;
    try {
      const result = await NativeCore.invokeAsync('editor',JSON.stringify(query));
      if (!result.ok) throw new Error(result.error);
      return await this.saveNativePath(path, 'aquascope-history.har') === null ? null : result.output;
    } finally { this.removeStaged(path); }
  }

}
