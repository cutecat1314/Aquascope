# 真机验收记录（2026-12-17，设备 SGT-AL10）

本文件把 2026-12-17 晚间在真机上采集的证据集中到一处，便于按任务书逐阶段核对。
所有数字都来自下面的 `mihomo/build/device-evidence/` 目录，原始 JSON 可直接复核。

## 1. 环境与产物

| 项 | 值 |
|---|---|
| 设备 | HUAWEI SGT-AL10，HarmonyOS `SGT-AL10 7.0.0.130(SP6C00E130R5P3)`，API 26，序列号 `5MT0226331013880` |
| 数据分区 | 279 G 可用（`dataFree`） |
| 被测包 | `com.aquascope.app` Debug HAP（**验收当时安装**的包：`95,273,243 B / sha256 29D8EC83…`；此后两次重建：`requires-body` 修正 `95,273,243 B / 3343D52DA…`，MITM 导出原始报文 `95,287,898 B / 829B3D4E…`。**20261218 07:43 复验安装**：`95,287,900 B / sha256 D3F54DBAA56081F27BA0D64D8F7E7C79AAD9E5D5AB1E38E64A05E4AEA37D6F29`（dev-config 模板端口插值修正后重建）。**此后未再安装**的重建：K22 监听所有权 `95,391,450 B / 9C977F10…`、K27 连接页重连 `95,431,368 B / 0E9B9FD4…`、K28 整组测速 `95,444,422 B / F61C2498…`、K29 弃用路由 API 迁移 `95,444,149 B / sha256 3A8475D10EEB22BC7226A9A280350006BA084752CDAA3135AAB6DEE06CAD7E3B`（**复验安装于 07:43 的仍是 `D3F54DBA…`**）、P4 方案 A（goja `event`/`generic` + 模块 `[DNS]` 配置级合并）重建 Debug `95,519,896 B / sha256 BB20B34C81A240A0489CEDCDC279B3047EA68B7D24CE39A88C13759C3F499C3A`（**当前构建，未安装**）。**复验前需重装**；`00-preflight` 把当次 HAP path/size/sha256 写入 `host-artifact.json`） |
| 内核 | mihomo v1.19.35，arm64 `.so`，无内核改动 |
| 恢复脚本 | `mihomo/tools/device/run-all.ps1`，最终一轮 `20261218-075047-run-all` **11/11 pass**，`manual=false` |

## 2. P0 链路与接口

| 验收项 | 证据 | 结果 |
|---|---|---|
| `/version`、`/configs`、`/proxies` 真机可读 | `mihomo/build/device-evidence/20261218-075047-run-all/tri-interface.json`、`mihomo/build/device-evidence/20261218-075047-run-all/body-version.json`、`mihomo/build/device-evidence/20261218-075047-run-all/body-configs.json`、`mihomo/build/device-evidence/20261218-075047-run-all/body-proxies.json` | pass |
| 启停稳定 | `mihomo/build/device-evidence/20261218-075047-run-all/start-stop.json`（20 次） | pass |
| 阶段耗时 | `mihomo/build/device-evidence/20261218-075047-run-all/stage-timing.json` `totalMs=54` | pass |
| 后台回收恢复 | `mihomo/build/device-evidence/20261218-075047-run-all/background-recovery.json` | pass |

## 3. P1 启动与恢复

| 指标 | 证据 | 数值 |
|---|---|---|
| 冷启动（ABILITY → 控制器可用） | `mihomo/build/device-evidence/20261218-075047-run-all/startup-baseline.json` | 7856 / 7868 / 7751 ms（`commandReadyMs`，含设备脚本 force-stop+唤醒开销；应用内 `totalMs` 仍为 159/158 ms） |
| 热启动 | 同上 | 2595 / 2627 / 2701 ms |
| 恢复启动 | 同上 | 4178 / 4096 / 4144 ms |
| 内核侧耗时 | 同上 `metrics.totalMs` | 120–150 ms（config 0–1 ms） |
| 故障注入自动恢复 | `mihomo/build/device-evidence/20261218-075047-run-all/auto-recovery.json` | `kernelFaultReadyMs=11361`、`ordinaryLaunchReadyMs=2240`、配置哈希前后一致 `7207cdcf…` |
| 当前策略持久化 | `mihomo/build/device-evidence/20261218-075047-run-all/policy-persistence.json` | `node-b → select node-a → 重启后 node-a`，配置哈希 `76605e69…` 不变 |

## 4. P2 / P3

| 验收项 | 证据 | 结果 |
|---|---|---|
| 配置读回与三接口 | `mihomo/build/device-evidence/20261218-075047-run-all/tri-interface.json`、`mihomo/build/device-evidence/20261218-075047-run-all/body-configs.json` | pass |
| TUN 双向流量 | `mihomo/build/device-evidence/20261218-075047-run-all/tun-forwarding.json` | baseline=4、tcp=4、udp=1、fake-ip=2、rules=5、fresh=6，`complete=true`（含浏览器 QUIC `cloudflare-quic.com:443` 与 fake-ip DNS） |
| 10 分钟压力 | `build/device-evidence/soak-20261217-2051/soak.json` 与 `docs/SOAK-20261217.md` | pass；pss 稳定在 79–110 MB 区间（详见 SOAK 文档） |
| 连接页/流量页 UI 操作 | 未自动化 | 未覆盖（边界） |

## 5. P4 / P5

| 验收项 | 证据 | 结果 |
|---|---|---|
| MCP 8 工具真机调用 | `mihomo/build/device-evidence/20261218-075047-run-all/mcp-device-log.txt`、`mihomo/build/device-evidence/20261218-075047-run-all/result-mcp-device.json` | `11 pass, 1 warn, 0 fail`（warn 为实现偏差：select_proxy 只支持 selector 组） |
| 脚本/模块/系统代理 | 主机测试 | 见 `docs/TASK-BOOK-STATUS.md` P4 行 |
| MITM 解密链路 | 无 | **设备未验证**（设备自 22:58 起离线；CA 安装需用户授权） |

## 6. 边界（未由本次真机证据覆盖）

- MITM：CA 信任、解密 body、脚本钩子在设备上的实际执行。
- 网络场景：断网/网络切换后的恢复（当前仅覆盖“内核崩溃/显式停止”两种）。
- 并发压力：大流量/多并发下的丢包与时延（10 分钟 SOAK 是稳定性，不是吞吐基准）。
- UI 交互：配置表单、连接详情、MITM 页的点击级自动化。
- 死锁注入：P1 #9 未做系统性注入实验。

## 7. 复现

```powershell
# 全量设备回归（11 项）
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app -Secret <secret> -Cycles 20 -InstallHap -RunHap

# 10 分钟 SOAK
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/95-soak.ps1 -DurationSec 600

# P1 启动基线（重复采样）
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/70-startup-baseline.ps1 -Runs 3

# 校验本文引用的证据路径都存在（本地执行；CI 没有设备证据目录）
python mihomo/tools/check_acceptance_doc.py
```

证据目录：`mihomo/build/device-evidence/<时间戳>-<item>/`（每个 item 带 `result-*.json` 与原始 body/log）。

## 8. 01:26 增量（未上设备）

- **导出原始报文**（`MitmApi.exportRecord` + 页面“导出选中”）：一条记录导出为
  `<files>/mihomo/mitm/exports/<id>.json`（record + 请求/响应 body 各 512 KiB 上限），Node 4/4、
  全量 CI `EXIT=0`（Node 371/371）。**设备侧未验证**：需重装 HAP 后确认按钮可用、文件存在、内容与页面预览一致。
- 本轮 Debug HAP：`95,287,898 B / sha256 829B3D4E2FE6C4AF7E043E4AAE4A60A0EB4D0C2D9F4C260A8090810AA2AC9C00`。
- MITM 设备链路（CA 信任、内核→代理→上游、钩子生效）仍待设备与用户授权。

## 9. 一键验收（2026-12-18 01:56 起）

`mihomo/tools/device/run-all.ps1` 新增 `-InstallHap`（可选 `-HapPath`）：在跑 11 项验收前先
`hdc install -r` 装最新 Debug 签名 HAP（默认 `build/native-delivery/Debug/entry-default-signed.hap`，95,287,898 B）。

```text
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 ^
    -InstallHap -BundleName com.aquascope.app -Secret <secret> -Cycles 20
```

- 无设备：`DEVICE_ACCEPTANCE_BLOCKED no device for install`，exit 2（不伪装成功；已验证）。
- 安装失败：`DEVICE_ACCEPTANCE_INSTALL_FAILED`，exit 1。
- 装完后仍跑原有 11 项；**MITM 全链与 CA 信任不在自动步骤内**（需要用户在设备上确认证书），完成后按 §7 手动复验。
- 设备脚本自测 `DEVICE_SELFTEST_OK checks=60`（2026-12-18 08:08 起为 `checks=80`，新增 20 项 `Start-MihomoDebug` 时序断言）。

## 锁屏注意事项（2026-12-18 回归发现）

HarmonyOS 开发者模式下，锁屏时 `aa start` 会失败并返回错误码 `10106102`，`run-all` 的长回归会因此在后半程（policy-persistence / mcp-device）中断。运行验收前请解锁设备并关闭自动锁屏；设备脚本现在会先尝试 `uitest uiInput dircFling` 唤醒，并在检测到 10106102 时明确提示“解锁设备”，不再报含糊的“无新 ready 标记”。

## 10. 锁屏问题已闭环（2026-12-18 07:43–07:57）

- 用户解锁设备后，`run-all.ps1 -InstallHap -RunHap` 全量 **11/11 pass**（`20261218-075047-run-all`，`manual=false`）。
- 结论：锁屏**不是**产品缺陷，而是验收前置条件。`uitest uiInput dircFling`（四个方向）与 `power-shell wakeup` 只能亮屏，
  过不了锁屏 PIN，脚本不绕过锁屏；保持“解锁 + 关闭自动锁屏”即可稳定跑完。
- 同一轮修掉一个**真实产品缺陷**：`ohos/entry/src/main/ets/mihomo/DevMihomoEntry.ets` 的 `DEV_CONFIG_TEMPLATE` 被端口收敛
  改坏（`external-controller: 127.0.0.1:` 缺端口 + 字面 `\n`），设备报 `mihomo-p0 kernel start failed at start: config parse
  failed: yaml: line 9: mapping values are not allowed in this context`。已恢复 `${CONTROLLER_ENDPOINT_PORT}` 插值与真实换行，
  同步 `mihomo/app/ets/DevMihomoEntry.ets`（`MIHOMO_ENTRY_OK`），重建重装后恢复。重建 HAP：
  `95,287,900 B / sha256 D3F54DBAA56081F27BA0D64D8F7E7C79AAD9E5D5AB1E38E64A05E4AEA37D6F29`，`tool/ci_native.ps1`
  `CI_EXIT=0`、`blocking: 0`（`build/logs/r73-ci.log`）。
- 冷启动 `commandReadyMs` 口径：本轮 7856 / 7868 / 7751 ms 含设备脚本 force-stop + 唤醒 + 等待开销，应用内 `totalMs` 仍为
  159 / 158 / 158 ms；20261217 轮为 3753 / 3815 / 3848 ms。两者都如实记录，**不要**把脚本开销算作产品冷启动变慢。
- **改动与验证状态**：`Start-MihomoDebug` 之后又改为“force-stop 后轮询 `ps -ef` 直到进程消失（800 ms 下限 / 2500 ms 上限）再
  launch，唤醒仅在 10106102 时执行”。设备在 08:02 变为 `USB Offline`（`hdc list targets` → `[Empty]`），**真机仍未验证**；
  恢复连接后须用最终版 `lib.ps1` 重跑 `run-all` 刷新证据。
  时序逻辑已用桩 hdc 离线覆盖（2026-12-18 08:08 起 `DEVICE_SELFTEST_OK checks=80`，新增 20 项）：
  ①进程第二次轮询即消失→只轮询 2 次且先 force-stop 后 launch、首次 launch 成功不唤醒、命令日志脱敏 secret；
  ②进程始终不消失→轮询 ≥10 次后仍 launch、总耗时 <20 s；③锁屏→唤醒一次、重试一次、返回 `screen locked` 且快速失败；
  ④launch 成功但无新 ready 标记→按总超时退出并给出 `fresh ready marker` 原因。**桩测只证明时序与分支，不证明真机耗时。**

## 11. 设备恢复在线后的全量回归（2026-12-18 18:23）

- 设备 `5MT0226331013880` / SGT-AL10 / API 26 恢复在线，锁定解除后执行：
  `powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 -HdcPath <hdc> -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20`
  → `RUN_ALL_EXIT=0`、`INSTALL_OK`，证据目录 `mihomo/build/device-evidence/20261218-182315-run-all`，**11/11 pass**
  （preflight、tri-interface、start-stop、stage-timing、tun-forwarding、background-recovery、hap-package、startup-baseline、
  auto-recovery、policy-persistence、mcp-device；`WARN_ITEMS=[]`，`mcp-device` 内部 `RESULT PASS: 11 pass, 1 warn, 0 fail`）。
- **关键教训（第一次跑失败的原因）**：应用的 `bundleName` 是 `com.aquascope.app`，不是 `com.example.mihomo`。用错 bundle 时
  preflight 报 `mihomoAbilityDeclared=False abilitiesReadable=False`，Debug 启动报
  `DEBUG_START_FAILED Debug start did not produce a fresh ready marker (screen locked, or VPN teardown still in progress)`。
  该错误文案把“bundle 不存在”和“锁屏”混在一起，容易误判为锁屏问题。
- 真机 VPN 起停与抓包正常：首页显示“运行中 / 代理端口 · 9099”，并抓到真实应用请求（`vectorsdk.map.qq.com` 200 等）。
- **当时未闭环、已于 19:37 补验**：`mihomo/pages/*` 五个业务页在 UI 上无入口（K38）→ 已按用户选择接入原生 UI，见 §12；
  MITM 全链仍需要用户在系统设置信任 CA；K21/K22/K24–K28/K32/K33 的设备侧仍按清单逐项待验。

## 12. K38 原生 UI 入口与页内桥接真机验收（2026-12-18 19:37，Debug r125）

> 注：本节验收的「高级面板」已于 19:50 按用户指令删除（见 §13）；5 入口记录保留为历史。

- 入口：`NativeFeatureHub.mihomoEntry()` → `openMihomo()` → `mihomo/pages/MihomoIndex`（设置页「Mihomo kernel」行 (700,865) 点击进入）。
- 真机（`5MT0226331013880`，1320×2848，Debug r125，`uinput` + `uitest dumpLayout`）：
  - 高级面板 → 系统 Back 回 hub；实时连接（「mihomo 实时连接」，0 条连接）→ 系统 Back 回 hub；
    MITM 状态（「MITM 抓包（L3）」，代理未运行）→「返回」(652,218) 回 hub；
    脚本（「mihomo 脚本（声明、调度与执行）」，引擎已安装）→「返回」(1136,218) 回 hub；
    插件包（「插件包（Surge module）」，已载入 0 个模块）→「返回」(148,238) 回 hub。**5 入口全部可达，3 条返回路径全部生效**。
  - 高级面板页：`Web` 改用声明式 `.javaScriptProxy`（K40）后，打开即显示「面板已就绪：请求经本机控制器执行」，
    点「发送」显示「响应 HTTP 200」及真实 `/configs` JSON（`mixed-port: 7890` 等）。
  - hub 加 `Scroll`（K41）后：上滑出现「读取代理组 / 读取规则 / 读取 DNS / 保存 DNS」，点「读取规则」→「显示前 1 / 1 条规则」与
    `#0 Match DIRECT` 开关；滑回顶部再打开高级面板复验仍返回 HTTP 200。
- 主机门禁：`tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；`build/logs/r124-ci.log` 与 `build/logs/r125-ci.log` 均
  `CI_EXIT=0`、`blocking: 0`（`CI_TOTAL 87.14s / 86.39s`）。真机安装的 Debug HAP（r125）：
  `109,336,355 B / sha256 9DDFCEE7C16148F6036351C713C59CC16DE45868039A095A0AC6C3BF23E6204A`；Release（r125）
  `103,023,345 B / sha256 10322EFE3EF8FA67C6A85FABBCA42D1693E1D02489AFEB3BE1DA54B2A2006E44`。
- 之后补充 2 条回归测试（`test/ohos_mihomo_panel_assets_test.cjs`：声明式桥接、hub `Scroll`），`build/logs/r126-ci.log`
  → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 86.54s`、node **534 pass / 0 fail**、CTest **69/69**、`COMPAT_OK`。r126 仅测试文件变化，
  HAP 重建哈希变化（Debug `109,336,352 B / C1797BE8B0B134D2AADB6274D9C3A619FEC33BA04F15811A0982919A9333322F`，
  未再安装）。
- 仍未闭环：K39（VPN 运行期间 `file_api` 每 ~120 ms 报 `ReadExec -11`）未定位；MITM 设备全链需在系统设置信任 CA；
  K21/K22/K24–K28/K32/K33 设备侧逐项待验；K37（页面内 ArkWeb）未做设备验证。

## 13. 按用户指令删除「高级面板」后的 r127 真机复核（2026-12-18 19:52）

- 用户指令「删除高级面板」：删除 `MihomoPanel` 页、`PanelBridge`、`rawfile/mihomo_panel/*`、`mihomo/pages/MihomoPanel` 路由、hub 的「高级面板」按钮与相关测试/文案（详见 `TASK-BOOK-STATUS.md` 19:50 节）。K41 的 `Scroll` 与其余 4 个业务入口保留。
- 真机（`5MT0226331013880`，Debug r127，安装后从首页进入）：设置 → mihomo 内核 → hub 布局只有 4 个业务按钮（实时连接 / MITM 状态 / 脚本 / 插件包），`高级面板` 不再出现（截图 `build/tmp/hub-r127.jpeg`）；「实时连接」打开「mihomo 实时连接」、「插件包」打开「插件包（Surge module）」，系统 Back 回 hub；上滑仍到达「读取代理组 / 读取规则 / 读取 DNS / 保存 DNS」。
- 主机：`build/logs/r127-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 92.75s`、node 527/527、CTest 69/69、`COMPAT_OK`；Debug HAP `109,302,495 B / 7D638E6172446FBC2F95873D1B197968DDA9383C17CA185B50CE20B6364DA864`、Release `103,014,789 B / 5E9C67A1BC26729D3F84CE9FD343931D63A87ADBDB5D09EFA23F689AF1BCA57E`。
- 未重新验证：删除前的 §12 五入口记录保留为历史（高级面板已删除）；K39、MITM CA 信任与其它设备待验项状态不变。

## 14. K39 真机 A/B 定位（2026-12-18 20:04–20:08，Debug r127）

- 用户指令「定位 VPN 期间每 120ms 的文件读失败」→ 已定位为**旧抓包栈** `ohos/entry/src/main/ets/vpn/VpnTunnel.ets:282-311` `readLoop()` 对非阻塞 TUN fd 空读的 EAGAIN（`13900010` / `-11`）：每次空读 SDK `file_api` 打一条 `ReadExec Failed to read file for -11`，`eagainDelayMs()`（`:273-280`）从 5 ms 指数退避到 **120 ms 封顶**（`:37`），稳定空读约 121–145 ms/条（≈8 次/s）。
- 真机 A/B（设备 `5MT0226331013880`，Debug r127，同一晚间）：
  - mihomo VPN（`mihomoDev start`，`mihomo-p0 kernel ready in 51 ms`）空闲 20 s → `hilog -x | Select-String 'ReadExec|Failed to read file'` **0 条**。
  - 旧抓包（主界面「开始抓包」，截图 `build/tmp/k39-capture-running.jpeg` 显示运行中且抓到的 CONNECT 200 请求）空闲 20 s → **233 条**（PID 28764 / TID 29212；脱敏筛选行 `build/tmp/k39-legacy-read-exec.txt`）。相邻（≤500 ms）连点间隔 n=43：min 121 / max 145 / avg 125 ms。点「停止抓包」后最后一条 `12-18 20:07:47.682`，6 s 内无新增。
- 结论：K39 是旧 `VpnTunnel` 日志噪音/无效唤醒，不是文件路径读取，与 mihomo VPN 无关（mihomo 路径 0 条）；无功能失败证据。本轮未改代码，修复方向待用户决定（接受现状 / 调大上限 / native poll / 弃用旧抓包栈）。详见 `KNOWN-ISSUES-20261217.md` 20:09 节。

## 15. 旧抓包栈已弃用（2026-12-18 20:41，主机 CI r130；新页面真机未验）

- 用户指令：「弃用旧抓包栈 使用新的」→ 删除 `ohos/entry/src/main/ets/vpn/`（含 `VpnTunnel.ets`）、`nativeui/NativeCaptureHome.ets`、`module.json5` 的 `VpnTunnelAbility` 与 9 个旧 VPN 测试；新增 `mihomo/pages/MihomoCaptureHome.ets` 接入主界面「抓包」tab 与高级覆盖层（内核状态、启停 mihomo VPN、`/connections` 实时列表、导出 CSV、跳 MihomoIndex）；`EntryAbility`/`NativeWorkspace`/`MihomoSession` 与门禁/测试同步（详见 `TASK-BOOK-STATUS.md` 20:41 节、`KNOWN-ISSUES-20261217.md` 20:41 节）。K39 随旧 `VpnTunnel` 删除关闭。
- 主机：`build/logs/r130-ci.log` → `CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 54.35s`、node 450/450、CTest 69/69、`COMPAT_OK`、MIHOMO_HAP_OK×2；Debug HAP `108,941,076 B / 42AA37DBEDE012AB36C64EBE05138631DEC1961C5A7C73EDB6B09CFD378BD1A7`、Release `102,881,502 B / 6E589D1E68DFFE7F821F416FB6303FCC8ECAC576D52B3D36F05DEE8836E3975E`。r128/r129 的两次失败与修复见 `TASK-BOOK-STATUS.md`。
- 真机：本轮结束 `hdc list targets` 为 `[Empty]`，**未安装 r130、未验证新抓包页**；§12–§14 的 r127 真机记录（旧抓包页/旧栈）仅作历史，不代表新页面可用。MITM CA 信任、K21/K22/K24–K28/K32/K33/K37 设备侧等待验项状态不变。

## 16. 设备恢复后的 run-all 全绿（2026-12-19 01:04–01:10，Debug r147）

- 设备 `5MT0226331013880`（SGT-AL10，api=26）恢复 USB 在线（`hdc list targets -v` → `Connected`，shell 可用）。§12–§15 里「设备离线」的限制自本次起解除。
- 安装：r147 Debug HAP（`build/native-delivery/Debug/entry-default-signed.hap`，109,313,573 B / sha256 `4DCD0CA84862AC4937DC3E4C3B7935AD07696472542E46FAD0CE3ECA05B8F181`；`install bundle successfully` / `INSTALL_OK`）。该 HAP 含功能类第一至第七项（五栏外壳、实时速率、脚本总开关、会话详情报文、插件 `[Argument]`、来源哈希与版本固定、URL Scheme 深链、network-changed 触发）。
- 命令：`powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20`（日志 `build\logs\r148-run-all.log`，退出码 0，`RUN_ALL_PASSED`）。
- 结果 11/11 pass：
  - `preflight`：serial=5MT0226331013880 api=26 model=SGT-AL10，ability 声明可读；
  - `tri-interface`、`start-stop`（20 轮）、`stage-timing`、`tun-forwarding`、`background-recovery`（含 explicit-stop）全部 pass；
  - `hap-package`：pass（带 `-RunHap` 真机启动）；
  - `startup-baseline`、`auto-recovery`、`policy-persistence`：pass；策略持久化断言 `all=node-a,node-b now=node-b` → 选 node-a → 重启后仍 node-a（`/data/storage/el2/base/haps/entry/files/mihomo/config.min.yaml`）；
  - `mcp-device`：`RESULT PASS: 11 pass, 1 warn, 0 fail`——`get_version v1.19.35`、`list_proxies groups=2`、secret 未出现在工具输出、`select_proxy GLOBAL` 往返（REJECT → 恢复 DIRECT）、`test_delay DIRECT delay=387ms`、`test_group_delay GLOBAL`、`get_recent_connections returned=3 total=4`、`get_traffic upload=3654 download=17771`、stdout 协议纯净；唯一 WARN 为 `MCP_SUBSCRIPTION not set`（未做真实订阅拉取）。
- 证据：`mihomo/build/device-evidence/20261219-010416-run-all`（`summary.json`、`mcp-device-log.txt`、各 `result-*.json`；该目录被 git-ignore，CI 无法引用，只能本地查看）。
- 仍未验（不因本次通过而改变）：
  - 五栏外壳的**人工 UI 验收**：tab 切换、仪表启停 VPN 与模式切换 sheet、策略组选节点/测速排序、请求列表与导出、配置 8 入口、设置内原生配置覆盖层、会话详情 MITM 报文、模块参数表单、深链 toast 与跳转；
  - K46 network-changed 的真机触发（默认网络读取、VPN 过滤、脚本是否真被触发）；
  - MITM 设备全链（仍需用户在系统设置信任 CA）；
  - `update_subscription` 的真实 provider 拉取（需 `MCP_SUBSCRIPTION`）。

## 17. 五栏外壳真机 UI 巡检与仪表页缺陷修复（2026-12-19 01:39–01:52，Debug r148/r149）

- 安装：`hdc install -r build\native-delivery\Debug\entry-default-signed.hap`（r148 `109,310,860 B` / `DC20E684…`；r149 `109,310,670 B` / `6EF84894…`），`aa force-stop` 后 `aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev start`；hilog `JSAPP mihomo-dev version v1.19.35 meta=true ready in 652 ms`。
- 巡检发现并修复三个仪表面缺陷（K47）：`@Builder` 按值传参导致速率/计数不刷新；bootstrap 在控制器就绪前取数、5 个请求全部 `CURLcode 7`；socket 状态覆盖 VPN 结果行导致「连接错误」残留。修复后 CI r148（`CI_EXIT=0`、`blocking 0`、`CI_TOTAL 55.06s`、node 522/522、CTest 69/69）与 r149（`53.17s`、node 522/522、CTest 69/69、`MIHOMO_ENTRY_OK`）均全绿。
- r149 真机验证通过：
  - 「仪表」：冷启动 9 s 内显示 策略组 1 / 节点 8 / 规则 1 / 实时连接 2 / 插件包 0/0 / 脚本 0 / MITM 未运行；速率实时刷新（670/536 B/s）、`open · 2 条`、累计 10 KB/4 KB；无残留错误行。截图 `build/tmp/e03-r149-dashboard.jpeg`（对照 `e01-r148-start.jpeg` 修复前的 `-`/`—`）。
  - 五栏：仪表 / 策略 / 请求 / 配置 / 设置均可切换并渲染；「策略」读到 `全局策略：规则分流`、`共 1 个策略组`、PROXY 卡片（当前 DIRECT），`测速` 返回 `不可用`、`按延迟排序` 提示 `已按延迟升序排序`；「请求」显示 运行中、`累计 ↓16 KB ↑6 KB`、暂停/清空/搜索/导出 CSV、`0 条连接`；「配置」8 个入口完整列出；「设置」原生配置覆盖层可打开。
  - 配置入口：`订阅导入 / 更新`（URL 输入 + 更新订阅）、`规则列表与临时禁用`（读取规则 + `#0 Match DIRECT`）、`DNS nameserver`（223.5.5.5 / 119.29.29.29 预填）、`插件包`（已载入 0 个模块）、`脚本`（总开关、模块脚本、手动运行）、`常用设置`（Schema 表单）均能推入并以返回键回到配置页。
  - 深链：`hdc shell "aa start -b com.aquascope.app -a EntryAbility -U aquascope://mitm"` 真机打开 `MITM 抓包 (L3)` 页（代理未运行、0 捕获）——K45 的系统分发与页面跳转在设备侧得到验证。
- 本轮暂停时未完成的 UI 项（不改变阻塞结论）：请求页真实连接下的暂停/清空/逐行断开/导出 CSV、策略页选节点（测试配置仅 DIRECT）、模式切换 sheet、仪表大按钮的停止/再启动、MITM 页与「控制台（全部）」入口的 UI 点击路径（MITM 经深链验证）、会话详情 MITM 报文、模块 `[Argument]` 表单（当前无插件包）、深链拒绝时的 toast。

## 18. MITM 续作（T1–T3.6）设备验收步骤与当前阻塞（2026-12-19）

> 设备 `5MT0226331013880` 自 08:27 起 `hdc list targets` → `[Empty]`（USB Offline）。本轮**没有**新的真机证据；以下步骤是解除阻塞后的验收入口，不表示已通过。最近一次真实设备全量运行为 2026-12-19 01:04–01:10（11/11，当时尚无 `96-mitm-device.ps1`，证据 `mihomo/build/device-evidence/20261219-010416-run-all`）；12 步步骤表在无设备桩下的 blocked 行为证据为 `mihomo/build/device-evidence/20261219-082739-run-all`（`mitm-device` 等 12 项均为 `blocked`/exit 2）。

### 18.1 一键入口

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 `
  -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20
```

- 步骤表 12 步：原 11 步 + `mitm-device`（`96-mitm-device.ps1`）。
- **自动项**（脚本判定）：HAP 安装/指纹、MITM 开关与白名单持久化、`/rules` 含 `DOMAIN-SUFFIX,<host>,MITM` 且 `MATCH` 末条、`/proxies` 含 `MITM`（`type: http`）、扩展进程回环端口监听、经代理的交换 200、页面/磁盘记录出现解密交换（敏感头 `***`、body 文件存在）、`kernel -> proxy` 第三方请求（系统浏览器访问测试域名；VPN `blockedApplications` 排除本应用包）、导出 JSON 字段完整且无 `PRIVATE KEY`、清理 body 生效、停止 VPN 后端口释放。
- **人工项**（脚本写入 `mitm-manual-steps.txt`，不计为通过）：D2/D3 导出与信任 CA、D5 浏览器/应用访问后在页面看记录、D6 选中导出、D7 清空 body、D8 停止 VPN、D9 浏览器拒绝证书时如实记录。
- 退出码：无设备/锁屏/缺前置 → `MITM_DEVICE_BLOCKED` + exit 2；失败 → exit 1；全过 → `MITM_DEVICE_OK` + exit 0。

### 18.2 证书向导（T1，D2/D3/D9）

| 步骤 | 操作 | 通过标准 |
| --- | --- | --- |
| A1 | 打开 MITM 页（`aa start -b com.aquascope.app -a EntryAbility -U aquascope://mitm`）→ 点「证书向导」 | 显示 CA 指纹（或「CA 尚未生成」）、信任状态、安装/移除步骤、`PINNING_NOTE` |
| A2 | 点「导出 CA…」，保存 `aquascope-mitm-ca.pem` | 返回 URI 且文件存在；导出内容仅为证书（无 `PRIVATE KEY`） |
| A3 | 点「重新检查」（CA 未装入前） | 状态为 `absent` 或 `unknown`（无权限/读不到时），页面**不得**显示“已信任” |
| A4 | 在 设置 → 隐私和安全 → 证书与凭据 → CA 证书 → 用户 导入该 PEM（用户操作，应用不静默安装）→ 点「重新检查」 | 状态变为 `present`（指纹命中）；若系统禁用它显示 `disabled`；读不到显示 `unknown` 并给出原因 |
| A5 | 点「重置 CA…」 | 弹出二次确认（说明旧叶子/已装 CA 失效）；确认后 `ca.crt`/`ca.key` 被删、指纹变化、状态回到无 CA；取消则无变化 |
| A6 | 浏览器/应用访问白名单 HTTPS 站点 | 若浏览器拒绝用户 CA：如实记录“仅应用内生效/浏览器不信任”，据此修订 P3 #5 范围，不写成全链通过 |

### 18.3 K22 所有权（T3.4）

| 步骤 | 操作 | 通过标准 |
| --- | --- | --- |
| B1 | VPN 运行且 MITM 开启，打开 MITM 页 | 状态行为 `运行中 127.0.0.1:8899（VPN 扩展进程托管）`，页面提示“本页不能启停它；要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。” |
| B2 | 点开关尝试关闭 | 仅保存偏好（defer），不尝试停止扩展监听、不抢端口；提示重启 VPN 后生效 |
| B3 | 停止 VPN | 回环端口释放（`isMitmListenerUp` 为假）；重新打开页面不再显示扩展托管 |

### 18.4 热更新 / h2 / 上游 / 分享 / 迁移项（T3.1–T3.6）

| 步骤 | 操作 | 通过标准 |
| --- | --- | --- |
| C1 白名单热更新 | VPN 运行中在 MITM 页修改名单并点「保存名单」（加入第二个测试域名、再移除） | 无需重启 VPN：新主机的 `DOMAIN-SUFFIX,<host>,MITM` 立即进入 `/rules` 且 `MATCH` 仍末条；移除的主机规则消失；代理开始/停止解密对应主机；被内核拒绝时回滚旧名单并提示 |
| C2 HTTP/2 | 白名单内访问只走 h2 的 HTTPS 站点（浏览器） | 记录出现解密交换（method/path/status/字节数）；敏感头 `***`；脚本钩子/Rewrite/Block/Map 与 h1 行为一致 |
| C3 上游链 | MITM 页填合法 `http://127.0.0.1:<混合端口>` 或 `socks5://127.0.0.1:<端口>` 上游并保存，重启 VPN | 解密流量出口经该上游；上游不可用时回 502 并记录 `error`，**不改直连**；非法值被拒；无法把代理配成指向自身监听 |
| C4 系统分享 | 选中记录点「导出选中」 | 调起系统分享面板；成功、取消、面板不可用三种情况都有提示且私有导出文件 `files/mihomo/mitm/exports/<id>.json` 始终存在（失败回退路径不变） |
| C5 迁移项 | 导入旧 `request_surge.json` / `request_rewrite.json` / `request_block.json` / `request_breakpoint.json` / `request_crypto.json` | 可迁移项（rule/hosts/blockRequest/map/redirect）生效；不可迁移项在 `unsupported` 中逐条/计数报告（响应屏蔽、header/body/query 改写、breakpoint、crypto），不静默丢弃 |

### 18.5 实际设备运行（2026-12-19，设备 5MT0226331013880）

- 安装 Debug HAP：`110,794,318 B / sha256 ea42c2e62372d99f878b8c12aa666ad68f77d24232453f9e609a4cafd945dede`。
- 命令：`run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20` → **12/12 pass / `RUN_ALL_PASSED`**；证据 `mihomo/build/device-evidence/20261219-115732-run-all/`。
- `mitm-device` 自动项 **18 pass / 0 fail / 0 blocked（`MITM_DEVICE_OK`）**：`artifact recorded`、`tunnel state on entry`、`debug start`、`capture preferences read`、`capture enabled`、`vpn restarted`、`kernel rules`（2 rules / 1 to MITM / MATCH last）、`kernel outbound`（type=Http）、`switch and allow-list persisted`、`loopback listener up`、`ca certificate`（PEM、无私钥、指纹 `02b200f6…`）、`decrypted exchange (proxy port)`（3×200）、`decrypted record (page view)`（GET example.com 200、`authMasked=true`、`respBody=true`）、`kernel -> proxy hop (browser request)`（浏览器访问测试域名；因未装用户 CA 以 `client tls handshake*` 拒绝握手记录证明 hop）、`exported document`（`exportedAt/record/requestBody/responseBody`，无 `PRIVATE KEY`）、`body cleanup`（4→1，removed=3）、`vpn stop releases the proxy`、`device restored`。
- 实测修复的设备脚本问题：CA/导出文件在 0700/0600 应用沙箱内 `hdc shell` 不可读 → `DevMihomoEntry` 新增 DEBUG-only `mitm-ca` 与 `mitm-export` 分块 base64 回传（只读证书/导出文件，不读 `ca.key`）；VPN 配置 `blockedApplications` 排除本应用包 → hop 检查改用系统浏览器第三方请求；`Invoke-MihomoDevCommand` 跳过空参数（修复恢复流程）；curl 加 `--ssl-no-revoke`。
- **仍为人工项（未做，不记 pass）**：D2 页面「证书向导 → 导出 CA」、D3 系统设置信任 CA（`mitm-manual-steps.txt`）、D5 浏览器/应用查看解密记录、D9 的最终范围判定。按 D9 如实记录：**当前浏览器尚未信任用户 CA**（hop 以 refused 握手记录证明），因此不写“设备全链通过/浏览器已信任”。
- **A2/A3 后证据边界（2026-12-19）**：本节设备证据对应 HAP `ea42c2e6…`（110,794,318 B，A2/A3 前）。A2/A3/A4 后的 Debug `4312fff0…` / Release `0f2dc858…` **未安装**；历史/收藏采样、MCP 8 工具与规则入口隐藏均未随该轮验证，设备恢复后必须重跑 `run-all` 再引用。
