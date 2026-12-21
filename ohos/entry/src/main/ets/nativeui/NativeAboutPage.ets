import { util } from '@kit.ArkTS';
import { NativeAboutInfo, NativeAppVersion } from './NativeAboutInfo';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeUiStore } from './NativeUiStore';
import { NativeRowCardModifier } from './NativeUiTheme';

@Component
export struct NativeAboutPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiDiscardRequested') @Watch('back') discard: number = 0;
  @State info: NativeAppVersion | null = null;
  @State loading: boolean = true;
  @State reading: boolean = false;
  @State license: string = '';
  @State licenseTitle: Resource = $r('app.string.native_about_license');
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  private active: boolean = false;
  private licensePath: string = '';
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
  aboutToAppear(): void { this.active = true; this.loadVersion(); }
  aboutToDisappear(): void { this.active = false; }
  private back(): void {
    if (!this.active) return;
    if (this.reading) { this.reading = false; this.error = ''; }
    else NativeUiStore.leaveAdvanced();
  }
  private async loadVersion(): Promise<void> {
    this.loading = true; this.error = '';
    try { const info = await NativeAboutInfo.load(); if (this.active) this.info = info; }
    catch (_) { if (this.active) this.error = $r('app.string.native_about_version_error'); }
    finally { if (this.active) this.loading = false; }
  }
  private async copyVersion(): Promise<void> {
    if (this.info === null) return;
    this.error = ''; this.notice = '';
    try {
      const name = this.getUIContext().getHostContext()?.resourceManager.getStringSync($r('app.string.app_name').id) ?? '';
      const copied = await NativeUiStore.invoke('copyText',`${name}\nHarmonyOS\n${this.info.display()}`);
      if (this.active) {
        if (copied === true) this.notice = $r('app.string.native_about_copied');
        else this.error = $r('app.string.native_about_copy_error');
      }
    } catch (_) { if (this.active) this.error = $r('app.string.native_about_copy_error'); }
  }
  private async readLicense(path: string = 'about/LICENSE.txt',
    title: Resource = $r('app.string.native_about_license')): Promise<void> {
    this.reading = true; this.error = ''; this.notice = '';
    this.licenseTitle = title;
    if (this.license.length > 0 && this.licensePath === path) return;
    this.licensePath = path;
    this.license = '';
    try {
      const context = this.getUIContext().getHostContext();
      if (context === undefined) throw new Error('context_unavailable');
      const bytes = await context.resourceManager.getRawFileContent(path);
      const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
      if (this.active) this.license = NativeAboutInfo.readableLicense(text);
    } catch (_) { if (this.active && this.reading) this.error = $r('app.string.native_about_license_error'); }
  }
  private async openLink(url: string): Promise<void> {
    this.error = ''; this.notice = '';
    try {
      const opened = await NativeUiStore.invoke('openUrl', url);
      if (this.active && opened !== true) this.error = $r('app.string.native_about_open_error');
    } catch (_) {
      if (this.active) this.error = $r('app.string.native_about_open_error');
    }
  }
  @Builder
  external(title: Resource, url: string) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(title).fontSize(15).fontColor($r('app.color.native_text'))
        Text(url).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
    }.attributeModifier(this.rowCard).constraintSize({ minHeight: 66 })
      .accessibilityText(title).onClick(() => this.openLink(url))
  }
  @Builder
  link(title: Resource, subtitle: ResourceStr, path: string) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(title).fontSize(15).fontColor($r('app.color.native_text'))
        Text(subtitle).fontSize(12).fontColor($r('app.color.native_muted')).maxLines(2)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([$r('app.color.native_muted')])
    }.attributeModifier(this.rowCard).constraintSize({ minHeight: 66 })
      .accessibilityText(title).onClick(() => this.readLicense(path, title))
  }
  build() {
    Column() {
      NativeSecondaryHeader({ title: this.reading ? this.licenseTitle : $r('app.string.native_feature_about'), onBack: () => this.back() })
      if (this.error !== '') { Text(this.error).fontSize(12).fontColor($r('app.color.native_error')).padding(12).width('100%') }
      if (this.notice !== '') { Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding(12).width('100%') }
      if (this.reading) {
        if (this.license.length > 0) {
          Scroll() {
            Text(this.license).fontSize(13).lineHeight(21).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%').padding(20)
          }.layoutWeight(1).width('100%')
        } else if (this.error === '') { LoadingProgress().width(32).height(32).margin(24) }
        else { Button($r('app.string.native_about_retry')).margin(20).onClick(() => this.readLicense()) }
      } else {
        List({ space: 12 }) {
          ListItem() {
            Column({ space: 12 }) {
              Image($r('app.media.app_icon')).width(76).height(76).borderRadius(18).objectFit(ImageFit.Contain)
              Text($r('app.string.app_name')).fontSize(25).fontWeight(FontWeight.Bold).fontColor($r('app.color.native_text'))
              Text($r('app.string.native_about_edition')).fontSize(12).fontColor(this.accent)
              Text($r('app.string.native_about_tagline')).fontSize(13).fontColor(this.accent).textAlign(TextAlign.Center)
              Text($r('app.string.native_about_description')).fontSize(13).fontColor($r('app.color.native_muted')).textAlign(TextAlign.Center)
            }.width('100%').padding({ top: 28, bottom: 28, left: 16, right: 16 })
          }
          ListItem() {
            Row({ space: 12 }) {
              Column({ space: 6 }) {
                Text($r('app.string.native_about_version')).fontSize(12).fontColor($r('app.color.native_muted'))
                if (this.info !== null) { Text(this.info.display()).fontSize(15).fontColor($r('app.color.native_text')) }
                else if (this.loading) { LoadingProgress().width(20).height(20) }
                else { Button($r('app.string.native_about_retry')).fontSize(12).onClick(() => this.loadVersion()) }
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Button($r('app.string.native_about_copy')).fontSize(12).enabled(this.info !== null).onClick(() => this.copyVersion())
                .fontColor(this.accent).backgroundColor(Color.Transparent)
            }.attributeModifier(this.rowCard)
          }
          ListItem() { this.link($r('app.string.native_about_license'), 'Apache License 2.0', 'about/LICENSE.txt') }
          ListItem() { this.link($r('app.string.native_about_third_party'), 'NOTICE / GPLv3 source offer', 'about/NOTICE.txt') }
          ListItem() { this.link($r('app.string.native_about_gpl'), 'GNU General Public License v3.0', 'about/GPL-3.0.txt') }
          ListItem() { this.external($r('app.string.native_about_mihomo_source'), 'https://github.com/MetaCubeX/mihomo/tree/v1.19.35') }
          ListItem() { this.external($r('app.string.native_about_repository'), 'https://github.com/cutecat1314/Aquascope') }
          ListItem() { this.external($r('app.string.native_about_issues'), 'https://github.com/cutecat1314/Aquascope/issues') }
        }.layoutWeight(1).width('100%').padding({ left: 16, right: 16 }).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
