import { NativeUiStore } from './NativeUiStore';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeUiCatalog } from './NativeUiCatalog';
import { NativeSecondaryHeader } from './NativeSecondaryHeader';
import { NativeCardModifier, NativeRowCardModifier, NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

const AES_MODES: string[] = ['CBC', 'ECB'];
const AES_PADDINGS: string[] = ['PKCS7', 'ZeroPadding', 'NoPadding'];

/** Dedicated native screen for regular expression replacement. */
@Component
export struct NativeRegexpPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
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
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('regexp', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'regexp');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('regexp'), action: $r('app.string.native_replace'),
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
            Text($r('app.string.native_form_pattern')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.value('pattern') }).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setValue('pattern', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_replacement')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.value('replacement') }).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setValue('replacement', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Row({ space: 12 }) {
            Text($r('app.string.native_form_case_sensitive')).fontSize(14).fontColor($r('app.color.native_text')).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.value('caseSensitive') === 'true' }).enabled(!this.busy)
              .onChange((value: boolean) => this.setValue('caseSensitive', value ? 'true' : 'false'))
          }.attributeModifier(this.rowCard)
        }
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

/** Dedicated native screen for side by side text comparison. */
@Component
export struct NativeComparePage {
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
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('compare', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'compare');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('compare'), action: $r('app.string.native_compare'),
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
            Text($r('app.string.native_form_right')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            NativeCodeEditor({ source: this.value('right'), disabled: this.busy, onChange: (value: string) => this.setValue('right', value) })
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

/** Dedicated native screen for AES encryption and decryption. */
@Component
export struct NativeAesPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State mode: string = 'encrypt';
  private active: boolean = false;
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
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
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  private options(values: string[], current: string): SelectOption[] {
    const list = values.includes(current) ? values : [current, ...values];
    return list.map((value: string) => ({ value: value } as SelectOption));
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('aes', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'aes');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  @Builder
  segment() {
    Row() {
      Button($r('app.string.native_encrypt')).layoutWeight(1).height(36).fontSize(14).borderRadius(10)
        .fontColor(this.mode === 'encrypt' ? this.accent : $r('app.color.native_muted'))
        .backgroundColor(this.mode === 'encrypt' ? this.tint : Color.Transparent).onClick(() => this.mode = 'encrypt')
      Button($r('app.string.native_decrypt')).layoutWeight(1).height(36).fontSize(14).borderRadius(10)
        .fontColor(this.mode === 'decrypt' ? this.accent : $r('app.color.native_muted'))
        .backgroundColor(this.mode === 'decrypt' ? this.tint : Color.Transparent).onClick(() => this.mode = 'decrypt')
    }.width('100%').padding(3).borderRadius(13).backgroundColor($r('app.color.native_surface'))
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('aes'),
        action: this.mode === 'decrypt' ? $r('app.string.native_decrypt') : $r('app.string.native_encrypt'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.run(this.mode === 'decrypt' ? 'decode' : 'encode') })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      this.segment()
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_fields_key')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.value('key') }).type(InputType.Password).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setValue('key', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_fields_iv')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.value('iv') }).type(InputType.Password).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setValue('iv', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Row({ space: 12 }) {
            Column({ space: 4 }) {
              Text($r('app.string.native_fields_mode')).fontSize(12).fontColor($r('app.color.native_muted'))
              Select(this.options(AES_MODES, this.value('mode')))
                .value(this.value('mode')).height(44).layoutWeight(1)
                .enabled(!this.busy).onSelect((index: number) => this.setValue('mode', AES_MODES[index]))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Column({ space: 4 }) {
              Text($r('app.string.native_fields_padding')).fontSize(12).fontColor($r('app.color.native_muted'))
              Select(this.options(AES_PADDINGS, this.value('padding')))
                .value(this.value('padding')).height(44).layoutWeight(1)
                .enabled(!this.busy).onSelect((index: number) => this.setValue('padding', AES_PADDINGS[index]))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          }.width('100%').attributeModifier(this.rowCard)
        }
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

/** Dedicated native screen for the JavaScript console. */
@Component
export struct NativeJavascriptPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State console: string = '';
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
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('javascript', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      const data = NativeAdvancedCodec.parse(raw, 'javascript');
      this.data = data;
      // The console output only exists for a finished run, never for a refresh.
      if (action === 'run') this.console = data.output;
      if (action === 'reset') this.console = '';
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('javascript'), action: $r('app.string.native_run'),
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
            Text($r('app.string.native_form_source')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            NativeCodeEditor({ source: this.value('source'), disabled: this.busy, onChange: (value: string) => this.setValue('source', value) })
            Row({ space: 10 }) {
              Button($r('app.string.native_run')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy).onClick(() => this.run('run'))
              Button($r('app.string.native_reset_environment')).layoutWeight(1).height(40).fontSize(13).borderRadius(20)
                .fontColor(this.accent).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(() => this.run('reset'))
            }.width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 8 }) {
            Row() {
              Text($r('app.string.native_script_console')).fontSize(13).layoutWeight(1).fontColor($r('app.color.native_muted'))
              Button($r('app.string.native_copy_output')).fontSize(12).fontColor(this.accent).backgroundColor(Color.Transparent)
                .enabled(!this.busy && this.console.length > 0).onClick(() => NativeUiStore.perform('copyText', this.console))
            }.width('100%')
            Text(this.console.length > 0 ? this.console : $r('app.string.native_form_output_empty'))
              .fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}

/** Dedicated native screen for the WebSocket console. */
@Component
export struct NativeWebSocketPage {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @StorageLink('nativeUiTint') tint: string = '#1A4A6CF7';
  @State data: NativeEditorResult = new NativeEditorResult();
  @State busy: boolean = false;
  @State error: ResourceStr = '';
  @State draft: string = '';
  private active: boolean = false;
  private frameOutput: string = '';
  private frames: string[] = [];
  private frameBase: number = 0;
  private card: NativeCardModifier = new NativeCardModifier();
  private rowCard: NativeRowCardModifier = new NativeRowCardModifier();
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
    const data = JSON.parse(JSON.stringify(this.data)) as NativeEditorResult;
    data.fields = this.data.fields;
    return data;
  }
  /**
   * Parse the session frames once per native output and remember the absolute
   * index of the first rendered frame, so a sliding window keeps stable row keys.
   */
  private received(): string[] {
    const raw: string = this.data.output;
    if (raw === this.frameOutput) return this.frames;
    let all: string[] = [];
    if (raw.length > 0) {
      try {
        const parsed = JSON.parse(raw) as string[];
        all = Array.isArray(parsed) ? parsed : [];
      } catch (_) {
        all = [];
      }
    }
    // A long lived session keeps every frame natively; only the newest are rendered.
    this.frameBase = Math.max(0, all.length - NativeUiTheme.WS_RENDER_LIMIT);
    this.frameOutput = raw;
    this.frames = all.slice(this.frameBase);
    return this.frames;
  }
  /** Absolute index of a rendered frame; stable while the window slides. */
  private frameIndex(index: number): number {
    this.received();
    return this.frameBase + index;
  }
  private async run(action: string): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.error = '';
    const query = new NativeEditorQuery('websocket', action);
    query.fields = this.data.fields;
    try {
      const raw = await NativeUiStore.invoke('editor', JSON.stringify(query));
      if (!this.active) return;
      if (raw === null) return;
      this.data = NativeAdvancedCodec.parse(raw, 'websocket');
    } catch (error) { if (this.active) this.error = (error as Error).message; }
    finally { if (this.active) this.busy = false; }
  }
  private send(): void {
    const lines = this.draft.split('\n').map((line: string) => line.trim()).filter((line: string) => line.length > 0);
    this.setValue('messages', JSON.stringify(lines));
    this.draft = '';
    this.run('run');
  }
  build() {
    Column({ space: 10 }) {
      NativeSecondaryHeader({ title: NativeUiCatalog.title('websocket'), action: $r('app.string.native_send'),
        disabled: this.busy, onBack: () => { if (!this.busy) NativeUiStore.leaveAdvanced(); },
        onAction: () => this.send() })
      if (this.busy) { LoadingProgress().width(24).height(24) }
      if (this.error !== '') {
        Text(NativeUiErrors.resolve(this.error)).fontSize(12).fontColor($r('app.color.native_error')).maxLines(4)
          .copyOption(CopyOptions.LocalDevice).padding({ left: 16, right: 16 }).width('100%')
      }
      List({ space: NativeUiTheme.LIST_SPACE }) {
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_form_url')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextInput({ text: this.value('url') }).fontSize(14).height(44).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.setValue('url', next))
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Column({ space: 6 }) {
            Text($r('app.string.native_ws_hint')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
            TextArea({ text: this.draft }).height(120).fontSize(13).width('100%')
              .enabled(!this.busy).onChange((next: string) => this.draft = next)
            Button($r('app.string.native_send')).fontSize(13).height(40).borderRadius(20).width('100%')
              .fontColor(this.accent).backgroundColor(this.tint).enabled(!this.busy && this.draft.trim().length > 0)
              .onClick(() => this.send())
          }.alignItems(HorizontalAlign.Start).attributeModifier(this.card)
        }
        ListItem() {
          Text($r('app.string.native_ws_session')).fontSize(13).fontColor($r('app.color.native_muted')).width('100%')
        }
        if (this.received().length === 0) {
          ListItem() {
            Text($r('app.string.native_form_output_empty')).fontSize(13).fontColor($r('app.color.native_muted')).padding(16).width('100%')
          }
        }
        ForEach(this.received(), (message: string, index: number) => {
          ListItem() {
            Text(message).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
              .copyOption(CopyOptions.LocalDevice).width('100%')
          }
        }, (message: string, index: number) => `ws:${this.frameIndex(index)}:${message}`)
      }.layoutWeight(1).width('100%').padding({ left: 16, right: 16, bottom: 16 }).scrollBar(BarState.Off)
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
