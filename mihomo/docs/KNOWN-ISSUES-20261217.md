# 已知问题与平台限制（2026-12-17）

按任务书「最终验收清单」要求如实列出，不把未验证项写成通过。状态含义：
**缺失**=能力没有实现；**偏差**=与任务书原方案不同且已确认；**未验证**=代码完成但设备未跑；
**接受风险**=按当前范围保留并记录。

## 能力缺失 / 偏差与平台限制（K1–K5；2026-12-18 更新）

| # | 问题 | 状态 | 影响 | 说明 |
| --- | --- | --- | --- | --- |
| K1 | MITM 证书安装、HTTPS 报文改写、L3 报文查看 | ✅ 代码 + 主机验证 / 设备待验（2026-12-18 更新） | 主机 `MITM_HOST_OK`、`KERNEL_MITM_HOST_OK` 通过；设备侧开关/页面/CA 导出已实现，浏览器是否信任用户 CA 未实测，不能宣称设备侧 HTTPS 改写与 L3 可用 | 固定内核 v1.19.35 无 MITM → 独立代理 `mihomo/mitm`（见 `mihomo/docs/MITM-PLAN.md`），仅回环、默认关闭；不承诺绕过 SSL Pinning |
| K2 | 内核 rule/dns 生命周期钩子 | 缺失 | 脚本不能挂在规则命中/DNS 查询上 | 需要改内核或内核侧扩展点；当前只有 `$httpClient`+cron |
| K3 | 插件包执行面（[Rule]/[URL Rewrite]/[MITM]/script-path 注入） | ✅ 代码 + 主机验证 / 设备待验（2026-12-18 更新） | 模块 `[Rule]`/`[DNS]` 配置级合并、`[URL Rewrite]`/`[MITM]`/`[Script]` 经 MITM 执行（`MODULE_RULES_HOST_OK checks=49`）；模块 `[Script]` 的 cron/event/generic 任务类声明由 VPN 扩展进程宿主调度（K31 + K32，12:46 起）；`[Argument]` 参数经 `$argument` 注入脚本（K43，2026-12-19） | 管理面已完成并有 10 条 Node 测试；内核 rule/dns 生命周期钩子仍缺（K2） |
| K4 | ArkWeb 脚本执行（任务书原方案） | 偏差（已确认） | 无 ArkWeb 运行时对照 | 按用户决策改为 goja 引擎（2026-12-18 起随 HAP 内置）；`goja 与 ArkWeb 同契约一致性`无法验收 |
| K5 | 录制/回放、UDP 抓包细节 | 缺失 | 仅 TCP/连接级观测 | 任务书未硬性要求；连接与流量来自内核 REST |

## 真机验收状态（2026-12-17 20:24，设备 5MT0226331013880）

全量复验证据：`mihomo/build/device-evidence/20261217-201947-run-all/`（**10/10 pass**，`run-all.ps1 -BundleName com.aquascope.app -SkipHap`）；首跑 `20261217-200448-run-all` 为 8 pass / 2 fail（K8 断言、K19 UDP 缺口），对应补丁已复验。下列 K6–K9 已验证关闭，K10 仅 controller 面有设备证据。

> 以下 K6–K20 是 2026-12-17 当晚的验收快照；2026-12-18 的后续进展（K21–K34）见文末各节。

| # | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K6 | P0 20 次起停、首启/二启耗时 | 已验证关闭 | `start-stop.json` requested 20 / observed 20 全 pass；`startup-baseline.json` commandReadyMs cold 3591/3749/3859、warm 2545–2575、recovery 2712–2886 ms，9/9 `tunEnabled=true` |
| K7 | 后台回收/异常退出自动恢复 | 已验证关闭 | `80-auto-recovery.ps1` 单跑 pass（kernel-fault 6950 ms、ordinary-launch 1755 ms、explicit-stop）；`auto-recovery.json` kernelFaultReadyMs 8159、ordinaryLaunchReadyMs 1763、前后配置哈希一致；`background-recovery.json` pid 39805→44793、explicitVpnRestart=true |
| K8 | 当前策略/规则/订阅持久化跨重启 | 已验证关闭 | 全量复验 pass：node-a → select node-b → 重启后仍 node-b（`policy-persistence.json` nowAfterDevConfig=node-a / nowAfterSelect=node-b / nowAfterRestart=node-b）；遗留 cache.db=node-b 时独占复跑也 pass：node-b → select node-a → 重启 node-a（`build\logs\r14-85.log`） |
| K9 | MCP 设备侧 8 工具全链路 | 已验证关闭（11 pass / 1 warn / 0 fail） | `90-mcp-device.ps1` 20:04 pass（`20261217-200436-mcp-device`）；唯一 warn 为 `update_subscription: MCP_SUBSCRIPTION not set` |
| K10 | P2 表单/PATCH、订阅、DNS、连接页 | 部分：设备 controller 面已验证，UI 交互未验 | `90-mcp-device` 真机 `select_proxy`/`test_delay`/`get_recent_connections` 通过；排序、DNS 页、PATCH 表单、订阅导入等页面交互仍只有主机单测/构建 |
| K19 | TUN UDP 证据（`40-tun-forwarding.ps1`） | 已验证关闭（20:24 复验） | `tun-forwarding.json` complete=true，tcp=6 udp=2 fakeIpDns=3 rules=8；双向 UDP：443 up=3637/down=14084、cloudflare-quic.com:443 up=2700/down=3600，rule=Match chains=DIRECT。机制：hdc shell 流量绕过 VPN，主机名 ping 解析到真实 IP 不产生 TUN UDP（已撤）；改为系统浏览器打开 QUIC 地址 `https://cloudflare-quic.com/` 产生真实 app UDP/443 |
| K20 | 长跑内存波动与导出保留 | 已验证关闭（10 分钟窗口） | 95-soak 120 采样 / 597.2 s：VPN PID 64509 不变、PSS 97110→108697 kB（+11587，阈值 16384）、controller 120/120、14.2 MB 流量；`ConnectionsExport` 20 份/7 天保留 + 展示掩码 5/5。边界：非“大流量”，无真实断线注入，页面导出内存峰值未单测 |

## 接受风险（沙箱内明文/环境限制）

| # | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K11 | 订阅 URL、节点凭证、配置文本明文落盘 | 接受风险 | 位于应用沙箱（文件/Preferences），未单独加密；系统“删除应用数据”即清理。secret 本身在 Asset Store 加密 |
| K12 | SAFE_PATHS 环境变量未注入 | 接受风险 | OHOS 应用无法给扩展进程设 env；配置/provider 路径固定由 App 写入 `filesDir/mihomo`，内核默认路径检查仍在 |
| K13 | 内核运行配置可能含 secret（内核写回） | 接受风险 | 位于 app 沙箱 `filesDir/mihomo`；未发现进入日志的实例 |
| K14 | cron/event 调度依赖隧道进程存活 | 接受风险（2026-12-18 12:46 更新） | 调度已从 UI 页面迁入 VPN 扩展进程（`ScriptTaskHost`，隧道运行期间有效）；系统终止扩展进程或关闭隧道后停止，没有独立的系统闹钟/WorkScheduler 唤醒能力 |
| K15 | 脚本引擎需外部托管下载 | ✅ 已关闭（2026-12-20 更新） | 发布形态改为**内置**：`libmihomo_script.so` 打进签名 `libs/arm64-v8a/`，宿主直接 `scriptInstall` 加载；rawfile/`filesDir` 方案因系统禁止非 libs .so 的 dlopen 已废止（2026-12-20 真机确认） | 代价是 HAP 各 +13.66 MB（Release 104,091,377 B）；内置文件经 `check_mihomo_entry.py` 校验体积与导出符号 |
| K16 | MCP HTTP 传输只在回环、Origin 白名单 | 接受风险 | 默认只开 stdio；HTTP 需显式 `MCP_HTTP_PORT` |
| K17 | API 27+ 未适配 | 接受风险 | 基线 API 26；向下兼容 API 20–25（minAPIVersion 60000020），向上不承诺 |
| K18 | 签名与安装材料 | 环境依赖 | 仓库不读取/不打印签名配置；需用户提供已签名 HAP 与设备授权 |

## 设备恢复后的关闭顺序

设备复验入口：`mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app -SkipHap`（证据落在 `mihomo/build/device-evidence/`）。
K6–K9 与 K19 已由 2026-12-17 20:19–20:24 全量复验（10/10 pass）关闭；K10 剩余 UI 交互（P2 排序/DNS 页、P3 连接页等未在真机交互录屏验证）。设备锁屏可用 `hdc shell power-shell wakeup` 唤醒。
K20 由 2026-12-17 20:52–21:02 的 10 分钟长跑关闭（`95-soak.ps1`，证据 `build/device-evidence/soak-20261217-2051/`）；大流量与真实断线注入仍属 K10 类的未覆盖面。
K2/K3 已由配置级合并（`[DNS]`/`[Rule]`）与 MITM 钩子（`[Script]`/`[URL Rewrite]`/`[MITM]`）落地；K4/K5 仍需新决策（ArkWeb 方向）；K1 已按“独立 MITM 代理”完成代理核心与设备组件并通过主机真实 HTTPS 抓包/链路验证，真机全链待信任 CA 后复验。

2026-12-18 07:43–07:57 在解锁设备上再次全量复验：**11/11 pass**（`mihomo/build/device-evidence/20261218-075047-run-all/`，
`manual=false`）。锁屏只是验收前置条件（`aa start` 返回 `10106102`，`uitest uiInput dircFling` / `power-shell wakeup`
只能亮屏、过不了 PIN），不是产品缺陷；运行前请解锁并关闭自动锁屏。同一轮修掉 `DevMihomoEntry.ets` 的
`DEV_CONFIG_TEMPLATE` 端口插值缺陷（设备报 `config parse failed: yaml: line 9: mapping values are not allowed in this context`），
重建 HAP `95,287,900 B / sha256 D3F54DBA…`。

### K20：MITM 导出原始报文未在设备验证

- 状态：代码 + 主机测试通过（Node 4/4、全量 CI `EXIT=0`），设备侧未验。
- 影响：导出按钮、文件落盘、内容一致性属未证实；不影响抓包查看本身。
- 复验：重装当前包 `95,396,067 B / EC1D91A9…`（2026-12-18 09:11 重建，含热重载守卫、订阅合并与 MITM 所有权收敛，**设备未验**；
  `D3F54DBA…` 为 07:43 11/11 复验用包）后，抓一条白名单 HTTPS，
  选中 → 导出 → `files/mihomo/mitm/exports/` 下文件存在且 body 与预览一致。11 项设备验收不含此项，仍需手动确认。

## 2026-12-18 整份配置热重载加固（主机已验证，设备未验）

整份配置热重载（模块规则、订阅、DNS 编辑）此前会把磁盘上的 `config.min.yaml`（含 `__SECRET__` / `__TUN_FD__`
占位符）原样作为候选交给 `PUT /configs {path}`。主机门禁的基线配置没有占位符，所以从未暴露；真机上会 400
或关闭 TUN。本轮按内核源码与真实内核主机验证补上守卫，全部**主机已验证、设备未验**：

| # | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K21 | 订阅「整份替换」被拒 → 合并导入 | 主机已验证、设备未验 | 订阅文本通常没有 `tun:` 段，整份替换会让内核关闭 TUN（`listener.ReCreateTun`），`applyConfigText` 因此拒绝（`MISSING_TUN_SECTION_ERROR`）。已实现合并导入 `data/SubscriptionMerge.ets`：只把订阅的 `proxies` / `proxy-groups` / `rules` / `proxy-providers` / `rule-providers` 顶层段拼进 main（保留 main 的键顺序），其余（tun、secret、端口、external-controller、dns、mode…）保持 main；main 既无 tun 段也无占位符时仍走整份替换；订阅没有任何可合并段时直接拒绝（`NOTHING_TO_MERGE_ERROR`）。**订阅自带的 dns 与端口不会被导入**；合并后模块规则由页面重新应用，MITM 路由在更新前快照、更新后按运行中状态恢复（见 K26，不再需要重启 VPN），且注入不再被订阅自带的代理列表拒绝（见 K25） |
| K22 | MITM 代理所有权冲突 | 主机已验证、设备未验（T3.4 只读降级收敛） | 页面与 VPN 扩展各持独立 NAPI 实例（记录只在内存），却要绑同一端口。已收敛的部分：`data/MitmOwnership.ets`（纯函数 `pageToggleAction` / `toggleActionMessage` / `releaseBeforeVpnStart` / `deferHint` / `shouldReleaseForKernel` / `reconcileMessage`）——页面用控制器 `GET /version` 判定隧道是否在跑（唯一的跨进程信号）：隧道运行中打开只存偏好、**不再**在 UI 进程起监听；`MihomoIndex.startVpn` 在请求 VPN 前释放本页监听；页面加载与「刷新」时若隧道在跑而本页仍有监听则释放（覆盖扩展自恢复启动）。仍存在的缺口：①页面无法停止扩展进程持有的代理，关闭需重启 VPN；②隧道在页面未打开期间启动、页面代理仍在跑时，要等页面再次打开/刷新才释放（扩展此时已静默不注入，安全）；③页面 CA 导出依赖运行实例，兜底路径 `${filesDir}/mihomo/mitm/ca/ca.crt`。2026-12-19 T3.4：扩展托管的监听无法由页面停止，明确为**只读降级**——新增 `listenerOwner` 四态/`ownershipNotice`/`ownedStatusLine`，页面在加载/保存/切换/刷新时刷新并渲染提示（“本页不能启停它；要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。”），证据 `test/ohos_mitm_ownership_test.cjs` 18/18 |
| K23 | 热重载依赖 `runtime.json` | 接受风险 | 扩展在每次启动成功后写 `<kernelHome>/runtime.json`（`tunFd` + `writtenAt`，不含凭证），停止/故障/销毁时清除；UI 端 `loadHotReload` 读 secret + 该记录，缺一即拒绝热重载并提示「重启 VPN」。记录缺失（例如内核由旧包启动）时只能重启 VPN |
| K24 | 模块规则在启动时合并 | 主机已验证、设备未验 | `MihomoVpnAbility.startSession` 在渲染前 `syncModuleRules` 合并已启用模块规则（日志 `mihomo-module rules added=… removed=… skipped=…`），并用 `applyMitmRoutes` 按当前偏好收敛 MITM 路由（先剥离再注入，端口固定 `MITM_PORT`）。主机 Node 测试与真实内核门禁通过（`MODULE_RULES_HOST_OK checks=36`），设备未验 |
| K25 | 合并订阅后 MITM 注入被拒 → 扩展块式代理列表 | 主机已验证、设备未验 | K21 的合并会用订阅的**块式** `proxies` 列表替换 main 的 `proxies: []`，而 `MitmRoutes.injectMitmRoutes` 当时只认 `proxies: []`，结果**合并之后 MITM 捕获静默失效**（`config already defines proxies; template shape required`）。已改为按行定位顶层键（`topLevelKeyIndex`，只认第 0 列，组内缩进的 `proxies:` 不受影响）：顶层 `proxies: []` 与块式列表都会被扩展；非空行内列表（`proxies: [{...}]`）与没有顶层 `proxies` 的文档仍拒绝；自带名为 `MITM` 的代理仍拒绝（`already injected`）；`stripMitmRoutes` 的锚定形状不变，剥离后订阅代理原样保留（`removed` 只计本应用写入的行）。证据：`test/ohos_mihomo_hot_reload_guard_test.cjs` 17/17；`mihomo/tools/mitm-routes-cli.cjs` + `verify-hot-reload-host.ps1` 第 9 步（合并 → 注入 → 渲染 → `PUT /configs` 204；运行 4 条规则、MITM 规则在前、`MITM` 与 `merge-node` 都已加载、tun 段不变）→ `HOT_RELOAD_HOST_OK checks=46`（2026-12-19 扩展至 checks=74，`build/logs/r153-t33-hot-reload-3.log`） |
| K26 | 订阅更新丢掉 MITM 路由 → 按运行中状态恢复 | 主机已验证、设备未验 | 订阅更新会整体替换 `proxies` 与 `rules`，而 MITM 路由是 VPN 扩展启动时注入**内存模板**的（`MihomoVpnAbility.startSession`，不写回 `config.min.yaml`），所以更新后扩展里的监听还在、配置却不再指向它，捕获静默停止直到下次启动 VPN。已实现 `data/MitmRestore.ets`：`mitmRestorePlan(rules, proxies, listenerUp)` 只认**运行中**的路由（`GET /rules` 里 proxy 为 `MITM`、且类型与 `mitmRuleLineFor(payload)` 写出的类型一致的规则；内核运行态报 `DomainSuffix` / `DomainWildcard` / `Http`（`constant/rule.go`、`constant/adapters.go`），文档写 `DOMAIN-SUFFIX` / `type: http`，比较时折叠大小写与连字符），不读偏好——隧道运行中页面只存偏好、未生效的偏好不得变成活路由，用户关掉的偏好也不得复活路由；`restoreMitmRoutes` 先剥离再注入并走 `applyConfigText`（候选 → 渲染 → `PUT /configs` → 提升，`config.previous.yaml` 保留回滚）。安全闸门：运行配置没有本应用的 MITM 代理或规则、或回环端口**没有监听**（`isMitmListenerUp` 连接探测，监听可能在扩展进程）时一律不恢复，页面状态说明「重启 VPN 后生效」。证据：`test/ohos_mitm_restore_test.cjs` 14/14；`mihomo/tools/mitm-restore-cli.cjs` + `verify-hot-reload-host.ps1` 第 10 步 → `HOT_RELOAD_HOST_OK checks=62`（2026-12-19 扩展至 checks=74） |

主机证据（2026-12-18 08:55，真实内核 v1.19.35）：`mihomo/tools/verify-hot-reload-host.ps1` →
`HOT_RELOAD_HOST_OK checks=27`：

- 未渲染 `__TUN_FD__` 的候选 → **400**，运行中 tun/rules 不变（`UNRENDERED_PLACEHOLDER_ERROR` 的依据）；
- 渲染后的候选 → **204**，`tun.file-descriptor` 成为运行值；换一个 fd 同样 204 且运行值跟着变
  （因此必须渲染扩展记录的**活动 fd**，否则 `ReCreateTun` 会拆掉 TUN）；
- 缺 `tun:` 段的候选 → **204**，运行中 tun 段被静默替换为默认值（`MISSING_TUN_SECTION_ERROR` 的依据；
  主机无 TUN 设备，只证明配置级替换，拆 TUN 本身需真机）；
- 候选里的 secret 变化**不改变**控制器鉴权（原 secret 仍 200，新 secret 401），渲染当前 secret 安全；
- 按路径 reload 不改写持久化文件，候选仍需应用自己提升。

订阅合并的主机证据（2026-12-18 09:03，同一门禁扩展到 `checks=37`）：`test/ohos_subscription_merge_test.cjs`
13/13；真实内核门禁用 `mihomo/tools/subscription-merge-cli.cjs`（与设备同一份 `SubscriptionMerge.ets`）
生成候选 → 渲染后 `PUT /configs` **204**，运行中 tun 段保持（`stack=gvisor / mtu=1400 / fd=42`），
订阅的 2 条规则按序生效、订阅代理 `merge-node` 已加载，而订阅的 `dns.nameserver` 与
`mixed-port: 7890` 未进入候选。

合并后 MITM 注入的主机证据（2026-12-18 09:17，同一门禁第 9 步，`checks=46`）：`mihomo/tools/mitm-routes-cli.cjs`
（与设备同一份 `MitmRoutes.ets`）在**合并后的候选**上注入 1 个 MITM 代理 + 2 条规则（`applied=true`，
`proxies=1 / rules=2`），订阅代理 `merge-node` 与两个占位符保留；渲染后 `PUT /configs` **204**，运行中
4 条规则且 MITM 规则排在订阅规则之前、`MATCH` 仍为末条，`/proxies` 同时含 `MITM` 与 `merge-node`，
tun 段保持 `stack=gvisor / mtu=1400 / fd=42`。这证明 K21 的合并不会让 K22 的捕获静默失效。

订阅更新后恢复 MITM 路由的主机证据（2026-12-18 09:30，同一门禁第 10 步，`checks=62`）：更新前快照
`GET /rules` / `GET /proxies` → 计划 `restore=true`、hosts 按运行顺序为 `mitm-example.com,api.mitm.test`；
同一份快照按「端口无监听」计算则 `hadRoutes=true / restore=false`。随后应用一次不含 MITM 路由的订阅更新
（`PUT /configs` 204，运行中规则回到 2 条、`/proxies` 不再含 `MITM`），用**更新后**的运行状态再算一次计划
得到 `hadRoutes=false / restore=false`（不会凭空复活路由）。最后 `mitm-restore-cli.cjs --mode restore`
以合并后的 main 为输入恢复 → `ok / applied / changed / promoted` 全真，渲染后的候选 `PUT /configs` **204**，
运行中重新是 4 条规则（MITM 规则在前、`MATCH` 末条）、`/proxies` 同时含 `MITM` 与 `merge-node`、
tun 段保持 `stack=gvisor / mtu=1400 / fd=42`；提升后的 main 保留 `__TUN_FD__` / `__SECRET__` 占位符并带上
恢复的规则，`config.previous.yaml` 保存恢复前的 main（不含 MITM 行）。

边界：以上只覆盖主机；设备侧（真机 TUN、热重载后流量不中断、MITM 注入顺序）仍未验证。

## 2026-12-18 连接页断线重连加固（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K27 | 连接页 WebSocket：空闲 `connections: null` 帧抛异常；一次失败触发多重连 | 主机已验证、设备未验 | 两个缺陷由真实内核门禁暴露。①`data/ConnectionsModel.ets` 的 `applyConnectionsFrame` 只判 `raw.connections !== undefined`，而内核 v1.19.35 空闲帧是 `{"downloadTotal":0,"uploadTotal":0,"connections":null,"memory":0}`，`buildConnectionRows(null,…)` 在 `conns.length` 抛 TypeError；且只有 `JSON.parse` 在 `try` 内，异常会逃进 `pages/MihomoConnections.ets` 的 `onFrame` 回调（无 try/catch），空闲时每秒触发一次。修复：帧字段全部声明 `| null`；新增 `numberOr` / `textOr` / `metaOf`（metadata 缺失时回退 `—`）；`applyConnectionsFrame` 变成薄包装（`catch` → `{ ok:false, error:'帧处理失败', frame:null }`），原逻辑移入 `parseFrame`；`connections: null` 视为空快照（`ok:true / rows:[] / isSnapshot:true`），非数组非 null 判 `未知帧结构`；delta 要求 `id` 与 `metadata` 均非 null；`buildConnectionRows` 跳过非对象元素与 `id` 不是非空字符串的元素（无法 DELETE/匹配，不渲染）。②`data/ConnectionsSocket.ets` 旧实现里 `reconnectTimer` 只在重连回调中清零，socket 关闭/出错一次会排多个定时器并并发打开多个 socket（token 错误或内核重启时形成重连风暴）。修复：单飞守卫 `if (this.stopped || this.reconnectTimer >= 0) return;` 加 `generation` 递增（使旧 socket 的迟到回调失效）；退避 1/2/4/8/10/10 s，成功重连后计数归零；`stop()` 取消待定重连，连接中 `stop()` 后 `start()` 从第 1 次开始。证据：`test/ohos_connections_socket_test.cjs` 10/10（变异验证：还原旧行为后 5 个用例失败）；`test/ohos_mihomo_connections_test.cjs` 追加 6 例（两文件合计 27/27）；`mihomo/tools/verify-connections-reconnect-host.cjs` → `CONNECTIONS_RECONNECT_HOST_OK checks=9 port=54853 frames=6 retryGaps=1004/2009/4008 sockets=7` |

主机证据（2026-12-18 09:50，真实内核 v1.19.35）：门禁用 Node 全局 `WebSocket` 垫 `@ohos.net.webSocket`，加载与设备同一份
`ConnectionsSocket.ets` / `ConnectionsModel.ets`，内核以回环 `external-controller` + secret 启动（`tun.enable: false`）。8 项检查：

- 真实帧契约：`downloadTotal` / `uploadTotal` 为 number，`connections` 为 null 或数组；
- 帧节奏约 1000 ms（`?interval=1000`）；
- 每一帧都过 `applyConnectionsFrame`，必须 `ok:true` 且不抛异常（空闲 `connections: null` 帧在内）；
- 经 mixed-port 持有一条代理连接后得到非空快照，行带内核 `id`；
- kill 内核后重试间隔 1004 / 2009 / 4008 ms，任意 500 ms 窗口内最多 1 个 socket，失败的 socket 已关闭；
- 重启内核后恢复收帧；
- `stop()` 之后无重试、无新帧；
- 错误 token 持续重试不崩溃且不产生帧。

边界：主机无 TUN，且不是 ArkTS 运行时——`@ohos.net.webSocket` 的 error/close 事件先后与 `CloseResult` 形状可能不同（单测已覆盖两种顺序、缺失 `CloseResult` 与缺失错误对象）；设备侧未验。

## 2026-12-18 代理组整组测速与延迟客户端预算（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K28 | 延迟测试的客户端预算短于内核超时；缺少整组测速 | 主机已验证、设备未验 | ①`MihomoApi.requestText` 固定 `connectTimeout/readTimeout = 3000`，而 `getProxyDelay` 把内核 `timeout` 设为 5000 —— 3–5 s 才可达的节点在客户端先 abort，页面报“超时/失败”，内核其实测出了延迟。修复：`requestText` 增加可选 `timeoutMs?`，`getProxyDelay` / `getGroupDelay` 传 `timeoutMs + 2000`，其余调用不带参数（保持 3 s 窗口）。②新增整组测速 `MihomoApi.getGroupDelay` → `GET /group/{name}/delay?timeout=&url=`；`ProxyGroupModel` 新增 `applyGroupDelays`（裸 map 折叠进成员 `nodeDelays`；外来键忽略、未知组 no-op、非正数/非数字记为超时、空 map → 全员超时）、`applyGroupNow`、`orderedNodes`（已测成功按数值升序 → 超时 → 未测，后两类保持内核原序）、`nodeDelayText`、`DELAY_TIMEOUT_TEXT`；`MihomoIndex` 每组新增“整组测速”按钮，成员按钮显示 `节点 · 延迟` 并按 `orderedNodes` 排序。证据：`test/ohos_mihomo_proxy_group_test.cjs` 12/12；`test/ohos_mihomo_delay_api_test.cjs` 5/5；真实内核门禁 `mihomo/tools/verify-group-delay-host.cjs` → `GROUP_DELAY_HOST_OK checks=9` |

内核 v1.19.35 的延迟语义（vendored 源码 + 主机门禁实测，未改内核）：

- `/group/{name}/delay` 返回**裸 map**，只含成功成员；缺失成员 = 超时；全员失败 → **504**
  （`adapter/outboundgroup/groupbase.go:237`）；非组/未知组 → **404**（`hub/route/groups.go:53`）；
  `timeout` 缺失或非数字 → **400**。
- Selector 组的 `now` 测速前后不变；URLTest/Fallback 组先 `ForceSet("")` 再测，测完按各成员
  `LastDelayForTestUrl(组自身 url)` 重选最快成员 —— 所以页面测后重读 `/proxies/{group}` 并 `applyGroupNow`。
- URLTest 组**忽略查询 url**（用组配置里的 url）；Selector/Fallback 用查询 url。
- 状态码参数名是 `expected`（非 `expected-status`）；不匹配**不会**把成员踢出 map，只影响 alive 历史
  （`adapter/adapter.go:276`），因此页面不传该参数；空 `expected` 接受任意状态码。
- 单成员 `/proxies/{name}/delay`：`err != nil || delay == 0` → **503**；ctx 到期 → **504**；
  成功 → `{"delay": n}`（`uint16` 毫秒，最小 1）。`type: http` 出站一律 CONNECT。

主机证据（2026-12-18 10:12，真实内核 v1.19.35）：门禁用本地 origin（204）与本地 CONNECT 代理 fixture
（`fast`=direct、`slow`/`slower` 延迟 400/4000 ms、`dead` 指向关闭端口；组 `manual` / `auto` / `alldead`），
加载与设备同一份 `ProxyGroupModel.ets`，内核以回环 `external-controller` + secret 启动
（`tun.enable: false`、`dns.enable: false`）。9 项检查：组答案只含成功成员且值为正整数、缺失成员按超时呈现并
排序、`orderedNodes` 顺序、Selector 保持 `now`、bogus url → 504 且模型全超时、`alldead` → 504、
URLTest 组忽略查询 url、`PUT /proxies/auto {"name":"slow"}` 钉住后组测速回到 `now=fast`（`applyGroupNow` 跟随）、
非组/未知组 404 与缺/错 `timeout` 400、单成员 503（refused）与内核 504（timeout=1000）、
客户端预算 7000 ms 成功而 3000 ms 必 abort。

边界：测速 URL 仍是页面常量 `http://www.gstatic.com/generate_204`（内核要求显式 url，应用没有等价的持久化配置），
该地址不可达的网络里整组显示全超时，页面如实呈现“超时”而不伪造 0；成员级延迟只在本次页面会话内保留
（随 `refresh` 的组快照重建，不落盘）；设备侧（真机点击整组测速、排序观感）未验。

## 2026-12-18 弃用 API 迁移（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K29 | 全局 `router` 与 `getContext` 已弃用 → 均已迁移 | 主机已验证、设备未验（2026-12-18 12:37 更新） | ①`router.pushUrl` / `router.back`（API 18 起弃用）共 8 处调用已改为 `this.getUIContext().getRouter().pushUrl(...)` / `.back()`，并移除四个页面的 `import { router } from '@kit.ArkUI'`（`MihomoIndex` 5、`MihomoMitm` 1、`MihomoModules` 1、`MihomoScripts` 1；`mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 同步）。②`getContext(this)` 7 处已全部改为 `this.getUIContext().getHostContext()`：`MihomoMitm` 的字段初始化改到 `aboutToAppear` 中赋值（可为 `null`），`MihomoIndex` 收敛为 `uiContext()` 辅助方法；每处对 `undefined` 做安全返回或状态提示（不抛未捕获异常）。`mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 同步（`MIHOMO_ENTRY_OK`），`getContext(` 检索为 0；真机页面行为未验 |

主机证据（2026-12-18 10:24）：`build/logs/r84-ci.log` → `CI_EXIT=0`、`blocking: 0`、node `482 pass / 0 fail`、
CTest `69/69`、`MIHOMO_ENTRY_OK`、`MIHOMO_HAP_OK`；ArkTS 警告 190 → 174（`pushUrl` 10 → 0、`back` 6 → 0，
`getContext` 14 不变）。HAP `95,444,149 B / sha256 3A8475D1…`。详见 `TASK-BOOK-STATUS.md` 同名章节。

边界：真机页面跳转（5 个入口 + 3 个返回）与 `getContext` 迁移后的页面行为未验（设备 Offline）。

`getContext` 迁移（2026-12-18 12:37）：主机证据 `build/logs/r96-ci.log` → `CI_EXIT=0`、`blocking: 0`、node `503 pass / 0 fail`、`MIHOMO_HAP_OK`×2、`COMPAT_OK warnings=0`；ArkTS 警告 174 → **160**（`getContext` 14 → 0）。Debug HAP `95,527,437 B / sha256 8F583637243020DACC4AF0FC29BDF940AF09D7B5BD2496F9A0CE81E09BAFCD40`。

## 2026-12-18 P4 方案 A：goja 执行 event / generic（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K30 | 任务书 L159 / L168 要求 ArkWeb 执行 `event` / `cron` / `generic` 并保证 goja 与 ArkWeb 双端一致 | **偏差（已决策）**：单引擎 goja | 用户选择「性能优先 + 鸿蒙系统适配优先」→ 采纳方案 A：不引入 ArkWeb 第二运行时（WebView 启动与契约漂移），`event` / `generic` 接到进程内 goja（语义同 cron：可不调 `$done`、只回 logs + storeUpdates，`$done({response})` 也不改写流量）；#11 改为「单一 goja 引擎契约测试」。方向与代价见 `mihomo/docs/STRUCTURAL-GAPS-RECOMMENDATION-20261218.md` |
| K31 | 模块 `[Script]` 里的任务类声明（`cron` / `event` / `generic`）不会执行 | ✅ 代码 + 主机验证 / 设备待验（2026-12-18 12:35 起） | 已修复：`ModuleScripts.ets` 现在下载所有 `[Script]` 的脚本体（含任务类）；`MitmHooks.ets` 的 `collectModuleAdditions()` 为已启用模块产出 `cron`/`event`/`generic` 声明（本地 `modules/<id>/scripts/script-<i>.js`），`ScriptTaskHost`（VPN 扩展进程）与 `MihomoScripts.mergedDeclarations()`（脚本页手动试跑）都把手动声明与模块任务类声明合并后使用；K32 起自动调度不再依赖脚本页挂载。限制：未下载 / 模块停用或删除则声明不出现；导入时仍给提示性 warning。主机 Node 测试覆盖 `collectModuleAdditions` 与 `moduleScriptDeclaration` |
| K32 | `event` 的触发范围（`vpn-start` / `vpn-stop` / `network-change`） | ✅ 代码 + 主机验证 / 设备待验（2026-12-18 12:46 更新） | 已修复：调度迁入 VPN 扩展进程常驻宿主 `mihomo/app/ets/script/ScriptTaskHost.ets`（`MihomoVpnAbility.onCreate` 在 startSession 成功后启动、`onDestroy` 停止）。隧道运行期间：cron 由 `CronScheduler` 自动触发；`vpn-start` / `vpn-stop` 由宿主自身触发（页面不再经 `AppStorage` 触发）；`network-change` 用 `connection.createNetConnection()` 的 `netAvailable` / `netCapabilitiesChange` / `netLost`，负载 `detail=netAvailable:<id>` 等；需 `ohos.permission.GET_NETWORK_INFO`（用户 2026-12-18 批准，见 `ohos/entry/src/main/module.json5` 与 `tool/api26_adaptation_check.py` 白名单）。规则 = 脚本页声明 + 启用模块的任务类声明（`mergeTaskDeclarations`）；`generic` 仍只在脚本页按钮手动执行。页面不再创建 `CronScheduler`，也不注册网络监听。边界：宿主在隧道启动时读取一次声明 → 改声明或启停模块脚本后需重启隧道才生效；`vpn-stop` 在 onDestroy 里尽力触发（异步读 preferences，进程立即退出时可能来不及）；真机扩展进程内的定时器/NetConnection 尚未实测。主机测试 `test/ohos_mihomo_script_host_test.cjs` 6/6，CI r98 |

主机证据（2026-12-18 10:36 / 10:54）：`go test ./script/...` → `ok mihomo-hmos/core/bridge/script`
（新增 6 项 event/generic 用例全过）；node 单测（脚本声明 / 执行 / 模块解析）33 pass；
全量 CI `build/logs/r88-ci.log` → `CI_EXIT=0`、`blocking: 0`、node `489 pass / 0 fail`、
`MIHOMO_ENTRY_OK`、`MIHOMO_HAP_OK`（HAP `95,472,410 B / sha256 F3F23A44BA783C15AC9D17660BF7A4E74067BAF07EFBC7BDFAE7B1715CF6D1B5`，
见 `TASK-BOOK-STATUS.md` 10:54 章节）；撤销权限前的 r86 失败记录保留在 `build/logs/r86-ci.log`。

边界：设备 `5MT0226331013880` 仍 Offline，`event` / `generic` 真机触发未验；模块 `[DNS]`
配置级合并（方案 A 第二批）与 rule 钩子（维持 K24 配置级）仍未实现。

## 2026-12-18 11:15 模块 `[DNS]` 配置级合并（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K33 | 模块 `[DNS]` 段不生效（#8 rule/dns 钩子后半） | ✅ 主机（配置级合并）/ 设备待验 | 用户决策方案 A（不改内核）：`mihomo/app/ets/data/ModuleDns.ets` 新增，把模块 `[DNS]` 段合并进 config `dns:`（只追加 config 尚无的键，已有键保留并计入 `dnsSkipped`；条目行尾带 `# module-dns:<moduleId>`；`stripModuleDns` 先整行剥离所有带标记的行再注入，幂等）。`ModulePackage.ets` 的 `KNOWN_SECTIONS` 加 `DNS`（支持列表与子行键如 `nameserver-policy`，顶层键 `^[A-Za-z0-9_-]+$`）；`ModuleRuleApply.ets` 在同一候选文本里同时做 Rule + DNS 合并、同一 `PUT /configs`、失败一起回滚，结果带 `dnsAdded / dnsSkipped / dnsRemoved`；`ModuleStore.ets` 模块头末尾追加第 14 列 `counts.dns`（旧 13 列头仍按 dns=0 读，其余字段不变）；VPN 扩展启动与模块页/首页启停热应用都走 `applyModuleRules`。**边界**：配置级合并（DNS 解析由内核 v1.19.35 负责），不做按查询改写；模块不能覆盖订阅已有的 `dns` 键 |

主机证据（2026-12-18 11:14）：`node --test test/ohos_module_dns_test.cjs` 9/9（新增 `[DNS]` 解析/合并/剥离/冲突跳过/内联拒绝/缺块拒绝/apply 回滚/旧模块头兼容）；`ohos_module_package_test.cjs` 11/11；`ohos_module_rule_sync_test.cjs` 15/15；`mihomo/tools/verify-module-rules-host.ps1` → `MODULE_RULES_HOST_OK checks=49 controller=19096`：
新增 `mihomo/tools/dns-stub.cjs` 本地 UDP DNS stub（15353→10.0.0.1 基线 `nameserver`，15354→10.0.0.2），模块
`nameserver-policy: "module-dns.test": 127.0.0.1:15354` 合并后内核 `/dns/query` 对 `module-dns.test` 必须回
10.0.0.2 且不含 10.0.0.1；strip 后必须回 10.0.0.1 且不含 10.0.0.2。**`GET /configs` 在 v1.19.35 不含 `dns` 字段**
（只返回 general，`hub/route/configs.go:134`），所以不能再用 `/configs` 断言 DNS。调试记录：带 `fallback` 的候选因
默认 `fallback-filter.geoip: true` 会去下载 `geoip.metadb`（网络不通 → `PUT /configs` 400 `load GeoIP dns fallback filter error, can't download MMDB`），门禁基线显式 `fallback-filter: { geoip: false }`（未改内核）。`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；全量 CI 记录见 `TASK-BOOK-STATUS.md` 11:15 节。

边界：设备 `5MT0226331013880` Offline，模块 `[DNS]` 的真机生效未验；rule/dns 仍不是内核生命周期钩子（#8 按方案 A 记为配置级合并偏差）。

## 2026-12-18 12:26 上游 TLS 证书校验（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K34 | 被解密流量的源站侧 TLS 曾 `InsecureSkipVerify: true`（`mihomo/mitm/proxy.go`） | ✅ 主机 / 设备待验 | 源站 `tls.Config` 改为 `RootCAs: p.roots` + `ServerName: originHost`。`Config.UpstreamCAPaths`（JSON `upstreamCaPaths`）在 Go 系统池之上追加 PEM/DER 文件或目录（目录里的非证书文件跳过）。HarmonyOS 侧 `MitmApi.upstreamTrustPaths()` 用 `certificateManager.getCertificateStorePath({certType: CA_CERT_SYSTEM})` 取系统 CA 目录，`buildConfig()` 自动带上；取不到时列表为空（故障关闭：握手报 x509 错误，回 502 且记录 `error`）。`main_windows.go` 新增 `-upstream-ca`。 |
| K34b | 被解密流量直连源站、只支持 HTTP/1.1、白名单需重启、导出只在私有目录 | 主机已验证、设备未验 | 2026-12-19 T3.1/T3.2/T3.3/T3.6：可选上游链 `http/https/socks5`（默认直连、失败 502 不静默直连、防环）；ALPN h2 + h1（`net/http` 标准库，QUIC/HTTP3 仍不解密）；allow-list 文件 500 ms 轮询 + 内核路由原子替换/回滚；导出后调系统分享面板（失败回退私有目录）。详见 `MITM-PLAN.md` §19–§24，`KNOWN-ISSUES` 2026-12-19 节。 |

主机证据（2026-12-18 12:26）：`go test ./...` 14/14（新增 `TestOriginCertificateIsVerified`：未受信源站必须 502 + x509、源站响应不外泄；`TestUpstreamTrustDirectoryAddsAnchors`：目录内 PEM 生效；`TestStartRejectsMissingOrEmptyTrustPath`：缺失路径/空目录启动报错）；node `ohos_mihomo_mitm_export_test.cjs` 6/6（`buildConfig` 带系统 CA 路径；CA API 抛错时回退空列表）；`verify-mitm-host.ps1` 导出 Windows 根证书 PEM 经 `-upstream-ca` 传入后 `MITM_HOST_OK records=4 bodies=4`；`verify-kernel-mitm-host.ps1` 把自签源站证书写到 `chain-origin-ca.pem` 经 `-upstream-ca` 信任后 `KERNEL_MITM_HOST_OK records=1 intercepted=1`。本机 `x509.SystemCertPool()` 返回 0 个根且 err=nil，故主机脚本显式导出根证书；空根池不再阻止启动（在握手阶段失败并留记录）。

边界：设备 `5MT0226331013880` Offline，HarmonyOS 系统 CA 目录的实际文件名/格式未验；若 Go 侧读不到任何证书，被拦截 HTTPS 全部 502（fail-closed）。

## 2026-12-18 14:25 ArkTS 警告收敛（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K35 | ArkTS 构建报告 160 行警告（SDK `@throws` 124 行、syscap 16 行、2in1 等） | ✅ 主机已收敛至 4 行 / 2 条（仅 NAPI 提示） | ①124 行 SDK `@throws` 触发：12 个 ArkTS 文件（`SecretStore`、`RawConfig`、`StartupMetrics`、`ConfigFiles`、`ModuleFiles`、`ModuleScripts`、`MitmApi`、`MitmRoutes`、`MitmHooks`、`MihomoPanel`、`OhosDocuments`、`ScriptEngine`，均在 `ohos/entry/src/main/ets/mihomo` 与 `mihomo/app/ets` 镜像）对 SDK 调用包 `try/catch` 后原样抛出或转状态。②16 行 syscap：`OhosServices.ets` 的 ScanBarcode / SystemShare 调用加 `if (canIUse('SystemCapability.…'))` 守卫（不支持时返回失败/空）；`ScriptEngine.sha256` 与 `MihomoController.generateSecret` 加 `@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })`（来自 `@kit.BasicServicesKit`）。③2 行 2in1：`NativeSystemBars.sync()` 加同一注解（SDK 文档说明该 API 在 2-in-1 上不生效、no-op，调用仍在 try/catch 内）。测试桩 `test/support/ohos_runtime.cjs` 与 `test/support/native_runtime.cjs` 补 `@kit.BasicServicesKit`；`docs/ohos-api-compatibility.md` 同步说明。**剩余 4 行 = 2 条互异 NAPI 未校验提示**（`libaquascope_core.so`、`libmihomo_mitm_napi.so`：“Currently module for '…' is not verified… enabled in later SDK version”），属工具链提示，无代码手段可消除 |

主机证据（2026-12-18 14:25）：`build/logs/r105-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 76.90s`、node `510 pass / 0 fail`、CTest `69/69`、`MIHOMO_HAP_OK`×2、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；`ArkTS:WARN File` 4 行（2 唯一）。Debug HAP `95,547,635 B / sha256 29D2C35582E47A5D5B35B1D89D925B0DCB04309559EDCD12A269F99D60F8312E`，Release `89,323,685 B / sha256 34BE076B19B08B190BFCAAD9C64B76E99CA2BA8E479FE26E8C0253C09A482E3E`（均未安装）。过程：r100 160→36；r101 36→16；r103 16→6；r104 因 `native_runtime.cjs` 桩缺 `@kit.BasicServicesKit` 有 12 个 native document 测试失败（补桩后修复）；r105 6→4。

边界：以上仅主机编译/单测证据，未安装到设备；设备 `5MT0226331013880` 仍 Offline。

## 2026-12-18 16:00 模块 `[Host]` 按查询应答（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K36 | 模块 `[Host]` 段不生效；#8 rule/dns 钩子没有真正的按查询应答 | ✅ 主机 / 设备待验 | 不补内核：v1.19.35 的 `dns/middleware.go` 在缓存/上游之前先查 `resolver.DefaultHosts`（`withHosts`），配置 `hosts:` 即可对单个域名按查询返回指定地址。新增 `mihomo/app/ets/data/ModuleHosts.ets`（缺失 `hosts:` 时创建；条目以 `domain: # module-hosts:<id>` + 缩进列表写出，支持多值；`stripModuleHosts` 连同子行整条剥离，幂等；用户已有的同名映射永不覆盖并计入 `hostsSkipped`）；`ModulePackage.ets` 解析 `[Host]`（拒绝 `server:` / `policy:` 路由语法，通配 `*.` 键加引号）；`ModuleRuleApply.ets` 在同一候选里依次做 Rule → DNS → Host，同一 `PUT /configs`，失败一起回滚；`ModuleStore.ets` 模块头第 15 列存 `counts.hosts`（旧 14 列头按 0 读）。**边界**：只做域名→地址/域名的映射，不能按查询内容编程；模块不能覆盖用户/订阅已有的 `hosts` 键；内核 `withHosts` 只处理 A/AAAA/CNAME。|

主机证据（2026-12-18 16:00）：`MihomoModules.ets` 页面提示同步为 `[Rule]`/`[DNS]`/`[Host]`；`node --test test/ohos_module_hosts_test.cjs` 6/6（解析计数/列表注入/用户映射保护/幂等/缺块创建/内联与制表符拒绝/apply 回滚/旧模块头兼容），`ohos_module_package_test.cjs` 11/11、`ohos_module_dns_test.cjs` 9/9、`ohos_module_rule_sync_test.cjs` 15/15（合计 54/54）。`mihomo/tools/verify-module-rules-host.ps1` → `MODULE_RULES_HOST_OK checks=65`：基线 `hosts: pinned.module.test: 203.0.113.9` 在模块合并前后都回答 203.0.113.9；模块 `probe.module.test` / 多值 `multi.module.test` 合并后由内核直接回答 198.51.100.77 / 两个地址，剥离后回到 stub 的 10.0.0.1；`/rules` 与 `[DNS]` 的既有断言全部保持。**接口限制**：`GET /dns/query` 走 `resolver.DefaultResolver`，绕过 DNS listener 的 `withHosts` 中间件（`hub/route/dns.go:42`），所以 Host 断言必须走真实 UDP：新增 `mihomo/tools/dns-query.cjs` 客户端，门禁基线加 `dns.listen: 127.0.0.1:15356`。`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；全量 CI 记录见 `TASK-BOOK-STATUS.md` 16:00 节。

边界：设备 `5MT0226331013880` Offline，模块 `[Host]` 真机生效与 `dns.listen` 在扩展进程中的端口占用未验；#8 仍是配置级合并（K2 的内核 rule 生命周期钩子未做）。

## 2026-12-18 16:55 ArkWeb 页面内第二运行时（仅前台，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K37 | 任务书原本要求 App 侧用 ArkWeb 执行 `event`/`cron`/`generic`，并要求 goja 与 ArkWeb 结果一致；此前只有 goja | ⚠️ 主机实现 / 设备未验（#6/#11 由 ❌ 降为 ⚠️） | 按用户选择实现「页面内 ArkWeb 运行时」：`mihomo/app/ets/script/ScriptWeb.ets`（镜像 `ohos/entry/src/main/ets/mihomo/script/ScriptWeb.ets`）负责注入与结果整形，`ohos/entry/src/main/resources/rawfile/web_runtime.html` 用追加 `<script>` 元素（每次包 IIFE）执行脚本，**不使用 eval / Function 构造器 / 动态 import**；`MihomoScripts.ets` 新增 `Web` 1×1 宿主 + `javaScriptProxy` 桥（`seed/read/write/http/notify/log/done/error`）与「在 ArkWeb 试跑 generic」入口。`$httpClient` 仍只放行 `http://127.0.0.1:<external-controller>`（页面侧二次校验 + Bearer secret），只读 `get/post/put/delete/head/patch`，PATCH 显式拒绝。 |

**边界与未验点**：

- **仅前台**：`Web` 组件只在 UIAbility 页面存在；VPN 扩展进程没有 UI，后台 `cron`/`event` 继续走 `ScriptTaskHost` 的 goja。页面关闭即停止，`cron` 不因页面打开而改由 ArkWeb 调度。
- **设备未验**：`5MT0226331013880` Offline；`javaScriptProxy` 在真实设备 WebView 的同步回调、`onPageEnd` 时序、HAP 内 `$rawfile('web_runtime.html')` 加载均未在真机确认。
- **语义差异**：ArkWeb 用 `<script>` 元素 + IIFE 执行，goja 用独立 VM；顶层 `const`/`let` 在 IIFE 内不冲突，但 `this`、异常对象、Promise 时序、`return` 语义未逐项对比（#11 仍为 ⚠️）。
- **超时兜底**：15 s 未 `$done` 时页面以空对象完成并记录错误；同步死循环无法被 JS 定时器中断，只能由用户离开页面/系统回收处理（goja 侧有指令数/时间限制，ArkWeb 无等价机制）。
- 主机测试：`node --test test/ohos_script_web_runtime_test.cjs` 7/7（注入转义、resolve 转义、HTTP payload、outcome 形状、桥转发/token、空端口 inert、rawfile 静态契约含禁用 `eval`/`Function` 断言）。
- 主机门禁记录见 `TASK-BOOK-STATUS.md` 16:55 节（CI r118）。

## 2026-12-18 18:23 真机回归：bundle 名与“页面无入口”两个发现

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K38 | `mihomo/pages/*` 六个页面在 `main_pages.json` 注册，但**没有任何 UI 入口**（死路由） | ✅ 已接入原生 UI 并真机验收（2026-12-18 19:37，见下节） | 18:53 确认时全仓检索 `mihomo/pages/`：只有 `MihomoIndex.ets:637-649` 的 5 个 `pushUrl` 指向 `MihomoPanel` / `MihomoConnections` / `MihomoMitm` / `MihomoScripts` / `MihomoModules`；而 `MihomoIndex` 自身没有任何 `pushUrl` 指向它，`nativeui/**` 中 `mihomo` 检索结果为 0，`module.json5` 只有 `EntryAbility` 一个可启动入口。19:1x 已按用户决定接入原生 UI（见下节），五个业务页与入口在 Debug r125 真机可达。 |
| K39 | VPN 运行期间 `file_api` 每 ~120 ms 报 `[prop_n_exporter.cpp:632->ReadExec] Failed to read file for -11` | ✅ 已定位（2026-12-18 20:09；旧抓包栈非阻塞 TUN fd 的 EAGAIN，非文件路径读取，属日志噪音/无效唤醒） | 根因：旧 native 抓包栈 `ohos/entry/src/main/ets/vpn/VpnTunnel.ets:282-311` `readLoop()` 对非阻塞 TUN fd 调 `fs.read`（`:288`），空闲时每次 EAGAIN（13900010 / `-11`）都由 SDK `file_api` 打一条 `ReadExec` 错误日志；catch 里 `:298-302` 调 `eagainDelayMs()`（`:273-280`：5→10→20→40→80→**120 ms 封顶**，常量 `:36-37`）退避重试，因此日志稳定在约每 121–145 ms（≈8 次/s）一条。**不是** `readText/exists` 读文件，也与 mihomo 内核/控制器无关（mihomo VPN 真机空闲 20 s 实测 0 条；旧抓包空闲 20 s 233 条）。详见末节「2026-12-18 20:09 K39 已定位」。 |

**真机回归环境**：设备 `5MT0226331013880`（SGT-AL10，API 26，1320×2848），Debug HAP r118 安装后 `run-all`
**11/11 pass**，证据目录 `mihomo/build/device-evidence/20261218-182315-run-all`（`manual=false`，`preflight`…`mcp-device` 全 pass，
运行命令 `-BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20`）。VPN 启停与 TUN 抓包在真机正常（首页出现真实请求记录，
例如 `vectorsdk.map.qq.com` 200）。

## 2026-12-18 19:37 K38 真机入口验收；面板桥接与滚动两个真机缺陷已修

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K38 | `mihomo/pages/*` 无 UI 入口（死路由） | ✅ 原生 UI 接入，真机 5 入口 + 3 返回通过 | 用户选择「接入原生 UI」：`ohos/entry/src/main/ets/nativeui/NativeFeatureHub.ets` 新增 `mihomoEntry()` 行（`@Builder`，显示 `native_mihomo_title` / `native_mihomo_hint` 与 chevron），在设置视图默认渲染（`showMihomo()` 使搜索 `mihomo/内核/高级面板/…` 也能命中），点击调 `openMihomo()` → `this.getUIContext().getRouter().pushUrl({ url: 'mihomo/pages/MihomoIndex' }).catch(...)`。入口标签由 base/zh_CN/en_US 三份 `element/string.json` 的 `native_mihomo_title`（"Mihomo kernel"）/`native_mihomo_hint` 提供；ArkTS 侧用 `$r('app.string.native_mihomo_title')`。`MihomoIndex` 内 5 个按钮改用 `Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } })` 排布。真机验证（Debug r125，`uinput` + `uitest dumpLayout`）：设置页 mihomo 行 (700,865) → hub；高级面板 → 系统 Back 回 hub；实时连接（标题「mihomo 实时连接」，0 条连接）→ 系统 Back 回 hub；MITM 状态（标题「MITM 抓包（L3）」，代理未运行）→ 点「返回」(652,218) 回 hub；脚本（标题「mihomo 脚本（声明、调度与执行）」，引擎已安装）→ 点「返回」(1136,218) 回 hub；插件包（标题「插件包（Surge module）」，已载入 0 个模块）→ 点「返回」(148,238) 回 hub。 |
| K39 | VPN 运行期间 `file_api` 每 ~120 ms 报 `ReadExec Failed to read file for -11` | 当时未定位（✅ 20:09 已定位，见末节） | 18:43 观测，19:37 的 UI 验收未涉及 VPN 运行；20:09 真机 A/B 定位为旧 `VpnTunnel` 非阻塞 TUN fd 的 EAGAIN 退避空读（mihomo VPN 0 条）。 |
| K40 | 网页面板桥接在真机从未生效：`MihomoPanel.aboutToAppear()` 在 controller 绑定前调 `registerJavaScriptProxy` | ✅ 已修复并真机验证（Debug r125） | 18:5x 首次在真机打开高级面板，点「发送」显示「响应 失败 / mihomoBridge 未注入：请从应用内打开本页」。根因：SDK 要求在 `onControllerAttached`/页面加载后再注册，`aboutToAppear` 时 controller 尚未绑定（调用异常被 try/catch 吞掉，`onPageEnd` 又把错误文案覆盖为「面板已就绪」）。修复（`ohos/entry/src/main/ets/mihomo/pages/MihomoPanel.ets` 与 `mihomo/app/ets/pages/MihomoPanel.ets` 镜像）：`Web(...)` 改为声明式 `.javaScriptProxy({ object: this.bridge, name: 'mihomoBridge', methodList: ['request'], controller: this.controller })`；`onPageEnd` 调新增的 `verifyBridge()`，在页面内执行 `typeof window.mihomoBridge === "object" && typeof window.mihomoBridge.request === "function"`，成功才显示「面板已就绪：请求经本机控制器执行」。真机：打开即显示就绪；点「发送」→「响应 HTTP 200」并显示真实 `/configs` JSON（`mixed-port: 7890` 等）。 |
| K41 | `MihomoIndex` 超出屏幕但无 `Scroll`，规则/DNS 区在真机不可达 | ✅ 已修复并真机验证（Debug r125） | 入口接上后 hub 只能看到前几节，`uinput` 滑动无效（布局无下半页节点）。修复：`build()` 外层包 `Scroll() { Column({ space: 12 }) { …原内容… } }`，`.scrollBar(BarState.Auto).edgeEffect(EdgeEffect.Spring)`；同步镜像。真机滑动后出现「读取代理组 / 读取规则 / 读取 DNS」等节点，点「读取规则」显示「显示前 1 / 1 条规则」与 `#0 Match DIRECT` 开关。 |

**主机证据**：`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；`build/logs/r124-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 87.14s`；`build/logs/r125-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 86.39s`（真机安装并验收的版本）。之后在 `test/ohos_mihomo_panel_assets_test.cjs` 追加 2 条静态回归断言（面板必须声明式 `.javaScriptProxy` + `onPageEnd` 校验、不得用 `registerJavaScriptProxy`；hub `build()` 必须包 `Scroll`），`node --test` 5/5；`build/logs/r126-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 86.54s`、node **534 pass / 0 fail**、CTest 69/69、`COMPAT_OK`。HAP 哈希：r125 Debug `109,336,355 B / 9DDFCEE7C16148F6036351C713C59CC16DE45868039A095A0AC6C3BF23E6204A`（已安装真机）、Release `103,023,345 B / 10322EFE3EF8FA67C6A85FABBCA42D1693E1D02489AFEB3BE1DA54B2A2006E44`；r126（仅多测试文件、HAP 重建哈希变化，未安装）Debug `109,336,352 B / C1797BE8B0B134D2AADB6274D9C3A619FEC33BA04F15811A0982919A9333322F`、Release `103,023,392 B / 35CD634B4E3A9AF68D25132B9BE7D3B29F2C489C1685F14D8222FED97AD67C8F`。真机截图在 `build/tmp/`（`q1`/`q2` 修复前，`r2`–`r10` 修复后 5 入口/3 返回，`t1`–`t5` 滚动与面板复验）。

## 2026-12-18 19:50 用户指令：删除「高级面板」

- 用户指令「删除高级面板」→ 已整功能删除：`MihomoPanel.ets`、`PanelBridge.ets`（含 `mihomo/app/ets` 与 `ohos/.../mihomo` 两处镜像）、`ohos/entry/src/main/resources/rawfile/mihomo_panel/`（index.html/panel.css/panel.js）、`main_pages.json` 的 `mihomo/pages/MihomoPanel` 路由、`MihomoIndex` 的「高级面板」按钮、`MihomoApi.getText/patchBody`、`NativeFeatureHub` 搜索词里的 `高级面板/panel`、三语言 `native_mihomo_hint` 的「高级面板 / Advanced panel」文案、`test/ohos_mihomo_panel_bridge_test.cjs` 与 `test/ohos_mihomo_panel_assets_test.cjs`。
- 保留：K41 的 hub `Scroll` 与其余 4 个业务入口（实时连接 / MITM 状态 / 脚本 / 插件包）；`ScriptWeb`/`web_runtime.html`（K37 页面内 ArkWeb 脚本运行时）是另一功能，未动。
- 回归：新增 `test/ohos_mihomo_hub_page_test.cjs` 3/3；`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；`build/logs/r127-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 92.75s`、node 527/527、CTest 69/69；r127 Debug HAP `109,302,495 B / 7D638E6172446FBC2F95873D1B197968DDA9383C17CA185B50CE20B6364DA864`、Release `103,014,789 B / 5E9C67A1BC26729D3F84CE9FD343931D63A87ADBDB5D09EFA23F689AF1BCA57E`。
- 真机（Debug r127，设备 `5MT0226331013880`）：hub 4 个业务按钮无高级面板；实时连接、插件包可打开并经系统 Back 回 hub；上滑仍见读取代理组/读取规则/读取 DNS/保存 DNS（`build/tmp/hub-r127.jpeg`）。
- 以上 19:37 节的 5 入口、K40 面板桥接、`ohos_mihomo_panel_assets_test.cjs` 的 2 条面板断言均为删除前的历史记录：桥接代码已删除；K41 Scroll 保留。

## 2026-12-18 20:09 K39 已定位：旧 VpnTunnel 非阻塞 TUN fd 空读（EAGAIN），非文件读取

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K39 | VPN 运行期间 `file_api` 每 ~120 ms 报 `[prop_n_exporter.cpp:632->ReadExec] Failed to read file for -11` | ✅ 已定位（2026-12-18 20:09；日志噪音 + 空转唤醒，无功能失败证据） | 根因：旧 native 抓包栈 `ohos/entry/src/main/ets/vpn/VpnTunnel.ets` 的 `readLoop()`（`:282-311`）在 `fs.read(this.tunFd, buffer)`（`:288`）收到 `BusinessError 13900010`（EAGAIN）后调 `eagainDelayMs(eagain)`（`:273-280`）：5→10→20→40→80→**120 ms 封顶**（常量 `:36-37` `EAGAIN_FIRST_DELAY_MS=5` / `EAGAIN_MAX_DELAY_MS=120`），`catch` 的 `:298-302` 仅在 `err.code === 13900010` 时退避后 `continue`。空闲 TUN fd 读不到包即 EAGAIN，SDK 的 `file_api` 每次给 `ReadExec` 打一条 `Failed to read file for -11`，稳定空读时约每 121–145 ms（≈8 次/s）一条。该错误是 NDK fd 读取日志（`-11` 即 `errno EAGAIN`），不是任何 ArkTS 文件 API/路径读取。 |

- 触发入口（旧抓包栈 ≠ mihomo VPN）：主界面「观澜 / 抓包」底部按钮 `ohos/entry/src/main/ets/nativeui/NativeCaptureHome.ets:362-367` → `NativeUiStore.perform('setCapture', …)` → `nativeui/NativeUiStore.ets:607-615` `platform.startCapture(native.vpn)` → `entryability/EntryAbility.ets:422` `startCapture → owner.startVpn`（`:210-291`），`buildVpnWant`（`:396-399`）的 `abilityName: 'VpnTunnelAbility'` → `vpn/VpnTunnelAbility.ets:22-35` `new VpnTunnel(...).start()`。mihomo VPN 走 `requestMihomo → MihomoVpnAbility`（`mihomo/core/MihomoSession.ets:10-38`），不经过 `VpnTunnel`。`OPEN-ITEMS-20261218.md` §1 已注明旧 `VpnTunnel.ets` 不是 mihomo VPN 路径。
- 真机 A/B（设备 `5MT0226331013880`，Debug r127，2026-12-18 20:04–20:08）：
  - mihomo VPN（`mihomoDev start`，日志 `mihomo-p0 kernel ready in 51 ms`；截图 `build/tmp/k39-capture.jpeg` 为停止后的抓包页）空闲 20 s：`hilog -x | Select-String 'ReadExec|Failed to read file'` → **0 条**。
  - 旧抓包（点「开始抓包」，截图 `build/tmp/k39-capture-running.jpeg` 显示「运行中」并有真实 CONNECT 200 请求）后空闲 20 s：**233 条** `ReadExec … Failed to read file for -11`（PID 28764 / TID 29212；脱敏筛选行 `build/tmp/k39-legacy-read-exec.txt`）。相邻行连点间隔（≤500 ms）n=43：min 121 / max 145 / avg 125 ms。点「停止抓包」后最后一条为 `12-18 20:07:47.682`，6 s 内无新增。
- 复现脚本 `build/tmp/k39-repro.ps1`（dot-source `mihomo/tools/device/lib.ps1`，`Start-MihomoDebug` + `hilog -x` 过滤并对 `secret=…` 脱敏）。
- 边界与可选方向（本轮只定位，**未改代码**）：ArkTS 侧没有可等待 fd 可读的 API（`@ohos.file.fs.d.ts` 无 poll/select/epoll；`@ohos.net.vpnExtension.d.ts` 的 `VpnConnection` 只有 `create(config)`），`VpnTunnel.readLoop()` 只能在 EAGAIN 后定时重试。可选方向：① 接受现状（仅日志噪音/≈8 次/s 空转唤醒）；② 调大 120 ms 上限（降日志频次但增首包时延）；③ 在 native 侧加 fd 可读等待（如 NAPI `poll`，需新增桥并重建验证）；④ 弃用旧抓包栈。均待用户决定。

## 2026-12-18 20:41 用户决定弃用旧抓包栈（K39 关闭：根因代码已删除）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K39 | VPN 运行期间 `file_api` 每 ~120 ms 报 `[prop_n_exporter.cpp:632->ReadExec] Failed to read file for -11` | ✅ 已修复（2026-12-18 20:41；用户选择「弃用旧抓包栈 使用新的」，旧栈代码/路由/扩展已删除） | 旧 `VpnTunnel.readLoop()` 的 EAGAIN 空读噪音随旧栈整体删除；上节 20:09 的路径引用均为删除前历史证据，指向的文件已不存在。 |

- 用户指令（20:25 前后）：「弃用旧抓包栈 使用新的」→ 已彻底删除旧 native 抓包栈：
  - 删除 `ohos/entry/src/main/ets/vpn/` 整个目录（7 个文件，含 `VpnTunnel.ets` / `VpnTunnelAbility.ets` / `VpnAuthorization.ets` / `VpnState.ets` / `VpnPacket.ets`）；`module.json5` 的 `extensionAbilities` 删除 `VpnTunnelAbility`，只保留 `MihomoVpnAbility`（`exported: false`）。
  - 删除旧主界面抓包页 `ohos/entry/src/main/ets/nativeui/NativeCaptureHome.ets`；`NativeWorkspace.ets` 的「抓包」tab 与高级覆盖层（`capture|records|requestActions`）改为渲染新的 `MihomoCaptureHome`（`import { MihomoCaptureHome } from '../mihomo/pages/MihomoCaptureHome'`，高级层传 `{ secondary: true }`）。
  - `entryability/EntryAbility.ets`：删除旧 `startVpn/stopVpn/restartVpn/buildVpnWant/buildVpnParamsJson/persistVpnParams/isVpnRunning/VpnStateStore` 定时器与监听；`EntryNativePorts.startCapture/stopCapture` 改为 `await requestMihomo(this.owner.context, true/false)`，`running()` 返回 `mihomoRequested()`；`mcpBackground*` 与 `onDestroy` 清理保留（`runtime.beginQuiesce() → runtime.disposed() → NativeUiStore.stop()`）。
  - 新增 `mihomo/pages/MihomoCaptureHome.ets`（358 行，含 `mihomo/app/ets/pages/MihomoCaptureHome.ets` 镜像）：用 `MihomoApi(CONTROLLER_ENDPOINT_PORT, secret).getVersion()` 探测内核（3 s `setInterval` 轮询 + 启动时 60×500 ms 等待），启动/停止走 `requestMihomo(ctx, true/false)`（启动前按 K22 先释放页面内 MITM 监听），连接表来自 `ConnectionsSocket` 的 `/connections` WS（`ConnectionsModel.applyConnectionsFrame`，最多 200 行），支持暂停/继续、搜索过滤、关闭单条连接、导出 CSV（`writeConnectionsCsv`、`redactConnection` 脱敏）；「打开控制台」跳 `mihomo/pages/MihomoIndex`。`mihomo/core/MihomoSession.ets` 新增 `mihomoRequested()` 与 API 11+ 能力探测 `extensionAvailable()`（`typeof vpnExtension.startVpnExtensionAbility === 'function' && typeof vpnExtension.stopVpnExtensionAbility === 'function'`，缺失抛 `vpn_extension_unavailable`）。
  - 测试：删除 9 个只测旧 VPN 栈的 node 测试文件（`ohos_bypass_test.cjs`、`ohos_native_transport_test.cjs`、`ohos_native_vpn_chain_test.cjs`、`ohos_vpn_authorization_lifecycle_test.cjs`、`ohos_vpn_authorization_test.cjs`、`ohos_vpn_ipc_test.cjs`、`ohos_vpn_regression_test.cjs`、`ohos_vpn_test.cjs`、`ohos_vpn_tunnel_start_test.cjs`，共 75 条）；`test/support/ohos_runtime.cjs` 移除旧 `VpnTunnel/VpnState/VpnPacket` 夹具装配；`ohos_native_ui_labels_test.cjs` 删除 `NativeCaptureHome.ets` 断言；`test/ohos_native_build_test.py` 的 HAP 符号列表改为 `MihomoCaptureHome` / `MihomoIndex`。`tool/api26_adaptation_check.py` 的探针项改为 `mihomo/core/MihomoSession.ets`（VPN extension start，API 11），self-test 9/9；`tool/check_mihomo_entry.py` 改为断言 `VpnTunnelAbility` 不存在并检查 HAP 含 `MihomoCaptureHome`。
- 主机验证：`build/logs/r128-ci.log` 在 API 20 兼容构建失败（`MihomoCaptureHome` 里 `ctx` 用 `common.Context` 传给 `requestMihomo(UIAbilityContext)`）；改为 `common.UIAbilityContext` 后 `r129-ci.log` 又在 `test/ohos_native_build_test.py` 失败（旧 `NativeCaptureHome` 已不被引用、不在 `modules.abc`），删除该死文件并同步断言后 **`r130-ci.log` 全绿**：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 54.35s`、node **450 pass / 0 fail**、CTest **69/69**、`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`；Debug HAP `108,941,076 B / 42AA37DBEDE012AB36C64EBE05138631DEC1961C5A7C73EDB6B09CFD378BD1A7`，Release HAP `102,881,502 B / 6E589D1E68DFFE7F821F416FB6303FCC8ECAC576D52B3D36F05DEE8836E3975E`。
- 未验证/边界：本轮结束前 `hdc list targets` 为 `[Empty]`（设备 5MT0226331013880 离线），新 `MihomoCaptureHome` 的启动/停止 VPN、连接列表、导出等**尚无真机证据**；上节 r127 真机记录（旧抓包页/旧栈）为历史。native-backend 的 P0 核心与 `NativeUiStore.perform('setCapture')` 等旧桥接代码按 AGENTS.md 契约保留，未删除。
## 2026-12-18 21:1x Loon 式五栏重构（K42：真机未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K42 | 五栏外壳与四个新页面（`MihomoDashboard` / `MihomoPolicy` / `MihomoRequests` / `MihomoConfigHome`）没有真机证据 | ⚠️ 主机 CI r132 通过；设备未验 | 本轮 `hdc list targets` 为 `[Empty]`（设备 `5MT0226331013880` 离线）。待验：五栏切换与底部导航高亮；仪表的 VPN 启停、模式切换与计数卡片；策略页的代理组读取、节点选择、延迟测速与排序；请求页的实时列表、搜索、暂停/继续、逐行断开与导出 CSV；配置页四个 `focus` 分区跳转（订阅 / 常用设置 / 规则 / DNS）与插件包 / 脚本 / MITM / 控制台入口；设置页的工具箱与原生配置覆盖层及其返回。主机侧证据见 `TASK-BOOK-STATUS.md` 21:1x 节（node 451/451、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、`MIHOMO_ENTRY_OK`、blocking 0）。 |
## 2026-12-19 00:20 插件 `[Argument]` 表单与 `$argument`（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K43 | 插件 `[Argument]` 参数没有表单、脚本拿不到 `$argument` | ✅ 代码 + 主机验证 / 设备待验 | 解析（`ModulePackage.parseModuleArgumentLine`）支持 `input|select|switch` + `type=string|number|boolean`、`tag=`、`desc=`；`select` 空默认回落首项，`switch` 只收 `true`/`false`，`number` 校验默认值。值持久化在 `<filesDir>/mihomo/modules/<id>/arguments.json`，`MihomoModules` 生成表单并按类型校验。`MitmHooks` 写进脚本快照的 `argument`，`mihomo/mitm` 的 `scripts.go`/`hooks.go` 注入 goja `$argument`（无声明时是空对象）；`ScriptTaskHost` 按 `scriptPath` 把参数传给 cron/event 任务与手动执行，手动脚本无声明时为空对象。单模块上限 32 个参数（解析）／引擎 64 键，键 ≤64、值 ≤4096，值一律字符串。测试：`ohos_mihomo_module_arguments_test.cjs` 12/12、`ohos_mihomo_script_run_test.cjs` 20/20、`ohos_mihomo_script_host_test.cjs` 7/7、Go `script` 6/6 + `mitm` 3/3；主机 E2E 断言 `X-Arg: AQUASCOPE-ARG:7`（`MITM_HOST_OK records=4 documents=4 bodies=8 soak=0/0`）。CI r143：node 497/497、CTest 69/69、blocking 0，Debug HAP 109,252,357 B / `8AE5A6C6…`，Release HAP 103,015,136 B / `74DD839C…`。真机未验（设备 `5MT0226331013880` 离线）。 |

## 2026-12-19 00:40 插件来源哈希与版本固定（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K44 | 插件没有来源校验，也没有版本固定 | ✅ 代码 + 主机验证 / 设备待验 | 新增 `ohos/entry/src/main/ets/mihomo/data/Sha256.ets`（纯 ArkTS `utf8Bytes` / `sha256Hex`，不依赖异步的 `@ohos.security.cryptoFramework`，主机逐字节对照 `node:crypto`）。`ModulePackage` 识别 `#!source` / `#!pin`（`declaredSource` / `declaredPin`，`pin` 大小写归一），`moduleSourceHash` 只对下载地址算哈希（空串与 `pasted` 记空），`sourceChanged` 在两侧都非空且不同才为真。`ModuleStore` 头追加第 17 `sourceHash`、第 18 `pinned` 字段（旧 16 字段头照读），新增 `setModulePinned`。`MihomoModules` 固定时拒绝在线更新、下载后比对 `#!source` 并提示「来源地址已变更」，行内显示短哈希（前 12 位）、「已固定」标签与「固定」开关。边界：哈希锁定下载地址字符串而非模块正文，远端同名地址内容被替换不会被发现；固定是「拒绝在线更新」，不是多版本共存。测试 `ohos_mihomo_module_source_test.cjs` 7/7；CI r144：node 504/504、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、blocking 0，Debug HAP 109,274,739 B / `93D9EC57…`，Release HAP 103,016,076 B / `C9AC31C7…`。真机未验（设备 `5MT0226331013880` 离线）。 |

## 2026-12-19 00:48 URL Scheme 深链（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K45 | 没有自定义 URL Scheme，外部无法直接打开指定页面 | ✅ 代码 + 主机验证 / 设备待验 | 只读导航深链 `aquascope://`：tab `dashboard|policy|requests|config|settings`，页面 `modules|scripts|mitm|console?focus=subscription|rules|dns|settings`。实现：`mihomo/data/MihomoDeepLink.ets`（纯解析器 `parseDeepLink` + 模块级队列 `queueDeepLink`/`takeDeepLink`）、`module.json5` 的 `skills`（`entity.system.browsable` + `ohos.want.action.viewData` + `scheme=aquascope`）、`EntryAbility.onCreate/onNewWant` 的 `acceptDeepLink(want)`、`NativeWorkspace` 的 `@StorageLink('mihomoDeepLinkSeq') @Watch('onDeepLink')`。边界：会改状态的 host（import/update/enable/disable/remove/delete/run/start/stop/mode/vpn/select/reload/proxy）一律拒绝并给出理由；畸形链接（空、超 256 字符、含 `#`、带路径、非 `aquascope://`、空 query）拒绝而不猜；深链不做鉴权，只能打开已有页面。测试 `ohos_mihomo_deeplink_test.cjs` 8/8；CI r146：node 512/512、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、blocking 0，Debug HAP 109,290,699 B / `FDBB5410…`，Release HAP 103,031,563 B / `3BFFE974…`。首轮 r145 因 `router.getLength()` 返回 `string` 编译失败，改为 `Number(...) > 1` 后通过。系统是否把 `aquascope://` 交给本应用、真机 toast 与跳转均未验（设备 `5MT0226331013880` 离线）。 |

## 2026-12-19 01:02 network-changed 脚本触发（主机已验证，设备未验）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K46 | 脚本不能响应网络变化（Loon 的 `network-changed` 没有触发） | ✅ 代码 + 主机验证 / 设备待验 | `ScriptDecl` 接受 `network-changed script-path=…`（归一为 `event network-change`，支持逗号选项与 `enable=false` / `enabled = false`）；新增纯逻辑 `mihomo/script/NetworkChange.ets` 的 `NetworkChangeGate`（起始状态 `seed` 不触发、按 `type|connected|netId` 去重、500 ms 防抖、过滤 VPN 状态、过期回调按 `generation` 作废）；`ScriptTaskHost` 用 `hasDefaultNetSync` / `getDefaultNetSync` / `getNetCapabilitiesSync` 读默认网络，VPN 判定用 `BEARER_VPN` 与 `NET_CAPABILITY_NOT_VPN`；`detail` 由 `netAvailable:<id>` 改为 `<type>:<connected|disconnected>:<netId>`，`extra` 带 `network` / `connected` / `netId` / `source`，且 payload 不能覆盖事件名；`start()` 只调度 `enabled !== false` 的声明，`MitmHooks.moduleScriptDeclaration` 重建时保留 `enable=false`。差异：Loon 旧版只跑第一个脚本、3.5.1+ 跑全部已启用脚本，本项目跑全部已启用声明；`tag` / `timeout` / 行级 `argument` 不生效。测试 `ohos_mihomo_network_change_test.cjs` 10 条；CI r147：node 522/522、CTest 69/69、`COMPAT_OK`、`MIHOMO_HAP_OK` ×2、blocking 0、镜像 `MIHOMO_ENTRY_OK`，Debug HAP 109,313,573 B / `4DCD0CA8…`，Release HAP 103,034,369 B / `97A49A6C…`。真机：2026-12-19 设备恢复在线后 run-all 11/11 通过（`DEVICE-ACCEPTANCE-20261217.md` §16），但 network-changed 本身仍未验——默认网络读取、VPN 过滤是否如预期、脚本是否真被触发都待验。 |

## 2026-12-19 01:45 仪表页计数与速率不刷新（已修，r149 真机验证）

| 编号 | 问题 | 状态 | 说明 |
| --- | --- | --- | --- |
| K47 | 「仪表」页速率永远 `—`、策略组/节点/规则永远 `-`，且 `连接错误` 长期残留 | ✅ 已修 + r149 真机验证 | 三个独立缺陷：① `MihomoDashboard.ets` 的 `@Builder rateCard(title, value)`、`@Builder card(title, value, action)` 把 `@State` 值按值传参；ArkUI 按值传参的 `@Builder` 不会随状态刷新，改为 builder 内读状态（`rateCard(title: string, upload: boolean)` + `cardValue(field: string)`）；② 启动竞态：bootstrap 的 `refreshCounts()` 在 VPN 扩展拉起控制器之前执行，实测 5 个请求连续 `CURLcode 7`（connection refused），计数停在 `-`；改为 `probeKernel()` 在「未运行 → 运行中」转变时自动 `refreshCounts()`，bootstrap 仅在仍未运行时补读插件/脚本清单；③ socket 状态与 VPN 动作结果共用 `statusDetail`，WS 断开写入「连接错误」后不再清除；改为独立 `socketDetail`，仅 `error` 时显示、`open`/`closed` 清除。真机 r149（设备 5MT0226331013880，01:44）：冷启动即显示 策略组 1 / 节点 8 / 规则 1 / 插件包 0/0 / 脚本 0 / MITM 未运行，速率 670/536 B/s、`open · 2 条`、累计 10 KB/4 KB，无残留错误行；截图 `build/tmp/e03-r149-dashboard.jpeg`。CI r148：node 522/522、CTest 69/69、blocking 0、`MIHOMO_ENTRY_OK`，Debug HAP 109,310,860 B / `DC20E684B2C20E9D2039C7A2E82D120D8062B725E0B8B616DB10E2D8B8440B67`，Release HAP 103,033,098 B / `CEDABC7F4E0CD37AF78ABA131372D3E4749078185FB1DB2DC703C51C70FCB8DD`；CI r149（增加「未运行→运行中」刷新）：node 522/522、CTest 69/69、blocking 0，Debug HAP 109,310,670 B / `6EF8489413735A67133BBC3D4EB47EF1BE07DF6806CCA1FF25DDC2135F0B830F`，Release HAP 103,032,979 B / `CFBE49D89F3466F14DDEFA23187E4474B4F48360547350CCEBC38472A413AE5C`。 |

## 2026-12-19 MITM 续作：T1–T3.6 与设备阻塞状态

- 范围：`mihomo/mitm`、`mihomo/app/ets`（镜像 `ohos/entry/src/main/ets/mihomo`）、`mihomo/tools`、文档。旧 `native-backend` 未改。契约 23/44/13/51/24/118 未变。
- **T1 证书向导**：`MitmCertState.ets` / `MitmCertStore.ets` + `MihomoMitm.ets` 向导（导出 → 信任检查 → 安装引导 → 移除指引 → 重置二次确认）。信任状态 `present/absent/disabled/unknown`；用户证书库读不到/无权限一律 `unknown`（诚实文案，不伪造“已信任”）；`ACCESS_CERT_MANAGER` 已加入 `module.json5`；安装/移除仍是系统设置操作（不静默安装）；含 `PRIVATE KEY` 的输入不参与指纹。测试 `ohos_mihomo_mitm_cert_state_test.cjs` 28/28。设备步骤 §18.2；设备未验（blocked）。
- **T2 设备脚本**：`mihomo/tools/device/96-mitm-device.ps1` 接入 `run-all.ps1`（12 步）；无设备/锁屏/缺前置 `MITM_DEVICE_BLOCKED` exit 2；自动项（内核规则/代理、监听、解密交换与脱敏、应用内 kernel→proxy 探测、导出与清理、持久化、停止释放）与人工项（CA 信任、页面 UI）分离；证据 `mihomo/build/device-evidence/20261219-082739-run-all` 为无设备桩下 12 项 blocked 记录。`test_device_scripts.ps1` → `DEVICE_SELFTEST_OK checks=130`。真机未跑（blocked）。
- **T3.1 HTTP/2**：`serve.go` 统一 `net/http` Handler，ALPN `h2` 优先/回落 `http/1.1`，多路复用/流生命周期/GOAWAY/RST/流控由标准库处理；源站 `ForceAttemptHTTP2`；`serverIdleTimeout=120 s`。Go 64/64（新增 12 个 h2/空闲用例 + h2client 标志顺序回归用例）；`verify-mitm-host.ps1 -Http2 -SoakSec 60` → `http2=1 streams=12/12 ... soak=27/0`；h1 与原内核链路不回归（kernel soak 30/0）。复跑时发现并修复 `main_windows.go` h2client 标志定义晚于 `flag.Parse()` 的回归（`-h2client` 报 flag not defined）。QUIC/UDP 仍盲隧道，不提供 HTTP/3 解密。
- **T3.2 上游链**：`Config.Upstream` 支持 `http/https/socks5`（含凭据，凭据不进记录）；默认直连；上游失败 502 + 记录 error，不静默直连；`Start` 拒绝指向自身监听或信任路径含本代理 CA 的配置。Go 13 个新用例；`verify-mitm-upstream-host.ps1` → `MITM_UPSTREAM_OK via=200 refuse=502 direct=502 loop=502 relay=4 origin=1 documents=5`；ArkTS `ohos_mihomo_mitm_upstream_test.cjs` 5/5；并入 `host-acceptance.ps1`。
- **T3.3 白名单热更新**：`allowfile.go` 500 ms 轮询 allow-list 文件（空文件=不解密；解析失败保留旧名单）；ArkTS `MitmAllowFile.ets` 保存名单时写文件并在 VPN 运行中原子替换内核路由，失败回滚；`verify-hot-reload-host.ps1` 扩到 **74 项**（`HOT_RELOAD_HOST_OK checks=74 controller=19097`）；`ohos_mihomo_mitm_allow_file_test.cjs` 13/13。
- **T3.4 K22 所有权**：页面无法停止扩展进程监听 → 明确**只读降级**：`listenerOwner` 四态 + `ownershipNotice` + `ownedStatusLine`，页面在加载/保存/切换/刷新时刷新并渲染；扩展托管时提示“本页不能启停它；要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。”；`ohos_mitm_ownership_test.cjs` 18/18。设备未验（blocked）。
- **T3.5 旧规则迁移余项**：可迁移项（blockRequest / map / redirect 与 URL 转发 / surge / hosts / plugin）保留；不可迁移项显式 `unsupported` 逐条报告：`blockResponse`、rewrite 的 header/body/query/请求行操作（含内联 `items` 逐项）、`request_breakpoint.json` 与 `request_crypto.json`（按启用条目计数，尊重文档 `enabled`）。`ohos_legacy_rules_test.cjs` 16/16。矩阵见 `MITM-PLAN.md` §23。
- **T3.6 导出分享**：`MitmShare.ets` 用 HMS `@kit.ShareKit`（`ShareController`/`SharedData`，`general.file` + `fileUri`），`canIUse('SystemCapability.Collaboration.SystemShare')` 守卫；私有目录导出始终先写，成功/取消/不可用三条路径都保留私有路径；`ohos_mihomo_mitm_export_test.cjs` 12/12。设备未验（blocked）。
- **设备状态（2026-12-19 11:57–12:04）**：设备 `5MT0226331013880` 在线并完成 `run-all -InstallHap -RunHap` **12/12 pass**（`RUN_ALL_PASSED`）；`mitm-device` 自动 **18/18 pass**（`MITM_DEVICE_OK`），证据 `mihomo/build/device-evidence/20261219-115732-run-all/`。自动链覆盖规则/outbound/监听/持久化/经代理解密交换与脱敏记录/浏览器 hop（未装 CA 时 refused 握手记录）/导出字段/清理/停止释放/恢复。人工项 D2 页面导出 CA、D3 系统信任 CA、D5 浏览器/应用查看、K22 只读提示 UI 仍待用户/手动验证；按 D9 记录浏览器尚未信任用户 CA。实测修复的设备脚本问题见 `MITM-PLAN.md` §18。
- 已知边界（诚实陈述）：QUIC/UDP/HTTP3 不解密；注入前置条件（非空行内 proxies、缺顶层 proxies、同名 MITM 代理拒绝）仍在；CA 需用户手动安装/移除；K22 扩展持有的监听页面不能停止（只读降级）；HMS ShareKit 依赖 HMS Core；`libmihomo_mitm.so` Release 14,617,984 B（sha256 `1a81ee43…`，新增 h2/上游/allowfile 后由约 13.4 MB 增至 14.6 MB）；上游经订阅节点转发与设备全链待真机。

## R18 主机收口补记（2026-12-20；K15/K29/K42 后续）

- K15：签名 `libs/arm64-v8a/libmihomo_script.so` 保留；不再把 rawfile/`filesDir` 方案当可发布路径。HTTPS+SHA-256 更新 URL 仍占位，真机 12-20 只见引擎加载/宿主启动，**没有脚本实际执行的当前包真机证据**。
- K29：12-18 迁移 7 处是历史快照；12-20 新增页引入的 5 处 `getContext(this)`（两树各 5）在 R18 改为 `this.getUIContext().getHostContext()`，缺上下文走既有错误/空态路径。`test/ohos_mihomo_entry_test.cjs` 用 AST 排除注释/字符串扫描生产 ArkTS；双树文件集合 79/79、字节零漂移，缺源/缺打包/内容漂移变异测试均拒绝。仅主机/编译验证，无新包设备页面回归。
- K42：r163 五栏、r171 浅色真机手测只对应当时包。当前 HAP 已加入品牌启动、外观/减弱动效、应用过滤与异步 native 初始化；R18 未做设备完整 `run-all`，不可据旧结果标记当前树通过。冷启动慢初始化的 `homeReady` 交接、应用过滤保存后重启 VPN 三模式、历史/收藏 15 s 快照、脚本真实执行与网络变化事件均待专项真机验收。D2/D3/D5/D9 与 K22 人工项保持未验证。
- 主机证据：`build/logs/r18-ci-final-20261220.log` 退出 0；CTest 69/69、Node 663/663、`COMPAT_OK api=20`、两包 `MIHOMO_HAP_OK`；审计 `blocking=0`、`unverified=11`。这不是设备验收或 GPL/发布审批。
