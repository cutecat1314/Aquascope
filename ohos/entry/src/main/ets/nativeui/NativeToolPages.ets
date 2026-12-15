import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeEditorState } from './NativeEditorState';
import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeJsonTree } from './NativeJsonTree';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

/** Dedicated native screen for XML formatting. */
@Component
export struct NativeXmlPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State notice: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = ''; this.notice = '';
    const query = new NativeEditorQuery('xml', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) { this.notice = $r('app.string.native_cancelled'); return; }
      this.data = NativeAdvancedCodec.parse(raw, 'xml');
      if (action === 'run') this.notice = $r('app.string.native_format_done');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('xml'), action: $r('app.string.native_format'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.run('run') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      if (this.notice !== '') {
        Text(this.notice).fontSize(12).fontColor($r('app.color.native_muted')).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_input')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            NativeCodeEditor({ source: this.value('input'), disabled: this.busy, onChange: (value: string) => this.setValue('input', value) })
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 8 }) {
            Row() {
              Text($r('app.string.native_output')).fontSize(13).layoutWeight(1).fontColor($r('app.color.native_muted'))
              Button($r('app.string.native_copy_output')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
                .enabled(!this.busy && this.data.output.length > 0).onClick(() => NativeUiStore.perform('copyText', this.data.output))
            }.width('100%')
            Text(this.data.output.length > 0 ? this.data.output : $r('app.string.native_form_output_empty'))
              .fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}

/** Dedicated native screen for plain text editing and clipboard export. */
@Component
export struct NativeTextPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('text', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'text');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('text'), action: $r('app.string.native_copy_output'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => NativeUiStore.perform('copyText', this.value('input')) })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Row() {
              Text($r('app.string.native_form_input')).fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
              Text(`${this.value('input').length}`).fontSize(12).fontColor($r('app.color.native_muted'))
            }.width('100%')
            NativeCodeEditor({ source: this.value('input'), disabled: this.busy, onChange: (value: string) => this.setValue('input', value) })
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}

/** Dedicated native screen for Unicode escaping and unescaping. */
@Component
export struct NativeUnicodePage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State mode: string = 'encode';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('unicode', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'unicode');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  /** Switching direction invalidates the previous result; keep it from reading as the new one. */
  private switchMode(mode: string): void {
    if (this.mode === mode) return;
    this.mode = mode;
    if (this.data.output.length > 0) {
      const next: NativeEditorResult = this.copy();
      next.output = '';
      this.data = next;
    }
  }
  @Builder
  segment() {
    Row() {
      Button($r('app.string.native_encode')).layoutWeight(1).height(36).fontSize(14).borderRadius(10)
        .fontColor(this.mode === 'encode' ? this.accent : $r('app.color.native_muted'))
        .backgroundColor(this.mode === 'encode' ? this.tint : Color.Transparent).onClick(() => this.switchMode('encode'))
      Button($r('app.string.native_decode')).layoutWeight(1).height(36).fontSize(14).borderRadius(10)
        .fontColor(this.mode === 'decode' ? this.accent : $r('app.color.native_muted'))
        .backgroundColor(this.mode === 'decode' ? this.tint : Color.Transparent).onClick(() => this.switchMode('decode'))
    }.width('100%').padding(3).borderRadius(13).backgroundColor($r('app.color.native_surface'))
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('unicode'), action: $r('app.string.native_run'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.run(this.mode === 'decode' ? 'decode' : 'encode') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      this.segment()
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_input')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            NativeCodeEditor({ source: this.value('input'), disabled: this.busy, onChange: (value: string) => this.setValue('input', value) })
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 8 }) {
            Row() {
              Text($r('app.string.native_output')).fontSize(13).layoutWeight(1).fontColor($r('app.color.native_muted'))
              Button($r('app.string.native_copy_output')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
                .enabled(!this.busy && this.data.output.length > 0).onClick(() => NativeUiStore.perform('copyText', this.data.output))
            }.width('100%')
            Text(this.data.output.length > 0 ? this.data.output : $r('app.string.native_form_output_empty'))
              .fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}

/** Dedicated native screen for certificate fingerprint calculation. */
@Component
export struct NativeCertificateHashPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; this.run('get'); }
  aboutToDisappear(): void { this.active = false; }
  private value(id: string): string {
    const field = this.data.fields.find((item: NativeEditorField) => item.id === id);
    return field?.value ?? '';
  }
  private setValue(id: string, value: string): void {
    for (const field of this.data.fields) if (field.id === id) field.value = value;
    this.data = this.copy();
  }
  private copy(): NativeEditorResult {
    return NativeEditorState.copy(this.data);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('certificateHash', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'certificateHash');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('certificateHash'), action: $r('app.string.native_run'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.run('run') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_input')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            NativeCodeEditor({ source: this.value('input'), disabled: this.busy, onChange: (value: string) => this.setValue('input', value) })
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text('SHA-256').fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            Text(this.data.output.length > 0 ? this.data.output : $r('app.string.native_form_output_empty'))
              .fontSize(14).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
            Button($r('app.string.native_copy_output')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
              .enabled(!this.busy && this.data.output.length > 0).onClick(() => NativeUiStore.perform('copyText', this.data.output))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}

/** Dedicated native screen for the JSON structure tree. */
@Component
export struct NativeJsonTreePage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State document: string = '{}';
  @State source: string = '';
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  aboutToAppear(): void { this.active = true; }
  aboutToDisappear(): void { this.active = false; }
  /** The tree can only edit nodes, so a paste box is the way in for a whole document. */
  private applySource(): void {
    const text: string = this.source.trim();
    if (text.length === 0) return;
    try {
      JSON.parse(text);
    } catch (_) {
      this.error = $r('app.string.native_json_invalid');
      return;
    }
    this.error = '';
    this.document = text;
  }
  /** Apply a pending paste first, so the format buttons never act on the stale tree. */
  private act(action: string): void {
    if (this.source.trim().length > 0) {
      this.applySource();
      if (this.error !== '') return;
    }
    this.run(action);
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('jsonTree', action);
    const field = new NativeEditorField();
    field.id = 'input';
    field.value = this.document;
    query.fields = [field];
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      const data = NativeAdvancedCodec.parse(raw, 'jsonTree');
      if (data.output.length > 0) this.document = data.output;
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('jsonTree'), action: $r('app.string.native_format'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.act('format') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 8 }) {
            Row() {
              Text($r('app.string.native_json_source')).fontSize(12).fontColor($r('app.color.native_muted')).layoutWeight(1)
              Button($r('app.string.native_clear')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
                .enabled(!this.busy && this.source.length > 0).onClick(() => { this.source = ''; this.error = ''; })
            }.width('100%')
            TextArea({ text: this.source }).height(132).fontSize(13).fontFamily(NativeUiTheme.MONO).maxLength(524288)
              .enabled(!this.busy).onChange((value: string) => { this.source = value; this.error = ''; })
            Button($r('app.string.native_apply')).height(40).width('100%').fontSize(13).borderRadius(20)
              .fontColor(this.accent).backgroundColor(this.tint)
              .enabled(!this.busy && this.source.trim().length > 0).onClick(() => this.applySource())
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 8 }) {
            NativeJsonTree({ document: this.document, onChange: (value: string) => this.document = value })
            Row({ space: 10 }) {
              Button($r('app.string.native_format')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy).onClick(() => this.act('format'))
              Button($r('app.string.native_minify')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(() => this.act('minify'))
            }.width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
