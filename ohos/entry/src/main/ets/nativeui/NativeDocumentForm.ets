import { NativeFormCodec, NativeFormSpec } from './NativeFormCodec';
import { NativeCodeEditor } from './NativeCodeEditor';
import { NativeFormLabels } from './NativeFormLabels';
import { NativeUiTheme } from './NativeUiTheme';

@Observed
class NativeFormValue {
  spec: NativeFormSpec;
  value: string;
  invalid: boolean = false;
  constructor(spec: NativeFormSpec, value: string) { this.spec = spec; this.value = value; }
}

@Component
struct NativeDocumentRow {
  @ObjectLink row: NativeFormValue;
  @Prop disabled: boolean = false;
  onChange: (value: string) => void = (_: string): void => {};
  onAction: (action: string) => void = (_: string): void => {};
  private choices(): string[] {
    return this.row.spec.choices.includes(this.row.value) ? this.row.spec.choices : [this.row.value, ...this.row.spec.choices];
  }
  private choiceTitle(value: string): string {
    const title = value === '' && this.row.spec.path[this.row.spec.path.length-1] === 'method' ?
      $r('app.string.native_form_all_methods') : NativeFormLabels.choice(value);
    try {
      if (typeof title === 'string') return title;
      return this.getUIContext().getHostContext()?.resourceManager.getStringSync(title.id) ?? value;
    } catch (_) {}
    return value;
  }
  build() {
    Column({ space: 8 }) {
      if (['group','collection','pairs','entry'].includes(this.row.spec.kind)) {
        Row({ space: 6 }) {
          Text(this.row.spec.title).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_text')).layoutWeight(1)
          if (this.row.spec.kind === 'collection' || this.row.spec.kind === 'pairs') {
            Button($r('app.string.native_forms_add')).fontSize(NativeUiTheme.CAPTION)
              .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL)
              .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_text'))
              .enabled(!this.disabled).onClick(() => this.onAction('add'))
          } else if (this.row.spec.kind === 'entry') {
            if (Number.isInteger(this.row.spec.index)) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.arrow_up')).fontSize(18).fontColor([$r('app.color.native_text')])
              }.width(NativeUiTheme.TOUCH_MIN).height(NativeUiTheme.TOUCH_MIN).backgroundColor(Color.Transparent)
                .accessibilityText($r('app.string.native_move_up'))
                .enabled(!this.disabled).onClick(() => this.onAction('up'))
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.arrow_down')).fontSize(18).fontColor([$r('app.color.native_text')])
              }.width(NativeUiTheme.TOUCH_MIN).height(NativeUiTheme.TOUCH_MIN).backgroundColor(Color.Transparent)
                .accessibilityText($r('app.string.native_move_down'))
                .enabled(!this.disabled).onClick(() => this.onAction('down'))
            }
            Button($r('app.string.native_delete')).fontSize(NativeUiTheme.CAPTION)
              .constraintSize({ minHeight: NativeUiTheme.TOUCH_MIN }).borderRadius(NativeUiTheme.RADIUS_PILL)
              .backgroundColor($r('app.color.native_track')).fontColor($r('app.color.native_text'))
              .enabled(!this.disabled).onClick(() => this.onAction('delete'))
          }
        }.width('100%')
      } else if (this.row.spec.kind === 'bool') {
        Row({ space: 12 }) {
          Text(this.row.spec.title).fontSize(14).fontColor($r('app.color.native_text')).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.row.value === 'true' }).enabled(!this.disabled)
            .onChange((value: boolean) => { if (String(value) !== this.row.value) this.onChange(String(value)); })
        }.width('100%').constraintSize({ minHeight: 40 })
      } else {
        Text(this.row.spec.title).fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.native_muted')).width('100%')
        if (this.row.spec.kind === 'choice' || this.row.spec.kind === 'numericChoice') {
          Select(this.choices().map((value: string) => ({ value: this.choiceTitle(value) } as SelectOption)))
            .value(this.choiceTitle(this.row.value)).selected(Math.max(0, this.choices().indexOf(this.row.value)))
            .enabled(!this.disabled).onSelect((index: number) => {
              const value: string = this.choices()[index];
              if (value !== this.row.value) this.onChange(value);
            })
        } else if (this.row.spec.kind === 'code') {
          NativeCodeEditor({ source: this.row.value, disabled: this.disabled, onChange: (value: string) => this.onChange(value) })
        } else if (this.row.spec.kind === 'multiline' || this.row.spec.kind === 'lines') {
          TextArea({ text: this.row.value }).height(100).fontSize(14).maxLength(65536).enabled(!this.disabled)
            .onChange((value: string) => this.onChange(value))
        } else {
          TextInput({ text: this.row.value }).fontSize(14).height(44).enabled(!this.disabled)
            .type(this.row.spec.kind === 'secret' ? InputType.Password : this.row.spec.path[this.row.spec.path.length-1] === 'failureRate' ? InputType.NUMBER_DECIMAL : ['port','optionalPort','number'].includes(this.row.spec.kind) ? InputType.Number : InputType.Normal).maxLength(8192)
            .onChange((value: string) => { if (value !== this.row.value) this.onChange(value); })
        }
      }
      if (this.row.invalid) { Text($r('app.string.native_form_invalid')).fontSize(12).fontColor($r('app.color.native_error')).width('100%') }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 10, bottom: 10, left: Math.min(this.row.spec.level * 8, 24) })
      .border({ width: { bottom: 0.5 }, color: $r('app.color.native_border') })
  }
}

@Component
export struct NativeDocumentForm {
  @Prop @Watch('reload') document: string = '{}';
  @Prop feature: string = '';
  @Prop disabled: boolean = false;
  onChange: (value: string) => void = (_: string): void => {};
  onValidity: (valid: boolean) => void = (_: boolean): void => {};
  @State rows: NativeFormValue[] = [];
  @State invalid: boolean = false;
  @State revision: number = 0;
  private current: string = '{}';
  aboutToAppear(): void { this.reload(); }
  private reload(): void {
    if (this.document === this.current && this.rows.length > 0) return;
    this.current = this.document;
    this.loadRows();
  }
  private loadRows(): void {
    try {
      this.rows = NativeFormCodec.rows(this.current, this.feature).map((spec: NativeFormSpec) => new NativeFormValue(spec, NativeFormCodec.read(this.current, spec)));
      this.invalid = !NativeFormCodec.valid(this.current,this.feature); this.onValidity(!this.invalid);
    } catch (_) { this.invalid = true; this.rows = []; this.onValidity(false); }
    this.revision++;
  }
  private change(row: NativeFormValue, value: string): void {
    row.value = value;
    try {
      const next = NativeFormCodec.write(this.current, this.feature, row.spec.id, value);
      if (row.spec.kind === 'pairKey') {
        const oldPath = [...row.spec.path];
        for (const item of this.rows) {
          if (oldPath.every((key: string, index: number) => item.spec.path[index] === key)) {
            item.spec.path = [...oldPath.slice(0,-1),value,...item.spec.path.slice(oldPath.length)];
            item.spec.id = JSON.stringify(item.spec.path) + (item.spec.kind === 'entry' ? ':entry' : item.spec.kind === 'pairKey' ? ':key' : '');
          }
        }
      }
      this.current = next;
      row.invalid = false; this.onChange(this.current);
    } catch (_) { row.invalid = true; }
    this.invalid = this.rows.some((item: NativeFormValue) => item.invalid) || !NativeFormCodec.valid(this.current,this.feature);
    this.onValidity(!this.invalid);
  }
  private action(row: NativeFormValue, action: string): void {
    if (this.invalid || this.disabled) return;
    try {
      this.current = NativeFormCodec.mutate(this.current,this.feature,row.spec.id,action);
      this.onChange(this.current); this.loadRows();
    } catch (_) { this.invalid = true; this.onValidity(false); }
  }
  build() {
    Column({ space: 8 }) {
      Text($r('app.string.native_forms_saved_hint')).fontSize(12).fontColor($r('app.color.native_muted')).width('100%')
      if (this.invalid && this.rows.length === 0) { Text($r('app.string.native_forms_malformed')).fontSize(12).fontColor($r('app.color.native_error')) }
      if (this.invalid && this.rows.length > 0) { Text($r('app.string.native_form_invalid')).fontSize(12).fontColor($r('app.color.native_error')) }
        ForEach(this.rows, (row: NativeFormValue) => {
          NativeDocumentRow({ row: row, disabled: this.disabled, onChange: (value: string) => this.change(row, value),
            onAction: (action: string) => this.action(row,action) })
        }, (row: NativeFormValue) => `${this.feature}:${row.spec.id}:${this.revision}`)
    }.alignItems(HorizontalAlign.Start).width('100%')
  }
}
