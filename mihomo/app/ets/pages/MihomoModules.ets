/**
 * Module packages page (P4 plugin packages, management half).
 *
 * Import a Surge module by HTTPS URL or by pasting its text, validate it, store
 * it under `<filesDir>/mihomo/modules/`, then enable/disable, update (re-fetch the
 * same source) or delete it.
 *
 * Every change also re-syncs the `[Rule]` lines of the enabled modules into the
 * kernel configuration (ModuleRuleApply.ets): the kernel parses the candidate file
 * and only then does it become `config.min.yaml`, so a module the kernel rejects
 * never reaches the file a restart loads. Execution of `[Script]` declarations and
 * MITM hosts stays blocked (see docs/P4-SCRIPT-ENGINE-20261217.md §9 and the P3
 * MITM note); this page never pretends a module is rewriting traffic.
 */
import { common } from '@kit.AbilityKit';
import { MihomoApi } from '../data/MihomoApi';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager } from '../core/CoreManager';
import { fetchSubscriptionText } from '../data/Subscription';
import { parseModuleText, shortSourceHash, sourceChanged, validateModuleSource } from '../data/ModulePackage';
import { fetchModuleScripts } from '../data/ModuleScripts';
import { DeviceArgumentIo, DeviceModuleIo } from '../data/ModuleFiles';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import {
  ArgumentField,
  argumentStorePath,
  buildArgumentFields,
  collectArgumentValues,
  loadArgumentValues,
  saveArgumentValues,
  validateArgumentFields,
  validateArgumentMap
} from '../data/ModuleArguments';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import { ReloadAttempt } from '../config/ConfigReload';
import { HotReload, loadHotReload } from '../config/HotReload';
import { ModuleRuleApplyResult, applyModuleRules, describeModuleRuleApply } from '../data/ModuleRuleApply';
import { collectLegacySources, DeviceLegacyRuleIo, LegacyReport } from '../data/LegacyRules';
import {
  ModuleRow,
  StoredModule,
  buildModuleRows,
  loadModule,
  loadModules,
  moduleDir,
  removeModule,
  saveModule,
  setModuleEnabled,
  setModulePinned
} from '../data/ModuleStore';

@Entry
@Component
struct MihomoModulesPage {
  @State status: string = '就绪';
  @State ruleNote: string = '';
  @State ruleDetail: string = '';
  @State modules: ModuleRow[] = [];
  @State url: string = '';
  @State pasted: string = '';
  @State busy: boolean = false;
  @State argumentModuleId: string = '';
  @State argumentModuleName: string = '';
  @State argumentFields: ArgumentField[] = [];
  @State argumentNote: string = '';
  private filesDir: string = '';
  private io: DeviceModuleIo = new DeviceModuleIo();
  private argumentIo: DeviceArgumentIo = new DeviceArgumentIo();
  private api: MihomoApi | null = null;
  private ruleBusy: boolean = false;

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      this.status = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    this.filesDir = ctx.filesDir;
    this.reload();
  }

  private dir(): string {
    return moduleDir(this.filesDir);
  }

  private reload(): void {
    try {
      const records: StoredModule[] = loadModules(this.io, this.dir());
      this.modules = buildModuleRows(records);
      this.status = `已载入 ${this.modules.length} 个模块`;
    } catch (err) {
      this.status = `读取失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private store(raw: string, source: string, replaceId: string): StoredModule | null {
    const parsed = parseModuleText(raw);
    if (!parsed.ok) {
      this.status = `校验失败：${parsed.error}`;
      return null;
    }
    // Updates keep the user's pin unless the new text declares one; imports honor `#!pin=true`.
    const previous: StoredModule | null = replaceId.length > 0 ? loadModule(this.io, this.dir(), replaceId) : null;
    const pinned: boolean = parsed.declaredPin || (previous !== null && previous.pinned);
    const saved = saveModule(this.io, this.dir(), raw, source, true, Date.now(), pinned);
    if (!saved.ok) {
      this.status = `校验失败：${saved.error}`;
      return null;
    }
    if (replaceId.length > 0 && saved.module !== null && saved.module.id !== replaceId) {
      removeModule(this.io, this.dir(), replaceId);
    }
    this.reload();
    this.status = `已保存：${saved.module === null ? '' : saved.module.meta.name}`;
    void this.applyRules();
    return saved.module;
  }

  /**
   * Re-syncs the module `[Rule]`, `[DNS]` and `[Host]` sections of `config.min.yaml` and asks
   * the kernel to reload it. Without a running kernel the reload cannot be
   * validated, so nothing is written: the note says so and the button below
   * re-runs this once the VPN is up.
   */
  private async applyRules(): Promise<void> {
    if (this.ruleBusy) {
      return;
    }
    this.ruleBusy = true;
    this.ruleNote = '正在同步模块配置…';
    this.ruleDetail = '';
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        this.ruleNote = '页面上下文不可用（页面可能已销毁）';
        return;
      }
      if (this.api === null) {
        const secret = await loadControllerSecret(ctx);
        this.api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
      }
      const api: MihomoApi = this.api;
      const hot: HotReload = await loadHotReload(ctx);
      const uiCtx = ctx as common.UIAbilityContext;
      const reload = async (path: string): Promise<ReloadAttempt> => {
        if (CoreManager.getInstance().isInitialized()) {
          const err = await CoreManager.getInstance().reloadConfigFile(uiCtx, path);
          return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
        }
        const res = await api.reloadConfig(path);
        return { ok: res.ok, status: res.status, error: res.error };
      };
      const legacy: LegacyReport = collectLegacySources(new DeviceLegacyRuleIo(), this.filesDir);
      const result: ModuleRuleApplyResult = await applyModuleRules(this.io, this.dir(),
        new DeviceReloadIo(), kernelHomeDir(this.filesDir), MAIN_CONFIG_FILE, reload,
        hot.ok ? hot.options : undefined, legacy.ok ? legacy.sources : null);
      this.ruleNote = describeModuleRuleApply(result);
      if (!result.ok && !hot.ok) {
        // The guards refused the candidate; the runtime reason is the useful one.
        this.ruleNote = `${hot.reason}；重启 VPN 后再同步（模块规则、DNS 与 Host 也会在启动时合并）`;
      }
      const skipped: string[] = result.skipped.slice();
      if (result.dnsSkipped !== undefined) {
        for (let i = 0; i < result.dnsSkipped.length; i++) {
          skipped.push(result.dnsSkipped[i]);
        }
      }
      this.ruleDetail = skipped.length > 0 ? skipped.slice(0, 3).join('；') : '';
    } catch (err) {
      this.ruleNote = `模块配置同步异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.ruleBusy = false;
    }
  }

  private async attachScripts(module: StoredModule, source: string): Promise<void> {
    const parsed = parseModuleText(module.raw);
    const warn = parsed.warnings.length > 0 ? `；注意：${parsed.warnings.join('；')}` : '';
    if (!parsed.ok || parsed.scripts.length === 0) {
      if (warn.length > 0) {
        this.status = `已保存：${module.meta.name}${warn}`;
      }
      return;
    }
    this.status = `下载脚本 ${parsed.scripts.length} 个…`;
    const result = await fetchModuleScripts(parsed, source, this.filesDir, module.id);
    const suffix = result.errors.length > 0 ? `；失败：${result.errors.join('; ')}` : '';
    this.status = `已保存：${module.meta.name}；脚本 ${result.stored}/${parsed.scripts.length}${suffix}${warn}`;
  }

  private async importFromUrl(): Promise<void> {
    if (this.busy) {
      return;
    }
    const error = validateModuleSource(this.url);
    if (error.length > 0) {
      this.status = error;
      return;
    }
    this.busy = true;
    this.status = '下载中…';
    try {
      const fetched = await fetchSubscriptionText(this.url.trim());
      if (!fetched.ok || fetched.text === undefined) {
        this.status = `下载失败：${fetched.error}`;
        return;
      }
      const module = this.store(fetched.text, this.url.trim(), '');
      if (module !== null) {
        await this.attachScripts(module, this.url.trim());
      }
    } catch (err) {
      this.status = `导入异常：${err instanceof Error ? err.message : String(err)}`;
    } finally {
      this.busy = false;
    }
  }

  private async importPasted(): Promise<void> {
    if (this.pasted.trim().length === 0) {
      this.status = '粘贴内容为空';
      return;
    }
    const module = this.store(this.pasted, 'pasted', '');
    if (module !== null) {
      await this.attachScripts(module, '');
    }
  }

  private async update(row: ModuleRow): Promise<void> {
    if (row.pinned) {
      this.status = `已固定版本：${row.name}；先关闭「固定」再更新`;
      return;
    }
    if (row.source.startsWith('https://')) {
      const error = validateModuleSource(row.source);
      if (error.length > 0) {
        this.status = error;
        return;
      }
      this.busy = true;
      this.status = `更新 ${row.name}…`;
      try {
        const fetched = await fetchSubscriptionText(row.source);
        if (!fetched.ok || fetched.text === undefined) {
          this.status = `更新失败：${fetched.error}`;
          return;
        }
        const parsed = parseModuleText(fetched.text);
        let note: string = '';
        if (parsed.ok && sourceChanged(row.sourceHash, parsed.declaredSource)) {
          note = `；来源地址已变更（模块声明 #!source=${parsed.declaredSource}，与记录的下载地址不同）`;
        }
        const module = this.store(fetched.text, row.source, row.id);
        if (module !== null) {
          await this.attachScripts(module, row.source);
          if (note.length > 0) {
            this.status += note;
          }
        }
      } finally {
        this.busy = false;
      }
      return;
    }
    this.status = '该模块是粘贴导入，需重新粘贴文本';
  }

  private toggle(row: ModuleRow, enabled: boolean): void {
    const ok = setModuleEnabled(this.io, this.dir(), row.id, enabled);
    this.status = ok ? `${row.name} 已${enabled ? '启用' : '停用'}` : '模块不存在';
    this.reload();
    if (ok) {
      void this.applyRules();
    }
  }

  /** Pins or unpins one module; a pinned module refuses online updates. */
  private setPinned(row: ModuleRow, pinned: boolean): void {
    let ok: boolean = false;
    try {
      ok = setModulePinned(this.io, this.dir(), row.id, pinned);
    } catch (err) {
      this.status = `固定失败：${err instanceof Error ? err.message : String(err)}`;
      return;
    }
    this.reload();
    this.status = ok ? `${row.name} 已${pinned ? '固定版本（在线更新将被拒绝）' : '取消固定'}` : '模块不存在';
  }

  private remove(row: ModuleRow): void {
    removeModule(this.io, this.dir(), row.id);
    if (this.argumentModuleId === row.id) {
      this.closeArguments();
    }
    this.reload();
    this.status = `已删除 ${row.name}`;
    void this.applyRules();
  }

  /** Opens the `[Argument]` form for one module, seeded with stored values or defaults. */
  private openArguments(row: ModuleRow): void {
    const record: StoredModule | null = loadModule(this.io, this.dir(), row.id);
    if (record === null) {
      this.status = '模块不存在';
      return;
    }
    const parsed = parseModuleText(record.raw);
    if (!parsed.ok || parsed.arguments.length === 0) {
      this.status = `${row.name} 没有声明 [Argument]`;
      return;
    }
    const stored = loadArgumentValues(this.argumentIo, argumentStorePath(this.filesDir, row.id));
    this.argumentModuleId = row.id;
    this.argumentModuleName = row.name;
    this.argumentFields = buildArgumentFields(parsed.arguments, stored);
    this.argumentNote = '';
  }

  private setArgumentValue(index: number, value: string): void {
    if (index < 0 || index >= this.argumentFields.length) {
      return;
    }
    const next: ArgumentField[] = this.argumentFields.slice();
    const field: ArgumentField = next[index];
    next[index] = { arg: field.arg, value: value, hint: '' };
    this.argumentFields = next;
  }

  private saveArguments(): void {
    if (this.argumentModuleId.length === 0) {
      return;
    }
    const errors: string[] = validateArgumentFields(this.argumentFields);
    if (errors.length > 0) {
      this.argumentNote = `未保存：${errors.join('；')}`;
      return;
    }
    const values: Record<string, string> = collectArgumentValues(this.argumentFields);
    const reason: string = validateArgumentMap(values);
    if (reason.length > 0) {
      this.argumentNote = `未保存：${reason}`;
      return;
    }
    try {
      saveArgumentValues(this.argumentIo, argumentStorePath(this.filesDir, this.argumentModuleId), values);
      this.argumentNote = `已保存 ${Object.keys(values).length} 个参数；下次 MITM 代理 / 隧道启动时生效`;
    } catch (err) {
      this.argumentNote = `保存失败：${err instanceof Error ? err.message : String(err)}`;
    }
  }

  private closeArguments(): void {
    this.argumentModuleId = '';
    this.argumentModuleName = '';
    this.argumentFields = [];
    this.argumentNote = '';
  }

  @Builder
  moduleRow(row: ModuleRow) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(row.name).fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(row.version).fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
        if (row.pinned) {
          Text('已固定').fontSize(10).fontColor($r('app.color.native_warning'))
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .borderRadius(8).backgroundColor($r('app.color.native_track'))
        }
        Toggle({ type: ToggleType.Switch, isOn: row.enabled })
          .selectedColor($r('app.color.native_primary'))
          .onChange((isOn: boolean) => { this.toggle(row, isOn); })
      }.width('100%').alignItems(VerticalAlign.Center)
      Text(`${row.detail}${row.author.length > 0 ? ' · ' + row.author : ''}`)
        .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted'))
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`${row.source}${row.sourceHash.length > 0 ? ' · ' + shortSourceHash(row.sourceHash) : ''}`)
        .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 8 }) {
        this.smallChip('更新', () => { void this.update(row); })
        if (row.arguments > 0) {
          this.smallChip('参数', () => this.openArguments(row))
        }
        Row({ space: 6 }) {
          Text('固定').fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          Toggle({ type: ToggleType.Switch, isOn: row.pinned })
            .selectedColor($r('app.color.native_primary'))
            .onChange((isOn: boolean) => { this.setPinned(row, isOn); })
        }
        Blank()
        Button('删除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_error'))
          .height(30).padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.native_track'))
          .onClick(() => this.confirmRemove(row))
      }.width('100%').alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(16)
    .borderRadius(16)
    .backgroundColor($r('app.color.native_surface'))
    .border({ width: 1, color: $r('app.color.native_border') })
  }

  private confirmRemove(row: ModuleRow): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '确认删除插件包',
      message: `确定移除模块「${row.name}」并同步内核配置吗？`,
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '删除', color: '#E53935' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        this.remove(row);
      }
    }).catch(() => {});
  }

  private argumentSelectOptions(options: string[]): SelectOption[] {
    const out: SelectOption[] = [];
    for (let i = 0; i < options.length; i++) {
      out.push({ value: options[i] });
    }
    return out;
  }

  @Builder
  swipeDeleteModule(row: ModuleRow) {
    Button('删除', { type: ButtonType.Capsule }).fontSize(NativeUiTheme.CAPTION).height(36)
      .fontColor(Color.White).backgroundColor($r('app.color.native_error'))
      .margin({ left: 8 })
      .onClick(() => this.confirmRemove(row))
  }

  @Builder
  smallChip(label: string, action: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.MICRO)
      .height(30)
      .padding({ left: 12, right: 12 })
      .fontColor($r('app.color.native_text'))
      .backgroundColor($r('app.color.native_track'))
      .onClick(action)
  }

  @Builder
  wideChip(label: string, primary: boolean, enabled: boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.BODY_MEDIUM)
      .height(42)
      .width('100%')
      .enabled(enabled)
      .fontColor(primary ? Color.White : $r('app.color.native_text'))
      .backgroundColor(primary ? $r('app.color.native_primary') : $r('app.color.native_track'))
      .onClick(() => {
        if (enabled) {
          action();
        }
      })
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(22).fontColor([$r('app.color.native_text')])
        }
          .width(40)
          .height(40)
          .backgroundColor(Color.Transparent)
          .accessibilityText('返回')
          .onClick(() => { this.getUIContext().getRouter().back(); })
        Column({ space: 2 }) {
          Text('插件包').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.native_text'))
          Text('Surge 模块导入与启停').fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').alignItems(VerticalAlign.Center)

      Text('启用模块的 Rule / DNS / Host / Script / URL Rewrite 会合入内核与 MITM；带 [Argument] 的模块在卡片里填参数。')
        .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')

      TextInput({ text: this.url, placeholder: 'https://…/module.sgmodule（仅 https）' })
        .fontSize(NativeUiTheme.BODY_MEDIUM)
        .height(NativeUiTheme.SEARCH_HEIGHT)
        .borderRadius(NativeUiTheme.RADIUS_PILL)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .onChange((text: string) => { this.url = text; })
      this.wideChip(this.busy ? '处理中…' : '按 URL 导入', true, !this.busy,
        () => { void this.importFromUrl(); })

      TextArea({ text: this.pasted, placeholder: '或粘贴模块文本（#!name=… 开头）' })
        .fontSize(NativeUiTheme.CAPTION)
        .height(96)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
        .onChange((text: string) => { this.pasted = text; })
      this.wideChip('从文本导入', false, true, () => this.importPasted())

      if (this.status.length > 0) {
        Text(this.status).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).width('100%')
      }
      if (this.ruleNote.length > 0) {
        Text(this.ruleNote).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted')).width('100%')
      }
      if (this.argumentFields.length > 0) {
        Column({ space: 8 }) {
          Text(`参数 · ${this.argumentModuleName}`).fontSize(NativeUiTheme.CARD_TITLE)
            .fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text'))
          Text('脚本通过 $argument 读取这些值；保存后下次 MITM 代理 / 隧道启动时生效。')
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          Scroll() {
            Column({ space: 10 }) {
              ForEach(this.argumentFields, (field: ArgumentField, index: number) => {
                Column({ space: 4 }) {
                  Text(`${field.arg.key}${field.arg.desc.length > 0 ? ' — ' + field.arg.desc : ''}`)
                    .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_text'))
                  if (field.arg.type === 'boolean') {
                    Toggle({ type: ToggleType.Switch, isOn: field.value === 'true' })
                      .selectedColor($r('app.color.native_primary'))
                      .onChange((isOn: boolean) => { this.setArgumentValue(index, isOn ? 'true' : 'false'); })
                  } else if (field.arg.kind === 'select') {
                    Select(this.argumentSelectOptions(field.arg.options))
                      .selected(Math.max(0, field.arg.options.indexOf(field.value)))
                      .value(field.value)
                      .font({ size: NativeUiTheme.CAPTION })
                      .onSelect((_idx: number, val: string) => { this.setArgumentValue(index, val); })
                  } else {
                    TextInput({ text: field.value })
                      .fontSize(NativeUiTheme.CAPTION)
                      .height(40)
                      .borderRadius(12)
                      .backgroundColor($r('app.color.native_track'))
                      .type(field.arg.type === 'number' ? InputType.Number : InputType.Normal)
                      .onChange((text: string) => { this.setArgumentValue(index, text); })
                  }
                  if (field.hint.length > 0) {
                    Text(field.hint).fontSize(NativeUiTheme.MICRO)
                      .fontColor($r('app.color.native_warning'))
                  }
                }.width('100%').alignItems(HorizontalAlign.Start)
              }, (field: ArgumentField, index: number) =>
                `${index}:${field.arg.key}:${field.arg.kind === 'input' ? '' : field.value}`)
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: 240 })
          Row({ space: 8 }) {
            this.smallChip('保存参数', () => this.saveArguments())
            this.smallChip('关闭', () => this.closeArguments())
          }.width('100%')
          if (this.argumentNote.length > 0) {
            Text(this.argumentNote).fontSize(NativeUiTheme.MICRO)
              .fontColor($r('app.color.native_muted'))
          }
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.native_surface'))
        .border({ width: 1, color: $r('app.color.native_border') })
      }
      if (this.ruleDetail.length > 0) {
        Text(this.ruleDetail).fontSize(NativeUiTheme.MICRO)
          .fontColor($r('app.color.native_muted')).width('100%')
      }
      this.wideChip('重新应用模块配置', false, !this.ruleBusy, () => { void this.applyRules(); })
      Text(`共 ${this.modules.length} 个`).fontSize(NativeUiTheme.CAPTION)
        .fontColor($r('app.color.native_muted')).width('100%')
      List({ space: 12 }) {
        ForEach(this.modules, (row: ModuleRow) => {
          ListItem() { this.moduleRow(row) }
            .swipeAction({ end: this.swipeDeleteModule(row) })
        }, (row: ModuleRow) => row.id)
      }.layoutWeight(1).width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .backgroundColor($r('app.color.native_background'))
  }
}
