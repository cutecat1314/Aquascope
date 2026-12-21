# aquascope-mcp

Aquascope 的 MCP Server（stdio）：把设备内 mihomo `external-controller` 薄封装成 MCP 工具，不修改内核、不保存会话。

## 前置

1. 设备已启动 Aquascope VPN（内核 controller 监听设备回环 `127.0.0.1:9090`，MITM 只读管理 API 监听 `127.0.0.1:8898`）。
2. PC 与设备连接，执行端口转发：

```powershell
hdc fport tcp:9090 tcp:9090
hdc fport tcp:8898 tcp:8898
```

3. 从 Aquascope「设置 → MCP 智能体连接」取得 secret 或一键复制客户端 JSON 配置。

## 构建与运行

```powershell
cd mcp
node "C:\Program Files\nodejs\node_modules\npm\bin\npm-cli.js" install --registry=https://registry.npmmirror.com
node "C:\Program Files\nodejs\node_modules\npm\bin\npm-cli.js" run build

$env:AQUASCOPE_CONTROLLER_SECRET = "<secret>"
node dist/index.js
```

Server 走 stdio JSON-RPC，stdout 只输出协议帧；诊断写 stderr。

## 工具（14 项）

- 内核只读：`list_proxies`、`get_version`、`get_recent_connections`、`get_traffic`、`get_rules`、`get_configs`。
- 内核控制：`select_proxy`（回读确认）、`test_delay`、`test_group_delay`、`update_subscription`、`close_connection`。
- MITM 只读诊断（需 `hdc fport tcp:8898 tcp:8898`，环境变量 `AQUASCOPE_MITM_ADMIN_URL` 默认 `http://127.0.0.1:8898`）：`mitm_status`、`mitm_list_requests`、`mitm_get_request_detail`。

每个工具带 JSON Schema 与范围校验；错误信息包含可自纠错提示（如合法成员列表）。

## 安全

- `AQUASCOPE_CONTROLLER_URL` 只允许 `http://127.0.0.1` / `http://localhost`，禁止 https、路径与非回环地址；
- secret 只来自环境变量，仅作为 `Authorization: Bearer` 头发送，不落日志；
- 所有输出经脱敏（secret/Cookie/Authorization/订阅 token）；
- 无状态：每次调用独立读 controller。

## AI 客户端配置示例

见 `examples/claude-desktop.json`（把 `AQUASCOPE_CONTROLLER_SECRET` 换成真实值）。

## 测试

仓库根目录执行：

```powershell
node --test test\ohos_mcp_server_test.cjs
```

覆盖 URL 校验、401/404 hint、PUT 语义、脱敏、分组/连接整形、select_proxy 回读确认、参数范围与 Origin 策略。

## 主机真内核联调（无设备）

没有设备时，可用同一份内核源码在 PC 回环上验证真实 `external-controller` 契约：

```powershell
cd ..\mihomo\.tools\src\mihomo
$go = '..\..\..\.tools\go-ohos-src\bin\go.exe'
& $go build -trimpath -ldflags "-X github.com/metacubex/mihomo/constant.Version=v1.19.35" -o ..\..\..\build\tmp\mcp-kernel\mihomo.exe .
cd ..\..\..\mcp
node tools\verify-kernel.mjs
```

脚本自建临时配置/文件订阅、拉起内核与 `dist/index.js` 子进程，逐项校验 8 个工具并用内核 REST 回读交叉验证 `select_proxy`。最近一次 15/15 PASS（内核 `v1.19.35`）。
