# P1 首批交付：持久化配置读取与启动基线

阶段：**P1 进行中**。P0 六项通过后开始；本批完成配置优先级修复、启动边界计时及 Debug 实机验证，
不代表 P1 整阶段验收通过。日期为 2026-12-16，设备记录时间 UTC+08:00。

## 已完成

- `app/ets/core/RawConfig.ets`：有保存配置时读取模块 filesDir/mihomo/config.min.yaml；仅文件不存在时读 rawfile。
  已保存文件为空、缺少运行时占位符或读取失败时明确失败，不用默认配置静默覆盖。
- `app/ets/core/MihomoController.ets`：首次启动才写入未渲染模板；后续启动保留文件字节。secret 与 fd 仍仅运行时注入。
- `app/ets/core/StartupMetrics.ets`、`vpn/MihomoVpnAbility.ets`：记录第一次桥接调用、配置读取、TUN 创建、
  控制器启动及 Ability 总耗时，保存 p1-startup.json。entry 副本与 canonical 源码逐字节同步。
- `tools/device/70-startup-baseline.ps1`：采集 cold/warm/recovery，每次确认 active gVisor TUN、持久化来源、
  凭据稳定；拒绝缺失或与上次完全相同的旧计时文件。recovery 是显式重新启动，非自动恢复。

## 构建与测试环境

Windows PowerShell 5.1；DevEco API 26 / 26.0.0.105 Release SDK；SGT-AL10 / API 26；mihomo v1.19.35。
完整门禁 `tool/ci_native.ps1` 退出 0，71.91 秒：CTest **69/69**、ArkTS/Node **225/225**、
API 20 兼容包，以及 API 26 Debug/Release HAP 各 11 项检查均通过；审计 blocking=0 / unverified=11。
另有 ArkTS 静态检查通过、设备脚本自检 **56 项**。

测试新增 5 项覆盖：保存配置优先读取、首次缺省、空/已渲染文件拒绝回退、控制器不覆盖保存文件、首次持久化无 secret/fd。

## 实机验收与基线

新 Debug HAP 覆盖安装；第一次计时为 bridge 28 / config 1 / TUN 58 / controller 67 / total **154 ms**。
随后每组采样 3 次，全部来源为 persisted，控制器中的 TUN 为启用的 gVisor：

| 场景 | 采样 | Ability 耗时范围 ms | 平均 ms | hdc 命令到 ready 范围 ms |
| --- | ---: | ---: | ---: | ---: |
| 冷进程启动 | 3 | 119–135 | 128.7 | 3602–3833 |
| 同进程 VPN 热重启 | 3 | 143–158 | 149.7 | 2417–2470 |
| force-stop 后启动 UI，再显式启动 VPN | 3 | 104–125 | 114.3 | 2736–2934 |

Ability 边界从 onCreate 开始到控制器验证完成，含首次 NAPI/Go 调用和 TUN 创建；不含进程装载、ArkTS 模块导入或文件落盘。
hdc 数字包含命令执行和 hilog 轮询，不能作为用户看到的启动耗时。旧 P0 的 35–38 ms 只计控制器五阶段，
与新 Ability 总耗时不具备直接比较条件；小样本热启动更慢也不能推导退化或优化幅度。

新增旧计时拒绝门禁后另跑三场景各一次，分别为 144 / 139 / 121 ms，均通过。
回收复验：PID 40342 → 空 → 41303，TUN 释放，配置 SHA-256
`3eadd86a0604f6ab02c6a6de7fb0a95d5193803b5e628c7dcaf7a95cd4213138` 前后相同，凭据保留，
显式重启后接口 200、匿名 401、active TUN 均通过。`kernelAutoRestart=false`。

证据目录：`build/device-test/mihomo-p1-20261216/`；主基线 startup-baseline.json，
补充 freshness-check/，回收与接口 recovery/。完整门禁日志：`build/logs/mihomo-p1-ci.log`。
测试结束已停止测试 VPN、确认无 TUN/测试监听并移除 hdc 转发；保留应用数据。
屏幕超时恢复请求返回 failed，未将其记录为恢复成功；PowerManagerService dump 仍显示 600000 ms。

## 产物与体积

| 产物 | bytes | SHA-256 |
| --- | ---: | --- |
| build/native-delivery/Debug/entry-default-signed.hap | 81,172,012 | 3eb1e99f9abcac1bbc434127645c66643001336b2bb451c2a2c1cd5fee8675aa |
| build/native-delivery/Release/entry-default-signed.hap | 75,540,132 | c9f18bb39a54f275f25e6c63a6b4eda5395b639934448bd18cb720bbaadc9974 |

内核 .so 未改；本批未进行体积优化。Release 只有构建/包门禁结论，未进行 Release 实机运行。

## 接口偏差、已知问题与后续

REST 契约未变。设备 hdc file send 未能写入应用沙箱（permission denied），未替换设备配置；
保存自定义配置不回退由回归用例证明，设备此次证明原有保存文件读取、凭据稳定、配置哈希保留。

P1 尚需：自动恢复监控的实机复验（见下节）、当前策略持久化的实机复验（85 号脚本）、GODEBUG inittrace/pprof、
缓存与启动阻塞优化、发布瘦身及 Release 实机验证。强制停止后不能宣称自动唤醒。
没有提交或推送代码；本批无新增用户决策事项。

## P1 第二批：自动恢复监控（代码完成，实机未验证）

`app/ets/core/KernelRecovery.ets` + `vpn/MihomoVpnAbility.ets`：会话存活期间每 5 s 检查
`core.kernelIsRunning()` 与控制器 `/configs` 的 `tun.enable`；连续 2 次不健康才重建
（停止内核 → 销毁旧 TUN 连接 → 用同一 want 重新 `startSession`），最多 3 次，耗尽后停止内核并释放
TUN（`failAndQuit`）。单次抖动不触发重建，避免把慢启动误判为故障。

**覆盖边界**：监控协程与内核同处 VPN 扩展进程，进程被系统杀死时监控一起消失。因此本机制只覆盖
"进程存活但内核停止/TUN 失效"，不覆盖进程级被杀；后者仍靠用户/系统重新拉起 UI 后
`restoreMihomo()` 按 `mihomo.run.requested` 恢复，两者是不同层次，不能互相替代。

**故障注入通道**：`tools/device/80-auto-recovery.ps1` 用
`aa start ... --ps mihomoDev fault-stop` 下指令，而 `aa start` 拉起的是 UI 进程的 `EntryAbility`，
内核与监控在 VPN 扩展进程里。2026-12-16 22:37 的第一次实机运行正是在这里失败：Debug 入口在 UI 进程
直接调用 `kernelStop()`，对 VPN 进程的内核没有任何作用（UI pid 12685 / VPN pid 12762），日志里既没有
注入行也没有恢复行，脚本按"无新恢复标记"失败。这是注入点选错进程，不是监控不工作，因此当时那一次不能
记作监控失败的证据。修正后 Debug 入口只写标志文件 `<filesDir>/mihomo/dev-kernel-fault`，由扩展进程在
下一次轮询消费并 `kernelStop()`，日志分别为 `mihomo-p1 fault injected kernel-stop ok=...` 与
`mihomo-p1 recovery attempt=N ok=...`。标志文件只有 `BuildProfile.DEBUG` 的 `DevMihomoEntry` 会写，
Release 包内没有写入方；轮询代价是每 5 s 一次 `accessSync`。

路径同一性不用假设：扩展进程自己的 hilog 把记录目录写成
`/data/storage/el2/base/haps/entry/files/mihomo/p0-stages.json`
（`build/device-test/mihomo-20261216/tun-compat-start-hilog.txt`），UI 进程侧的
`background-recovery.json` 里 `homeDir` 是
`/data/app/el2/100/base/com.aquascope.app/haps/entry/files/mihomo`——同一个模块目录的两种沙箱视图。
两侧都取模块级 `context.filesDir`（不是 `getApplicationContext().filesDir`），所以标志文件落在同一路径。

脚本已把两类失败分开报告：`faultInjected=false` 表示注入没有被 VPN 进程消费（通道问题），
只有 `faultInjected=true` 且无恢复标记才是监控未恢复。证据新增 `faultInjected` 字段。

**本轮状态（2026-12-17 00:00）**：canonical ArkTS 静态检查通过（9 文件，仅容忍 TS28014），
`tool/check_mihomo_entry.py` 通过（canonical/entry 逐字节一致），`tools/p0_check.ps1` 主机门禁
`P0_CHECK_OK`（设备脚本自检 57 项），Debug HAP 重建通过 `MIHOMO_HAP_OK`；完整门禁
`tool/ci_native.ps1` 退出 0，79.14 s：CTest 69/69、Node 232/232、api20 兼容包 `warnings=0`、
Debug/Release HAP 内容检查通过、审计 blocking 0 / unverified 11，日志 `build/logs/p1-fault-ci.log`。
该轮产物：Debug HAP 81 185 772 B / sha256 `5b71d2141733f485…`，Release HAP 75 549 901 B /
sha256 `c52eeb743f50c791…`，包内 `libs/arm64-v8a/libmihomo.so` 64 290 720 B、
`libmihomo_napi.so` 16 568 B（磁盘上的 vendored 内核 64 290 912 B，差 192 B 来自打包时的对齐/剥离）。
23:49 起 `hdc list targets` 为空，80 号脚本本轮**没有**有效的实机结论，不得记为 pass；
设备恢复后需覆盖安装 Debug HAP、重跑 `80-auto-recovery.ps1`，把 fail/pass 与 `faultInjected`、
`kernelFaultReadyMs`、`ordinaryLaunchReadyMs` 写回本文件。

## P1 第三批：当前策略持久化（代码完成，实机未验证）

目标是任务书验收条件"回收或异常退出后自动恢复，配置与当前策略不丢失"里的策略部分：用户在 select 组里
选中的节点，必须在内核重启（含 supervisor 重建、显式 stop 后再启动）之后仍然是同一个节点，而不是退回
配置里的第一个节点。

**内核侧证据（vendored v1.19.35 源码，不需要改内核）**

- `config/config.go:365-366`：`RawConfig.Profile` 支持 `store-selected`（`:864-867` 解析）。
- `hub/executor/executor.go:440-447`：`updateProfile` 在 `StoreSelected` 为真时用
  `cachefile.Cache().SelectedMap()` 对各 select 组 `patchSelectGroup`，把上次选择还原回组。
- `component/profile/cachefile/cache.go:33-45` 把选择写进 bbolt 的 `selected` bucket（`:53` 读回）；
  cache.db 位于 `mihomo_init` 设置的 home（`core/mihomo-bridge/main.go:112-137` 的
  `SetHomeDir` + `config.Init`），与 `config.min.yaml` 同目录。

**实现**

- `core/config/config.min.yaml` 与 entry rawfile 逐字节新增 `profile: {store-selected: true}`。
- `data/MihomoApi.ets`：新增 `selectProxy(group, target)`（`PUT /proxies/{group}`，body
  `{"name": target}`，内核回 204 视为成功）与 `getProxy(name)`（`GET /proxies/{name}`，读 select 组的
  `now`）。契约里 `/proxies/{name}` 的 PUT 前置条件就是 group 可 select。
- `DevMihomoEntry.ets`（仅 `BuildProfile.DEBUG`）新增三条命令，供设备脚本驱动，不需要 UI 点击：
  - `dev-config`：把双节点配置写到 `<filesDir>/mihomo/config.min.yaml` 与
    `getApplicationContext().filesDir` 下的同名路径。两个根都写是因为 UI 进程与扩展进程的沙箱视图不同
    （见上一节路径同一性），内核最终读哪个由它自己的 context 决定，hilog 会把两个路径都打出来。
    内容 = P0 模板 + `profile.store-selected` + 两个不可达 socks5 节点（node-a / node-b）+
    `MATCH,DIRECT`；测试只走 REST，不发送流量。
  - `select`：`PUT` 选择 node-b（`--ps target` 可覆盖），再 `GET` 组读 `now`，日志
    `select group=PROXY target=node-b now=node-b ok=true`。
  - `dev-config-clear`：删除两处持久化配置，让内核回到打包模板。
- 为什么先放 debug 入口：策略切换的真实 UI 入口属于 P2（订阅/节点/策略页），本批先把
  "选择 → 内核写 cache.db → 重启还原" 的链路做实；UI 接线时直接调用 `MihomoApi.selectProxy` 即可。

**主机验证（2026-12-17 00:56–01:00）**

- `test/ohos_mihomo_policy_test.cjs` 6/6 通过：PUT 路径/方法/body/鉴权头；`getProxy` 读 `now`；
  `dev-config` 双根写入且内容含 `store-selected`、两个节点、TUN 占位符；`dev-config-clear` 双根删除；
  `select` 模式日志与请求；canonical 与 rawfile 两份模板都含 `store-selected`。
- `tool/check_mihomo_entry.py` = `MIHOMO_ENTRY_OK`（canonical/entry 逐字节一致）。
- `mihomo/tools/typecheck_arkts.ps1` = `TYPECHECK_OK`（9 文件，仅容忍 TS28014）。
- Debug HAP 重建 = `MIHOMO_HAP_OK`（`build/logs/p1-policy-build.log`），`DevMihomoEntry` 参与 ArkTS 编译。
- `tools/device/test_device_scripts.ps1` = `DEVICE_SELFTEST_OK checks=58`（85 号脚本可被解析）。
- 完整门禁 `tool/ci_native.ps1` 退出 0、75.01 s：CTest **69/69**、Node **238/238**、api20 兼容包
  `COMPAT_OK warnings=0`、Debug/Release HAP 内容检查通过、审计 blocking 0 / unverified 11
  （`build/logs/p1-policy-ci.log`）。本轮 Debug HAP 81 199 581 B / sha256 `cc2e195644773eef…`，
  Release HAP 75 553 936 B / sha256 `e0d112e20a9a526b…`。

**设备脚本 `tools/device/85-policy-persistence.ps1`（本轮未运行：设备 00:05 起为空）**

1. force-stop 后启动一次，确保内核 home 已建立（`dev-config` 不负责创建应用私有目录）。
2. `dev-config` 写入持久化配置，记录保存配置的 SHA-256。
3. `stop` → 等控制器关闭 → 再启动：断言 `/proxies/PROXY` 的 `all` 为 `node-a,node-b`（持久化配置确实被
   加载）且 `now` 为 `node-a`（组默认取第一个）。
4. `select`：断言 hilog 的 `now=node-b ok=true` 与 REST 的 `now=node-b`。
5. `stop` → 再启动：断言 `now` 仍为 `node-b`（cache.db 还原），配置 SHA-256 不变。
6. 证据 `policy-persistence.json` / `result-policy-persistence.json`；`finally` 停会话并
   `dev-config-clear`，把设备还原到打包模板。

**状态**：链路在"代码 + 主机门禁"层面已闭合；设备结论为空。设备恢复后覆盖安装本轮 Debug HAP，重跑
85 号脚本，把 `devConfigApplied`、`kernelRestarted`、`nowAfterDevConfig`、`nowAfterSelect`、
`nowAfterRestart`、`policyPersisted` 与配置哈希写回本节。

**边界**：UI 策略页与订阅节点加载仍未实现（P2）；本批未改内核、原生契约与 MCP 工具；内核只在
kernelInit 之后写 cache.db，所以"重启前至少成功启动过一次"是已知前提。

## P1 完成度审计（2026-12-17 07:00，任务书 P1 七项 + 四项验收）

**七项任务**

| # | 任务 | 状态 | 证据 / 缺口 |
|---|------|------|-------------|
| 1 | GODEBUG=inittrace、阶段时间戳、pprof 基线 | 部分 | 阶段时间戳已落地：`MihomoVpnAbility.startSession` 记录 bridge/config/tun/controller/total 五段（`StartupMetrics.ets`），写 `mihomo/p1-startup.json` 并打 hilog `mihomo-p1 startup {json}`；内核 `p0-stages.json` 记录五阶段。`GODEBUG=inittrace` 主机侧已有 5 次基线（见下节），pprof 经 controller 探测为 404（内核未暴露）；设备侧仍待。`70-startup-baseline.ps1` 本轮修正了读数通道（原脚本读 UI 沙箱路径，而指标由扩展进程写在 `/data/storage/el2/...`，hdc shell 不可读）；冷/热/恢复耗时表待设备生成。 |
| 2 | 订阅拉取、非必要 DNS 探测移出启动阻塞路径 | 适用性满足（当前范围） | 启动路径只有 `loadKernelConfig`（读沙箱或 rawfile）与 TUN 创建，没有订阅拉取或 DNS 探测；订阅属 P2，实现时必须本地缓存且不得阻塞启动（约束已写入 P2）。 |
| 3 | 规则/GeoIP/GeoSite 按需加载或缓存 | 当前不适用，约束已记 | 打包模板只有 `MATCH,DIRECT`，HAP 内无 geodata/mmdb/mrs 条目（本轮 HAP 清单核对），不存在全量解析；引入规则集（P2/P4）时再补按需加载的定义与验收。 |
| 4 | 内核常驻、异常退出检测、轻量恢复、恢复后加载持久化配置 | 代码完成，设备未验证 | `KernelRecovery`（5000 ms 轮询、连续 2 次失败、最多 3 次重建、僵尸进程自愈）+ `80-auto-recovery.ps1`；持久化配置与策略：模板 `profile.store-selected: true` + `85-policy-persistence.ps1`；主机链 `ohos_mihomo_recovery_test.cjs`、`ohos_mihomo_prefs_test.cjs`、`ohos_mihomo_policy_test.cjs`。 |
| 5 | lite geodata、`.mrs`、单 ABI、`-trimpath`、去调试信息 | 构建级完成 | `build_so.ps1`：Release `-w -s -buildid=`、Debug `-w`、两者 `-trimpath`、GOARCH=arm64；HAP 仅 `libs/arm64-v8a` 六个库；无 geodata 可精简；`.mrs` 未引入（无 rule-provider）。 |
| 6 | 调试期保留符号；发布 strip 后验证 JNI/NAPI 导出与启动 | 构建级完成，一处偏差 | 内核 debug 71,284,328 B（`mihomo/build/arm64/debug`，未 strip）与 release 64,290,720 B（HAP 内）；`verify_so.ps1` 校验 ELF 与导出。偏差：`entry/libs` 是人工同步的发布库，Debug HAP 里同样是 strip 内核；设备崩溃定位需按 runbook 用 `mihomo/build/arm64/debug/libmihomo.so` 替换 `entry/libs` 再打包，未自动化（避免版本库二进制反复漂移）。 |
| 7 | UPX、garble 独立实验 | 未做（延后，可选） | 不影响主分支；需要时单独分支实验并记录体积/启动差异。 |

**四项验收**

| 验收 | 状态 | 说明 |
|------|------|------|
| 冷/热/恢复耗时与包体积对比表 | 部分 | 体积：Debug 81,199,581 B / Release 75,553,936 B，内核 64,290,720 B；耗时表缺，`70-startup-baseline.ps1` 已就绪，待设备。 |
| 回收/异常退出后自动恢复，配置与当前策略不丢 | 代码+主机链完成，设备未验证 | 见第 4 项。 |
| 恢复过程中无死锁、无配置回退、无重复监听 | 代码审计通过 | 单例 controller、`destroy -> 重建` 顺序、策略由 cache.db 还原；设备未验证。 |
| 发布包无多余 ABI、全量无用 geodata、调试资源 | 通过（主机核对） | HAP 清单只有 `libs/arm64-v8a/*` 六项；无 geodata/mmdb/mrs；`libmihomo.so` 为 Release strip 构建、`libmihomo_napi.so` 16,568 B。 |

**结论**：P1 的代码与构建侧已闭合（7 项中 3 项完整、2 项为当前范围的适用性判断、1 项部分、1 项可选延后）；
**验收层面的耗时表与恢复/策略实机证据仍未取得**——设备自 00:05 起不在线，且用户明确先写代码、实机押后。
待设备恢复后按 `70-startup-baseline.ps1`、`80-auto-recovery.ps1`、`85-policy-persistence.ps1` 顺序补证，
即可关闭 P1；期间进入 P2 不改变 P1 这两项挂账。

## P1 主机侧启动基线（GODEBUG inittrace，2026-12-17 18:05）

工具：`mihomo/tools/profile-startup.ps1`（可重复执行）。被测对象是同一份内核源码构建的
Windows amd64 可执行文件 `build/tmp/mcp-kernel/mihomo.exe`（v1.19.35，sha256 见证据 JSON），
`-Runs 5`；配置固定为 `mixed-port: <空闲端口>`、`external-controller: 127.0.0.1:<空闲端口>`、
`Proxy` selector = `[DIRECT, REJECT]`、`MATCH,DIRECT`，每轮以 `GODEBUG=inittrace=1` 启动，
从进程 spawn 起 20 ms 轮询 `/version`，首次 200 记 `controllerReadyMs`；同时对
`/debug/pprof/` 做一次探测。

| 轮 | controllerReadyMs | 包 init 完成 @偏移 | 采样点 | 采样 CPU | 采样工作集 |
|----|------------------:|------------------:|-------:|---------:|-----------:|
| 1 | 534.1 | 200 ms | 725 ms | 140.6 ms | 23.2 MB |
| 2 | 515.2 | 203 ms | 583 ms | 62.5 ms | 23.2 MB |
| 3 | 515.3 | 199 ms | 583 ms | 78.1 ms | 23.7 MB |
| 4 | 508.3 | 196 ms | 574 ms | 93.8 ms | 23.2 MB |
| 5 | 507.6 | 196 ms | 575 ms | 62.5 ms | 23.3 MB |
| 均值 | **516.1** | 198.8 ms | 608 ms | 87.5 ms | 23.3 MB |

证据目录：`build/device-evidence/startup-profile-20261217-180544/`（`startup-profile.json` +
每轮 `init-trace-N.log`）。

**结论与边界**

- 主机（amd64）冷启到 controller 就绪 507.6–534.1 ms，均值 516.1 ms；Go 包 init 完成
  185–203 ms、350 个包。`inittrace` 的 `@偏移` 是**自进程启动起的累计时间**，不是单包耗时，
  不能相加（首版脚本曾按“每行耗时求和”，得到 33–42 s 的假数字，已修正）。
- `/debug/pprof/` 经 controller 返回 404：固定内核不暴露 pprof，且现有约束不允许改内核。
  “pprof 基线”在不改内核的前提下无法满足，按偏差记录，不以其它数字冒充。
- 本节是**主机基线**，不是设备验收：设备 arm64 的冷启/热启/恢复耗时表仍需
  `70-startup-baseline.ps1` 在设备上采集；采样时间点在首个 200 之后（574–725 ms），
  脚本会在 JSON 里记录 `sampleAtMs` 而不是伪装成精确 500 ms。

### 启动副作用核对（P1 #2 主机侧，2026-12-17 18:39）

`profile-startup.ps1` 在每轮 controller 首次返回 200 后立刻用 `Get-NetTCPConnection
-OwningProcess <pid>` 抓该内核进程自己的 socket，写进 `startup-profile.json` 的
`socketCount` / `externalRemotes` / `sockets` 字段（验证“启动路径没有隐藏的订阅/DNS 探测”）。

| 轮 | readyMs | 本机 socket | 非回环 remote |
|----|--------:|------------:|--------------:|
| 1 | 557.4 | 3 | 0 |
| 2 | 514.8 | 3 | 0 |
| 3 | 514.3 | 3 | 0 |
| 4 | 514.8 | 3 | 0 |
| 5 | 515.2 | 3 | 0 |

证据：`build/device-evidence/startup-profile-20261217-183917/`。3 个 socket 是
controller 监听、mixed 监听与 mixed 端口对应的回环 socket，全部 `127.0.0.1`/`::` 系，
`externalRemotes=0` 说明启动时没有任何外联（订阅、geo、DNS 探测都不在启动路径上）。

应用侧同样只有显式动作才联网：订阅拉取在 `MihomoIndex.ets:192`、`MihomoModules.ets:118/149`
（用户点“导入/更新”），启动只做 `restoreMihomo`（恢复上次运行意图）。本项主机侧已闭合；
设备上仍需确认 `hilog` 中无网络初始化报错。

### 构建裁剪与 garble/UPX 实验（P1 #4/#5 主机侧结论，2026-12-17 19:20）

- 现有构建已包含 `-trimpath -buildvcs=false`（`mihomo/core/build_so.ps1:116` 与 `:140`），
  Release 用 `-ldflags "-w -s -buildid="`；Release kernel 81,706,400 B。
- 公平对比：用与生产相同的 flags（`-tags with_gvisor -trimpath -buildvcs=false
  -ldflags "-s -w -buildid= -X ...Version=v1.19.35"`）构建 Windows amd64 内核，
  产物 60,446,720 B、sha256 `8724A1E2…`；启动并查询 `/version` 返回 `v1.19.35`，
  证明 `-trimpath/-s -w` 不影响加载。
- **garble**：从模块缓存构建出 garble v0.14.2（Go 1.24.5；`go install` 对 v0.12–v0.18
  报 `does not contain package`/`unknown revision`，改为在 modcache 源目录 `go build`）。
  对内核源码执行 `garble -literals build` 失败：
  `//go:linkname refers to net/http.(*Transport).RoundTrip - add import _ "net/http"`
  （`github.com/metacubex/http` 依赖对 net/http 内部符号的 linkname，garble 无法收敛）。
  → **不采用**（在当前固定内核上不可用；换内核不在本轮范围）。
- **UPX**：主机没有 `upx`（`where upx` 为空），且 OHOS 的 dlopen/校验对压缩段没有证据，
  → **不采用**，也不假装实验通过。
- **geodata**：仓库与 HAP rawfile 都没有 `.dat/.mrs`，模板配置没有 GEOIP/GEOSITE 规则，
  因此没有“lite geodata/`.mrs`”可裁；内核按需下载 geo 的行为在启动路径上未发生
  （上一节的 socket 快照为 0 外联）。若未来内置规则集，再引入 `.mrs`。

## 2026-12-17 20:04 真机验收（设备 5MT0226331013880）

证据目录：`mihomo/build/device-evidence/20261217-200448-run-all/`（`run-all.ps1 -BundleName com.aquascope.app -SkipHap`，8 pass / 2 fail；首跑记录，最终状态见下方“两项设备项已复验”）。以下数字均来自该目录 JSON，未四舍五入改写。

- **#1/#7 启动基线**（`startup-baseline.json`，`70-startup-baseline.ps1`，9/9 `tunEnabled=true`、`configSource=persisted`）：commandReadyMs cold = 3591 / 3749 / 3859 ms，warm = 2559 / 2575 / 2545 ms，recovery = 2767 / 2886 / 2712 ms；对应 native `metrics.totalMs` 137–155 ms（bridge 27–44、tun 27–45、controller 52–77）。主机侧 pprof 仍 404（内核未暴露），冷/热/恢复表见上。
- **#3/#8 自动恢复**：`80-auto-recovery.ps1` 单跑 pass —— kernel-fault 6950 ms、ordinary-launch 1755 ms、explicit-stop 通过（`build\logs\r13-80b.log`）；`auto-recovery.json`：kernelFaultRecovery/ordinaryLaunchRecovery/explicitStopHonored 全 true，faultInjected=true，kernelFaultReadyMs 8159，ordinaryLaunchReadyMs 1763，前后配置哈希 `7207cdcf0bf8ee7f754c0738d742b56afa0f9621f5980d04ca162b863703871c` 一致。
- **#3 策略持久化**：`85-policy-persistence.ps1` 独立运行 pass —— `POLICY dev-config pass`（`/data/storage/el2/base/haps/entry/files/mihomo/config.min.yaml`）→ `persisted-config pass all=node-a,node-b now=node-a` → `select pass now=node-b` → `persist pass now=node-b after restart`（`build\logs\r13-85b.log`）。全量套件中同一脚本因上一轮 cache.db 已留下 node-b，在“起始必须是 node-a”的断言处失败（`now=node-b`），已改为接受 node-a/node-b 并改选另一节点（20:24 全量复验已通过，见下）。
- **#6 后台恢复**：`background-recovery.json` —— pid 39805→44793，configKept/stagesKept/configUnchanged/tunReleasedAfterKill/controllerSecretKept 全 true，explicitVpnRestart=true，kernelAutoRestart=false（进程被回收后由用户态显式重启 VPN，不是内核自恢复）。
- **start-stop / stage-timing**：20/20 轮通过（readyMs 1860、1964、1988、1972…，stopObserved/resourcesReleased 全 true）；stage-timing totalMs 53（init0/secret8/render0/start13/verify31）。

## 两项设备项已复验（2026-12-17 20:19–20:24）

20:04 首跑的 2 个 fail 已定位并修补复验，`run-all.ps1 -BundleName com.aquascope.app -SkipHap` 现在 **10/10 pass**，证据 `mihomo/build/device-evidence/20261217-201947-run-all/`（summary.json / 日志 `build\logs\r14-runall.log`）。

- `tun-forwarding` pass：`complete=true`，tcp=6，udp=2，fakeIpDns=3，rules=8；双向 UDP 例：`cloudflare-quic.com:443` up=2700 / down=3600（rule=Match，chains=DIRECT）、另一条 443 up=3637 / down=14084。根因与修法：`hdc shell ping www.example.com` 解析到真实 IP 104.20.23.154、流量绕过 VPN，TUN UDP 恒为 0（该方案已撤）；改为系统浏览器打开 `https://cloudflare-quic.com/`（QUIC/HTTP3）产生真实 app UDP/443，`40-tun-forwarding.ps1` 在 curl 后以 `aa start -b com.huawei.hmos.browser -a MainAbility -U <url>` 触发，实测可稳定观测 UDP（临时探针日志 `build\logs\r14-udpwatch.log`）。独立复验 `20261217-201900-tun-forwarding`：complete=true，tcp=6，udp=1，fakeIpDns=2，rules=7。
- `policy-persistence` pass：脚本改为兼容遗留 cache.db 选中节点：`Invoke-DevCommand -Target` 支持指定节点，接受起始 node-a 或 node-b 后改选另一节点并等其生效。复验 `nowAfterDevConfig=node-a → nowAfterSelect=node-b → nowAfterRestart=node-b`；独占复跑（起始遗留 node-b）`node-b → select node-a → restart node-a` 也 pass（`build\logs\r14-85.log`）。
- 其它复验数字：start-stop observed 20，readyMs 1875–2526；startup-baseline commandReadyMs cold 3753/3815/3848、warm 2595/2627/2701、recovery 4178/4096/4144（native totalMs 120–150）；auto-recovery kernelFaultReadyMs 11592、ordinaryLaunchReadyMs 1756、faultInjected=true；background-recovery pid 56626→60776，explicitVpnRestart=true、kernelAutoRestart=false；stage-timing totalMs=43；mcp-device 11 pass / 1 warn / 0 fail。
- 设备锁屏（`10106102`）处理：`hdc shell power-shell wakeup` 后恢复。
- 主机门禁：设备脚本自测 `DEVICE_SELFTEST_OK checks=59`；`tool/ci_native.ps1` 全量 EXIT=0（CI_TOTAL 78.96s，`build\logs\round14-ci.log`）。

## 长跑（P1 #9，2026-12-17 20:52–21:02）

`mihomo/tools/device/95-soak.ps1 -DurationSec 600 -IntervalSec 5 -TrafficIntervalSec 30`：120 个采样、
实测 597.2 s；VPN 扩展进程 PID 64509 全程不变，PSS 中位数 97110 → 108697 kB（+11587 kB，阈值 16384），
峰值 +12775 kB；controller 120/120 返回 200；浏览器流量约 14.2 MB。证据
`build/device-evidence/soak-20261217-2051/`（`soak.json`）与 `build\logs\r14-soak.log`；口径与边界见
`mihomo/docs/SOAK-20261217.md`。该证据关闭“没有任何长时间内存数据”的缺口，死锁/重复监听的故障注入仍未做，
P1 #9 保持 ⚠️。

全量 CI 21:17–21:20（`build\logs\round16-ci.log`）：`EXIT=0`、`CI_TOTAL 80.61s`，CTest 69/69、
Node 362/362、`COMPAT_OK api=20 warnings=0`、Debug+Release HAP OK、audit blocking 0 / unverified 11。
