# 自托管 Windows 门禁工作流

`publish-unsigned.yml` 保持不变。新增 [`.github/workflows/native-gate.yml`](../.github/workflows/native-gate.yml) 在自托管 Windows runner 上复现完整门禁，因为编译基线 `targetSdkVersion: 26.0.0`、`runtimeOS: HarmonyOS` 依赖本机 DevEco SDK 与 MSYS2 工具链，公开托管镜像没有对应 SDK。

**版本模型：API 26 是编译、目标和验收基线；API 20–25 是向下兼容范围，最低为 API 20 / `60000020`；API 27+ 是向上适配范围，必须使用对应 SDK 与设备单独验证，不因“高于 26”自动视为兼容。** 不再开展 API 12–19 下探。截至 2026-12-13 复核，公开版本清单列出 20=`6.0.0`、21=`6.0.1`、22=`6.0.2`、23=`6.1.0`、24=`6.1.1`；API 25 未获得权威映射，不得用相邻版本推断。本机实际编译 SDK 为 `26.0.0.105 / Release`，目标为 `260000026`；R6 提示词中的 `26.0.1.120 Beta1` 只是更早的历史前提。

### API 25：官方映射缺失时的判定流程

`tool/build_sdk_compat.ps1 -Api 25` 默认拒绝猜测，这是有意的安全门，不是遗漏。只有取得**华为官方版本清单/DevEco SDK 元数据/官方兼容文档**中“API 25 ↔ 精确 `compatibleSdkVersion`（形如 `x.y.z(25)`）”的对应证据后，才可按以下顺序解除：

1. 记录来源 URL、查询日期、原文版本号和适用产品（HarmonyOS 而非 OpenHarmony 相邻命名），不得从 24=`6.1.1(24)` 推断 25。
2. 用显式 `-SdkVersion <精确映射>` 运行隔离构建；脚本仍会校验括号内 API 必须为 25，并计算/核对 `minAPIVersion`。
3. 要求 `COMPAT_OK`、官方高版本 API 警告为 0、4 个原生库、`targetAPIVersion=260000026`，再运行该 HAP 的包测试。
4. 在 API 25 真机完成 VPN、证书、MCP、存储迁移与原生库启动验证后，才能把“构建兼容”升级为“该设备验收通过”。
5. 若仍无权威证据，保持脚本拒绝并在版本矩阵写 `blocked: official API 25 mapping unconfirmed`；不得为了凑齐 20–25 而填写猜测值。

### API 27+：前向适配清单模板（当前无 SDK、无适配结论）

当前未安装/核验 API 27+ SDK，本轮**不产出兼容或已适配结论**。获得对应 SDK 与授权设备后，逐项填写证据，任何一项未完成都只能写 `blocked` 或 `inconclusive`：

| 检查域 | 必做动作 | 通过证据/措辞 |
| --- | --- | --- |
| SDK 与包元数据 | 记录 `apiVersion/platformVersion/version/releaseType`、target、compile、min；确认 Release 类型与上架要求 | 实际 SDK 检查输出 + HAP `module.json`；不得沿用 26 的数值 |
| `.d.ts` 能力差异 | 对 VPN/授权、窗口/输入法/导航栏、后台任务、通知、文件/偏好、证书、分享/扫码、N-API 声明做 since/deprecated/behavior 扫描 | 新 API 清单、调用点、守卫或替代实现；静态扫描 0 个未处理高版本调用 |
| 行为变更 | 评审系统材质、权限弹窗、VPN 生命周期/finalizer、后台取消、键盘与窗口避让、文件选择器、证书信任、网络/回环策略 | 每项记录官方变更链接、影响页面、回归步骤和设备结果 |
| 原生与协议 | 重建 OpenSSL/QuickJS/zstd/zstd 依赖，检查 NDK 符号、sysroot、64 位 ABI、TLS/HTTP2 行为 | 主机构建 + HAP 原生库清单 + 真机抓包/TLS 回归；不得由“能启动”推断协议正确 |
| 必跑基准与用例 | 完整 `tool/ci_native.ps1`、API 27 包测试、`api_compat_scan`、VPN 快速重启/后台、MCP 43 工具与脱敏、HAR/正文哈希、长列表/内存/帧率 | 新基线计数只增不减或列明重命名；性能单次采样不得改写基线 |
| 设备验证 | 至少覆盖启动、VPN 授权/拒绝/停止/重启、TLS/MITM、导入导出、迁移、键盘/旋转/分屏、后台取消 | 按实际 API/型号/提交/HAP SHA-256 记录；11 项审计在映射更新前不手工减少 |
| 发布与回滚 | 核对 AGC 目标 API、签名 profile、市场审核材料；保留 API 20–26 回滚包和数据迁移备份 | Release 验证 + 安装/覆盖升级/回滚说明；除非另行获批，不修改 `dist` 跟踪策略 |

措辞规则：只能写“已在 <API/设备/SDK> 验证 <具体项目>”；不得写“API 27+ 全兼容”“高于 26 所以没问题”。未实测的更高 API 继续标为未验证。

### 现有系统能力适配矩阵（2026-12-12）

依据为本机 API 26 SDK `.d.ts` 声明和实际源码。除特别说明外，“已验证”仅指 ArkTS/Node 组件或 HAP 构建，真机行为仍需按设备矩阵验收。

| 域 | API 依据与源码 | API 26 基线行为 | API 20–25 路径 | 验证/边界 |
| --- | --- | --- | --- | --- |
| VPN 授权 | `@ohos.net.vpnExtension.d.ts`：`createVpnObserver`/`onAuthorizationResult` since 26；`vpn/VpnAuthorization.ets` | 动态导入并订阅当前 token 的授权结果，拒绝发布 `vpn_authorization_denied`；允许不等于隧道已运行。观察者对象在进程内保留并跨会话复用，`stop()` 只注销回调：系统 finalizer 在主线程同步调用 `EventManager::DeleteAllListener()`，释放引用会触发 `THREAD_BLOCK_6S` | 无该静态导出或加载失败时返回 false，沿用扩展异常、状态错误与 30 秒超时；停止/失败注销并防止迟到回调 | 独立观察器 10 项（含进程级复用与并发创建 2 项）、Ability 拒绝/重启复用集成测试通过；真实弹窗、GC 时序待真机 |
| VPN 自身保护 | 同文件 `VpnConnection.protect(fd)` since 11、`protectProcessNet` since 22；`@ohos.net.socket` TCP/UDP `getSocketFd` since 23 | 创建连接后保护进程网络，失败不拆隧道 | 22+ 使用进程保护；20–21 依赖自身包名过滤，不能用新 fd 接口补齐；白名单剔除自身、黑名单去重 | 配置/失败分支 Node 测试通过；20–21 防自环效果及各模式真机 blocked |
| 字号 | `ApplicationContext.setFontSizeScale`；`EntryAbility.onCreate/onConfigurationUpdate` | 读取配置并夹取 0.9–1.3 | API 20 可直接使用，无旧系统分支 | 迁移/平台测试通过；实际字体、分屏与重建待真机 |
| 窗口/系统栏 | `NativeSystemBars.ets` 使用 `setWindowSystemBarEnable`、`setWindowLayoutFullScreen` 等现行动口，不使用已废弃的旧设置方法 | 保持沉浸式与键盘避让 `RESIZE_WITH_CARET` | 同一现有接口覆盖 20+ | API 20 扫描 0 高版本警告；避让、深色/浅色与旋转待真机 |
| 列表 | `NativeCaptureHome.ets`、`NativeAdvancedPage.ets` 已移除 API 26 专属 `memoryOptimizationStrategy` 第三参数；按 rowCount 显示空态 | 使用通用 `LazyForEach` 与稳定 key | 不依赖滚动索引 -1 或新内存策略 | Node UI 测试与 API 20–24 构建通过；长列表帧率/内存待真机 |
| 分享 | `OhosServices.shareCompleted` 使用现行 `shareCompleted` 监听/注销 | 分享完成后清理临时文件 | 不保留已撤回的 API 18 判断；最低 20 可直接使用 | 平台测试通过；系统分享面板与回调待真机 |
| 证书 | `@ohos.security.certManager.d.ts`：`getCertificateStorePath` since 18；`NativeCore.ets` | 直接获取证书存储路径 | API 20+ 全部可用，无需 API 18 降级 | HAP/导出测试通过；真实 CA 安装与 TLS 校验待真机 |
| 后台任务 | `OhosBackground.ets` 的 `startBackgroundRunning`/`stopBackgroundRunning` 与系统取消监听 | 启动前台代理任务，系统取消时停止 VPN 并发布原因 | 同一现有接口覆盖 20+ | 权限/取消组件测试通过；后台保活与取消策略待真机 |
| 存储 | 22 个路径条目、应用级 `filesDir` 与模块级 VPN context 约定 | 保留 `flutter.` 偏好前缀及旧编码 | 不因版本改变路径或序列化 | 存储契约/native 测试通过；升级安装迁移待真机 |
| 内存压力 | `@ohos.app.ability.Ability.d.ts`：`onMemoryLevel` since 9，且官方警告回调中释放 UI 可能阻塞主线程 | 当前**未接入**新回调；无独立可安全释放的大型纯缓存，行数据随快照更新淘汰 | 所有版本一致，不清空规则、历史、证书、编辑内容或抓包数据 | 评审决定不增加空回调；设备内存收益和低内存行为仍 blocked |

## 触发与并发

- `push` 到 `main`/`master`、同仓库分支的 `pull_request`、`workflow_dispatch`。来自 fork 的 PR 不会在持有本机签名配置的自托管 runner 上执行（job 条件直接跳过），需要先由维护者审查并转入同仓库分支。
- 并发组按工作流与 ref 隔离；PR 触发时取消旧运行，分支推送不取消，避免丢失证据。
- 可选输入：`perf` 运行非阻断性能阶段，`perf_check` 启用基线回归阻断。

## Runner 标签与前置安装

所需标签：`self-hosted`、`windows`、`x64`、`aquascope`。

runner 机器必须预装：

1. DevEco Studio 6.9 GB SDK，仓库变量 `DEVECO_SDK_HOME` 指向 SDK 根目录。
2. MSYS2 ucrt64：`cmake.exe`、`ninja.exe`、`ctest.exe`；`usr/bin` 下的 `perl.exe`、`make.exe`、`dash.exe`。
3. Python **3.12**（CTest 固定的 gzip 字节样例依赖该版本；预检会拒绝其他次版本）、Node（DevEco 自带或独立安装均可）。
4. `ohos/build-profile.json5` 与签名材料只放在 runner 本机，**不提交**；工作流只检查文件存在，不读取内容，也不打印任何签名/凭据。
5. 工作流使用 `shell: powershell`（Windows PowerShell 5.1 即可），不要求额外安装 PowerShell 7；`MSYS2_ROOT` 当前固定为 `C:\msys64`，其他安装位置需同步修改 workflow 环境变量。
6. `actions/checkout` 设置 `clean: false`，避免默认 `git clean -ffdx` 删除未跟踪的 `ohos/build-profile.json5`、`.sign/**` 与 `local.properties`。更新代码仍由 checkout 完成；切换分支后残留的未跟踪构建目录由 runner 维护策略定期清理，不能用全量 clean 替代。

预检失败时任务立即非零退出，并在日志中列出缺失项。

## 失败语义与证据

- `tool/ci_native.ps1` 任一步失败都会非零退出；工作流不使用 `continue-on-error` 掩盖门禁失败（证据收集步骤除外）。
- 证据上传到 artifact `native-gate-evidence`：`build/ci/gate.log`、`build/ci/audit.log`、`build/ci/hap-sha256.txt`。
- Step summary 分开记录“组件测试 / 构建与包 / 整体审计”三类结论；`unverified=11` 等设备项原样出现在审计行，不用一个绿色对勾掩盖。
- 工作流不接触 `.sign/**`、不打印 `ohos/build-profile.json5`、不提交 `local.properties`。

## 首次接入验证

**2026-12-11 本机状态：静态前置已核对，真实运行仍未完成。** 本机存在 SDK、Python 3.12、Node、MSYS2 `perl/make/dash/cmake/ninja/ctest` 与 runner-local `ohos/build-profile.json5`；但没有 `.runner` 注册信息、没有 `Runner.Listener`/`Runner.Worker` 进程，GitHub Actions API 只有两次 `Publish unsigned HAP` 成功记录，没有 `Native gate` 运行。当前 `master` 还领先 `origin/master` 3 个提交，且本轮改动尚未提交/推送，因此远端也拿不到本工作流的最新修复。以下步骤必须在注册并推送后执行，不能用本机 `ci_native.ps1` 的退出码替代：

1. 在 runner 上确认 `DEVECO_SDK_HOME`、MSYS2 路径与 `ohos/build-profile.json5` 存在；在仓库 Settings → Secrets and variables → Actions → Variables 设置 `DEVECO_SDK_HOME`（变量不是密钥，不要把任何签名内容写入变量）。
2. 按 GitHub 自托管 runner 指引注册标签 `self-hosted,windows,x64,aquascope`，以普通服务/进程运行；确认 runner 的工作目录就是包含本机签名配置的目录，并限制其他不可信用户/仓库使用该 runner。
3. 推送包含本工作流的提交后手动 `workflow_dispatch` 运行一次，确认预检、完整门禁、证据上传全部成功。
4. 检查 artifact 中 `hap-sha256.txt` 与本地 Debug/Release 产物一致。
5. 打开 Step summary，确认组件、包与审计三类结论分开显示，且审计仍为 `unverified=11`。
6. 推送一个故意失败的同仓库 PR（例如临时改坏一个断言）验证门禁确实非零退出且失败证据仍上传，然后回滚；不要向主分支推送失败提交，也不要用 fork PR 测试此 runner（job 会跳过）。

真实成功/失败运行完成前，本项在 `review.md` 中保持“未验证”。

## R4 执行单：注册、成功、失败（2026-12-11，`blocked: no runner`）

本机再次核对：`.runner` 不存在，无 `Runner.Listener`/`Runner.Worker` 进程；`hdc` 与 runner 无关；`master` 仍有未提交改动且未推送。**没有任何 Native gate 运行 URL，因此不能写“CI 已验证”。** 已完成的只是本地预检与 workflow 静态检查。

### A. 机器预检（在 runner 工作目录用 PowerShell 5.1 执行）

```powershell
$ErrorActionPreference = 'Stop'
$env:DEVECO_SDK_HOME = 'D:\DevEco Studio\sdk' # 按实际路径
python --version                    # 必须 3.12.x
node --version
python tool/sdk_version_check.py --sdk-root $env:DEVECO_SDK_HOME
# 期望：apiVersion=26 platformVersion=26.0.0 version=26.0.0.105 releaseType=Release
Test-Path ohos/build-profile.json5 # 只检查存在，不读取/打印内容
Test-Path .sign                   # 仅由 provisioning 管理，禁止日志展开
Get-PSDrive C                     # Free >= 20 GB
(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem').LongPathsEnabled # 1
foreach ($t in 'perl','make','dash') { Test-Path "C:\msys64\usr\bin\$t.exe" }
foreach ($t in 'cmake','ninja','ctest') { Test-Path "C:\msys64\ucrt64\bin\$t.exe" }
```

workflow 的 Preflight 已包含上述关键项（SDK 断言、20 GB、长路径、Python 3.12、MSYS2、runner-local 配置存在性）。任一缺失立即退出，不进入完整构建。

### B. 注册（需用户在 GitHub/机器上操作）

1. 仓库 Settings → Actions → Runners → New self-hosted runner → Windows x64，按页面命令下载/配置；标签追加 `aquascope`，最终为 `self-hosted,windows,x64,aquascope`。
2. 使用普通专用账户运行服务或交互式 runner；工作目录固定，保留未跟踪的 `ohos/build-profile.json5`、`.sign/**`、`local.properties`。
3. 在仓库 Variables 设置 `DEVECO_SDK_HOME`；**不要**把签名私钥/密码写入 Variables、日志或 artifact。
4. 仓库 Settings → Actions → General 限制 runner 只用于本仓库；fork PR 已由 job 条件跳过。发布任务与门禁任务共用机器时，必须先做签名材料隔离评估。
5. 推送权属于用户；本轮不 commit、不 push。推送后手动 `workflow_dispatch`，分支选包含本执行单的分支。

### C. 成功运行证据

记录：run URL、run id、commit SHA、runner 名/标签、SDK 行、CTest/Node 计数、Debug/Release HAP 哈希、artifact `native-gate-evidence` 下载后的 SHA-256。artifact 中 `gate.log` 必须退出 0，`audit.log` 仍为 `blocking=0, contract_mismatch=0, integration_errors=0, unverified=11, stable_error=53, runtime_error=46`；`hap-sha256.txt` 必须含 `SDK: apiVersion=26 ...` 与 `API: min=60000020 target=260000026 compile=26.0.0.105 release=Release`；公开模板同时固定 `compatibleSdkVersion=6.0.0(20)`、`targetSdkVersion=26.0.0` 与 `compileSdkVersion=26.0.0`。完整门禁还必须包含 `build_sdk_compat.ps1 -Api 20` 的 `warnings=0` 证据，兼容包也必须保持目标 `260000026`。这些结果不等同于已验证 API 20–25 设备；API 27+ 尚无适配结论。与本机哈希比较时只比较**同一源码提交、同一配置**；时间戳/签名不同则记录差异，不要求字节相同。

### D. 失败语义演练（需同仓库非主分支/PR，不得用 fork）

1. 从通过的提交建 `ci-failure-drill/<timestamp>`，只临时改坏一个确定性断言（例如把已有测试的期望值改错），推送并确认 Native gate 非零退出。
2. 确认 `Collect evidence` 仍执行、artifact 可下载、Step summary 标红；`continue-on-error` 只允许出现在证据步骤。
3. 记录失败 run URL、失败测试名、artifact 哈希；随后 revert/删除临时分支。不得把失败提交合入 `master`。
4. 分支保护是否要求 `Native gate` 单独记录；未启用时不得声称“门禁阻塞合并”。

**回滚**：注销 runner、移除仓库 Variable、恢复上一版 `native-gate.yml` 均可；不影响 `publish-unsigned.yml`。当前阻塞项：已注册 runner、推送授权、两次真实 run URL。

### R6 证据记录模板（2026-12-13，仍 blocked）

当前没有 runner 注册或真实 Native gate run，以下字段必须由实际运行填写，不能用本机 `ci_native.ps1` 替代。成功运行 1 次；失败语义至少验证“断言失败导致非零”和“证据步骤仍上传/总结标红”两类场景，可合并为两次受控失败演练。

```text
run_url=
run_id=
commit_sha=
runner_name=
runner_labels=self-hosted,windows,x64,aquascope
workflow_ref=
started_at= / finished_at=
sdk=apiVersion=26 platformVersion=26.0.0 version=26.0.0.105 releaseType=Release
ctest=65 -> 实际通过数/总数
node=188 -> 实际通过数/总数
material_policy=selftest + scanned .ets / violations
compat_api20=warnings=0 native=4 min=60000020 target=260000026
audit=contract_mismatch=0 integration_errors=0 unverified=11 stable_error=53 runtime_error=46
debug_hap_sha256=
release_hap_sha256=
artifact=native-gate-evidence
artifact_sha256=
failure_drill=失败用例名 / 非零退出码 / 证据是否上传 / run URL
```

失败演练只在同仓库临时分支或 PR 进行，禁止 fork PR；不得向主分支推送故意失败的提交。完成后回滚临时断言并删除/停用分支。`unverified=11` 不因 CI 成功而减少。

### Sanitizer / libFuzzer 外部条件（blocked）

本机 MSYS2 `mingw-w64-ucrt-x86_64-compiler-rt` 虽包含 builtins/fuzzer/profile，但缺少可用的 ASan/UBSan 运行库，因此本轮**没有运行也没有通过** ASan/UBSan/libFuzzer。解锁需要：提供匹配当前编译器的 `libasan`/`libubsan`（或改用带完整 sanitizer runtime 的受支持工具链）、确认 CMake 的 sanitizer 开关能链接成功，并为 libFuzzer 准备固定语料、最大长度、运行时长/迭代上限与崩溃 artifact。执行后分别记录构建命令、运行命令、退出码、用例数、语料版本、崩溃/去重结果与修复提交；环境未满足时只能写 `blocked: runtime unavailable`，不能写 pass。

## 已知边界

- 设备/VPN 验收不在本工作流内；`unverified` 不会因为 CI 变绿而减少。
- runner 的 `ohos/build-profile.json5` 若缺失，Hvigor 无法完成 Debug/Release 包检查；这属于环境前置，不是工作流放宽。
- 性能阶段仍只采集主机数据；设备性能必须在设备验收中单独测量。

## 沉浸式系统材质禁用与 API 20–25 兼容（2026-12-13）

### 官方依据与结论

HarmonyOS 26.0.0 起，Dialog、Toast、AlphabetIndexer 与文本选择菜单默认开启沉浸式系统材质。官方 `uiMaterial` / `MaterialState` 的起始版本为 26.0.0；在不支持沉浸式材质的设备上，该设置“可设置但无效果”；`MaterialState.DISABLE` 的语义是禁止所有组件开启沉浸式材质，即使组件主动设置材质参数也不生效。`metadata` 自 API 9 起就是通用 name/value 容器，API 20–25 不解析 `ohos.arkui.UIMaterial.state`，会将其作为未知条目安全忽略。

因此本工程采用 entry 模块级 metadata 全局禁用，而不是逐组件关闭：API 26 恢复原有不透明背板，API 20–25 渲染路径不变，不需要 `canIUse`、`apiAvailable`、`MaterialProbe` 或任何运行时版本分支。配置即事实，设备能力差异由系统自行处理。

### 配置契约

| 项 | 值 | 约束 |
| --- | --- | --- |
| 配置文件 | `ohos/entry/src/main/module.json5` | 唯一配置改动 |
| 层级 | `module.metadata[]` | 与 `pages`、`querySchemes` 同级；不得放入 ability 级 |
| 键 | `ohos.arkui.UIMaterial.state` | 大小写固定，不得改写 |
| 值 | `disable` | 对应官方 `MaterialState.DISABLE` 的小写形式；禁止数值 `2`、`enable`、`default` 及其他拼写 |
| 模块类型 | `module.type = "entry"` | 已满足；配置只对 entry 模块生效 |
| 回滚 | 删除该 metadata 条目 | 不涉及缓存清理或版本号调整 |

### 受影响弹层清单

8 处确认对话框均只传 `title`、`message`、`primaryButton`、`secondaryButton`，没有显式设置 `backgroundColor`、`backgroundBlurStyle` 或 `shadow`；Toast 只设置 `message` 与 `duration`；文本选择菜单由系统根据 `copyOption(CopyOptions.LocalDevice)` 创建，业务代码没有可配置的菜单选项。因此本工程必须依赖全局 disable，逐组件关闭既不可行也不必要。

| 类别 | 位置 | 当前 options | 结论 |
| --- | --- | --- | --- |
| 确认对话框 | `NativeAdvancedPage.ets:89,157` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeCaptureHome.ets:179` | 仅消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeCertificatePage.ets:36` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeDocumentPage.ets:32` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeFavoritesPage.ets:39` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeHistoryPage.ets:44` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeReplayPage.ets:60` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| 确认对话框 | `NativeRulePage.ets:68` | 仅标题/消息/按钮 | 全局 disable 覆盖 |
| Toast | `NativeUiStore.ets:544` | 仅 `message`/`duration` | 全局 disable 覆盖 |
| 文本选择菜单 | `NativeAboutPage.ets:96` 等 `copyOption` 文本 | 系统创建 | 全局 disable 覆盖 |

### 三档验证矩阵

| 档位 | 环境 | 验证操作 | 通过标准 | 当前证据 |
| --- | --- | --- | --- | --- |
| 1 | API 26，支持沉浸式材质 | 冷启动，依次打开 8 个确认框、Toast，长按可复制文本 | 全部背板不透明，无材质折射或半透明叠加；状态栏/导航栏仍由 `NativeSystemBars` 现有取色逻辑决定 | PASS（HUAWEI Mate 80 Pro Max，API 26 Release）：确认框背板采样 `(248,248,249)` 不透明；长按 SHA-256 的文本选择菜单正常；状态栏/导航栏正常。Toast 见下方既有问题说明 |
| 2 | API 26，不支持沉浸式材质或低算力 | 同档位 1 | 结果与档位 1 一致；“设置可设置但无效果”属预期，不得误判为缺陷 | blocked：无“不支持材质/低算力”的 API 26 设备；官方语义“可设置但无效果”已记录，不误判为缺陷 |
| 3 | API 20/21（兼容范围 20–25） | 冷启动、启停 VPN、打开 8 个确认框与 Toast | 界面、文案、Toast 位置/时长/背景与改动前逐像素一致；无 module.json5 解析警告、崩溃或白屏 | 构建/静态证据通过；运行时 blocked：无可用 API 20/21 设备 |

**证据边界**：档位 1/2 不能因为 API 20 构建成功而判定通过；档位 3 也不能因为 API 26 配置存在而判定通过。三档运行时结论必须分别记录；档位 1 已在 API 26 真机执行，档位 2、3 仍为 blocked，不得用构建或静态扫描替代运行时验收。

### 当前证据状态（2026-12-13）

- API 20 Debug 兼容构建实际执行（本机无 `pwsh`，使用仓库支持的 Windows PowerShell 5.1 等价命令）：

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 20 -Configuration Debug
  ```

  退出码 0，输出 `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=4`；产物为 `build/sdk-compat/artifacts/Aquascope-api20-debug-unsigned.hap`，结果 JSON 为 `build/sdk-compat/artifacts/api20-20261213-170310.json`。
- 源码策略扫描：`python tool/check_material_policy.py --self-test` 四类夹具全部通过；默认真实扫描 85 个 `.ets` 文件，0 违规。
- HAP 产物断言已加入 `test/ohos_native_build_test.py`：打包后的 `module.json` 必须含 `ohos.arkui.UIMaterial.state` 且值为 `disable`。对上述 API 20 兼容 HAP 的 `module.json` 已做只读核对：`module.type=entry`，metadata 为 `[{"name": "ohos.arkui.UIMaterial.state", "value": "disable"}]`；最终完整门禁中的 unittest 断言与 API 26 Debug/Release 包检查均已执行并通过。
- API 26 真机验收（2026-12-13）：HUAWEI Mate 80 Pro Max（系统 API 26 Release，serial `5MT0226331013880`）安装并启动成功（`devecocli run --skip-build`，`Smoke: PASS`）。HTTPS 与证书页“恢复上次证书”确认框背板像素采样为 `(248,248,249)`，页面被遮罩压暗而弹窗背板不透明、无文字透出；长按 SHA-256 文本弹出系统文本选择菜单（复制/翻译/分享/搜索），均正常；状态栏与导航栏取色正常。截图证据：`05-ca-confirm.png`、`25-default-dialog.png`、`35-text-menu.png`、`36-restored-dialog.png`。
- A/B 对照结论：临时移除 metadata 后重新构建并安装默认构建，确认框同为不透明近白，与该设备上的禁用构建视觉不可区分；因此本机无法用“视觉差异”单独证明 metadata 生效，生效证据以 HAP 内 metadata 契约与官方语义为准，不虚构运行时差异。A/B 后已恢复 metadata、复建并重装，包内 metadata 复核为 `disable`。
- Toast 既有问题（非本改动回归）：Toast 日志显示完整挂载/动画/卸载，但截图仅见阴影、内容不可见；两种构建均出现 `AceTheme ... not contains toast_pattern!` 警告，A/B 默认构建表现一致，判定为既有主题资源问题，另案跟踪。
- Toast 修复（R7 P3，2026-12-13 22:05）：根因定位为**设备侧 `ohos_theme` 未解析出 `toast_pattern`**（SDK `previewer/common/resources/entry/resources.txt` 中该 pattern 归 `ohos_toast_pattern` id `125829889`，而设备运行时的 `AceTheme ... not contains toast_pattern!` 说明主题解析拿不到它），应用自身只有 `base/dark/element/color.json` 的应用配色资源，并没有提供系统主题 pattern 的能力；`Index.ets:49` 的 `setColorMode` 只切换明暗，与 pattern 缺失无关。修复方式是在 `NativeUiStore.notify()` 用应用自有资源显式设置 `backgroundColor: $r('app.color.native_surface')` 与 `textColor: $r('app.color.native_text')`（`ShowToastOptions` 自 API 12 支持，兼容范围 20–25 覆盖），随明暗模式自动切换，不硬编码色值、不改系统主题、不新增权限。真机（API 26 Release，`5MT0226331013880`）两种模式各截一张：暗色 `build/device-test/r7-p3/toast-dark.jpeg`（深灰背板 + 浅色文字）、浅色 `build/device-test/r7-p3/toast-light.jpeg`（白色背板 + 深色文字），文案均为「已复制到剪贴板」，清晰可读。验证入口为「工具箱 → URL → 编码 → 复制结果」，即 `NativeUiStore.perform('copyText')` 成功后的 `notify($r('app.string.native_copied'))`。验证后主题已恢复「跟随系统」。
- 最终完整门禁：`powershell -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1 -SdkRoot "D:\DevEco Studio\sdk"` 退出码 0；SDK `26.0.0.105 / Release`；CTest 65/65；Node 188/188；material-policy 自检 4/4 + 真实扫描 0 违规；API 20 兼容构建 `warnings=0 native=4`；Debug/Release HAP 各 10/10；audit blocking=0；CI_TOTAL 72.93s。
- 系统栏逻辑未改动：`git diff` 对 `ohos/entry/src/main/ets` 为空，`NativeSystemBars.ets` 仍按 `native_surface`/`native_background` 资源色推导状态栏与导航栏，未引入任何材质 API。

### 代码红线与门禁

- 禁止在 `ohos/entry/src/main/ets/**/*.ets` 中 import `uiMaterial`，包括从 `@kit.ArkUI` 命名导入、默认导入、副作用导入与动态 import 字符串；禁止调用 `systemMaterial`。
- 检查器剥离 `//` 与 `/* */` 注释，注释中的说明文字不算违规；普通字符串文案不算代码引用，但 import 说明符中的同名 token 必须命中。
- 门禁命令与退出码：

  ```powershell
  python tool/check_material_policy.py --self-test
  python tool/check_material_policy.py
  ```

  `--self-test`：退出码 0 表示四类临时夹具（干净文件、`uiMaterial` import、`systemMaterial` 调用、注释提及）全部符合预期，非零表示自检失败。默认真实扫描：退出码 0 表示无违规，1 表示发现违规并逐条输出 `file:line: token`，2 表示扫描根不存在。`tool/ci_native.ps1` 的 `material-policy` 阶段顺序执行上述两条命令，使用既有 `Invoke-Checked`；任一非零即终止完整门禁并保留输出。

  **2026-12-13 本轮证据**：`--self-test` 输出 `MATERIAL_POLICY_SELFTEST_OK 4/4`，退出码 0；默认真实扫描输出 `MATERIAL_POLICY_OK scanned 85 .ets files`，退出码 0。

- API 26 基线一致性门禁（`api26-config` 阶段，2026-12-14 新增）：

  ```powershell
  python tool/api26_adaptation_check.py --self-test
  python tool/api26_adaptation_check.py
  ```

  检查内容：公开模板与 native 探针的 `compatibleSdkVersion=6.0.0(20)` / `targetSdkVersion=26.0.0` / `compileSdkVersion=26.0.0` 三字段及其大小关系、`tool/sdk_version_check.py` 的 `26.0.0.105 / Release`、四处 `modelVersion=26.0.0`、入口模块的权限集合与 material metadata、`app.json5` 版本字段、源码中需要 API 26 显式处理的符号（`onScrollVisibleContentChange`、`AgentOperation`、`getClientSessionId`；material 关键词仍由 `material-policy` 阶段负责）、“功能 × API 版本”矩阵对应的 8 个能力探测点（VPN 授权观察者、`protectProcessNet`、系统 CA 路径、VPN 扩展、扫码、图片解码、系统分享、后台长时任务）、5 个能力缺失提示（`vpn_extension_unavailable`、`vpn_start_timeout`、`background_unavailable`、`scan_unavailable`、`share_unavailable`）是否在 `NativeUiErrors` 与三套 locale 中齐全，以及兼容性文档第 13 节矩阵的 12 个功能行。它不读取 SDK、签名材料、根 `build-profile.json5` 或 `local.properties`，因此可在无 SDK 环境运行；退出码 0 为通过，1 为发现偏差，2 为仓库根缺失。`--self-test` 用 5 个临时夹具（干净、target 漂移、modelVersion 漂移、缺 `compileSdkVersion`、空列表事件）验证判定不是恒真。

  **本轮证据（Linux，无 SDK/pwsh）**：`--self-test` 输出 `API26_ADAPTATION_SELFTEST_OK 9/9`；默认真实扫描输出 `API26_ADAPTATION_OK baseline=26.0.0 floor=6.0.0(20) model=26.0.0 scanned 85 .ets files`，退出码均为 0。该阶段不替代 HAP 构建与真机验证。

### 被否定的备选方案

- **B：逐组件调用 `systemMaterial(uiMaterial.Material.empty)`**。否决原因：必须 import 仅 26.0.0 存在的 `uiMaterial`，直接违反 API 20 兼容红线；`showAlertDialog` 不接受该属性，需要把 8 处确认框迁移到 `openCustomDialog`，并连带改动弹层状态与系统栏取色，改动面和回归风险远超单个 metadata。
- **C：保留 `MaterialState.DEFAULT` 不动**。否决原因：默认语义随系统版本漂移，只对“未设置背景色”的弹层生效；无法保证 API 26 支持设备、API 26 不支持设备与 API 20/21 三档一致，也无法用稳定断言验证。声明 `DISABLE` 才是显式、可审计、可回滚的事实。

### 回滚

删除 `ohos/entry/src/main/module.json5` 中 module 级 `metadata` 条目即可恢复系统默认行为；不需要清理 HAP/IDE 缓存，不需要调整 `compatibleSdkVersion`/`targetSdkVersion`，也不与任何版本号或签名配置耦合。回滚后重新构建并安装 HAP 生效。

## 存储写入清单新鲜度门禁修复（2026-12-13，R6）

此前 `tool/storage_inventory.py --check` 只检查 `contracts/writers.md` 是否存在，不比较生成内容，因此源码写入点行号漂移或新增写入路径不会使门禁失败。现将 `writers.md` 与其他生成文件一样进行全文比较：缺失报 `missing writers.md`，内容不一致报 `stale writers.md`，均退出 1。

本次运行写入模式只更新了 `contracts/writers.md`，22 条存储路径和其他契约不变。新增登记：

- `native-backend/src/runtime/certificate_editor.cpp:117`：CA 导出到用户选择的 `exports/` 托管路径，原子写入证书 PEM；不是 CA 权威材料的激活/替换事务。
- `native-backend/src/runtime/native_backend.cpp:705`：`CommitConfig` 对 `.aquascope/config.cnf` 的单文件原子替换；位于 `control_` 临界区和后端配置组租约内，不参与多文档规则事务。

其余为 `materialize.cpp`、`capture_session.cpp`、`editor.cpp`、`native_backend.cpp`、`cert_authority.cpp` 的行号漂移。当前评估：无需因此修改 `write_coordinator.cpp`；若未来允许跨进程设置写入或 CA 导出与恢复并发，应重新评估 epoch/锁协调。新增 3 个隔离测试覆盖一致、篡改、缺失；完整 `STORAGE.contract` 同时覆盖真实仓库新鲜度。

## 契约哈希换行归一化（2026-12-14，R10）

`tool/contract_extract.py` 原先对工作区文件直接 `sha256(read_bytes())`，而检出换行随平台变化（Windows CRLF、Linux LF）。同一份源码在两个平台算出不同哈希：在一个平台生成的 5 个契约文件（`ui-methods`、`feature-actions`、`tool-operations`、`errors`、`mcp-surface`）会让另一个平台的 `--check` 全部报 stale。R10 已实际发生一次（并入其他分支后需本地重生成）。

现改为哈希前把 `\r\n` 归一化为 `\n`：换行不同、内容相同则哈希一致，只有真实编辑才改变哈希。R10 一次性重生成 5 个文件的 35 个 `sha256` 值，`count`、行号和条目均未变化。`storage_inventory.py` 与 `deps_inventory.py` 不按字节哈希，它们用 `read_text()`（通用换行）比较生成内容与源码行号、用文本匹配校验 pin，因此本身与换行无关；两者已各有 CRLF 工作区用例守护。

回归用例（CTest 内）：

- `CONTRACT.native`：`test_source_stamp_is_identical_for_crlf_and_lf` 证明同一内容 CRLF/LF 哈希相同且原始字节不同；`test_check_passes_in_a_crlf_workspace` 在全部转成 CRLF 的临时工作区运行 `--check` 必须退出 0。
- `STORAGE.contract`：`test_check_passes_in_a_crlf_workspace` 用 CRLF 化的 `contracts/` + `native-backend/src` + ArkTS backend 树运行 `--check`。
- `NATIVE.dependencies`：`test_dependency_pins_survive_crlf_provenance_records` 用 CRLF 的记录文件运行 `deps_inventory.check()`。

## hvigor 临时文件占用：环境失败与代码失败分开（2026-12-14，R10）

`SignHap` 阶段会创建并删除 `ohos/entry/build/default/intermediates/.../temp/signConfigCheckJson.json`。同一台机器上还有 IDE、其他 agent 会话或残留 hvigor 进程持有该文件时，构建以 `Failed to delete the file: ...\temp\signConfigCheckJson.json` 失败，重跑即通过：这是环境占用，不是代码缺陷，但原先与真实编译失败在结论上无法区分。

`tool/build_ohos_native.ps1` 现在：

1. 每次 `FullHap` 构建前清理 `ohos/entry/build/default/intermediates/**/temp`（只删临时目录，保留增量构建产物）。
2. 失败输出匹配 `Failed to delete the file` 时保留首次日志到 `build/logs/hvigor-attempt1.log`，清理临时目录后**只重试一次**；重试成功给出 `HVIGOR_ENVIRONMENT_RETRY` 警告并说明首次失败属环境占用。
3. 重试后仍为同一错误时抛出 `HVIGOR_ENVIRONMENT_BLOCKED`，附第二次日志 `build/logs/hvigor-attempt2.log`，结论写明“环境占用，非代码失败”，并提示若日志中同时存在编译诊断则按代码失败处理。
4. 不匹配该错误串的失败不重试，直接 `HAP build failed with exit code N`，保持代码失败的原语义。

本地验证（Linux + PowerShell 7.4.6，用假 hvigor 复现三种场景）：锁一次→清理后重试成功并保留首次日志；锁持续→`HVIGOR_ENVIRONMENT_BLOCKED` 且两次日志都在；纯编译错误→不重试、直接代码失败结论。**该验证只覆盖脚本分支逻辑，Windows PowerShell 5.1 + 真实 hvigor 下的 `SignHap` 复现仍需在 runner 上执行。**
