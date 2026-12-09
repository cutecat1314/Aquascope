import { NativeUiStore } from './NativeUiStore';
import { NativeActionLabels } from './NativeActionLabels';
import { NativeAdvancedCodec, NativeEditorField, NativeEditorItem, NativeEditorQuery, NativeEditorResult } from './NativeAdvancedModels';
import { NativeUiTheme } from './NativeUiTheme';
import { NativeUiErrors } from './NativeUiErrors';

@Component
export struct NativeJsonTree {
  @Prop readOnly: boolean = false;
  @Prop @Watch('onDocument') document: string = '{}';
  onChange: (value: string) => void = (_: string): void => {};
  @State data: NativeEditorResult = new NativeEditorResult();
  @State value: string = 'null';
  @State nodeKey: string = '';
  @State error: string = '';
  @State busy: boolean = false;
  private active: boolean = false;
  private epoch: number = 0;
  private pending: boolean = false;
  private currentDocument: string = '';
  aboutToAppear(): void { this.active = true; this.currentDocument = this.document; this.run('get'); }
  aboutToDisappear(): void { this.active = false; this.epoch++; }
  private onDocument(): void {
    if (!this.active || this.document === this.currentDocument) return;
    this.currentDocument = this.document; this.epoch++;
    this.data = new NativeEditorResult();
    if (this.busy) this.pending = true;
    else this.run('get');
  }
  private field(id: string): string { return this.data.fields.find((f: NativeEditorField) => f.id === id)?.value ?? ''; }
  private async run(action: string, item: string = '', offset: number = 0): Promise<void> {
    if (this.busy) return; this.busy = true; this.error = '';
    const epoch: number = this.epoch;
    const query = new NativeEditorQuery('jsonTree', action); query.item = item; query.offset = offset;
    const values: NativeEditorField[] = [];
    for (const id of ['document', 'path', 'key', 'value']) {
      const field = new NativeEditorField(); field.id = id;
      field.value = id === 'document' ? this.field(id) || this.document : id === 'path' ? this.field(id) || '[]' : id === 'key' ? this.nodeKey : this.value;
      values.push(field);
    }
    query.fields = values;
    try {
      const data = NativeAdvancedCodec.parse(await NativeUiStore.invoke('structure', JSON.stringify(query)), 'jsonTree');
      if (this.active && epoch === this.epoch) {
        this.data = data; this.value = this.field('value'); this.nodeKey = this.field('key');
        this.currentDocument = this.field('document');
        if (['set','add','delete','rename','up','down'].includes(action)) this.onChange(this.currentDocument);
      }
    } catch (error) { if (this.active && epoch === this.epoch) this.error = (error as Error).message; }
    finally {
      if (this.active) {
        this.busy = false;
        if (this.pending) { this.pending = false; this.run('get'); }
      }
    }
  }
  private label(action: string): ResourceStr {
    switch (action) {
      case 'set': return $r('app.string.native_tree_set');
      case 'add': return $r('app.string.native_tree_add');
      case 'rename': return $r('app.string.native_tree_rename');
      default: return NativeActionLabels.label(action);
    }
  }
  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.field('path') || '[]').fontSize(12).fontColor($r('app.color.native_text')).layoutWeight(1).maxLines(3)
        Button($r('app.string.native_tree_parent')).fontSize(12).enabled(!this.busy && this.field('path') !== '[]').onClick(() => this.run('parent'))
      }.width('100%')
      if (this.error.length > 0) { Text(NativeUiErrors.resolve(this.error)).fontColor($r('app.color.native_error')).fontSize(12) }
      // The page is bounded to 50 nodes, so a plain column avoids both the
      // clipping of a fixed height list and nested scrolling inside a Scroll.
      Column() {
        ForEach(this.data.items, (item: NativeEditorItem) => {
          Text(`${item.title} : ${item.detail}`).fontSize(12).fontColor($r('app.color.native_text')).padding(10).width('100%')
            .accessibilityText(`${item.title} : ${item.detail}`)
            .onClick(() => this.run('open', item.id))
        }, (item: NativeEditorItem) => `${this.field('path')}:${item.id}:${item.title}:${item.detail}`)
      }.width('100%')
      if (this.readOnly && this.data.items.length === 0 && this.error.length === 0) {
        Text(this.field('value')).fontSize(13).fontFamily(NativeUiTheme.MONO).fontColor($r('app.color.native_text'))
          .copyOption(CopyOptions.LocalDevice).padding(10).width('100%')
      }
      if (this.data.total > 50) {
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(18).fontColor([$r('app.color.native_text')])
          }.width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText($r('app.string.native_previous'))
            .enabled(!this.busy && this.data.offset > 0).onClick(() => this.run('get','',Math.max(0,this.data.offset-50)))
          Text(`${this.data.offset + this.data.items.length}/${this.data.total}`).fontSize(12).fontColor($r('app.color.native_muted'))
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([$r('app.color.native_text')])
          }.width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText($r('app.string.native_next'))
            .enabled(!this.busy && this.data.offset + 50 < this.data.total).onClick(() => this.run('get','',this.data.offset+50))
        }
      }
      if (!this.readOnly) {
      TextInput({ text: this.nodeKey, placeholder: $r('app.string.native_tree_key') }).enabled(!this.busy).onChange((v: string) => this.nodeKey = v)
      TextArea({ text: this.value, placeholder: $r('app.string.native_tree_value') }).height(120).fontFamily(NativeUiTheme.MONO).maxLength(524288).enabled(!this.busy).onChange((v: string) => this.value = v)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.data.actions, (action: string) => {
          Button(this.label(action)).fontSize(12).constraintSize({ minHeight: 36 }).borderRadius(18).margin(4)
            .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_text'))
            .enabled(!this.busy).onClick(() => this.run(action))
        })
      }.width('100%')
      }
    }.width('100%').padding(12).borderRadius(12).backgroundColor($r('app.color.native_track'))
  }
}
