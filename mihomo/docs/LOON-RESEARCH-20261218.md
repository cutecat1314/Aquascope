# Loon 界面结构与使用逻辑调研（2026-12-18）

目的：为「学习 iOS Loon 优化项目布局和 UI」提供依据。本轮只调研与对照，不改产品代码。

## 0. 结论速览

- **界面只有三栏**：Dashboard / Policy / Profile。「抓包会话」「DNS」「重写」「插件」都不是 tab，而是仪表上的快捷卡片；我们目前是五栏（仪表 / 策略 / 请求 / 配置 / 设置），差别主要在**入口层级与信息密度**，功能面并不缺。
- **使用逻辑是「一份文本配置为中心」**：`.lcf` 固定段名，订阅与插件向它合并；UI 只做三件事——看状态、选策略、管资源。高级用户直接改配置文本。
- **可照搬且不需要动内核的 6 项**：仪表实时速率卡、策略页分类 chip + 组类型标签、会话详情三分段与原始报文块、配置页 Loon 式分组 + 脚本总开关、插件参数表单 + 来源 SHA-256 校验、URL Scheme 深链。
- **不照搬**：插件 Rule 注入、插件 `[General]` 合并、插件 `[IP Rewrite]`、Tailscale / OpenSnell / Mieru / XHTTP 等新协议（内核固定 v1.19.35，或需改内核生命周期）。

## 1. 资料来源

| 来源 | 用途 | 可信度 |
| --- | --- | --- |
| App Store 官方页与 8 张官方截图（Loon 3.5.4，2026-12-10） | 界面结构、视觉语言 | 一手（官方截图） |
| `https://nsloon.app/docs/intro` 及各分类页（简体中文，GitHub `Loon0x00/LoonManual`） | 配置段、策略组、插件、Rewrite/Script 语法、URL Scheme | 一手（官方文档） |
| `https://itunes.apple.com/lookup?id=1631584657&entity=software&country=us` | 版本、更新说明、开发者 | 一手（Apple 接口） |
| `loon.cool` | 无效（无关的德国 VPS 站） | — |

截图本地缓存：`build/tmp/loon/01.png` … `08.png`（1242×2208，未纳入版本库）。

## 2. 界面结构

### 2.1 全局语言

- 底部**悬浮胶囊 Tab 栏，仅 3 项**：Dashboard / Policy / Profile，选中项着色。
- 页面用大标题（部分带背景水印字）+ 右上角胶囊按钮（编辑 / + / …）。
- 两种行语言：**快捷卡片**（仪表、策略、会话列表）与**分组列表**（配置页）。
- 重操作走**模态 sheet**：节点编辑、流量模式切换；详情页用顶部分段控件（General / Request / Response）。

### 2.2 Dashboard（仪表）

- 左上巨大「LOON」字标 + **模式下拉**（Rule Base ▾）；右上圆形气球按钮 = 启停。
- 两张**实时速率卡**：Upload `10.0KB/s`、Download `83.0KB/s`（大箭头图标）。
- 「Shortcut」区块 + 右侧「Edit」；两列卡片网格：All Nodes（175）、Requests、Captured Sessions、Plugin（52）、WiFi Access（169.254.40.192）、DNS、Rewrite（2）……每张卡 = 标题 + 可选副标题（计数 / IP）+ 右下主题插画 + 左下 chevron + 部分右上状态点。

### 2.3 Policy（策略）

- 顶部过滤 chip：All（选中描边）/ Apple / Area / Media / AdBlock。
- 卡片行：左侧图标 + **组名** + **副标题 = 当前选择**（`DIRECT` 或 `United States → 美国 美东`）+ **右侧组类型标签**（`select` / `url-test`）+ chevron。
- 右上胶囊：编辑（排序 / 删除）、+（新增策略组）。

### 2.4 Profile（配置）

- 粗体分组标题 + 白底圆角卡，行 = 彩色圆角方图标 + 标题 + chevron。
- 分组：**Node**（All Nodes、Filter Node）、**Rule**（Local Rule、Subscription Rule）、**Plugin**、**Script**（标题行右侧**总开关** + 说明「Enable this option to allow Loon to execute javascript while it is running.」、Local Scripts、订阅脚本）。
- 本地 / 订阅成对出现，是「资源」视角而非「内核接口」视角。

### 2.5 Captured Sessions（抓包会话）

- 列表：搜索框占位 `Host/URL/Rule/Rewrite/Script/UserAgent`；卡片首行 `[17][17] 09-27 00:37:18.500 216ms` + Wi‑Fi 图标；中间完整 URL（可折行）；底行**方法徽标**（GET / POST）、`↑ 417 b`、`↓ 367 b`、**命中策略名**；右侧 chevron。
- 详情：标题为 host + 「…」；分段 **General / Request / Response**。General 分组 LIFECYCLE（Request Time、Response Time、Status）、DESTINATION（Host、Remote IP）、FLOW（Upload、Download）、MITM（hostname）；Request 页用**等宽原始报文块**（REQUEST URL、REQUEST HEADER）与 REQUEST BODY 的 Text / JSON / Binary 查看器入口。

### 2.6 模态 sheet

- **节点编辑**：顶栏 X / 分段 `Local Node | Subscription` / ✓；分组表单 Proxy Name、Proxy Protocol（右侧「QR Code」扫码）、Proxy Options（Host、Port、UUID、AlterId `0(AEAD)`、Transport、Header Host、Path）、TLS（over-TLS 开关）。
- **Traffic Model**：三行单选 Global Direct / Rule Base / Global Proxy。

## 3. 使用逻辑

### 3.1 配置中心

`.lcf` 固定英文段名，顺序固定：`[General]` `[Proxy]` `[Remote Proxy]` `[Remote Filter]` `[Proxy Group]` `[Proxy Chain]` `[Rule]` `[Remote Rule]` `[Rewrite]` `[Host]` `[Script]` `[Remote Script]` `[Plugin]` `[MITM]`。`[General]` 承载全局开关与 DNS/TUN 策略（`skip-proxy`、`bypass-tun`、`include-tun`、`dns-server`/`doh`/`doq`/`doh3`、`hijack-dns`、`ip-mode`、`ipv6-vif`、`allow-wifi-access`、`ssid-trigger`、`real-ip`、`sni-sniffing`、各类 reject/fallback 模式）。

### 3.2 策略组

`select`、`url-test`（`url` / `interval` 秒 / `tolerance` 毫秒：新旧最优差小于该值不切换）、`fallback`（`url` / `interval` / `max-timeout` 毫秒）、`load-balance`（`algorithm` = Random / PCC 同主机固定同节点 / Round-Robin）、`ssid`。与 mihomo 的 select / url-test / fallback / load-balance 语义一致。

### 3.3 插件（最值得学的一块）

- 插件 = **可复用子配置**，含 General、IP Rewrite、Rule、Rewrite、Script、Host、MITM。
- 元信息注释：`#!name/#!desc/#!author/#!homepage/#!icon/#!source/#!system/#!system_version/#!loon_version/#!date/#!tag/#!type`（normal | parser）。
- **`#!source` = 下载地址字符串的 SHA-256**（可逗号分隔多个，任一匹配即通过；用用户实际填写的完整 URL，不删查询参数）。文档明确它只帮用户识别「是否作者指定地址」，**不是数字签名**。
- **`[Argument]` 声明参数并自动生成 UI**：`参数名 = input|select|switch, 默认值或候选值, type=string|number|boolean, tag=标题, desc=说明`（类型不自动推断）；脚本用 `$argument.参数名`（保留类型），Rewrite 用 `${参数名}`。
- 插件 `[General]` 与主配置**合并去重**；`include-tun` 与 `bypass-tun` 冲突时：前缀完全相同 → include 优先，掩码不同 → 范围更小者优先。
- `[IP Rewrite]` 仅插件可用（reflect / reject / drop），**先于规则、策略、Rewrite、脚本、MITM**。
- 插件规则只能用 DIRECT / REJECT / PROXY；`[Plugin]` 行支持 `policy=`、`tag=`、`pin=true`（固定版本）、`enabled=`。
- 3.5.4 新增**插件权限**（网络访问、改请求目的地、持久存储、通知、访问 Loon 设置）与受保护插件下载的 App Attest。

### 3.4 Rewrite / Script

新版表达式语法把「条件 → 动作」写在一行：

```
request if ${url} ~= /regex/ && ${request.method} == "POST" then request.header.set("k","v")
response if ${response.status} == 200 then response.json.replace("data.enabled", true)
response.body.mock("json", `{...}`, 200)
```

动作含 `request.header.set/del`、`redirect(302, …)`、`reject_dict(200)`、`response.json.replace/delete`、`response.body.mock`。脚本类型：request / response / cron / network-changed / generic，可带 `tag`、`timeout`、`requires_body`、`binary_body_mode`、`enable`。

### 3.5 MITM

`[MITM]` 用 `hostname = *.example.com,-excluded.example.com` 声明解密范围，可选 `skip-server-cert-verify`、`ca-p12` / `ca-passphrase`。会话详情里直接显示命中的 MITM hostname。

### 3.6 URL Scheme（自动化入口）

`loon://on`、`loon://off`、`loon://editconfig`、`loon://flowmodel=direct|filter|proxy`、`loon://proxymode=tun|mix`、`loon://update?sub=all`；导入 `loon://import?sub=|nodelist=|rules=|plugin=|iconset=|geoip=|parser=encode(url)`；网页可用通用链接 `https://www.nsloon.com/openloon/<path>`。

### 3.7 版本演进信号（3.5.4）

Tailscale、OpenSnell v4/v5、Mieru、VMess/VLESS/Trojan 的 XHTTP 与 gRPC、VLESS Encryption、Hysteria2 Gecko 混淆、TCP 转发与缓冲优化、插件权限与 App Attest、DNS/Host Map 多地址与按 SSID 指定 DNS、节点从链接/二维码填充、脚本执行时间/内存/外发请求/日志、VPN 意外断开错误详情与反馈。

## 4. 与本项目对照

| 维度 | Loon | 本项目现状 | 差距 | 需改内核？ |
| --- | --- | --- | --- | --- |
| 导航 | 3 栏悬浮胶囊 | 5 栏（仪表 / 策略 / 请求 / 配置 / 设置） | 「请求」在 Loon 是仪表卡片；我们多一栏 | 否 |
| 仪表 | 实时上下行速率卡 + 快捷卡片网格 + 模式下拉 | 大开关 + 流量模式按钮 + 快捷卡片 + 累计流量（`MihomoDashboard.ets`） | **缺实时速率**（`/traffic` WS 已在 `ApiContracts.ets:77` 登记但未用） | 否 |
| 策略 | 分类 chip + 组类型标签 + 当前选择副标题 | 策略组与节点选择、延迟排序（`MihomoPolicy.ets`） | 缺分类 chip、组类型标签 | 否 |
| 配置 | Node / Rule / Plugin / Script（本地+订阅）分组，脚本总开关 | 「内核配置 / 扩展 / 其它」三组 8 入口（`MihomoConfigHome.ets`） | 分组语义不同；**无脚本总开关** | 否 |
| 会话列表 | 方法徽标、↑/↓ 字节、策略名、耗时、全字段搜索 | 连接列表 + 搜索「域名/IP/进程/规则/链」+ 导出 CSV + 断开（`MihomoRequests.ets`） | 缺耗时与方法徽标（HTTP 方法只有 MITM 抓包才有） | 否 |
| 会话详情 | General / Request / Response + 等宽原始报文 + Text/JSON/Binary 查看器 | MITM 报文查看有边界约束（`MihomoMitm.ets`） | 缺三分段详情页与查看器 | 否 |
| 插件 | 元信息 + `[Argument]` 动态表单 + `#!source` SHA-256 + 权限 + `pin` + General 合并 + IP Rewrite | 模块包导入/更新/启停/删除 + https 公网来源校验 + `[Argument]` 表单与 `$argument` 注入（`ModulePackage` / `ModuleArguments` / `MihomoModules`）+ 来源地址 SHA-256 与版本固定（`Sha256` / `moduleSourceHash` / `setModulePinned`，功能类第五项）；仅 `[URL Rewrite]` 与 `[MITM] hostname` 生效（`ModuleStore` / `MihomoModules.ets`） | 缺权限声明；哈希锁定的是下载地址字符串而非模块正文；Rule 注入未生效 | 参数/校验/权限：否；Rule 注入、General 合并、IP Rewrite：是 |
| 脚本 | request / response / cron / network-changed / generic，脚本总开关 | goja 引擎：`RunRequest` / `RunResponse` / `ExecuteJSON`，注入 `$request/$response/$done/$httpClient/$persistentStore/$notification/console`；cron 可调 API；`event network-change` 由连接状态门控触发（`NetworkChangeGate`，功能类第七项） | ArkWeb 执行未实现（已记为偏差） | 否 |
| 自动化 | `loon://` 全套操作与导入 | `aquascope://` 只读导航深链（五个 tab + 四个页面，`module.json5` 的 `skills` + `EntryAbility` → `MihomoDeepLink` 队列 → `NativeWorkspace`，功能类第六项）；任何会改状态的 host 一律拒绝 | 缺「操作/导入」类深链（有意不做，见 §7 第六项的边界） | 否 |
| 协议 | 新增 Tailscale / OpenSnell / Mieru / XHTTP 等 | 固定 mihomo v1.19.35 | 不追 | — |

## 5. 建议（按投入产出分级）

**P0（纯 UI / 已有数据，低风险）**

1. 仪表加实时速率卡：接 `/traffic` WebSocket（契约已登记），与现有累计流量并存。
2. 策略页加分类 chip（按组名前缀或类型派生）+ 组类型标签（select / url-test / fallback / load-balance），副标题保留当前选择。
3. 流量模式从三按钮改为底部 sheet 单选（与 Loon 的 Traffic Model 一致），保留键盘/无障碍可达。
4. 请求列表补「耗时 / 命中策略名 / 规则」展示；HTTP 方法徽标仅在有 MITM 抓包数据时显示，否则不伪造。

**P1（中等）**

5. 配置页改成 Loon 式分组：节点（全部节点 / 筛选节点）、规则（本地 / 订阅）、插件、脚本（**总开关** + 本地 / 订阅）、MITM、DNS、其它；原「控制台（全部）」保留为兜底入口。
6. 插件参数表单：解析模块里的 `[Argument]`（`input` / `select` / `switch` + `type=string|number|boolean`），导入后自动生成表单并把值存进模块包；脚本侧以 `$argument` 注入。✅ 已做（2026-12-19，见 §7「功能类第四项」）。
7. 插件来源校验升级：记录下载地址字符串的 SHA-256（对应 `#!source`），更新时比对并提示「地址已变更」；支持版本固定（对应 `pin=true`）。
8. URL Scheme 深链：用 `module.json5` 的 `skills`（`entity.system.browsable` + `ohos.want.action.viewData` + `scheme=aquascope`）接入，供快捷指令 / 浏览器调用。✅ 已做（2026-12-19，见 §7「功能类第六项」），但范围收窄为**只读导航**：`aquascope://dashboard|policy|requests|config|settings|modules|scripts|mitm|console?focus=…`；Loon 的 `on|off|mode|update|import` 等会改状态的操作有意不做。

**P2（需评估）**

9. network-changed 脚本触发：用 HarmonyOS 连接状态监听回调现有 goja 引擎。✅ 已做（2026-12-19，见 §7「功能类第七项」），并补了去重 / 防抖 / VPN 过滤，避免应用自己的隧道反复触发脚本。
10. 插件 `[General]` 合并（`bypass-tun` / `dns-server` / `real-ip`）：属于配置合并而非内核改动，但会触碰热加载与回滚路径，需单独设计与测试。

**不照搬**

- 插件 Rule 注入、插件 `[IP Rewrite]`：依赖内核 rule 生命周期 / 数据包改写。
- Tailscale / OpenSnell / Mieru / XHTTP：内核固定 v1.19.35，不追新协议。
- App Attest：HarmonyOS 无对应能力，且本项目已有 https + 公网来源校验。

## 6. 落地约束提醒

- 契约冻结：原生 23 方法 / 44 特性 / 13 操作 / 51 MCP 工具；新增 UI 不得新增特性计数，除非同步 `tool/contract_extract.py`。
- 三语言 `resources/{base,zh_CN,en_US}/element/string.json` 键集必须一致（当前 681 键），新增文案三处同步并过 `ohos_native_ui_labels_test.cjs`。
- 镜像规则：`ohos/entry/src/main/ets/**` 与 `mihomo/app/ets/**` 必须零漂移（`tool/check_mihomo_entry.py`）。
- 设备 `5MT0226331013880` 已于 2026-12-19 恢复在线并通过 run-all 11/11（见 `DEVICE-ACCEPTANCE-20261217.md` §16），但五栏 UI 的人工验收与 K46 真机触发仍未做。

## 7. 落地状态（2026-12-18，UI 类先行）

用户要求「先完成 UI 类，再完成功能类接入」，本轮只做 UI 类，不新增数据源。

已落地（源码级，真机未验）：

| 建议项 | 状态 | 落点 |
| --- | --- | --- |
| P0-2 策略分类 chip + 组类型标签 | 已做 | `ProxyGroupModel.ets`（`groupCategory` / `groupCategories` / `filterByCategory`）、`MihomoPolicy.ets`（`categoryChips()`） |
| P0-3 流量模式底部 sheet | 已做 | `MihomoDashboard.ets`（`modeSheet()` + `bindSheet`） |
| P0-4 请求列表补耗时 / 规则 / 类型徽标 | 已做 | `MihomoRequests.ets`（卡片重排）、`ConnectionsModel.ets`（`filterRows` 覆盖 `type`） |
| P1-5 配置页 Loon 式分组 | 已做（脚本总开关见功能类第二项） | `MihomoConfigHome.ets`、`MihomoScripts.ets` |
| 会话详情三分段 | 已做（Request / Response 为空态） | 新增 `MihomoSessionDetail.ets` + `main_pages.json` 路由 |

功能类第一项（P0-1 实时速率）已在同一轮接上：

- `ConnectionsSocket.ets` 的路径改为构造参数（默认 `/connections`），`/traffic` 复用同一客户端且不带 `interval`（该路由自带 1 秒 ticker）。
- 新增纯函数 `TrafficModel.ets`（`parseTrafficFrame`）：`up` / `down` 是该 tick 的字节数，渲染成 `X KB/s`；非流量帧返回 `null`，调用方保留旧值。
- `MihomoDashboard.ets` 新增 `TrafficSink` 与 `syncTrafficSocket()`：socket 跟随 3 秒探活，内核不应答时不开连接、卡片回到 `—` 并标注「未连接」。

功能类第二项（脚本总开关）已接上：

- 语义：关闭后 MITM 钩子、模块 `[URL Rewrite]` 与 cron/event 任务调度全部停；脚本页的「校验 / 手动试跑」不受影响；生效时机为**下次 MITM 代理 / 隧道启动**（不做在线重启）。缺省开启，只有精确字符串 `false` 才关闭，避免旧安装在升级后被静默禁用。
- `MitmRoutes.ets`：新增独立键 `mitm.scriptsEnabled`、纯函数 `parseScriptSwitch`、`saveScriptSwitch`；`MitmPrefs.scriptsEnabled` 随 `loadMitmPrefs` 读出，`saveMitmPrefs` 不写该键，所以开关捕获或改主机列表不会互相覆盖。
- `MihomoScripts.ets`：标题行下新增「脚本总开关」Toggle，保存失败回滚原值并显示原因；关闭时显示红色说明。
- `MihomoMitm.ets`：启动前重新读取开关；关闭时不写脚本快照、代理不带 scriptsDir（模块 hosts 仍合并），页面提示「脚本总开关已关闭」。
- `MihomoVpnAbility.ets`：`startTaskHost()` 在开关关闭时直接返回（不启动 cron/event 调度，也不触发引擎安装）；`ensureMitmProxy()` 关闭时不写快照并记 `mihomo-mitm hooks skipped: script switch off`。
- 测试：`test/ohos_mihomo_script_switch_test.cjs`（3 条：只有精确 `false` 关闭、新装默认开启、开关持久化且不被捕获设置覆盖）。

仍未做（功能类后续项）：

- 插件 `[General]` 合并、插件权限声明（`[Argument]` 表单见功能类第四项；来源哈希与版本固定见功能类第五项；URL Scheme 深链见功能类第六项；network-changed 触发见功能类第七项）。

不伪造原则：没有数据源的卡片显示空态或「待接入」；HTTP 方法徽标要等 MITM 报文接入才可能出现，本轮用内核连接 `type`（Tun / HTTP）代替，不冒充 HTTP 方法。

验证：镜像已同步（`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`），目标 node 测试 35/35 通过；全量 `tool/ci_native.ps1` 结果见本节末尾追加行。

全量 CI（r137，UI 类）：`tool/ci_native.ps1` 退出码 0，node 461/461、CTest 69/69、`blocking: 0`；Debug HAP 109,069,236 B / sha256 `602657E1284B4CF8…`，Release HAP sha256 `35900d44c5055b53…`。首轮 r136 在 API 20 兼容构建失败（`main_pages.json` 里的页面缺 `@Entry`），已修；同轮发现的 `Circle().fill()/.stroke()` 属 SDK 26+ API，已换成边框圆点以保住 API 20 下限。

全量 CI（r138，含实时速率）：退出码 0，node 465/465、CTest 69/69、`blocking: 0`；Debug HAP sha256 `b21152f832ac2cb6…`，Release HAP sha256 `35351f9bf8784f46…`。以上均为源码级结论，真机未验（设备 `5MT0226331013880` 离线）。

全量 CI（r139，含脚本总开关）：退出码 0，node 468/468（新增 `ohos_mihomo_script_switch_test.cjs` 3 条）、`blocking: 0`；镜像 `MIHOMO_ENTRY_OK`；Debug HAP 109,093,599 B / sha256 `AE57CCA90CFF8D42…`，Release HAP 102,948,070 B / sha256 `170E1CFC7C88FA5B…`。真机未验（设备离线）；开关的生效时机是下次 MITM 代理 / 隧道启动。

功能类第三项（会话详情接 MITM 报文）已接上：

- 根因：代理的 `recorder` 只把报文记录放在内存（`mihomo/mitm/capture.go`），磁盘只写报文体；而代理运行在启动它的进程里（隧道开启时是 VPN 扩展进程，关闭时是 UI 页面），两个进程各有一份库实例，UI 页面调 `recentRecords()` 看不到扩展进程抓到的报文。方案：代理每完成一次交换把记录写成 `<captureDir>/<id>.json`，页面只读捕获目录。
- `mihomo/mitm/capture.go`：`newRecorder` 末尾 `load()`；`add` 在入环后 `persist(rec)` 并 `pruneRecordFiles()`；`persist` 用 `0o700` 目录 + `0o600` 文件，失败静默（内存环仍是本进程权威）；`pruneRecordFiles` 只留最新 `max` 个 `.json`，按文档名里的创建毫秒排序、mtime 兜底；`load` 跳过非法 JSON 与缺 `id` 的文档。记录在 `add` 之前已做敏感头脱敏（`maskHeaderValues`），落盘文档与内存副本同样安全。`go vet .` 退出 0，`go test -count=1 .` 通过（新增 `capture_test.go` 3 条）。
- `ohos/entry/src/main/ets/mihomo/data/MitmRecords.ets`（新）：`captureDir`、`normalizeHost`、`hostMatches`、`parseRecordDocument`、`matchRecords`、`headerLines`、`bodyFile`、`recordLabel`、`formatClock`、`loadRecordsWith(io, dir, limit)`、`loadRecordsFromDisk(filesDir, limit)`；文件访问走 `RecordIo` 缝（node 侧 `@ohos.file.fs` 桩为空对象）。
- `ohos/entry/src/main/ets/mihomo/pages/MihomoSessionDetail.ets`：Request / Response 分段按主机匹配捕获目录里的报文，多条时可点选；无匹配时区分「目录里没有报文」与「有报文但没有一条属于该主机」；隧道记录如实标注未解密；报文体文件被保留策略清理、代理侧截断都如实说明；General 增加「MITM 报文 / 匹配」。不渲染任何占位报文。
- 测试：新增 `test/ohos_mihomo_session_detail_test.cjs` 13 条，全部通过。
- 主机 E2E：`mihomo/tools/verify-mitm-host.ps1` 增加持久化断言（文档存在、可解析、id 属于已发出记录、引用的报文体仍在磁盘、Authorization 已脱敏）→ `MITM_HOST_OK records=4 documents=4 bodies=8 soak=0/0`。
- 设备侧前提：`libmihomo_mitm.so` 必须重编（Go 侧已改）。已用 `mihomo/tools/build_mitm_so.ps1 -Release` 重编为 13,362,560 B / sha256 `90a423e2a2ee1ceaa2eb58ef403f252d6be1f03e9fc43c6fdb297c3e4eb77132`（8 个 `mitm_*` 导出齐全、未链接内核），并拷入 `ohos/entry/libs/arm64-v8a/`。

全量 CI（r140，含会话详情报文）：退出码 0，node 481/481、CTest 69/69、`blocking: 0`；镜像 `MIHOMO_ENTRY_OK`；Debug HAP 109,145,806 B / sha256 `DEFB948E22185BAB…`，Release HAP 102,968,660 B / sha256 `33E5041083D025C1…`。

全量 CI（r141，含重编的 `libmihomo_mitm.so`）：退出码 0，node 481/481、CTest 69/69、`blocking: 0`；Debug HAP 109,169,613 B / sha256 `D96EC742840952F8…`，Release HAP 102,988,403 B / sha256 `F1631D8555FA92A6…`（包内 `libs/arm64-v8a/libmihomo_mitm.so` 13,362,368 B）。以上均为源码级与主机级结论，真机未验（设备 `5MT0226331013880` 离线）。

功能类第四项（插件 `[Argument]` 表单与 `$argument`）已接上：

- 解析：`ohos/entry/src/main/ets/mihomo/data/ModulePackage.ets` 的 `parseModuleArgumentLine` 支持 `参数名 = input|select|switch, 默认值或候选值, type=string|number|boolean, tag=标题, desc=说明`。`select` 的候选值用 `|` 分隔，默认值为空时取第一项；`switch` 只接受 `true` / `false`（大小写归一）；`number` 的非法默认值直接报错；空字段只有在其后还有非空字段时才视为「没给默认值」，不会吞掉 `type=` / `tag=`。`[Argument]` 段缺失或为空时模块照常导入，`counts.arguments` 记 0。
- 存储与表单：`ModuleArguments.ets` 把每个键的当前值持久化到 `<filesDir>/mihomo/modules/<id>/arguments.json`（容错读取，坏文档回落默认值）；`MihomoModules.ets` 的「参数」按钮按声明生成表单（`input` → TextInput、`select` → 候选按钮、`switch` → Toggle、`number` → 数字键盘），保存前按类型校验；模块没有声明时提示「没有声明 [Argument]」而不是给空表单。
- HTTP 钩子：`MitmHooks.ets` 用启用模块脚本的已声明键值把 `argument` 写进脚本快照，`mihomo/mitm/scripts.go` / `hooks.go` 读取后注入 goja 的 `$argument`；没有声明时是空对象（不是 `undefined`），脚本可直接读属性。
- 任务脚本：`ScriptTaskHost.ets` 由 `ModuleAdditions.scriptArguments` 建「脚本路径 → 参数」映射（`argumentForScriptPath`），cron / event / 手动执行都按 `scriptPath` 取参传给引擎；没有条目的手动脚本拿到空对象。
- 边界：单模块最多 32 个参数（`MODULE_MAX_ARGUMENTS`），键 ≤ 64 字符、值 ≤ 4096 字符；引擎侧 `MaxArgumentKeys` 为 64，超限在 `ValidateArgument` / `validateArgumentMap` 两处都被拒；值一律字符串，`switch` 读到 `"true"` / `"false"`（与 Surge / Loon 一致）。
- 测试：`test/ohos_mihomo_module_arguments_test.cjs` 12/12（解析、空默认回落、select 候选、类型校验、持久化、坏值拒绝）；`test/ohos_mihomo_script_run_test.cjs` 20/20（含 `$argument` 仅在声明值时出现、`argumentForScriptPath`、`runScript` 传参）；`test/ohos_mihomo_script_host_test.cjs` 7/7（模块任务脚本拿到参数、手动脚本为空）；Go 侧 `mihomo/core/mihomo-bridge/script` 6/6、`mihomo/mitm` 3/3。
- 主机 E2E：模块脚本写 `$request.headers["X-Arg"] = $argument.marker + ":" + $argument.count`，断言 `X-Arg: AQUASCOPE-ARG:7` → `MITM_HOST_OK records=4 documents=4 bodies=8 soak=0/0`。
- 设备侧：`libmihomo_script.so` 13,658,816 B / sha256 `025AC7BF…` 与 `libmihomo_mitm.so` 13,364,800 B / sha256 `F051A480…` 均按新 Go 源重编并打入 HAP；真机未验（设备 `5MT0226331013880` 离线）。
- 顺带修复：`mihomo/core/build_so.ps1` 的「packaged」步骤原先把 `.so` 拷到 `mihomo\ohos\entry\...` 这个游离目录；现在按 `module.json5` 在仓库根旁边识别真实 `ohos/entry`，找不到直接失败。镜像规则仍是 `robocopy ohos\entry\src\main\ets\mihomo mihomo\app\ets /E`（只同步 `mihomo` 子树；整根同步会让校验脚本报缺文件）。

全量 CI（r142，含 `[Argument]` 解析/表单/钩子）：退出码 0，node 493/493、CTest 69/69、`blocking: 0`；Debug HAP 109,245,826 B / sha256 `428CA5C3EC8443B1…`，Release HAP 103,015,903 B / sha256 `72E5DD2D1C0ADC8E…`。

全量 CI（r143，含任务脚本 `$argument`）：退出码 0，node 497/497、CTest 69/69、`blocking: 0`；镜像 `MIHOMO_ENTRY_OK`；Debug HAP 109,252,357 B / sha256 `8AE5A6C6918ACC6A…`，Release HAP 103,015,136 B / sha256 `74DD839C71469FB1…`（包内 `libs/arm64-v8a/libmihomo_mitm.so` 13,364,608 B、`resources/rawfile/engine/libmihomo_script.so` 13,658,816 B）。以上均为源码级与主机级结论，真机未验（设备 `5MT0226331013880` 离线）。

功能类第五项（插件来源哈希与版本固定）已接上：

- 来源哈希：`ohos/entry/src/main/ets/mihomo/data/Sha256.ets`（新，134 行）提供纯 ArkTS 的 `utf8Bytes` / `sha256Hex`，不依赖异步的 `@ohos.security.cryptoFramework`，因此主机 node 测试可以逐字节对照 `node:crypto`（空串、`abc`、55/56/64 字节边界、中文、emoji、1000 字节、孤立代理）。`ModulePackage.moduleSourceHash(source)` 只对下载地址算哈希：空串与 `pasted` 记空（粘贴内容没有来源，不伪造哈希），否则取 trim 后字符串的 SHA-256。
- `#!source` / `#!pin`：`parseModuleText` 现在识别这两个头（`ModuleParseResult.declaredSource` / `declaredPin`，缺省空串 / `false`，`pin` 大小写归一），不再像以前一样静默丢弃。`sourceChanged(recordedHash, declaredSource)` 只在两侧都非空且不同的时候为真——粘贴导入或模块没声明 `#!source` 时不会误报「地址已变更」。
- 存储：`ModuleStore` 的头文件追加第 17 字段 `sourceHash`、第 18 字段 `pinned`（`1`/`0`），旧 16 字段头照旧读取（缺字段即空串 / `false`）；`saveModule(io, dir, raw, source, enabled, now, pinned?)` 自动按来源算哈希，新增 `setModulePinned`。
- 页面：`MihomoModules` 的更新流程在固定时直接拒绝（`已固定版本：…；先关闭「固定」再更新`），下载后比对 `#!source`，不一致就在状态里追加「来源地址已变更（模块声明 #!source=…，与记录的下载地址不同）」；每行显示 `来源 · 短哈希（前 12 位）` 与「已固定」标签，并新增「固定」开关。更新时沿用旧记录的固定状态，模块自己声明 `#!pin=true` 也会固定。
- 边界说明（不夸大）：哈希锁定的是**下载地址字符串**，不是模块正文；远端同名地址内容被替换时本项不会发现（正文完整性需要内核侧或下载器校验，属未做项）。版本固定是「拒绝在线更新」，不是多版本共存——已固定的模块仍可删除后重新导入。
- 测试：新增 `test/ohos_mihomo_module_source_test.cjs` 7/7（SHA-256 对照 `node:crypto`、UTF-8 边界、来源哈希的 pasted/空串语义、`sourceChanged` 双向空值、`#!source`/`#!pin` 解析、18 字段头与 `setModulePinned`、旧头兼容、pasted 默认不固定）。

全量 CI（r144，含来源哈希与版本固定）：退出码 0，node 504/504、CTest 69/69、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`blocking: 0`；Debug HAP 109,274,739 B / sha256 `93D9EC57DA7627A2…`，Release HAP 103,016,076 B / sha256 `C9AC31C7D47000F1…`。真机未验（设备 `5MT0226331013880` 离线）。

功能类第六项（URL Scheme 深链，只读导航）已接上：

- 设计取舍：Loon 的 `loon://on|off|flowmodel|update?sub=all|import?…` 能直接改状态。本项目只开放**打开页面**的深链——任意外部应用都能用 URL 调起本应用，若允许改状态就等于把路由控制权交出去。导入/更新/启停模块、切模式、启停隧道、跑脚本一律拒绝，并给出明确理由。
- 解析器：`ohos/entry/src/main/ets/mihomo/data/MihomoDeepLink.ets`（新）。`parseDeepLink(uri)` 是纯函数、永不抛错，返回 `DeepLinkTarget { ok, kind: 'tab' | 'page' | '', tab, page, focus, reason }`。host 大小写归一，容忍首尾空白与一个尾斜杠；超 256 字符、含 `#` 片段、带路径、非 `aquascope://` 前缀一律拒绝而不是猜。tab：`dashboard→capture`、`policy→tools`、`requests→requests`、`config→config`、`settings→settings`；page：`modules→mihomo/pages/MihomoModules`、`scripts→mihomo/pages/MihomoScripts`、`mitm→mihomo/pages/MihomoMitm`、`console→mihomo/pages/MihomoIndex`。`console` 只接受单个 `focus=subscription|rules|dns|settings`（与 `MihomoConfigHome` 的 pushUrl 参数一致），其它页面带参数、空 query（`aquascope://console?`）都拒绝。`REFUSED_HOSTS`（import / update / enable / disable / remove / delete / run / start / stop / mode / vpn / select / reload / proxy）返回「深链只用于打开页面，不支持远程执行操作」。
- 传递：`module.json5` 的 `abilities[0].skills` 追加 `{ entities: [entity.system.browsable], actions: [ohos.want.action.viewData], uris: [{ scheme: aquascope }] }`；`EntryAbility` 的 `onCreate` 与 `onNewWant` 都调 `acceptDeepLink(want)`，把 `want.uri` 解析后放进模块级队列，并 `AppStorage.setOrCreate<number>('mihomoDeepLinkSeq', seq)`；`NativeWorkspace` 用 `@StorageLink('mihomoDeepLinkSeq') @Watch('onDeepLink')` 消费（`aboutToAppear` 也调一次，覆盖冷启动时 want 已入队的情况），`takeDeepLink()` 取一次即清。tab 类链接先 `router.back({ url: 'pages/Index' })` 回到根页再 `NativeUiStore.switchTab`，否则 tab 不可见；page 类 `pushUrl`（有 focus 时带 params）。拒绝的链接用 toast 显示理由后丢弃。
- 边界：`router.getLength()` 在 ArkTS 里是 `string`，已按 `Number(router.getLength()) > 1` 比较（首轮 r145 编译即卡在这）。深链不做鉴权——它只能打开已有页面，页面自身的 secret / 权限校验不变；系统是否把 `aquascope://` 交给本应用取决于 `skills` 声明，真机未验。
- 测试：新增 `test/ohos_mihomo_deeplink_test.cjs` 8/8（五 tab 映射、四 page 映射、大小写/空白/尾斜杠、console focus 白名单、REFUSED_HOSTS 理由、畸形链接、队列取一次即清，以及 `module.json5` / `EntryAbility` / `NativeWorkspace` 的接线源码断言）。

全量 CI（r146，含 URL Scheme 深链）：退出码 0，node 512/512、CTest 69/69、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`blocking: 0`；镜像 `MIHOMO_ENTRY_OK`；Debug HAP 109,290,699 B / sha256 `FDBB54102BC43757…`，Release HAP 103,031,563 B / sha256 `3BFFE974788DE322…`。首轮 r145 在 ArkTS 编译失败（`Operator '>' cannot be applied to types 'string' and 'number'`，即上面的 `getLength()`），改为数值比较后 r146 通过。真机未验（设备 `5MT0226331013880` 离线）。

功能类第七项（network-changed 脚本触发）已接上：

- 语法兼容：`ScriptDecl.parseScriptLine` 接受 Loon 的 `network-changed script-path=…` 行，归一为 `kind: 'event'` / `eventName: 'network-change'`（事件名带 `d`，Loon 写法不带）。选项可写成 `script-path=a.js,tag=…,timeout=300` 这种逗号形式，`scriptPath` 只取 `script-path=` 之后的第一个 token；`enable=false` / `enabled = false` 关闭该行（缺省启用）；`tag` / `timeout` / 行级 `argument` 能解析但不生效（参数仍走模块 `[Argument]` 的 `$argument` 映射）。
- 触发与门控：新增纯逻辑 `ohos/entry/src/main/ets/mihomo/script/NetworkChange.ets`（不 import NetworkKit，主机可测）。`NetworkChangeGate` 做四件事：① 起始状态 `seed`——启动时的默认网络不算变化、不触发；② 按 `type|connected|netId` 去重，同一状态重复回调不上报；③ 500 ms 防抖（`NETWORK_DEBOUNCE_MS`），等待期内同一状态只算一次；④ 过滤 VPN 状态（`vpn=true` 一律不上报）——应用自己的隧道会让默认网络反复变化，不过滤的话脚本会被自己的开关反复触发。过期定时器回调靠 `generation` 作废，不依赖定时器句柄类型。
- 设备侧读取：`ScriptTaskHost.readDefaultNetworkState()` 用 `connection.hasDefaultNetSync()` / `getDefaultNetSync()` / `getNetCapabilitiesSync(handle)` 读默认网络；类型由 `networkTypeName(bearerTypes)` 归一为 `wifi / cellular / ethernet / bluetooth / vpn / other / none`（优先级 wifi > cellular > ethernet > bluetooth > vpn）；VPN 判定 = `bearerTypes` 含 `connection.NetBearType.BEARER_VPN`，或 `networkCap` 存在且缺 `connection.NetCap.NET_CAPABILITY_NOT_VPN`；读失败回落 `{ netId: 0, type: 'unknown', connected: false, vpn: false }`。`conn.on('netAvailable' | 'netCapabilitiesChange' | 'netLost')` 三个回调只调 `gate.observe(source)`，真正触发时才 `fire('network-change', change.detail, extra)`；退订时 `gate.dispose()`。
- 事件载荷：`detail` 从旧的 `netAvailable:<id>` 改为 `<type>:<connected|disconnected>:<netId>`（例 `wifi:connected:11`、`none:disconnected:0`）；`extra` 另带 `network` / `connected` / `netId` / `source`（`netAvailable:11` 这类原始来源）。`fireEvent` 先合入 `extra` 再写 `name` / `detail`，外部 payload 无法覆盖事件身份。
- 调度：`start()` 只调度 `enabled !== false` 的声明（`active`），日志 `rules=<n> disabled=<m>`；被禁用的声明保留在文本里但不调度、不触发。`mergeTaskDeclarations` 保留模块附加里的 `network-changed` 行；`MitmHooks.moduleScriptDeclaration` 重建模块声明时保留 `enable=false`，否则模块一更新就被重新启用。
- 与 Loon 的差异（如实说明）：Loon 旧版本只执行第一个 network-changed 脚本、3.5.1+ 执行全部已启用脚本，本项目执行全部已启用声明；`timeout` / `tag` / 行级 `argument` 不生效。
- 测试：新增 `test/ohos_mihomo_network_change_test.cjs`（类型名映射、gate 去重/合并/VPN 过滤/过期回调/dispose、Loon 逗号选项与 `enable=false` 解析、模块声明保留禁用标记、`mergeTaskDeclarations`、宿主跳过禁用声明并传网络 payload、payload 不可覆盖事件身份、设备 watcher 源码断言）。

全量 CI（r147，含 network-changed 触发）：退出码 0，node 522/522（新增 `ohos_mihomo_network_change_test.cjs` 10 条）、CTest 69/69、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`blocking: 0`；镜像 `MIHOMO_ENTRY_OK`；Debug HAP 109,313,573 B / sha256 `4DCD0CA84862AC49…`，Release HAP 103,034,369 B / sha256 `97A49A6C91BD16EF…`。真机：2026-12-19 设备恢复在线后 run-all 11/11 通过（`DEVICE-ACCEPTANCE-20261217.md` §16）；但 network-changed 的真机触发（默认网络读取、VPN 过滤、脚本是否真被触发）仍未验。
