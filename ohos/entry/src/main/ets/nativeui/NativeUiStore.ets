import { NativeDetailQuery, NativeDetailMeta } from './NativeDetailModels';
import { NativeAdvancedCodec } from './NativeAdvancedModels';
import { NativeUiPalette } from './NativeUiPalette';
import { NativeCertificateCodec } from './NativeCertificateModels';
import { NativeEditorQuery } from './NativeAdvancedModels';
import { NativeFormCodec } from './NativeFormCodec';
import { NativeCore, NativeDispatchResult, NativeCommandPush } from '../backend/native/NativeCore';
import { NativeUiPorts, NativeCaptureConfig, NativePlatformCommand, NativePlatformReceipt } from '../platform/NativeUiPorts';
import { NativeTrafficFormat } from './NativeTrafficFormat';

export class NativeRawRequest {
  id: string = '';
  method: string = '';
  host: string = '';
  path: string = '';
  url: string = '';
  status: number = 0;
  reason: string = '';
  protocol: string = '';
  time: string = '';
  type: string = '';
  bytes: number = 0;
  duration: string = '';
  color: string = '';
}

@Observed
export class NativeTrafficItem extends NativeRawRequest {
  /** Request-actions panels toggle this instead of opening the detail page. */
  selected: boolean = false;
  private searchIndexCache: string = '';
  private searchIndexReady: boolean = false;
  private metadataCache: string = '';
  private metadataReady: boolean = false;

  constructor(raw: NativeRawRequest) {
    super();
    this.id = raw.id;
    this.update(raw);
  }

  /** Avoid observable row writes when a 500 ms snapshot only changed totals. */
  sameSummary(raw: NativeRawRequest): boolean {
    return this.id === raw.id && this.method === raw.method && this.host === raw.host &&
      this.path === raw.path && this.url === raw.url && this.status === raw.status &&
      this.reason === raw.reason && this.protocol === (raw.protocol ?? '') &&
      this.time === raw.time && this.type === raw.type && this.bytes === raw.bytes &&
      this.duration === raw.duration && this.color === (raw.color ?? '');
  }

  update(raw: NativeRawRequest): void {
    this.method = raw.method;
    this.host = raw.host;
    this.path = raw.path;
    this.url = raw.url;
    this.status = raw.status;
    this.reason = raw.reason;
    this.protocol = raw.protocol ?? '';
    this.time = raw.time;
    this.type = raw.type;
    this.bytes = raw.bytes;
    this.duration = raw.duration; this.color = raw.color ?? '';
    this.searchIndexReady = false;
    this.metadataReady = false;
  }

  /** Flatten and lowercase once per changed row, not once per search keystroke. */
  searchIndex(): string {
    if (!this.searchIndexReady) {
      this.searchIndexCache =
        `${this.method} ${this.host} ${this.path} ${this.url} ${this.status} ${this.reason} ${this.type} ${this.protocol}`.toLowerCase();
      this.searchIndexReady = true;
    }
    return this.searchIndexCache;
  }

  metadataText(): string {
    if (!this.metadataReady) {
      const size: string = this.bytes >= 1024 ? `${(this.bytes / 1024).toFixed(1)} KB` : `${this.bytes} B`;
      this.metadataCache = [NativeTrafficFormat.time(this.time), this.protocol || this.type, size, this.duration]
        .filter((part: string) => part.length > 0).join(' · ');
      this.metadataReady = true;
    }
    return this.metadataCache;
  }
}

class NativePresentation {
  theme: string = 'system'; locale: string = ''; accent: string = '#FF4A6CF7'; bottomNavigation: boolean = true; pausedCount: number = 0;
}
class NativeRoute {
  screen: string = ''; feature: string = ''; detailId: string = ''; tool: string = ''; seedId: string = ''; target: string = '';
}
class NativeSnapshot {
  platformCommand: NativePlatformCommand | undefined = undefined;
  presentation: NativePresentation | undefined = undefined;
  version: number = 1;
  ready: boolean = false;
  fallback: boolean = false;
  running: boolean = false;
  busy: boolean = false;
  port: number = 9099;
  total: number = 0;
  confirmClear: boolean = true;
  error: string = '';
  items: NativeRawRequest[] = [];
}

/** Native-only UI store. No Flutter channel remains. */
export class NativeUiStore {
  private static platform: NativeUiPorts | null = null;
  private static capturePending: boolean = false;
  private static platformCommand: number = 0;
  private static platformBusy: boolean = false;
  static bindPlatform(ports: NativeUiPorts | null): void { NativeUiStore.platform = ports; }
  // AppStorage notifies every linked component on set(), even for an equal
  // value. A 500 ms snapshot usually repeats almost all UI state, so an
  // unguarded set would rebuild each screen twice a second while idle.
  private static writeBool(key: string, value: boolean): void {
    if (AppStorage.get<boolean>(key) !== value) AppStorage.set<boolean>(key, value);
  }
  private static writeNumber(key: string, value: number): void {
    if (AppStorage.get<number>(key) !== value) AppStorage.set<number>(key, value);
  }
  private static writeString(key: string, value: string): void {
    if (AppStorage.get<string>(key) !== value) AppStorage.set<string>(key, value);
  }
  private static stack: NativeRoute[] = [];
  private static rows: Map<string, NativeTrafficItem> = new Map();
  /** Inputs of the last derived palette; contrast search is skipped when they repeat. */
  private static paletteAccent: string = '';
  private static paletteDark: boolean = false;
  private static paletteApplied: boolean = false;
  private static generation: number = 0;
  private static navigating: boolean = false;
  private static uiContext: UIContext | null = null;
  private static timer: number = -1;
  private static foreground: boolean = true;
  private static supportRoot: string = '';
  private static selection: Set<string> = new Set<string>();
  private static exportCancelRequested: boolean = false;

  static initialize(): void {
    NativeUiStore.paletteApplied = false;
    AppStorage.setOrCreate<boolean>('nativeUiReady', false);
    AppStorage.setOrCreate<boolean>('nativeUiHome', false);
    AppStorage.setOrCreate<boolean>('nativeUiFallback', false);
    AppStorage.setOrCreate<boolean>('nativeUiManual', false);
    AppStorage.setOrCreate<boolean>('nativeUiRunning', false);
    AppStorage.setOrCreate<boolean>('nativeUiBusy', false);
    AppStorage.setOrCreate<boolean>('nativeUiConfirmClear', true);
    AppStorage.setOrCreate<number>('nativeUiPort', 9099);
    AppStorage.setOrCreate<number>('nativeUiTotal', 0);
    AppStorage.setOrCreate<string>('nativeUiError', '');
    AppStorage.setOrCreate<NativeTrafficItem[]>('nativeUiItems', []);
    AppStorage.setOrCreate<string>('nativeUiScreen', 'capture');
    AppStorage.setOrCreate<string>('nativeUiDetailId', '');
    AppStorage.setOrCreate<string>('nativeUiTool', 'json');
    AppStorage.setOrCreate<string>('nativeUiFeature', 'http');
    AppStorage.setOrCreate<string>('nativeUiFeatureOrigin', 'tools');
    AppStorage.setOrCreate<string>('nativeUiSeedId', '');
    AppStorage.setOrCreate<string>('nativeUiSeedTarget', '');
    AppStorage.setOrCreate<string>('nativeUiAppearance', '');
    AppStorage.setOrCreate<string>('nativeUiAccent', '#FF4A6CF7');
    AppStorage.setOrCreate<string>('nativeUiConfiguredAccent', '#FF4A6CF7');
    AppStorage.setOrCreate<string>('nativeUiAction', '#FF4A6CF7');
    AppStorage.setOrCreate<string>('nativeUiOnAction', '#FFFFFFFF');
    AppStorage.setOrCreate<boolean>('nativeUiDarkSurface', false);
    AppStorage.setOrCreate<string>('nativeUiTint', '#1A4A6CF7');
    AppStorage.setOrCreate<number>('nativeUiPausedCount', 0);
    AppStorage.setOrCreate<boolean>('nativeUiBottomNavigation', true);
    AppStorage.setOrCreate<boolean>('nativeUiEditorDirty', false);
    AppStorage.setOrCreate<number>('nativeUiDiscardRequested', 0);
    AppStorage.setOrCreate<number>('nativeUiSelectionCount', 0);
    AppStorage.setOrCreate<boolean>('nativeUiExporting', false);
    AppStorage.setOrCreate<number>('nativeUiExportProgress', 0);
  }

  static start(supportRoot: string): void {
    NativeUiStore.stopTimer();
    NativeUiStore.supportRoot = supportRoot;
    NativeUiStore.initialize();
    NativeUiStore.rows.clear();
    NativeUiStore.stack = [];
    NativeUiStore.selection.clear();
    AppStorage.set<number>('nativeUiSelectionCount', 0);
    AppStorage.set<boolean>('nativeUiExporting', false);
    AppStorage.set<number>('nativeUiExportProgress', 0);
    NativeUiStore.exportCancelRequested = false;
    NativeUiStore.platformCommand = 0; NativeUiStore.platformBusy = false;
    NativeUiStore.capturePending = false;
    if (!NativeCore.initialize(supportRoot)) {
      const failure = NativeCore.invoke('getSnapshot', '').error;
      AppStorage.set<string>('nativeUiError', failure.length > 0 ? failure : 'native_not_ready');
      AppStorage.set<boolean>('nativeUiReady', false);
      return;
    }
    if (NativeUiStore.platform !== null) NativeCore.invoke('bindPlatform', 'true');
    NativeCore.setCommandListener((command: NativeCommandPush): void => {
      NativeUiStore.handlePlatformCommand(command.id, command.enabled);
    });
    NativeUiStore.refresh();
    NativeUiStore.syncMcpBackground();
    NativeUiStore.startPolling();
  }

  static onForeground(): void {
    const changed: boolean = !NativeUiStore.foreground;
    NativeUiStore.foreground = true;
    if (!NativeCore.available()) return;
    if (changed) {
      NativeUiStore.stopTimer();
      NativeUiStore.refresh();
      // Retry a failed hold when the user returns, not on every background
      // timer tick; in particular, do not immediately undo a system cancellation.
      NativeUiStore.syncMcpBackground();
    }
    NativeUiStore.startPolling();
  }

  static onBackground(): void {
    const changed: boolean = NativeUiStore.foreground;
    NativeUiStore.foreground = false;
    if (changed) NativeUiStore.stopTimer();
    NativeUiStore.startPolling();
  }

  /** Retry native initialization after a transient file/service failure. */
  static retryStart(): void {
    if (NativeUiStore.supportRoot.length > 0) NativeUiStore.start(NativeUiStore.supportRoot);
  }

  static stop(): void {
    NativeUiStore.stopTimer();
    NativeUiStore.generation++;
    NativeUiStore.navigating = false;
    NativeCore.setCommandListener(null);
    if (NativeUiStore.mcpBackgroundState) {
      NativeUiStore.mcpBackgroundState = false;
      NativeUiStore.platform?.onMcpRunningChanged?.(false);
    }
    NativeCore.shutdown();
    NativeUiStore.rows.clear();
    NativeUiStore.stack = [];
    AppStorage.set<boolean>('nativeUiReady', false);
    AppStorage.set<boolean>('nativeUiHome', false);
    AppStorage.set<NativeTrafficItem[]>('nativeUiItems', []);
  }

  static dispose(): void {
    NativeUiStore.stop();
  }

  private static startPolling(): void {
    if (!NativeCore.available() || NativeUiStore.timer >= 0) return;
    // getSnapshot also drains MCP platform commands, so background polling
    // must slow down rather than stop and leave native requests unanswered.
    const interval: number = NativeUiStore.foreground ? 500 : 2000;
    NativeUiStore.timer = setInterval(() => NativeUiStore.refresh(), interval);
  }

  private static stopTimer(): void {
    if (NativeUiStore.timer >= 0) {
      clearInterval(NativeUiStore.timer);
      NativeUiStore.timer = -1;
    }
  }

  private static refresh(): void {
    const generation: number = NativeUiStore.generation;
    const result: NativeDispatchResult = NativeCore.invoke('getSnapshot', '');
    if (generation !== NativeUiStore.generation) return;
    if (!result.ok) {
      AppStorage.set<string>('nativeUiError', result.error);
      return;
    }
    if (result.output.length === 0) return;
    try {
      const state: NativeSnapshot = NativeUiStore.parseSnapshot(result.output);
      NativeUiStore.applySnapshot(state);
      if (state.platformCommand !== undefined) {
        NativeUiStore.handlePlatformCommand(state.platformCommand.id,
          state.platformCommand.enabled);
      }
    } catch (error) {
      AppStorage.set<string>('nativeUiError', (error as Error).message);
    }
  }

  static apply(payload: string): void {
    NativeUiStore.applySnapshot(NativeUiStore.parseSnapshot(payload));
  }

  private static parseSnapshot(payload: string): NativeSnapshot {
    if (typeof payload !== 'string' || payload.length > 4 * 1024 * 1024) throw new Error('Invalid UI payload');
    return JSON.parse(payload) as NativeSnapshot;
  }

  private static applySnapshot(state: NativeSnapshot): void {
    if (state.version !== 1 || !Array.isArray(state.items) || state.items.length > 200 ||
      typeof state.ready !== 'boolean' || typeof state.fallback !== 'boolean' ||
      typeof state.running !== 'boolean' || typeof state.busy !== 'boolean' ||
      typeof state.confirmClear !== 'boolean' || typeof state.error !== 'string' || state.error.length > 8192 ||
      !Number.isInteger(state.port) || state.port < 1 || state.port > 65535 ||
      !Number.isInteger(state.total) || state.total < state.items.length) throw new Error('Invalid UI state');
    const ids: Set<string> = new Set();
    for (const row of state.items) {
      if (row === null || typeof row.id !== 'string' || row.id.length === 0 || row.id.length > 128 || ids.has(row.id) ||
        typeof row.method !== 'string' || row.method.length > 32 || typeof row.host !== 'string' || row.host.length > 8192 ||
        typeof row.path !== 'string' || row.path.length > 8192 || typeof row.url !== 'string' || row.url.length > 8192 ||
        typeof row.time !== 'string' || row.time.length > 64 || typeof row.type !== 'string' || row.type.length > 128 ||
        typeof row.duration !== 'string' || row.duration.length > 128 ||
        (row.protocol !== undefined && (typeof row.protocol !== 'string' || row.protocol.length > 128)) ||
        (row.color !== undefined && (typeof row.color !== 'string' || (row.color.length > 0 && !/^#[0-9a-fA-F]{8}$/.test(row.color)))) ||
        typeof row.reason !== 'string' || row.reason.length > 8192 ||
        !Number.isFinite(row.bytes) || row.bytes < 0 || !Number.isInteger(row.status) || row.status < -999 || row.status > 999) {
        throw new Error('Invalid traffic summary');
      }
      ids.add(row.id);
    }
    const appearance = state.presentation;
    if (appearance !== undefined) {
      if (!['system','light','dark'].includes(appearance.theme) || typeof appearance.locale !== 'string' || appearance.locale.length > 35 ||
        !/^#[0-9a-fA-F]{8}$/.test(appearance.accent) || typeof appearance.bottomNavigation !== 'boolean') throw new Error('Invalid appearance');
      if (!Number.isSafeInteger(appearance.pausedCount) || appearance.pausedCount < 0) throw new Error('Invalid breakpoint count');
      NativeUiStore.writeString('nativeUiAppearance', JSON.stringify(appearance));
      NativeUiStore.writeNumber('nativeUiPausedCount', appearance.pausedCount);
      NativeUiStore.writeString('nativeUiConfiguredAccent', appearance.accent);
      NativeUiStore.updatePalette();
      NativeUiStore.writeBool('nativeUiBottomNavigation', appearance.bottomNavigation);
    }
    const items: NativeTrafficItem[] = [];
    const next: Map<string, NativeTrafficItem> = new Map();
    const previousItems: NativeTrafficItem[] = AppStorage.get<NativeTrafficItem[]>('nativeUiItems') ?? [];
    let itemsChanged: boolean = previousItems.length !== state.items.length;
    for (const row of state.items) {
      let item = NativeUiStore.rows.get(row.id);
      if (item === undefined) {
        item = new NativeTrafficItem(row);
        itemsChanged = true;
      } else if (!item.sameSummary(row)) {
        item.update(row);
        itemsChanged = true;
      }
      next.set(row.id, item);
      items.push(item);
    }
    if (!itemsChanged) {
      for (let index: number = 0; index < items.length; index++) {
        if (previousItems[index]?.id !== items[index].id) { itemsChanged = true; break; }
      }
    }
    NativeUiStore.rows = next;
    if (NativeUiStore.selection.size > 0) {
      let pruned: boolean = false;
      NativeUiStore.selection.forEach((id: string) => {
        if (!next.has(id)) { NativeUiStore.selection.delete(id); pruned = true; }
      });
      if (pruned) AppStorage.set<number>('nativeUiSelectionCount', NativeUiStore.selection.size);
    }
    // Unchanged rows must not trigger filtering and a full LazyForEach reload
    // on every 500 ms snapshot while a request is streaming or idle.
    if (itemsChanged) AppStorage.set<NativeTrafficItem[]>('nativeUiItems', items);
    NativeUiStore.writeBool('nativeUiRunning', state.running);
    NativeUiStore.writeBool('nativeUiBusy', state.busy || NativeUiStore.capturePending);
    NativeUiStore.writeBool('nativeUiConfirmClear', state.confirmClear);
    NativeUiStore.writeNumber('nativeUiPort', state.port);
    NativeUiStore.writeNumber('nativeUiTotal', state.total);
    NativeUiStore.writeString('nativeUiError', state.error);
    NativeUiStore.writeBool('nativeUiFallback', state.fallback);
    NativeUiStore.writeBool('nativeUiReady', state.ready);
    NativeUiStore.writeBool('nativeUiHome',
      state.ready && !state.fallback && AppStorage.get<boolean>('nativeUiManual') !== true);
  }

  static showAllFeatures(): void { NativeUiStore.openFeature('features'); }
  /** Request scoped panels keep the selected request so actions stay in context. */
  static seedRequest(id: string): void {
    if (typeof id !== 'string' || id.length === 0 || id.length > 128) throw new Error('invalid_request_id');
    AppStorage.set<string>('nativeUiSeedId', id);
  }

  /** Toggle one record in the zip export selection and keep it as the context row. */
  static toggleSelection(id: string): void {
    if (typeof id !== 'string' || id.length === 0 || id.length > 128) throw new Error('invalid_request_id');
    const remove: boolean = NativeUiStore.selection.has(id);
    if (remove) NativeUiStore.selection.delete(id); else NativeUiStore.selection.add(id);
    const item = NativeUiStore.rows.get(id);
    if (item !== undefined) item.selected = !remove;
    AppStorage.set<number>('nativeUiSelectionCount', NativeUiStore.selection.size);
    NativeUiStore.seedRequest(id);
  }

  static clearSelection(): void {
    NativeUiStore.selection.forEach((id: string) => {
      const item = NativeUiStore.rows.get(id);
      if (item !== undefined) item.selected = false;
    });
    NativeUiStore.selection.clear();
    AppStorage.set<number>('nativeUiSelectionCount', 0);
  }

  static selectedIds(): string[] {
    const ids: string[] = [];
    NativeUiStore.selection.forEach((id: string) => ids.push(id));
    return ids;
  }

  /** Preselect the request that opened the actions panel so zip export is one tap. */
  static selectSeedIfEmpty(): void {
    if (NativeUiStore.selection.size > 0) return;
    const seed: string = AppStorage.get<string>('nativeUiSeedId') ?? '';
    if (seed.length === 0 || !NativeUiStore.rows.has(seed)) return;
    NativeUiStore.toggleSelection(seed);
  }

  static cancelExportZip(): void { NativeUiStore.exportCancelRequested = true; }

  /** Export the selected records as one zip bundle (HAR plus raw bodies). */
  static async exportZip(ids: string[]): Promise<boolean> {
    const platform = NativeUiStore.platform;
    if (platform === null || platform.exportZip === undefined) throw new Error('export_unavailable');
    if (ids.length === 0) throw new Error('invalid_request_id');
    if (AppStorage.get<boolean>('nativeUiExporting') === true) throw new Error('busy');
    NativeUiStore.exportCancelRequested = false;
    AppStorage.set<boolean>('nativeUiExporting', true);
    AppStorage.set<number>('nativeUiExportProgress', 0);
    try {
      const saved = await platform.exportZip(ids, (ratio: number): void => {
        AppStorage.set<number>('nativeUiExportProgress', Math.max(0, Math.min(1, ratio)));
      }, (): boolean => NativeUiStore.exportCancelRequested);
      if (saved === null) {
        NativeUiStore.notify($r('app.string.native_cancelled'));
        return false;
      }
      NativeUiStore.clearSelection();
      NativeUiStore.notify($r('app.string.native_saved'));
      return true;
    } finally {
      AppStorage.set<boolean>('nativeUiExporting', false);
      AppStorage.set<number>('nativeUiExportProgress', 0);
      NativeUiStore.exportCancelRequested = false;
    }
  }
  /** Store the current request in the native favorite list. */
  static async addFavorite(requestId: string): Promise<boolean> {
    if (typeof requestId !== 'string' || requestId.length === 0 || requestId.length > 128) throw new Error('invalid_request_id');
    const query = new NativeEditorQuery('favorites', 'add_favorite');
    query.requestId = requestId;
    NativeAdvancedCodec.parse(await NativeUiStore.invoke('editor', JSON.stringify(query)), 'favorites');
    NativeUiStore.notify($r('app.string.native_favorite_added'));
    return true;
  }
  static setSurfaceColor(color: number): void {
    AppStorage.set<boolean>('nativeUiDarkSurface', NativeUiPalette.isDark(color));
    NativeUiStore.updatePalette();
  }
  private static updatePalette(): void {
    const saved: string = AppStorage.get<string>('nativeUiConfiguredAccent') ?? '#FF4A6CF7';
    const dark: boolean = AppStorage.get<boolean>('nativeUiDarkSurface') ?? false;
    if (NativeUiStore.paletteApplied && saved === NativeUiStore.paletteAccent && dark === NativeUiStore.paletteDark) return;
    const accent: string = NativeUiPalette.accent(saved, dark);
    // Filled actions use the same contrast-checked display accent in both
    // themes; the saved preference itself is never rewritten.
    const action: string = accent;
    NativeUiStore.paletteAccent = saved;
    NativeUiStore.paletteDark = dark;
    NativeUiStore.paletteApplied = true;
    NativeUiStore.writeString('nativeUiAccent', accent);
    NativeUiStore.writeString('nativeUiTint', '#1A' + accent.substring(3));
    NativeUiStore.writeString('nativeUiAction', action);
    NativeUiStore.writeString('nativeUiOnAction', NativeUiPalette.onAction(action));
  }
  private static push(): void {
    const route = new NativeRoute();
    route.screen = AppStorage.get<string>('nativeUiScreen') ?? 'capture';
    route.feature = AppStorage.get<string>('nativeUiFeature') ?? '';
    route.detailId = AppStorage.get<string>('nativeUiDetailId') ?? '';
    route.tool = AppStorage.get<string>('nativeUiTool') ?? '';
    route.seedId = AppStorage.get<string>('nativeUiSeedId') ?? '';
    route.target = AppStorage.get<string>('nativeUiSeedTarget') ?? '';
    NativeUiStore.stack.push(route);
  }
  static navigate(screen: string): void {
    if (!['capture', 'config', 'tools', 'requests'].includes(screen)) throw new Error('invalid_section');
    if (AppStorage.get<string>('nativeUiScreen') === 'detail') NativeUiStore.perform('releaseDetail');
    NativeUiStore.perform('releaseLibrary');
    NativeUiStore.stack = [];
    AppStorage.set<string>('nativeUiScreen', screen);
  }
  /** Bottom tab switches reset the route stack instead of pushing a route. */
  static switchTab(tab: string): void {
    if (tab !== 'settings') { NativeUiStore.navigate(tab); return; }
    if (AppStorage.get<string>('nativeUiScreen') === 'detail') NativeUiStore.perform('releaseDetail');
    NativeUiStore.perform('releaseLibrary');
    NativeUiStore.stack = [];
    AppStorage.set<string>('nativeUiFeatureOrigin', AppStorage.get<string>('nativeUiScreen') ?? 'capture');
    AppStorage.set<boolean>('nativeUiEditorDirty', false);
    AppStorage.set<string>('nativeUiFeature', 'settings');
    AppStorage.set<string>('nativeUiScreen', 'advanced');
  }
  static openDetails(id: string): void {
    if (typeof id !== 'string' || id.length === 0 || id.length > 128) throw new Error('invalid_request_id');
    NativeUiStore.push();
    AppStorage.set<string>('nativeUiDetailId', id);
    AppStorage.set<string>('nativeUiScreen', 'detail');
  }
  static openTool(tool: string): void {
    if (!['json', 'url', 'base64', 'hex', 'hash', 'time'].includes(tool)) throw new Error('unknown_tool_operation');
    NativeUiStore.push();
    AppStorage.set<string>('nativeUiTool', tool);
    AppStorage.set<string>('nativeUiScreen', 'tool');
  }
  /** Opens the native configuration page (library, rule switches, hosts, environment). */
  static openNativeConfig(): void {
    NativeUiStore.push();
    AppStorage.set<string>('nativeUiScreen', 'nativeConfig');
  }
  static openFeature(feature: string, requestId: string = '', target: string = ''): void {
    if (!NativeAdvancedCodec.features.includes(feature)) throw new Error('unknown_native_feature');
    NativeUiStore.push();
    AppStorage.set<string>('nativeUiFeatureOrigin', AppStorage.get<string>('nativeUiScreen') ?? 'capture');
    AppStorage.set<string>('nativeUiSeedId', requestId);
    AppStorage.set<string>('nativeUiSeedTarget', target);
    AppStorage.set<boolean>('nativeUiEditorDirty', false);
    AppStorage.set<string>('nativeUiFeature', feature);
    AppStorage.set<string>('nativeUiScreen', 'advanced');
  }
  static leaveAdvanced(): void {
    NativeUiStore.perform('releaseAdvanced', AppStorage.get<string>('nativeUiFeature') ?? '');
    AppStorage.set<boolean>('nativeUiEditorDirty', false);
    NativeUiStore.pop();
  }
  static pop(): void {
    const route = NativeUiStore.stack.pop();
    if (AppStorage.get<string>('nativeUiScreen') === 'detail') NativeUiStore.perform('releaseDetail');
    if (route === undefined) { NativeUiStore.navigate('capture'); return; }
    if (['capture','config','tools','requests'].includes(route.screen)) NativeUiStore.perform('releaseLibrary');
    AppStorage.set<string>('nativeUiScreen', route.screen);
    AppStorage.set<string>('nativeUiDetailId', route.detailId);
    AppStorage.set<string>('nativeUiTool', route.tool);
    AppStorage.set<string>('nativeUiSeedId', route.seedId);
    AppStorage.set<string>('nativeUiSeedTarget', route.target);
    AppStorage.set<string>('nativeUiFeature', route.feature);
  }
  static backNative(): boolean {
    const screen = AppStorage.get<string>('nativeUiScreen');
    if (screen === 'advanced') {
      const feature = AppStorage.get<string>('nativeUiFeature');
      if (feature === 'features' || feature === 'settings') { NativeUiStore.leaveAdvanced(); return true; }
      AppStorage.set<number>('nativeUiDiscardRequested', (AppStorage.get<number>('nativeUiDiscardRequested') ?? 0) + 1);
      return true;
    }
    if (screen !== 'capture') { NativeUiStore.pop(); return true; }
    return false;
  }

  static returnHome(): boolean {
    if (AppStorage.get<boolean>('nativeUiFallback') === true) return false;
    AppStorage.set<boolean>('nativeUiManual', false);
    AppStorage.set<boolean>('nativeUiHome', AppStorage.get<boolean>('nativeUiReady') === true);
    return true;
  }

  static async invoke(method: string, args: Object | null = null): Promise<Object | null> {
    if (!NativeCore.available()) throw new Error('native_not_ready');
    const generation = NativeUiStore.generation;
    const payload: string = NativeUiStore.encodePayload(method, args);
    const platform = NativeUiStore.platform;
    if (method === 'editor') {
      const query = JSON.parse(payload) as NativeEditorQuery;
      if (query.feature === 'history' && ['history_import','history_export'].includes(query.action)) {
        if (platform === null || platform.historyFile === undefined) throw new Error('history_file_service_unavailable');
        const result = await platform.historyFile(payload);
        if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
        return result;
      }
      if (query.feature === 'certificates' && NativeCertificateCodec.fileActions.includes(query.action)) {
        if (platform === null || platform.certificateFile === undefined) throw new Error('certificate_file_service_unavailable');
        const result = await platform.certificateFile(payload);
        if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
        return result;
      }
      if (query.feature === 'media' && query.action === 'pick') {
        if (platform === null || platform.mediaFile === undefined) throw new Error('media_file_service_unavailable');
        const result = await platform.mediaFile(payload);
        if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
        return result;
      }
      if (NativeFormCodec.fileFeature(query.feature) && ['import','export'].includes(query.action)) {
        if (platform === null || platform.configurationFile === undefined) throw new Error('configuration_file_service_unavailable');
        const result = await platform.configurationFile(payload);
        if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
        return result;
      }
    }
    if (platform !== null && method === 'copyText') return await platform.copyText(payload);
    if (platform !== null && method === 'openUrl' && platform.openUrl !== undefined) return await platform.openUrl(payload);
    if (platform !== null && method === 'copyUrl') {
      const query = new NativeDetailQuery(); query.id = payload;
      const result = await NativeCore.invokeAsync('getDetail', JSON.stringify(query));
      if (!result.ok) throw new Error(result.error);
      if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
      const detail = JSON.parse(result.output) as NativeDetailMeta;
      return await platform.copyText(detail.url);
    }
    if (platform !== null && method === 'saveNativeImage') return await platform.saveImage(args as Uint8Array);
    if (platform !== null && (method === 'exportBody' || method === 'exportHar')) return (await platform.exportFile(method, payload)) !== null;
    const result: NativeDispatchResult = await NativeCore.invokeAsync(method, payload);
    if (generation !== NativeUiStore.generation) throw new Error('operation_cancelled');
    if (!result.ok) throw new Error(result.error.length > 0 ? result.error : 'native_ui_failed');
    if (platform !== null && method === 'setCapture') {
      NativeUiStore.capturePending = true;
      try {
        if (payload === 'true') {
          const config = await NativeCore.invokeAsync('getConfig', '');
          if (!config.ok) throw new Error(config.error);
          const native = JSON.parse(config.output) as NativeCaptureConfig;
          if (!await platform.startCapture(native.vpn)) throw new Error('vpn_start_failed');
        } else if (!await platform.stopCapture()) throw new Error('vpn_stop_failed');
        NativeUiStore.reportPlatform(0, '', payload === 'true');
      } catch (error) {
        await NativeCore.invokeAsync('setCapture', 'false');
        NativeUiStore.reportPlatform(0, (error as Error).message);
        throw new Error((error as Error).message);
      } finally { NativeUiStore.capturePending = false; }
    }
    if (result.output.length === 0) return null;
    if (['setCapture', 'clear', 'copyText', 'copyUrl', 'releaseDetail', 'releaseLibrary', 'releaseAdvanced'].includes(method)) {
      const value = JSON.parse(result.output) as Object;
      if (typeof value !== 'boolean') throw new Error('invalid_boolean_result');
      return value;
    }
    // Codecs validate serialized native DTOs and expect the JSON string intact.
    return result.output;
  }
  private static mcpBackgroundState: boolean = false;

  static syncMcpBackground(force: boolean = false): void {
    if (NativeUiStore.platform === null ||
      NativeUiStore.platform.onMcpRunningChanged === undefined) return;
    const result: NativeDispatchResult = NativeCore.invoke('editor',
      JSON.stringify(new NativeEditorQuery('mcp', 'get')));
    if (!result.ok || result.output.length === 0) return;
    try {
      const state = JSON.parse(result.output) as Record<string, Object>;
      const running: boolean = state['connected'] === true;
      if (!force && running === NativeUiStore.mcpBackgroundState) return;
      NativeUiStore.mcpBackgroundState = running;
      NativeUiStore.platform.onMcpRunningChanged(running);
    } catch (error) {
      // Keep the previous hold; the next refresh retries the read.
    }
  }

  /** The system cancelled the shared task; all owner holds were cleared. */
  static clearMcpBackgroundHold(): void {
    NativeUiStore.mcpBackgroundState = false;
  }

  /** Reflect the last confirmed platform hold after a failed operation. */
  static mcpBackgroundOperationFailed(held: boolean): void {
    NativeUiStore.mcpBackgroundState = held;
  }

  static notifyMcpChanged(running: boolean): void {
    if (running === NativeUiStore.mcpBackgroundState) return;
    NativeUiStore.mcpBackgroundState = running;
    NativeUiStore.platform?.onMcpRunningChanged?.(running);
  }

  static handlePlatformCommand(id: number, enabled: boolean): void {
    if (!Number.isInteger(id) || id <= NativeUiStore.platformCommand ||
      NativeUiStore.platformBusy || NativeUiStore.platform === null) return;
    NativeUiStore.platformBusy = true;
    NativeUiStore.platformCommand = id;
    NativeUiStore.invoke('setCapture', enabled).then(() => {
      NativeUiStore.reportPlatform(id, '', enabled);
    }).catch((error: Error) => {
      NativeUiStore.reportPlatform(id, error.message);
    }).finally(() => { NativeUiStore.platformBusy = false; });
  }

  static reportPlatform(id: number, error: string, running?: boolean): void {
    if (NativeUiStore.platform === null || !NativeCore.available()) return;
    const receipt = new NativePlatformReceipt();
    receipt.id = id;
    // A command that completed without error reports its own terminal state.
    // Reading the platform here instead can still observe the value from
    // before the command, because the system VPN state file is refreshed
    // after the start/stop call resolves. That stale read made every stop
    // report "vpn_state_mismatch" (review.md, R7). Failures keep the
    // observed state so the real platform error stays visible.
    receipt.running = running !== undefined ? running : NativeUiStore.platform.running();
    receipt.error = error;
    NativeCore.invoke('platformState', JSON.stringify(receipt));
  }

  private static encodePayload(method: string, args: Object | null): string {
    if (method === 'setCapture') {
      return args !== null && args.toString() === 'true' ? 'true' : 'false';
    }
    if (args === null) return '';
    if (typeof args === 'string') return args;
    return JSON.stringify(args);
  }

  /** Bound by the root page so native feedback can use the live UI context. */
  static bindContext(context: UIContext): void { NativeUiStore.uiContext = context; }

  private static notify(message: ResourceStr): void {
    try {
      // The device's AceTheme has no toast_pattern (`AceTheme ... not contains
      // toast_pattern!`), so the system toast pattern supplies neither a
      // background nor a readable text color and only its shadow is visible.
      // Supply the app's own light/dark palette instead of depending on the
      // missing theme resource.
      NativeUiStore.uiContext?.getPromptAction().showToast({
        message: message,
        duration: 1500,
        backgroundColor: $r('app.color.native_surface'),
        textColor: $r('app.color.native_text')
      });
    } catch (_) {
      // The window can already be gone while a late callback arrives.
    }
  }

  static perform(method: string, args: Object | null = null): void {
    const generation: number = NativeUiStore.generation;
    const navigation: boolean = method === 'openRequest' || method === 'openSection' || method === 'openFeature';
    if (navigation && NativeUiStore.navigating) return;
    if (navigation) NativeUiStore.navigating = true;
    if (method === 'setCapture') AppStorage.set<boolean>('nativeUiBusy', true);
    NativeUiStore.invoke(method, args).then(() => {
      if (generation === NativeUiStore.generation && (method === 'copyText' || method === 'copyUrl')) {
        NativeUiStore.notify($r('app.string.native_copied'));
      }
    }).catch((error: Error) => {
      if (generation === NativeUiStore.generation) AppStorage.set<string>('nativeUiError', error.message);
    }).finally(() => {
      if (generation === NativeUiStore.generation && navigation) NativeUiStore.navigating = false;
      if (generation === NativeUiStore.generation && method === 'setCapture') AppStorage.set<boolean>('nativeUiBusy', false);
    });
  }
}
