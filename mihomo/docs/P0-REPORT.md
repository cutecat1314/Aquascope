# P0 阶段报告 —— mihomo 内核跑通最小代理链路（2026-12-16）

工程根：`C:\Users\Administrator\Desktop\Aquascope\mihomo\`
（按用户要求，代码与产物全部在 Aquascope 工程目录内，不再使用 handoff 目录。）

---

## 0. 按任务书第八节格式的回报（本轮交付，2026-12-16 18:25）

```text
阶段：P0
已完成：
  1. 三层工程结构与固定版本一键交叉编译（Go 1.23.11 / mihomo v1.19.35 / OHOS NDK clang 15.0.4）
  2. 最小代理链路代码：ArkTS → NAPI(dlopen) → mihomo c-shared → gVisor/TUN(fd 注入)
  3. 三个只读接口的主机等价调用记录（真机记录仍缺，见"已知问题"）
  4. 启动耗时、首启/二启、.so 与数据文件体积基线
  5. 后台回收与配置恢复方案 + 可执行验证脚本（真机未跑）
  6. 实际内核 v1.19.35 与完整方案第 6 篇的接口偏差记录（D1–D14 + M1/M2 + 未验证 5 条）
  7. 六项真机验收脚本化 + 执行单 + 自检（本快照为 28 项断言；18:54 起为 48 项，见 §0.1）+ 全 blocked 时如实记录的诚实性证据
  8. P1–P5 接口定义（29 条端点契约）与测试桩（16 项断言），零功能实现
  9. 五条红线的可执行自检（18 项断言）

交付物路径或提交记录：
  mihomo/core/build_so.ps1                      一键 arm64 交叉编译（首次自动落地工具链/依赖）
  mihomo/core/VERSIONS.lock                     版本/开关/下载源/NDK 规则/体积与可复现性结论
  mihomo/core/mihomo-bridge/{main.go,go.mod}    c-shared 入口（9 个 mihomo_* 导出）
  mihomo/core/config/config.min.yaml            设备最小配置（tun gvisor + fd 占位 + 9090 + secret 占位）
  mihomo/bridge/napi/mihomo_bridge.cpp          NAPI 桥（运行时 dlopen，不静态链接内核）
  mihomo/app/ets/**                             桥包装/控制器/REST 客户端/VPN Ability/冒烟页/29 条契约
  mihomo/tools/{p0_check,verify_so,build_napi,host_rest_check,typecheck_arkts,
                check_redlines,check_contracts,probe_routes,list_routes}.ps1
  mihomo/tools/device/{lib,run-all,00..60,test_device_scripts}.ps1   六项真机验收 + 自检
  mihomo/tools/stub/{controller_stub.ps1,fixtures/*,test_stub_contract.ps1}
  mihomo/docs/{P0-REPORT,P0-VERIFICATION,P0-DEVICE-RUNBOOK,INTERFACE-DELTA-P0,P1-P5-INTERFACES}.md
  mihomo/build/arm64/{debug,release}/libmihomo.so、mihomo/build/arm64/libmihomo_napi.so
  提交记录：无。按约束未提交、未推送（Aquascope 仓库 HEAD 仍是 87e19cf，mihomo/ 未纳入 git）

构建与测试环境：
  Windows 10 24 线程主机；Windows PowerShell 5.1（本机无 pwsh）
  DEVECO_SDK_HOME=D:\DevEco Studio\sdk；NDK triple aarch64-linux-ohos，clang 15.0.4
  Go 1.23.11 windows-amd64（mihomo/.tools/go）；mihomo v1.19.35（goproxy 拉取）
  构建参数 GOOS=linux GOARCH=arm64 CGO_ENABLED=1 -buildmode=c-shared -tags with_gvisor
  hdc：D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe → hdc list targets = [Empty]

验收结果（逐项通过/失败）：
  通过（主机侧，可复现）：
    tools/p0_check.ps1                 12/12 步、退出 0、P0_CHECK_OK、日志 build/logs/p0-check.log
    tools/check_redlines.ps1           REDLINES_OK checks=18
    tools/check_contracts.ps1          CONTRACTS_OK checks=94 entries=29
    tools/stub/test_stub_contract.ps1  STUB_CONTRACT_OK checks=16
    tools/device/test_device_scripts.ps1  DEVICE_SELFTEST_OK checks=28（18:25 快照；现为 48，见 §0.1）
    tools/typecheck_arkts.ps1          TYPECHECK_OK（6 个 ArkTS 文件）
    tools/host_rest_check.ps1          /version 200、/configs 200、/proxies 200、无 secret 401
    tools/probe_routes.ps1             ROUTE_PROBE_OK cases=13
    变异验证（6 类，全部被杀并还原；每类都先构建/运行再还原，还原后回到全绿）：
      check_redlines      stack: gvisor → system          → FAIL device config pins stack: gvisor（退出 1）
      check_contracts     ENDPOINTS 塞 /restart 条目       → FAIL no forbidden endpoint appears in ENDPOINTS（退出 1）
      check_contracts     build_so.ps1 的 tags 加 cmfa     → FAIL the build tags never enable the embed-mode file（退出 1）
      test_device_scripts 删 chains+destinationIP 判定     → FAIL only chains+destination entries count as proxied got 2（退出 1）
      typecheck_arkts     getVersion() → getVersionTypo()  → error TS2551（退出 1）
      host_rest_check     config.host.yaml 的 secret 置空        → FAIL /version answered without a secret (status 200)（退出 1）
  阻塞（如实记为 blocked，不冒充通过）：
    真机三接口记录 / 20 次启停 / 五阶段耗时 / TUN fd 转发 / 后台恢复 / HAP 打包
    本快照（18:25）的原因是无设备；tools/device/run-all.ps1 退出 2，7 项全 blocked，
    证据 build/device-evidence/20261216-182344-run-all/
    18:54 起设备在场，原因改为"已安装 bundle 不含 MihomoVpnAbility"，见 §0.1

接口或文档偏差：
  D1  /restart 在我们的 .so 里是挂载的（实测 GET 405），语义是 os.Executable() 重启宿主 App → 禁用
  D2  /upgrade、/upgrade/geo、/upgrade/ui 三条同样挂载（实测 405）→ 设备侧必须自己禁用
  D3  /debug/gc 仅在 log-level=debug 挂载（实测 GET 404）→ 默认不可用
  D4  /dns/query 在 dns.enable=false 时 500 "DNS section is disabled" → 要渲染成"未启用"
  D5  WS 可用 ?token=，普通请求只认 Authorization
  D6  PATCH 改单字段不重建监听，保存配置必须 PUT /configs?force=true
  D7  GEO 有 /configs/geo 与 /upgrade/geo 两条，只用前者
  D8  cors.allow-private-network 默认已 true，不是安全开关
  D9  file-descriptor 确实被内核支持（config/tun.go:58、listener/sing_tun/server.go:152-163）
  D10 /connections WS interval 默认 1000 ms
  D11 规则集合没有单集合 GET / healthcheck（与代理集合不对称）
  D12 /logs?format=structured 输出 LogStructured{Type,Payload,Time,Fields}
  D13 关键：我们的构建里 embed mode 是关闭的（patch_android.go 的 android && cmfa 不成立），
      因此 PUT|PATCH /configs、POST /configs/geo、PATCH /rules/disable 全部可调用
  D14 GET /configs 只渲染 General/Inbound，不回显 external-controller、cors 与 secret；
      面板的控制器地址与密码只能来自 preferences（host_rest_check.ps1 有三条"必须不出现"断言）
  M1  GET /、/ui、/ui/* 方案漏列；M2 DoH 挂载方案漏列
  完整逐条对照与源码行号：mihomo/docs/INTERFACE-DELTA-P0.md

性能与体积数据：
  .so 体积      debug 71 081 352 字节 / release 64 092 280 字节（strip 后仅降 9.9%）
  NAPI 桥       182 760 字节（C++ 确定性，多次构建 sha256 一致）
  主机二进制    68 459 520 字节
  启动耗时      进程启动 → 首个已鉴权 /version 200 = 118 ms（主机 Windows 构建）
  五阶段耗时    未取（需真机；脚本 30-stage-timing.ps1 已就绪）
  可复现性      结构可复现、非字节可复现：连续两次构建字节数相同，仅 2 字节不同
                （.rodata 偏移 0xA1F091，Go 内嵌构建标识），脚本不固定哈希

已知问题：
  1. 六项真机验收一项未执行：本机无 HarmonyOS 设备（hdc list targets 为空）。所有"通过"
     结论都来自主机等价验证，不能替代设备验收。
  2. mihomo 尚未并入 ohos/entry（需用户授权）：module.json5 未声明 MihomoVpnAbility、
     libs/arm64-v8a 无两个 .so、rawfile 无 config.min.yaml、main_pages.json 未路由 →
     HAP 打包项因此也是 blocked。
  3. 内核体积 61–68 MB 未裁剪（不建议手删 gVisor，需在 P4 专项讨论）。
  4. embed mode 关闭意味着 /restart、/upgrade* 等危险端点在内核里真实可调用（D1/D2/D13），
     目前只靠"应用层不调 + check_contracts.ps1 拦截"，没有内核级阻断。
  5. WS 推送帧格式、/proxies/{name}/delay 与 /group/{name}/delay 的响应结构未实测。
  6. ArkTS 只经 tsc --strict 检查，未过 ArkTS 编译器（要接入 ohos module 才能跑 hvigor）。

下一阶段需要确认的事项：
  1. 【设备】提供一台可装 HAP、可开 VPN 的 HarmonyOS 真机或模拟器（hdc 可见），
     我执行 tools/device/run-all.ps1 并把六项结果回填 docs/P0-DEVICE-RUNBOOK.md。
  2. 【授权】是否把 mihomo 并入 ohos/entry（改 module.json5、libs、rawfile、main_pages.json）。
     这会动现有 HAP 与 CTest 门禁，需要明确授权后我才能改。
  3. 【决策】危险端点（/restart、/upgrade*）是否需要在桥里做运行期拦截（例如在
     mihomo_start 前用 route.Register 覆盖为 501），而不是只靠"不调"。
  4. 【决策】P1 是否可以开工：按任务书 P0 未过不得进入完整功能开发，目前 P1–P5 只有
     接口与测试桩。若允许"带设备阻塞推进 P1 的纯数据层"，请明确授权范围。
  5. 【决策】是否允许提交 mihomo/ 到 git（当前 22 个已跟踪文件有改动、16 项未跟踪，含整个 mihomo/ 目录）。
```

---

## 0.1 真机接入后的更正（2026-12-16 18:54 起，覆盖 §0 中与设备相关的三条说法）

§0 是 18:25 的快照，当时没有设备。18:54 起了真机（`5MT0226331013880`，HUAWEI Mate 80 Pro Max /
`SGT-AL10` / API 26），因此以下三条必须按新事实读：

| §0 的原话 | 更正后的事实 |
|---|---|
| `hdc list targets = [Empty]` | `hdc list targets` → `5MT0226331013880`；`hdc` Ver 3.2.0f |
| `DEVICE_SELFTEST_OK checks=28` | `DEVICE_SELFTEST_OK checks=48`（新增 ability 门禁三组断言；有设备在场连跑两次均 48/48） |
| 阻塞原因"无设备"，`run-all` 退出 2 / 7 项全 blocked | 阻塞原因改为"**已安装 bundle 不含 `MihomoVpnAbility`**"；`run-all` 退出 2 / 6 项 blocked（第 7 项 `hap-package` 仍因未集成而 blocked），证据 `build/device-evidence/20261216-185436-run-all/` |

补充两条本轮新增的说明：

1. **首跑暴露 4 个脚本缺陷**并已修复：`AppendAllLines` 无 `string[]` 重载导致每个 stage 的首条
   `hdc` 命令即崩、`00-preflight.ps1` 漏传 `-BundleName`、`Get-HdcTargets` 单元素数组被展开
   （证据里出现 `"serial": "5"`）、"未集成"被误判成 `fail`（`20/50` 还会先 `force-stop` 掉宿主 App）。
   修复后的判决是 `failed=0 blocked=6`；修复前是 `RUN_ALL_FAILED failed=2 blocked=5`。
2. **新增 `Assert-MihomoAbility` 集成前置门禁**，接在 `10/20/30/40/50` 五个内核驱动脚本里；
   `00-preflight.ps1` 只记录 `mihomoAbilityDeclared` / `abilitiesReadable`，不因此失败。
   门禁的 3 类变异（`d1`/`d2`/`d3`）全部被杀，见 §3。

---

---

## 1. 目标与完成判定

任务书 P0 要求：三层工程结构 + 固定版本一键交叉编译（c-shared + with_gvisor）+
VpnExtensionAbility 建立 TUN 并交给 mihomo + 最小 config（127.0.0.1:9090 + 非空 secret）+
ArkTS 读 `/version`、`/configs`、`/proxies`。

**结论：能在本机完成的部分全部完成且可复现；需要真机的部分一项都没有通过。**
设备已在场（见 §0.1），但已安装的 `com.aquascope.app` 里没有 `MihomoVpnAbility`，
六项验收全部 `blocked`，本轮如实记录，不冒充通过。

## 2. 交付物

| 路径 | 作用 |
| --- | --- |
| `core/build_so.ps1` | 一键交叉编译：首次自动落地 Go 1.23.11、mihomo v1.19.35、NDK junction，产出 arm64 `.so` 并自校验 |
| `core/mihomo-bridge/main.go` | c-shared 入口：`mihomo_init/_start/_stop/_is_running/_version/_build_info/_last_error/_set_log_level/_free_string` |
| `core/VERSIONS.lock` | 版本/编译开关/下载源/NDK 规则/产物体积与可复现性结论 |
| `core/config/config.min.yaml` | 设备用最小配置（tun gvisor + fd 占位 + 9090 + secret 占位） |
| `core/config/config.host.yaml` | 主机等价检查用配置（无 tun） |
| `bridge/napi/mihomo_bridge.cpp` | NAPI 桥：运行时 dlopen 内核，不静态链接 |
| `tools/build_napi.ps1` | 构建 + 校验 NAPI `.so`（导入 `napi_module_register`、有 `.init_array`、不链接内核） |
| `tools/verify_so.ps1` | 校验内核 `.so`（AArch64/ELF64/DYN/9 个导出/依赖/release 无 debug 段） |
| `tools/host_rest_check.ps1` | 没有 HAP 时的等价验证：起主机内核，记录三接口 + 401 |
| `tools/typecheck_arkts.ps1` + `tools/arkts_stubs.d.ts` | ArkTS 静态检查（DevEco 自带 tsc，SDK 成员逐个从 d.ts 抄） |
| `tools/p0_check.ps1` | **一键跑完 P0 全部可验证项**，最后打印 ARTIFACT 与未验证清单 |
| `tools/check_redlines.ps1` | 五条红线的可执行检查（18 项）：Go 侧只允许薄适配、tags 含 gvisor、配置 `stack: gvisor`、ArkTS 无 eval/动态 import、无 Surge 假设、只有一处 HTTP 客户端与一处 secret 读取 |
| `tools/check_contracts.ps1` | 用 `ApiContracts.ets` 的 29 条端点逐条核对内核源码里的路由注册（94 项断言，含 5 条 embed-mode 断言），含禁用路径（`/restart`、`/upgrade*`）拦截 |
| `tools/stub/` | 控制器测试桩：`controller_stub.ps1` + 三份真实抓包 fixture（`version`/`configs`/`proxies`）+ `test_stub_contract.ps1`（16 项） |
| `tools/device/*.ps1` | 六项真机验收脚本 + `run-all.ps1` + `lib.ps1` + `test_device_scripts.ps1`（48 项自检）+ `mutate_device_scripts.ps1`（变异验证） |
| `docs/P0-DEVICE-RUNBOOK.md` | 真机验收执行单：前置、动作、通过判据、证据文件名、常见失败 |
| `docs/INTERFACE-DELTA-P0.md` | v1.19.35 实际接口与方案第 6 篇的偏差（D1–D12 + 漏列 M1/M2 + 未验证 5 条） |
| `docs/P1-P5-INTERFACES.md` | P1–P5 接口定义、前置条件、测试桩能证明/不能证明什么 |
| `app/ets/data/ApiContracts.ets` | 29 条端点契约 + 全部响应类型 |
| `app/ets/core/*.ets` | NAPI 包装、控制器（secret 生成/替换/启停/校验）、rawfile 读取 |
| `app/ets/data/MihomoApi.ets` | REST 客户端（Bearer、超时、结构化错误） |
| `app/ets/vpn/MihomoVpnAbility.ets` | VpnExtensionAbility：建 TUN 拿 fd → 启动内核 → onDestroy 停机 |
| `app/ets/pages/MihomoIndex.ets` | P0 冒烟页（启/停/读三接口） |
| `docs/P0-VERIFICATION.md` | 验证记录 + 未验证清单 + 复现命令 |
| `README.md` | 构建/主机检查/接入 ohos module 的步骤 |
| `.gitignore` | 排除 `.tools/` 与 `build/` |

## 3. 验证证据

| 命令 | 退出码 | 结果 |
| --- | --- | --- |
| `powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/p0_check.ps1` | **0** | **12/12 步通过**：debug 构建、release 构建、NAPI、两次产物校验、ArkTS 类型检查、主机 REST 检查、红线检查、接口契约、桩契约、设备脚本自检；输出 `P0_CHECK_OK` |
| 同上（日志） | - | `mihomo/build/logs/p0-check.log` |
| `powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/host_rest_check.ps1` | 0 | `/version` 200（`v1.19.35 meta=true`）、`/configs` 200（36 键）、`/proxies` 200（8 节点）、无 secret 401；启动→首个已鉴权响应 **118 ms** |
| `powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/typecheck_arkts.ps1` | 0 | `TYPECHECK_OK`；变异（`getVersionTypo`）→ `TS2551` 退出 1，已还原 |
| `powershell -File mihomo/tools/check_redlines.ps1` | 0 | `REDLINES_OK checks=18`；变异（`stack: gvisor`→`system`）→ 退出 1，已还原 |
| `powershell -File mihomo/tools/check_contracts.ps1` | 0 | `CONTRACTS_OK checks=94 entries=29`；变异（塞入 `/restart` 条目）→ 退出 1；变异（tags 加 cmfa）→ `FAIL the build tags never enable the embed-mode file` 退出 1，均已还原 |
| `powershell -File mihomo/tools/stub/test_stub_contract.ps1` | 0 | `STUB_CONTRACT_OK checks=16` |
| `powershell -File mihomo/tools/device/test_device_scripts.ps1` | 0 | `DEVICE_SELFTEST_OK checks=48`（有设备在场时连跑两次均 48/48）；3 类变异全部被杀，见下 |
| `powershell -File mihomo/tools/device/mutate_device_scripts.ps1` | 0 | `DEVICE_MUTATION_OK killed=3 restoredExit=0`；日志 `mihomo/build/device-mutations/` |
| `powershell -File mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app`（无设备时） | **2** | 7 项全部 `blocked`、退出 2 —— "不得假通过"的正向证据 |
| 同上（真机在场，2026-12-16 18:54） | **2** | `RUN_ALL_BLOCKED failed=0 blocked=6`；六项均因子 `MihomoVpnAbility` 未在已安装 bundle 中而 `blocked`；证据 `build/device-evidence/20261216-185436-run-all/` |

设备侧变异（`tools/device/mutate_device_scripts.ps1`，逐条 apply → 跑自检 → 还原 → 确认自检回绿）：

| 变异 | 被杀的断言 |
| --- | --- |
| `d1-drop-extension-section`（段列表去掉 `extensionInfos`） | `FAIL an extension ability inside extensionInfos is a declaration API 26 keeps VPN extensions out of abilityInfos`、`FAIL the gate lets the item run once the ability is declared code 2` |
| `d2-gate-never-blocks`（`if (-not $probe.Declared)` → `if ($false)`） | `FAIL the gate blocks when the installed bundle lacks the ability code 0` |
| `d3-drop-gate-call`（`10-tri-interface.ps1` 的门禁调用换成 `Write-Output`） | `FAIL kernel-driving item calls the ability gate: 10-tri-interface.ps1` |

产物（每次构建体积恒定，内核 sha256 因 Go 内嵌标识会有 2 字节差异，已在 VERSIONS.lock 记录）：

| 产物 | 字节 |
| --- | --- |
| `build/arm64/debug/libmihomo.so` | 71 081 352 |
| `build/arm64/release/libmihomo.so` | 64 092 280 |
| `build/arm64/libmihomo_napi.so` | 182 760（C++ 确定性，sha256 多次一致） |

清空 `build/arm64/{debug,release}` 后重跑 `p0_check.ps1` 仍全绿，说明不依赖上一轮中间产物。

## 4. 关键决策（都有实测依据）

1. **`GOOS=linux` 而非 `android`**：`GOOS=android` 会让 `runtime/cgo` 编译 `gcc_android.c`，
   报 `'android/log.h' file not found`（OHOS NDK 无此头）。OpenHarmony 暴露 Linux ABI，
   `linux` 目标配合 NDK sysroot 正确链接。这条是踩坑后验证的，不是猜的。
2. **NDK 路径用 junction**：Go 按空格切分 `CC`，而默认 SDK 路径含 `DevEco Studio` 空格，
   `-target`/`--sysroot` 必须拆成两个 token（`--sysroot=PATH` 会被 Go 的 cgo flag 白名单拒绝）。
3. **NAPI 桥不静态链接内核**：运行时 `dlopen`，内核升级不必重编桥；`verify` 断言
   `NEEDED` 只有 `libc.so`。
4. **`tun.mtu = 1400`**：SDK 的 `VpnConfig.mtu` 只接受 [576,1500]，原模板 9000 会被拒。
5. **secret 只存 preferences**：YAML 里是占位符，`MihomoController` 首次启动生成 32 位随机串，
   ArkTS 侧注入；日志不打印 secret。
6. **`cors.allow-origins` 显式列 `http://127.0.0.1`**，不用 `*`（任务书默认安全红线）。

## 5. 未验证（阻塞点）与复现方式

设备已接入（`5MT0226331013880`，HUAWEI Mate 80 Pro Max / `SGT-AL10` / API 26，2026-12-16 18:54 起），
所以阻塞点从"没有设备"变成了"**设备上没有 mihomo**"：已安装的 `com.aquascope.app` 里
`bm dump` 的 `extensionInfos[]` 只有 `VpnTunnelAbility`，**没有 `MihomoVpnAbility`**，
即 mihomo 内核尚未并入 HAP（集成动作需授权）。

| 未验证 | 原因（2026-12-16 实测） | 解除阻塞后的复现 |
| --- | --- | --- |
| 真机 `/version`、`/configs`、`/proxies` | 已安装 bundle 不含 `MihomoVpnAbility`，内核不在设备上 | `run-all.ps1 -BundleName com.aquascope.app -Secret <页面密钥>` |
| 20 次连续启停 | 同上（且零售版 `aa start` 起扩展被拒，需 `-Manual`） | 同上，或 `20-start-stop-20x.ps1 -Manual` |
| 五阶段启动耗时（冷/热） | 同上 | `30-stage-timing.ps1` |
| TUN fd 真实交接 / gVisor 转发 | 同上 | `40-tun-forwarding.ps1`，以 `/connections` 的 `chains` 为准 |
| 后台回收后配置恢复 | 同上 | `50-background-recovery.ps1` |
| HAP 打包与安装 | `ohos/entry` 未声明 `MihomoVpnAbility`（需授权集成） | `60-hap-package.ps1 -Run` |
| ArkTS 在 ArkTS 编译器下（非 tsc） | 同上 | 接入后 `hvigor assembleHap` |
| `.tools/` 全删后从零重建 | 需重新下载 82 MB 工具链，本轮未做 | 删 `.tools/` 重跑 `p0_check.ps1` |

六项已各自有脚本，一条命令即可全部执行并产出证据：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\device\run-all.ps1 `
  -BundleName com.aquascope.app -Secret <冒烟页上的密钥>
```

退出码语义：`0` 全 pass / `1` 有 fail / `2` 有 blocked。

**真机首跑结论（2026-12-16 18:54，证据 `build/device-evidence/20261216-185436-run-all/`）**：
`RUN_ALL_BLOCKED failed=0 blocked=6`、退出码 **2**。六项全部 `blocked`，唯一原因是
`com.aquascope.app does not declare MihomoVpnAbility, so the mihomo kernel is not part of the installed HAP yet`。
这不是"跑了没过"，而是**没有可跑的内核**：`Assert-MihomoAbility` 门禁在真实操作之前就写 `blocked`
记录并留下 `bundle-abilities.txt`，避免把"内核没 ready"误报成 fail。

首跑还暴露出设备侧三条硬边界（详见 `docs/P0-DEVICE-RUNBOOK.md` §0.1）：`hdc smode` 与
`hdc target mount` 在零售版上被拒、`/data` 带 `nosuid,nodev` 且 `/data/local/tmp` 里的 NDK 二进制
**无法执行**（`Permission denied`，同目录 `/bin/sh` 脚本可跑）、`bm dump` 输出含重复键
（`metaData`/`metadata`）无法直接 `ConvertFrom-Json`。因此内核只能由已安装 HAP 里的 ability 驱动，
所有观测必须走 hilog + 应用 home 目录 + 控制器端口转发。

## 6. 风险

1. **P1 起的所有"通过"都缺真机确认**：内核实现在主机验证，设备上的 fd 语义、权限
   （`ohos.permission.MANAGE_VPN`）、`hdc` 侧 DNS/路由是新的失败面。
2. **VpnExtensionAbility 的 API 形态**以 SDK d.ts 为准（本轮已核对 `create()` 返回 fd、
   `startVpnExtensionAbility` 启停），但**没有在设备上跑过一次**；SDK 文档同时在
   `vpnExtension` 里警告该 ability 内不能引用 `@ohos.contact`/`geolocation` 等模块，
   我目前未引用。
3. **内核体积 61–68 MB**：未做裁剪，P4 若涉及包体积需要专门讨论（不建议手删 gVisor）。
4. **构建非字节可复现**：仅 2 字节差异，但下结论"可复现构建"时必须带这个限定。

## 7. 下一步（P1 起）

P1 建议做「订阅与节点管理」之前，先解决设备阻塞：需要一台能装 HAP、能开 VPN 的
HarmonyOS 真机或模拟器（`hdc` 可见）。没有设备时 P1 的验收同样无法闭环。
# 历史 P0 报告说明

本文保留早期交付时的状态与缺口。2026-12-16 后续已完成 entry 集成和六项实机验收，
当前证据见 [P0-DEVICE-VALIDATION-20261216.md](P0-DEVICE-VALIDATION-20261216.md)。
P1 首批交付见 [P1-STARTUP-RECOVERY-20261216.md](P1-STARTUP-RECOVERY-20261216.md)。

