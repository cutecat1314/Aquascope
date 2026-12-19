# P4 结构性缺口方向推荐（2026-12-18）

> 面向 `structural-gaps` 任务（任务书 P4 #6 ArkWeb / #8 rule-dns 钩子 / #11 双端一致）。
> 本文只做**方向推荐与代价评估**，不含实现；采纳后按第 4 节顺序落地。

## 0. 结论（推荐）

**推荐方案 A：不改内核、全部主机可验证。**

1. **ArkWeb（#6）不实现**——任务类脚本（`event` / `cron` / `generic`）统一走现有 in-app goja；
   `event` / `generic` 两类声明补接到同一引擎。#11「goja 与 ArkWeb 结果一致」随之不适用，
   改记为「单一引擎契约测试」。
2. **rule 钩子（#8 前半）维持现状**——模块 `[Rule]` 的配置级合并（K24），不接内核 rule 生命周期。
3. **dns 钩子（#8 后半）做配置级合并**——模块新增 `[DNS]` 段，合并进 config `dns:`，
   与 K24 同构（先剥离本应用写入再注入、保留订阅 dns），用现有热重载门禁验证；
   **不实现**「脚本按查询改写 DNS 应答」。

不推荐现在做 **方案 B（ArkWeb 第二引擎）** 与 **方案 C（内核挂点 / 本地 DNS 代理）**：
前者无真机无法验证且引入契约漂移，后者违反「固定内核 v1.19.35、不重写内核」或需要新进程组件 + 真机验证。

## 1. 事实基线（已核实）

**任务书 P4**（`mihomo鸿蒙项目开发任务书.md`）：

- L159：App 侧通过 ArkWeb 执行 `event` / `cron` / `generic` 任务，API 能力通过桥接层暴露。
- L160：配置面板增加脚本管理；插件包支持启停、更新、来源校验，**最后补 rule/dns 钩子**。
- L168：同一契约测试脚本在 goja 与 ArkWeb 两端结果一致。
- L169：cron 脚本能定时触发并成功调用 API 切换节点。
- L170：内核升级只需修改窄接口适配层。

**完整方案第 3 篇**（`mihomo鸿蒙移植完整方案.md`）：

- 3.2/3.3：7 类钩子；双引擎（goja 管碰流量、ArkWeb 管任务类）；
  `rule` = 自定义 rule type、脚本返回策略名；`dns` = resolver 前置、可返回自定义 IP / 拒绝。
- 3.7 挂点表：`rule` → `rules` 包新增自定义 rule type；`dns` → `dns` 包 resolver 前置；
  并提醒「mihomo 升级会改内部包结构，挂钩点需随之适配」。
- 3.10 落地顺序：rule / dns 钩子排在**第 7 步（最后）**。
- 3.9 避坑：绝不在 ArkTS 里 `eval`；统一契约测试；别指望内核原生脚本段。

**现状（代码事实）**：

- 引擎 `mihomo/core/mihomo-bridge/script/engine.go`：`ScriptType` 只有 `request` / `response` / `cron`
  （L42-46），未知 type 直接返回 `type must be request, response or cron`（L677）；`RunCron` 已实现；
  注入 `$request` / `$response` / `$done` / `console` / `$notification` / `$persistentStore` /
  `$httpClient` / `$script`，**没有 `$surge`**。
- ArkTS：`script/ScriptDecl.ets` 只解析 `http-request` / `http-response` / `cron`；
  `script/SurgeCron.ets` + `pages/MihomoScripts.ets` 做 cron 调度与执行（in-app、goja）；
  `script/ScriptRun.ets` 把 `type` 原样透传给引擎（L107-115）。
- 流量钩子**不在内核链里**：独立 MITM 代理 `mihomo/mitm`（`scripts.go` / `hooks.go`），
  原因是不能改内核——这是「内核外实现钩子」的既有先例。
- 模块：`data/ModulePackage.ets` 的 `KNOWN_SECTIONS` = Script / Rule / URL Rewrite / MITM /
  General / Host / Map Local / Body Rewrite / Header Rewrite（**没有 DNS 段**）；
  模块 `[Rule]` 已在启动时合并（K24，`ModuleRuleSync` / `ModuleRuleApply`）；
  `[Script]` 由 `ModuleScripts` 下载后合入快照。
- 约束：AGENTS.md——固定内核 v1.19.35、不重写内核；设备 `5MT0226331013880` 当前 USB Offline。

## 2. 逐项分析

### 2.1 ArkWeb（#6）

| 方案 | 内容 | 工作量 | 主机可验 | 需真机 | 风险 |
|---|---|---|---|---|---|
| **A1（推荐）** | 不实现 ArkWeb；`event` / `generic` 接到现有 goja（语义同 cron：无流量改写，只回 logs + storeUpdates；`ScriptDecl` 加解析；`event` 用网络变化监听触发，`generic` 手动按钮） | 小（引擎 2 个常量 + 1 个分支；ArkTS 解析/触发/单测） | ✅ Go 单测 + node 单测 + 现有引擎主机门禁 | 触发时机需真机确认 | 低；与 L159/L168 不符，需记为偏差 |
| A2 | 实现 ArkWeb（Web 组件 + `runJavaScript` + `javaScriptProxy` 桥接 `$surge` / `$httpClient` / `$persistentStore` / `$notification`），补 #11 双端契约测试 | 大（桥接层 + 沙箱/超时 + 后台触发 + 双端契约测试） | ❌ 仅 typecheck | **必须** | 高：ArkWeb 运行时行为、异步超时、后台任务均无法在主机验证；第二运行时带来契约漂移 |
| A3 | ArkWeb 只做脚本编辑/预览，不执行 | 小 | ✅ | 否 | 不满足任务书，不推荐 |

### 2.2 rule 钩子（#8 前半）

| 方案 | 内容 | 工作量 | 主机可验 | 需真机 | 风险 |
|---|---|---|---|---|---|
| **R1（推荐）** | 维持 K24：模块 `[Rule]` 配置级合并，文档写明「rule 钩子 = 模块规则配置级注入」，不接内核 rule 生命周期 | 0 | — | — | 语义弱于任务书（脚本不能按请求返回策略名） |
| R2 | 内核 `rules` 包新增自定义 rule type（方案 3.7 挂点） | 大 | 部分（需重建 `.so`） | 是 | **需改内核**，违反固定内核约束；每次内核升级都要适配挂点 |
| R3 | 在 MITM 代理里对已拦截的 HTTP(S) 请求提供脚本改写出站策略 | 中 | 部分 | 是 | 覆盖不全（非 HTTP/UDP 不经过 MITM），需真机验证 |

### 2.3 dns 钩子（#8 后半）

| 方案 | 内容 | 工作量 | 主机可验 | 需真机 | 风险 |
|---|---|---|---|---|---|
| **D1（推荐）** | 模块新增 `[DNS]` 段 → 启动时合并进 config `dns:`（先剥离本应用写入再注入、保留订阅 dns、合并顺序固定），热重载 `PUT /configs` 验证 | 中（解析 + 合并 + 剥离 + 门禁扩展） | ✅ node 单测 + `verify-hot-reload-host.ps1` 扩展一步 | 生效需真机 | 低；语义限制：只能改 DNS **配置**，不能按查询改写应答 |
| D2 | 扩展进程内本地 DNS 代理（UDP/TCP）+ goja 脚本改写应答，config `dns.nameserver` 指向 `127.0.0.1:<port>` | 大 | 部分 | **必须** | 高：fake-ip / nameserver-policy / DoH 交互、TUN 下 DNS 劫持顺序、失败回退 |
| D3 | 内核 `dns` 包 resolver 前置挂点 | 大 | 部分 | 是 | **需改内核** |

## 3. 若采纳方案 A 的落地顺序

1. goja `event` / `generic`：引擎加两个 `ScriptType`（复用 `RunCron` 语义）+ `ScriptDecl` 解析 +
   触发（网络变化 / 手动）+ 单测与主机门禁。
2. 模块 `[DNS]` 配置级合并 + 剥离 + 热重载门禁扩展。
3. 文档：#6 / #11 标为「偏差（单引擎 goja）」；#8 标为「配置级实现，不含内核生命周期钩子」。
4. 真机恢复后：随 `rerun-run-all` 验证 `event` / `generic` 触发与 DNS 合并生效。

## 4. 需要用户决定

- 采纳 **方案 A（推荐）**，还是要求 ArkWeb 合规（**方案 B**），或解除「不改内核」做真 rule/dns 钩子（**方案 C**）。
- 若采纳 A：是否接受把 #6 / #11 长期记为偏差（任务书 L159 / L168 不落地）。

## 5. 用户决策与落地（2026-12-18）

**用户选择「性能优先 + 鸿蒙系统适配优先」→ 采纳方案 A。**

理由对齐：ArkWeb 会引入第二个运行时与 WebView 启动开销（与「性能优先」相悖）；
内核挂点或扩展内本地 DNS 代理都要新增组件与逐查询脚本开销（与「性能优先」相悖，
且方案 C 违反「固定内核 v1.19.35、不重写内核」）；方案 A 只用进程内 goja 加原生
`AppStorage` 事件，符合「鸿蒙系统适配优先」。

### 5.1 A1 已落地：goja 执行 `event` / `generic`

- 引擎 `mihomo/core/mihomo-bridge/script/engine.go`：`ScriptType` / `DecisionKind` 新增
  `event` / `generic`；`taskKind()` 统一任务类判定（cron / event / generic 可不调 `$done`，
  只回 logs + storeUpdates，`$done({response})` 也不会改写流量）；`run()` 新增 `event` 参数
  并注入 `$event`（无负载时为空对象，`$event.name` 不抛错）；新增 `RunEvent` / `RunGeneric`；
  `Execute` 接受 `event` 负载，未知 type 的报错文案同步更新。新增 Go 单测 6 项全过
  （`go test ./script/...` → `ok mihomo-hmos/core/bridge/script`）。
- `mihomo/app/ets/script/ScriptDecl.ets`：`event <name> script-path=` 与
  `generic script-path=`；`SUPPORTED_EVENTS = vpn-start / vpn-stop / network-change`，非法事件名解析失败
  并给出具体原因（`describeScriptLineError`）；`isTaskKind()` 供执行入口与模块解析共用。
- `mihomo/app/ets/script/ScriptRun.ets`：`buildScriptInput` / `runScript` 增加可选 `event` 负载。
- `mihomo/app/ets/pages/MihomoScripts.ets`：统一 `executeTask(kind, rule, event?)`；generic 按钮；
  `vpn-start` / `vpn-stop` 由首页写入 `AppStorage('mihomoTunnelActive')` 后经 `@Watch` 触发；
  声明非法时不执行。
- `mihomo/app/ets/pages/MihomoIndex.ets`：start / stop VPN 成功后写
  `AppStorage('mihomoTunnelActive')`。
- `mihomo/app/ets/data/ModulePackage.ets`：模块 `[Script]` 里的任务类声明**不会执行**
  （模块只下载 http-request / http-response 脚本体），解析结果新增 `warnings`，导入页显示，
  不再静默不执行；不支持的事件名会让导入失败并说明原因。
- **`network-change` 已恢复（用户 2026-12-18 批准新增 `ohos.permission.GET_NETWORK_INFO`）**：
  `ohos/entry/src/main/module.json5` 增加该权限、`tool/api26_adaptation_check.py` 白名单同步
  （此前 CI r86 以 `API26_ADAPTATION_FINDING … permissions must be exactly …` 失败，已撤销过一版）；
  `MihomoScripts.ets` 用原生 `connection.createNetConnection()` 的 `netAvailable` /
  `netCapabilitiesChange` / `netLost` 监听（`conn.register` / `conn.unregister`，
  aboutToAppear 注册、aboutToDisappear 注销），触发 `event network-change`，负载
  `name=network-change`、`detail=netAvailable:<id> | netCapabilitiesChange:<id> | netLost:<id>`；
  注册失败或不可用时 eventState 显示「网络事件监听不可用」，不伪造触发。
- 证据：node 单测（脚本声明 / 执行 / 模块解析）32 pass；全量 CI `CI_EXIT=0`、`blocking: 0`、
  node 488 pass / 0 fail、`MIHOMO_HAP_OK`、`MIHOMO_ENTRY_OK`（HAP 哈希见 TASK-BOOK-STATUS）。

### 5.2 仍待做 / 偏差

- **A2（模块 `[DNS]` 配置级合并）已落地（2026-12-18 11:15）**，见 §5.3；rule 维持 K24 配置级合并。
- **#6 / #11 记为偏差**：任务书 L159 / L168 的 ArkWeb 执行与双端一致不落地，改为
  「单一 goja 引擎契约测试」。
- **event 触发范围**：只在脚本页挂载期间有效（`network-change` 的 NetConnection 也只在页面挂载期间
  注册）；扩展进程自恢复启动隧道不会触发 `vpn-start`（页面未挂载），页面也不会停止扩展持有的监听。
- **设备侧未验**：设备 `5MT0226331013880` 仍 Offline，`event` / `generic` 的真机触发并入
  `rerun-run-all` 验证。

### 5.3 A2 已落地：模块 `[DNS]` 配置级合并（2026-12-18 11:15）

- `mihomo/app/ets/data/ModuleDns.ets`（新增）：模块 `[DNS]` 段解析后合并进 config 的 `dns:` 块，只追加
  config `dns:` 里**尚不存在**的键（已有键保留订阅/用户原值并计入 `dnsSkipped`）；写入的每个条目行带
  `# module-dns:<moduleId>` 行尾标记；`stripModuleDns(configText)` 整行剥掉所有带标记的行（含禁用/已删除模块
  的残留），`syncModuleDns(configText, sources)` = 剥离 + 注入（幂等）；`moduleDnsIdsInConfig` 读出候选里的
  模块归属。支持 `key: value`、`key:\n  - item` 列表与含子行的键（`nameserver-policy` 的映射/内联列表
  原样保留）。导出 `ModuleDnsInput / ModuleDnsMerge / ModuleDnsStrip / ModuleDnsSync`。
- `mihomo/app/ets/data/ModulePackage.ets`：`KNOWN_SECTIONS` 增加 `DNS`，解析结果新增 `dns: string[]` 与
  `counts.dns`；顶层键名 `^[A-Za-z0-9_-]+$`，空值/控制字符/非法行报错并带行号；`counts.dns` 统计顶层键数。
- `mihomo/app/ets/data/ModuleRuleApply.ets`：Rule 与 DNS 在同一份候选文本里 `syncModuleRules` + `syncModuleDns`，
  一起 `PUT /configs`、失败一起回滚；结果新增 `dnsAdded / dnsSkipped / dnsRemoved`，`describeModuleRuleApply`
  显示「DNS 新增 N 项」；新增 `moduleDnsSources(modules)`。
- `mihomo/app/ets/data/ModuleStore.ets`：模块头**末尾追加**第 14 个字段 `counts.dns`；旧的 13 字段模块头仍可读
  （dns 计数按 0，其余字段与 raw 不变），旧读者看到熟悉的字段。`mihomo/app/ets/vpn/MihomoVpnAbility.ets`
  启动时与 `pages/MihomoModules.ets` / `pages/MihomoIndex.ets` 经 `applyModuleRules` 合并 Rule + DNS；
  `mihomo/tools/module-rules-cli.cjs` 同步调用 `syncModuleRules` + `syncModuleDns`。
- 主机门禁：`mihomo/tools/verify-module-rules-host.ps1` 的 [DNS] 步骤用 `dns-stub.cjs`（新增，UDP A 记录应答器）
  起 127.0.0.1:15353 → 10.0.0.1（基线 `nameserver`）与 127.0.0.1:15354 → 10.0.0.2 两个 stub；模块的
  `nameserver-policy: "module-dns.test": 127.0.0.1:15354` 合并后 `GET /dns/query?name=module-dns.test&type=A`
  必须返回 10.0.0.2（且不含 10.0.0.1），strip 后同查询回到 10.0.0.1（且不含 10.0.0.2）→ 证明运行中的内核真的
  用了模块 DNS 配置。**`GET /configs` 不返回 `dns` 字段**（v1.19.35 只返回 general），不能用于 DNS 断言。
  `verify-module-rules-host.ps1` → `MODULE_RULES_HOST_OK checks=49 controller=19096`。
- 证据：`node --test test/ohos_module_{dns,package,rule_sync}_test.cjs` → 9/9、11/11、15/15；
  `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；全量 CI 见 `TASK-BOOK-STATUS.md` 11:15 节（`r91-ci.log`）。
- 边界：仅**配置级**合并（解析行为由内核 v1.19.35 决定），不支持按查询改写 DNS 应答；模块只能新增 `dns:` 下
  尚不存在的键，不覆盖订阅已有键；真机 DNS 生效未验（设备 `5MT0226331013880` Offline）。
  调试记录：带 `fallback` 的候选曾因默认 `fallback-filter.geoip: true` 下载 `geoip.metadb` 失败返回 400 →
  门禁基线显式 `fallback-filter: { geoip: false }`（未改内核）。
