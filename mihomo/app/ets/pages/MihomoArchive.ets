/**
 * Data-persistence page: variable extraction and the metadata-only MITM archive.
 *
 * This is the existing archive page, extended in place instead of adding a
 * second page. The archive can grow to 128 MiB, so only a bounded tail is
 * parsed; the full archive stays available through the share/export action.
 */
import { common } from '@kit.AbilityKit';
import {
  ArchivedRecord,
  PERSIST_ARCHIVE_PREVIEW_LIMIT,
  PERSIST_ARCHIVE_TAIL_BYTES,
  PERSIST_DEFAULT_MAX_BYTES,
  PERSIST_MAX_MAX_BYTES,
  PERSIST_MIN_MAX_BYTES,
  PersistArchivePreview,
  PersistRule,
  clearPersistArchive,
  formatBytes,
  loadPersistArchivePreview,
  loadPersistRule,
  persistArchivePath,
  persistArchiveSize,
  savePersistRule
} from '../data/MitmPersist';
import { MITM_SHARE_SHARED, SystemSharePanel } from '../data/MitmShare';
import {
  PersistVar,
  PersistVarApplyResult,
  loadPersistVars,
  savePersistVar
} from '../data/PersistVarStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

function formatArchiveTime(milliseconds: number): string {
  if (!Number.isFinite(milliseconds) || milliseconds <= 0) {
    return '';
  }
  const date = new Date(milliseconds);
  return `${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ` +
    `${pad2(date.getHours())}:${pad2(date.getMinutes())}:${pad2(date.getSeconds())}`;
}

@Entry
@Component
struct MihomoArchive {
  @State mode: string = 'vars';
  @State records: ArchivedRecord[] = [];
  @State queryText: string = '';
  @State summary: string = '归档为空';
  @State notice: string = '';
  @State tailOnly: boolean = false;
  @State input: string = '';
  @State varNotice: string = '';
  @State varNoticeError: boolean = false;
  @State savedJson: string = '';
  @State vars: PersistVar[] = [];
  @State ruleEnabled: boolean = false;
  @State rulePattern: string = '';
  @State ruleMaxText: string = `${PERSIST_DEFAULT_MAX_BYTES}`;
  @State ruleNotice: string = '关闭时不写归档；普通抓包记录仍按 200 条环形保留。';
  private context: common.Context | null = null;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.notice = '页面上下文不可用（页面可能已销毁）';
      this.varNotice = this.notice;
      this.varNoticeError = true;
      return;
    }
    this.context = host;
    this.loadArchive();
    this.loadVars();
    this.loadRule();
  }

  private loadRule(): void {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    const rule: PersistRule = loadPersistRule(ctx.filesDir);
    this.ruleEnabled = rule.enabled;
    this.rulePattern = rule.pattern;
    this.ruleMaxText = `${rule.maxBytes}`;
    this.ruleNotice = rule.enabled
      ? `已开启：匹配 ${rule.pattern} 的请求元数据写入私有归档，不保存 body。`
      : '关闭时不写归档；普通抓包记录仍按 200 条环形保留。';
  }

  private parseRuleMaxBytes(): number {
    const text: string = this.ruleMaxText.trim();
    if (text.length === 0 || !/^[0-9]+$/.test(text)) {
      return -1;
    }
    const value: number = Number(text);
    return Number.isFinite(value) && Number.isSafeInteger(value) ? value : -1;
  }

  /** Saves the rule; the proxy hot-reads it on the next completed exchange. */
  private saveRule(): void {
    const ctx = this.context;
    if (ctx === null) {
      this.ruleNotice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const maxBytes: number = this.parseRuleMaxBytes();
    if (maxBytes < 0) {
      this.ruleNotice = '归档上限必须是非负整数（字节）';
      return;
    }
    const rule: PersistRule = {
      enabled: this.ruleEnabled,
      pattern: this.rulePattern,
      maxBytes: maxBytes
    };
    const result = savePersistRule(ctx.filesDir, rule);
    if (!result.ok) {
      this.ruleNotice = result.error;
      return;
    }
    this.loadRule();
    this.loadArchive();
    this.ruleNotice = this.ruleEnabled
      ? '已保存。代理无需重启，下一条匹配请求按新规则写入。'
      : '已关闭。现有归档保留，后续请求不再写入。';
  }

  private loadArchive(): void {
    const ctx = this.context;
    if (ctx === null) {
      this.notice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    const preview: PersistArchivePreview =
      loadPersistArchivePreview(ctx.filesDir, PERSIST_ARCHIVE_PREVIEW_LIMIT);
    this.records = preview.records;
    this.tailOnly = preview.truncated;
    this.notice = preview.error;
    this.summary = preview.fileBytes === 0
      ? '归档为空'
      : `最近 ${preview.records.length} 条 · ${formatBytes(preview.fileBytes)}` +
        (preview.truncated ? ` · 仅读尾部 ${formatBytes(PERSIST_ARCHIVE_TAIL_BYTES)}` : '');
  }

  private loadVars(): void {
    const ctx = this.context;
    if (ctx === null) {
      return;
    }
    this.vars = loadPersistVars(ctx.filesDir);
  }

  private saveVar(): void {
    const ctx = this.context;
    if (ctx === null) {
      this.varNotice = '页面上下文不可用（页面可能已销毁）';
      this.varNoticeError = true;
      return;
    }
    const result: PersistVarApplyResult = savePersistVar(ctx.filesDir, this.input);
    this.varNotice = result.ok ? '变量已保存。' : result.text;
    this.varNoticeError = !result.ok;
    if (result.ok) {
      this.savedJson = result.text;
      this.input = '';
      this.loadVars();
    }
  }

  private visibleRecords(): ArchivedRecord[] {
    const query: string = this.queryText.trim().toLowerCase();
    if (query.length === 0) {
      return this.records;
    }
    const matched: ArchivedRecord[] = [];
    for (let i = 0; i < this.records.length; i++) {
      const row: ArchivedRecord = this.records[i];
      const haystack: string = `${row.method} ${row.host}${row.path} ${row.status}`.toLowerCase();
      if (haystack.indexOf(query) >= 0) {
        matched.push(row);
      }
    }
    return matched;
  }

  private rowHint(row: ArchivedRecord): string {
    const time: string = formatArchiveTime(row.savedAt);
    const prefix: string = time.length > 0 ? `${time} · ` : '';
    return `${prefix}${row.durationMs}ms · ${row.reqBytes} B → ${row.respBytes} B` +
      (row.truncated ? ' · 已截断' : '');
  }

  private async exportArchive(): Promise<void> {
    const ctx = this.context;
    if (ctx === null) {
      this.notice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (persistArchiveSize(ctx.filesDir) === 0) {
      this.notice = '归档为空，暂时没有可导出的内容。';
      return;
    }
    try {
      const outcome: string = await new SystemSharePanel().show(ctx,
        persistArchivePath(ctx.filesDir), 'aquascope-capture.jsonl');
      this.notice = outcome === MITM_SHARE_SHARED
        ? '归档已分享；私有 archive.jsonl 仍保留。'
        : '已取消分享；归档仍保留在应用私有目录。';
    } catch (err) {
      this.notice = `系统分享不可用，归档仍保留：${(err as Error).message}`;
    }
  }

  private clearArchive(): void {
    const ctx = this.context;
    if (ctx === null) {
      this.notice = '页面上下文不可用（页面可能已销毁）';
      return;
    }
    if (persistArchiveSize(ctx.filesDir) === 0) {
      this.notice = '归档为空，无需清空。';
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '清空持久归档',
      message: '只会删除按规则保存的 archive.jsonl，不影响普通抓包记录、名单或规则。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: Color.Red,
        action: (): void => {
          const cleared: boolean = clearPersistArchive(ctx.filesDir);
          this.loadArchive();
          this.notice = cleared ? '归档已清空，规则保留。' : '清空归档失败，请稍后重试。';
        }
      }
    });
  }

  @Builder
  chip(label: string, primary: boolean, action: () => void) {
    Button(label, { type: ButtonType.Capsule })
      .fontSize(NativeUiTheme.MICRO)
      .height(30)
      .padding({ left: 12, right: 12 })
      .fontColor(primary ? Color.White : $r('app.color.native_text'))
      .backgroundColor(primary ? $r('app.color.native_primary') : $r('app.color.native_track'))
      .onClick(action)
  }

  @Builder
  header() {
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
        Text('数据持久化').fontSize(NativeUiTheme.TITLE_LARGE).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text'))
        Text('变量提取与抓包元数据归档').fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  variableView() {
    Column({ space: 10 }) {
      Column({ space: 8 }) {
        Text('输入变量').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.native_text')).width('100%')
        Text('格式：变量名=pt_key=xxx;pt_pin=xxx;')
          .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).width('100%')
        TextInput({
          text: this.input,
          placeholder: '变量名=pt_key=xxx;pt_pin=xxx;'
        })
          .fontSize(NativeUiTheme.CAPTION)
          .height(44)
          .borderRadius(12)
          .backgroundColor($r('app.color.native_track'))
          .border({ width: 1, color: $r('app.color.native_border') })
          .onChange((value: string) => {
            this.input = value;
          })
        Button('保存变量', { type: ButtonType.Capsule })
          .fontSize(NativeUiTheme.BODY_MEDIUM)
          .fontColor(Color.White)
          .height(40)
          .width('100%')
          .backgroundColor($r('app.color.native_primary'))
          .onClick(() => { this.saveVar(); })
        Text('只做正则提取并写入应用私有目录；不校验 Cookie 有效性，也不修改 varValue。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        if (this.varNotice.length > 0) {
          Text(this.varNotice)
            .fontSize(NativeUiTheme.MICRO)
            .fontColor(this.varNoticeError ? $r('app.color.native_error') : $r('app.color.native_text'))
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.native_track'))
        }
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })

      if (this.savedJson.length > 0) {
        Column({ space: 5 }) {
          Text('最近保存的 JSON').fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_muted')).width('100%')
          Text(this.savedJson).fontSize(NativeUiTheme.CAPTION)
            .fontColor($r('app.color.native_text')).width('100%')
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor($r('app.color.native_tint'))
      }

      Row({ space: 6 }) {
        Text('已保存变量').fontSize(NativeUiTheme.BODY_MEDIUM)
          .fontColor($r('app.color.native_text')).layoutWeight(1)
        Text(`${this.vars.length}`).fontSize(NativeUiTheme.CAPTION)
          .fontColor($r('app.color.native_muted'))
      }.width('100%').alignItems(VerticalAlign.Center)
      if (this.vars.length === 0) {
        Text('尚未保存变量。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      } else {
        List({ space: 8 }) {
          ForEach(this.vars, (row: PersistVar) => {
            ListItem() {
              Column({ space: 3 }) {
                Text(row.varName).fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.native_text')).width('100%')
                Text(row.varValue).fontSize(NativeUiTheme.MICRO)
                  .fontColor($r('app.color.native_muted'))
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
              }
              .width('100%')
              .padding(12)
              .borderRadius(12)
              .backgroundColor($r('app.color.native_surface'))
              .border({ width: 1, color: $r('app.color.native_border') })
            }
          }, (row: PersistVar) => row.varName)
        }
        .layoutWeight(1)
        .width('100%')
      }
    }
    .layoutWeight(1)
    .width('100%')
  }

  @Builder
  archiveView() {
    Column({ space: 10 }) {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('归档规则').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.native_text'))
            Text('按正则匹配请求元数据写入私有归档；不保存请求/响应 body。')
              .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.ruleEnabled })
            .selectedColor($r('app.color.native_primary'))
            .onChange((on: boolean) => {
              this.ruleEnabled = on;
              this.ruleNotice = on ? '开关已打开，点「保存规则」后生效。' : '开关已关闭，点「保存规则」停止写入。';
            })
        }.width('100%').alignItems(VerticalAlign.Center)
        Row({ space: 8 }) {
          TextInput({ text: this.rulePattern, placeholder: '匹配正则，如 ^POST .*example\\.com/' })
            .fontSize(NativeUiTheme.MICRO)
            .height(38)
            .borderRadius(10)
            .backgroundColor($r('app.color.native_track'))
            .border({ width: 1, color: $r('app.color.native_border') })
            .layoutWeight(1)
            .onChange((value: string) => {
              this.rulePattern = value;
            })
          TextInput({ text: this.ruleMaxText, placeholder: '上限字节' })
            .fontSize(NativeUiTheme.MICRO)
            .height(38)
            .width(104)
            .type(InputType.Number)
            .borderRadius(10)
            .backgroundColor($r('app.color.native_track'))
            .border({ width: 1, color: $r('app.color.native_border') })
            .onChange((value: string) => {
              this.ruleMaxText = value;
            })
        }.width('100%').alignItems(VerticalAlign.Center)
        Row({ space: 6 }) {
          Text(`上限 ${formatBytes(PERSIST_MIN_MAX_BYTES)}–${formatBytes(PERSIST_MAX_MAX_BYTES)}（字节）`)
            .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).layoutWeight(1)
          this.chip('保存规则', true, () => { this.saveRule(); })
        }.width('100%').alignItems(VerticalAlign.Center)
        Text(this.ruleNotice).fontSize(NativeUiTheme.MICRO)
          .fontColor(this.ruleNotice.indexOf('失败') >= 0 || this.ruleNotice.indexOf('必须') >= 0
            ? $r('app.color.native_error') : $r('app.color.native_muted'))
          .width('100%')
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(this.summary).fontSize(NativeUiTheme.BODY_MEDIUM)
            .fontColor($r('app.color.native_text')).layoutWeight(1)
          this.chip('刷新', false, () => { this.loadArchive(); })
          this.chip('导出', false, () => { this.exportArchive(); })
          this.chip('清空', false, () => { this.clearArchive(); })
        }.width('100%').alignItems(VerticalAlign.Center)
        Text('归档仅保存请求元数据（方法、URL、状态、头、大小/耗时），不保存请求或响应 body。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
        if (this.notice.length > 0) {
          Text(this.notice).fontSize(NativeUiTheme.MICRO)
            .fontColor(this.notice.indexOf('失败') >= 0 ? $r('app.color.native_error')
              : $r('app.color.native_muted')).width('100%')
        }
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor($r('app.color.native_surface'))
      .border({ width: 1, color: $r('app.color.native_border') })

      Search({ value: this.queryText, placeholder: '筛选：方法、域名、路径或状态码' })
        .height(NativeUiTheme.SEARCH_HEIGHT)
        .backgroundColor($r('app.color.native_surface'))
        .placeholderColor($r('app.color.native_muted'))
        .textFont({ size: NativeUiTheme.BODY_MEDIUM })
        .onChange((value: string) => {
          this.queryText = value;
        })

      if (this.visibleRecords().length === 0) {
        Text(this.records.length === 0
          ? '暂无归档：开启上方归档规则并填写正则，产生匹配请求后会出现在这里。'
          : '没有匹配的归档记录。')
          .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted')).width('100%')
      }

      List({ space: 8 }) {
        ForEach(this.visibleRecords(), (row: ArchivedRecord) => {
          ListItem() {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(`${row.method} ${row.host}`).fontSize(NativeUiTheme.BODY_MEDIUM)
                  .fontColor($r('app.color.native_text'))
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                Text(row.tunneled ? '隧道' : '解密').fontSize(NativeUiTheme.MICRO)
                  .fontColor(row.tunneled ? $r('app.color.native_muted') : $r('app.color.native_success'))
                Text(`${row.status}`).fontSize(NativeUiTheme.MICRO)
                  .fontColor(row.status >= 400 ? $r('app.color.native_error') : $r('app.color.native_success'))
              }.width('100%')
              Text(`${row.path} · ${this.rowHint(row)}`)
                .fontSize(NativeUiTheme.MICRO).fontColor($r('app.color.native_muted'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .padding(12)
            .width('100%')
            .backgroundColor($r('app.color.native_surface'))
            .borderRadius(12)
            .border({ width: 1, color: $r('app.color.native_border') })
          }
        }, (row: ArchivedRecord) => `${row.id}-${row.savedAt}`)
      }
      .layoutWeight(1)
      .width('100%')
    }
    .layoutWeight(1)
    .width('100%')
  }

  build() {
    Column({ space: 10 }) {
      this.header()
      Row({ space: 8 }) {
        this.chip('变量', this.mode === 'vars', () => { this.mode = 'vars'; })
        this.chip('抓包归档', this.mode === 'archive', () => { this.mode = 'archive'; })
      }.width('100%')
      if (this.mode === 'vars') {
        this.variableView()
      } else {
        this.archiveView()
      }
    }
    .padding({ left: NativeUiTheme.PAGE_MARGIN, right: NativeUiTheme.PAGE_MARGIN, top: 8 })
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.native_background'))
  }
}
