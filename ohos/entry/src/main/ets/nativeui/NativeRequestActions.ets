import { LengthMetrics } from '@kit.ArkUI';
import { NativeTrafficItem, NativeUiStore } from './NativeUiStore';
import { NativeCardModifier } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

/**
 * Request scoped action panel. The traffic list below it only picks the
 * request; every action here keeps the selected request id in context.
 */
@Component
export struct NativeRequestActionsCard {
  @StorageLink('nativeUiSeedId') seedId: string = '';
  @StorageLink('nativeUiItems') items: NativeTrafficItem[] = [];
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @StorageLink('nativeUiSelectionCount') selectionCount: number = 0;
  @StorageLink('nativeUiExporting') exportingZip: boolean = false;
  @StorageLink('nativeUiExportProgress') exportProgress: number = 0;
  @State busy: boolean = false;
  @State error: string = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();

  aboutToAppear(): void { this.active = true; }
  aboutToDisappear(): void { this.active = false; }

  private current(): NativeTrafficItem | undefined {
    if (this.seedId.length === 0) return undefined;
    return this.items.find((item: NativeTrafficItem) => item.id === this.seedId);
  }

  private summary(): string {
    const item = this.current();
    if (item === undefined) return this.seedId;
    return `${item.method} ${item.host}${item.path}`;
  }

  private metadata(): string {
    const item = this.current();
    if (item === undefined) return '';
    return [item.status < 0 ? '' : `${item.status}`, item.type, item.time]
      .filter((part: string) => part.length > 0).join(' · ');
  }

  private async favorite(): Promise<void> {
    if (this.busy || this.seedId.length === 0) return;
    this.busy = true;
    this.error = '';
    try {
      await NativeUiStore.addFavorite(this.seedId);
    } catch (error) {
      if (this.active) this.error = (error as Error).message;
    } finally {
      if (this.active) this.busy = false;
    }
  }

  /** Packs every selected record into one zip with a progress and cancel row. */
  private exportSelected(): void {
    if (this.busy || this.exportingZip) return;
    const ids: string[] = NativeUiStore.selectedIds();
    if (ids.length === 0) return;
    this.error = '';
    NativeUiStore.exportZip(ids).catch((error: Error) => {
      if (this.active) this.error = error.message;
    });
  }

  @Builder
  action(label: ResourceStr, run: () => void) {
    Button(label).fontSize(13).constraintSize({ minHeight: 44 }).borderRadius(22)
      .padding({ left: 14, right: 14 })
      .backgroundColor($r('app.color.native_track'))
      .fontColor($r('app.color.native_text'))
      .enabled(!this.busy)
      .onClick(run)
  }

  build() {
    Column({ space: 10 }) {
      Text($r('app.string.native_request_actions_current')).fontSize(12).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.native_muted')).width('100%')
      if (this.seedId.length === 0) {
        Text($r('app.string.native_request_actions_pick')).fontSize(13)
          .fontColor($r('app.color.native_text')).width('100%')
      } else {
        Text(this.summary()).fontSize(14).fontWeight(FontWeight.Medium).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).copyOption(CopyOptions.LocalDevice)
          .fontColor($r('app.color.native_text')).width('100%')
        if (this.current() === undefined) {
          Text($r('app.string.native_request_actions_missing')).fontSize(12)
            .fontColor($r('app.color.native_muted')).width('100%')
        } else if (this.metadata().length > 0) {
          Text(this.metadata()).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
        }
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          this.action($r('app.string.native_details'), () => NativeUiStore.openDetails(this.seedId))
          this.action($r('app.string.native_feature_replay'), () => NativeUiStore.openFeature('replay', this.seedId))
          this.action($r('app.string.native_edit_request'), () => NativeUiStore.openFeature('http', this.seedId))
          this.action($r('app.string.native_copy_url'), () => NativeUiStore.perform('copyUrl', this.seedId))
          this.action($r('app.string.native_favorite_add'), () => { this.favorite(); })
        }.width('100%')
        if (this.selectionCount > 0) {
          Text($r('app.string.native_export_selected', this.selectionCount)).fontSize(12)
            .fontColor($r('app.color.native_muted')).width('100%')
        }
        Button($r('app.string.native_export_zip')).fontSize(13).constraintSize({ minHeight: 44 }).borderRadius(22)
          .padding({ left: 14, right: 14 }).width('100%')
          .backgroundColor($r('app.color.native_track'))
          .fontColor($r('app.color.native_text'))
          .enabled(!this.busy && !this.exportingZip && this.selectionCount > 0)
          .onClick(() => this.exportSelected())
        if (this.exportingZip) {
          Row({ space: 10 }) {
            Progress({ value: Math.round(this.exportProgress * 100), total: 100,
              type: ProgressType.Linear }).layoutWeight(1).color(this.accent)
            Text($r('app.string.native_export_progress', Math.round(this.exportProgress * 100)))
              .fontSize(12).fontColor($r('app.color.native_muted'))
            Button($r('app.string.native_cancel')).fontSize(12).constraintSize({ minHeight: 36 })
              .borderRadius(18).padding({ left: 12, right: 12 })
              .backgroundColor($r('app.color.native_track'))
              .fontColor($r('app.color.native_text'))
              .onClick(() => NativeUiStore.cancelExportZip())
          }.width('100%')
          Text($r('app.string.native_export_zip_hint')).fontSize(11).maxLines(2)
            .fontColor($r('app.color.native_muted')).width('100%')
        }
        if (this.busy) { LoadingProgress().width(20).height(20) }
        if (this.error.length > 0) {
          Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(3).width('100%')
        }
      }
    }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
      .margin({ left: 16, right: 16, bottom: 10 })
  }
}
