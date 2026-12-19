# API 兼容性分析（API 20–26）

本文回答一个问题：**当前源码在 API 20（HarmonyOS 6.0.0，`minAPIVersion=60000020`）到 API 26 之间，哪些地方真正依赖了高于下限的系统 API，这些依赖是否安全。**

结论分三层：静态声明层（`@since`）、构建层（低 `compatibleSdkVersion` 编译）、运行层（源码守卫）。三者不能互相替代——构建通过不等于运行时可用，静态无告警也不等于没有高版本调用（见第 5 节）。

## 1. 结论摘要

1. **85 个 `.ets` 文件、51 个具名导入 + 7 个命名空间导入中，只有 4 处引用高于 API 20 的 API，且全部有守卫或结构性约束**，没有发现未守卫的高版本调用。
2. 4 处全部集中在 VPN 相关代码：`vpnExtension.createVpnObserver`（`@since 26.0.0`）、`VpnObserver.onAuthorizationResult` / `offAuthorizationResult`（`26.0.0`）、`VpnConnection.protectProcessNet`（`@since 22`）。
3. **API 20–24 五个级别的兼容包在本次源码上全部重新构建成功**：`warnings=0`、`minAPIVersion` 依次为 `60000020/60001021/60002022/60100023/60101024`、`targetAPIVersion` 保持 `260000026`、原生库 4 个。
4. ArkTS 编译器的高版本告警是有效的（API 12 构建实测能报出 `since 13/14`），但它**看不见**动态 `import()` 和"先 cast 成本地 interface 再调用"这两种写法，而这正是本项目 4 处高版本 API 的写法。
5. 原生侧 N-API 只用到 NAPI 1–3 的函数（API 9 起可用），但 NDK sysroot 是 API 26 的，**旧系统上的 libc/libc++ 符号可用性仍未证明**；HMS kit（ScanKit/ShareKit）的可用性取决于 HMS Core，不等价于 API 级别。

## 2. 判定口径

| 项 | 值 | 依据 |
| --- | --- | --- |
| 编译/目标基线 | API 26 / `26.0.0.105`（Release） | `tool/sdk_version_check.py` 读取 `ets/oh-uni-package.json`，exit 0 |
| 最低兼容 | API 20 / `60000020`（HarmonyOS 6.0.0） | 签名包与兼容包的 `module.json` |
| 向下范围 | API 20–25；API 25 无官方版本映射，不做猜测 | `tool/build_sdk_compat.ps1` |
| 向上范围 | API 27+ 需独立 SDK 与设备验证，不从"高于 26"推导兼容 | `AGENTS.md` 版本策略 |
| 兼容包性质 | 用 API 26 编译器降低 `compatibleSdkVersion` 构建，**不是**用旧 SDK 编译 | 脚本头部说明 |

## 3. 方法与工具

新增 `tool/api_compat_scan.py`（只读，不改源码）：

```bash
python tool/api_compat_scan.py --sdk-root "$DEVECO_SDK_HOME" --min-api 20
python tool/api_compat_scan.py --sdk-root "$DEVECO_SDK_HOME" --min-api 20 --json > build/api-compat-scan.json
```

它做三件事：

1. 索引 SDK `.d.ts` 的 `@since`（`openharmony/ets` 与 `hms/ets` 下的 `api/`、`component/`、`arkts/`），按"顶层声明"和"容器成员"两级记录。
2. 解析源码导入：`@kit.*` 通过 kit 文件里的 `export {...} from` / `import {...} from` / 默认导入三种写法还原到真实模块；同时支持动态 `import('@ohos.x')`。
3. 三类匹配：具名导入符号本身的 `@since`、命名空间成员调用（`ns.member(`）、ArkUI 全局枚举（`Enum.MEMBER`，要求枚举名与成员所属容器一致，避免同名误报）。

判定为 `GUARDED` 需在同一文件出现 `typeof X.member === 'function'`、`typeof ... !== 'undefined'` 或 `canIUse(...)`；成员由同文件 `interface` 声明时标为 `STRUCT`（结构化调用，只能由受守卫的工厂产出）。

有 `UNGUARDED` 发现时退出码为 1，其余情况退出 0，可直接用于门禁。这是**静态启发式**：属性访问（`obj.prop`）按接收者类型归属，名字级扫描无法可靠判定，故只对"唯一成员名 + 调用形式"给出候选，其余留给人工复核。

## 4. 结果一：静态扫描

```
scanned 85 .ets files against API 20
resolved 43/51 named and 7/7 namespace imports
```

未解析的 4 个符号是 `UIAbility`(9)、`wantAgent`(9)、`fileIo`(9)、`VpnExtensionAbility`(11)——均为基类/基础命名空间，`@since` 远低于下限，覆盖缺口不会隐藏高版本依赖。

高于 API 20 的引用共 4 处：

| 位置 | API | `@since` | 判定 | 说明 |
| --- | --- | --- | --- | --- |
| `vpn/VpnAuthorization.ets:120` | `exports.createVpnObserver()` | 26.0.0 | GUARDED | 动态 `import('@ohos.net.vpnExtension')` + `typeof ... === 'function'`，不可用返回 `null` 走旧超时路径 |
| `vpn/VpnAuthorization.ets:65` | `observer.onAuthorizationResult` | 26.0.0 | STRUCT | 观察者由上面的工厂产出，本地 `interface` 声明，取不到就不会有实例 |
| `vpn/VpnAuthorization.ets:76` | `observer.offAuthorizationResult` | 26.0.0 | STRUCT | 同上 |
| `vpn/VpnTunnel.ets:144` | `protectedConnection.protectProcessNet()` | 22 | GUARDED | `typeof ... !== 'function'` 直接返回；API 20/21 回退到包名过滤自环保护 |

变异验证：把 `VpnTunnel.ets` 中 `typeof protectedConnection.protectProcessNet !== 'function'` 的守卫删掉后，扫描对同一行报 `UNGUARDED` 并返回退出码 1；恢复后回到 `GUARDED` 与 0。说明判定不是恒真。

其余被广泛使用的 API 均在下限内，抽查：`certManager.getCertificateStorePath` 18、`ButtonType.Circle` 7、`LengthMetrics` 12、`OpenMode.READ_WRITE` 9、`ApplicationContext.setFontSizeScale`（`EntryAbility.ets:79`）。API 26 专属的 `LazyForEachMemOptStrategy` / `memoryOptimizationStrategy` 已从列表页移除，当前源码不再出现。

## 5. 结果二：编译器告警的盲区

`tool/build_sdk_compat.ps1` 把 `The 'X' API is supported since SDK version Y.` 视为失败。该检查确实有效——`build/sdk-compat/api12-20261212-052955.log` 在 API 12 下报出了 `since 13`（2 处）、`since 14`（1 处）和 `since 5.1.0`（1 处）。

但 API 20 下为 0 条，而静态扫描找到 4 处 `@since > 20` 的调用。原因是这 4 处都绕开了编译期类型检查：

- `createVpnObserver` 走 `await import('@ohos.net.vpnExtension')`，模块对象先落到本地 `VpnAuthorizationModule` 接口，编译器看到的只是自定义可选属性。
- `onAuthorizationResult` / `offAuthorizationResult` 的接收者类型是本地 `VpnAuthorizationObserver`。
- `protectProcessNet` 通过 `conn as ProcessProtectedVpnConnection` 转换后调用。

**所以"`warnings=0`"只能证明"没有静态可见的高版本 API"，不能单独作为兼容性结论**；两者要一起看。这也是保留 `tool/api_compat_scan.py` 的原因。

## 6. 结果三：兼容构建（本次源码，2026-12-13 17:04，Release SDK）

| API | compatibleSdkVersion | minAPIVersion | targetAPIVersion | 高版本告警 | 原生库 | HAP 大小 | HAP SHA-256（前 16 位） |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 20 | `6.0.0(20)` | 60000020 | 260000026 | 0 | 4 | 15,165,520 | `d55395a6fcc1c625` |
| 21 | `6.0.1(21)` | 60001021 | 260000026 | 0 | 4 | 15,165,520 | `f503c73793421780` |
| 22 | `6.0.2(22)` | 60002022 | 260000026 | 0 | 4 | 15,165,520 | `bc6b15c473ed768d` |
| 23 | `6.1.0(23)` | 60100023 | 260000026 | 0 | 4 | 15,165,520 | `757350acda768afb` |
| 24 | `6.1.1(24)` | 60101024 | 260000026 | 0 | 4 | 15,186,740 | `a6a0ad650921694f` |

证据：`build/sdk-compat/artifacts/api{20..24}-20261213-17*.json` 与同名 `.log`，HAP 在 `build/sdk-compat/artifacts/`。API 24 包体多出约 21 KB，仅记录现象，未定位到具体差异来源。

API 25 无官方 `6.x(25)` 映射，未构建；API 12/18 属于已废弃的下探范围，不作为产品结论。

## 7. 原生侧

- N-API 只用到 11 个函数：`napi_module_register`、`napi_define_properties`、`napi_create_async_work`、`napi_queue_async_work`、`napi_delete_async_work`、`napi_add_env_cleanup_hook`、`napi_get_cb_info`、`napi_get_value_string_utf8`、`napi_create_string_utf8`、`napi_create_promise`、`napi_resolve_deferred`。按 N-API 版本表均属 NAPI 1–3（API 9 起可用），没有 NAPI 6+ 的接口，`napi_set_instance_data`、`napi_create_ark_runtime` 之类也未使用。
- 链接 `libace_napi.z.so` + 自建 `fastdev_quickjs_runtime` / `aquascope_zstd` / `aquascope_core`，HAP 内 `libs/` 4 个条目。
- **未证明的部分**：NDK 使用 SDK 自带的 API 26 sysroot，`.so` 的未定义符号可能引用旧系统没有的 libc/libc++ 符号。要证明需要 API 20 的 sysroot 重新链接并比对 `readelf --dyn-syms`，本机只有一套 NDK，未做。

## 8. HMS kit

`@kit.ScanKit`（`scanBarcode`/`scanCore`/`detectBarcode`）与 `@kit.ShareKit`（`systemShare`）来自 `sdk/default/hms`，不是 OpenHarmony 标准 kit：

- 其 `@since` 采用"HMS 版本(API)"写法，实测 `scanBarcode.startScanForResult` 与 `systemShare.ShareController` 均为 `4.1.0(11)`，API 部分低于 20，满足下限；
- 但运行时依赖 HMS Core，`compatibleSdkVersion=20` 的构建成功**不代表**无 HMS 的设备上扫码/分享可用。代码里对应路径已有失败分支（`OhosServices.ets`），实际表现需设备验证。
- 编译期的多设备（syscap）警告按 SDK 自带 `@syscap` 标签用 `canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')` / `canIUse('SystemCapability.Collaboration.SystemShare')` 守卫（2026-12-18 起）；缺能力时同样抛 `scan_unavailable` / `share_unavailable`。

## 9. 已知行为差异（不是编译期能发现的）

| 差异 | 本项目影响 | 处置 |
| --- | --- | --- |
| API 20/21 无 `protectProcessNet` | 扩展自身中继流量可能进隧道造成回环 | `typeof` 守卫 + 包名过滤兜底 |
| API 26 空列表 `onScrollIndex` 报 `-1` | 无影响：全项目未注册 `onScrollIndex`，空态按 `rowCount` 渲染 | 不需要适配 |
| API 26 移除 `LazyForEach` 第三参数旧写法 | 已移除 `memoryOptimizationStrategy` | 保持通用 `LazyForEach` + 稳定 key |
| `window.SplitRatioPreference`(26.0.0)、`getMainWindowSnapshot`(21，需系统级权限) | 未使用 | 不引入 |
| `appMemoryOptimizer` 仅支持 `.so/.hap/.hsp` | 未使用 | 不引入 |

## 10. 未覆盖与未验证

- **API 20–25 真机运行**：本机只有 API 26 设备（`5MT0226331013880`，HarmonyOS 7.0.0.130），兼容包未安装运行，`unverified` 仍为 11 项。
- 扫描是名字级的：接口属性访问、`this.xxx` 派生属性、第三方 `oh_modules` 未纳入；`oh-package.json5` 无外部依赖，风险主要在前者。
- 未做 API 27+ 前向适配评估。
- 未验证 HMS Core 缺失场景下的扫码/分享降级体验。

## 11. 复现

```powershell
# 1. 版本基线
python tool/sdk_version_check.py --sdk-root $env:DEVECO_SDK_HOME

# 2. 静态扫描（出现 UNGUARDED 时退出码 1）
python tool/api_compat_scan.py --sdk-root $env:DEVECO_SDK_HOME --min-api 20

# 3. 逐级兼容构建（每个约 20–40 秒）
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 20
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 21
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 22
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 23
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 24
```

判据：第 2 步只允许出现 `GUARDED` / `STRUCT`（出现 `UNGUARDED` 必须修）；第 3 步必须 `warnings=0` 且 `targetAPIVersion` 保持 `260000026`。

本文只覆盖"API 版本"这一个维度。机型形态、ABI、签名与系统能力见 [安装与运行覆盖](ohos-install-coverage.md)。

本机只有 Windows PowerShell 5.1（无 `pwsh`），且默认执行策略禁止运行脚本；此时把上面的 `pwsh -NoProfile -ExecutionPolicy Bypass -File` 换成 `powershell -NoProfile -ExecutionPolicy Bypass -File`，或先在当前会话执行 `Set-ExecutionPolicy -Scope Process Bypass`（只影响本进程）。

## 12. API 26 适配（2026-12-14）

本轮只做静态可验证部分：无 DevEco SDK、无 `pwsh`、无设备，**HAP 构建、Hvigor 模型生效与真机行为均未验证**（见 12.5）。

### 12.1 版本声明一致性

| 文件 | 字段 | 值 | 说明 |
| --- | --- | --- | --- |
| `ohos/build-profile.example.json5` | `compatibleSdkVersion` / `targetSdkVersion` / `compileSdkVersion` | `6.0.0(20)` / `26.0.0` / `26.0.0` | 本轮补显式 `compileSdkVersion` |
| `test/native_probe/ohos/build-profile.json5` | 同上 | 同上 | 探针与公开模板保持同值 |
| `tool/build_sdk_compat.ps1` | 生成产品的 `targetSdkVersion` / `compileSdkVersion` | `26.0.0` / `26.0.0` | 兼容包只降 `compatibleSdkVersion` |
| `tool/sdk_version_check.py` | `EXPECTED` | `26` / `26.0.0` / `26.0.0.105` / `Release` | 门禁与模板对齐，未改 |
| `ohos/AppScope/app.json5` | 无 API 字段 | `1.0.1` / `1000001` | 应用版本，未改 |
| `ohos/oh-package.json5`、`ohos/hvigor/hvigor-config.json5` | `modelVersion` | `26.0.0`（原 `5.1.0`） | 两处必须同值 |
| `test/native_probe/ohos/` 同名两文件 | `modelVersion` | `26.0.0`（原 `5.1.0`） | 与主工程一致 |

依据：`module.json` 的 `minAPIVersion` / `targetAPIVersion` / `compileSdkVersion` 分别来自这三个字段，官方要求 `compatible ≤ target ≤ compile`。API 26.0.0 起三字段统一为字符串语义化版本；低于 26 的 `compatibleSdkVersion` 仍用 `6.x.y(N)`。`compileSdkVersion` 对 HarmonyOS 工程本可省略（默认用 DevEco 内置 SDK），显式写 `26.0.0` 是为了把“编译基线 = 26.0.0”变成可断言事实，而不是依赖构建机安装了什么。

### 12.2 已废弃接口

- 逐个核对了本工程实际使用的 Kit 在 26.0.0 Release 的 API 差异清单（Ability Kit、ArkUI、Background Tasks Kit、Basic Services Kit、Network Kit、ArkData）：只看到新增 API、错误码、权限标注与起始版本修正，**没有 `废弃API` 行**；本轮没有需要替换的废弃接口。
- 源码中不存在 API 12–20 期间常见的废弃写法：`@ohos.router`、`promptAction.showToast` 全局函数、`getContext(this)`、全局 `animateTo`、`startAbilityForResult`、`featureAbility`、`mediaquery` 均为 0 处。
- 直接 `@ohos.*` 导入（`pasteboard`、`file.fs`、`buffer`、`security.certManager`）不是废弃接口，只是未改为 Kit 聚合导入；本轮不改，避免与 API 26 无关的 churn。
- Agent Framework Kit 在 26.0.0 删除了 `AgentOperation` 与 `RequestContext.getClientSessionId()`；本工程未接入该 Kit，新增门禁防止后续误引入。
- `startWindowIcon` / `startWindowBackground` 仍有效；API 19 起可选的 `startWindow` profile 会覆盖它们，本工程未使用增强启动页，不需要改。

### 12.3 行为与权限模型变化

| 26.0.0 变更 | 生效规则 | 本工程影响与处置 |
| --- | --- | --- |
| `List.onScrollVisibleContentChange` 空列表上报 `index = -1` | `targetSdkVersion ≥ 26.0.0` | 全工程未注册该事件；新增静态门禁禁止无处理地引入 |
| `Image.autoResize` 在解码像素 > 5000 万时默认 `true` | 全部（起始 API 7） | 媒体预览 `NativeAdvancedPage` 的 `Image` 保留默认，按显示区域降采样，避免大图内存峰值；预览不要求原始像素 |
| 沙箱 `/storage/Users/currentUser/appdata` 下无权限目录的 `stat`/`access` 由成功改为失败 | `targetSdkVersion ≥ 26.0.0` | 存储根是 `filesDir`（`el2/base/files`）；`OhosDocuments.exists()` 已把异常当“不存在”，选择器文件用 fd 读取，不受影响 |
| 沉浸光感仅在 Navigation/NavDestination 标题栏或底部 TabBar 生效 | 26.0.0 新接口 | 已通过 module metadata 整体禁用，并保留 `check_material_policy.py` 红线 |
| 默认浏览器需 `ohos.permission.DEFAULT_WEB_BROWSER` | 全部，下一正式版本生效 | 本应用不是浏览器：EntryAbility 只有 home skill，`querySchemes` 只用于能力查询，因此不申请该受限权限 |
| ArkWeb Cookie 目录迁移、媒体库 `READ_IMAGEVIDEO` 范围、`GET_NETWORK_STATS` 权限标注 | 各自规则 | 未使用 ArkWeb、未申请媒体/网络统计权限，不涉及 |
| ArkTS/JSVM 132→144、`ConvertXML` 文本节点修复、`WithTheme`/`NodeAdapter`/`EmbeddedComponent`/`LayoutPolicy` 行为变更 | 各自规则 | 源码均未使用，不涉及 |

`Image` 之外没有其他受影响的 ArkUI 组件；`backgroundTaskManager.startBackgroundRunning`、`wantAgent`、VPN 扩展与 `createVpnObserver` 在 26.0.0 均未废弃，保留原有 `typeof` 守卫（API 20–25 回退路径不变）。

### 12.4 Hvigor / 编译配置

1. **`compileSdkVersion` 显式化**：公开模板、native 探针与兼容构建脚本统一写 `26.0.0`。官方文档说明 HarmonyOS 工程可省略该字段、写了必须等于 DevEco 配套 SDK；本仓库门禁本来就把 SDK 固定为 `26.0.0.105 / Release`，因此显式值不增加新的兼容约束，只是把“compatible ≤ target ≤ compile”变成可检查项。
2. **`modelVersion` 5.1.0 → 26.0.0**：hvigor 文档规定该值默认取 DevEco 配套版本，允许范围是 `5.0.0` 到配套版本；`5.1.0` 合法但停留在旧工程模型。本仓库基线为 DevEco Studio 26.0.0 Release，故四处统一为 `26.0.0`。**这一项必须在有 hvigor 的环境复核**：若提示大于配套 `modelVersion`，说明 IDE 配套值不是 `26.0.0`，应回退为 IDE 提示值并同步四处。
3. 兼容构建脚本生成的产品同步写 `compileSdkVersion`，避免 API 20–24 的隔离工程悄悄使用另一套编译基线；其 `targetAPIVersion=260000026` 校验保持不变。

### 12.5 未验证项

- 无 DevEco SDK / `pwsh`：**未构建 Debug/Release HAP，未跑 CTest/Node 全量门禁，未生成 API 20–24 兼容包**。本轮 Node 测试仅 13/42 可运行，其余 29 个分别因缺 `DEVECO_SDK_HOME`、缺 `ohos/local.properties`、缺宿主原生构建产物而失败，属环境限制。
- `modelVersion = 26.0.0` 是否被 DevEco 26.0.0 的 hvigor 接受、是否改变构建行为：未验证。
- API 26 真机行为（空列表索引、`Image` 降采样、`stat/access` 权限、VPN 授权观察者）：未验证；本机无设备。
- `tool/api_compat_scan.py` 依赖 SDK `.d.ts`，本轮未运行；`tool/check_native_only.py` 需要 DevEco 生成的 `ohos/oh-package-lock.json5`，本沙箱缺失。
- 本 Linux 检出中 `python tool/contract_extract.py --check` 报 5 个契约 stale：冻结文件的 SHA-256 是按 CRLF 检出计算的，而本沙箱是 LF。用 CRLF 复算 `ui-methods.json` 的源文件 4/5 与冻结值一致，`surface.cpp` 因原文件可能是混合换行无法复现。**未修改契约文件**；在 Windows 检出上应复跑 `--check` 复核。
- API 27+ 前向适配不在本轮范围。

### 12.6 新增静态门禁

```powershell
python tool/api26_adaptation_check.py --self-test
python tool/api26_adaptation_check.py
```

只读检查：三字段与大小关系、SDK 门禁常量、四处 `modelVersion`、入口模块权限与 material metadata、`app.json5` 版本字段，源码中 `onScrollVisibleContentChange` / `AgentOperation` / `getClientSessionId` 的出现（material 关键词由 `check_material_policy.py` 单独负责），8 个能力探测点与 5 个能力缺失提示是否仍然存在，以及第 13 节矩阵的 12 个功能行是否齐全。已接入 `tool/ci_native.ps1` 的 `api26-config` 阶段（自检 + 真实扫描），自检从 5 例扩展到 9 例（新增能力探测被删、错误映射被删、单一语言提示被删、矩阵行被删）。

## 13. 功能 × API 版本矩阵（API 20–26）

矩阵依据：第 4 节的 SDK `@since` 扫描结果、各功能入口的源码调用点、以及 26.0.0 Release 的行为变更清单。图例：**可用** = 在下限内完整工作；**降级** = 功能仍可用但能力/精度低于 API 26；**不可用** = 已主动禁用或系统不提供。`HMS` 表示版本由 HMS Core 决定，不能用 API 级别推断。

| 功能 | 依赖的系统能力与调用点 | 最低 API | API 20–25 | API 26 | 缺能力时的行为 |
| --- | --- | --- | --- | --- | --- |
| 抓包（VPN 隧道） | `VpnExtensionAbility`、`vpnExtension.startVpnExtensionAbility`、`KEEP_BACKGROUND_RUNNING`、N-API | 11 | 可用 | 可用 | 扩展不可用：`vpn_extension_unavailable` 提示，不再等 30 秒 |
| 抓包（VPN 授权结果） | `createVpnObserver`、`onAuthorizationResult` / `offAuthorizationResult` | 26.0.0 | **降级**：系统 VPN 弹窗 + 状态轮询，30 秒超时提示 `vpn_start_timeout` | 可用：精确授权结果，拒绝走 `vpn_authorization_denied` | 已用 `typeof` 守卫，工厂缺失返回 `null` 走旧路径 |
| 请求详情 | ArkUI `List`/`Text`/`Image`（7）、`pasteboard`（6/7）、分享（可选） | ≤20 | 可用 | 可用 | 分享不可用：`share_unavailable` |
| 流量规则 | ArkUI 表单、原生规则引擎、文件选择器（9） | ≤20 | 可用 | 可用 | 文件选择失败沿用 `picker_*` 文案 |
| 工具箱：二维码生成 | ArkUI `Canvas`（8）+ 原生编码 | ≤20 | 可用 | 可用 | — |
| 工具箱：扫码 | HMS ScanKit `startScanForResult`（4.0.0(10)）/ `detectBarcode.decode`（4.1.0(11)），syscap `SystemCapability.Multimedia.Scan.ScanBarcode`（`canIUse` 守卫） | HMS 10 / 11 | 视 HMS Core：可用 / 不可用 | 同左 | `scan_unavailable` 提示，引导手动输入 |
| 工具箱：系统分享 | HMS ShareKit `ShareController` / `SharedData`（4.1.0(11)），syscap `SystemCapability.Collaboration.SystemShare`（`canIUse` 守卫） | HMS 11 | 视 HMS Core：可用 / 不可用 | 同左 | `share_unavailable` 提示，引导复制或导出 |
| 工具箱：打开链接 | `bundleManager.canOpenLink`（12）+ `startAbility`（9） | 12 | 可用 | 可用 | 无匹配应用：入口置灰（`canLaunchUrl=false`） |
| 证书 | `certManager.getCertificateStorePath`（18）、picker（9）、`fileIo`（9） | 18 | 可用（18 < 20） | 可用 | 取不到系统 CA 路径：传空目录，回退 OpenSSL 默认信任路径，应用不因此初始化失败 |
| 历史 | `fileIo`（9）、picker（9）、可选分享 | ≤20 | 可用 | 可用 | 分享不可用同上 |
| 回放 / 编辑器 | 原生编辑器 + picker（9） | ≤20 | 可用 | 可用 | — |
| MCP | 原生 TCP 服务 + `backgroundTaskManager`（9）+ `wantAgent`（9） | 9 | 可用 | 可用 | 后台任务不可用：`background_unavailable`；MCP 路径记录状态并在下次刷新重试 |
| WebSocket | 原生 TLS/HTTP2（OpenSSL），无额外 ArkTS 系统 API | N-API 9 | 可用 | 可用 | 握手失败沿用 `tls_*` 文案 |
| 脚本 | QuickJS 原生运行时（工作线程在原生侧） | 9 | 可用 | 可用 | 超时/错误沿用 `javascript_*` 文案 |
| 后台任务 | `startBackgroundRunning(DATA_TRANSFER)`（9）、`on('continuousTaskCancel')`（15）、`KEEP_BACKGROUND_RUNNING` | 15 | 可用 | 可用 | 启动接口缺失：`background_unavailable`；取消监听注册失败：停任务并清理 |
| VPN 自环保护 | `VpnConnection.protectProcessNet`（22） | 22 | **降级**：包名过滤 | 可用 | 已用 `typeof` 守卫，直接跳过 |
| 沉浸光感 | ArkUI material（26） | 26 | **不可用**（已禁用） | 禁用 | module metadata + `check_material_policy.py` 双重约束 |
| 空列表索引语义 | `List.onScrollVisibleContentChange`（26） | 26 | 旧语义（保留原 start/end） | 空列表上报 `-1` | 未使用；门禁禁止无处理地引入 |

补充说明：

1. **降级不是失败**：VPN 授权观察者与 `protectProcessNet` 在 API 20–25 上都有等价路径（系统弹窗 + 状态轮询、包名过滤），不会弹出错误，也不会崩溃。
2. **不可用必须有文案**：HMS 扫码/分享、VPN 扩展、后台任务、授权超时 5 类能力缺失都会抛带稳定 code 的 `Error`，由 `NativeUiErrors` 映射到 base/zh_CN/en_US 三套文案；未知错误仍回退原文，避免丢失诊断信息。
3. **能力检测的两种写法**：成员级差异（新版本增加的成员）仍用 `typeof X.member === 'function'` / `!== 'function'`；SDK 在 `@syscap` 标签里给出了明确 SystemCapability 的 API（扫码 `SystemCapability.Multimedia.Scan.ScanBarcode`、分享 `SystemCapability.Collaboration.SystemShare`、加密 `...CryptoFramework.Rand` / `.MessageDigest`）改用 `canIUse('<syscap>')` 守卫。`canIUse` 的字符串必须与 SDK 标签逐字一致，猜错会把可用功能判成不可用；`tool/api_compat_scan.py` 把 `typeof` 与 `canIUse` 都识别为 `GUARDED`。加密 API 的 `@syscap` 带 `[since …]` 版本区间，编译器无法把 `canIUse` 字面量与带后缀的标签匹配（CI 2026-12-18 实测），所以两处加密调用另加 SDK 的 `@SuppressWarnings({ rules: [SuppressWarningsType.SYSCAP, SuppressWarningsType.COMPATIBILITY] })` 注解，并在注释里写明 `compatibleSdkVersion=20` 高于这些 syscap 的起始版本、守卫仍然保留。
4. **HMS 与 API 级别不等价**：扫码/分享依赖 HMS Core，`minAPIVersion` 达标不代表可用；反之 HMS Core 存在时 API 20 也可用。此项只能靠运行时探测与文案兜底。

未验证：上述矩阵在 API 20–24 真机/模拟器上的实际表现（尤其 VPN 弹窗、后台任务保活、HMS 缺失场景）本沙箱无法验证；兼容构建结果见第 6 节，属于编译层证据，不等价于运行层。
