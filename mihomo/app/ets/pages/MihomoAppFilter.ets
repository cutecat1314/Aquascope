/**
 * App filter for the mihomo VPN.
 *
 * The platform decides per-application routing in the TUN configuration, so this
 * page only edits the persisted filter (VpnAppFilterStore) and explains when it
 * takes effect. Three modes map to VpnConfig:
 *   off   -> only Aquascope is excluded (the historical behaviour);
 *   allow -> trustedApplications = selected bundles;
 *   block -> blockedApplications = selected bundles + Aquascope.
 *
 * The platform exposes no public app picker, and querying another bundle by name
 * is refused with 201 unless the caller holds a system-basic permission
 * (verified on API 26). The page therefore accepts bundle names manually, checks
 * only their format, and says where to find them; a typo simply matches nothing
 * when the tunnel starts.
 */
import { common } from '@kit.AbilityKit';
import pasteboard from '@ohos.pasteboard';
import { NativeSecondaryHeader } from '../../nativeui/NativeSecondaryHeader';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import {
  VpnAppFilter,
  isBundleName,
  parseBundleList,
  sanitizeVpnAppFilter,
  vpnAppFilterLimitForMode
} from '../data/VpnAppFilter';
import { loadVpnAppFilter, saveVpnAppFilter } from '../data/VpnAppFilterStore';

interface ModeChoice {
  key: string;
  label: string;
  detail: string;
}

const MODES: ModeChoice[] = [
  { key: 'off', label: '关闭', detail: '所有应用走 VPN，仅排除 Aquascope 自身。' },
  { key: 'allow', label: '仅选中', detail: '只有选中的应用走 VPN，其余应用直连。' },
  { key: 'block', label: '排除选中', detail: '除选中的应用外，其他应用走 VPN。' }
];

@Component
export struct MihomoAppFilter {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State mode: string = 'off';
  @State bundles: string[] = [];
  @State input: string = '';
  @State error: string = '';
  @State notice: string = '';
  @State busy: boolean = false;
  @State loaded: boolean = false;
  private context: common.UIAbilityContext | null = null;
  private selfBundle: string = '';

  aboutToAppear(): void {
    try {
      const host = this.getUIContext().getHostContext();
      this.context = host === undefined ? null : host as common.UIAbilityContext;
      this.selfBundle = this.context === null ? '' : this.context.applicationInfo.name;
    } catch (_) {
      this.context = null;
      this.selfBundle = '';
    }
    this.reload();
  }

  private async reload(): Promise<void> {
    if (this.context === null) {
      this.error = '无法读取应用上下文，稍后重试。';
      return;
    }
    const saved: VpnAppFilter = await loadVpnAppFilter(this.context);
    this.mode = saved.mode;
    this.bundles = saved.bundles;
    this.loaded = true;
  }

  private addBundle(): void {
    this.error = '';
    this.notice = '';
    const name: string = this.input.trim();
    if (!isBundleName(name)) {
      this.error = '包名格式不正确：应以字母开头，只含字母、数字、点、下划线或连字符。';
      return;
    }
    if (name === this.selfBundle) {
      this.error = '不能把 Aquascope 自身加入过滤列表。';
      return;
    }
    if (this.bundles.indexOf(name) >= 0) {
      this.notice = '该应用已在列表中。';
      this.input = '';
      return;
    }
    const limit: number = this.effectiveLimit();
    if (this.bundles.length >= limit) {
      this.error = this.mode === 'block'
        ? `排除选中模式需为 Aquascope 自身保留 1 个名额，最多添加 ${limit} 个应用。`
        : `最多添加 ${limit} 个应用。`;
      return;
    }
    this.bundles = this.bundles.concat([name]);
    this.notice = `已添加 ${name}。保存并在仪表盘重启 VPN 后生效。`;
    this.input = '';
  }

  private removeBundle(name: string): void {
    const next: string[] = [];
    for (const item of this.bundles) {
      if (item !== name) next.push(item);
    }
    this.bundles = next;
  }

  private async importFromPasteboard(): Promise<void> {
    this.error = '';
    this.notice = '';
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      const text = data.getPrimaryText();
      if (text === undefined || text === null || text.trim().length === 0) {
        this.error = '剪贴板为空，请先复制一个或多个应用包名（空格/换行/逗号分隔）。';
        return;
      }
      const parsed = parseBundleList(text);
      if (parsed.length === 0) {
        this.error = '剪贴板中未识别到有效的应用包名。';
        return;
      }
      const limit = this.effectiveLimit();
      const next = this.bundles.slice();
      let added = 0;
      let skipped = 0;
      for (let i = 0; i < parsed.length; i++) {
        const name = parsed[i];
        if (name === this.selfBundle || next.indexOf(name) >= 0) {
          skipped++;
          continue;
        }
        if (next.length >= limit) {
          skipped++;
          continue;
        }
        next.push(name);
        added++;
      }
      this.bundles = next;
      this.notice = added > 0
        ? `已从剪贴板导入 ${added} 个包名${skipped > 0 ? `（跳过 ${skipped} 个重复/自身/超限项）` : ''}。请点击右上角保存。`
        : '剪贴板中的包名均已存在或超出上限。';
    } catch (_) {
      this.error = '读取剪贴板失败（请确认已授予剪贴板读取权限）。';
    }
  }

  private async copyBundleList(): Promise<void> {
    this.error = '';
    if (this.bundles.length === 0) {
      this.notice = '当前列表为空。';
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.bundles.join('\n'));
      await pasteboard.getSystemPasteboard().setData(data);
      this.notice = `已复制 ${this.bundles.length} 个包名到剪贴板。`;
    } catch (_) {
      this.error = '写入剪贴板失败。';
    }
  }

  private clearBundles(): void {
    this.getUIContext().getPromptAction().showDialog({
      title: '清空应用过滤列表',
      message: `确定移除当前已添加的 ${this.bundles.length} 个应用包名吗？`,
      buttons: [
        { text: '取消', color: '#888888' },
        { text: '清空', color: '#E53935' }
      ]
    }).then((resp) => {
      if (resp.index === 1) {
        this.bundles = [];
        this.error = '';
        this.notice = '已清空列表，请点击保存以应用变更。';
      }
    }).catch(() => {});
  }

  private async save(): Promise<void> {
    this.error = '';
    this.notice = '';
    if (this.context === null) {
      this.error = '无法读取应用上下文，稍后重试。';
      return;
    }
    const clean: VpnAppFilter = sanitizeVpnAppFilter(this.mode, this.bundles);
    const limit: number = this.effectiveLimit();
    if (clean.mode !== 'off' && clean.bundles.length === 0) {
      this.error = '该模式至少需要选择一个应用；如不需要过滤请选择“关闭”。';
      return;
    }
    if (clean.bundles.length > limit) {
      this.error = `当前模式最多保存 ${limit} 个应用（排除选中模式需为 Aquascope 自身保留 1 个名额），请先移除多余项。`;
      return;
    }
    this.busy = true;
    try {
      await saveVpnAppFilter(this.context, clean);
      this.mode = clean.mode;
      this.bundles = clean.bundles;
      this.notice = `已保存：${this.modeLabel(clean.mode)}。重启 VPN 后生效。`;
      try {
        this.getUIContext().getPromptAction().showToast({ message: '应用过滤已保存', duration: 1500 });
      } catch (_) {
      }
    } catch (_) {
      this.error = '保存失败，请重试。';
    } finally {
      this.busy = false;
    }
  }

  private effectiveLimit(): number {
    return vpnAppFilterLimitForMode(this.mode, this.selfBundle);
  }

  private modeLabel(mode: string): string {
    for (const item of MODES) {
      if (item.key === mode) return item.label;
    }
    return '关闭';
  }

  private modeDetail(mode: string): string {
    for (const item of MODES) {
      if (item.key === mode) return item.detail;
    }
    return MODES[0].detail;
  }

  @Builder
  private introCard() {
    Column({ space: 6 }) {
      Text('应用分流').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text'))
      Text('过滤在 TUN 层生效，由系统按包名决定哪些应用走 VPN。修改后保存，并在仪表盘重启 VPN 才会应用。')
        .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_muted')).lineHeight(20)
    }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)
  }

  @Builder
  private modeCard() {
    Column({ space: 10 }) {
      Text('模式').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text'))
      Row({ space: 8 }) {
        ForEach(MODES, (item: ModeChoice) => {
          Button(item.label, { type: ButtonType.Capsule }).fontSize(NativeUiTheme.BODY_MEDIUM)
            .layoutWeight(1).height(38)
            .padding({ left: 4, right: 4 })
            .fontColor(this.mode === item.key ? Color.White : $r('app.color.native_text'))
            .backgroundColor(this.mode === item.key ? this.accent : $r('app.color.native_background'))
            .onClick(() => {
              this.mode = item.key;
              this.notice = '';
              this.error = '';
            })
        }, (item: ModeChoice) => `${item.key}-${this.mode}`)
      }.width('100%')
      Text(this.modeDetail(this.mode)).fontSize(NativeUiTheme.CAPTION)
        .fontColor($r('app.color.native_muted')).lineHeight(18)
    }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)
  }

  @Builder
  private addCard() {
    Column({ space: 10 }) {
      Text('添加应用').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_text'))
      Row({ space: 8 }) {
        TextInput({ placeholder: 'com.example.app', text: this.input })
          .layoutWeight(1).height(40).fontSize(NativeUiTheme.BODY_MEDIUM)
          .backgroundColor($r('app.color.native_background'))
          .borderRadius(NativeUiTheme.RADIUS_SMALL).padding({ left: 12, right: 12 })
          .onChange((value: string) => this.input = value)
          .onSubmit(() => this.addBundle())
        Button('添加', { type: ButtonType.Capsule }).height(40).fontSize(NativeUiTheme.BODY_MEDIUM)
          .backgroundColor(this.accent).fontColor(Color.White)
          .onClick(() => this.addBundle())
      }.width('100%')
      Row({ space: 8 }) {
        PasteButton({
          icon: PasteIconStyle.LINES,
          text: PasteDescription.PASTE,
          buttonType: ButtonType.Capsule
        })
          .height(34)
          .onClick((_event: ClickEvent, result: PasteButtonOnClickResult) => {
            if (result === PasteButtonOnClickResult.SUCCESS) {
              void this.importFromPasteboard();
            } else {
              this.error = '系统未授予本次粘贴授权，请在输入框中直接粘贴包名。';
            }
          })
        if (this.bundles.length > 0) {
          Button('复制列表', { type: ButtonType.Capsule }).height(34).fontSize(NativeUiTheme.CAPTION)
            .backgroundColor($r('app.color.native_background'))
            .fontColor($r('app.color.native_text'))
            .onClick(() => { void this.copyBundleList(); })
          Button('清空', { type: ButtonType.Capsule }).height(34).fontSize(NativeUiTheme.CAPTION)
            .backgroundColor($r('app.color.native_background'))
            .fontColor($r('app.color.native_error'))
            .onClick(() => this.clearBundles())
        }
      }.width('100%')
      Text('系统不开放已安装应用列表和跨应用包名校验；包名可在“设置 → 应用和元服务 → 应用详情”中查看，也支持从剪贴板批量导入。')
        .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).lineHeight(18)
    }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)
  }

  @Builder
  private swipeRemoveBundle(name: string) {
    Button('移除', { type: ButtonType.Capsule }).height(32).fontSize(NativeUiTheme.CAPTION)
      .backgroundColor($r('app.color.native_error')).fontColor(Color.White)
      .margin({ left: 8 })
      .onClick(() => this.removeBundle(name))
  }

  @Builder
  private selectedCard() {
    Column({ space: 8 }) {
      Row() {
        Text('已选应用').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        Text(`${this.bundles.length} / ${this.effectiveLimit()}`).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.width('100%')
      List({ space: 6 }) {
        ForEach(this.bundles, (name: string) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(name).fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_text'))
                .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              Button('移除', { type: ButtonType.Capsule }).height(30).fontSize(NativeUiTheme.CAPTION)
                .backgroundColor($r('app.color.native_background'))
                .fontColor($r('app.color.native_error')).padding({ left: 12, right: 12 })
                .onClick(() => this.removeBundle(name))
            }.width('100%').padding({ top: 2, bottom: 2 }).alignItems(VerticalAlign.Center)
          }
          .swipeAction({ end: this.swipeRemoveBundle(name) })
        }, (name: string) => name)
      }.width('100%').constraintSize({ maxHeight: 280 })
    }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
      .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)
  }

  @Builder
  private feedback() {
    if (this.error.length > 0) {
      Text(this.error).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_error'))
        .width('100%').lineHeight(18)
    }
    if (this.notice.length > 0) {
      Text(this.notice).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_success'))
        .width('100%').lineHeight(18)
    }
  }

  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({
        title: '应用过滤',
        action: this.busy ? '保存中' : '保存',
        disabled: this.busy || !this.loaded,
        onBack: () => NativeUiStore.leaveAdvanced(),
        onAction: () => this.save()
      })
      // List, not Scroll: Scroll centers a child shorter than its viewport, which
      // left a large blank gap above the first card on tall screens.
      List() {
        ListItem() {
          Column({ space: 12 }) {
            this.introCard()
            this.modeCard()
            this.addCard()
            if (this.bundles.length > 0) {
              this.selectedCard()
            }
            this.feedback()
            Text('提示：仅选中时，系统组件与桌面不会走 VPN；排除选中时，建议排除下载、游戏等不需要抓包的应用。')
              .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).lineHeight(18)
              .width('100%')
          }.padding({ left: 16, right: 16, top: 12, bottom: 24 }).width('100%')
        }
      }.layoutWeight(1).scrollBar(BarState.Off).width('100%')
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
