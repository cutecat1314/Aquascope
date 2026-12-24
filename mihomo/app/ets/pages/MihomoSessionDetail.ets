/**
 * 会话详情页（三分段：General / Request / Response）。
 *
 * General 渲染请求列表点击时带过来的连接快照——这些字段就是内核 `/connections`
 * 真正给出的内容，页面自己不取数、不推算。
 *
 * Request / Response 读取 MITM 捕获目录里属于该主机的报文（见 MitmRecords：代理可能
 * 运行在 VPN 扩展进程里，只有写到磁盘的记录两个进程都能看到）。没有匹配报文时显示
 * 原因，不渲染任何占位报文；隧道记录如实标注未解密，报文体被保留策略清理时也如实说明。
 */
import { common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { ConnectionRow, formatBytes } from '../data/ConnectionsModel';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { CoreManager } from '../core/CoreManager';
import { MihomoApi } from '../data/MihomoApi';
import { DeviceReloadIo, kernelHomeDir, MAIN_CONFIG_FILE } from '../data/ConfigFiles';
import { applyConfigText, ReloadAttempt } from '../config/ConfigReload';
import { HotReload, loadHotReload } from '../config/HotReload';
import { buildQuickRuleForHost, prependCustomRuleToYaml } from '../data/CustomRuleModel';
import {
  CONNECTION_FAVORITES_LIMIT,
  hasFavorite,
  loadFavorites,
  saveFavorites,
  toggleFavorite
} from '../data/ConnectionLibrary';
import {
  BODY_KIND_ERROR,
  MITM_BODY_PREVIEW_LIMIT,
  MITM_EXPORT_BODY_LIMIT,
  MitmBodyPreview,
  MitmRecord,
  bodyCaption,
  bodyKindBadge,
  bodyNotice,
  nextPreviewBudget,
  recordBodyPreview
} from '../data/MitmApi';
import {
  bodyFile,
  formatClock,
  headerLines,
  loadRecordsFromDisk,
  matchRecords,
  MITM_RECORD_LIMIT,
  parseQueryParams,
  recordLabel,
  tlsMetadataLines
} from '../data/MitmRecords';
import { NativeUiStore } from '../../nativeui/NativeUiStore';

/** Router payload: plain fields only, so the router carries it without a class instance. */
export interface SessionDetailParams {
  id: string;
  host: string;
  network: string;
  type: string;
  sourceIp: string;
  destinationIp: string;
  process: string;
  upload: number;
  download: number;
  startedAt: string;
  duration: string;
  chains: string;
  rule: string;
}

const SEGMENTS: string[] = ['General', 'Request', 'Response'];

function blankParams(): SessionDetailParams {
  return {
    id: '',
    host: '—',
    network: '—',
    type: '—',
    sourceIp: '—',
    destinationIp: '—',
    process: '—',
    upload: 0,
    download: 0,
    startedAt: '—',
    duration: '—',
    chains: '—',
    rule: '—'
  };
}

function textOr(value: Object | undefined, fallback: string): string {
  return typeof value === 'string' && value.length > 0 ? value : fallback;
}

function numberOr(value: Object | undefined): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : 0;
}

@Entry
@Component
struct MihomoSessionDetail {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State segment: number = 0;
  @State row: SessionDetailParams = blankParams();
  @State records: MitmRecord[] = [];
  @State loaded: boolean = false;
  @State loadError: string = '';
  @State selected: number = 0;
  @State reqPreview: MitmBodyPreview = new MitmBodyPreview();
  @State respPreview: MitmBodyPreview = new MitmBodyPreview();
  @State reqPreviewLimit: number = MITM_BODY_PREVIEW_LIMIT;
  @State respPreviewLimit: number = MITM_BODY_PREVIEW_LIMIT;
  @State copyNotice: string = '';
  @State ruleActionNote: string = '';
  @State favorite: boolean = false;
  private previewKey: string = '';
  private filesDir: string = '';

  aboutToAppear(): void {
    const raw: Object | undefined = this.getUIContext().getRouter().getParams();
    if (raw !== undefined && raw !== null) {
      // A router payload can be missing or partial (deep link, restored page), so every
      // field falls back instead of rendering `undefined`.
      const params = raw as Record<string, Object>;
      this.row = {
        id: textOr(params['id'], ''),
        host: textOr(params['host'], '—'),
        network: textOr(params['network'], '—'),
        type: textOr(params['type'], '—'),
        sourceIp: textOr(params['sourceIp'], '—'),
        destinationIp: textOr(params['destinationIp'], '—'),
        process: textOr(params['process'], '—'),
        upload: numberOr(params['upload']),
        download: numberOr(params['download']),
        startedAt: textOr(params['startedAt'], '—'),
        duration: textOr(params['duration'], '—'),
        chains: textOr(params['chains'], '—'),
        rule: textOr(params['rule'], '—')
      };
    }
    this.loadRecords();
    this.loadFavorite();
  }

  private loadFavorite(): void {
    try {
      const host = this.getUIContext().getHostContext();
      this.filesDir = host === undefined ? '' : host.filesDir;
      if (this.filesDir.length === 0) {
        this.favorite = false;
        return;
      }
      const loaded = loadFavorites(this.filesDir);
      this.favorite = loaded.ok && hasFavorite(loaded.state, this.row.id);
    } catch (_) {
      this.favorite = false;
    }
  }

  private connectionRow(): ConnectionRow {
    return {
      id: this.row.id,
      network: this.row.network,
      type: this.row.type,
      host: this.row.host,
      sourceIp: this.row.sourceIp,
      destinationIp: this.row.destinationIp,
      process: this.row.process,
      upload: this.row.upload,
      download: this.row.download,
      startedAt: this.row.startedAt,
      duration: this.row.duration,
      chains: this.row.chains,
      rule: this.row.rule
    };
  }

  /** Pins or unpins this exact kernel row; a malformed file is left untouched. */
  private toggleSaved(): void {
    if (this.row.id.length === 0 || this.filesDir.length === 0) {
      return;
    }
    const loaded = loadFavorites(this.filesDir);
    if (!loaded.ok) {
      return;
    }
    const next = toggleFavorite(loaded.state, this.connectionRow(), Date.now(), CONNECTION_FAVORITES_LIMIT);
    if (saveFavorites(this.filesDir, next).ok) {
      this.favorite = hasFavorite(next, this.row.id);
    }
  }

  private async addQuickRoutingRule(target: string): Promise<void> {
    const built = buildQuickRuleForHost(this.row.host, target);
    if (!built.ok) {
      this.ruleActionNote = built.reason;
      return;
    }
    const host = this.getUIContext().getHostContext();
    if (host === undefined) {
      this.ruleActionNote = '页面上下文不可用';
      return;
    }
    const ctx = host as common.UIAbilityContext;
    const home = kernelHomeDir(ctx.filesDir);
    const mainPath = `${home}/${MAIN_CONFIG_FILE}`;
    const io = new DeviceReloadIo();
    let current = '';
    try {
      current = io.readText(mainPath);
    } catch (_) {
      this.ruleActionNote = '请先启动内核生成配置文件';
      return;
    }
    const nextYaml = prependCustomRuleToYaml(current, built.line);
    const hot: HotReload = await loadHotReload(ctx);
    const secret = await loadControllerSecret(ctx);
    const api = new MihomoApi(CONTROLLER_ENDPOINT_PORT, secret);
    const reload = async (path: string): Promise<ReloadAttempt> => {
      if (CoreManager.getInstance().isInitialized()) {
        const err = await CoreManager.getInstance().reloadConfigFile(ctx, path);
        return { ok: err.length === 0, status: err.length === 0 ? 204 : 400, error: err };
      }
      const res = await api.reloadConfig(path);
      return { ok: res.ok, status: res.status, error: res.error };
    };
    this.ruleActionNote = '正在写入并热加载规则…';
    const outcome = await applyConfigText(io, home, MAIN_CONFIG_FILE, nextYaml, reload,
      hot.ok ? hot.options : undefined);
    if (!outcome.ok) {
      this.ruleActionNote = `添加失败：${outcome.error}`;
      return;
    }
    this.ruleActionNote = `已生效：${built.line}`;
    try {
      this.getUIContext().getPromptAction().showToast({ message: `已添加规则 ${built.line}`, duration: 1800 });
    } catch (_) {}
  }

  /** 读取捕获目录里的报文；目录不存在按“没有报文”处理，读取异常才记为错误。 */
  private loadRecords(): void {
    try {
      const host = this.getUIContext().getHostContext();
      if (host === undefined || host.filesDir.length === 0) {
        throw new Error('页面上下文不可用（页面可能已销毁）');
      }
      this.records = loadRecordsFromDisk(host.filesDir, MITM_RECORD_LIMIT);
      this.loadError = '';
    } catch (err) {
      this.records = [];
      this.loadError = err instanceof Error ? err.message : String(err);
    }
    this.loaded = true;
    this.selected = 0;
    this.refreshPreviews();
  }

  private matched(): MitmRecord[] {
    return matchRecords(this.records, this.row.host);
  }

  private current(): MitmRecord | null {
    const list = this.matched();
    if (this.selected < 0 || this.selected >= list.length) {
      return null;
    }
    return list[this.selected];
  }

  /** 报文体预览按选中记录缓存，避免在渲染过程中反复读文件。 */
  private refreshPreviews(): void {
    const record = this.current();
    const key = record === null ? '' : record.id;
    if (key === this.previewKey) {
      return;
    }
    this.previewKey = key;
    this.reqPreviewLimit = MITM_BODY_PREVIEW_LIMIT;
    this.respPreviewLimit = MITM_BODY_PREVIEW_LIMIT;
    this.copyNotice = '';
    if (record === null) {
      this.reqPreview = new MitmBodyPreview();
      this.respPreview = new MitmBodyPreview();
      return;
    }
    this.reqPreview = recordBodyPreview(record, 'request', this.reqPreviewLimit);
    this.respPreview = recordBodyPreview(record, 'response', this.respPreviewLimit);
  }

  private expandPreview(kind: string): void {
    const record = this.current();
    if (record === null) {
      return;
    }
    if (kind === 'request') {
      this.reqPreviewLimit = nextPreviewBudget(this.reqPreviewLimit);
      this.reqPreview = recordBodyPreview(record, 'request', this.reqPreviewLimit);
    } else {
      this.respPreviewLimit = nextPreviewBudget(this.respPreviewLimit);
      this.respPreview = recordBodyPreview(record, 'response', this.respPreviewLimit);
    }
  }

  private previewLimit(kind: string): number {
    return kind === 'request' ? this.reqPreviewLimit : this.respPreviewLimit;
  }

  private copyBody(kind: string): void {
    const text: string = this.bodyText(kind);
    if (text.length === 0) {
      return;
    }
    void NativeUiStore.invoke('copyText', text).then((ok: boolean) => {
      const side: string = kind === 'request' ? '请求体' : '响应体';
      this.copyNotice = ok ? `已复制${side}` : `复制${side}失败`;
    });
  }

  private copyDecoded(kind: string): void {
    const blocks: Array<string> = this.preview(kind).decoded;
    if (blocks.length === 0) {
      return;
    }
    void NativeUiStore.invoke('copyText', blocks.join('\n\n')).then((ok: boolean) => {
      this.copyNotice = ok ? '已复制内嵌解码内容' : '复制内嵌解码失败';
    });
  }

  private queryLines(): string[] {
    const record = this.current();
    if (record === null || record.tunneled) {
      return [];
    }
    return parseQueryParams(record.path);
  }

  private select(index: number): void {
    this.selected = index;
    this.refreshPreviews();
  }

  private mitmSummary(): string {
    if (!this.loaded) {
      return '读取中…';
    }
    if (this.loadError.length > 0) {
      return '读取失败';
    }
    const count = this.matched().length;
    if (count === 0) {
      return this.records.length === 0 ? '捕获目录为空' : '无匹配';
    }
    return `${count} 条匹配`;
  }

  private emptyReason(): string {
    if (this.records.length === 0) {
      return '捕获目录里还没有 MITM 报文：代理未启动、域名不在解密列表，或报文已被保留策略清理。';
    }
    return `捕获目录有 ${this.records.length} 条报文，但没有一条属于 ${this.row.host}：该连接未被解密（域名不在列表或走了隧道），或报文已被清理。`;
  }

  private headline(kind: string): string {
    const record = this.current();
    if (record === null) {
      return '—';
    }
    if (record.tunneled || record.method === 'CONNECT') {
      return recordLabel(record);
    }
    if (kind === 'request') {
      return `${record.method.length > 0 ? record.method : '—'} ${record.path.length > 0 ? record.path : '/'}`;
    }
    return record.status > 0 ? `${record.status}` : '—（无状态码）';
  }

  private timing(): string {
    const record = this.current();
    if (record === null) {
      return '—';
    }
    return `${formatClock(record.startedAt)} · ${record.durationMs} ms`;
  }

  private bytesFor(kind: string): string {
    const record = this.current();
    if (record === null) {
      return '—';
    }
    return formatBytes(kind === 'request' ? record.reqBytes : record.respBytes, true);
  }

  private headerLinesFor(kind: string): string[] {
    const record = this.current();
    if (record === null || record.tunneled) {
      return [];
    }
    return headerLines(kind === 'request' ? record.reqHeaders : record.respHeaders);
  }

  private headerNote(kind: string): string {
    const record = this.current();
    if (record === null) {
      return '—';
    }
    if (record.tunneled) {
      return '隧道记录没有报文头（连接未解密）。';
    }
    return kind === 'request' ? '该请求没有报文头。' : '该响应没有报文头。';
  }

  private preview(kind: string): MitmBodyPreview {
    return kind === 'request' ? this.reqPreview : this.respPreview;
  }

  private bodyText(kind: string): string {
    return this.preview(kind).text;
  }

  private bodyNote(kind: string): string {
    const record = this.current();
    if (record === null) {
      return '';
    }
    if (record.tunneled) {
      return '隧道记录没有报文体（连接未解密）。';
    }
    if (bodyFile(record, kind).length === 0) {
      return kind === 'request' ? '该请求没有报文体。' : '该响应没有报文体。';
    }
    const preview = this.preview(kind);
    if (preview.kind === BODY_KIND_ERROR) {
      return bodyNotice(preview, '');
    }
    const notes: string[] = [];
    const notice = bodyNotice(preview, '报文体为空。');
    if (notice.length > 0) {
      notes.push(notice);
    }
    const caption = bodyCaption(preview);
    if (caption.length > 0) {
      notes.push(caption);
    }
    if (record.truncated) {
      notes.push('报文体在代理侧已被截断（超过上限），以上为截断后的内容。');
    }
    return notes.join(' · ');
  }

  private errorText(): string {
    const record = this.current();
    return record === null || record.error === undefined ? '' : record.error;
  }

  /**
   * 选中记录的解密证据：双向 HTTP 协议与两段 TLS 的协商结果；客户端拒绝代理证书时
   * 是它发来的 ClientHello。旧记录没有这些字段，返回空列表，页面不补猜。
   */
  private tlsLines(): string[] {
    const record = this.current();
    if (record === null) {
      return [];
    }
    return tlsMetadataLines(record);
  }

  @Builder
  section(title: string) {
    Text(title).fontSize(13).fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.native_muted')).width('100%').margin({ top: 4 })
  }

  @Builder
  field(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label).fontSize(13).fontColor($r('app.color.native_muted')).width(96)
      Text(value).fontSize(13).fontColor($r('app.color.native_text')).layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .backgroundColor($r('app.color.native_surface'))
  }

  @Builder
  lineRow(text: string) {
    Text(text).fontSize(12).fontColor($r('app.color.native_text')).width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(8)
      .backgroundColor($r('app.color.native_surface'))
  }

  /** Request / Response 分段：kind 为 `request` 或 `response`（字面量，状态变化靠 if 分支重算）。 */
  @Builder
  messageView(kind: string) {
    Scroll() {
      Column({ space: 8 }) {
        if (!this.loaded) {
          Text('正在读取 MITM 报文…').fontSize(13).fontColor($r('app.color.native_muted'))
        } else if (this.loadError.length > 0) {
          Text(`读取 MITM 报文失败：${this.loadError}`).fontSize(13).fontColor('#B91C1C')
        } else if (this.matched().length === 0) {
          Text(kind === 'request' ? '无请求报文' : '无响应报文')
            .fontSize(15).fontColor($r('app.color.native_text'))
          Text(this.emptyReason())
            .fontSize(12).fontColor($r('app.color.native_muted')).textAlign(TextAlign.Center)
        } else {
          if (this.matched().length > 1) {
            this.section(`该主机有 ${this.matched().length} 条报文，点选一条查看`)
            ForEach(this.matched(), (item: MitmRecord, index: number) => {
              Text(`${formatClock(item.startedAt)}  ${recordLabel(item)}`)
                .fontSize(12)
                .fontColor(this.selected === index ? this.accent : $r('app.color.native_text'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                .borderRadius(8)
                .backgroundColor($r('app.color.native_surface'))
                .onClick(() => {
                  this.select(index);
                })
            }, (item: MitmRecord, index: number) => `${item.id}-${index}-${this.selected === index}`)
          }
          this.section(kind === 'request' ? '请求' : '响应')
          this.field(kind === 'request' ? '请求行' : '状态', this.headline(kind))
          this.field('时间 / 耗时', this.timing())
          this.field('字节', this.bytesFor(kind))
          if (this.tlsLines().length > 0) {
            this.section('解密信息')
            ForEach(this.tlsLines(), (line: string, index: number) => {
              this.lineRow(line)
            }, (line: string, index: number) => `${index}-${line}`)
          }
          if (kind === 'request' && this.queryLines().length > 0) {
            this.section(`Query 参数 (${this.queryLines().length})`)
            ForEach(this.queryLines(), (line: string, index: number) => {
              this.lineRow(line)
            }, (line: string, index: number) => `q-${index}-${line}`)
          }
          this.section('报文头')
          if (this.headerLinesFor(kind).length === 0) {
            this.lineRow(this.headerNote(kind))
          } else {
            ForEach(this.headerLinesFor(kind), (line: string, index: number) => {
              this.lineRow(line)
            }, (line: string, index: number) => `${index}-${line}`)
          }
          Row({ space: 6 }) {
            Text(bodyKindBadge(this.preview(kind).kind).length > 0
              ? `报文体 · ${bodyKindBadge(this.preview(kind).kind)}`
              : '报文体')
              .fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.native_muted'))
            Blank()
            if (this.preview(kind).truncated && this.previewLimit(kind) < MITM_EXPORT_BODY_LIMIT) {
              Button('展开更多', { type: ButtonType.Capsule }).height(28).fontSize(11)
                .backgroundColor($r('app.color.native_surface')).fontColor(this.accent)
                .onClick(() => { this.expandPreview(kind); })
            }
            if (this.bodyText(kind).length > 0) {
              Button('复制', { type: ButtonType.Capsule }).height(28).fontSize(11)
                .backgroundColor($r('app.color.native_surface')).fontColor($r('app.color.native_text'))
                .onClick(() => { this.copyBody(kind); })
            }
          }.width('100%').alignItems(VerticalAlign.Center).margin({ top: 4 })
          if (this.copyNotice.length > 0) {
            Text(this.copyNotice).fontSize(11).fontColor(this.accent).width('100%')
          }
          if (this.bodyText(kind).length > 0) {
            Text(this.bodyText(kind))
              .fontSize(12).fontColor($r('app.color.native_text')).fontFamily('monospace').width('100%')
              .padding(12).borderRadius(8).backgroundColor($r('app.color.native_surface'))
          }
          if (this.preview(kind).decoded.length > 0) {
            Row({ space: 6 }) {
              Text(`内嵌解码 (${this.preview(kind).decoded.length})`)
                .fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_muted'))
              Blank()
              Button('复制解码', { type: ButtonType.Capsule }).height(28).fontSize(11)
                .backgroundColor($r('app.color.native_surface')).fontColor($r('app.color.native_text'))
                .onClick(() => { this.copyDecoded(kind); })
            }.width('100%').alignItems(VerticalAlign.Center).margin({ top: 4 })
            ForEach(this.preview(kind).decoded, (block: string, index: number) => {
              Text(block)
                .fontSize(12).fontColor($r('app.color.native_text')).fontFamily('monospace').width('100%')
                .padding(12).borderRadius(8).backgroundColor($r('app.color.native_surface'))
            }, (block: string, index: number) => `dec-${kind}-${index}-${block.length}`)
          }
          if (this.bodyNote(kind).length > 0) {
            Text(this.bodyNote(kind)).fontSize(11).fontColor($r('app.color.native_muted')).width('100%')
          }
          if (this.errorText().length > 0) {
            Text(`代理记录的错误：${this.errorText()}`).fontSize(11).fontColor('#B91C1C').width('100%')
          }
        }
      }
      .width('100%')
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.Top)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([$r('app.color.native_text')])
        }
        .width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText('返回')
        .onClick(() => this.getUIContext().getRouter().back())
        Text(this.row.host).fontSize(18).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.native_text')).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.star')).fontSize(20)
            .fontColor([this.favorite ? this.accent : $r('app.color.native_muted')])
        }
        .width(40).height(40).backgroundColor(Color.Transparent)
        .enabled(this.row.id.length > 0)
        .accessibilityText(this.favorite ? '取消收藏' : '收藏')
        .onClick(() => this.toggleSaved())
      }.width('100%').alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        ForEach(SEGMENTS, (item: string, index: number) => {
          Button(item, { type: ButtonType.Capsule })
            .fontSize(13)
            .fontWeight(this.segment === index ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.segment === index ? Color.White : $r('app.color.native_text'))
            .backgroundColor(this.segment === index ? this.accent : $r('app.color.native_surface'))
            .height(34)
            .layoutWeight(1)
            .onClick(() => {
              this.segment = index;
            })
        }, (item: string, index: number) => `${item}-${this.segment === index}`)
      }.width('100%')

      if (this.segment === 0) {
        Scroll() {
          Column({ space: 8 }) {
            this.section('生命周期')
            this.field('开始时间', this.row.startedAt)
            this.field('持续时间', this.row.duration)
            this.section('目的地')
            this.field('Host', this.row.host)
            this.field('源 IP', this.row.sourceIp)
            this.field('目标 IP', this.row.destinationIp)
            this.section('流量')
            this.field('上行', formatBytes(this.row.upload, true))
            this.field('下行', formatBytes(this.row.download, true))
            this.section('路由')
            this.field('规则', this.row.rule)
            this.field('链', this.row.chains)
            this.field('进程', this.row.process)
            this.field('网络 / 类型', `${this.row.network} / ${this.row.type}`)
            this.section('快捷分流规则')
            Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
              Button('走代理 (PROXY)', { type: ButtonType.Capsule }).fontSize(12).height(32)
                .fontColor(Color.White).backgroundColor(this.accent)
                .onClick(() => { void this.addQuickRoutingRule('PROXY'); })
              Button('走直连 (DIRECT)', { type: ButtonType.Capsule }).fontSize(12).height(32)
                .fontColor($r('app.color.native_text')).backgroundColor($r('app.color.native_surface'))
                .onClick(() => { void this.addQuickRoutingRule('DIRECT'); })
              Button('拦截 (REJECT)', { type: ButtonType.Capsule }).fontSize(12).height(32)
                .fontColor($r('app.color.native_error')).backgroundColor($r('app.color.native_surface'))
                .onClick(() => { void this.addQuickRoutingRule('REJECT'); })
            }.width('100%')
            if (this.ruleActionNote.length > 0) {
              Text(this.ruleActionNote).fontSize(12).fontColor(this.accent).width('100%')
            }
            this.section('MITM 报文')
            this.field('匹配', this.mitmSummary())
            this.section('标识')
            this.field('连接 ID', this.row.id.length > 0 ? this.row.id : '—')
          }
          .width('100%')
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.Top)
      } else if (this.segment === 1) {
        this.messageView('request')
      } else {
        this.messageView('response')
      }
    }
    .padding(12)
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.native_background'))
  }
}
