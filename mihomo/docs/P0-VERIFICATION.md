# P0 验证记录（2026-12-16）

本文件只记录**本机真实验证过的内容与命令**，以及明确**没验证**的部分。所有路径均在
`C:\Users\Administrator\Desktop\Aquascope\mihomo\` 下。

## 1. 环境

| 项 | 值 |
| --- | --- |
| 主机 | Windows，Go 1.23.11 windows-amd64（`.tools/go`） |
| DevEco SDK | `D:\DevEco Studio\sdk`（`DEVECO_SDK_HOME`） |
| NDK | OpenHarmony native，clang 15.0.4，triple `aarch64-linux-ohos` |
| 设备 | **有**（2026-12-16 18:54 起）：`hdc list targets` → `5MT0226331013880`，HUAWEI Mate 80 Pro Max / `SGT-AL10` / API 26；本文 §1–§3 的主机验证是在设备接入前做的，接入后的结论见 §8 |

`hdc` 不在 PATH，实际路径 `D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe`。

## 2. 产物与校验

| 产物 | 字节 | 校验结论 |
| --- | --- | --- |
| `build/arm64/debug/libmihomo.so` | 71 081 352 | ELF64 / AArch64 / DYN；9 个 `mihomo_*` 导出齐全；`NEEDED` 仅 `libc.so`；含 debug 段 |
| `build/arm64/release/libmihomo.so` | 64 092 280 | 同上，且 debug 段已剥离；strip 后导出符号仍齐全 |
| `build/arm64/libmihomo_napi.so` | 182 760 | 导入 `napi_module_register`、含 `.init_array`、**不链接** `libmihomo.so`（运行时 dlopen）、`NEEDED` 仅 `libc.so` |
| `build/host/mihomo.exe` | 68 459 520 | 同源码 Windows 构建，用于 §3 |

命令：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/core/build_so.ps1            # debug
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/core/build_so.ps1 -Release   # release
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/build_napi.ps1         # NAPI 桥
```

`core/build_so.ps1` 内部串联 `go build` 与 `tools/verify_so.ps1`，任一校验不过即失败，
因此"脚本退出 0"本身包含了上述架构/导出/依赖断言。

### 2.1 可复现性：结构可复现，非字节可复现（实测）

连续两次 debug 构建：字节数完全相同（71 081 352），逐字节比较**只有 2 个字节不同**，
位于 `.rodata` 偏移 `0xA1F091`（Go 嵌入的构建标识）。`-trimpath -buildid=` 已开启仍未消除。

结论：版本固定的重建能产出功能等价的产物；**不承诺 sha256 一致**，脚本也不固定哈希。
要字节一致需要额外抹平 `.rodata` 里的该字段，本轮未做（也未被要求）。

清空 `build/arm64/{debug,release}` 后重跑三个构建脚本：debug 71 081 352 字节、release
64 092 280 字节、NAPI 182 760 字节且 sha256 与上一次完全相同（C++ 构建是确定性的），
说明构建不依赖上一轮的中间产物。**未验证**：把 `.tools/` 整个删掉后从零下载重建
（需要重新下载 Go 工具链 81 965 322 字节与 mihomo 模块，本轮未做）。

## 3. 主机等价 REST 验证（无设备时能拿到的最强证据）

命令：`powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/host_rest_check.ps1`
→ `HOST_REST_CHECK_OK`、退出 0；原始响应落在 `build/evidence/`。

这个脚本原来是"打印即通过"：任何一条 `FAIL:` 只写日志、退出码仍是 0，等于不能判红。
现在每条断言都进 `$failures`，末尾汇总成 `HOST_REST_CHECK_FAILED failed=N` 并 `exit 1`。

| 观测 | 结果 |
| --- | --- |
| 进程启动 → 首个已鉴权 `/version` 返回 200 | **118 ms** |
| `GET /version` | 200，35 字节，`version=v1.19.35 meta=True` |
| `GET /configs` | 200，1489 字节，含 `allow-lan`/`bind-address`/`log-level`/`mixed-port`/`mode`/`port`/`tun` 等 36 个键 |
| `GET /proxies` | 200，2315 字节，8 个节点：`COMPATIBLE, DIRECT, GLOBAL, PASS, PASS-RULE, PROXY, REJECT, REJECT-DROP` |
| 不带 `secret` 请求 `/version` | **401**（非 401 即判红，见下方变异） |
| `GET /configs` 的 `tun.enable` / `tun.stack` | `false` / `Mips`：主机配置不含 `tun:` 段，
  `RawTun` 默认 `Stack: C.TunMips`（`config/config.go:550`），与设备模板钉死的 `gvisor` 不同 |
| `/configs` 是否回显控制器块 | **不回显**：`external-controller`、`external-controller-cors`、
  `secret` 三个键都不在响应里（`getConfigs` 只渲染 `General`，见 DELTA-P0 D14） |

断言清单（全部在脚本里，任一条失败即退出 1）：三个端点都必须有响应体；`/version` 必须有
`version` 且 `meta=true`；`/configs` 必须保留 `mode`/`port`/`mixed-port`/`log-level`/`tun`
五个键、`tun.enable` 必须是 `false`、三个控制器键必须**不**出现；`/proxies` 至少两项且
必须含 `GLOBAL`；无 secret 的请求必须是 401。

变异（已还原）：把 `core/config/config.host.yaml` 的 `secret` 置空 →
`FAIL /version answered without a secret (status 200); the controller must not be anonymous`、
`HOST_REST_CHECK_FAILED failed=1`、退出 1；还原后回到 `HOST_REST_CHECK_OK`、退出 0。

这说明 v1.19.35 内核、`secret` 鉴权、三个只读接口在本机真实可用；**但它跑的是
Windows 构建的主机二进制，不是 arm64 `.so`**，不能替代真机记录。

## 4. ArkTS 层静态检查

命令：`powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/typecheck_arkts.ps1` → `TYPECHECK_OK: no type errors in core/, data/, vpn/`，
检查 6 个文件，日志 `build/logs/arkts-typecheck.log`。

做法：用 DevEco 自带的 `ets-loader/node_modules/typescript` 对 `core/`、`data/`、`vpn/` 下的
`.ets` 做 `tsc --noEmit --strict`，SDK 模块用 `tools/arkts_stubs.d.ts` 里**逐成员从 d.ts 抄来的**
最小声明替代；`pages/` 排除，因为 `struct` 不是 TypeScript 语法。

有效性证明（变异）：把 `this.api.getVersion()` 改成 `getVersionTypo()` →
`error TS2551: Property 'getVersionTypo' does not exist on type 'MihomoApi'` → 退出 1；
还原后退出 0。

已知局限：`TS28014`（napi `.so` 未在 ohos module 注册）只能容忍并单独打印，其余任何诊断都判失败。

## 5. 关键 API 事实（来自已安装 SDK，不是记忆）

- `vpnExtension.createVpnConnection(context).create(config: VpnConfig): Promise<number>`，
  返回的 `number` 就是 `tun.file-descriptor`；`destroy()` 关闭 VPN。
  （`@ohos.net.vpnExtension.d.ts:125 / :210 / :255`）
- `VpnConfig.mtu` 取值范围 **[576, 1500]**（同上 `:328` 附近注释），因此
  `core/config/config.min.yaml` 的 `tun.mtu` 定为 1400，不能沿用 9000。
- 启动/停止扩展用 `vpnExtension.startVpnExtensionAbility(want)` /
  `stopVpnExtensionAbility(want)`（同文件 `:93 / :110`），不是 `startAbilityByType`。
- `NAPI_MODULE` 靠加载期构造函数注册（`node_api.h:61-78`），所以桥接`.so` 的正确证据是
  "导入 `napi_module_register` + 有 `.init_array`"，不是"导出 InitModule"。

## 6. 没验证 / 阻塞项

以下为集成前历史阻塞，复现命令一并给出。2026-12-16 18:54 起设备已在场，阻塞原因从"无设备"变为
"已安装的 `com.aquascope.app` 不含 `MihomoVpnAbility`"（内核尚未并入 HAP，需授权集成），见 §8。
后续 entry 集成已获授权并实施；当前验证见
[P0-ENTRY-INTEGRATION.md](P0-ENTRY-INTEGRATION.md)。设备记录不随包构建成功而改判。

| 未验证项 | 阻塞原因 | 复现命令（集成后） |
| --- | --- | --- |
| 真机 `/version`、`/configs`、`/proxies` 记录 | 已装 bundle 不含 `MihomoVpnAbility` | `tools/device/run-all.ps1 -BundleName com.aquascope.app -Secret <页面密钥>` |
| 连续启动/停止/重启各 20 次无崩溃 | 同上（零售版 `aa start` 起扩展被拒，需 `-Manual`） | `tools/device/20-start-stop-20x.ps1 -Manual` |
| 启动五阶段耗时（进程首启/二启） | 同上 | `tools/device/30-stage-timing.ps1` |
| VpnExtensionAbility 与 TUN fd 真实交接 | 同上 | `tools/device/40-tun-forwarding.ps1`（以 `/connections` 的 `chains` 为准） |
| 后台回收后配置恢复 | 同上 | `tools/device/50-background-recovery.ps1` |
| `.so` 在 OHOS 上的实际加载（dlopen 路径/权限） | 同上 | `tools/device/40-tun-forwarding.ps1` 的 hilog 证据 |
| ArkTS 在 ArkTS 编译器（非 tsc）下的严格检查 | 无 ohos module | 接入 `ohos/entry` 后跑 `hvigor assembleHap` |
| 桌面/HAP 打包 | 未接入 ohos module | 见 `README.md` 接入步骤 |

另：`GOOS=android` 路线已实测失败（`android/log.h` 缺失），因此**只支持 `GOOS=linux`**；
这条是已验证的否定结论，不是猜测。

## 7. 设备验收脚本（2026-12-16 追加）

六项真机验收已脚本化：`tools/device/run-all.ps1` 依次跑 `00-preflight`、`10-tri-interface`、
`20-start-stop-20x`、`30-stage-timing`、`40-tun-forwarding`、`50-background-recovery`、
`60-hap-package`，每项写 `result-<item>.json` 与原始证据。执行单见 `docs/P0-DEVICE-RUNBOOK.md`。

| 验证 | 命令 | 结果 |
| --- | --- | --- |
| 脚本语法 | `tools/device/test_device_scripts.ps1` 的 syntax 段 | 10 个脚本全部可解析 |
| 判决逻辑（夹具） | 同上，stage/connections/ability 段 | 夹具断言全过（缺阶段、负时长、不可能的总时长、垃圾 JSON、chains 判定、`extensionInfos` 声明判定等）；合计 `DEVICE_SELFTEST_OK checks=48` |
| **全 blocked 时不得假通过** | 同上，no-device 段（桩 hdc） | `run-all` 退出 **2**，6+1 项结果文件全部 `blocked`，输出中不含 `passed` |
| 变异（4 类，全部被杀并还原） | 见下 | `d1`/`d2`/`d3` + 早前删 `Select-ProxiedConnections` 判定 |
| 契约漂移 | `tools/check_contracts.ps1` | `CONTRACTS_OK checks=94 entries=29`；变异（塞入 `/restart` 条目）→ 退出 1；变异（tags 加 cmfa）→ `FAIL the build tags never enable the embed-mode file` 退出 1，均还原后 94/94 |
| P1–P5 客户端契约 | `tools/stub/test_stub_contract.ps1` | `STUB_CONTRACT_OK checks=16`（三接口、401、404、204、storage 往返、connections 判定） |
| 五条红线 | `tools/check_redlines.ps1` | `REDLINES_OK checks=18`；变异（`config.min.yaml` 的 `stack: gvisor` → `system`）→ `FAIL device config pins stack: gvisor` 退出 1，还原后 18/18 |
| 路由是否真的挂载 | `tools/probe_routes.ps1` | `ROUTE_PROBE_OK cases=13`：`/restart` `/upgrade*` `/configs/geo` `/rules/disable` 全部 405（= 已挂载），`/debug/gc` `/ui` 404（= 未挂载），`/` `/providers/rules` 200。报告 `build/route-probe/route-probe.json` |

最近一次 `tools/p0_check.ps1` 全量：**12/12 步通过、退出 0**，输出 `P0_CHECK_OK`，
transcript 落在 `build/logs/p0-check.log`。
**这十二步全部是主机侧**；六项真机验收一项未执行，`run-all.ps1` 在有设备前只能是 `blocked`。

### 7.0 设备侧变异（2026-12-16 19:06，`tools/device/mutate_device_scripts.ps1`）

| 变异 | 被杀的断言 | 日志 |
| --- | --- | --- |
| `d1-drop-extension-section`：`Test-AbilityDeclared` 的段列表删掉 `extensionInfos` | `FAIL an extension ability inside extensionInfos is a declaration API 26 keeps VPN extensions out of abilityInfos`、`FAIL the gate lets the item run once the ability is declared code 2` | `build/device-mutations/d1-drop-extension-section.log` |
| `d2-gate-never-blocks`：`Assert-MihomoAbility` 的 `if (-not $probe.Declared)` → `if ($false)` | `FAIL the gate blocks when the installed bundle lacks the ability code 0` | `build/device-mutations/d2-gate-never-blocks.log` |
| `d3-drop-gate-call`：`10-tri-interface.ps1` 的门禁调用换成 `Write-Output` | `FAIL kernel-driving item calls the ability gate: 10-tri-interface.ps1` | `build/device-mutations/d3-drop-gate-call.log` |
| 早前：删 `Select-ProxiedConnections` 的 host/destinationIP 判断 | `FAIL only chains+destination entries count as proxied got 2` | — |

还原后：`DEVICE_MUTATION_OK killed=3 restoredExit=0`，自检回到 `DEVICE_SELFTEST_OK checks=48`。

### 7.1 路由探针证明的偏差（重要）

`tools/probe_routes.ps1` 用 `GET` 打只注册了 POST/PUT/PATCH 的路径来区分"挂载了"与
"没挂载"（chi 对已挂载路径的错方法回 405，对不存在路径回 404），因此**不触发任何 handler、
不改内核状态**。结论：我们的产物里 **embed mode 是关闭的**（`hub/route/patch_android.go`
的 `//go:build android && cmfa` 不成立，`hub/route/server.go:41` 的 `embedMode = false`
是最终值），所以 `/restart`、`/upgrade*`、`PUT|PATCH /configs`、`POST /configs/geo`、
`PATCH /rules/disable` 全部可调用。详细后果与我们的做法见
`docs/INTERFACE-DELTA-P0.md` §1.1 与 D1/D2/D13。

无设备时 `tools/device/run-all.ps1` 的实测结果（2026-12-16 17:59:52，证据目录
`build/device-evidence/20261216-175952-run-all/`）：

| 项 | 状态 | 理由 |
| --- | --- | --- |
| preflight / tri-interface / start-stop / stage-timing / tun-forwarding / background-recovery | `blocked` | `no device attached (hdc list targets was empty)` |
| hap-package | `blocked` | `integration inputs missing`：`module.json5` 未声明 `MihomoVpnAbility`、`ohos/entry/libs/arm64-v8a/` 缺两个 `.so`、`rawfile/config.min.yaml` 缺失、`main_pages.json` 未路由 mihomo 页面 |

`run-all.ps1` 退出码 **2**（有 blocked、无 fail），**没有任何一项被记成 pass**。
