# A3 包体实测与 `libaquascope_core` 符号/页面依赖清单（2026-12-21）

本文档基于 `master`（`d882205` 及后续 P1–P3 收口）的真实 Release HAP 构建产物与全仓 ArkTS 静态扫描，用于为 A3 深度收敛与包体目标重定提供决策依据。

## 一、Release HAP 压缩后体积拆解（实测）

开启 `compressNativeLibs: true` 后，当前正式签名包体积（已低于 ROADMAP A3 的 `≤ 60 MB` 目标）：

- **Release HAP**：`41,260,602 B`（**39.35 MiB / 41.26 MB**）
- **Debug HAP**：`44,599,463 B`（**42.53 MiB / 44.60 MB**）

`libs/arm64-v8a/` 逐库体积对比（Release HAP）：

| 原生库 | 未压缩（B） | 压缩后（B） | 占 Release HAP 比例 | 归属 |
| --- | ---: | ---: | ---: | --- |
| `libmihomo.so` | 64,301,344 | 23,975,882 | 58.1% | mihomo 内核（Go） |
| `libmihomo_mitm.so` | 15,842,144 | 6,152,347 | 14.9% | MITM 代理（Go） |
| `libmihomo_script.so` | 13,661,536 | 5,188,113 | 12.6% | 脚本引擎（Go） |
| `libaquascope_core.so` | 5,957,224 | 2,665,494 | 6.5% | 旧 C++ 核心与工具库 |
| `libc++_shared.so` | 1,262,504 | 445,030 | 1.1% | C++ 运行时（N-API 桥接共用） |
| `libfastdev_quickjs_runtime.so` | 840,072 | 414,252 | 1.0% | 旧 QuickJS 运行时 |
| `libaquascope_zstd.so` | 535,784 | 230,903 | 0.6% | 旧 zstd 编解码 |
| `libmihomo_napi.so` | 19,256 | 7,561 | <0.1% | mihomo N-API 桥 |
| `libmihomo_mitm_napi.so` | 17,104 | 6,807 | <0.1% | MITM N-API 桥 |
| **原生库合计** | **102,436,968** | **39,086,389** | **94.7%** | — |

### 结论与建议
1. **包体目标已达成**：按压缩后分发包体计，Release HAP 已为 **39.35 MiB**，满足 `≤ 60 MB`；此前文档引用的 `~104 MB` 为 `compressNativeLibs: false` 时的未压缩体积。
2. **裁剪收益评估**：移除整个旧 C++ 栈（`libaquascope_core` + `libfastdev_quickjs_runtime` + `libaquascope_zstd`）仅减少 **3.31 MB**（压缩后，约 8.0%），且会破坏保留的本地工具页/文档编辑能力；当前高收益方向不在强拆旧库，而在按需对 Go 三库做 `-ldflags="-s -w"` / 特性裁剪（如后续需要压到 30 MB 以内）。

## 二、`NativeCore`（`libaquascope_core.so`）ArkTS 调用清单

全仓 ArkTS 中仅 2 个文件直接调用 `NativeCore`（mihomo 数据面零依赖）：

| 调用文件 | 调用方法 | 用途 | 是否可脱离旧代理栈 |
| --- | --- | --- | --- |
| `ohos/entry/src/main/ets/nativeui/NativeUiStore.ets` | `initializeAsync` / `shutdown` / `available` | 异步初始化与生命周期管理 | 需保留至工具/编辑能力迁移完成 |
| `ohos/entry/src/main/ets/nativeui/NativeUiStore.ets` | `getSnapshot` / `getDetail` / `getConfig` / `setCapture` | 启动与前台状态快照、配置读取 | 仅在旧工具/配置页依赖；可逐步收窄为纯配置读 |
| `ohos/entry/src/main/ets/nativeui/NativeUiStore.ets` | `bindPlatform` / `setCommandListener` / `platformState` | 平台命令回调桥接 | 随旧抓包命令路径退役可移除 |
| `ohos/entry/src/main/ets/nativeui/NativeUiStore.ets` | `invokeAsync(method, payload)` | 工具箱（HTTP/QR/编码/格式化等）与规则表单 | 工具与编辑功能核心入口 |
| `ohos/entry/src/main/ets/platform/OhosDocuments.ets` | `invokeAsync('exportHar', ...)` / `invokeAsync('editor', ...)` | HAR 导出任务与规则/配置文档编辑 | 文档与规则持久化入口 |

### 后续演进建议（不破坏冻结契约 23/44/13/8/26/118）
- 短期保持 `libaquascope_core.so` 作为本地工具箱与配置/HAR 引擎，维持 23/44/13/8/26/118 契约与现有工具页可用性。
- 如未来启动 A3 二期彻底剥离旧代理/抓包 C++ 源文件，只需在 `native-backend/CMakeLists.txt` 中拆分 `tools/editor/export` 与旧 `proxy/capture` 源集，并保持上述 2 个 ArkTS 调用面不变。
