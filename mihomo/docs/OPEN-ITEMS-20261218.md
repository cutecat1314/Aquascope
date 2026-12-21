# 未完成 · 不完整项盘点（2026-12-18 12:00，2026-12-20 R18 主机补记）

> 口径：只做静态盘点（文档 + 代码 + 已落盘的主机证据），**本轮不做实机验证**。
> 依据：`mihomo/docs/TASK-BOOK-STATUS.md` 的 61 条矩阵行、`mihomo/docs/KNOWN-ISSUES-20261217.md` 的 K1–K33、`docs/P4-SCRIPT-ENGINE-20261217.md`、`mihomo/docs/SECURITY-GATES-20261217.md`，以及源码检索。
> 计数（按状态列重新统计）：**61 = ✅ 50 / ⚠️ 11 / ❌ 0**。`TASK-BOOK-STATUS.md` 内「统计与阻塞项」一节已于 12:28 校正。
> 进展：① 12:27 已修复「上游 TLS 证书校验」（K34，主机验证通过；设备未验）；② 12:30 已对账 §4 的 8 处过期文案/统计（并修正 4 处指向不存在路径的文档引用）；③ 12:35 已接线模块任务类脚本（K31：模块 `[Script]` 的 cron/event/generic 下载并经脚本页调度，主机 Node 测试通过；设备未验）；④ 12:37 已迁移全部 7 处 `getContext(this)`（K29，主机 CI r96 通过；设备未验）；⑤ 12:46 已把 cron/event 调度从脚本页迁到 VPN 扩展进程常驻宿主（K32：`ScriptTaskHost`，主机 `test/ohos_mihomo_script_host_test.cjs` 6/6、CI r98 通过；设备未验）；⑥ 14:25 已把 ArkTS 警告从 160 行收敛到 4 行（仅剩 2 条工具链 NAPI 未校验提示，K35，CI r105 通过；设备未验）；⑦ 14:5x–15:16 已支持远程 `script-path`（https 下载 + 本地缓存，K19 关闭；CI r106 通过）；⑧ 15:0x–15:25 已把 goja 引擎内置进 HAP（K15 关闭，宿主启动时自动安装；CI r108 通过，两个 HAP 各 +13.65 MB）；⑨ 16:00 已支持模块 `[Host]` 按查询应答（K36：并入 `hosts:`，内核 `withHosts` 实测；主机门禁 `MODULE_RULES_HOST_OK checks=65`、CI r113；设备未验）；⑩ 16:5x 已实现页面内 ArkWeb 第二运行时（K37：仅前台 generic 试跑，`ScriptWeb.ets` + `rawfile/web_runtime.html`，`<script>` 元素执行、不使用 eval/Function，7/7 主机测试，CI r118；设备未验）：⑪ 18:23 设备恢复在线并重跑 run-all → **11/11 pass**（20261218-182315-run-all），同时发现 **K38**（mihomo/pages/* 六页在 UI 上无入口，K29 页面导航无法验证）与 **K39**（VPN 运行期间 file_api 每 ~120 ms 报一次 ReadExec -11）；⑫ 18:5x–19:37 已按用户选择「接入原生 UI」处理 K38（`NativeFeatureHub` + 三语言 string + 设置页 `mihomo` 行 + `MihomoIndex` 入口可滚动），并在真机发现并修复两处缺陷：`MihomoPanel` 的 `registerJavaScriptProxy` 在 controller 绑定前调用失效（K40，改为 `Web` 声明式 `.javaScriptProxy` + `onPageEnd` 校验），`MihomoIndex` 无 `Scroll` 导致下半页不可达（K41）。**真机 Debug r125：五入口全部可达、3 个返回均生效、高级面板点「发送」返回 HTTP 200、滑动后「读取规则」返回 1/1 条规则**。⑬ 19:50 按用户指令删除「高级面板」（MihomoPanel/PanelBridge/rawfile/mihomo_panel/路由/入口/`MihomoApi.getText`+`patchBody`/相关测试；hub Scroll 与其余 4 个入口保留；CI r127 527/527 通过，Debug r127 真机复核）。
> ⑭ 20:09 已定位 K39：VPN 运行期间的 `ReadExec Failed to read file for -11` 不是文件读取，而是旧抓包栈 `VpnTunnel.readLoop()` 对非阻塞 TUN fd 的 EAGAIN 退避空读（5→120 ms 封顶，≈8 次/s 日志噪音）；真机 A/B：mihomo VPN 空闲 20 s 0 条，旧抓包空闲 20 s 233 条（121–145 ms/条）。本轮只定位、未改代码，修复方向待用户决定。
> ⑮ 20:41 按用户指令「弃用旧抓包栈 使用新的」：删除 `ets/vpn/` 旧栈、`module.json5` 的 `VpnTunnelAbility`、旧 `NativeCaptureHome.ets` 与 9 个旧 VPN 测试；主界面「抓包」tab 改用新 `MihomoCaptureHome`（mihomo 内核状态 + 启动/停止 VPN + `/connections` 实时连接 + 导出 CSV），CI r130 全绿（node 450/450、CTest 69/69、HAP 重建；设备离线，新页面真机未验）。K39 随旧栈删除关闭。

> ⑯ 21:1x 按用户指令「学习 iOS 平台 Loon 代理软件，优化项目布局和 UI」完成 Loon 式五栏重构：底部五栏（仪表 / 策略 / 请求 / 配置 / 设置），工具箱与原生配置改为「设置」里的覆盖层入口；新增 `MihomoDashboard` / `MihomoPolicy` / `MihomoRequests` / `MihomoConfigHome` / `data/VpnControl.ets`，删除 `MihomoCaptureHome` / `MihomoConnections` 及其路由；catalog/codec 的 44 个 feature 冻结未动。CI r132 全绿（node 451/451、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`、blocking 0）；设备离线，新布局**真机未验**（新增 K42）。详见 `mihomo/docs/TASK-BOOK-STATUS.md` 21:1x 节。

> ⑰ 21:2x 清理孤儿资源（三语言 `string.json` 的 `native_nav_capture` 键、`native_nav_capture.svg`、`native_nav_tools.svg`），CI r133 全绿（node 451/451、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`、blocking 0；Debug HAP `109,038,454 B / 3593BE33…`、Release HAP `102,924,955 B / 03C3D934…`）。设备仍离线，五栏布局真机未验（K42）。

> ⑱ 21:2x 新增 `test/ohos_mihomo_vpn_control_test.cjs`（8 例）把 `VpnControl` 的 K22 释放顺序、释放失败不请求隧道、60 次探测超时、启停失败路径钉在主机侧（变异验证通过）；CI r134 全绿（node 459/459、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、blocking 0；Debug HAP `109,038,457 B / 43261059…`、Release HAP `102,924,956 B / AAC329BB…`）。四个新页面的 UI 交互仍真机未验（K42）。

> ⑲ 21:5x 按用户指令「删除工具箱」：删除 `NativeToolsPage` 网格页、`NativeFeatureHub.toolboxEntry()`、`NativeUiStore.openToolbox()`、`NativeWorkspace` 的 `toolbox` 分支与三语言 7 个专用字符串；文件改名为 `nativeui/NativeToolRunner.ets`。六个编码/时间工具改从「全部功能 → 编码与基础」进入（目录仍冻结 44 个 feature）。CI r135 全绿（node 459/459、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、blocking 0；Debug HAP `109,014,161 B / DF0F1678…`、Release HAP `102,911,968 B / C45FAC74…`）。设备离线，真机未验（K42）。


> ⑲ 2026-12-19：MITM 续作 T1–T3.6 主机完成——证书向导（28 用例）、`96-mitm-device.ps1`（run-all 12 步，无设备 blocked exit 2）、HTTP/2 解密（Go 64/64，`-Http2` 12/12）、可选上游链（`MITM_UPSTREAM_OK`）、白名单热更新（`HOT_RELOAD_HOST_OK checks=74`）、K22 只读降级（ownership 18/18）、旧规则余项逐条 `unsupported`（legacy 16/16）、导出接系统分享（export 12/12）。设备 `5MT0226331013880` 离线，设备侧全部 blocked；详见 `mihomo/docs/MITM-PLAN.md` §17–§25 与 `review.md` 2026-12-19 节。

## 1. 结构性未完成 / 已确认偏差（不是等设备）

| # | 项 | 现状 | 缺口 |
| --- | --- | --- | --- |
| P4 #6 / #11 | ArkWeb 执行 `event`/`cron`/`generic`；goja 与 ArkWeb 同契约一致性 | ⚠️ 主机实现（K37）：页面内 ArkWeb 运行时仅前台 generic；后台 cron/event 仍 goja | 两个运行时共用同一套全局对象与 outcome 形状，ArkWeb 侧用 `<script>` + IIFE 执行（无 eval/Function）；真机桥接、WebView 权限与 JS 语义差异（`this`、异常、Promise 时序、同步死循环无超时中断）未验。 |
| P4 #8 | 模块 `[Rule]` / `[DNS]` / `[Host]` | ⚠️ 偏差（K24 / K33 / K36）：**配置级合并**，但 `[Host]` 已是按查询应答 | 不是内核 rule/dns 生命周期钩子：`[Rule]`、`[DNS]`、`[Host]` 都只在合并候选里写 config；`[Host]` 由内核 `dns/middleware.go` 的 `withHosts` 在缓存/上游前应答（真正的按查询应答，限域名→地址映射，不能按查询内容编程）。脚本仍无法挂到规则命中 / DNS 查询。 |

### 脚本引擎的边界

- ~~**远程 `script-path` 不支持**~~：2026-12-18 14:5x 已修复——`ScriptRemote.ets` 只接受 `https://`，下载到 `<filesDir>/script-cache/`（单脚本上限、文件名取 URL 哈希），`ScriptRun` 执行前替换路径；下载失败回退到已缓存副本，未缓存则报错。
- ~~**模块 `[Script]` 的任务类声明不执行**（K31）~~：12:35 已修复——`ModuleScripts.ets` 下载全部 `[Script]` 脚本体，`MitmHooks.collectModuleAdditions()` 产出任务类声明，`MihomoScripts.mergedDeclarations()` / `ScriptTaskHost` 合并后使用。自动调度已迁入 VPN 扩展进程（K32，12:46），不再依赖脚本页挂载。
- ~~**`event` 的触发范围有限**（K32）~~：12:46 已修复——cron/event 由 VPN 扩展进程的 `ScriptTaskHost` 调度（`MihomoVpnAbility.onCreate` 启动、`onDestroy` 停止）；`vpn-start`/`vpn-stop` 由宿主自身触发，`network-change` 用扩展进程内的 NetConnection。边界：宿主在隧道启动时读一次声明，改声明或启停模块脚本后需重启隧道才生效；`vpn-stop` 在 onDestroy 里尽力触发（异步读 preferences，进程立即退出时可能来不及）；`generic` 仍只在脚本页手动执行；真机扩展进程内触发未验。
- **`$httpClient` 受限**：只允许 `http://127.0.0.1:<external-controller 端口>` 且需要 secret，外域拒绝（设计如此）；MITM 钩子内的 `$httpClient` 默认禁用。
- ~~**引擎按需下载**（K15）~~：2026-12-18 15:0x 起改为**内置**；2026-12-20 真机确认 rawfile/`filesDir` 的 .so 无法 dlopen（系统只允许签名 `libs`），已改为打进 `libs/arm64-v8a/libmihomo_script.so` 并由宿主直接加载，脚本页不再显示安装/下载入口。

### MITM 组件的边界 / 缺口（2026-12-19 更新，T1–T3.6）

- ~~**上游 TLS 不校验证书**~~ → **2026-12-18 12:26 已修复（K34）**：源站侧改为 Go 系统池 + `upstreamCaPaths` 校验（HarmonyOS 系统 CA 目录由 `MitmApi.upstreamTrustPaths()` 传入），未受信源站回 502 + x509 错误；设备侧尚未实测。
- ~~**被解密的流量直连源站**，不走订阅节点~~ → **2026-12-19 已补可选上游链（T3.2）**：`Config.Upstream` 支持 `http/https/socks5`（默认关闭=直连）；上游失败回 502 + 记录 error，不静默直连；启动拒绝自指/信任路径含本代理 CA 的环路；凭据不进记录。主机双跳 E2E `MITM_UPSTREAM_OK` 通过（`MITM-PLAN.md` §20）；设备未验。
- ~~**只解析 HTTP/1.1**~~ → **2026-12-19 已支持 HTTP/2 解密（T3.1）**：ALPN `h2`/`http/1.1`，`net/http` 统一 Handler，顺序与 h1 一致；Go 64/64、`verify-mitm-host.ps1 -Http2` 12/12 streams（`MITM-PLAN.md` §19）。**QUIC/UDP 仍不过 HTTP 代理，不提供 HTTP/3 解密**（保持盲隧道并文档说明）。
- ~~**白名单变更需重启 VPN**~~ → **2026-12-19 已支持热更新（T3.3）**：allow-list 文件 500 ms 轮询 + 保存时原子替换内核路由（失败回滚），`HOT_RELOAD_HOST_OK checks=74`（`MITM-PLAN.md` §21）；设备未验。
- **注入前置条件**（`MITM-PLAN.md` §7.3）：config 里非空的 inline `proxies:` 列表、没有顶层 `proxies` 键、已有同名 `MITM` 代理，都会拒绝注入（K25 已把合并订阅场景改成扩展块式代理列表，但限制仍在）。
- **CA 需用户手动装入系统/用户证书库**（`MITM-PLAN.md` §17）：2026-12-19 补全证书向导（导出/信任检查/安装引导/移除指引/重置二次确认）；用户证书库读不到时状态为 `unknown`，不伪造“已信任”；不承诺绕过 SSL Pinning。
- ~~**导出只在应用私有目录**，未接系统分享面板~~ → **2026-12-19 已接系统分享（T3.6）**：私有导出始终先写，再调 HMS ShareKit 文件分享；成功/取消/不可用三路径保留私有路径（`MITM-PLAN.md` §24）；HMS Core 缺失或分享面板失败走回退；设备未验。
- **K22 只读降级（T3.4）**：扩展进程持有的 MITM 监听页面不能停止——页面明确显示“VPN 扩展进程托管…要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。”并刷新所有权状态（`MITM-PLAN.md` §22）；冲突时页面释放自己的监听、失败不请求隧道。
- **旧规则迁移余项（T3.5）**：blockResponse、rewrite 的 header/body/query/请求行操作、breakpoint、crypto 均逐条 `unsupported` 报告（含内联 items、文档计数），不静默丢弃；矩阵见 `MITM-PLAN.md` §23。
- **设备侧（2026-12-19 实测）**：`run-all` 12/12 pass（`RUN_ALL_PASSED`），`96-mitm-device.ps1` 自动 18/18 pass（`MITM_DEVICE_OK`，证据 `mihomo/build/device-evidence/20261219-115732-run-all/`）；修复了沙箱权限导致 CA/导出不可读（改为 DEBUG-only `mitm-ca`/`mitm-export` 分块回传）与 hop 检查（改用系统浏览器第三方请求，因 VPN `blockedApplications` 排除本应用包）。**仍待人工**：D2 页面导出 CA、D3 系统信任 CA、D5 浏览器/应用查看、K22 只读提示 UI；浏览器尚未信任用户 CA（D9）。

### 表单 / 其他代码层不完整

- **`dns.nameserver` 无法在 PATCH 表单改**：它是 9 个字段里唯一的 `apply: 'reload'`（`mihomo/app/ets/config/ConfigSchema.ets:116`），`ConfigFormModel.ets:86` 提示「需要整份配置重载，暂不支持直接修改」；首页另有独立的 DNS nameserver 编辑区（`MihomoIndex.ets:659`）走整份热加载。
- ~~**旧 `VpnTunnel.ets`（旧 native 抓包栈，不是 mihomo VPN 路径）**~~：20:41 已按用户指令整体删除（`ets/vpn/` 目录不复存在），下列边界仅存档：仅 IPv4；不做分片重组（`:352`）；丢弃 ICMP；非 TCP/UDP 协议丢弃（`:362`）。

## 2. 接受风险 / 平台限制（已记录，非待办 bug）

| 编号 | 内容 |
| --- | --- |
| K11 | 订阅 URL、节点凭证、配置文本在应用沙箱内明文落盘；没有单独的过期清理，清理方式=删除应用数据 |
| K12 | `SAFE_PATHS` 环境变量无法注入 OHOS VpnExtension；内核 `allowUnsafePath=false` 默认检查仍在 |
| K13 | 内核写回的运行配置可能含 secret（沙箱内） |
| K14 | cron/event 调度依赖隧道进程存活（隧道关闭或被系统终止后停止，无独立系统闹钟唤醒） |
| K15 | ~~goja 引擎要外部托管下载，正式 URL 未定~~ 已内置 `libmihomo_script.so` 到签名 `libs/arm64-v8a/`，宿主启动直接加载；HTTPS+SHA-256 更新通道的正式 URL 仍为占位 |
| K16 | MCP HTTP 传输只在回环、Origin 白名单（默认 stdio） |
| K17 | API 27+ 未适配（基线固定 API 26） |
| K18 | 签名与安装材料依赖环境 |
| K23 | 热重载依赖 `runtime.json`；记录缺失时只能重启 VPN |

## 3. 质量债

- ~~**弃用 API**：`getContext(this)` 7 处未迁移（K29）~~ 12:37 已迁移完毕：7 处改为 `this.getUIContext().getHostContext()`，逐点处理 `undefined` 与初始化时机（`MihomoMitm` 改到 `aboutToAppear` 赋值、`MihomoIndex` 收敛为 `uiContext()`）；`getContext(` 检索为 0，真机页面行为未验。
- **ArkTS 警告**：14:25 已收敛到 **4 行 = 2 条互异 NAPI 未校验提示**（`libaquascope_core.so` / `libmihomo_mitm_napi.so`，工具链提示，无代码手段消除，K35）。过程（均为 `ArkTS:WARN File` 行数）：160 → 36（r100，124 行 SDK `@throws` 警告：12 个文件对 SDK 调用包 `try/catch`）→ 16（r101）→ 6（r103，16 行 syscap 警告：`OhosServices.ets` 4 处 `canIUse('SystemCapability.…')` 守卫 + `ScriptEngine.sha256` / `MihomoController.generateSecret` 加 `@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })`）→ 4（r105，2 行 2in1 警告：`NativeSystemBars.sync()` 加同一注解，SDK 文档说明该 API 在 2-in-1 上不生效、no-op）。测试桩 `test/support/ohos_runtime.cjs` 与 `test/support/native_runtime.cjs` 补 `@kit.BasicServicesKit`；`docs/ohos-api-compatibility.md` 同步说明。详见 `mihomo/docs/TASK-BOOK-STATUS.md` 14:25 节与 `mihomo/docs/KNOWN-ISSUES-20261217.md` K35。
- **R18 K29 后续（2026-12-20）**：12:37 的 7 处迁移是旧时点。新页面曾再次引入 5 处 `getContext(this)`，已于 R18 移除并加 AST 扫描回归断言；两树 79/79 字节一致。仅主机/编译验证，当前包真机交互待验；详见本文件末尾 R18 补记。

## 4. 已对账的过期文档 / UI 文案（2026-12-18 12:30 已修正）

| 位置 | 过期点 |
| --- | --- |
| `mihomo/app/ets/pages/MihomoModules.ets:254`（及 ohos 镜像） | 「脚本执行依赖 MITM 钩子，尚未接线」——模块 `[Script]` 已接 |
| `mihomo/docs/DELIVERY-GUIDE-20261217.md:64` | 「HTTPS 报文改写…尚未实现」 |
| `mihomo/docs/SECURITY-GATES-20261217.md:12` 行 5 | MITM「延后」、模块 `[MITM]`「不支持」 |
| `docs/P4-SCRIPT-ENGINE-20261217.md:43,77,183,204` | 「未接流量」「尚未接线」等多处 |
| `mihomo/docs/KNOWN-ISSUES-20261217.md` 顶部「能力缺失」表 | K1「设备集成待做」、K3「插件包执行面缺失」 |
| `mihomo/docs/MITM-PLAN.md` §3 / §6 | 把 MITM 集成写成「待执行」 |
| `mihomo/docs/TASK-BOOK-STATUS.md` 104–112 | 统计仍是 ✅50/⚠️8/❌3（旧）与旧的未完成项优先级 |
| `mihomo/docs/KNOWN-ISSUES-20261217.md` 顶部真机状态段 | 仍停留在 2026-12-17 20:24 的 10/10 |

## 5. 旧 native-backend 栈（与 mihomo 新栈并存）

- `.codeartsdoer/specs/ohos_native_backend/reports/P6-audit.json`：blocking 0、unimplemented 0、unmapped 0、capability_gap 0、port_pending 0、**unverified 11**。这 11 组全是「host/编译通过、设备未验证」：5.1 启停、5.2 转发、5.3 证书、5.4 拦截、5.5 断点、5.6 VPN/后台、5.7 详情、5.10 导出、5.13 工具、5.14 MCP/远程、5.16 兼容迁移。
- `.codeartsdoer/specs/ohos_native_backend/requirements-trace.md`（2026-11-15）状态同样多为「设备未验证」。

## 6. 只剩设备验证的项（本轮按要求不展开、不执行）

- 矩阵里的 11 个 ⚠️：P1 #9（设备侧死锁 / 重复监听故障注入）、P2 #2 / #7（UI 交互与排序）、P3 #2（连接页 UI）、P3 #6（MITM 设备链路——自动链已通过，D2 页面导出/D3 系统信任 CA/D5 浏览器查看待人工）、P3 #7（大流量内存与滚动流畅度）、P3 #9（设备断线注入 / ArkTS WebSocket 语义）、P4 #6（ArkWeb 页面内运行时仅前台，设备桥接未验）、P4 #8（配置级合并 + `[Host]`，偏差；设备未验）、P4 #11（双运行时契约一致、真机语义未对比）、P5 #8（L3 报文查看设备 UI）。
- ~~`rerun-run-all`（设备 `5MT0226331013880` USB Offline）~~ 18:23 设备恢复在线后已重跑：**11/11 pass**，
  证据 `mihomo/build/device-evidence/20261218-182315-run-all`；注意 bundle 必须是 `com.aquascope.app`（不是 `com.example.mihomo`）。
- K21、K22、K24、K25、K26、K27、K28、K29、K32、K33 的设备侧仍待逐项验证。
- ~~**K38（新，阻塞 UI 验证）**~~：19:37 **已按用户选择接入原生 UI 并在真机验证**。入口在「设置 → mihomo」（`NativeFeatureHub` 注册）；`MihomoIndex` 的 5 个入口（高级面板 / 实时连接 / MITM 状态 / 脚本 / 插件包）真机逐一点击可达，系统的 Back 与「返回」按钮共 3 条返回路径均回到 hub。期间发现并修复：K40（网页面板桥接调 `registerJavaScriptProxy` 过早失效 → 改用声明式 `.javaScriptProxy` + `onPageEnd` 校验，修复后点「发送」得 HTTP 200）、K41（`MihomoIndex` 无滚动、下半页不可达 → 加 `Scroll`，滑到底部可读规则并点「读取规则」得 1/1）。设备证据见 `KNOWN-ISSUES-20261217.md` K38–K41 节。 **19:50 已按用户指令删除「高级面板」入口及其页面/桥/资产/测试；剩余 4 个业务入口与 hub Scroll 在 Debug r127 真机复验通过（见 TASK-BOOK-STATUS 19:50 节）。**
- ~~**K39（新）**~~：20:09 已定位为旧抓包栈 `VpnTunnel.readLoop()` 的 EAGAIN 空读噪音；**20:41 用户决定「弃用旧抓包栈 使用新的」，旧栈（含 `VpnTunnel.ets`）已整体删除，K39 关闭**。临时页面 `MihomoCaptureHome` 已在 21:1x 的 Loon 式五栏重构中删除，由 `MihomoDashboard` / `MihomoPolicy` / `MihomoRequests` / `MihomoConfigHome` 取代；见 `KNOWN-ISSUES-20261217.md` 20:09/20:41 节与 `TASK-BOOK-STATUS.md` 21:1x 节。
- MITM 设备全链与 CA 信任仍需要用户在系统设置信任 CA。

## 7. 如果要继续做，建议的优先级

1. ~~**过期文案 / 统计对账**~~ 12:30 已完成；19:37 起 K38 真机验收的结论已同步回本文件与 `KNOWN-ISSUES-20261217.md`。
2. ~~**模块任务类脚本**（K31）~~ 12:35 已完成；~~**`event` 触发范围**（K32）~~ 12:46 已完成（宿主在 VPN 扩展进程）；剩余边界见 §1，真机待验。
3. ~~**`getContext` 7 处**（K29）~~ 12:37 已完成；~~ArkTS 剩余 160 行警告~~ 14:25 已收敛到 4 行（仅 2 条 NAPI 未校验提示）。
4. ~~**ArkWeb 第二运行时**~~ 16:5x 已按用户选择落地**页面内（仅前台）**版本（K37）；后台执行仍归 goja。DNS 按查询改写已在不改内核的前提下用 `[Host]` → `hosts:` 落地（K36，限域名映射）；若需要「按查询内容编程」才需要改内核。

## R18 补记（2026-12-20，主机门禁，不替代设备）

- 镜像：`mihomo/app/ets` 补齐 `config/Appearance.ets` / `data/VpnStateCopy.ets`，`tool/check_mihomo_entry.py` 现双向检查缺失和内容漂移；79/79 个 `.ets` 字节一致。K29 近期新页面重新出现的 5 处 `getContext(this)` 已迁移到 `getHostContext()` 并处理缺上下文，Node AST 用例排除注释/字符串，主机复验过；历史 12-18 的“7 处已迁移”是当时结论，不作为新包的设备证据。
- 引擎仍打入签名 `libs/arm64-v8a/`，不需原 rawfile 下载；正式 HTTPS+SHA-256 更新 URL 仍占位。12-20 的真机记录只确认引擎加载/宿主启动，**脚本实际执行未真机验证**。
- 应用过滤：off/allow/block 已接 VPN 扩展，主机模型/接线用例存在，手动包名输入；保存后须重启 VPN；`block` 模式 256 UI 上限与为本应用预留 1 位后实际 255 个外部应用的上限不一致，页面/存储异常与完整设备回归待补。
- 外观和品牌：`system/light/dark` 与减弱动效的冷启动行为未在 R18 HAP 上逐项验收；品牌 1.6 s 时间线结束不等待 `homeReady`，慢初始化可能露出 loading；异步初始化的 shutdown/retry/迟到 resolve 有主机桩测试，真机冷启动时序未验。
- **R18 主机盘点补充（A1）**：`NativeEditorState.ets` 仍在且生产树仅见自身定义，历史 A1 清理记录不能证明当前树零引用完全清零；未做源集/HAP 归因前不删文件。
- 旧 C++ 源集仍在 HAP，`NativeUiStore` 还使用 `getSnapshot`（启动/前台）和 `setCapture` 分支；包体 ≤60 MB 目标未达成，发布 `dist/unsigned` 仍为旧包，不据此发布。
- 当前树设备侧 `run-all` 未重跑；旧 2026-12-19 12/12 仅对应 A2/A3 之前的 HAP。D2 页面导出 CA、D3 系统信任 CA、D5 浏览器/应用查看、D9 范围判定、K22 只读提示等仍待人工；功能审计 `unverified=11` 保持。
- 主机证据：`build/logs/r18-ci-final-20261220.log` 退出 0，CTest 69/69、Node 663/663、API 20 兼容包与 Debug/Release HAP 检查通过；审计 `blocking=0`。HAP SHA-256 见 `build/artifact-hashes-{debug,release}.json`。以上不证明当前包设备行为。
