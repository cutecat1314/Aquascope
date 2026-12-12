# 自托管 Windows 门禁工作流

`publish-unsigned.yml` 保持不变。新增 [`.github/workflows/native-gate.yml`](../.github/workflows/native-gate.yml) 在自托管 Windows runner 上复现完整门禁，因为编译基线 `targetSdkVersion: 26.0.1`、`runtimeOS: HarmonyOS` 依赖本机 DevEco SDK 与 MSYS2 工具链，公开托管镜像没有对应 SDK。

**版本模型：API 26 是编译、目标和验收基线；API 20–25 是向下兼容范围，最低为 API 20 / `60000020`；API 27+ 是向上适配范围，必须使用对应 SDK 与设备单独验证，不因“高于 26”自动视为兼容。** 不再开展 API 12–19 下探。截至 2026-12-12，公开版本清单列出 20=`6.0.0`、21=`6.0.1`、22=`6.0.2`、23=`6.1.0`、24=`6.1.1`；API 25 未列出，不得猜测映射。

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
$env:DEVECO_SDK_HOME = 'D:\Appdata\DevEco Studio\sdk' # 按实际路径
python --version                    # 必须 3.12.x
node --version
python tool/sdk_version_check.py --sdk-root $env:DEVECO_SDK_HOME
# 期望：apiVersion=26 platformVersion=26.0.1 version=26.0.1.120 releaseType=Beta1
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

记录：run URL、run id、commit SHA、runner 名/标签、SDK 行、CTest/Node 计数、Debug/Release HAP 哈希、artifact `native-gate-evidence` 下载后的 SHA-256。artifact 中 `gate.log` 必须退出 0，`audit.log` 仍为 `blocking=0, contract_mismatch=0, integration_errors=0, unverified=11, stable_error=53, runtime_error=46`；`hap-sha256.txt` 必须含 `SDK: apiVersion=26 ...` 与 `API: min=60000020 target=260001026 compile=26.0.1.120 release=Beta1`；公开模板同时固定 `compatibleSdkVersion=6.0.0(20)` 与 `targetSdkVersion=26.0.1`。完整门禁还必须包含 `build_sdk_compat.ps1 -Api 20` 的 `warnings=0` 证据，兼容包也必须保持目标 `260001026`。这些结果不等同于已验证 API 20–25 设备；API 27+ 尚无适配结论。与本机哈希比较时只比较**同一源码提交、同一配置**；时间戳/签名不同则记录差异，不要求字节相同。

### D. 失败语义演练（需同仓库非主分支/PR，不得用 fork）

1. 从通过的提交建 `ci-failure-drill/<timestamp>`，只临时改坏一个确定性断言（例如把已有测试的期望值改错），推送并确认 Native gate 非零退出。
2. 确认 `Collect evidence` 仍执行、artifact 可下载、Step summary 标红；`continue-on-error` 只允许出现在证据步骤。
3. 记录失败 run URL、失败测试名、artifact 哈希；随后 revert/删除临时分支。不得把失败提交合入 `master`。
4. 分支保护是否要求 `Native gate` 单独记录；未启用时不得声称“门禁阻塞合并”。

**回滚**：注销 runner、移除仓库 Variable、恢复上一版 `native-gate.yml` 均可；不影响 `publish-unsigned.yml`。当前阻塞项：已注册 runner、推送授权、两次真实 run URL。

## 已知边界

- 设备/VPN 验收不在本工作流内；`unverified` 不会因为 CI 变绿而减少。
- runner 的 `ohos/build-profile.json5` 若缺失，Hvigor 无法完成 Debug/Release 包检查；这属于环境前置，不是工作流放宽。
- 性能阶段仍只采集主机数据；设备性能必须在设备验收中单独测量。
