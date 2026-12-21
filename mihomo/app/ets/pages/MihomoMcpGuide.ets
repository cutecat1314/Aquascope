/**
 * Pure-ArkTS MCP connection assistant page.
 *
 * Shows the loopback controller port (9090), MITM read-only admin port (8898),
 * masked secret with one-tap copy, `hdc fport` commands and a ready-to-paste
 * `mcpServers` JSON snippet for desktop AI clients.
 */
import { common } from '@kit.AbilityKit';
import { NativeSecondaryHeader } from '../../nativeui/NativeSecondaryHeader';
import { NativeUiStore } from '../../nativeui/NativeUiStore';
import { NativeUiTheme } from '../../nativeui/NativeUiTheme';
import { CONTROLLER_ENDPOINT_PORT, loadControllerSecret } from '../core/MihomoController';
import { MITM_ADMIN_PORT } from '../data/MitmApi';

@Component
export struct MihomoMcpGuide {
  @StorageLink('nativeUiAccent') accent: string = '#FF4A6CF7';
  @State secret: string = '';
  @State revealed: boolean = false;
  @State notice: string = '';
  private context: common.Context | null = null;

  aboutToAppear(): void {
    try {
      const host = this.getUIContext().getHostContext();
      this.context = host === undefined ? null : host;
    } catch (_) {
      this.context = null;
    }
    this.loadSecret();
  }

  private async loadSecret(): Promise<void> {
    if (this.context === null) {
      return;
    }
    try {
      this.secret = await loadControllerSecret(this.context);
    } catch (_) {
      this.secret = '';
    }
  }

  private maskedSecret(): string {
    if (this.secret.length === 0) {
      return '（启动 VPN 后自动生成）';
    }
    if (this.revealed) {
      return this.secret;
    }
    const tail: string = this.secret.length > 6 ? this.secret.substring(this.secret.length - 6) : '***';
    return `••••••••••••••••${tail}`;
  }

  private fportCommands(): string {
    return `hdc fport tcp:${CONTROLLER_ENDPOINT_PORT} tcp:${CONTROLLER_ENDPOINT_PORT}\n` +
      `hdc fport tcp:${MITM_ADMIN_PORT} tcp:${MITM_ADMIN_PORT}`;
  }

  private clientConfigSnippet(): string {
    const token: string = this.secret.length > 0 ? this.secret : '<YOUR_SECRET>';
    const lines: string[] = [
      '{',
      '  "mcpServers": {',
      '    "aquascope": {',
      '      "command": "node",',
      '      "args": ["mcp/dist/index.js"],',
      '      "env": {',
      `        "AQUASCOPE_CONTROLLER_URL": "http://127.0.0.1:${CONTROLLER_ENDPOINT_PORT}",`,
      `        "AQUASCOPE_MITM_ADMIN_URL": "http://127.0.0.1:${MITM_ADMIN_PORT}",`,
      `        "AQUASCOPE_CONTROLLER_SECRET": ${JSON.stringify(token)}`,
      '      }',
      '    }',
      '  }',
      '}'
    ];
    return lines.join('\n');
  }

  private async copy(label: string, text: string): Promise<void> {
    const ok: boolean = await NativeUiStore.invoke('copyText', text);
    this.notice = ok ? `已复制${label}` : `复制${label}失败`;
  }

  build() {
    Column({ space: 8 }) {
      NativeSecondaryHeader({
        title: 'MCP 智能体连接',
        onBack: () => NativeUiStore.leaveAdvanced()
      })
      List() {
        ListItem() {
          Column({ space: 12 }) {
            Column({ space: 6 }) {
              Text('14 项只读/代理 MCP 工具').fontSize(NativeUiTheme.CARD_TITLE).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text'))
              Text('支持 Claude / Cursor / Antigravity 等 MCP 客户端通过 USB 端口转发控制 mihomo 节点测速、查看规则与连接，并直接查询 MITM 脱敏抓包记录与正文预览。')
                .fontSize(NativeUiTheme.BODY_MEDIUM).fontColor($r('app.color.native_muted')).lineHeight(20)
            }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
              .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)

            Column({ space: 8 }) {
              Text('回环端点与密钥').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text'))
              Text(`内核控制口：127.0.0.1:${CONTROLLER_ENDPOINT_PORT}\nMITM 只读管理口：127.0.0.1:${MITM_ADMIN_PORT}`)
                .fontSize(NativeUiTheme.CAPTION).fontFamily(NativeUiTheme.MONO)
                .fontColor($r('app.color.native_muted')).lineHeight(18)
              Text(`Secret：${this.maskedSecret()}`)
                .fontSize(NativeUiTheme.CAPTION).fontFamily(NativeUiTheme.MONO)
                .fontColor($r('app.color.native_text')).width('100%')
              Row({ space: 8 }) {
                Button(this.revealed ? '隐藏密钥' : '显示密钥').height(36).fontSize(NativeUiTheme.CAPTION)
                  .borderRadius(NativeUiTheme.RADIUS_PILL).backgroundColor($r('app.color.native_background'))
                  .fontColor($r('app.color.native_text')).onClick(() => { this.revealed = !this.revealed; })
                Button('复制密钥').height(36).fontSize(NativeUiTheme.CAPTION)
                  .borderRadius(NativeUiTheme.RADIUS_PILL).backgroundColor(this.accent).fontColor(Color.White)
                  .enabled(this.secret.length > 0)
                  .onClick(() => { void this.copy('密钥', this.secret); })
              }
            }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
              .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)

            Column({ space: 8 }) {
              Text('桌面端端口转发命令').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text'))
              Text(this.fportCommands()).fontSize(NativeUiTheme.CAPTION).fontFamily(NativeUiTheme.MONO)
                .fontColor($r('app.color.native_text')).width('100%').lineHeight(18)
              Button('复制转发命令').height(36).fontSize(NativeUiTheme.CAPTION)
                .borderRadius(NativeUiTheme.RADIUS_PILL).backgroundColor(this.accent).fontColor(Color.White)
                .onClick(() => { void this.copy('转发命令', this.fportCommands()); })
            }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
              .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)

            Column({ space: 8 }) {
              Text('MCP 客户端配置片段').fontSize(NativeUiTheme.BODY_MEDIUM).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.native_text'))
              Text('点击下方按钮复制完整 JSON 配置（自动填入当前 Secret）。')
                .fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_muted')).lineHeight(18)
              Button('复制 mcpServers JSON').height(36).fontSize(NativeUiTheme.CAPTION)
                .borderRadius(NativeUiTheme.RADIUS_PILL).backgroundColor(this.accent).fontColor(Color.White)
                .onClick(() => { void this.copy('MCP 配置 JSON', this.clientConfigSnippet()); })
            }.alignItems(HorizontalAlign.Start).width('100%').padding(NativeUiTheme.CARD_PADDING)
              .backgroundColor($r('app.color.native_surface')).borderRadius(NativeUiTheme.RADIUS_SMALL)

            if (this.notice.length > 0) {
              Text(this.notice).fontSize(NativeUiTheme.CAPTION).fontColor($r('app.color.native_success'))
                .width('100%')
            }
          }.padding({ left: 16, right: 16, top: 12, bottom: 24 }).width('100%')
        }
      }.layoutWeight(1).scrollBar(BarState.Off).width('100%')
    }.width('100%').height('100%').backgroundColor($r('app.color.native_background'))
  }
}
