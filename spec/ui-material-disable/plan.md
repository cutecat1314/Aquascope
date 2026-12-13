# Implementation Plan: 禁用沉浸式系统材质（API 26 适配 + API 20–25 兼容）

**Input**: Feature specification from `C:\Users\Administrator\Desktop\Aquascope\spec\ui-material-disable\spec.md`

## Summary

通过 entry 模块级 metadata 将 `ohos.arkui.UIMaterial.state` 固定为官方 `MaterialState.DISABLE` 对应的小写 `disable`，全局关闭 API 26 默认开启的 Dialog/Toast/AlphabetIndexer/文本选择菜单沉浸式系统材质；业务代码不引用 `uiMaterial`，不增加任何运行时版本分支。配套新增源码策略扫描并接入 `tool/ci_native.ps1`，在 `docs/ohos-ci-gate.md` 记录三档兼容矩阵、备选方案否决理由与回滚步骤。

本特性是纯配置 + 门禁 + 文档变更，不新增 ArkTS 源文件，不改变 UI 结构、native 契约、存储路径或版本号。

## Technical Context

**Language/Version**: ArkTS/ArkUI；编译与 target 为 API 26 / `26.0.0`（`targetAPIVersion=260000026`），兼容下限为 API 20 / `60000020`，兼容范围 20–25。

**Primary Dependencies**: DevEco API 26 SDK（含 26.0.0 `uiMaterial` 声明）、Hvigor、现有 PowerShell 5.1 构建脚本、Python 3.12 门禁脚本、Node 测试运行器。

**State Management**: 不涉及；沿用现有 ArkUI 状态管理，不新增状态、不迁移 V1/V2。

**Storage**: 不涉及；不新增或修改任何持久化键、路径与序列化格式。

**Testing**: `tool/ci_native.ps1` 完整门禁、`tool/build_sdk_compat.ps1` API 20–24 构建、新增 `tool/check_material_policy.py` 自检与真实源码扫描、现有 Node/Python 回归测试。

**Target Platform**: HarmonyOS 6.0（API 20）至 26.0.0；API 27+ 不在本轮范围。

**Project Type**: 现有 HarmonyOS 手机/平板/2in1 应用（`ohos` 单工程）。

**Performance Goals**: 配置项零运行时开销；策略扫描仅静态读取 `.ets` 文件，不进入应用运行时。

**Constraints**: 禁止业务代码 import `uiMaterial`；禁止 `systemMaterial`；禁止 `canIUse`/`apiAvailable` 版本分支；不添加 `MaterialProbe`；不改变 native 23 方法/42 功能/13 操作/43 MCP 工具/22 存储路径；不读取或输出签名秘密。

**Scale/Scope**: 1 个模块配置条目、8 个确认对话框调用点、1 个 Toast 调用点、文本选择菜单；1 个新增门禁脚本、1 处 CI 接入、1 篇文档章节。

## Project Structure

### Documentation (this feature)

```text
C:\Users\Administrator\Desktop\Aquascope\spec\ui-material-disable\
├── spec.md
├── plan.md
└── tasks.md
```

### Source Code (repository root)

```text
C:\Users\Administrator\Desktop\Aquascope\
├── ohos\entry\src\main\
│   └── module.json5                         # entry 模块级 metadata（唯一配置改动）
├── ohos\entry\src\main\ets\nativeui\        # 仅回归核对，不修改
│   ├── NativeAdvancedPage.ets               # 2 处 showAlertDialog
│   ├── NativeCaptureHome.ets                # 1 处
│   ├── NativeCertificatePage.ets            # 1 处
│   ├── NativeDocumentPage.ets               # 1 处
│   ├── NativeFavoritesPage.ets              # 1 处
│   ├── NativeHistoryPage.ets                # 1 处
│   ├── NativeReplayPage.ets                 # 1 处
│   ├── NativeRulePage.ets                   # 1 处
│   ├── NativeUiStore.ets                    # Toast 调用点
│   └── NativeSystemBars.ets                 # 系统栏取色，仅回归
├── tool\
│   ├── check_material_policy.py             # 新增：源码策略扫描 + 自检
│   └── ci_native.ps1                        # 接入策略扫描阶段
└── docs\
    └── ohos-ci-gate.md                      # 兼容结论、矩阵、备选方案、回滚
```

**Structure Decision**: 沿用现有 HarmonyOS 单工程架构，不引入 MVVM 目录、不重构页面/组件。本特性不新增业务源文件，改动集中在模块配置、门禁脚本与文档，属于配置与治理层变更，因此不适用 Trivial/Light/MVVM 分层选择。

## Complexity Tracking

无宪法性违规，无额外复杂度需要豁免。

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| 无 | — | — |

## Research & Decisions

### Decision 1: 全局 metadata 禁用，而非逐组件关闭

- **Decision**: 在 `ohos/entry/src/main/module.json5` 的 module 级声明 `ohos.arkui.UIMaterial.state`，值取官方 `MaterialState.DISABLE` 对应的小写 `disable`。
- **Rationale**: 官方文档明确该能力自 26.0.0 引入，不支持沉浸式材质的设备“可设置但无效果”；`DISABLE` 语义为所有组件禁止开启，即使主动设置材质参数也不生效；metadata 自 API 9 起为通用 name/value 容器，API 20–25 不解析该 name，渲染路径不变。该方案零运行时分支、零 `uiMaterial` 引用、可一行回滚。
- **Alternatives considered**:
  - 逐组件 `systemMaterial(uiMaterial.Material.empty)`：必须 import 26 才存在的模块，违反 API 20 兼容红线；`showAlertDialog` 不支持该属性，需迁移 8 处到 `openCustomDialog`，并连带改动状态栏取色。
  - 保留 `DEFAULT` 不动：仅对“未设置背景色”的弹层生效，语义随系统版本漂移，无法保证三档一致，不满足可验证性。
  - 数值 `2` 或 `enable`/`default`：偏离官方枚举对应的小写 `disable`，可读性与可审计性差。

### Decision 2: 不添加材质探测

- **Decision**: 不新增 `MaterialProbe`、不调用 `getMaterialInfo`、不输出启动自检日志。
- **Rationale**: 任何 `uiMaterial` 的静态 import 在 API 20 上都是运行时风险；动态 import 也增加分支与失败路径。配置即事实，官方已保证旧系统忽略未知 metadata。
- **Alternatives considered**:
  - 门控骨架但仅返回字符串：无实际收益，仍引入额外文件与维护面。
  - 26 分支调用 `getMaterialInfo`：无法在不 import 的情况下完成类型引用；动态加载又会引入运行时分支，违反 FR-005。

### Decision 3: 自动化策略门禁，而非仅文档约束

- **Decision**: 新增 `tool/check_material_policy.py`，扫描 `ohos/entry/src/main/ets` 下全部 `.ets`，发现 `uiMaterial` 或 `systemMaterial` 引用即非零退出；提供 `--self-test` 用临时夹具验证正例、反例与注释豁免；在 `tool/ci_native.ps1` 的 ArkTS 阶段接入。
- **Rationale**: 用户明确选择“自动化门禁 + 规格规则”；静态扫描不依赖 SDK、可离线复现、失败位置精确，能阻止后续维护重新引入 26 专属模块。
- **Alternatives considered**:
  - 仅规格/文档约束：依赖人工评审，无法阻止回归。
  - 仅依赖 `api_compat_scan.py` 的 `@since` 告警：该工具允许 guarded finding 通过，且当前未接入 `ci_native.ps1`，不能表达“无条件禁止”。
  - 依赖 API 20 编译警告：警告文本与 SDK 版本耦合，且无法覆盖未被引用的死代码/动态模块名。

### Decision 4: 变更说明落位

- **Decision**: 在 `docs/ohos-ci-gate.md` 追加“沉浸式系统材质禁用与 API 20–25 兼容（2026-12-13）”章节。
- **Rationale**: 用户已选择该位置；与现有版本模型、系统能力矩阵和失败语义同处，验收人员无需跨文档查找。
- **Alternatives considered**: `review.md`（面向单轮复核，不便于长期查阅）；新建独立文档（增加文档碎片，用户未选择）。

### Decision 5: 验证分档与证据边界

- **Decision**: 三档矩阵分别定义通过标准；本地可执行证据为 API 20–24 兼容构建、源码策略扫描、现有 Node/Python 回归；设备项在无 `hdc`/真机时记为 blocked。
- **Rationale**: 官方结论区分“支持设备”“不支持设备”“旧系统”三种路径，判断标准不同；无设备时不能用构建结果替代运行时验收。
- **Alternatives considered**: 只验证 API 26 构建（遗漏旧系统解析风险）；只验证 API 20 构建（遗漏 26 材质实际效果）。

## Data Model

### 材质状态配置

| 字段 | 约束 |
| --- | --- |
| 所属模块 | `entry`，`type` 必须为 `entry` |
| 配置层级 | module 级（与 `pages`、`querySchemes` 同级），不得放入 ability |
| 键 | `ohos.arkui.UIMaterial.state` |
| 值 | 小写 `disable`，对应官方 `MaterialState.DISABLE` |
| 允许替代值 | 无；禁止数值 `2`、`enable`、`default`、大小写变体 |
| 生命周期 | 随 HAP 安装生效；回滚即删除该条目 |

### 受影响弹层清单（仅回归核对）

| 类别 | 位置 | 当前背景设置 | 结论 |
| --- | --- | --- | --- |
| 确认对话框 | `NativeAdvancedPage.ets:89,157` | 未设置 `backgroundColor`/`backgroundBlurStyle`/`shadow` | DEFAULT 会开启材质，需全局 disable |
| 确认对话框 | `NativeCaptureHome.ets:179` | 同上 | 同上 |
| 确认对话框 | `NativeCertificatePage.ets:36` | 同上 | 同上 |
| 确认对话框 | `NativeDocumentPage.ets:32` | 同上 | 同上 |
| 确认对话框 | `NativeFavoritesPage.ets:39` | 同上 | 同上 |
| 确认对话框 | `NativeHistoryPage.ets:44` | 同上 | 同上 |
| 确认对话框 | `NativeReplayPage.ets:60` | 同上 | 同上 |
| 确认对话框 | `NativeRulePage.ets:68` | 同上 | 同上 |
| Toast | `NativeUiStore.ets:544` | 仅 `message` 与 `duration` | 需全局 disable |
| 文本选择菜单 | `NativeAboutPage.ets` 等可复制文本 | 由系统创建 | 需全局 disable |

## Contracts & Interfaces

### 模块配置契约

- 位置：`C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\module.json5`。
- 前置：`module.type` 已为 `entry`，`metadata` 数组位于 module 级。
- 条目：单个 name/value 对象，键与值严格匹配 Data Model；插入位置紧随 `pages`，保持与 `querySchemes` 同级。
- 兼容性：API 20–25 将其视为未知 metadata 并忽略；不得添加版本判断或条件配置。
- 回滚：删除该条目，不修改其他字段。

### 策略扫描契约

- 入口：`C:\Users\Administrator\Desktop\Aquascope\tool\check_material_policy.py`。
- 默认扫描根：`C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets`，递归匹配 `.ets`。
- 禁止符号：`uiMaterial`、`systemMaterial`；覆盖静态 import、动态 import 字符串、命名空间/成员调用。
- 注释处理：注释中的说明文字不构成违规；字符串常量若仅是普通文案也不构成违规，但模块说明符中的同名 token 必须命中。
- 退出码：0 干净；1 存在违规；2 扫描根缺失。
- 输出：成功输出扫描文件数与 `MATERIAL_POLICY_OK`；失败逐条输出文件、行号与命中 token，并输出 `MATERIAL_POLICY_VIOLATION`。
- 自检：`--self-test` 在临时目录构造“干净文件、uiMaterial import、systemMaterial 调用、注释提及”四类夹具，断言前三类判定与注释豁免，全部符合预期才退出 0。
- CI 接入：`tool/ci_native.ps1` 在 ArkTS 阶段先运行自检，再扫描真实源码；任一非零退出即终止门禁。

### 文档契约

`docs/ohos-ci-gate.md` 新增章节必须包含：

1. 官方依据与结论：26.0.0 起始、不支持设备无效果、`DISABLE` 语义、旧系统忽略未知 metadata。
2. 配置契约表：键、值、层级、模块类型。
3. 三档验证矩阵及各自通过标准。
4. 代码红线与门禁命令（含 `--self-test`）。
5. 备选方案 B/C 与否决理由。
6. 回滚步骤与无缓存/无版本耦合说明。
7. 当前证据状态：构建/静态/既有测试可执行；设备项 blocked。
