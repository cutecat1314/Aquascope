# 任务书 P0–P5 完成度矩阵（2026-12-17）

来源：`mihomo鸿蒙项目开发任务书.md` 第 74–196 行（P0–P5 的七项/项验收条文）。
本文件只记录**证据可查**的状态。2026-12-17 20:19–20:24 设备 `5MT0226331013880` 在线，`mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app -SkipHap` **10/10 pass**（证据 `mihomo/build/device-evidence/20261217-201947-run-all/`）；此前 20:04 首跑 8 pass / 2 fail（`tun-forwarding`、`policy-persistence`）的补丁已复验通过。下表已把对应设备条目从 📵 改为实测状态。未在真机上交互验证的 UI 条目仍标“UI 未验”，不冒充通过。

图例：

- ✅ 已实现，且主机侧门禁/测试可复现验证
- ⚠️ 部分完成：链路已有但缺关键一环，或仅到单元/代码层
- ❌ 未开始/未实现
- 📵 只能真机验收，尚未执行

## P0 工程基线

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | 三层目录结构、NDK 依赖固定、内核版本固定 | ✅ | `mihomo/{app,kernel,core/toolchain}` 结构；`docs/P0-REPORT.md:13` 记录 Go 1.23.11 / mihomo v1.19.35 / NDK clang 15.0.4；`TestKernelVersion` 断言 `v1.19.35` |
| 2 | VpnExtension 拉起 TUN、前台服务 | ✅ 代码 / ✅ 真机（读取面） | `MihomoVpnAbility`、`DevTun`、`DevMihomoEntry`；2026-12-17 20:04 `tri-interface` pass：`/configs` 200 `tunEnabled=true` `tunStack=gVisor`，`/version` v1.19.35，`/proxies` 8 节点，匿名 401（`mihomo/build/device-evidence/20261217-200448-run-all/tri-interface.json`） |
| 3 | 最小 config 模板、导出、更新 | ✅ | 模板源 `mihomo/core/config/config.min.yaml`，原样打包为 `ohos/entry/src/main/resources/rawfile/config.min.yaml`（`check_mihomo_entry.py` 校验字节一致）；`RawConfig.loadKernelConfig` 优先 rawfile、可被 `files/mihomo/config.min.yaml` 覆盖；设备产物 `build/device-test/mihomo-p1-20261216/config.min.yaml` |
| 4 | N-API 薄桥（start/stop/version/controller/config/prefs） | ✅ | `mihomo/core/mihomo-bridge` 20 个 cgo 导出；`MIHOMO_KERNEL_OK`、`P0_CHECK_OK` 均过 |
| 5 | 干净构建、顶旧 clean 重跑 | ✅ | CI 全量阶段（约 70 s）+ 多次 clean 构建；本轮 Debug HAP 增量 5.077 s |
| 6 | 真机连续起停 20 次 | ✅ 真机 | 2026-12-17 20:04 `start-stop` pass：requested 20 / observed 20，每轮 `ready=true`、`stopObserved=true`、`resourcesReleased=true`，readyMs 1860/1964/1988/1972…（`.../20261217-200448-run-all/start-stop.json`）；历史锁屏 10106102 失败见 `docs/P0-DEVICE-VALIDATION-20261216.md:54` |
| 7 | ArkTS 读 `/version`、`/configs`、`/proxies` | ✅ 主机 + ✅ 真机 | 主机真内核联调 `mcp/tools/verify-kernel.mjs` 15/15；设备 `tri-interface` pass：三接口 200 且解析成功、匿名 401；证据 `.../20261217-200448-run-all/tri-interface.json` |

## P1 启动、保活与体积

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | GODEBUG inittrace / pprof 基线 | ✅ 主机 + ✅ 设备 | 主机 `mihomo/tools/profile-startup.ps1` 两轮各 5 次：controller 就绪 507.6–557.4 ms（均值 516.1 / 523.3），包 init 185–363 ms/350 包（`@` 为累计偏移，不可求和）；`/debug/pprof/` 404（内核未暴露，偏差记录）。设备 arm64 `70-startup-baseline.ps1` pass：commandReadyMs cold 3591/3749/3859、warm 2559/2575/2545、recovery 2767/2886/2712（9/9 `tunEnabled=true`，`.../20261217-200448-run-all/startup-baseline.json`） |
| 2 | 启动路径去阻塞（订阅/DNS/规则/geo 按需） | ✅ 主机 / 📵 设备 | 订阅仅在导入/更新时联网（`MihomoIndex.ets:192`、`MihomoModules.ets:118/149`），启动只恢复内核；`profile-startup.ps1` 新增 socket 快照：就绪时本机监听 3 个、`externalRemotes=0`（5/5 次，证据 `startup-profile-20261217-183917`）；仓库无内置 geodata（无 `.dat/.mrs` 文件）、模板无 GEOIP/GEOSITE 规则，启动不会触发 geo 下载 |
| 3 | 常驻 + 异常退出检测 + 轻量恢复 + 持久化配置/策略/规则/节点/订阅 | ✅ 代码 / ✅ 真机 | `KernelSupervisor`、`KernelRecovery`（2 次失败重试、最多 3 次重建）、`MihomoSession.requestMihomo` 恢复请求、`state.json` 持久化当前策略/规则启用/订阅段；单测覆盖序列化。2026-12-17 设备 `80-auto-recovery` pass（kernelFault 6950 ms、ordinary-launch 1755 ms）；`85-policy-persistence` 独立运行 pass（`build\logs\r13-85b.log`：dev-config / select node-b / restart 后仍 node-b）；全量套件曾因 cache.db 遗留 node-b 触发脚本初始断言失败，已放宽；20:24 全量复验通过：node-a → select node-b → 重启 node-b |
| 4 | 体积：lite geodata、`.mrs`、单 ABI、`-trimpath`/strip | ✅ 主机 / 📵 设备 | 单 ABI（arm64）✅；`-trimpath -buildvcs=false` 已在 `build_so.ps1:116/140` 使用、Release `-s -w`；Release kernel 81,706,400 B；无内置 geodata 可裁（无 `.dat/.mrs`），`.mrs` 只在内置规则集场景有意义，当前不引入 |
| 5 | UPX/garble 仅做实验 | ✅ 主机实验 | garble v0.14.2（Go 1.24.5）从模块缓存构建成功，但对内核源码 `-literals build` 失败：`//go:linkname refers to net/http.(*Transport).RoundTrip ... add import _ "net/http"`（`github.com/metacubex/http` 的 linkname 与 garble 不兼容）→ 不采用；UPX 未安装（`where upx` 为空），且 OHOS dlopen 对压缩段的风险未证 → 不采用。同 flags 普通主机构建 60,446,720 B（sha256 `8724A1E2…`）可加载、`/version`=v1.19.35，证明 `-trimpath/-s -w` 不破坏加载（证据 `build/tmp/garble/`） |
| 6 | 后台保活：常驻通知、进程被回收后恢复代理 | ✅ 代码 / ✅ 真机（进程恢复） | VPN 前台服务通知；`requested` 偏好 + `EntryAbility` 侧 `restoreMihomo`；`MihomoVpnAbility.onDestroy` 不自停；2026-12-17 `background-recovery` pass：pid 39805→44793、config/stages/secret 保留、explicitVpnRestart=true（`.../20261217-200448-run-all/background-recovery.json`） |
| 7 | 冷/热/恢复耗时与体积对比表 | ✅ 主机 + ✅ 设备 | 主机（1061/1618/2806 ms、81.7 MB）；设备 20:04 基线：commandReadyMs cold 3591/3749/3859、warm 2545–2575、recovery 2712–2886，native totalMs 137–155；证据 `.../20261217-200448-run-all/startup-baseline.json` |
| 8 | 自动恢复后配置与当前策略不丢 | ✅ 逻辑 + 单测 / ✅ 真机 | 恢复只重建运行态，配置来自 `config.min.yaml` 备份副本，策略/规则来自 `state.json`；恢复失败保留上次备份；2026-12-17 `80-auto-recovery` pass（faultInjected=true、kernelFaultReadyMs 8159、ordinaryLaunchReadyMs 1763、前后配置哈希一致 `7207cdcf…`）；`85-policy-persistence` 独立运行 pass（重启后仍为选中节点） |
| 9 | 无死锁、配置回退失败、重复监听 | ⚠️ | 单实例策略组事件、端口占用预检、启动失败清理路径；设备 start-stop 20/20、stage-timing、恢复轮次已通过；2026-12-17 20:52–21:02 10 分钟长跑（`95-soak.ps1`，120 采样，VPN PID 不变、PSS +11587 kB 有界、0 controller 失败）；2026-12-18 01:40–01:52 新增主机重启风暴 `verify-kernel-churn.ps1` 5/5（真实内核逐次启停：ready 515–554 ms、每次 selector 2 成员、端口均释放，`KERNEL_CHURN_OK`），并在第 1 轮注入“重复监听”：第二实例抢同一 controller 端口不夺权、第一实例保持健康；设备侧死锁/重复监听故障注入仍未做 |
| 10 | 发布包不含多余 ABI/geodata/debug 符号 | ✅ | `tool/check_hap_contents.ps1`（经 `tool/build_ohos_native.ps1` 调用）校验 HAP 内只含 `libs/arm64-v8a` 与必需 `.so`；2026-12-18 01:36 对 Release HAP `89,244,978 B` 单独复跑 `-ExpectNativeOnly`：EXIT=0、`HAP contents check passed`、`libs/arm64-v8a/{libmihomo,libmihomo_mitm,libmihomo_napi,libmihomo_mitm_napi}.so`，无 `.mrs`/调试符号目录（`build/logs/r52-hap-release.log`） |

## P2 配置可视化

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | 配置字段 Schema、自动表单与校验 | ✅ | `ConfigSchema.ets`、`ConfigPatch.ets`、`ConfigFormModel.ets`；单测 35 项（schema 9 + patch 12 + form 12 + 回归 2） |
| 2 | 模式/端口/节点切换、延迟排序、DNS 页面 | ⚠️ 代码 ✅ / 设备 controller ✅ / UI 未验 | `ProxyGroup.ets`、`YamlDns.ets`、`DnsPage`；主机真内核 `select`/`delay` 已验证；设备 `90-mcp-device.ps1` 2026-12-17 20:04 pass（11 pass/1 warn：`select_proxy`/`test_delay` 走真机 controller），排序与 DNS 页 UI 未验 |
| 3 | 订阅导入/更新/节点刷新 + 规则列表临时禁用 | ✅ | `Subscription.ets`（`updateFromSubscription`）、规则开关写回 YAML；单测覆盖 404、非 YAML、空正文。**2026-12-18 09:00 起订阅走合并导入**（`SubscriptionMerge.ets`：只拼 `proxies`/`proxy-groups`/`rules`/`proxy-providers`/`rule-providers`，不导入订阅的 dns/端口/tun/secret），否则真机上整份替换必然被 `MISSING_TUN_SECTION_ERROR` 拒绝；Node 13/13 + 真实内核门禁第 8 步（`HOT_RELOAD_HOST_OK checks=37`），设备未验（K21） |
| 4 | 单字段 PATCH + 整份 YAML 校验 + 备份 + 热载失败回滚 | ✅ | `ConfigReload.ets`：候选写入 → `PUT /configs` → 成功提升主文件；失败恢复 `previous` 备份；单测覆盖 4 种失败 |
| 5 | secret 安全存储 | ✅ 代码 / 📵 真机 | 本轮改为 Asset Store Kit（`SecretStore.ets`）；旧 preferences 值自动迁移并删除；Asset 不可用回退 preferences；secret 不进日志/界面 |
| 6 | ~~ArkWeb 本地面板~~（2026-12-18 19:50 按用户指令删除） | 已删除（不再要求） | 用户指令「删除高级面板」：`MihomoPanel` 页、`PanelBridge`、`rawfile/mihomo_panel/*`、路由与 hub 入口、`MihomoApi.getText/patchBody` 一并移除；新增 `test/ohos_mihomo_hub_page_test.cjs` 断言其不存在；控制器仍经 REST/MCP 可用，见文末 19:50 节 |
| 7 | 模式/节点切换即时生效 + 延迟真实排序 | ⚠️ | 主机真内核 `PATCH /proxies` 已验证；设备 20:04 MCP `select_proxy`/`test_delay` 经真机 controller 回读通过；UI 排序有单测、未在真机交互验证 |
| 8 | 订阅失败不影响现配置 | ✅ 单测 | 404/非 YAML provider 均保留旧状态；`update_subscription` 返回结构化错误 |
| 9 | 错误配置写入前拦截、失败回滚 | ✅ 单测 | 候选解析/空文件/无 proxy-group/PUT 失败 4 场景回滚验证 |
| 10 | 重启自动恢复原状态 + secret 不落日志/界面 | ✅ 逻辑 + ✅ 真机（恢复） | 恢复逻辑 ✅；secret 界面不展示、设备脚本只用 debug 标记；2026-12-17 `80-auto-recovery` 与 `85-policy-persistence` 真机通过（重启后选中节点保留），`background-recovery` controllerSecretKept=true |

## P3 抓包链路 L1/L2

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | WebSocket `/connections`、Bearer 或 `?token=` | ✅ | `ConnectionsWs.ets`（支持两种鉴权，URL 编码 secret）+ `normalizeConnectionsUrl` |
| 2 | L1/L2 连接列表、详情、域名/IP/进程/规则/代理链、搜索过滤断开 | ⚠️ 代码 ✅ / 设备读取 ✅ / UI 未验 | `Connections.ets` + `ConnectionsPage.ets`；主机真内核 `/connections` 形状已验证；设备 20:04 `mcp-device` pass（11 pass/1 warn，含 `get_recent_connections` 真机读取）；页面交互未验 |
| 3 | `find-process-mode: always` + sniffer 开关 | ✅ | 模板注入 `find-process-mode: always`、`sniffer: { enable: true, ... }`；`processName` 随连接下发 |
| 4 | 历史记录上限、后台降频、流式导出 | ✅ | 历史上限 60 条、页面不可见时降频；导出流式（逐行 `fs.writeSync`，O(1 行)）+ 保留策略（`RETAIN_EXPORTS=20`/`RETAIN_DAYS=7`，每次导出后清理）；10 分钟长跑 PSS 有界（+11587 kB） |
| 5 | 域名/规则/代理链/流量脱敏 + 敏感字段掩码 + pin 提示 | ✅ | `redactConnection`（规则、源 IP、源端口、`processPath` 掩码）+ L1 页“已脱敏，需要原文请用 pin 模式” |
| 6 | MITM 证书向导、L3 报文查看 | ⚠️ 主机 T1–T3.6 ✅ / 设备自动链 12/12 ✅ / 人工 CA 与 UI 待做 | 独立 MITM 代理 `mihomo/mitm`：HTTP/1.1+HTTP/2 解密（ALPN h2，Go 64/64、`-Http2` 12/12 streams）、可选上游链（`MITM_UPSTREAM_OK`）、白名单热更新（`HOT_RELOAD_HOST_OK checks=74`）、旧规则余项逐条 `unsupported`；证书向导（`MitmCertState`/`MitmCertStore` + 页面：导出/信任检查/安装引导/移除/重置二次确认，信任状态读不到即 `unknown`，28/28 用例）；L3 记录页读磁盘记录（K22，7/7 用例）、导出 JSON（512 KiB 截断）与系统分享（12/12 用例）；设备脚本 `96-mitm-device.ps1` 接入 run-all（12 步，无设备 blocked exit 2，自测 130）。详见 `MITM-PLAN.md` §17–§25；设备 `5MT0226331013880` 2026-12-19 实测：`run-all` 12/12 pass、`mitm-device` 自动 18/18 pass（`20261219-115732-run-all`）；人工项 D2 页面导出/D3 系统信任 CA/D5 浏览器查看仍未做，按 D9 记“浏览器尚未信任用户 CA” |
| 7 | 实时流畅、大流量不涨内存 | ⚠️ | 10 分钟长跑（120 采样、14.2 MB 浏览器流量）VPN PSS 有界、无重启；实际“大流量”与页面滚动流畅度仍未验（需 UI 交互或更高带宽） |
| 8 | L1 默认 MITM 关、导出不含明文敏感头 | ✅ | 默认 MITM 关闭；导出走同一 `redactConnection`，不含 `secret`/订阅 URL |
| 9 | 断线重连、长时间内存波动 | ⚠️ 主机真实断线注入 ✅ / 设备未验 | `ConnectionsSocket.ets`（单飞重连 + `generation` 守卫，退避 1/2/4/8/10/10 s，`stop()` 取消待定重连）+ `ConnectionsModel.ets`（空闲 `connections: null` 帧、null 字段、非对象元素不再抛异常，见 K27）；真实内核门禁 `mihomo/tools/verify-connections-reconnect-host.cjs` → `CONNECTIONS_RECONNECT_HOST_OK checks=9`（kill 内核后 1004/2009/4008 ms 重试、500 ms 窗口内最多 1 个 socket、重启内核后恢复、`stop()` 后无重试无新帧、错误 token 持续重试不崩）；单测 27/27（含变异验证：还原旧行为后 5 例失败）；10 分钟长跑 PSS 有界。**设备侧断线注入与 ArkTS 运行时 WebSocket 事件语义未验** |
| 10 | 导出/使用后敏感数据清理 | ✅ | 导出不落日志；新增保留策略（保留最近 20 份、7 天后清理，导出后自动执行，`cleanupOldExports` 5 个单测）；`toRow` 对 host/process/rule/chains 应用 `maskSensitiveText`（含新增断言）；内存列表仍 60/200 条上限 |

## P4 类 Surge 插件

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | 运行时实测（推荐 goja） | ✅ | goja `c933cf95e127`（GoVersion 1.16）嵌入；Go 单测 26（engine）+ 9（bridge）+ 8（loader）；单脚本约 2.6 MB、启动 19.5 ms |
| 2 | 脚本声明、全局对象、`$done` 契约与测试 | ✅ | 每个脚本独立 VM；注入 `$request/$response/$done/$httpClient/$persistentStore/$notification/console`；`$done` 二次调用/缺省/非对象均有测试 |
| 3 | 窄接口 `http-request`/`http-response` | ✅（代码）/ 设备待验 | MITM 代理内接钩子（`mihomo/mitm/hooks.go`）：请求可改 URL/method/headers/body，响应可改 status/headers/body，`{response:{...}}` 合成响应；快照由 ArkTS 导出 `manifest.json`（`MitmHooks.ets`），`$httpClient` 在钩子内默认禁用；HTTP/1.1 与 HTTP/2 共用同一 Handler，头部阶段/`requires-body`/Rewrite/Block/Map 顺序一致（`MITM-PLAN.md` §19）；Go 测试 64/64（含 h2 12 例）、主机 E2E `MITM_HOST_OK`；设备侧“启用脚本→抓白名单 HTTPS”未验 |
| 4 | 超时、并发隔离、异常捕获 | ✅ | 每脚本独立 VM + 默认 800 ms 超时 + panic recover；测试覆盖死循环/异常/缺 `$done` |
| 5 | `requires-body`、`max-size` 生效 | ✅ | `RequiresBody` 时空 body 直接 passthrough；`MaxBodyBytes` 默认 256 KiB、硬上限 8 MiB |
| 6 | ArkWeb 执行 event/cron/generic | ⚠️（主机）/ 设备未验 | 页面内 ArkWeb 第二运行时已实现（`ScriptWeb.ets` + `rawfile/web_runtime.html` + `javaScriptProxy` 桥，脚本以追加 `<script>` 元素（每次包 IIFE）执行，不使用 eval / Function 构造器 / 动态 import；仅前台手动试跑 generic，页面关闭即停止）；后台 cron/event 仍走扩展进程 goja。注入同一套全局对象与 outcome 契约，`test/ohos_script_web_runtime_test.cjs` 7/7；设备 `5MT0226331013880` Offline 未验桥接 |
| 7 | 面板脚本管理、插件包启停/更新/来源校验 | ✅（主机）/ 设备待验 | 脚本管理 ✅（列表/启停/删除/手动运行/错误展示）；cron 执行 ✅；cron 调 API 切节点 ✅ 引擎侧（`$httpClient` 只通本机 controller，Go 测试以 httptest 验证 204 回读）；插件包管理面 ✅（`MihomoModules` 页：URL/粘贴导入、`ModulePackage` 解析、`ModuleStore` 存储、启停/更新/删除、https+公网来源校验，Node 10/10）；执行面：`[URL Rewrite]` 已在 MITM 代理执行（`rewrite.go`，4 项测试）、`[MITM] hostname` 并入白名单、模块 `[Script]` 的 `script-path` 由 `ModuleScripts.ets` 下载到本地并合入快照（manifest 合并测试 5/5）、`requiresBody` 随快照导出（`go test` 16/16，`MITM-PLAN.md` §9/§10）；**模块 Rule 注入已补齐（2026-12-18 08:30–09:00）**：`ModuleRuleSync.ets`（白名单类型 + 保留 main 规则 + 剥离禁用模块）、`ModuleRuleApply.ets`（写候选 → `PUT /configs` → 失败回滚）、`ModuleFiles.ets`，`MihomoVpnAbility.startSession` 启动时合并、`MihomoModules`/`MihomoIndex` 启停后热应用；Node 13/13 + 27/27，真实内核门禁 `verify-module-rules-host.ps1` → `MODULE_RULES_HOST_OK checks=36`；**模块 `[DNS]` 配置级合并已补齐（2026-12-18 11:15）**：`ModuleDns.ets` 在 `ModuleRuleApply` 同一候选里合并/剥离 `dns:`，门禁 → `MODULE_RULES_HOST_OK checks=49`；设备未验（K24）；2026-12-19：旧规则迁移余项（blockResponse、rewrite 的 header/body/query/请求行操作、breakpoint、crypto）逐条 `unsupported` 报告（hash 16/16），白名单热更新与上游链见 `MITM-PLAN.md` §20–§23；设备未验 |
| 8 | rule/dns 钩子 | ⚠️ 偏差（主机已验证：配置级合并 + `[Host]` 按查询应答；设备待验） | 未接内核 rule/dns 生命周期（用户决策方案 A：不改内核）。模块 **Rule**、**`[DNS]`** 与 **`[Host]`** 均以配置级合并 + 热重载实现（不等于内核生命周期钩子）：`ModuleRuleSync` / `ModuleDns` / `ModuleHosts` 在 `ModuleRuleApply` 同一候选里写配置并 `PUT /configs`，失败回滚；`[Host]` 经内核 v1.19.35 `dns/middleware.go` 的 `withHosts` 在缓存/上游前应答，是真正的按查询应答（限域名→地址映射，不能按查询内容编程）；`verify-module-rules-host.ps1` → `MODULE_RULES_HOST_OK checks=65`（`/dns/query` 证 `nameserver-policy`；真实 UDP `dns.listen` 证 `hosts` 映射与剥离恢复，`GET /dns/query` 绕过 `withHosts`，见 K36）。设备未验 |
| 9 | MITM 后响应改写（`$done({body})`） | ✅（代码）/ 设备待验 | 响应钩子缓冲 body→执行脚本→重写 status/headers/body→回写客户端；`requires-body` 语义、`max-size` 上限与 `$done({body})` 均有 Go 测试；HTTP/2 同样支持头部阶段与响应改写（T3.1，Go 64/64）；设备侧未验 |
| 10 | 脚本异常/死循环/超时不崩不悬挂 | ✅ Go 测试 | engine 测试 4 类异常路径均返回结构化错误 |
| 11 | goja 与 ArkWeb 同契约结果一致 | ⚠️（主机契约一致，语义未对比） | 两个运行时共用 `$persistentStore` / `$httpClient` / `$notification` / `$done` 与 `webOutcomeJson` → `parseScriptOutcome` 同一结果形状；ArkWeb 的 JS 语义差异（异常类型、`this`、Promise 时序）未在真机对比，K37 |
| 12 | 内核升级只改窄接口适配层 | ✅ 设计 | `engine_loader.go` 隔离 goja API 版本；`ExecuteJSON` 稳定 ABI；升级只需重编 loader |

## P5 MCP 集成

| # | 任务书要求 | 状态 | 证据/说明 |
| --- | --- | --- | --- |
| 1 | stdio 薄封装 MCP server | ✅ | `mcp/`（TS，SDK 1.32.2）；`aquascope-mcp` 可执行；`AQUASCOPE_*` 环境变量 |
| 2 | 4 个只读工具 | ✅ | `get_version/get_proxies/get_connections/get_traffic` |
| 3 | 4 个写工具 | ✅ | `select_proxy/test_delay/test_group_delay/update_subscription` |
| 4 | 描述/Schema/参数校验/自纠错错误 | ✅ | 工具说明 + `inputSchema`；`validationError` 带字段/期望/建议；39 项测试（unit/server/origin） |
| 5 | 脱敏 | ✅ | `redactConnection`/`redactGroup`；secret、订阅 URL、规则、源 IP 均掩码 |
| 6 | 可选 Streamable HTTP：只绑回环 + 校验 Origin，非法 403 | ✅ | `mcp/src/http.ts` 绑 127.0.0.1；`origin.ts` 缺省允许非浏览器、未知/畸形 Origin 403；`verify-http.mjs` 7/7 PASS（含局域网地址拒连） |
| 7 | 无状态请求 | ✅ | 无 `Mcp-Session-Id`；每请求新建 Server+Transport（SDK 1.32 无状态 transport 不可复用） |
| 8 | L3 报文查看（MITM 依赖） | ⚠️ 主机 ✅ / 设备 blocked | MITM 代理可解密并落盘报文（h1+h2）；页面记录列表/body 预览（磁盘记录）、证书向导、导出 JSON + 系统分享（`MITM-PLAN.md` §14/§17/§24）；设备 `5MT0226331013880` 离线，真机 UI 与 CA 信任 blocked |
| 9 | AI 客户端能发现并调用 | ✅ 协议 + ✅ 真机 | stdio/HTTP 协议与工具清单已验证（`verify-kernel.mjs` 15/15、`verify-http.mjs` 7/7）；设备 `90-mcp-device.ps1` 2026-12-17 20:04：**11 pass / 1 warn / 0 fail**（warn 仅 `MCP_SUBSCRIPTION` 未设置；证据 `mihomo/build/device-evidence/20261217-200436-mcp-device`），`hdc fport` + 真 secret 路径实跑 |
| 10 | `select_proxy` 即时生效 | ✅ 真内核 | 主机真内核 select→回读 REJECT/DIRECT 通过 |
| 11 | 无状态每请求一致 + 脱敏 | ✅ | HTTP 冒烟：二次无状态调用一致；JSON-RPC 结果不含 secret |
| 12 | `get_recent_connections` 能总结域名/规则/代理链/流量 | ✅ 真内核 | verify-kernel 检查了 recent 列表形状与脱敏 |

## 统计与阻塞项

按条目统计（2026-12-18 16:50 逐行重算）：✅ 50，⚠️ 11，❌ 0，📵 0（共 61 条）。⚠️ 11 项是 P1 #9（设备死锁/重复监听故障注入）、P2 #2/#7（排序与 DNS 页 UI 未验）、P3 #2（连接页 UI 未验）、P3 #6（MITM 设备链路）、P3 #7（大流量/滚动流畅度）、P3 #9（设备侧断线注入未做）、P4 #6（ArkWeb 页面内运行时仅前台，设备桥接未验）、P4 #8（配置级合并 + `[Host]`，偏差；设备未验）、P4 #11（双运行时契约一致、真机语义未对比）、P5 #8（L3 报文查看设备 UI）；❌ 0。P4 #3/#7/#9 计入 ✅（代码/主机验证，设备待验已注明）。更细的未完成/不完整项盘点见 `mihomo/docs/OPEN-ITEMS-20261218.md`。2026-12-19：T1–T3.6 主机完成；设备实测 run-all 12/12、MITM 自动链 18/18；P3 #6 / P5 #8 仍按 ⚠️ 计入（D2 页面导出、D3 系统信任 CA、D5 浏览器查看等人工项未做，D9 记录浏览器未信任 CA）；无新增未验证契约项（仍 11）。

未完成项按优先级：

1. **只剩实机验证的项（设备 `5MT0226331013880` USB Offline 中）** — 上列 9 个 ⚠️ 的设备侧、MITM 设备全链与 CA 信任（需用户在系统设置信任 CA）、K21/K22/K24–K29/K32/K33/K34 的设备侧。`rerun-run-all` 等设备恢复后即可跑。K32 的扩展进程宿主（cron/event/vpn-start/vpn-stop/network-change）也已迁完，但同样只有主机验证。
2. **P4 rule/dns 生命周期钩子（#8 的剩余部分）** — 配置级合并（模块 `[Rule]` 与 `[DNS]`）已于 2026-12-18 落地并主机验证（`MODULE_RULES_HOST_OK checks=49`，设备未验）；**仍缺内核 rule/dns 生命周期钩子**，不随配置级合并而解决，需改内核或换方案。
3. **ArkWeb 执行（#6/#11）** — 已按用户选择实现**页面内 ArkWeb 第二运行时**（仅前台手动试跑 generic，VPN 扩展进程无 UI 仍走 goja）；后台事件触发仍是 goja。设备恢复后需验证 `javaScriptProxy` 桥接与两个运行时语义差异（K37）；不再计划 ArkWeb 后台执行。
4. **其余代码层不完整项**（不计入矩阵状态）：远程 `script-path` 已于 2026-12-18 14:5x 支持（`ScriptRemote.ets`，https 下载 + 本地缓存，K19 关闭）；goja 引擎正式托管 URL 未定（K15，内置引擎已随 HAP 打包，仅更新通道占位）、后台调度只随隧道进程存活（K14）等，详见 `OPEN-ITEMS-20261218.md`。`event` 的页面生命周期限制（K32）已于 12:46 解决（见文末）。
5. **已关闭历史项** — MITM 全链（主机端已完成：证书向导页、NAPI 桥、扩展进程启停、http-request/http-response 钩子、L3 报文页；设备侧仍待验）；长跑与内存（2026-12-17 设备 10 分钟长跑通过，大流量/断线注入/滚动流畅度仍未覆盖）；设备脚本缺口（`40-tun-forwarding`/`85-policy-persistence` 已修，2026-12-17 20:19–20:24 全量 10/10 pass）。

## 本轮（2026-12-17 19:30–20:13）设备验收新增

- 设备 `5MT0226331013880` 恢复在线；安装 `build\native-delivery\Debug\entry-default-signed.hap`（sha 22C84A1E2CC85848）后 dev 入口正常。
- 单跑 `80-auto-recovery.ps1` pass（kernel-fault 6950 ms、ordinary-launch 1755 ms、explicit-stop）；`85-policy-persistence.ps1` pass（dev-config → select node-b → restart 后 node-b，`build\logs\r13-85b.log`）；`90-mcp-device.ps1` pass（11 pass / 1 warn）。
- 全量 `run-all.ps1 -BundleName com.aquascope.app -SkipHap`：`mihomo/build/device-evidence/20261217-200448-run-all/summary.json`。pass 8：preflight、tri-interface、start-stop（20/20）、stage-timing（53 ms）、background-recovery（pid 39805→44793）、startup-baseline（cold 3591–3859 / warm 2545–2575 / recovery 2712–2886 ms）、auto-recovery（kernelFaultReadyMs 8159）、mcp-device。fail 2：tun-forwarding（tcp=2 udp=0 fake-ip-dns=2 rules=2）、policy-persistence（now=node-b 初始断言）。
- 修补（已在 20:19–20:24 复验）：`40-tun-forwarding.ps1` 用系统浏览器打开 `https://cloudflare-quic.com/` 触发 QUIC UDP/443（中间试过 `ping www.example.com`：解析到真实 IP 104.20.23.154，TUN udp 仍为 0，已撤掉）；`85-policy-persistence.ps1` 接受起始 node-a 或 node-b 并改选另一节点；`90-mcp-device.ps1` 修复 `Remove-ForwardedPort` 参数名；`70/80/85` 增加设备闸门；设备脚本自测 59/59（`build\logs\round14-selftest.log`）。
- 20:11:57 再次启动 ability 曾返回 `10106102`（设备锁屏）；20:16 用 `hdc shell power-shell wakeup` 唤醒后恢复，20:19–20:24 复验全绿。

## 复验（2026-12-17 20:19–20:24）全量通过

证据：`mihomo/build/device-evidence/20261217-201947-run-all/summary.json`（`run-all.ps1 -BundleName com.aquascope.app -SkipHap`，退出 0，`RUN_ALL_PASSED`）；日志 `build\logs\r14-runall.log`。10 项：preflight / tri-interface / start-stop / stage-timing / tun-forwarding / background-recovery / startup-baseline / auto-recovery / policy-persistence / mcp-device 全 pass（mcp-device 输出 11 pass / 1 warn / 0 fail）。

- `tun-forwarding.json`：`complete=true`，tcp=6，udp=2，fakeIpDns=3，rules=8；双向 UDP 例：`cloudflare-quic.com:443` up=2700 / down=3600，rule=Match，chains=DIRECT；另一条 up=3637 / down=14084（端口 443，host 为空）。
- `startup-baseline.json`：commandReadyMs cold 3753/3815/3848、warm 2595/2627/2701、recovery 4178/4096/4144；native totalMs 120–150。
- `start-stop.json`：observed=20，readyMs 1875–2526，全部 ready/stopObserved/resourcesReleased。`stage-timing.json`：totalMs=43。
- `background-recovery.json`：pid 56626→60776，explicitVpnRestart=true，kernelAutoRestart=false。`auto-recovery.json`：kernelFaultReadyMs=11592，ordinaryLaunchReadyMs=1756，faultInjected=true。
- `policy-persistence.json`：devApplied=true，policyPersisted=true，nowAfterDevConfig=node-a → nowAfterSelect=node-b → nowAfterRestart=node-b。另：`85` 在遗留 cache.db 为 node-b 的状态下独占复验也通过（node-b → select node-a → restart 后 node-a，`build\logs\r14-85.log`）。
- `40-tun-forwarding.ps1` 独立复验 pass：`mihomo/build/device-evidence/20261217-201900-tun-forwarding/tun-forwarding.json`（complete=true，tcp=6，udp=1，fakeIpDns=2，rules=7）。
- 主机门禁：设备脚本自测 `DEVICE_SELFTEST_OK checks=59`；`tool/ci_native.ps1` 全量 `EXIT=0`、`CI_TOTAL 78.96s`（`build\logs\round14-ci.log`）。

## 本轮（2026-12-17 20:45–21:15）长跑与导出保留

- **P1 #9 / P3 #4/#7/#9 设备长跑**：新增 `mihomo/tools/device/95-soak.ps1`（PSS/字节采样 + 浏览器 QUIC 流量 + 锁屏上滑回退）；
  10 分钟实测 120 采样、597.2 s，VPN PID 64509 不变、PSS 基线→尾中位数 97110→108697 kB（+11587 kB，阈值 16384）、
  峰值 +12775 kB、controller 120/120 成功、18/18 浏览器启动、约 14.2 MB 流量；证据 `build/device-evidence/soak-20261217-2051/`，
  口径见 `mihomo/docs/SOAK-20261217.md`。P3 #4 转 ✅；P1 #9、P3 #7/#9 保持 ⚠️（大流量/断线/滚动流畅度仍未覆盖）。
- **P3 #10 导出清理**：`ConnectionsExport` 增加 `RETAIN_EXPORTS=20`/`RETAIN_DAYS=7` 与 `cleanupOldExports`
  （导出成功后自动执行），`ConnectionsModel.toRow` 对 host/process/rule/chains 应用 `maskSensitiveText`；
  新增 `test/ohos_mihomo_export_test.cjs` 5/5，连接测试 11/11。P3 #10 转 ✅。
- 主机门禁：`typecheck_arkts.ps1` TYPECHECK_OK 30 文件（stub 补 `listFileSync`）；`check_mihomo_entry.py` MIHOMO_ENTRY_OK；
  `node --test test/ohos_mihomo_*_test.cjs` 121/121。
- 全量 CI（21:17–21:20）：`EXIT=0`、`CI_TOTAL 80.61s`，CTest 69/69、Node **362/362**、`COMPAT_OK api=20 warnings=0`、
  Debug+Release HAP OK、audit blocking 0 / unverified 11；HAP Debug 81,713,608 B `89A750F0…`、Release 75,730,758 B `719BF878…`（`build\logs\round16-ci.log`）。

## 本轮（2026-12-17 16:40–17:40）新增

- MCP 设备验收执行器：`mihomo/tools/device/90-mcp-device.ps1` + `mcp/tools/verify-device.mjs`；设备模式走 `hdc fport tcp:19090 -> tcp:9090`，主机模式用 `-ControllerUrl` 对回环 controller 自测；已接入 `run-all.ps1`（无设备时与其它项一样 `blocked`，退出码 2）。
- 主机自测实测（内核 v1.19.35）：**11 PASS / 1 WARN / 0 FAIL**，`select_proxy GLOBAL: now=REJECT` 回读 + 还原通过，`test_delay DIRECT` 115 ms；证据 `mihomo/build/device-evidence/<ts>-mcp-device/`。
- 设备仍离线（17:36 `hdc list targets` = `[Empty]`），设备证据未产生。

## 本轮（2026-12-17 17:44–18:25）新增

- **P1 #1 主机侧启动基线**：新增 `mihomo/tools/profile-startup.ps1`（5 次、`GODEBUG=inittrace=1`、`/version` 轮询、500 ms 采样）；controller 就绪 507.6–534.1 ms（均值 516.1），包 init 185–203 ms/350 包，`/debug/pprof/`=404；证据 `build/device-evidence/startup-profile-20261217-180544/`。矩阵 #1 由 ❌ 改 ⚠️ 主机/📵 设备。
- **交付层文档**：`mihomo/docs/SECURITY-GATES-20261217.md`（9 条安全门槛逐条证据）、`mihomo/docs/DELIVERY-GUIDE-20261217.md`（构建/安装/使用/排障/脚本/MCP 接入）、`mihomo/docs/KNOWN-ISSUES-20261217.md`（缺失/偏差/未验证/接受风险四类）。
- 修正矩阵两处失真：P3 #4 导出应为“已流式”（旧文字“内存拼装”是错的）；P4 #7 执行面依赖 MITM/内核生命周期，不能算独立可做。
- 新增无设备验收入口 `mihomo/tools/host-acceptance.ps1`（6 步，6/6 PASS）；修复 host C ABI 自检的
  Windows 加载器；红线自检扩到 23 项并随架构更新（内核配置无 script 段、引擎独立、goja 固定等）。

## 交付索引（2026-12-17）

- 构建/安装/使用/故障排查/脚本开发/MCP 接入：`mihomo/docs/DELIVERY-GUIDE-20261217.md`
- 统一安全与质量门槛 9 条逐条证据：`mihomo/docs/SECURITY-GATES-20261217.md`
- 已知问题与平台限制（缺失/偏差/未验证/接受风险）：`mihomo/docs/KNOWN-ISSUES-20261217.md`
- P1 主机启动基线：`mihomo/docs/P1-STARTUP-RECOVERY-20261216.md` 末节
- MCP 真内核联调：`docs/P5-MCP-20261217.md` §4；脚本引擎：`docs/P4-SCRIPT-ENGINE-20261217.md`

## 2026-12-17 21:50 MITM 代理核心（主机验证）

- 背景：固定内核 mihomo v1.19.35 无 MITM 能力；按“不重写内核”红线，MITM 作为**独立代理组件**（`mihomo/mitm`，Go 标准库）实现，内核通过 `type: http` 出站代理把规则流量交给它（回环），代理终止 TLS、抓包/改写后直连源站。
- 已实现：CA 签发与管理、CONNECT 选择性解密（`AllowHosts` 白名单，其余盲隧道）、请求/响应头+body 捕获（1 MiB 截断）、敏感头掩码（`***`）、记录环形上限 200、body 清理策略、cgo C ABI（`mitm_start/stop/status_json/recent_json/ca_path/clean_bodies/last_error`）、Windows 主机 harness。
- 证据：`go vet`/`go test` 5/5；`mihomo/tools/verify-mitm-host.ps1` → `MITM_HOST_OK records=2 bodies=3`（example.com GET 200 解密、Authorization=`***`；postman-echo POST 200、请求 body 20 B/响应 body 356 B、Set-Cookie=`***`）。方案与设备集成步骤：`mihomo/docs/MITM-PLAN.md`。
- 仍未完成：设备侧 NAPI 包装/构建打包/扩展进程启停/配置注入（http 代理+选择组+规则）/MITM 页面与 CA 导出向导/浏览器是否信任用户 CA 的实测；P4 #9 `requires-body` 报文改写在此基础上做。

## 2026-12-17 22:00–22:55 MITM 设备侧组件（编译/打包验证）

- **构建链**：`mihomo/tools/build_mitm_so.ps1`（arm64 c-shared，openharmony GOOS + OHOS clang，校验 8 个 `mitm_*` 导出，拒绝链接内核）→ `libmihomo_mitm.so` 6,571,552 B `69fee3dd…`；`mihomo/tools/build_mitm_napi.ps1`（clang，校验 `napi_module_register`/`.init_array`/dlopen 而非链接）→ `libmihomo_mitm_napi.so` 27,272 B `c40556ee…`；两 .so 入 `ohos/entry/libs/arm64-v8a/`。
- **ArkTS**：`MitmApi.ets`（NAPI 包装 + 记录形状 + 1 MiB body 上限）、`MitmRoutes.ets`（偏好 + `injectMitmRoutes`：`proxies: []`→MITM http 代理、`rules:` 后插 `DOMAIN-SUFFIX,<host>,MITM` 并前置 MATCH、订阅配置拒绝注入）、`MihomoController` 启动注入、`MihomoVpnAbility` 扩展进程自动启停、`MihomoMitm.ets` 页面重写（开关/白名单/记录/body 预览/清理）。
- **设备组件已打包**：FullHap Debug `BUILD SUCCESSFUL`；HAP Debug 87,861,214 B `C796910F…`（Release 同样 `MIHOMO_HAP_OK`）。
- **门禁**：`typecheck_arkts.ps1` 32 文件 OK；`check_mihomo_entry.py` OK；全量 CI `EXIT=0`、`CI_TOTAL 83.29s`、CTest 69/69、Node **362/362**、`COMPAT_OK warnings=0 native=8`、audit blocking 0 / unverified 11（`build\logs\r20-mitm-ci2.log`）。
- **教训**：Node 套件以 `test/support/ohos_runtime.cjs` 的 SDK 白名单拦截未知 `.so`，新增 `libmihomo_mitm_napi.so` 需同步加桩（`Unexpected SDK dependency` 由此而来）。
- **仍缺**：设备侧真实链路（安装 HAP → 开启 → 重启 VPN → 白名单域名 → 浏览器/应用实际被解密）；CA 安装到“用户证书”并验证浏览器是否信任（需用户授权，见对话中问题）；P3 #6 保持 ⚠️、P4 #3/#9 保持 ❌（钩子接入是下一步）。


## 2026-12-17 23:55 URL Rewrite / 模块 MITM hostname 生效

- P4 #7 执行面前进一步：启用模块的 `[URL Rewrite]` 由 MITM 代理执行（302 或改转发目标），`[MITM] hostname` 并入解密白名单；`requiresBody` 修复后脚本能拿到请求/响应 body。
- 证据：`mihomo/mitm` `go test ./...` 16/16（`rewrite_test.go` 4 项）；`test/ohos_mihomo_mitm_hooks_test.cjs` 4/4；`MIHOMO_ENTRY_OK`；`TYPECHECK_OK`；`MIHOMO_HAP_OK`。
- 仍未做：模块 Rule 注入、`script-path` 提取进快照、设备侧验证（设备离线 + CA 信任未授权）。

全量 CI（2026-12-18 00:00）：CI_TOTAL 79.96s、CTest 69/69、Node 366/366、COMPAT_OK warnings=0 native=8、Debug HAP 95,254,273 B sha256 616febc6…、audit blocking: 0。

全量 CI（2026-12-18 00:10）：`CI_TOTAL 78.50s`、CTest 69/69、Node 367/367、Debug HAP 95,270,571 B sha256 `f494feee…`、audit `blocking: 0`。

## 2026-12-18 00:15 MITM 主机 E2E 覆盖 URL Rewrite 两条路径

- `verify-mitm-host.ps1`：`MITM_HOST_OK records=4 bodies=4`（302 重定向 + 改写转发 + 请求/响应脚本同场景）；矩阵 P4 #7 的“栈内顺序”（rewrite 先于 hook）得到主机证据。

## 2026-12-18 00:25 MITM CA 导出（文档选择器）

- 新增 `data/MitmCertExport.ets` + MITM 页“导出 CA…”；`TYPECHECK_OK`（35 文件）、`MIHOMO_ENTRY_OK`、`MIHOMO_HAP_OK` 95,273,243 B；设备侧 picker/证书导入未验证。


## MITM CA 导出边界（2026-12-18 00:30）

- 页面导出的只有证书 ca.crt（PEM）；私钥 ca.key 以 0600 留在应用沙箱，不导出、不进备份、不进 MCP 输出。
- 导出的证书经系统文档选择器写到用户指定位置；应用不做静默安装，证书信任由用户在系统设置里确认。

## 2026-12-18 00:34 真机验收记录集中化

- 新增 `mihomo/docs/DEVICE-ACCEPTANCE-20261217.md`：环境（SGT-AL10/API 26）、产物、P0–P5 验收项 → 证据文件 → 数值/结论的对照表，并明确 7 条边界（MITM、断网、吞吐、UI、死锁注入等）。
- 数据源全部为 `mihomo/build/device-evidence/20261217-*`（最终 run-all 10/10 pass）与 `build/device-evidence/soak-20261217-2051`；交付指南 §8 增加索引行。

## 2026-12-18 00:38 验收证据身份（preflight host-artifact）

- `00-preflight` 先写 `host-artifact.json`：HAP path/size/sha256（`AQUASCOPE_HAP_PATH` 可覆盖）；设备缺失导致 blocked 时也会先落盘，`preflight.json` 同步 `hapSha256`/`hostArtifact`。
- 与本机产物核对：`95,273,243 B / 29D8EC8376013FEE957A2475AFAA6F2B6B096E61EF93810A34E853F7147D7FF6`，与 `DEVICE-ACCEPTANCE-20261217.md` 修正后的指纹一致。
- `test_device_scripts.ps1` 60/60 通过；本轮不改门禁/CI。

## 2026-12-18 00:46 验收文档可复验化

- 新增 `mihomo/tools/check_acceptance_doc.py`：扫描 `DEVICE-ACCEPTANCE-20261217.md` 中所有 `device-evidence` 路径，校验文件存在（通配符按 glob 展开，模板占位跳过）。当前 **15/15**，输出 `ACCEPTANCE_DOC_OK`。
- 验收表里的证据名全部改为**完整相对路径**（指向最终一轮 `20261217-201947-run-all/`），不再依赖“当前目录里应该有”的隐含假设；`dev/DEVICE-ACCEPTANCE` 的 §7 复现命令加入校验脚本。
- 校验脚本只在本地跑：证据目录不进仓库，CI 无法执行。

## 2026-12-18 01:00 requires-body 语义修正（P4 #3/#9 收口）

- 修正 MITM 钩子：未声明 `requiresBody` 的脚本看不到 body，也不能把真实 body 清空；声明后才注入。修复 header-only 请求钩子把 POST body 置空的回归。
- `mihomo/mitm` Go 测试 **19/19**；主机 E2E `MITM_HOST_OK records=4 bodies=4`；arm64 `libmihomo_mitm.so` debug 14,719,024 B `55e80e42…` / release 13,341,568 B `6ea28967…`；Debug/Release HAP 重建通过。
- 全量 CI `EXIT=0`：`82.52s`、Node 367、CTest 69/69、`COMPAT_OK warnings=0`、blocking 0（`build\logs\r46-gate.log`）。设备 01:00 仍 `[Empty]`。

## 2026-12-18 01:08 内核→MITM 链路主机验证

- 新增 `mihomo/tools/verify-kernel-mitm-host.ps1`：真实内核 `type: http` outbound → 本地 MITM 代理 → 上游，curl 经内核访问 `example.com` 返回 200 且 MITM 记录为 `intercepted`。
- 结果 `KERNEL_MITM_HOST_OK records=1 intercepted=1`；这是 P4 #3/#9 设备路径的拓扑级主机证据（此前只覆盖“直连代理”与“内核 API”两端）。
- 边界：主机证据；设备侧仍需重装 HAP + CA 信任后复跑。

## 2026-12-18 01:11 一键主机验收扩到 7 步

- `host-acceptance.ps1` 新增可选第 7 步 `kernel-mitm`（`-IncludeKernelMitm`，二进制缺失自动跳过）；实测 7/7 通过，证据 `build/device-evidence/host-acceptance-20261218-011100/summary.json`。
- 交付指南 §7/§8 与 MITM-PLAN §13 同步。

## 2026-12-18 01:24 导出原始报文

- `MitmApi.exportRecord`（IO 可注入）+ 页面“导出选中”：`<filesDir>/mihomo/mitm/exports/<id>.json`，含 record 与两份 body（512 KiB 截断）；脱敏已在代理侧完成。
- Node 4/4（文件名净化、body 落盘、截断、写失败），`TYPECHECK_OK`；文档 MITM-PLAN §14。
- 设备侧 UI 与文件落盘未验。

## 2026-12-18 01:26 全量门禁（导出原始报文）

- `tool/ci_native.ps1` `EXIT=0`：CTest 69/69、Node **371/371**、`COMPAT_OK warnings=0`、Debug + Release `MIHOMO_HAP_OK`、audit blocking 0（`build/logs/r49b-ci.log`，`CI_TOTAL 78.01s`）。
- 本轮 Debug HAP 95,287,898 B / sha256 `829B3D4E2FE6C4AF7E043E4AAE4A60A0EB4D0C2D9F4C260A8090810AA2AC9C00`。

## 2026-12-18 01:30 文档对账

- `DEVICE-ACCEPTANCE-20261217.md`：被测包行补两次重建（`3343D52DA…`、`829B3D4E…`），新增 §8 “01:26 增量（未上设备）”记录导出功能与设备待验项。
- `KNOWN-ISSUES-20261217.md` 新增 K20（导出未在设备验证）。
- `check_acceptance_doc.py` 复核 `ACCEPTANCE_DOC_OK`（refs 15/15）。

## 2026-12-18 01:33 矩阵路径对账

- 行 P0#3：删除已不存在的 `mihomo/template.py` 说法，改为实际模板源 `mihomo/core/config/config.min.yaml` → rawfile（字节一致校验）。
- 行 P1#10：`tool/60-hap-package.ps1` 不存在，改为 `tool/check_hap_contents.ps1`（由 `build_ohos_native.ps1` 调用）与 Release HAP 实际构成。

## 2026-12-18 01:36 Release 包内容复核

- 对 `build/native-delivery/Release/entry-default-signed.hap`（89,244,978 B）单独执行 `tool/check_hap_contents.ps1 -ExpectNativeOnly`：`EXIT=0`、`HAP contents check passed`，只含 `libs/arm64-v8a`，无多余 ABI/geodata。
- 证据 `build/logs/r52-hap-release.log`；矩阵 P1#10 补该次复核。

## 2026-12-18 01:40 内核重启风暴（主机）

- 新增 `mihomo/tools/verify-kernel-churn.ps1`：真实内核连续启停 5 次，每次断言 `/version` 200、selector 成员 2 个、停止后端口释放。
- 结果 `KERNEL_CHURN_OK runs=5`，ready 515–554 ms（`churn.json`），证据 `build/device-evidence/kernel-churn-20261218-014043`；并入 `host-acceptance.ps1 -IncludeKernelChurn`（第 8 步，可选）。
- 定位并修复脚本自身两个问题：`$runs` 与参数 `$Runs` 大小写不敏感冲突导致 Int32 转换错误；`"$i:"` 被解析为驱动器限定符，改 `${i}:`。

## 2026-12-18 01:52 重复监听注入（主机）

- `verify-kernel-churn.ps1` 第 1 轮追加：同端口启动第二个内核实例，6s 后断言第一实例 `/version` 仍 200；杀掉第二实例后再次断言第一实例健康。
- 结果：`duplicate listener: second kernel (pid 30280) did not steal the controller; first kernel healthy`；`KERNEL_CHURN_OK runs=5`。
- 观察：mihomo 对 controller 端口 bind 失败是“记录后继续运行（无 controller）”而不是退出；因此判定标准改为“第一实例不被夺权”，脚本首版“第二实例必须非零退出”的假设不成立（首版因此误报）。

## 2026-12-18 01:56 一键验收安装步骤

- `run-all.ps1` 增加 `-InstallHap`/`-HapPath`：验收前安装最新 Debug HAP；无设备时 `DEVICE_ACCEPTANCE_BLOCKED`（exit 2），安装失败 exit 1。
- 首次试跑暴露路径错误（`$root` 指向 `mihomo/` 导致 HAP 路径少一级），已改为 `PSScriptRoot` 上三级；复跑无设备返回 `DEVICE_ACCEPTANCE_BLOCKED`。
- 设备脚本自测 `DEVICE_SELFTEST_OK checks=60`（`build/logs/r57-selftest.log`）。

## 2026-12-18 02:04 MITM 主机长跑

- `verify-mitm-host.ps1 -SoakSec 120`：43 次代理请求 0 失败、47 条记录/47 个 body，`MITM_HOST_OK soak=43/0`（`build/logs/r59-mitm-soak.log`）。
- 首跑 `records=0` 属脚本等待窗口不足（harness flush 在 `-for` 结束后），上限已放宽；不涉及代理代码。
- 仍缺设备侧大流量/断流与 CA 信任后的全链验收。

## 2026-12-18 02:24 请求体改写 + 链路确定性长跑

- `verify-mitm-host.ps1` 增加请求体改写脚本：POST 响应 `"extra":"1"`、捕获请求体 `name=alice&token=abc&extra=1`，`MITM_HOST_OK`。
- `verify-kernel-mitm-host.ps1` 改用脚本内生成的本地 HTTPS origin（原先受主机残留 TUN 的 fake-ip DNS 影响偶发 502）；`MITM_HOST_OK`/`KERNEL_MITM_HOST_OK` 均可离线复跑。
- 链路长跑 `-SoakSec 90`：45/45 成功、46 条记录全部 intercepted。
- 主机残留 TUN（Meta Tunnel + 198.18.0.0/16 路由 + fake-ip DNS）是环境问题，未改动用户网络配置。

## 2026-12-18 02:26 host-acceptance 8/8

- host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn -StartupRuns 2：8/8 PASS（kernel-mitm 55.4s、kernel-churn 20.1s），证据 `build/device-evidence/host-acceptance-20261218-022410`；链路步骤已改本地 origin，可在无外网环境复跑。

## 2026-12-18 02:31 全量 CI 复跑

- 请求体改写 E2E 与链路确定性化之后复跑 `tool/ci_native.ps1`：EXIT=0、CI_TOTAL 82.44s、audit blocking 0（`build/logs/r65-ci.log`）。
- 主机门禁集合（host-acceptance 8/8 + CI）在同一提交态下全部通过；设备验收仍待设备。

## 2026-12-18 07:43-08:03 设备全量复验 11/11 + dev-config 缺陷修复

- 用户解锁设备后：`mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app -Secret <secret> -Cycles 20 -InstallHap -RunHap`
  -> **RUN_ALL_PASSED 11/11**（preflight / tri-interface / start-stop / stage-timing / tun-forwarding / background-recovery /
  hap-package / startup-baseline / auto-recovery / policy-persistence / mcp-device），证据
  `mihomo/build/device-evidence/20261218-075047-run-all/`，`manual=false`；`DEVICE_SELFTEST_OK checks=60`。
- 锁屏结论：`aa start` 返回 `10106102`（`The device screen is locked ... unlock failed`）是验收前置条件，不是产品缺陷；
  `uitest uiInput dircFling` 四方向与 `power-shell wakeup` 只能亮屏、过不了 PIN，脚本不绕过锁屏。
- **产品缺陷（已修）**：`ohos/entry/src/main/ets/mihomo/DevMihomoEntry.ets` 的 `DEV_CONFIG_TEMPLATE` 在端口收敛时被写坏
  （`external-controller: 127.0.0.1:` 缺端口 + 字面 `\n`），设备报
  `mihomo-p0 kernel start failed at start: config parse failed: yaml: line 9: mapping values are not allowed in this context`。
  恢复 `${CONTROLLER_ENDPOINT_PORT}` 插值与真实换行，同步 `mihomo/app/ets/DevMihomoEntry.ets`（`MIHOMO_ENTRY_OK`）。
  教训：改 `.ets` 模板字符串用 `build/logs/*.py` 脚本，不要用 PowerShell 内联 here-string（会吃掉 `${...}`、换行变字面量）。
- 重建 HAP：`95,287,900 B / sha256 D3F54DBAA56081F27BA0D64D8F7E7C79AAD9E5D5AB1E38E64A05E4AEA37D6F29`；
  `tool/ci_native.ps1` `CI_EXIT=0`、`CI_TOTAL 71.88s`、`blocking: 0`（`build/logs/r73-ci.log`）。
- 新证据实测：`stage-timing` `totalMs=54`；cold `commandReadyMs` 7856 / 7868 / 7751（应用内 `totalMs` 159/158/158，含脚本
  force-stop+唤醒开销；20261217 轮为 3753/3815/3848）；`kernelFaultReadyMs=11361`、`ordinaryLaunchReadyMs=2240`、哈希
  `7207cdcf...` 前后一致；policy `node-b -> select node-a -> 重启后 node-a`、哈希 `76605e69...` 不变；tun-forwarding
  `baseline=4 tcp=4 udp=1 fake-ip=2 rules=5 fresh=6 complete=true`；mcp-device `11 pass, 1 warn, 0 fail`
  （warn=未设 `MCP_SUBSCRIPTION`）。
- 文档修复：`DEVICE-ACCEPTANCE-20261217.md` 第 14/65 行原引用**不存在**的 `tool/run-all-device-tests.ps1` -> 改为
  `mihomo/tools/device/run-all.ps1`；证据路径切到 `20261218-075047-run-all`；新增 §10 锁屏闭环；
  `check_acceptance_doc.py` -> `ACCEPTANCE_REFS refs=15 found=15` / `ACCEPTANCE_DOC_OK`。
- 文档损坏修复：`TASK-BOOK-STATUS.md` 与 `review.md` 中由 PowerShell 双引号转义造成的字面 TAB / BACKSPACE
  （`` `t `` / `` `b `` 被解释为转义、反引号丢失）已还原为 `tool/ci_native.ps1`、`build/logs/r65-ci.log`、
  `build/device-evidence/host-acceptance-20261218-022410`、`audit blocking: 0`。
- **未验证改动**：`Start-MihomoDebug` 随后改为 force-stop 后轮询 `ps -ef`（800 ms 下限 / 2500 ms 上限）再 launch、唤醒仅在
  10106102 时执行；自测 60 项通过，但设备 08:02 变 `USB Offline`（`hdc list targets` -> `[Empty]`），真机未验，
  恢复连接后须用最终版 `lib.ps1` 重跑 `run-all` 刷新证据。

## 2026-12-18 08:06-08:10 Start-MihomoDebug 时序桩测 + CI 复跑

- 设备仍 `USB Offline`（`hdc list targets` -> `[Empty]`），无法真机验证 07:43 之后的 `Start-MihomoDebug` 改动，
  因此把该改动的时序与分支用桩 hdc 离线覆盖：`mihomo/tools/device/test_device_scripts.ps1` 新增
  `== debug start sequencing` 段（桩 `fake-hdc-start.cmd`，状态文件模拟进程消失/常驻、锁屏 10106102、无新 ready 标记）。
- 新增 20 项断言，自测 `DEVICE_SELFTEST_OK checks=80`（原 60）：
  1. 进程第二次轮询即消失 -> 只轮询 2 次；先 `aa force-stop` 再轮询、再 `aa start`；首次 launch 成功**不**唤醒；
     命令日志脱敏 `secret=<redacted>`（假 secret 不落盘）。
  2. 进程始终不消失 -> 轮询 >=10 次（800 ms 下限 + 2500 ms 上限）后仍 launch 并 ready，总耗时 <20 s。
  3. 锁屏 -> `uitest uiInput dircFling` 与 `power-shell setmode 602` 各一次、launch 重试恰好一次、
     返回 `screen locked` 原因且 <10 s 快速失败（不再等 18 s 标记）。
  4. launch 成功但无新 ready 标记 -> 按总超时退出，原因含 `fresh ready marker`。
- 踩坑：PowerShell 变量名大小写不敏感，`$busy` 与 `[switch]$Busy` 参数同名会报
  `Cannot convert ... String to type SwitchParameter`；已改名 `$busyFile` / `$launchedFile` 等。
- 全量 CI 复跑：`tool/ci_native.ps1` `CI_EXIT=0`、`CI_TOTAL 74.60s`、`blocking: 0`（`build/logs/r75-ci.log`）。
- 边界：桩测只证明时序与分支，**不证明真机耗时**；恢复连接后仍须用最终版 `lib.ps1` 重跑 `run-all` 刷新证据。

## 2026-12-18 08:30-08:57 整份配置热重载守卫 + MITM 路由收敛 + 启动期模块规则

- 问题（主机基线无占位符，所以此前从未暴露；真机才会炸）：整份热重载把磁盘 `config.min.yaml`
  （含 `__SECRET__` / `__TUN_FD__`）原样作为候选交给 `PUT /configs {path}` → 内核 400；订阅文本无 `tun:` 段 →
  `ReCreateTun` 关闭 TUN，且被提升为 main 后下次启动 `loadKernelConfig` 抛
  `saved mihomo config lacks runtime placeholders`。
- 内核语义核实（vendored v1.19.35）：`config/config.go:321` `FileDescriptor int`；
  `hub/route/configs.go:405-454` 解析失败 400 且运行配置不变；`hub/executor/executor.go:84-118`
  `ApplyConfig` → `updateTun`；`listener/listener.go:498-535` `ReCreateTun`（`Equal` 为真只 `OnReload`，
  否则 `closeTunListener()`）；`listener/config/tun.go:222` fd 变化即视为不等。
- 改动（`mihomo/app/ets`，已镜像到 `ohos/entry/src/main/ets/mihomo`，`MIHOMO_ENTRY_OK`）：
  - `config/ConfigReload.ets`：新增 `ReloadOptions{render}`、`hasUnrenderedPlaceholders`、`hasTunSection`、
    `UNRENDERED_PLACEHOLDER_ERROR` / `MISSING_TUN_SECTION_ERROR`；候选先渲染再写，两个守卫在**任何写盘之前**拒绝；
    提升的 main **保留占位符**；`rollbackConfig` 有 render 时走「渲染候选 → reload → 成功才回写 main」。
  - `config/HotReload.ets`（新）：`renderCandidate` / `hotReloadOptions` / `loadHotReload`
    （secret + runtime record，缺一即 `ok=false` 并给出原因）。
  - `data/RuntimeRecord.ets`（新）：`runtime.json`（`tunFd` + `writtenAt`，不含凭证）编解码与读写清除，全部走注入 IO。
  - `data/MitmRoutes.ets`：`stripMitmRoutes`（以本应用写入的代理条目为锚，只删自己写的行；还原顶层 `proxies: []`）
    + `applyMitmRoutes`（先剥离再按当前偏好注入）。
  - `vpn/MihomoVpnAbility.ets`：启动成功写 runtime record，停止/故障/销毁清除；`startSession` 先
    `ensureMitmProxy`（端口固定 `MITM_PORT`）→ `applyMitmRoutes` → `syncModuleRulesAtStart`。
  - 页面：`MihomoModules.applyRules`、`MihomoIndex.updateSubscription` / `saveDns` 传 `hotOptions`，
    失败时提示「重启 VPN 后再同步」。
  - `data/Subscription.ets`、`data/ModuleRuleApply.ets`：透传 `ReloadOptions`。
- 测试：新增 `test/ohos_mihomo_hot_reload_guard_test.cjs`（17 项）、`test/ohos_module_rule_sync_test.cjs`
  新增 1 项（占位符候选必须带 renderer）；全量 CI node `416 pass / 0 fail`。
- 真实内核主机门禁（新）`mihomo/tools/verify-hot-reload-host.ps1` → `HOT_RELOAD_HOST_OK checks=27`，
  已接入 `mihomo/tools/host-acceptance.ps1 -IncludeHotReload`。要点：未渲染 fd → 400 且运行配置不变；
  渲染后 204 且 fd 成为运行值（换 fd 也 204 且运行值跟着变 → 必须渲染**活动 fd**）；
  缺 `tun:` 段 → 204 且运行 tun 段被静默替换；候选 secret 变化不改变控制器鉴权；按路径 reload 不改写持久化文件。
- 聚合门禁：`mihomo/tools/host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn -IncludeModuleRules -IncludeHotReload`
  → `HOST_ACCEPTANCE 10/10 passed`（entry-contract / arkts-typecheck / engine-napi / mcp-kernel / mcp-http /
  startup-profile / kernel-mitm / kernel-churn / module-rules / hot-reload），
  证据 `build/device-evidence/host-acceptance-20261218-085611`。
- 全量 CI：`tool/ci_native.ps1` `CI_EXIT=0`、`CI_TOTAL 76.04s`、`blocking: 0`（`build/logs/r76-ci.log`；
  `r75-ci.log` 已被本轮覆盖，08:06-08:10 条目的数值按该条目历史记录为准）。
- 重建 HAP：`95,378,052 B / sha256 048C359962723CC467EF5E17D6E36727B1C7201D36CB79587BBB10C780E69D4A`
  （Debug signed；**设备未验**；`D3F54DBA…` 仍是 07:43 11/11 复验用包）。
- 新增已知问题（详见 `KNOWN-ISSUES-20261217.md`）：K21 订阅整份替换被拒（**合并导入未实现**，订阅导入暂不可用）、
  K22 MITM 代理所有权冲突（UI 进程与 VPN 扩展进程各自 `startProxy` 8899；扩展启动失败则不注入规则）、
  K23 热重载依赖 `runtime.json`、K24 启动期模块规则合并（设备未验）。
- 踩坑：①`stripMitmRoutes` 初版会删掉用户自定义 `MITM` 代理的规则 → 改为以本应用写入的代理条目为锚；
  ②注入端口曾用 `prefs.port`，而监听端口是 `buildConfig` 的 `MITM_PORT` → 统一 `MITM_PORT`；
  ③`host-acceptance.ps1` 头部是 `<# ... #>` 块注释（无 `#` 前缀），按 `#` 上下文打补丁会被拒。

## 2026-12-18 09:00-09:05 订阅合并导入（K21）

- 背景：守卫上线后，订阅「整份替换」在真机必然被拒（订阅文本没有 `tun:` 段），订阅导入/更新实际不可用。
- 实现 `mihomo/app/ets/data/SubscriptionMerge.ets`（新，已镜像到 `ohos/entry/src/main/ets/mihomo/data`，`MIHOMO_ENTRY_OK`）：
  - `MERGE_KEYS = proxies / proxy-groups / rules / proxy-providers / rule-providers`；
  - `splitTopLevelBlocks`：只识别第 0 列的顶层键，注释与缩进续行归属当前块，去 BOM、CRLF 归一；
  - `needsMerge(main)` = main 有顶层 `tun:` 段或仍含占位符；否则保持历史整份替换；
  - `mergeSubscriptionConfig(main, sub)`：保留 main 的键顺序，白名单段就地替换（只替换第一次出现），
    main 没有的段按**订阅文档顺序**追加；订阅没有任何白名单段 → `NOTHING_TO_MERGE_ERROR`；
  - 订阅自带的 `dns` / 端口 / `tun` / `secret` 一律不导入（设备侧运行信息只来自 main）。
- 接入：`data/Subscription.ets` 的 `updateFromSubscription` 在 `needsMerge` 时先合并再 `applyConfigText`，
  `SubscriptionOutcome` 新增 `merged`；`pages/MihomoIndex.ets` 成功提示追加「已合并导入（保留本机 tun/端口/DNS）」，
  合并后仍由页面重新应用模块规则。
- 测试：`test/ohos_subscription_merge_test.cjs` 13/13（顶层切分、替换/追加、忽略订阅 tun/secret/dns、
  重复键只替换首次、CRLF+BOM、渲染与占位符保留、拒绝路径零写盘、被拒候选不动 main、main 不可读回退整份替换）；
  既有 `test/ohos_mihomo_subscription_test.cjs` 4/4 行为不变。
- 真实内核门禁：`mihomo/tools/verify-hot-reload-host.ps1` 新增第 8 步，经
  `mihomo/tools/subscription-merge-cli.cjs`（与设备同一份 `SubscriptionMerge.ets`）生成候选 → 渲染 →
  `PUT /configs` **204**：运行中 tun 段保持（gvisor / 1400 / fd=42）、订阅 2 条规则按序生效、
  订阅代理 `merge-node` 已加载、订阅 `dns.nameserver` 与 `mixed-port: 7890` 未进入候选 →
  `HOT_RELOAD_HOST_OK checks=37`（原 27）。
- 全量 CI：`tool/ci_native.ps1` `CI_EXIT=0`、`CI_TOTAL 76.05s`、`blocking: 0`、
  node `429 pass / 0 fail`、CTest `69/69`（`build/logs/r77-ci.log`）。
- 重建 HAP：`95,394,892 B / sha256 8512107DAF06DAF7A9A8267329C92C3F4ADC54094588E2A39FAE434CBE460822`
  （Debug signed；**设备未验**）。
- 边界：合并只在文本层面拼接顶层段，候选仍由内核解析校验（400 即回滚）；设备侧未验，
  MITM 注入规则在订阅更新后需下次启动 VPN 才恢复。

## 2026-12-18 09:05-09:10 MITM 监听所有权收敛（K22）

- 背景：页面 `MihomoMitm.toggle` 会在 UI 进程起监听，VPN 扩展 `ensureMitmProxy` 也要绑同一端口；
  两个进程各持独立 NAPI 实例（记录只在内存），扩展绑不上就**不注入**规则——页面却提示「重启 VPN 后生效」，
  实际永远不生效。
- 实现 `mihomo/app/ets/data/MitmOwnership.ets`（新，已镜像）：纯函数
  `pageToggleAction(on, kernelRunning)` → `start` / `defer` / `stop`、
  `toggleActionMessage(action, kernelRunning)`、`releaseBeforeVpnStart(proxyRunning)`、`deferHint(pageProxyRunning)`。
- 页面 `MihomoMitm`：新增 `kernelReachable()`（控制器 `GET /version`，唯一的跨进程信号）；
  隧道运行中打开 → 只存偏好并提示「代理由 VPN 扩展托管，重启 VPN 后生效」（本页仍有监听时追加「会在下次启动 VPN 前释放端口」）；
  关闭 → 仍停本页实例，隧道运行中提示「重启 VPN 后停止解密」；启动失败分支保持原样。
- 页面 `MihomoIndex.startVpn`：请求 VPN 前若本页监听在跑则 `stopProxy()`，成功/失败都写进 `detail`。
- 测试：`test/ohos_mitm_ownership_test.cjs` 9/9。
- 全量 CI（`build/logs/r78-ci.log`）：`CI_EXIT=0`、`CI_TOTAL 75.86s`、`blocking: 0`、
  node `438 pass / 0 fail`、CTest `69/69`、`MIHOMO_ENTRY_OK`；重建 HAP
  `95,391,450 B / sha256 9C977F10DD2061FE70D6611ED960C8F313A44141F449BCF8E041609C4DD1546A`（设备未验）。
- 追加收敛（09:10）：`MitmOwnership` 增 `shouldReleaseForKernel(kernelRunning, pageProxyRunning)` 与
  `reconcileMessage()`；`MihomoMitm.reload()` 与「刷新」按钮在隧道运行且本页仍有监听时 `stopProxy()`，
  结果写入新增 `@State reconcileNotice`（页面单独一行提示，不被 `refresh()` 覆盖，`toggle` 时清空）。
  这覆盖了扩展自恢复启动 VPN、页面代理仍占端口的场景。
- 仍缺口（K22）：页面无法停止扩展进程持有的代理；隧道在页面未打开期间启动时要等页面再次打开/刷新才释放
  （扩展此时静默不注入，安全）；页面 CA 导出依赖运行实例，兜底 `${filesDir}/mihomo/mitm/ca/ca.crt`。
- 追加验证（`build/logs/r79-ci.log`）：`test/ohos_mitm_ownership_test.cjs` 11/11、`CI_EXIT=0`、
  `CI_TOTAL 75.38s`、`blocking: 0`、node `440 pass / 0 fail`、CTest `69/69`；HAP
  `95,396,067 B / sha256 EC1D91A93B038B19583E54084698F1DA3CEE4B57063526119A9F893CFBA83B9A`（设备未验）。

## 2026-12-18 09:10-09:20 合并订阅后 MITM 注入不再静默失效（K25）

- 背景：K21 的订阅合并会用订阅的**块式** `proxies` 列表替换 main 的 `proxies: []`，而
  `MitmRoutes.injectMitmRoutes` 只认 `proxies: []`，因此**合并之后 MITM 捕获静默失效**
  （`config already defines proxies; template shape required`）。K21 与 K22 各自都通过，但组合路径无门禁覆盖。
- 实现 `mihomo/app/ets/data/MitmRoutes.ets`（已镜像，`MIHOMO_ENTRY_OK`）：新增
  `topLevelKeyIndex(lines, key)`（正则 `^key\s*:`，只认第 0 列，组内缩进的 `proxies:` 不受影响）；
  `injectMitmRoutes` 改为按行处理——无顶层 `proxies` → `no proxies section`；行内空列表 `[]` → 去值后插入条目；
  块式（无值或仅注释）→ 在键行后插入；非空行内列表（`proxies: [{...}]`）→ `inline proxies list; template shape required`；
  自带名为 `MITM` 的代理 → `already injected`；`rules` 同样只认顶层键，规则插在 `rules:` 行之后。
  `stripMitmRoutes` 不变（锚定行形状不变），剥离后订阅代理原样保留，`removed` 只计本应用写入的行。
- 测试：`test/ohos_mihomo_hot_reload_guard_test.cjs` 17/17——块式订阅代理现在被扩展
  （`applied=true`、仅 1 个 MITM 条目、`HK-01` 保留、剥离 `removed=2` 且文本还原为订阅原文），
  行内非空列表与无 `proxies` 键仍拒绝。
- 真实内核门禁：新增 `mihomo/tools/mitm-routes-cli.cjs`（`--config/--out/--enabled/--hosts/--port`，
  经 `test/support/ohos_runtime.cjs` 加载与设备同一份 `MitmRoutes.ets`）与
  `mihomo/tools/verify-hot-reload-host.ps1` **第 9 步**（合并候选 → 注入 → 渲染 → `PUT /configs` **204**）：
  运行 4 条规则、MITM 规则排在订阅规则之前、`MATCH` 仍为末条、`/proxies` 同时含 `MITM` 与 `merge-node`、
  tun 段保持 gvisor / 1400 / fd=42 → `HOT_RELOAD_HOST_OK checks=46`（原 37）。
- 全量 CI：`tool/ci_native.ps1` `CI_EXIT=0`、`CI_TOTAL 76.12s`、`blocking: 0`、
  node `440 pass / 0 fail`、CTest `69/69`、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026`、
  `MIHOMO_ENTRY_OK`（`build/logs/r80-ci.log`）；重建 HAP
  `95,399,141 B / sha256 4005CC6A9FD2C86080A4263A4D15BC15DA83E44459EF15A1031987A61B7D1AFB`
  （Debug signed；**设备未验**）。
- 边界：订阅合并本身**不**热注入 MITM——用户更新订阅后仍需下次启动 VPN 才恢复捕获
  （页面热重载后的注入需另做）；注入仍只认顶层键，行内非空代理列表的文档会被拒绝而不是破坏配置；
  以上全部为主机证据，设备侧（真机 TUN、合并后热重载不中断流量）未验。

## 2026-12-18 09:20-09:32 订阅更新后按运行中状态恢复 MITM 路由（K26）

- 背景（K25 之后的残留缺口）：MITM 路由是 VPN 扩展启动时注入**内存模板**的
  （`MihomoVpnAbility.startSession`，不写回 `config.min.yaml`）。订阅更新会整体替换 `proxies` 与 `rules`，
  于是更新后扩展里的监听还在、配置却不再指向它，捕获静默停止直到下次启动 VPN。
- 实现 `mihomo/app/ets/data/MitmRestore.ets`（已镜像，`MIHOMO_ENTRY_OK`）：
  `mitmRestorePlan(rules, proxies, listenerUp)` 只认**运行中**的路由——`GET /rules` 里 proxy 为 `MITM`
  且类型与 `MitmRoutes.mitmRuleLineFor(payload)` 写出的类型一致的规则（内核运行态报
  `DomainSuffix` / `DomainWildcard` / `Http`，文档写 `DOMAIN-SUFFIX` / `type: http`，比较时折叠大小写与连字符）；
  **不读偏好**——隧道运行中页面只存偏好，未生效的偏好不得变成活路由，用户关掉的偏好也不得复活路由。
  `restoreMitmRoutes` 先剥离再注入并走 `applyConfigText`（候选 → 渲染 → `PUT /configs` → 提升，
  `config.previous.yaml` 保留回滚）。
- 安全闸门：运行配置没有本应用的 MITM 代理或规则、或回环端口**没有监听**
  （`MitmApi.isMitmListenerUp` 用 `socket.constructTCPSocketInstance()` 连接探测，监听可能在扩展进程）时
  一律不恢复，页面状态说明「重启 VPN 后生效」。
- 页面接线 `mihomo/app/ets/pages/MihomoIndex.ets`：`updateSubscription()` 先取更新前快照
  （`runningMitmPlan(api)`：读 `getRules()` / `getProxies()` + 监听探测），用同一个 `reload` 闭包完成
  `updateFromSubscription` 与 `applyModuleRules`，随后若 `plan.restore` 则 `restoreMitmRoutes(...)`，
  状态文案追加 `describeMitmPlan` / `describeMitmRestore`。
- 测试：`test/ohos_mitm_restore_test.cjs` 14/14——拒绝无 MITM 代理 / 外来类型代理 / 无 MITM 规则 /
  端口无监听；只保留本应用注入的规则（运行顺序、去重、跳过 `bad payload` 与 `IPCIDR`、跳过会被改写类型的
  wildcard）；接受内核上报的 `Http`；restore 写入→reload→提升的调用顺序；main 已含相同路由时 no-op；
  内核 400 时 main 不变且候选被删；main 缺失；行内 proxies 列表被拒；渲染器只作用于候选而 main 保留占位符；
  无渲染器时拒绝未渲染候选；payload 往返无损。
- 真实内核门禁：`mihomo/tools/mitm-restore-cli.cjs`（`--mode plan|restore`，经
  `test/support/ohos_runtime.cjs` 加载与设备同一份 `MitmRestore.ets`）+
  `mihomo/tools/verify-hot-reload-host.ps1` **第 10 步** → `HOT_RELOAD_HOST_OK checks=62`（原 46）：
  更新前快照 → `restore=true`、hosts `mitm-example.com,api.mitm.test`；同一快照按「无监听」→
  `hadRoutes=true / restore=false`；应用不含 MITM 的订阅更新（204，规则回到 2 条、`/proxies` 不含 `MITM`）后
  用更新后的运行状态再算 → `hadRoutes=false / restore=false`（不凭空复活路由）；
  `restore` 以合并后的 main 为输入 → `ok/applied/changed/promoted` 全真，渲染候选 `PUT /configs` **204**，
  运行中重新 4 条规则（MITM 在前、`MATCH` 末条）、`/proxies` 含 `MITM` 与 `merge-node`、
  tun 保持 `stack=gvisor / mtu=1400 / fd=42`；提升后的 main 保留 `__TUN_FD__` / `__SECRET__` 占位符，
  `config.previous.yaml` 为恢复前的 main（不含 MITM 行）。
- 教训：内核运行态命名与配置文档不一致——`/proxies` 报适配器名 `Http`
  （`mihomo/.tools/src/mihomo/constant/adapters.go` `AdapterType.String()`），
  `/rules` 报 `DomainSuffix` / `DomainWildcard` / `Match`
  （`mihomo/.tools/src/mihomo/constant/rule.go` `RuleType.String()`）。首轮门禁 3 项失败即因计划只认
  `http` / `DOMAIN-SUFFIX`；现按 `canonicalType` 归一化比较，且只认本应用写出的类型，
  不会把用户自己的规则纳入恢复。
- 全量 CI（`build/logs/r81-ci.log`）：`CI_EXIT=0`、`CI_TOTAL 77.19s`、`blocking: 0`、
  node `454 pass / 0 fail`、CTest `100% tests passed out of 69`、
  `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_ENTRY_OK`；
  重建 HAP `95,422,288 B / sha256 243A2C7EB61C8D75E0FA86C92FD9DE9BB22E8CEFED7CB3D9C8037B258D8891D8`
  （Debug signed，09:31:58 构建；**设备未验**）。
- 边界：K21 / K24 / K25 / K26 全部为主机证据。设备侧仍待验：真机 TUN、热重载后流量不中断、
  订阅更新后恢复期间的抓包连续性、MITM 注入顺序；`test/ohos_mitm_ownership_test.cjs` 覆盖的页面所有权
  收敛（K22）同样设备未验。

## 2026-12-18 09:39-09:57 连接页断线重连加固（K27）

- 起因：P3 #9「断线重连」此前只有单测，没有真实断线注入。新写真实内核门禁后暴露**两个**缺陷。
- 缺陷一（空闲帧崩溃）：`data/ConnectionsModel.ets` 的 `applyConnectionsFrame` 只判
  `raw.connections !== undefined`，而内核 v1.19.35 空闲帧是
  `{"downloadTotal":0,"uploadTotal":0,"connections":null,"memory":0}`，
  `buildConnectionRows(null, …)` 在 `conns.length` 抛 TypeError；且只有 `JSON.parse` 在 `try` 内，
  异常会逃进 `pages/MihomoConnections.ets` 的 `onFrame` 回调（无 try/catch），空闲时每秒触发一次。
- 修复一：帧字段全部声明 `| null`；新增 `numberOr` / `textOr` / `metaOf`（metadata 缺失回退 `—`）；
  `applyConnectionsFrame` 变成薄包装（`catch` → `{ ok:false, error:'帧处理失败', frame:null }`），
  原逻辑移入 `parseFrame`；`connections: null` 视为空快照（`ok:true / rows:[] / isSnapshot:true`），
  非数组非 null 判 `未知帧结构`；delta 要求 `id` 与 `metadata` 均非 null；
  `buildConnectionRows` 跳过非对象元素与 `id` 不是非空字符串的元素（无法 DELETE/匹配，不渲染）。
- 缺陷二（重连风暴）：`data/ConnectionsSocket.ets` 旧实现里 `reconnectTimer` 只在重连回调中清零，
  socket 关闭/出错一次会排多个定时器并并发打开多个 socket（token 错误或内核重启时）。
- 修复二：单飞守卫 `if (this.stopped || this.reconnectTimer >= 0) return;` 加 `generation` 递增
  （使旧 socket 的迟到回调失效）；退避 1/2/4/8/10/10 s，成功重连后计数归零；
  `stop()` 取消待定重连，连接中 `stop()` 后 `start()` 从第 1 次开始，重复 `stop()` 为空操作。
- 单测：`test/ohos_connections_socket_test.cjs` 10/10（URL 编码、只转发文本帧、拒绝连接只排 1 个定时器、
  迟到回调被忽略、event/rejection 两种到达顺序、退避序列、成功重连计数归零、close(1001) 单次重连、
  缺失 CloseResult/错误对象、`stop()` 语义）；`test/ohos_mihomo_connections_test.cjs` 追加 6 例
  （空闲 null 快照、null 字段、无 metadata、非数组与非 metadata delta、敌意元素、chains 非数组）——
  两文件合计 `tests 27 / pass 27 / fail 0`。
- 变异验证（证明单测能抓住旧行为）：只去掉单飞守卫仍 10/10（`generation` 守卫已覆盖）；
  同时去掉单飞守卫、`isCurrent` 的 generation 比较与 `scheduleReconnect` 的 generation 自增
  （即还原旧实现）→ 5 个用例失败；按备份 `build/tmp/ConnectionsSocket.ets.bak` 还原后哈希一致、10/10 恢复。
- 真实内核门禁 `mihomo/tools/verify-connections-reconnect-host.cjs`（用 Node 全局 `WebSocket` 垫
  `@ohos.net.webSocket`，加载与设备同一份 `ConnectionsSocket.ets` / `ConnectionsModel.ets`）→
  `CONNECTIONS_RECONNECT_HOST_OK checks=9 port=54853 frames=6 retryGaps=1004/2009/4008 sockets=7`：
  真实帧契约（`downloadTotal`/`uploadTotal` 为 number、`connections` 为 null 或数组）、帧节奏约 1000 ms、
  每帧过 `applyConnectionsFrame` 均 `ok:true` 且不抛、经 mixed-port 持有一条代理连接后得到非空快照且行带内核 `id`、
  kill 内核后重试间隔 1004/2009/4008 ms 且 500 ms 窗口内最多 1 个 socket、重启内核后恢复收帧、
  `stop()` 后无重试无新帧、错误 token 持续重试不崩且不产生帧。
- `mihomo/tools/host-acceptance.ps1` 新增 opt-in `-IncludeConnectionsReconnect`（头部第 10 项 +
  `connections-reconnect` 步骤，`Marker='CONNECTIONS_RECONNECT_HOST_OK'`，缺内核时 skipped）；
  全开运行 → **`HOST_ACCEPTANCE 11/11 passed`**
  （证据 `build/device-evidence/host-acceptance-20261218-095439`，`HOST_EXIT=0`）。
- 全量 CI（`build/logs/r82-ci.log`）：`CI_EXIT=0`、`CI_TOTAL 77.06s`、`blocking: 0`、
  node `470 pass / 0 fail`、CTest `100% tests passed out of 69`、
  `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；
  重建 HAP `95,431,368 B / sha256 0E9B9FD4069D461CABB943AE163C31C3AC2C77841A5D19293E153E2E1A5A43F6`
  （Debug signed；**设备未验**）。
- 边界：主机无 TUN，且不是 ArkTS 运行时——`@ohos.net.webSocket` 的 error/close 事件先后与 `CloseResult`
  形状可能不同（单测已覆盖两种顺序、缺失 `CloseResult` 与缺失错误对象）；K27 与 P3 #9 的设备侧仍未验，
  P3 #9 保持 ⚠️。

## 2026-12-18 10:02-10:16 代理组整组测速与延迟客户端预算（K28）

- 缺陷（客户端预算 < 内核超时）：`MihomoApi.requestText` 原先固定 `connectTimeout/readTimeout = 3000`，
  而 `getProxyDelay` 把内核 `timeout` 设为 5000 —— 3–5 s 才可达的节点在客户端先 abort，
  页面报“超时/失败”，但内核其实测出了延迟。修复：`requestText` 新增可选 `timeoutMs?`，
  `getProxyDelay` / `getGroupDelay` 传 `timeoutMs + 2000`；其余调用不带参数，仍是 3 s 窗口。
- 新增整组测速：`MihomoApi.getGroupDelay(group, url, timeoutMs)` → `GET /group/{name}/delay?timeout=&url=`；
  `ProxyGroupModel` 新增 `applyGroupDelays`（裸 map 折叠进成员 `nodeDelays`；外来键忽略、未知组 no-op、
  非正数/非数字记为超时；空 map → 全员超时）、`applyGroupNow`、`orderedNodes`
  （已测成功按数值升序 → 超时 → 未测，后两类保持内核原序）、`nodeDelayText`、`DELAY_TIMEOUT_TEXT`；
  `MihomoIndex` 每组新增“整组测速”按钮，成员按钮显示 `节点 · 延迟`，成员按 `orderedNodes` 排序。
- 内核语义（v1.19.35，vendored 源码核实 + 主机门禁实测）：
  - `/group/{name}/delay` 返回**裸 map**，只含成功成员；缺失成员 = 超时；全员失败 → **504**；
    非组/未知组 → **404**；`timeout` 缺失或非数字 → **400**；`type: http` 出站一律 CONNECT。
  - Selector 组的 `now` 测速前后不变；URLTest/Fallback 组先 `ForceSet("")` 再测，
    测完按各成员 `LastDelayForTestUrl(组自身 url)` 重选最快成员 → 页面测后重读 `/proxies/{group}` 并 `applyGroupNow`。
  - URLTest 组**忽略查询 url**（用组配置里的 url）；Selector/Fallback 用查询 url。
  - 状态码参数名是 `expected`（非 `expected-status`）；v1.19.35 中不匹配**不会**把成员踢出 map
    （只影响 alive 历史），因此页面不传该参数；空 `expected` 接受任意状态码。
  - 单成员 `/proxies/{name}/delay`：`err != nil || delay == 0` → **503**；ctx 到期 → **504**；
    成功 → `{"delay": n}`（`uint16` 毫秒，最小 1）。
- 证据：
  - 真实内核门禁 `mihomo/tools/verify-group-delay-host.cjs`（本地 origin + 本地 CONNECT 代理 fixture：
    `fast`=direct、`slow`/`slower` 延迟 400/4000 ms、`dead` 指向关闭端口；组 `manual`/`auto`/`alldead`）
    → **`GROUP_DELAY_HOST_OK checks=9`**（`build/logs/group-delay-host.log`，`NODE_EXIT=0`）。
  - `test/ohos_mihomo_proxy_group_test.cjs` 12/12；`test/ohos_mihomo_delay_api_test.cjs` 5/5
    （URL/超时/鉴权头/无 body、裸 map 原样返回、无参调用保持 3 s、504 与 503 不产出 delay、客户端 abort → status 0）。
  - `mihomo/tools/host-acceptance.ps1` 新增 opt-in `-IncludeGroupDelay`（头部第 11 项 + `group-delay` 步骤，
    `Marker='GROUP_DELAY_HOST_OK'`，缺主机内核时 skipped）；
    全开运行 → **`HOST_ACCEPTANCE 12/12 passed`**
    （证据 `build/device-evidence/host-acceptance-20261218-101645`，`HOST_EXIT=0`）。
  - 全量 CI（`build/logs/r83-ci.log`）：`CI_EXIT=0`、`CI_TOTAL 77.46s`、`blocking: 0`、
    node `482 pass / 0 fail`、CTest `100% tests passed out of 69`、
    `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK`；
    重建 HAP `95,444,422 B / sha256 F61C2498B34FB76D83816466E2B1AEDA465D952C4E87B48AB4A13636D2F92877`
    （Debug signed；**设备未验**）。该次构建的 ArkTS 警告共 **190** 条（Debug+Release 各 95）：
    `Function may throw exceptions` 124、`getContext` 弃用 14、`pushUrl` 弃用 10、`back` 弃用 6、
    classes-as-obj 4、设备能力（`scanBarcode`/`detectBarcode`/`originalValue`/`startScanForResult`/
    `decode`）16、`libaquascope_core.so` 未校验 2 等，全部为既有项；本轮改动的 `MihomoApi.ets` /
    `ProxyGroupModel.ets` 无警告，`MihomoIndex.ets` 的 6 条都在本轮未改动的既有行
    （`:85 getContext`、`:587-599 pushUrl`）。
- 边界/未做：
  - 测速 URL 仍是页面常量 `http://www.gstatic.com/generate_204`（内核要求显式 url；应用没有等价的持久化配置，
    故未新增配置项）——该地址不可达的网络里整组会显示全超时，页面按“超时”如实呈现，不伪造 0。
  - 成员级延迟只在本次页面会话内保留（`nodeDelays` 随 `refresh` 的组快照重建，不落盘）。
  - `expected` 的现状按 v1.19.35 记录，未改内核。
  - K28 与 P3 #2/#7 的设备侧（真机点击整组测速、排序观感）仍未验。

## 2026-12-18 10:20-10:25 弃用路由 API 迁移（pushUrl/back → UIContext）与 ArkTS 警告清单

- 背景：`r83` 构建暴露 190 条 ArkTS 警告（Debug+Release 各 95），其中 16 条是 API 18 起弃用的全局
  `router.pushUrl` / `router.back`（`MihomoIndex` 5 处 pushUrl、`MihomoMitm` / `MihomoModules` /
  `MihomoScripts` 各 1 处 back）。项目基线是 API 26，弃用 API 迟早被移除，故本轮迁移。
- 改动（`mihomo/app/ets/pages/*.ets` 与 `ohos/entry/src/main/ets/mihomo/pages/*.ets` 同步，8 处调用）：
  `router.pushUrl({ url })` → `this.getUIContext().getRouter().pushUrl({ url })`；
  `router.back()` → `this.getUIContext().getRouter().back()`；四个页面移除 `import { router } from '@kit.ArkUI'`。
  语义等价（`UIContext.getRouter()` 返回当前页面的同一 router），无空值分支。
- 验证：`\brouter\b` 在 `ohos/entry/src/main/ets/mihomo/pages/*.ets` 无残留；`python tool/check_mihomo_entry.py`
  → `MIHOMO_ENTRY_OK`；全量 CI（`build/logs/r84-ci.log`）：`CI_EXIT=0`、`CI_TOTAL 76.64s`、`blocking: 0`、
  node `482 pass / 0 fail`、CTest `100% tests passed out of 69`、
  `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK`（Debug+Release）；
  重建 HAP `95,444,149 B / sha256 3A8475D10EEB22BC7226A9A280350006BA084752CDAA3135AAB6DEE06CAD7E3B`
  （Debug signed；**设备未验**）。警告总数 190 → **174**：`pushUrl` 10 → 0、`back` 6 → 0，其余不变。
- 未做（K29）：`getContext(this)` 仍弃用 7 处（`MihomoIndex:85`、`MihomoMitm:65` 字段初始化、
  `MihomoModules:54/101`、`MihomoPanel:73`、`MihomoScripts:77`、`MihomoConnections:95`）。
  迁移到 `this.getUIContext().getHostContext()` 需要逐点处理 `undefined`（尤其字段初始化器在组件挂载前
  可能取不到 UIContext），会改变失败路径，而设备当前离线无法验证，故只登记不改。
- 边界：路由迁移只经主机 typecheck / HAP 构建验证；真机页面跳转（5 个入口 + 3 个返回）待设备恢复后
  随 `rerun-run-all` 一并人工确认。

## 2026-12-18 10:30 P4 结构性缺口方向推荐（待用户决策）

- 推荐文档：`mihomo/docs/STRUCTURAL-GAPS-RECOMMENDATION-20261218.md`（逐项方案 / 工作量 / 主机可验性 / 是否需真机）。
- **推荐方案 A（不改内核、主机可验证）**：
  ① ArkWeb 不实现，`event` / `generic` 两类声明接到现有 in-app goja（#6 / #11 记为偏差）；
  ② rule 钩子维持 K24 的配置级模块 `[Rule]` 合并，不接内核 rule 生命周期；
  ③ dns 钩子做模块 `[DNS]` 配置级合并（先剥离本应用写入再注入、保留订阅 dns）+ 热重载门禁扩展。
- 备选：**B** = 实现 ArkWeb 第二引擎并补双端契约测试（必须真机）；**C** = 解除「不改内核」做内核
  `rules` / `dns` 挂点，或在扩展进程内做本地 DNS 代理（必须真机）。
- 已核实的事实基线：引擎 `ScriptType` 只有 `request` / `response` / `cron`
  （`mihomo/core/mihomo-bridge/script/engine.go:42-46`，未知 type 在 `:677` 报错），注入对象里没有 `$surge`；
  `data/ModulePackage.ets` 的 `KNOWN_SECTIONS` 没有 DNS 段；流量钩子在独立 MITM 代理（`mihomo/mitm`）而非内核链；
  方案 3.10 的落地顺序把 rule / dns 钩子排在最后一步。

## 2026-12-18 10:48 P4 方案 A 第一批：goja 执行 event / generic（主机已验证，设备未验）

- 用户决策：「性能优先 + 鸿蒙系统适配优先」→ 采纳**方案 A**（不引入 ArkWeb 第二运行时、不改内核）。
- 引擎 `mihomo/core/mihomo-bridge/script/engine.go`：`ScriptType` / `DecisionKind` 新增 `event` / `generic`；
  `taskKind()` 统一任务类判定（cron / event / generic 可不调 `$done`，只回 logs + storeUpdates，
  `$done({response})` 也不改写流量）；`run(..., event)` 注入 `$event`（无负载时为空对象）；
  新增 `RunEvent` / `RunGeneric`，`Execute` 接受 `event` 负载。Go 单测 +6 → `go test ./script/...` 通过。
- 声明 `mihomo/app/ets/script/ScriptDecl.ets`：`event <name> script-path=` / `generic script-path=`；
  `SUPPORTED_EVENTS = vpn-start / vpn-stop`；`describeScriptLineError()` 给出具体拒绝原因；`isTaskKind()`。
- 执行：`ScriptRun.ets` 增加可选 `event` 负载；`MihomoScripts.ets` 统一 `executeTask(kind, rule, event?)`、
  「执行 generic」按钮、`vpn-start` / `vpn-stop`（首页启停 VPN 后写 `AppStorage('mihomoTunnelActive')`，页面 `@Watch` 触发）。
- 模块 `ModulePackage.ets`：模块 `[Script]` 里的任务类声明**不会执行**（只下载 http-request / http-response 脚本体），
  解析结果新增 `warnings` 并在导入页显示；不支持的事件名会让导入失败并说明原因。
  （2026-12-18 12:35 更新：这条限制已解除，K31 见 `KNOWN-ISSUES-20261217.md`——模块的 task 类脚本也会下载，
  由 `MihomoScripts` 页在 `mergedDeclarations()` 里并入调度；页未挂载时不运行。）
- **`event network-change` 未实现（待用户批准权限；10:53 用户批准后已恢复，见下节）**：需要 `connection.createNetConnection()` 与
  `ohos.permission.GET_NETWORK_INFO`；`OPTIMIZATION_PROMPTS_ROUND4.md` 第 6 条要求新权限须单独说明并等批准，
  且 `tool/api26_adaptation_check.py` 权限白名单精确比对（加权限后 CI r86 以
  `API26_ADAPTATION_FINDING … permissions must be exactly …` 失败）。已撤销该权限与 NetConnection 代码：
  声明 `event network-change` 被明确拒绝（原因写明权限未获批），不静默接受、不伪造触发。
- 证据：`build/logs/r87-ci.log` → `CI_EXIT=0`、`blocking: 0`、node `488 pass / 0 fail`、
  `MIHOMO_ENTRY_OK`、`MIHOMO_HAP_OK`；HAP `95,463,435 B / sha256 89D2950F9CBE84DF631DA553E21E66D1A8A79E619FF34FB019B6519AD5544747`；
  撤销权限前的失败记录保留在 `build/logs/r86-ci.log`。
- 边界：设备 `5MT0226331013880` 仍 Offline，`event` / `generic` 真机触发未验；A2（模块 `[DNS]` 配置级合并）未实现；
  #6 / #11 记为偏差（K30）；已知问题见 `KNOWN-ISSUES-20261217.md` K30–K32。

## 2026-12-18 10:54 用户批准 `GET_NETWORK_INFO`：恢复 `event network-change`（主机已验证，设备未验）

- 用户 10:53 回复「批准」→ `ohos/entry/src/main/module.json5` 的 `requestPermissions` 增加
  `ohos.permission.GET_NETWORK_INFO`；`tool/api26_adaptation_check.py` 的 `PERMISSIONS` 白名单同步
  （注释注明 2026-12-18 用户为 `event network-change` 批准）。`mihomo/README.md` 权限说明同步。
- `mihomo/app/ets/script/ScriptDecl.ets`：`SUPPORTED_EVENTS = ['vpn-start', 'vpn-stop', 'network-change']`；
  去掉 network-change 的「未获批」专门拒绝分支（未知事件仍给出「不受支持（支持：…）」）。
- `mihomo/app/ets/pages/MihomoScripts.ets`：`import { connection } from '@kit.NetworkKit'` 与 `BusinessError`；
  `netConnection: connection.NetConnection | null`；新增 `startEventWatchers()` / `stopEventWatchers()`：
  `connection.createNetConnection()` 注册 `netAvailable` / `netCapabilitiesChange` / `netLost`
  三个回调 → `fireEvent('network-change', 'netAvailable:<id>' | 'netCapabilitiesChange:<id>' | 'netLost:<id>')`；
  `conn.register` / `conn.unregister` 回调里报错时 eventState 写「网络事件监听不可用：…」/「停止网络监听失败：…」，
  不伪造成功；`aboutToAppear` 启动、`aboutToDisappear` 停止（与 `scheduler.stop()` 一起）。
- 镜像：`Copy-Item` 同步 `ScriptDecl.ets`、`MihomoScripts.ets` 到 `ohos/entry/src/main/ets/mihomo/`；
  `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；`python tool/api26_adaptation_check.py` →
  `API26_ADAPTATION_OK baseline=26.0.0 floor=6.0.0(20)`（scanned 137 .ets files）。
- 测试：`test/ohos_mihomo_script_test.cjs` 期望 `SUPPORTED_EVENTS` 含 network-change、network-change 可解析，
  并新增页面/权限静态断言（`connection.createNetConnection`、三个监听、register/unregister、start/stop 调用、
  module.json5 含 `GET_NETWORK_INFO` 与 `INTERNET`）；`test/ohos_module_package_test.cjs` 改 network-change
  为「任务类声明导入成功但带不会执行的 warning」，未知事件 `wifi` 仍失败。3 个相关 node 测试 → 33 pass / 0 fail。
- 证据：全量 CI `build/logs/r88-ci.log` → `CI_EXIT=0`、`CI_TOTAL 77.03s`、`blocking: 0`、
  node `489 pass / 0 fail`、`MIHOMO_HAP_OK`×2、`MIHOMO_ENTRY_OK`；
  HAP `95,472,410 B / sha256 F3F23A44BA783C15AC9D17660BF7A4E74067BAF07EFBC7BDFAE7B1715CF6D1B5`。
- 边界：设备 `5MT0226331013880` 仍 Offline，`network-change` / `event` / `generic` 真机触发仍未验；
  NetConnection 监听只在脚本页挂载期间存在；A2（模块 `[DNS]` 配置级合并）未实现。

## 2026-12-18 11:15 P4 方案 A 第二批：模块 `[DNS]` 配置级合并（主机已验证，设备未验）

- 新增 `mihomo/app/ets/data/ModuleDns.ets`：模块 `[DNS]` 段解析为条目后合并进 config 的 `dns:` 块；
  只追加 config `dns:` 里**尚不存在**的键（已有键 = 订阅/用户配置，保留原值并计入 `dnsSkipped`），
  每个写入条目行带行尾标记 `# module-dns:<moduleId>`；`stripModuleDns(configText)` 整行剥掉所有带该标记的行
  （含已删除/禁用模块的残留），`syncModuleDns(configText, sources)` = 剥离 + 注入，重复调用幂等；
  `moduleDnsIdsInConfig` 读出候选里有哪些模块的 dns 行；导出接口
  `ModuleDnsInput / ModuleDnsMerge / ModuleDnsStrip / ModuleDnsSync`。支持 `key: value`、`key:\n  - item`
  列表与含子行的键（`nameserver-policy` 的映射/内联列表原样保留）。
- `mihomo/app/ets/data/ModulePackage.ets`：`KNOWN_SECTIONS` 增加 `DNS`，解析 `[DNS]` 段为 `dns: string[]`
  并计入 `counts.dns`（顶层键数）；顶层键名正则 `^[A-Za-z0-9_-]+$`、值不得为空/含控制字符，非法行给出带行号
  的错误；`mihomo/app/ets/data/ModuleStore.ets` 模块头**末尾追加**第 14 列 `counts.dns`，旧 13 字段模块头仍可读
  （dns=0，其余字段与 raw 不变）。
- `mihomo/app/ets/data/ModuleRuleApply.ets`：`syncModuleRules` 之后在同一份候选文本上 `syncModuleDns`，
  两者文本一起写候选、一起 `PUT /configs`、失败一起回滚；结果带 `dnsAdded / dnsSkipped / dnsRemoved`，
  `describeModuleRuleApply` 显示 DNS 项；新增 `moduleDnsSources(modules)`（与 `moduleRuleSources` 同源）。
- `mihomo/app/ets/vpn/MihomoVpnAbility.ets` 启动时、`pages/MihomoModules.ets` / `pages/MihomoIndex.ets` 启停热应用
  经 `applyModuleRules` 合并 Rule + DNS；`mihomo/tools/module-rules-cli.cjs` 同步改为主机侧调用
  `syncModuleRules` + `syncModuleDns`，输出含 `dnsAdded / dnsSkipped / dnsRemoved` 与 `ids`（规则 + DNS 所属模块）。
- 主机门禁 `mihomo/tools/verify-module-rules-host.ps1` 扩展：基线 dns `enable: true` +
  `nameserver: [127.0.0.1:15353]`；新增 `mihomo/tools/dns-stub.cjs`（UDP A 记录应答器，stdout `DNS_STUB_READY`），
  15353 答 10.0.0.1、15354 答 10.0.0.2。带 `[DNS]\nnameserver-policy:\n  "module-dns.test": 127.0.0.1:15354`
  的模块合并候选后 `GET /dns/query?name=...&type=A` 必须返回 10.0.0.2 且不含 10.0.0.1；strip 同步后必须回到
  10.0.0.1 且不含 10.0.0.2；基线查 `baseline-dns.test` 得 10.0.0.1。**实测发现 `GET /configs` 不含 `dns`**
  （只返回 general，hub/route/configs.go:134），所以断言改用运行中内核的 `/dns/query`。
  既有规则注入/回滚、外部路径拒绝、拒绝候选不影响运行配置、路径重载不写回持久文件等检查全部保留。
- 证据：`node --test test/ohos_module_dns_test.cjs test/ohos_module_package_test.cjs test/ohos_module_rule_sync_test.cjs`
  → 9/9、11/11、15/15；`MODULE_RULES_HOST_OK checks=49 controller=19096`；
  `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`。全量 CI `build/logs/r91-ci.log` → `CI_EXIT=0`、
  `CI_TOTAL 77.97s`、`blocking: 0`、node `498 pass / 0 fail`、`MIHOMO_HAP_OK`×2；
  Debug HAP `95,519,896 B / sha256 BB20B34C81A240A0489CEDCDC279B3047EA68B7D24CE39A88C13759C3F499C3A`，
  Release HAP `89,319,082 B / sha256 4A3593DD76E12389CA3E4E72F5AF1263D291ED0B0A793BE71ED34FB1586663F1`（未安装，设备 Offline）。
- 编译修复：首轮 CI `build/logs/r90-ci.log` 因 `ModuleStore.emptyCounts()` 漏了 `ModuleCounts.dns`（`Property 'dns' is
  missing`，DEBUG/Release 各 1 错）失败；已补 `dns: 0` 并把 `counts.dns` 追加为模块头第 14 列（旧 13 列头按 0 读），
  新增旧头兼容单测，r91 通过。
- 边界（K33）：仅**配置级**合并（解析行为仍由内核 v1.19.35 决定），不按查询改写应答；模块只能新增 `dns:` 下
  尚不存在的键，不覆盖订阅已有键（如已有 `nameserver`）；真机 DNS 生效未验（设备 `5MT0226331013880` Offline）。
  调试记录：`PUT /configs` 对带 `fallback` 的候选曾因默认 `fallback-filter.geoip: true` 下载
  `geoip.metadb` 失败返回 400 → 门禁基线显式 `fallback-filter: { geoip: false }`（未改内核）；
  首次 CI（`build/logs/r90-ci.log`）因 `ModuleStore` 的 `ModuleCounts` 缺 `dns` 编译失败（ERROR:2），
  补字段与旧头兼容后重跑 r91。

## 2026-12-18 12:37 K29：7 处 `getContext` 弃用迁移（主机已验证，设备未验）

- 7 处 `getContext(this)` 全部改为 `this.getUIContext().getHostContext()`：`MihomoConnections` 取不到上下文时抛错后由 catch 设 `liveState` 错误；
  `MihomoPanel.ensureApi` 返回 `null`；`MihomoScripts.aboutToAppear` 设 `error` 并返回；`MihomoModules.aboutToAppear`/`applyRules` 设状态提示并返回；
  `MihomoMitm` 的字段初始化改为 `aboutToAppear` 中赋值（可为 `null`），`reload/kernelReachable/toggle/exportSelected` 各自判空；
  `MihomoIndex` 收敛为 `uiContext(): common.UIAbilityContext | null`，9 个调用点判空后设失败/错误状态并返回。
  移除不再使用的 `common` 导入；`mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 同步（`MIHOMO_ENTRY_OK`），`getContext(` 检索为 0。
- 主机证据 `build/logs/r96-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 77.19s`、node `503 pass / 0 fail`、
  `MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；
  ArkTS `WARN File` 行数 174 → **160**。Debug HAP `95,527,437 B / sha256 8F583637243020DACC4AF0FC29BDF940AF09D7B5BD2496F9A0CE81E09BAFCD40`，
  Release `89,319,888 B / sha256 599C679B42A91322074B9C2B5E8C90486970B68142D3D41B3475199377BB757A`（未安装）。
- 边界：真机页面跳转/返回与迁移后的失败路径未验（设备 `5MT0226331013880` Offline）。

## 2026-12-18 12:46 K32：cron/event 调度迁入 VPN 扩展进程常驻宿主（主机已验证，设备未验）

- 新增 `mihomo/app/ets/script/ScriptTaskHost.ets`：`ScriptTaskHost`（隧道运行期间调度 cron、触发 event）+ `TaskHostPort`（宿主依赖，主机测试注入）+ `mergeTaskDeclarations` / `taskDeclarationLines` + `watchNetworkChanges`（NetConnection 三个回调）+ `DeviceTaskHostPort` / `deviceTaskHostPort(context)`（设备实现：ScriptStore preferences、DeviceScriptIo、DeviceEngineIo.install、loadStoredSecret、`runScript(..., {port: CONTROLLER_ENDPOINT_PORT, secret}, event)`）。
  流程：`start()` 读脚本页声明 + 启用模块的任务类声明 → `parseScriptConfig`（非法则不启动并记原因）→ 有引擎则 `install`（每进程 dlopen 一次）→ `CronScheduler.start(rules, this)` → 注册网络监听 → `fireEvent('vpn-start','started')`；`stop()` 停表、退订、尽力 `fireEvent('vpn-stop','stopped')`。每次执行 `loadStore → loadSecret → runScript → mergeStore(storeUpdates)`，未安装引擎时跳过并提示。
- `mihomo/app/ets/vpn/MihomoVpnAbility.ets`：`onCreate` 在 `startSession` 成功后 `void this.startTaskHost()`；新增字段 `taskHost` 与 `startTaskHost()`（已 destroyed 或已有宿主时不重复启动；异常只 `console.warn`，不影响隧道）；`onDestroy` 在清掉 recoveryTimer 后 `taskHost.stop()` 并置空。
- `mihomo/app/ets/pages/MihomoScripts.ets`：删掉 `PageCronSink`/`CronScheduler` 字段、`@StorageLink('mihomoTunnelActive') @Watch`、`connection.createNetConnection` 及 `aboutToDisappear`；去掉「启动/停止调度」按钮与调度/事件状态行；`mergedDeclarations()` 改调 `mergeTaskDeclarations`；保留校验、引擎安装、手动「执行下一个 cron」/「执行 generic」。理由：页面（UI 进程）与扩展进程各跑一份会重复触发，且页面未挂载时不会执行。
- 主机测试：新增 `test/ohos_mihomo_script_host_test.cjs`（6 条：合并只取任务行；start 加载引擎/fire vpn-start/stop 只 fire 一次 vpn-stop；非法声明不启动不监听；缺引擎跳过执行并提示；network-change 多声明按负载触发；模块 cron 进入宿主规则集）→ 6/6。`test/ohos_mihomo_script_test.cjs` 的 NetConnection 断言改为指向 `ScriptTaskHost.ets` 并断言页面不再创建调度器/监听；`node --test test/ohos_mihomo_script_host_test.cjs test/ohos_mihomo_script_test.cjs test/ohos_mihomo_entry_test.cjs` → 21/21。`MIHOMO_ENTRY_OK`。
- 编译修复：首次 CI r97 在 ArkTS 报 `arkts-no-untyped-obj-literals`（`ScriptTaskHost.ets:232` 设备端口对象字面量）→ 改为 `class DeviceTaskHostPort implements TaskHostPort` 后 r98 通过。
- 主机证据 `build/logs/r99-ci.log`（含页面提示文案与文档更新后的最终一轮；r98 为中间通过轮）：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 76.69s`、node `509 pass / 0 fail`、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；ArkTS `WARN File` 行数仍 **160**。Debug HAP `95,539,525 B / sha256 D51D2254AC344215F351DBAF97267C1E0EEDFF884CC7DA57F1621080B1C4D1F8`；Release `89,325,736 B / sha256 947ACD87908F1ABD7B95D6B27A26FEFD83020912E4E9F2B36FD6CBEDBF6C4C82`（均未安装）。
- 边界：宿主只在隧道启动时读一次声明 → 改声明/启停模块脚本后需重启隧道才生效；`vpn-stop` 在 `onDestroy` 里尽力触发（异步读 preferences，进程若马上被杀可能来不及）；`generic` 仍只在脚本页手动执行；扩展进程内真机定时器、NetConnection 与 vpn-start 实际触发未验（设备 Offline）。

## 2026-12-18 14:25 ArkTS 警告收敛（160 → 4 行 / 仅剩 2 条 NAPI 提示；主机已验证，设备未验）

- 来源：`OPEN-ITEMS-20261218.md` §3「ArkTS 警告 160 行待收敛」。按「能修则修、能按规范抑制则注明理由、不删功能」处理。
- 124 行 SDK `@throws` 警告：`SecretStore`、`RawConfig`、`StartupMetrics`、`ConfigFiles`、`ModuleFiles`、`ModuleScripts`、`MitmApi`、`MitmRoutes`、`MitmHooks`、`MihomoPanel`、`OhosDocuments`、`ScriptEngine` 共 12 个文件，对 SDK 调用处包 `try/catch` 后原样抛出或转状态；`mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 同步（`MIHOMO_ENTRY_OK`）。r100：160 → 36 行。
- 16 行 syscap 警告（ScanBarcode / SystemShare / MessageDigest / Rand）：`OhosServices.ets` 4 处调用包 `if (canIUse('SystemCapability.…')) { … }`（能力缺失时返回失败/空）；`ScriptEngine.sha256` 与 `MihomoController.generateSecret` 加 `@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })`（`@kit.BasicServicesKit`）；`docs/ohos-api-compatibility.md` 同步说明。`test/support/ohos_runtime.cjs` 的 `@kit.BasicServicesKit` 桩补 `SuppressWarnings` / `SuppressWarningsType`。r101：16 行；r103：6 行。
- 2 行 2in1 警告（`NativeSystemBars.ets` 的 `setWindowSystemBarProperties`）：SDK 文档说明该 API 在 2-in-1 上不生效（no-op），加 `@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })` 与注释，调用仍在 try/catch 内。r104 首次失败：12 个 native document 测试因 `test/support/native_runtime.cjs` 桩缺 `@kit.BasicServicesKit` 抛 `Native SDK dependency requires an explicit stub` → 补同样桩后 r105 通过。
- 剩余 4 行 = 2 条互异提示（`MitmApi.ets:9:18` 的 `libmihomo_mitm_napi.so`、`NativeCore.ets:1:18` 的 `libaquascope_core.so`：“Currently module for '…' is not verified… enabled in later SDK version”），属 NAPI 模块校验提示，无代码修改/抑制手段。
- 主机证据 `build/logs/r105-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 76.90s`、node `510 pass / 0 fail`、CTest `100% tests passed out of 69`、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；`ArkTS:WARN File` 4 行（2 唯一）。Debug HAP `95,547,635 B / sha256 29D2C35582E47A5D5B35B1D89D925B0DCB04309559EDCD12A269F99D60F8312E`；Release `89,323,685 B / sha256 34BE076B19B08B190BFCAAD9C64B76E99CA2BA8E479FE26E8C0253C09A482E3E`（均未安装）。
- 边界：以上仅主机编译/单测证据；设备 `5MT0226331013880` 仍 Offline，未安装新 HAP。

## 2026-12-18 14:50 K19：远程 `script-path`（下载缓存本地；主机已验证，设备未验）

- 新增 `mihomo/app/ets/script/ScriptRemote.ets`：`REMOTE_SCRIPT_MAX_BYTES`（单脚本上限）、`remoteScriptCachePath(cacheDir,url)`（URL 的 FNV 哈希做文件名）、`fetchRemoteScript(fetcher,url,cachePath)`（只接受 `https://`；下载成功先写临时文件再 rename；下载失败时若已有缓存则回退并标记 `fromCache`）。`mihomo/app/ets/script/ScriptRun.ets` 新增 `isRemoteScriptPath`、`fetchScriptBody(scriptPath,fetcher,filesDir,maxBody)`；`runScript` 在读取脚本前把远程地址替换成缓存路径，失败时返回「远程脚本下载/缓存失败」而不是静默执行旧内容；模块 `[Script]` 的 `script-path` 也走同一路径（`MitmHooks.collectModuleAdditions()` 下载，失败只记 `scriptErrors` 不阻断其他节）。
- 设备 I/O：`DeviceScriptIo` 增加 `fetch`（`request.downloadFile`，32 MiB 上限，`file://` 前缀剥离后读回 ArrayBuffer）；脚本页对 `http-request` 声明显示“远程（将缓存）”与缓存命中状态。
- 测试：新增 `test/ohos_mihomo_script_remote_test.cjs` 7 条（https 校验、缓存命名、下载写盘、失败回退、无缓存报错、体积上限、非远程直通）；`ohos_mihomo_script_run_test.cjs` 12/12、`ohos_mihomo_script_test.cjs` 13/13。
- 编译修复：首次 CI r106 在 ArkTS 报 `Argument of type 'ScriptIo' is not assignable to parameter of type 'ScriptCacheIo'`（`mihomo/pages/MihomoScripts.ets:183:43`）→ 页面字段类型改为 `ScriptCacheIo` 后 r106 通过；两次均同步 `mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo`（`MIHOMO_ENTRY_OK`）。
- 主机证据 `build/logs/r106-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 77.90s`、node **516 pass / 0 fail**、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`。Debug HAP `95,554,218 B / sha256 D93A6DCD…`（该轮尺寸已被后续内置引擎轮次覆盖）。
- 边界：远程脚本只在 MITM/手动执行时按需下载，无后台预取；缓存不做过期清理（URL 变了文件名就变，旧文件留在 `script-cache/`）；真机下载器行为未验（设备 Offline）。

## 2026-12-18 15:25 K15：goja 引擎内置进 HAP（主机已验证，设备未验）

- 发布形态从“外部托管按需下载”改为**内置**：`mihomo/core/build_so.ps1` 构建后自动把 `libmihomo_script.so`（13,654,144 B）复制到 `ohos/entry/src/main/resources/rawfile/engine/`；两个 HAP 因此各 +13.65 MB（Release 89.3→103.0 MB，Debug 95.5→109.2 MB）。下载 + SHA-256 入口保留为版本更新路径。
- `ScriptEngine.ets` 新增 `BUNDLED_ENGINE_PATH`、`EngineResourceIo{readBundled,write,install}`、`installBundledEngine(io,filesDir)`、`DeviceBundledEngineIo`（`resourceManager.getRawFileContent`）；`readBundled` 的 SDK 调用包 try/catch 后原样抛出（消掉 ArkTS 的 `Function may throw exceptions` 警告）。`MihomoVpnAbility.ensureBundledEngine()` 在宿主启动前按需安装（失败只 warn，不影响隧道）；脚本页新增“安装内置引擎”按钮，与下载按钮互斥。
- 门禁：`tool/check_mihomo_entry.py` 校验 entry 与 HAP 内引擎条目（存在、>1 MiB、含 `MihomoScriptExecJSON`/`MihomoScriptFreeString`）；`tool/check_hap_contents.ps1 -ExpectNativeOnly` 必需条目加入该 rawfile；`test/ohos_mihomo_script_engine_test.cjs` 11/11（新增 3 条）。
- 主机证据 `build/logs/r108-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 76.96s`、node **519 pass / 0 fail**、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；ArkTS `WARN File` 4 行（2 条 NAPI 未校验提示，与 r105 相同）。Debug HAP `109,231,398 B / sha256 19750A8D2BFAC08B1C106A2E6A684291971D9D6648501C3CE28AD3B53D980519`；Release `102,994,210 B / sha256 D93063E804B795D3320D5B4D528C75CDEE5685D15FC94D56A2DD1051242EDF79`（均未安装）。
- 边界：引擎版本更新仍依赖用户填 URL/SHA（正式托管仍缺）；内置 `.so` 与内核 ABI 必须同源构建（同一 `build_so.ps1` 产物），混用旧引擎会在 `dlopen` 阶段失败；真机双 Go runtime 同进程加载仍未验（K15 的设备侧）。

## 2026-12-18 16:05 模块 `[Host]` 按查询应答（主机，r112；设备未验）

- 任务 ③ 方案落地：不补内核。v1.19.35 的 DNS listener 在缓存/上游之前先查 `resolver.DefaultHosts`（`dns/middleware.go:39 withHosts`），模块 `[Host]` 合并进配置顶层 `hosts:` 即可得到按查询应答。
- 新增 `mihomo/app/ets/data/ModuleHosts.ets`：`syncModuleHosts` 在缺失 `hosts:` 时创建；条目写成 `domain: # module-hosts:<id>` + 缩进 `- value` 列表（多值逐条）；`stripModuleHosts` 连子行整条剥离且幂等；用户已有同名映射永不覆盖，计入 `hostsSkipped`；内联/多段/制表符 `hosts:` 拒绝并保留原文。
- 解析：`ModulePackage.ets` 新增 `[Host]`（`domain = IPv4/IPv6/域名, …`，拒绝 `server:`/`policy:`；通配 `*.` 键加引号；重复域名首个生效并 warning）；`ModuleCounts.hosts` / `ModuleParseResult.hosts` / `moduleCountsLine` 的 ` / Host N`。
- 应用：`ModuleRuleApply.ets` 顺序 Rule → DNS → Host，同一 `put /configs`、同一候选、失败回滚；结果带 `hostsAdded/hostsSkipped/hostsRemoved`，`describeModuleRuleApply` 增加 `Host 新增 N 项`；`ModuleStore.ets` 模块头第 15 列 `counts.hosts`（旧 14 列头按 0 读）。
- 门禁：`mihomo/tools/module-rules-cli.cjs` 增加 Host 步骤与 `hostsChanged/hostsAdded/...`；`verify-module-rules-host.ps1` 基线加 `hosts: pinned.module.test: 203.0.113.9` 与 `dns.listen: 127.0.0.1:15356`，新增模块 `[Host]`（单值/多值/保护已有映射）与 11 条断言。`/dns/query` 走 `resolver.DefaultResolver`，绕过 listener 的 `withHosts`（`hub/route/dns.go`），因此新增 `mihomo/tools/dns-query.cjs` UDP 客户端做实测。
- 主机证据：`node --test test/ohos_module_hosts_test.cjs` 6/6，模块四套件合计 54/54；`MODULE_RULES_HOST_OK checks=65 controller=19096`（`build/logs/r112-module-rules.log`）；`MIHOMO_ENTRY_OK`；全量 CI 见下一节。
- 边界：只覆盖域名映射（A/AAAA/CNAME），不能按查询内容改写；模块不能覆盖用户/订阅 `hosts` 键；设备侧 `dns.listen` 端口与真机应答未验。


## 2026-12-18 16:55 ArkWeb 第二运行时（页面内，仅前台）与全量门禁

- 用户选择「页面内 ArkWeb 运行时（仅前台，设备未验）」作为 #6/#11 的落地方式；VPN 扩展进程无 UI，ArkWeb 只能在 UIAbility 页面内，后台 cron/event 继续走 `ScriptTaskHost` 的 goja。
- 新增 `mihomo/app/ets/script/ScriptWeb.ets`（镜像 `ohos/entry/src/main/ets/mihomo/script/ScriptWeb.ets`）：`webRunScript` / `webResolveScript` / `webHttpPayload` / `webOutcomeJson`（产 goja `parseScriptOutcome` 认识的 `{kind,error,logs,storeUpdates}`）/ `webRuntimeUnavailable`；`WebBridge`（`javaScriptProxy` 暴露 `seed/read/write/http/notify/log/done/error`，HTTP token 从 1 递增）。
- 新增 `ohos/entry/src/main/resources/rawfile/web_runtime.html`：内联 JS 复刻 `$persistentStore`、`$httpClient`（仅本机 external-controller，页面发起后 `__mihomoResolve(token,...)` 回填）、`$notification.post`、`$done`（完成后 15 s 超时兜底）、`console` 日志与 `$event`；运行时以 `<script>` 元素 + IIFE 执行脚本体，脚本内不使用 eval / Function 构造器。
- `mihomo/app/ets/pages/MihomoScripts.ets`（镜像同路径）：新增「在 ArkWeb 试跑 generic」按钮、就绪状态与 1×1 隐藏 `Web` 宿主；页面内 `runGenericWeb()` 读取脚本（远程 script-path 先下载缓存）→ 落 store → `runJavaScript`；`sendWebHttp()` 只放行 `http://127.0.0.1:<external-controller>`、拒绝 PATCH、注入 Bearer secret，由 `@kit.ArkWeb` 的 `webview.WebviewController` 桥回填；`finishWebRun()` 合并 store 并复用同一 outcome 解析。
- 新增 `test/ohos_script_web_runtime_test.cjs` 7 条（注入转义、resolve 转义、HTTP payload、outcome 形状、桥转发/token、空端口 inert、rawfile 静态契约含禁用 eval/Function 断言）→ 7/7 pass。
- **全量门禁（2026-12-18 16:57，`build/logs/r118-ci.log`）**：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 77.49s`、node **532 pass / 0 fail**、CTest **69/69**、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；ArkTS 仅 2 条互操作 NAPI 工具链提示（`NativeCore.ets:1:18`、`MitmApi.ets:9:18`）。
- HAP：Debug `109,324,740 B` sha256 `2D831A405A2664C7B92206F4B818EFFF1392F0D2C367FADFD4BCC13BDF87542A`；Release `103,019,682 B` sha256 `59C138CD34A9762A90B339D653C8168D6ECB1A1D6EDD1EFAC6898E4332852E0E`（均未安装）。
- 边界：页面必须打开且 `onPageEnd` 已触发；关闭页面即停止；`$httpClient` 仍只允许本机 controller；设备桥接、WebView 权限、JS 语义差异未验（K37）。

## 2026-12-18 16:10 全量门禁（r114，任务 ③ 收口；主机已验证，设备未验）

- `build/logs/r114-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 77.96s`；node **525 pass / 0 fail**；CTest **69/69**；`MIHOMO_HAP_OK`×2；`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；`MIHOMO_ENTRY_OK`。
- ArkTS 仅 2 条工具链 NAPI 提示（`NativeCore.ets:1:18`、`MitmApi.ets:9:18`，无代码手段消除）。
- HAP（r114 历史值，已被 r115–r118 重建覆盖，当前值见 16:55 节）：Release `103,000,474 B` / SHA-256 `6BBBC1673DA7834F50CEF2323527608DA7C5BA3897B806E8A4B0899D6565217F`；Debug `109,268,792 B` / SHA-256 `944BF228F51C8BF4295662CA8E748AC61E1DFB79FA01F01C832CEF8D4A5E1A2F`。体积与 r108 同量级（任务 ③ 只加 ArkTS 代码）。
- 首次尝试 r113 失败于 ArkTS `arkts-no-obj-literals-as-types`（对象字面量返回类型），改 `ModuleHostsStrip` 接口后通过；无行为变化。
- 边界：以上均为主机编译/单测与主机端到端证据；设备 `5MT0226331013880` 自 08:02 起 `USB Offline`，未安装 r114 HAP，`[Host]` 真机应答与扩展进程 `dns.listen` 未验。

## 2026-12-18 18:23 真机全量回归（r118 HAP 安装，11/11 pass）

- 设备 5MT0226331013880 / SGT-AL10 / API 26 恢复在线，Debug HAP r118 安装后执行
  `powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20`
  → `RUN_ALL_EXIT=0`，
  证据 `mihomo/build/device-evidence/20261218-182315-run-all`：**11/11 pass**（preflight、tri-interface、start-stop、
  stage-timing、tun-forwarding、background-recovery、hap-package、startup-baseline、auto-recovery、policy-persistence、mcp-device）。
- **bundle 名教训**：必须是 `com.aquascope.app`；用 `com.example.mihomo` 时 preflight 会报
  `mihomoAbilityDeclared=False abilitiesReadable=False`，Debug 启动报
  `DEBUG_START_FAILED Debug start did not produce a fresh ready marker (screen locked, or VPN teardown still in progress)`
  （与锁屏文案混在一起，易误判）。
- 真机 VPN 起停与 TUN 抓包正常：首页显示运行中、代理端口 9099，并抓到真实请求（`vectorsdk.map.qq.com` 200）。
- **新发现 K38**：`main_pages.json` 注册的 6 个 `mihomo/pages/*` 页面在 UI 上无入口（`MihomoIndex` 无人 push、
  `nativeui/**` 无 mihomo 引用、`module.json5` 只有 `EntryAbility`），因此 K29 的“5 入口 + 3 返回”真机验证无法执行，高级面板/实时连接/
  MITM 状态/脚本/插件包对用户不可达。
- **新发现 K39**：VPN 运行期间 `file_api` 每 ~120 ms 刷 `ReadExec Failed to read file for -11`，停止 VPN 后消失，疑似高频无效读。
- 仍未闭环：MITM 设备全链需系统设置信任 CA；K21/K22/K24–K28/K32/K33 设备侧待逐项验证。

## 2026-12-18 19:37 K38 原生 UI 接入与真机验收（K40/K41 已修；Debug r125 已安装；「高级面板」部分已于 19:50 按用户指令删除，见文末节）

- 用户选择「接入原生 UI」：
  - `ohos/entry/src/main/ets/nativeui/NativeFeatureHub.ets` 新增 `mihomoEntry()` 行（`native_mihomo_title` / `native_mihomo_hint`）
    与 `openMihomo()` → `mihomo/pages/MihomoIndex`，`showMihomo()` 让搜索 `mihomo/内核/高级面板/…` 也能命中；
    三份 `element/string.json`（base/zh_CN/en_US）加入口标签。
  - `MihomoIndex` 内 5 个业务入口按钮改 `Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } })`。
  - **K40**：首次真机打开高级面板，点「发送」显示「响应 失败 / mihomoBridge 未注入」。根因是 `MihomoPanel.aboutToAppear()`
    在 controller 绑定前调用 `registerJavaScriptProxy`（异常被 try/catch 吞掉且 `onPageEnd` 覆盖错误文案）。改为 `Web(...)`
    声明式 `.javaScriptProxy({ object: this.bridge, name: 'mihomoBridge', methodList: ['request'], controller: this.controller })`，
    `onPageEnd` 调新增 `verifyBridge()`（`runJavaScript` 探测 `typeof window.mihomoBridge.request === 'function'`）。
  - **K41**：hub 超出屏高但无滚动，规则/DNS 区真机不可达。`build()` 外层包 `Scroll() { Column({ space: 12 }) { … } }`，
    `.scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)`。
  - 改动均同步 `mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 镜像；`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`。
- 真机验证（Debug r125，设备 `5MT0226331013880`，`uinput` + `uitest dumpLayout` + hilog）：
  - 设置 → mihomo 行 (700,865) 进入 hub；5 个入口全部可达：高级面板、实时连接、MITM 状态、脚本、插件包。
  - 返回：高级面板/实时连接用系统 Back 回到 hub；MITM 状态、脚本、插件包页内「返回」按钮均回到 hub（共 3 条返回路径）。
  - 高级面板：打开即显示「面板已就绪：请求经本机控制器执行」；点「发送」→「响应 HTTP 200」并显示真实 `/configs` JSON（`mixed-port:7890` 等）。
  - hub：滑动后出现规则/DNS 区；点「读取规则」→「显示前 1 / 1 条规则」与 `#0 Match DIRECT` 开关；滑回顶部再开面板仍正常。
- 主机证据：
  - `build/logs/r124-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 87.14s`；Debug HAP `109,336,911 B` /
    `90037DF5E20439AAFDA8095F2F23323C95B3F98B70D567EA7D23651EC0831EF2`（安装真机）；Release `103,023,700 B` /
    `7D5A98FC199587F750805684101817E86BAA700A53B32BF4B3E1E9912A055ACC`。
  - `build/logs/r125-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 86.39s`；Debug HAP `109,336,355 B` /
    `9DDFCEE7C16148F6036351C713C59CC16DE45868039A095A0AC6C3BF23E6204A`（安装真机）；Release `103,023,345 B` /
    `10322EFE3EF8FA67C6A85FABBCA42D1693E1D02489AFEB3BE1DA54B2A2006E44`。
  - `build/logs/r126-ci.log`（补充回归测试后）→ `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 86.54s`、node **534 pass / 0 fail**、CTest **69/69**、
    `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`。HAP 哈希：r125 Debug
    `9DDFCEE7C16148F6036351C713C59CC16DE45868039A095A0AC6C3BF23E6204A`（已安装真机）、Release
    `10322EFE3EF8FA67C6A85FABBCA42D1693E1D02489AFEB3BE1DA54B2A2006E44`；r126 重建后 Debug `109,336,352 B / C1797BE8B0B134D2AADB6274D9C3A619FEC33BA04F15811A0982919A9333322F`、
    Release `103,023,392 B / 35CD634B4E3A9AF68D25132B9BE7D3B29F2C489C1685F14D8222FED97AD67C8F`（未安装）。
  - r123 曾因 `MihomoPanel.ets` 误删 `PanelSink` 导入编译失败（`Cannot find name 'PanelSink'`），恢复导入后 r124 通过。
  - 回归测试：`test/ohos_mihomo_panel_assets_test.cjs` 新增 2 条静态断言（面板必须声明式 `.javaScriptProxy` + `verifyBridge`，
    不得调用 `registerJavaScriptProxy`；`MihomoIndex.build()` 必须包 `Scroll` 并设 `scrollBar(BarState.Auto)`），该文件 5/5。
- 边界：K39（VPN 期间 `file_api` ReadExec -11）本轮未定位；
  MITM 设备全链仍需用户在系统设置信任 CA；K21/K22/K24–K28/K32/K33 设备侧待逐项验证；K37 页面内 ArkWeb 仍未做设备验证。

## 2026-12-18 19:50 按用户指令删除「高级面板」

- 用户指令：「删除高级面板」→ 整功能删除（不保留隐藏入口/死路由）：
  - 删除 `mihomo/app/ets/pages/MihomoPanel.ets`、`mihomo/app/ets/data/PanelBridge.ets` 与 `ohos/entry/src/main/ets/mihomo` 镜像；删除 `ohos/entry/src/main/resources/rawfile/mihomo_panel/{index.html,panel.css,panel.js}` 与空目录。
  - `main_pages.json` 移除 `mihomo/pages/MihomoPanel`；`MihomoIndex.ets` 删除「高级面板」按钮（保留 K41 的 `Scroll` 与其余 4 个业务入口：实时连接 / MITM 状态 / 脚本 / 插件包）；两处 `MihomoApi.ets` 删除仅面板使用的 `getText()` / `patchBody()`。
  - `NativeFeatureHub.ets` 的 `showMihomo()` 搜索词去掉 `高级面板/panel`，注释从 five surfaces 改为 four；三份 `element/string.json` 的 `native_mihomo_hint` 去掉「高级面板 / Advanced panel」。
  - 删除 `test/ohos_mihomo_panel_bridge_test.cjs` 与 `test/ohos_mihomo_panel_assets_test.cjs`；新增 `test/ohos_mihomo_hub_page_test.cjs` 3/3（保留 hub `Scroll` 断言；断言 hub/搜索词/字符串无高级面板入口、4 个业务入口仍在；面板页/桥/资产/路由已删除、`MihomoApi` 无 `getText/patchBody`）。
- 主机验证：`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；`build/logs/r127-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 92.75s`、node **527 pass / 0 fail**（534−5−5+3）、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2。
  - r127 HAP：Debug `109,302,495 B` / `7D638E6172446FBC2F95873D1B197968DDA9383C17CA185B50CE20B6364DA864`；Release `103,014,789 B` / `5E9C67A1BC26729D3F84CE9FD343931D63A87ADBDB5D09EFA23F689AF1BCA57E`。
- 真机复核（设备 `5MT0226331013880`，安装 Debug r127）：设置 → mihomo 内核 → hub **只剩 4 个业务按钮**（实时连接 / MITM 状态 / 脚本 / 插件包；`高级面板` 已不在布局/截图）；「实时连接」→「mihomo 实时连接」、「插件包」→「插件包（Surge module）」，系统 Back 均回 hub；上滑仍可到达「读取代理组 / 读取规则 / 读取 DNS / 保存 DNS」。截图 `build/tmp/hub-r127.jpeg`。
- 边界：控制器 REST/MCP 能力不受影响；面板相关历史记录（上方 19:37 节、`KNOWN-ISSUES` K40、`docs/P2-SECRET-RULES-20261217.md`）保留为当时交付证据。

## 2026-12-18 20:09 K39 定位：旧 VpnTunnel 非阻塞 TUN fd 的 EAGAIN（日志噪音）

- 用户指令「定位 VPN 期间每 120ms 的文件读失败」→ 已定位（只定位、**未改代码**）：
  - 代码：`ohos/entry/src/main/ets/vpn/VpnTunnel.ets:36-37`（`EAGAIN_FIRST_DELAY_MS=5` / `EAGAIN_MAX_DELAY_MS=120`）、`:273-280` `eagainDelayMs()`（5→10→20→40→80→120 封顶）、`:282-311` `readLoop()`（`:288` `await fs.read(this.tunFd, buffer)`；`:298-302` catch `err.code === 13900010` → 退避 `continue`）。
  - 机理：空闲 TUN 非阻塞 fd 返回 `-11`/EAGAIN（ArkTS `13900010`），SDK `file_api` 的 NDK 读每次打印 `[prop_n_exporter.cpp:632->ReadExec] Failed to read file for -11`，与 120 ms 退避上限叠加 → ~8 条/s。**不是** ArkTS `readText/exists` 读文件，也与 mihomo 内核/控制器无关。
  - 触发入口（旧 native 抓包栈）：`NativeCaptureHome.ets:362-367`「开始抓包」→ `NativeUiStore.ets:607-615` → `EntryAbility.ets:422/210-291` `buildVpnWant`（`:396-399` `VpnTunnelAbility`）→ `VpnTunnelAbility.ets:22-35` → `VpnTunnel.start()`。mihomo VPN 走 `MihomoVpnAbility` / `MihomoSession`，不经过 `VpnTunnel`。
  - 真机 A/B（`5MT0226331013880`，Debug r127，20:04–20:08）：mihomo VPN 空闲 20 s → `ReadExec` **0 条**；旧抓包空闲 20 s → **233 条**（PID 28764 / TID 29212，间隔 n=43 min 121 / max 145 / avg 125 ms；停止后 6 s 无新增）。截图 `build/tmp/k39-capture-running.jpeg`、筛选行 `build/tmp/k39-legacy-read-exec.txt`、脚本 `build/tmp/k39-repro.ps1`。
- 边界：仅日志噪音/≈8 次/s 空转唤醒，无功能失败证据；ArkTS 无 fd poll/select API（`@ohos.file.fs.d.ts`、`@ohos.net.vpnExtension.d.ts`）。修复方向待用户决定：接受现状 / 调大 120 ms 上限（增首包时延）/ native NAPI poll（需新增桥并重建）/ 弃用旧抓包栈。详见 `KNOWN-ISSUES-20261217.md` 20:09 节。

## 2026-12-18 20:41 用户指令「弃用旧抓包栈 使用新的」：旧栈已删除，MihomoCaptureHome 接管

- 用户指令：「弃用旧抓包栈 使用新的」→ 旧 native 抓包栈整链删除，新抓包页接上：
  - 删除 `ohos/entry/src/main/ets/vpn/` 7 个文件（`VpnTunnel`/`VpnTunnelAbility`/`VpnAuthorization`/`VpnState`/`VpnPacket` 等）与 `nativeui/NativeCaptureHome.ets`；`module.json5` 的 `extensionAbilities` 只剩 `MihomoVpnAbility`（原 `VpnTunnelAbility` 条目删除）；`main_pages.json` 不变（旧抓包不是路由页）。
  - `nativeui/NativeWorkspace.ets`：「抓包」tab 与高级覆盖层 `capture|records|requestActions` 改为 `MihomoCaptureHome`（高级层 `{ secondary: true }`）；`MihomoCaptureHome` 的 `secondary` 头部显示 `‹` 调 `NativeUiStore.leaveAdvanced()`。
  - 新增 `ohos/entry/src/main/ets/mihomo/pages/MihomoCaptureHome.ets`（镜像 `mihomo/app/ets/pages/MihomoCaptureHome.ets`）：`bootstrap` 用 `getHostContext() as common.UIAbilityContext` + `loadControllerSecret` 建 `MihomoApi(9090, secret)` 与 `ConnectionsSocket`；`probeKernel` 每 3 s `getVersion()` 更新「运行中/已停止」与版本；`startVpn` 先 `releaseBeforeVpnStart(proxyStatus()?.running)` → `stopProxy()`，再 `requestMihomo(ctx, true)` + 30 s 内 60×500 ms 轮询 `/version`；`stopVpn` 调 `requestMihomo(ctx, false)` 并清空行；连接表 `applyConnectionsFrame(rows, json, Date.now(), 200)`，可暂停/继续、搜索、关闭单条、`writeConnectionsCsv` 导出；「打开控制台」push `mihomo/pages/MihomoIndex`。
  - `mihomo/core/MihomoSession.ets` 新增 `mihomoRequested()`（`EntryNativePorts.running()` 使用）与 `extensionAvailable()` 能力探针（`typeof vpnExtension.startVpnExtensionAbility === 'function' && typeof vpnExtension.stopVpnExtensionAbility === 'function'`；requestMihomo flush 后与 restoreMihomo start 前检查，缺失抛 `vpn_extension_unavailable`）。
  - `entryability/EntryAbility.ets`：旧 `VpnStateStore`/旧 `startVpn`/`stopVpn`/`restartVpn`/`buildVpnWant`/`vpnStateTimer` 等全删；`EntryNativePorts.startCapture/stopCapture` 改为 `requestMihomo(owner.context, true/false)`、`running()` 返回 `mihomoRequested()`；`onDestroy`：`runtime.beginQuiesce(); runtime.disposed(); NativeUiStore.stop(); mcpBackgroundHeld=false; background?.release('mcp')`。
- 测试与门禁：删 9 个旧 VPN 测试文件（共 75 条）；`test/support/ohos_runtime.cjs` 删旧 `VpnTunnel/VpnState/VpnPacket` 夹具；`test/ohos_native_ui_labels_test.cjs` 删 `NativeCaptureHome.ets` 项；`test/ohos_native_build_test.py` 的 delivered ArkTS 符号列表把 `NativeCaptureHome` 换为 `MihomoCaptureHome`、`MihomoIndex`。`tool/api26_adaptation_check.py` 删两条旧探针、VPN extension start 探针指向 `mihomo/core/MihomoSession.ets`，self-test 9/9；`tool/check_mihomo_entry.py` 改为断言 `VpnTunnelAbility` 不存在、HAP 含 `MihomoCaptureHome`。
- CI 记录：`r128` 失败（API 20 兼容构建 `MihomoCaptureHome` 的 `common.Context` 不能传给 `requestMihomo(UIAbilityContext)`）→ 改 `common.UIAbilityContext`；`r129` 失败（`ohos_native_build_test` 找不到已不被引用的 `NativeCaptureHome` 符号）→ 删除该死文件并更新测试；**`r130-ci.log` 通过**：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 54.35s`、node **450 pass / 0 fail**、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`、契约与存储检查通过。HAP：Debug `108,941,076 B / 42AA37DBEDE012AB36C64EBE05138631DEC1961C5A7C73EDB6B09CFD378BD1A7`；Release `102,881,502 B / 6E589D1E68DFFE7F821F416FB6303FCC8ECAC576D52B3D36F05DEE8836E3975E`。
- 边界：本轮 `hdc list targets` → `[Empty]`（设备离线），新 `MihomoCaptureHome` 真机未验（启动/停止 VPN、实时连接、导出）；上节 r127 真机证据为旧栈历史。旧 `NativeUiStore.perform('setCapture')` 桥接按契约保留未删。K39 随旧 `VpnTunnel` 删除关闭。
## 2026-12-18 21:1x 用户指令「学习 iOS 平台 Loon 代理软件，优化项目布局和 UI」：Loon 式五栏外壳

- 用户指令：参考 iOS Loon 的布局与 UI 优化项目布局；用户选择「Loon 式五栏重构」。
- 布局：底部五栏 **仪表 / 策略 / 请求 / 配置 / 设置**；工具箱与原生配置不再占 tab，改为「设置」里的两行覆盖层入口；mihomo 内核控制台仍从「设置 → mihomo 内核」进入（`MihomoIndex`）。
- 代码（`ohos/entry/src/main/ets` 与 `mihomo/app/ets` 镜像两树同步）：
  - 新增 `mihomo/pages/MihomoDashboard.ets`：内核版本与运行状态、VPN 启停、模式切换（rule/global/direct，经 `buildConfigPatch` → `PATCH /configs`）、连接数与累计流量快照、代理组/节点/规则/模块/脚本计数、MITM 监听状态，卡片可跳 插件包 / 脚本 / MITM / 控制台。
  - 新增 `mihomo/pages/MihomoPolicy.ets`：全局模式显示、代理组读取、节点选择（`PUT /proxies`）、延迟测速与按延迟排序。
  - 新增 `mihomo/pages/MihomoRequests.ets`：`/connections` 实时列表（搜索过滤、暂停/继续、逐行断开、导出 CSV）、内核探测与 VPN 启停、跳控制台；`@Prop secondary` 供 `capture｜records｜requestActions` 覆盖层复用；`aboutToAppear` 建 `ConnectionsSocket`、`aboutToDisappear` 停止。
  - 新增 `mihomo/pages/MihomoConfigHome.ets`：配置分区导航——订阅导入/更新、常用设置、规则列表与临时禁用、DNS nameserver 以路由参数 `focus` 打开 `MihomoIndex` 的对应分区；插件包 / 脚本 / MITM / 控制台（全部）为独立路由页。
  - 新增 `mihomo/data/VpnControl.ets`：`startMihomoVpn` / `stopMihomoVpn`（启动前按 K22 先 `releaseBeforeVpnStart` → `stopProxy` 释放页面内 MITM 监听）。
  - 删除 `mihomo/pages/MihomoCaptureHome.ets`、`mihomo/pages/MihomoConnections.ets`（两树）与 `main_pages.json` 的 `mihomo/pages/MihomoConnections` 路由；`MihomoIndex` 的「实时连接」入口改为 `NativeUiStore.switchTab('requests')`。
  - `nativeui/NativeUiStore.ets`：`navigate` 接受 `requests`；新增 `openToolbox()` / `openNativeConfig()`；`pop()` 的 tab 列表含 `requests`。
  - `nativeui/NativeWorkspace.ets`：`TAB_IDS = ['capture','tools','requests','config','settings']`，五个 TabContent（`MihomoDashboard` / `MihomoPolicy` / `MihomoRequests` / `MihomoConfigHome` / `NativeFeatureHub({ view: 'settings' })`），新增 `toolbox` / `nativeConfig` 两个覆盖层 screen；`capture｜records｜requestActions` 覆盖层改为 `MihomoRequests({ secondary: true })`。
  - `nativeui/NativeNavigation.ets`：五个 destination（`native_nav_dashboard` / `native_nav_policy` / `native_nav_requests` / `native_nav_config` / `native_nav_settings`）。
  - `nativeui/NativeFeatureHub.ets`：新增 `toolboxEntry()` / `nativeConfigEntry()`；`mihomoEntry()` 注释改为 kernel console，搜索词含 `控制台/kernel console`。
  - 资源：三份 `element/string.json`（base/zh_CN/en_US）各新增 7 键 `native_nav_dashboard` / `native_nav_policy` / `native_nav_requests` / `native_entry_toolbox_title` / `native_entry_toolbox_hint` / `native_entry_native_config_title` / `native_entry_native_config_hint`（三语言键集一致）；新增 `media/native_nav_dashboard.svg`、`native_nav_policy.svg`、`native_nav_requests.svg`。
- 门禁与测试：`test/ohos_mihomo_hub_page_test.cjs` 新增「五栏外壳」用例（两树无 `MihomoCaptureHome`/`MihomoConnections`、新四页与 `data/VpnControl.ets` 存在、`TAB_IDS` 与 TabContent、五个 destination、hub 的 `openToolbox()`/`openNativeConfig()`）；`test/ohos_native_build_test.py` 与 `tool/check_mihomo_entry.py` 的 HAP 符号列表改为 `MihomoDashboard`/`MihomoPolicy`/`MihomoRequests`/`MihomoConfigHome`。冻结契约未动：catalog/codec 仍为 44 个 feature（工具箱与原生配置以覆盖层 screen 接入，不新增 feature id）。
- CI 记录：`r131-ci.log` 失败（API 20 兼容构建：`MihomoPolicy` 的 `@Builder toolbar()` 与 `CustomComponent` 同名属性冲突 → 改名 `policyToolbar()`，两树同步）；**`r132-ci.log` 通过**：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 61.14s`、node **451 pass / 0 fail**、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`、契约与存储检查通过。HAP：Debug `109,038,632 B / 746224DE9AC30E9C9F3D82E6EA863F70B754139578453C30FAC19CC6D1D5CA72`；Release `102,925,081 B / D436A210E56588A001460FD7959412811C2FD278D3985A957A076059B383A39F`。
- 边界：本轮 `hdc list targets` → `[Empty]`（设备 `5MT0226331013880` 离线），五栏外壳与四个新页面**真机未验**（新增 K42）；上节 r127 真机记录为旧布局历史。

## 2026-12-18 21:2x 资源清理与 r133 复验

- 清理孤儿资源：三语言 `element/string.json` 删除不再被引用的 `native_nav_capture`（三语言 JSON 解析通过、键集一致，688 键）；删除 `ohos/entry/src/main/resources/base/media/native_nav_capture.svg` 与 `native_nav_tools.svg`。`NativeNavigation.ets:30-34` 实际使用 media `native_nav_dashboard|policy|requests|config|settings` 与 string `native_nav_dashboard|policy|requests` + `native_config` + `native_settings`；全仓源码无 `native_nav_capture|native_nav_tools` 引用（`build/`、`ohos/entry/build/` 下的旧副本为构建产物）。
- 保留项：`NativeWorkspace.ets:112-113` 的 `advanced` 覆盖层仍把冻结的 catalog feature `capture|records|requestActions` 映射到 `MihomoRequests({ secondary: true })`（44 个 feature 冻结，映射不能删）。
- `r133-ci.log` 通过：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 53.36s`、node **451 pass / 0 fail**、CTest **69/69**（100% tests passed out of 69）、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、shadow-and-entry 阶段通过（`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`）、契约 `contract_mismatch 0 / unverified 11 / stale 0`。HAP（本节哈希取代上节 r132 值）：Debug `109,038,454 B / 3593BE33AA7053A96A28172C74D2D7A8476D5DA87CF8C2C8B3585421872250A3`；Release `102,924,955 B / 03C3D9345D7E53E9A3B8E956D30D2B4C20FF826C629DC9E01784F66F3E35C2C5`。
- 边界：设备仍离线（`hdc list targets` → `[Empty]`），五栏布局与新页面真机未验（K42）。

## 2026-12-18 21:2x VpnControl 主机测试与 r134 复验

- 新增 `test/ohos_mihomo_vpn_control_test.cjs`（8 例，全绿）：用 `test/support/ohos_runtime.cjs` 的 `fixture()` 加载 `mihomo/app/ets/data/VpnControl.ets`，只桩掉 `./MitmApi`（`proxyStatus` / `stopProxy`）与 `../core/MihomoSession`（`requestMihomo`），`./MitmOwnership` 与 `AppStorage` 用真实实现；`setTimeout` 在用例内替换为立即回调，避免 60×500 ms 真实等待。覆盖：
  - 页面 MITM 监听在请求隧道**之前**释放（调用序 `proxyStatus > stopProxy > requestMihomo:true > getVersion`，文案前缀 `已释放页面 MITM 代理端口，`，`AppStorage.mihomoTunnelActive=true`）；
  - 页面不持有监听（`{running:false}` 与 `null`）时不调 `stopProxy`、文案不含「已释放」；
  - **K22**：`stopProxy()` 失败时绝不请求隧道（调用序止于 `proxyStatus > stopProxy`，`ok:false / 启动失败 / 页面 MITM 代理停止失败：port busy`，`mihomoTunnelActive` 未写入）；
  - `requestMihomo` 抛错 → `启动失败` 且不置位会话标记；
  - 内核 60 次探测都不应答 → 恰好 60 次 `getVersion`、只请求一次隧道、`ok:true / 启动中`；
  - 探测抛错 → `启动失败`；
  - 停止路径：`requestMihomo(ctx,false)` + `mihomoTunnelActive=false`（`已停止`）；停止请求抛错 → `停止失败` 且标记保持原值。
- 变异验证：把 `if (releaseBeforeVpnStart(own !== null && own.running)) {` 改成 `if (false) {` 的副本（`build/tmp/vpnctl-mut`，检查后已删除；一次性脚本 `build/tmp/vpnctl_mutation_check.cjs`）得到 `proxyStatus > requestMihomo:true > getVersion`、`ok:true / 运行中`——正是上面第 1、3 例钉住的行为，说明断言有效。
- `r134-ci.log` 通过：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 53.10s`、node **459 pass / 0 fail**（451 + 新增 8）、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、shadow-and-entry 阶段通过。HAP（本节哈希取代上节 r133 值）：Debug `109,038,457 B / 43261059689468214B2607FEED3E7FBF1253540468E8384F37F8345596BC2D95`；Release `102,924,956 B / AAC329BB6FC28C0A893AEEEA4940542079CAA456F5165A7BB53B899B25A649CE`。
- 边界：本节只把 `VpnControl`（数据层）从「仅编译通过」提升为「主机行为已钉」；四个新页面（仪表/策略/请求/配置）的 UI 交互仍**真机未验**（K42，设备离线）。

## 2026-12-18 21:5x 按用户指令删除「工具箱」

- 用户指令：「删除工具箱」→ 整功能删除「设置 → 工具箱」及其页面，不保留隐藏入口。
  - 删除 `NativeToolsPage`（工具网格页：搜索框、基础工具 6 格、`tools` 组 13 格、空状态）；文件按剩余唯一导出改名为 `nativeui/NativeToolRunner.ets`（`git mv`，保留 `NativeToolRunner` 工具执行页与 `NativeToolLink`）。
  - 删除 `NativeFeatureHub.toolboxEntry()` 及其调用；`NativeUiStore.openToolbox()` 删除；`NativeWorkspace` 的 `'toolbox'` screen 分支与 `NativeToolsPage` 导入删除。
  - 三语言 `element/string.json` 删除仅工具箱使用的 7 个键：`native_toolbox`、`native_entry_toolbox_title`、`native_entry_toolbox_hint`、`native_tools_hint`、`native_tool_search`、`native_tools_advanced`、`native_tool_search_empty_hint`（三语言键集仍一致，681 键）。保留 `native_tools_basic`（改为目录里的分组标题）与 6 个工具标题/hint。
- 保留能力：`json` / `url` / `base64` / `hex` / `hash` / `time` 六个工具执行页（`NativeToolRunner`）改由「全部功能」目录里的 `native_tools_basic` 分组进入（`NativeFeatureHub.quickTools` + `quickToolsSection()`，点击 `NativeUiStore.openTool(id)`）。目录仍严格为冻结的 44 个 feature（`NativeUiCatalog` 未增删），六个工具是本地列表、不是 catalog 条目，因此 `openTool` 与 `'tool'` screen 不再是无入口的死代码。
- 测试与门禁：`test/ohos_mihomo_hub_page_test.cjs` 由断言 `NativeUiStore.openToolbox()` 改为「hub 不再含 `openToolbox`」+「hub 含 `NativeUiStore.openTool(id)`」；`test/ohos_native_ui_labels_test.cjs` 去掉 `NativeToolsPage.ets` 空状态项；`test/ohos_native_build_test.py` 的 HAP 符号列表去掉 `NativeToolsPage`（保留 `NativeToolRunner`）。
- `r135-ci.log` 通过：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 47.64s`、node **459 pass / 0 fail**、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2。HAP（本节哈希取代 r134 值）：Debug `109,014,161 B / DF0F1678675489A00289EB63CE6AD5D0D18D0E58F35A6F35D0FEC99A05999EE7`；Release `102,911,968 B / C45FAC747AA6DB14E2CDAD919DDBAF2CEBDC143DE00DD91B50C73ABEC720C98B`。
- 边界：设备仍离线，删除后的设置页与「全部功能 → 编码与基础」分组**真机未验**（K42）。

## 2026-12-19 MITM 续作（T0–T4）：主机完成，设备 blocked

- 基线复跑（T0）：`build/logs/t0/summary.txt` 记录首轮红项——Go 首跑 `TempDir: mkdir … Access is denied`（重试 `ok aquascope/mitm`）、`MIHOMO.entry` 因镜像漂移失败（同步后 `MIHOMO_ENTRY_OK`）、`engine-napi` 两条红线误报（`check_redlines.ps1` 改为只认“设置 Authorization 头”与完整 PEM，`-SelfTest` 12/12、`REDLINES_OK checks=33`）、`host-acceptance` 7/9、CI fail；修复后全部门禁复跑通过（最终证据 `build/logs/t4-final-*.log` 与回报）。
- **T1 证书向导**：`MitmCertState.ets`/`MitmCertStore.ets` + `MihomoMitm.ets`（导出 → 信任检查 → 安装引导 → 移除指引 → 重置二次确认）；状态 `present/absent/disabled/unknown`，读不到即 `unknown`；`ACCESS_CERT_MANAGER` 已在 `module.json5`；不静默安装、不承诺绕过 SSL Pinning。测试 `ohos_mihomo_mitm_cert_state_test.cjs` 28/28。设备步骤 `DEVICE-ACCEPTANCE-20261217.md` §18.2；设备未验。
- **T2 设备脚本**：`mihomo/tools/device/96-mitm-device.ps1` + `run-all.ps1` 第 12 步；无设备/锁屏/缺前置 `MITM_DEVICE_BLOCKED` exit 2；自动项与人工项分离；`test/ohos_device_acceptance_test.cjs` 同步；`DEVICE_SELFTEST_OK checks=130`。无设备桩证据 `mihomo/build/device-evidence/20261219-082739-run-all`（12 项 blocked）；真机未跑。
- **T3.1 HTTP/2**：`serve.go` 统一 `net/http` Handler，ALPN `h2` 优先/回落 `http/1.1`，多路复用/GOAWAY/RST/流控由标准库负责；源站 `ForceAttemptHTTP2`；`serverIdleTimeout=120 s`；无新增依赖。Go **64/64**（新增 12 个 h2/空闲用例）；`verify-mitm-host.ps1 -Http2` → `MITM_HOST_OK http2=1 streams=12/12 records=16 documents=16 bodies=32`；h1 `MITM_HOST_OK records=4 documents=4 bodies=8` 与 `KERNEL_MITM_HOST_OK records=1 intercepted=1` 不回归；变异验证失败（日志 `build/logs/r153-t31-verify-h2-mutation.log`）。QUIC/HTTP3 不解密。
- **T3.2 上游链**：`Config.Upstream`（`http/https/socks5`，默认关闭=直连）；失败 502 + 记录 error，不静默直连；防自指/自身 CA 环路；凭据不落记录。Go 新增 13 用例；`verify-mitm-upstream-host.ps1` → `MITM_UPSTREAM_OK via=200 refuse=502 direct=502 loop=502 relay=4 origin=1 documents=5`；`ohos_mihomo_mitm_upstream_test.cjs` 5/5；并入 `host-acceptance.ps1`（9 项）。
- **T3.3 白名单热更新**：`allowfile.go` 500 ms 轮询 allow-list 文件（空文件=不解密；解析失败保留旧名单）；ArkTS `MitmAllowFile.ets` 保存名单热更新内核路由、失败回滚；`ohos_mihomo_mitm_allow_file_test.cjs` 13/13；`verify-hot-reload-host.ps1` → `HOT_RELOAD_HOST_OK checks=74 controller=19097`。
- **T3.4 K22 所有权**：只读降级（`listenerOwner` 四态/`ownershipNotice`/`ownedStatusLine`；页面加载/保存/切换/刷新刷新并渲染；提示先停 VPN 再关闭抓包、名单可热更新）；`ohos_mitm_ownership_test.cjs` 18/18；设备步骤 §18.3。
- **T3.5 迁移余项**：blockResponse、rewrite header/body/query/请求行（含内联 items）、breakpoint、crypto 逐条 `unsupported`（尊重文档 enabled，按启用条目计数）；`ohos_legacy_rules_test.cjs` 16/16；矩阵 `MITM-PLAN.md` §23。
- **T3.6 导出分享**：`MitmShare.ets`（HMS `@kit.ShareKit`，`general.file` + file URI，`canIUse('SystemCapability.Collaboration.SystemShare')` 守卫）；私有导出始终先写，成功/取消/不可用三路径保留私有路径；`ohos_mihomo_mitm_export_test.cjs` 12/12。
- **T4 文档对账**：`MITM-PLAN.md` §17–§25、`DEVICE-ACCEPTANCE-20261217.md` §18、`KNOWN-ISSUES-20261217.md` K22/K34b + 2026-12-19 节、`OPEN-ITEMS-20261218.md` MITM 边界、`docs/README.md`、`review.md` 本轮；`check_surge_docs.py`/`check_acceptance_doc.py` 退出 0。
- **最终门禁（`build/logs/t4-final-*.log`）**：Go 64/64；Node 616 pass / 0 fail（含 `mitm-ca`/导出分块 2 例与 `test_device_scripts` 131）；CTest 69/69；`verify-mitm-host.ps1 -SoakSec 60` → `MITM_HOST_OK records=31 documents=31 bodies=62 soak=27/0`；`-Http2 -SoakSec 60` → `MITM_HOST_OK http2=1 streams=12/12 records=43 documents=43 bodies=86 soak=27/0`；`verify-kernel-mitm-host.ps1 -SoakSec 60` → `KERNEL_MITM_HOST_OK records=31 intercepted=31`（soak 30/0）；`host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn` → `HOST_ACCEPTANCE 9/9 passed`（`build/device-evidence/host-acceptance-20261219-102232`）；`ci_native.ps1` → `CI_EXIT=0`、`CI_TOTAL 56.93s`、`COMPAT_OK api=20 ... warnings=0`、`MIHOMO_HAP_OK` ×2、audit `blocking: 0` / `contract_mismatch 0` / `unverified 11`；`TYPECHECK_OK`、`MIHOMO_ENTRY_OK`、`REDLINES_OK checks=33`、`DEVICE_SELFTEST_OK checks=130`、`ACCEPTANCE_DOC_OK`、`check_surge_docs.py` 0。产物：`libmihomo_mitm.so` release 14,617,984 B / `1a81ee43…`，NAPI 27,272 B / `c40556ee…`；HAP Debug 110,785,378 B / `ee5394a4…`、Release 104,364,839 B / `60145fcb…`（重编未安装）。复跑修复：h2client 标志定义晚于 `flag.Parse()`（加回归用例，Go 64）、`verify-mitm-host.ps1` 缺文件时 `Select-String` 终止错误（加 `Test-Path`）、dev 测试 `ms=0` 抖动（改正则）、ArkTS 兼容构建缺 `isMitmListenerUp` 导入/`off('dismiss')` 回调。
- **设备实测（2026-12-19 11:57–12:04，Debug HAP 110,794,318 B / sha256 `ea42c2e6…`）**：`run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20` → **12/12 pass / `RUN_ALL_PASSED`**；`mitm-device` 自动 **18 pass / 0 fail / 0 blocked（`MITM_DEVICE_OK`）**；证据 `mihomo/build/device-evidence/20261219-115732-run-all/`。实测修复：`mitm-ca`/`mitm-export` DEBUG-only 分块回传（沙箱目录 0700/文件 0600，`hdc shell` 不可读）；hop 检查改用系统浏览器第三方请求（VPN `blockedApplications` 排除本应用包）；`Invoke-MihomoDevCommand` 空参数省略（恢复流程）；curl `--ssl-no-revoke`。仍为人工项：D2 页面导出 CA、D3 系统信任 CA、D5 浏览器/应用查看、D9 范围判定——按 D9 记“浏览器尚未信任用户 CA”，不写“设备全链通过/浏览器已信任”。
- **A2/A3 后证据边界（2026-12-19）**：上述 12/12 对应 A2/A3 前 HAP `ea42c2e6…`；A2/A3/A4 后的 Debug `4312fff0…` / Release `0f2dc858…` 未安装，历史/收藏采样、MCP 8 工具与规则入口隐藏未随该轮验证。设备恢复后须重跑 `run-all`，不得直接引用旧证据。R18 2026-12-20 的新 HAP 指纹见下节，仍未做当前包设备回归。
- 顺记（2026-12-18 22:50–2026-12-19 01:52，r136–r149）：插件 `[Argument]` 与 `$argument`（K43）、插件来源哈希与版本固定（K44）、URL Scheme 深链（K45）、network-changed 触发（K46）、仪表页计数/速率修复（K47，r148/r149 真机验证）；证据见 `KNOWN-ISSUES-20261217.md` 对应节与 `build/logs/r143-ci.log`、`r146-ci.log`、`r148-ci.log`、`r149-ci.log`。

## 2026-12-20 13:2x 真机修复：脚本引擎改为签名 libs 装载

- 真机（5MT0226331013880，API 26）复现：`filesDir` 下 `libmihomo_script.so` 即使 0755 也 `dlopen` 失败（`Error loading shared library ...: No error information`）；系统只允许加载应用签名 `libs` 内的 .so。把同一引擎放进 `ohos/entry/libs/arm64-v8a/` 后 `scriptInstall('libmihomo_script.so')` 返回 `ok=true`。
- 发布形态：引擎改为随 `libs/arm64-v8a/libmihomo_script.so` 打包，`MihomoVpnAbility.ensureBundledEngine()` 与脚本宿主直接调用 `loadPackagedEngine()`；删除 `resources/rawfile/engine/`，脚本页不再显示下载/安装入口，改为“已内置（随应用提供）”。
- 门禁：`check_mihomo_entry.py`/`check_hap_contents.ps1`/`artifact_hashes.py` 改校验 libs 引擎；`ohos_runtime` 补 `@ohos.fileio.chmodSync` 桩；镜像同步（含此前漂移的 `MihomoIndex.ets`）。
- 验证：node **644 pass / 0 fail**；Debug HAP 110,587,827 B、Release 104,091,377 B；真机冷启动日志 `packaged engine ok=true`、`host started engine=true`，停止/重启 VPN 均正常；应用过滤三种模式保存/重开生效，仅选中 `com.huawei.hmos.browser` 时浏览器下载累计 3 MB；首页停止态文案改为“内核未启动”，无重复状态。
- 边界：引擎更新仍走 HTTPS+SHA-256 占位通道；真机未验证脚本实际执行（仅验证引擎加载与宿主启动）。

## 2026-12-20 R18 主机总控收口（仅本轮新增证据）

- **镜像与 API**：`mihomo/app/ets` 补入 `config/Appearance.ets`、`data/VpnStateCopy.ets`；两树 79/79 `.ets` 字节一致。`tool/check_mihomo_entry.py` 改为双向集合/内容检查；临时目录单测分别移除源文件、移除打包文件、写入不同内容均拒绝，恢复后通过。新页面 5 处 `getContext(this)`（两树各 5）已迁到 `getHostContext()`，上下文缺失走原错误/空态路径；Node AST 回归用例跳过注释和字符串、扫描生产树。聚焦 Python 6/6、Node 48/48、`MIHOMO_ENTRY_OK`、`API26_ADAPTATION_OK scanned 138 .ets files`。
- **完整门禁**：Windows PowerShell 5.1 执行 `tool/ci_native.ps1 -SdkRoot <已配置 DevEco SDK>`，未用 `-HostOnly` 或 `-SkipCompatBuild`，日志 `build/logs/r18-ci-final-20261220.log`、退出码 0。CTest **69/69**；Node **663 pass / 0 fail**（R18 之前工作树 662，R18 新增 1）；`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=9`；Debug/Release 均 `MIHOMO_HAP_OK`；审计 `blocking=0 / contract_mismatch=0 / stale=0 / integration_errors=0 / unverified=11 / stable_error=103 / runtime_error=77`；`CI_TOTAL 66.42s`。主机测试与 HAP 构建不等于生产集成和设备验收。
- **产物**：`build/artifact-hashes-debug.json` 与 `-release.json` 由 CI 自动生成，实文件大小与 SHA-256 对照匹配。Debug `110,739,626 B / 3e73c2d61527ef28536c24ea76e1b8102ec988a5209d5c2519b9bdbea5b37954`；Release `104,147,235 B / f1d7819063bbbcdd9f7c350853553bd0a902bac930b598b56d4e4f50147d8c07`。HAP 未安装到设备；这只是指纹，不是字节级复现证明。
- **未完成**：应用过滤的 block 256 UI/255 实际名额、手动包名与重启 VPN 边界；外观/减弱动效与品牌交接行为级测试；异步初始化真机冷启动时序；旧 C++ 源集与 `getSnapshot`/`setCapture` 分支、≤60 MB 目标；`dist/unsigned`、版本/tag/法务；旧规则/MITM 结构边界；当前树设备 `run-all` 和 CA/页面人工项。旧设备 `20261219-115732-run-all` 的 12/12 只对应旧包，不能证明本轮包。契约 23/44/13/8/26/118 未改；未提交、未推送。
