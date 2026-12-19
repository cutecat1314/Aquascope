# P0 真机验收执行单（设备一到即可执行）

适用对象：拿到一台 HarmonyOS 6.0（API 20+）及以上真机、且已安装调试签名包的执行者。
文档目的：把任务书 P0 的六项真机验收变成"按顺序跑脚本 + 看判决"的流程，并规定**证据长什么样**。

**最新实机记录（2026-12-16 晚）：**已覆盖安装并修复 TLS、配置路径、REST 生命周期和 gVisor fd 检测。
解锁后完整 20 轮启停、active gVisor TUN、TCP/UDP/DNS/规则转发和回收后显式重启均通过，六项已有实际证据。
见 [P0-DEVICE-VALIDATION-20261216.md](P0-DEVICE-VALIDATION-20261216.md)。下述全部 blocked 是较早的历史运行。

**历史设备状态（2026-12-16 18:54）：设备已接入，六项全部 `blocked`。**

后续已获授权将 mihomo 并入 `ohos/entry`；构建和包内集成证据见
[P0-ENTRY-INTEGRATION.md](P0-ENTRY-INTEGRATION.md)。该集成轮次未安装新包、未启动设备 VPN；
旧包的设备记录保持原判决，不能用 HAP/CTest 结果替代。

真机序列号 `5MT0226331013880`（HUAWEI Mate 80 Pro Max / `SGT-AL10` / API 26 / `HongMeng Kernel 1.13.0`）。一次完整 `run-all` 的判决是 `RUN_ALL_BLOCKED failed=0 blocked=6`、退出码 **2**，证据在 `build/device-evidence/20261216-185436-run-all/`。阻塞原因只有一个：已安装的 `com.aquascope.app` 里 **没有 `MihomoVpnAbility`**（`bm dump` 的 `extensionInfos[]` 只有 `VpnTunnelAbility`），也就是 mihomo 内核还没并入 HAP——这是需要授权的集成动作，不是脚本缺陷。

脚本本身已通过自检（`tools/device/test_device_scripts.ps1`，`DEVICE_SELFTEST_OK checks=56`），此前通过 3 类变异验证（见第 4 节），但**脚本存在不等于设备通过**。

---

## 0. 一次性准备

| 准备项 | 检查命令 | 期望 |
|---|---|---|
| DevEco SDK | `echo $env:DEVECO_SDK_HOME` | 指向 DevEco SDK 根目录（本机为 `D:\DevEco Studio\sdk`） |
| hdc | 脚本自动查找：`-HdcPath` > `$env:HDC` > DevEco 自带 > PATH | 找不到时脚本报 `blocked`，不会假通过 |
| 设备连接 | `hdc list targets` | 出现设备序列号（不是 `[Empty]`） |
| 设备版本 | 脚本 `00-preflight.ps1` 记录 `const.ohos.apiversion` | ≥ 20（API 26 为验收基线） |
| 应用已安装 | `hdc shell bm dump -n <bundleName>` | 能打印包信息 |
| 冒烟页可用 | 手动打开 App 内的 mihomo 冒烟页 | 能看到内核版本、配置与代理组；secret 不回显 |

> 控制器密钥存于应用 preferences，模板不保存注入值。Debug 入口可将其临时输出到 hilog，
> 自动脚本只在内存中使用，并对证据日志脱敏；Release 忽略该入口。手动给 `-Secret` 时，从 Debug 入口的 `mihomo-dev secret=` 行拿到密钥。
> 非手动 run-all 会通过 Debug EntryAbility 启动 VPN、取得就绪标记和密钥；保持设备解锁。

所有脚本都在 `tools/device/`，一律这样调用：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\run-all.ps1 `
    -BundleName <你的 bundleName> `
    -Secret <冒烟页上的密钥>
```

`run-all.ps1` 会依次跑 6+1 项，把原始输出与判决都写进 `build/device-evidence/<时间戳>-run-all/`，最后打印一张表并给出退出码：

| 退出码 | 含义 |
|---|---|
| 0 | 所有项 `pass` |
| 1 | 至少一项 `fail`（有真实缺陷，按第 3 节回滚） |
| 2 | 没有 `fail`，但有项 `blocked`（缺设备/缺密钥/缺集成）——**不是通过** |

单项也可以单独跑，例如：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\10-tri-interface.ps1 -BundleName <bundle> -Secret <secret>
```

---

## 0.1 零售版设备的既知边界（2026-12-16 实测，验收前必读）

这台设备是**零售版**，以下六条是在它上面实测到的硬边界。执行单的全部设计都建立在它们之上；遇到与执行单冲突的"直觉做法"，以本节为准。

| 边界 | 实测命令 | 实测输出 |
|---|---|---|
| 不能提权到 root | `hdc smode` | `[Fail]Cannot set root run mode in undebuggable version.` |
| 不能重挂 `/data` | `hdc target mount` | `[Fail][E007100] Operate need running under debug mode` |
| `/data` 不可执行 | `hdc shell mount` | `/data ... nosuid,nodev` |
| `/data/local/tmp` 里的 NDK 二进制**不能执行** | push 交叉编译的 `hello` 后 `chmod 755` + 直接跑（含 `/bin/sh -c`、子目录、`exec` 各种写法） | 全部 `Permission denied`；同一目录下 `/bin/sh` 脚本可正常跑 |
| shell 没有能力启动扩展 | `aa start -b com.aquascope.app -a MihomoVpnAbility` | `Error Code:10104001 ... The specified Ability is not installed` |
| `bm dump` 输出不是严格 JSON | 跳首行后 `ConvertFrom-Json` | `字典包含重复的键"metaData"和"metadata"` |

由此得到三条执行约束：

1. **内核只能由已安装 HAP 里的 ability 驱动**：不能 shell 裸跑 `.so`，也不能靠 `hdc shell` 直接起 Go 进程。所有观测走 hilog + 应用 home 目录 + 控制器端口转发。
2. **`bm dump` 必须按文本处理**：`Get-JsonArrayText` 做字符串感知的括号配对截取，再在 `abilityInfos` / `extensionInfos` / `extensionAbilities` / `extensionAbilityInfos` 四个段里按 `"name": "<ability>"` 匹配。直接 `ConvertFrom-Json` 会因重复键失败。
3. **不能从 shell 启动 `MihomoVpnAbility`**：项 2 的驱动方式要准备好 `-Manual`（由人在冒烟页点 START）。

---

## 1. 六项逐项执行单

> **集成前置门禁（5 项共用）**：项 1–5 在 `Assert-DevicePrerequisites` 之后都会先调用 `Assert-MihomoAbility`——`bm dump -n <bundle>` 里找不到 `MihomoVpnAbility` 时写一条 `blocked` 记录、证据是 `bundle-abilities.txt`，并返回 2，**不进入该项的真实操作**。这样做的原因有两条：
>
> - 没集成就跑，脚本只能得到"内核没 ready""进程没被杀"这类**指向错误修法**的失败；
> - 05 项里有 `aa force-stop`，缺门禁时会先把宿主 App 杀掉，制造二次误导。
>
> `00-preflight.ps1` 也用只读探针记录 `mihomoAbilityDeclared` / `abilitiesReadable`，但**不因此失败**（装了 App 但没内核，是集成前的预期状态）。

### 项 1 三接口 真机记录（`10-tri-interface.ps1`）

- **前置**：从冒烟页点 `start VPN`，hilog 出现 `mihomo-p0 kernel ready`。
- **脚本动作**：`hdc fport tcp:19090 tcp:9090` 建立端口转发，带 Bearer 请求 `/version`、`/configs`、`/proxies`，再发一次无密钥的 `/version`。
- **通过判据**（全部满足）：
  1. 三个接口 HTTP 200，响应是 JSON，且分别含 `version` / `mode`+`mixed-port`+`log-level` / `proxies`；
  2. 无密钥 `/version` 返回 **401**（控制器不裸奔）。
- **证据**：`result-tri-interface.json`、`tri-interface.json`（含每接口字节数、节点数、版本号）、`body-version.json`、`body-configs.json`、`body-proxies.json`、`body-version-no-secret.txt`。
- **常见失败**：`status 0`（端口转发没生效或内核没起）与 `status 401`（密钥抄错）是两种不同问题，脚本分开记录。

### 项 2 启停 20 次（`20-start-stop-20x.ps1`）

- **驱动方式**：通过 Debug `EntryAbility --ps mihomoDev start|stop` 调用扩展生命周期；`-Manual` 使用冒烟页按钮。
- **fault-stop 模式（仅供 P1 恢复测试）**：`--ps mihomoDev fault-stop` 不再直接停内核，只写
  `<filesDir>/mihomo/dev-kernel-fault`，由 VPN 扩展进程在下一次轮询消费后停内核。判断是否真的注入
  要看 hilog 的 `mihomo-p1 fault injected` 行，不能看 `aa start` 的返回值。
- **观测方式**：每轮必须出现新的 `mihomo-p0 kernel ready` / `mihomo-p0 vpn ability destroyed` 日志行，不能依赖环形日志总条数。
- **通过判据**：20/20 轮 ready/destroy 均出现，停止后控制器、mixed/DNS 监听与 VPN 网卡释放。超时即停止并记录证据。
- **证据**：`start-stop.log`（每轮 `ready/readyMs/stop`）、`start-stop.json`、超时时的 hilog 尾部 200 行。
- **提醒**：`readyMs` 包含脚本轮询延迟；冷/热启动性能以应用内阶段时间戳另行测量。

### 项 3 五阶段耗时（`30-stage-timing.ps1`）

- **数据来源**：控制器在 `start()` 里逐阶段计时并记录两处——`<filesDir>/mihomo/p0-stages.json` 与内核 `/storage/p0-stages`（后者需要 `-Secret` 走转发端口读）。
- **通过判据**：记录存在、依次包含 `init/secret/render/start/verify` 五段，每段毫秒数非负且 ≤ 30 s，总计不小于各阶段之和。没有人为设置的最小耗时。
- **证据**：`stage-timing.json`（表格 + 总数 + 内核版本）、`storage-p0-stages.json` 或 `p0-stages.json`。
- **注意**：这是 Debug 构建的数字，只用于"能起得来 + 哪一段慢"，不是性能承诺。

### 项 4 TUN 转发（`40-tun-forwarding.ps1`）

- **判据**：`/connections` 中基线以外的新 `type=Tun` 连接，TCP、UDP 均有非零上传和下载；同时存在 `dnsMode=fake-ip` 的域名映射及规则命中/代理链。连接按 ID 跨轮询累计，旧连接、HTTP 代理入口和单向 UDP 均不能通过。
- **造流量**：默认脚本尝试 `hdc shell ping` 与 `hdc shell curl`（两者是否存在都会记录）；`-Manual` 时提示你在设备上打开任意网站。
- **证据**：`connections-before.json`、`connections-after.json`、`tun-forwarding.json`（累计协议、DNS、规则和字节事实）、`tun-forwarding.log`。
- **失败要区分**：无新连接、未观察到某协议、无回包分别记录；DIRECT 只要有规则/链和双向字节，也是真实转发。

### 项 5 后台恢复（`50-background-recovery.ps1`）

- **脚本动作**：记录 pid → `aa force-stop` → 等 2 s 确认进程真的没了 → `aa start -b <bundle> -a EntryAbility` → 轮询 pid 回来 → 对比 home 目录文件。
- **通过判据**：进程被杀死、TUN 释放、UI 进程重新拉起；持久化配置前后内容哈希相同、阶段文件保留；显式再次启动 VPN 成功，控制器凭据保持。
- **同时记录**：重启后控制器是否可达（`kernelAutoRestart`）。按当前设计 VPN 由用户启动，force-stop 后控制器预期关闭，因此这一项**不作为通过条件**，只作为行为记录。
- **证据**：`background-recovery.log`、`background-recovery.json`、`home-before.txt`、`home-after.txt`。
- **注意**：默认 home 路径按 `/data/app/el2/100/base/<bundle>/haps/entry/files/mihomo` 猜；若 `hdc shell ls` 无权限或路径不同，用 `-HomeDir` 传真实路径——脚本会明确报"home 不可读"，不会静默跳过。

### 项 6 HAP 打包（`60-hap-package.ps1`）

- **前置门禁**：集成已完成。脚本检查 `module.json5` 声明 `MihomoVpnAbility`、`libs/arm64-v8a/` 两个 `.so`、`rawfile/config.min.yaml` 和 `main_pages.json` 路由；任一缺失即 `blocked` 并列出缺失项。
- **前置满足后**：`-Run` 执行 `ohos/build-native.ps1 -Configuration Debug`，退出 0 且找到新 `.hap` 才算 `pass`，并记录路径、字节数、sha256。
- **证据**：`hap-package.log`、`hap-package.json`、`build-<Configuration>.log`。

### 项 7 自动恢复（`80-auto-recovery.ps1`，P1 第二批）

- **前置**：装好本轮 Debug HAP，且会话处于 active gVisor TUN。
- **三项判据**：① fault-stop 注入后 35 s 内出现新的 `mihomo-p1 recovery attempt=N ok=true`，随后
  `/configs` 仍是启用 gVisor 的 TUN；② `force-stop` 后**普通**启动（不带 `mihomoDev`）按
  `mihomo.run.requested` 恢复会话；③ 显式 `stop` 之后普通启动**不得**复活会话。
- **证据**：`auto-recovery.json`（`faultInjected`、`kernelFaultRecovery`、`kernelFaultReadyMs`、
  `ordinaryLaunchRecovery`、`ordinaryLaunchReadyMs`、`explicitStopHonored`、配置前后 SHA-256）、
  `result-auto-recovery.json`、`commands.log`。
- **失败分两类**：`faultInjected=false` 是注入通道问题（标志文件没被 VPN 进程消费）；
  `faultInjected=true` 而无恢复行才是监控未恢复。两者不能混记。

### 项 8 策略持久化（`85-policy-persistence.ps1`，P1 第三批）

- **前置**：本轮 Debug HAP（含 `dev-config` / `select` / `dev-config-clear` 三个 debug 入口命令）。
- **四步判据**：① `dev-config` 写入双节点配置（日志给出两个路径且含 `store-selected=true ok=true`）；
  ② 停止并重启后 `/proxies/PROXY` 的 `all` 为 `node-a,node-b` 且 `now` 为 `node-a`，说明内核加载的是
  持久化配置而不是打包模板；③ `select` 后 REST `now` 为 `node-b`；④ 再次停止重启后 `now` 仍为 `node-b`
  （选择经内核 cache.db 还原），且保存配置的 SHA-256 前后一致。
- **证据**：`policy-persistence.json`（`devConfigApplied`、`kernelRestarted`、`nowAfterDevConfig`、
  `nowAfterSelect`、`nowAfterRestart`、`policyPersisted`、配置前后 SHA-256）、
  `result-policy-persistence.json`、`commands.log`。
- **收尾**：脚本 `finally` 停会话并执行 `dev-config-clear`，把设备还原到打包模板。
- 与项 7 一样不在 `run-all.ps1` 步骤表内，单独执行；设备不在场时结果为 `blocked`，不得记 pass。

### 项 9 MCP 设备链路（`90-mcp-device.ps1`，P5 验收第 1、2 条）

- **链路**：MCP 客户端（stdio）→ `mcp/dist/index.js` → `hdc fport tcp:19090 -> tcp:9090` → 设备内核
  `external-controller`。
- **前置**：装好 Debug HAP、App 在跑、VPN 会话已启动（控制器在 9090）、`mcp/dist` 已构建（`cd mcp; npm run build`）。
- **脚本动作**：检查 hdc/设备 → 建 fport → `Invoke-Controller /version` 证明 fport 通 → 起 MCP Server
  驱动 8 个工具 → 用 controller REST 回读 `select_proxy` 效果并还原。
- **判据**：8 工具清单、`v1.19.35`、代理组非空、`select_proxy` 回读生效且能还原、`test_delay`/
  `test_group_delay`、`get_recent_connections`/`get_traffic` 结构正确、工具输出不含 secret、stdout 只有
  JSON-RPC 帧；`-Subscription <name>` 才执行真实 provider 重取。
- **证据**：`result-mcp-tools.json`（逐项 PASS/WARN/FAIL）、`mcp-device.log`、`result-mcp-device.json`。
- **主机自测**：无设备时可用 `-ControllerUrl http://127.0.0.1:9199` 对 PC 回环内核跑同一驱动（本轮实测
  11 PASS / 1 WARN / 0 FAIL）；`run-all.ps1` 已接入该项，无设备时与其它项一样 `blocked`（退出码 2），
  绝不记 pass。

---

## 2. 证据格式（每次执行都必须留下）

```
build/device-evidence/<yyyyMMdd-HHmmss>-run-all/
├── commands.log                 # 每条 hdc 命令 + 退出码 + 原始输出
├── preflight.json               # 设备型号/API/可用空间/包安装/控制器初始状态
├── result-<item>.json           # 每项判决：status/item/reason/evidence/at
├── summary.json                 # 汇总表
├── body-*.json                  # 三接口原始响应
├── connections-before/after.json
├── home-before/after.txt
└── start-stop.log / stage-timing.json / hap-package.json ...
```

写判决的三条硬规则：

1. **只写观察到的东西**：状态只有 `pass` / `fail` / `blocked`；看不到证据就是 `blocked`。
2. **不改原始输出**：`commands.log` 里的设备回话不得编辑；判决理由要能引用其中的行。
3. **不跨设备复用**：换机、换包、换密钥都要重跑，旧证据目录保留但不得当作新结论。

---

## 3. 失败与回滚

| 现象 | 处置 |
|---|---|
| `tri-interface` 401 | 冒烟页密钥与 `-Secret` 不一致；重新抄，不要改代码放宽鉴权 |
| `start-stop` 在某轮 ready 超时 | 保存 `start-stop.log` 与 hilog 尾部；把该轮 `stage` 字段（失败阶段名）写进问题单 |
| `stage-timing` 显示某段 > 10 s | 记录段名与毫秒数，附 `p0-stages.json`；先判断是否 Debug 首启 |
| `tun-forwarding` 无 chains | 检查规则模式与出站；不要用"ping 通"代替 |
| `background-recovery` home 不可读 | 用 `-HomeDir` 重跑；仍不可读则记录为"沙箱限制"，不当作通过 |
| 设备在验收中掉线 | 重跑整轮；`commands.log` 会显示 hdc 错误 |

回滚：本执行单不改任何产品代码；若验收过程中改了配置，卸载重装调试包即可回到初始状态。

---

## 4. 自检（无设备也能跑）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\test_device_scripts.ps1
```

58 项断言，分五组：

1. `tools/device/` 下全部 `.ps1`（当前 12 个，含本节的变异脚本与 85 号）可被 PowerShell 解析；
2. 五阶段判决、`/connections` 判决、ability 门禁判决的夹具用例（含 `extensionInfos` 夹具、"仅被权限提及"不算声明、空 dump 与不可解析 dump 都不得判"未声明"）；
3. 门禁接线：桩 `hdc` 供应同形 dump 时，缺 ability 必须返回 2 且写 `blocked` 记录、有 ability 必须返回 0；5 个内核驱动脚本（`10/20/30/40/50`）的源码里必须出现 `Assert-MihomoAbility` 调用（`60-hap-package` 故意排除：它查仓库不查设备）；
4. 无设备场景用**桩 hdc**（恒回 `[Empty]`）模拟，避免真机在场时 `run-all` 不再全 `blocked` 而让断言以错误原因通过；
5. `run-all` 必须退出 2、必须产出证据目录、每项结果文件必须写 `blocked`。

最近一次实跑（2026-12-17 00:56，无设备）：`DEVICE_SELFTEST_OK checks=58`、退出 0；设备在场的那次
（2026-12-16 19:06）同一脚本两次连续通过、退出 0。

变异验证（2026-12-16，`tools/device/mutate_device_scripts.ps1`，日志在 `build/device-mutations/`）：

| 变异 | 效果 | 判决 |
|---|---|---|
| `d1-drop-extension-section` 从段列表删掉 `extensionInfos` | `FAIL an extension ability inside extensionInfos is a declaration API 26 keeps VPN extensions out of abilityInfos` + `FAIL the gate lets the item run once the ability is declared code 2` | 被杀（2 条） |
| `d2-gate-never-blocks` 把 `if (-not $probe.Declared)` 改成 `if ($false)` | `FAIL the gate blocks when the installed bundle lacks the ability code 0` | 被杀（1 条） |
| `d3-drop-gate-call` 把 `10-tri-interface.ps1` 里的门禁调用换成 `Write-Output` | `FAIL kernel-driving item calls the ability gate: 10-tri-interface.ps1` | 被杀（1 条） |

三条变异还原后自检回到 `DEVICE_SELFTEST_OK checks=48`、`DEVICE_MUTATION_OK killed=3 restoredExit=0`。

更早一轮变异（同一文件族）：把 `Select-ProxiedConnections` 的"必须带 host/destinationIP"判断删掉后，自检报 `FAIL only chains+destination entries count as proxied got 2`。
