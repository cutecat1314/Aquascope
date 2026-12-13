# Implementation Plan: 抓包空状态去除重复“开始抓包”

**Input**: Feature specification from `spec/capture-single-start/spec.md`

## Summary

在现有抓包首页的空状态区域移除“等待请求”下方的“开始抓包”按钮，保留底部常驻启停按钮，使未运行且无请求时页面只有一个主操作入口。改动限定在现有 ArkUI 视图内部，不新增页面、组件、状态字段、资源或业务逻辑，抓包启停仍走既有动作通道。

## Technical Context

**Language/Version**: ArkTS / ArkUI，HarmonyOS API 26 基线（compile/target `260000026`），兼容下限 `60000020`（API 20）  
**Primary Dependencies**: 现有 `NativeUiStore`、`NativeUiTheme`、`NativeSegmentButton` 等工程内模块；无新增第三方依赖  
**State Management**: 沿用工程现有 ArkUI State Management V1（`@StorageLink` / `@State` / `@Prop`），不做 V1/V2 迁移  
**Storage**: N/A（仅 UI 可见性调整，不涉及持久化）  
**Testing**: `devecocli build` 构建验证；API 26 真机 UI 验证（空状态按钮计数、启停、过滤空状态、次级模式）；`tool/ci_native.ps1` 完整门禁回归  
**Target Platform**: HarmonyOS 手机/平板（API 20–26 兼容范围）  
**Project Type**: 现有 HarmonyOS 原生应用（ArkTS + N-API native backend）  
**Performance Goals**: 无新增渲染与计算；空状态节点减少一个按钮，性能不劣化  
**Constraints**: 不修改抓包启停、采集、过滤、搜索、导航逻辑；不新增/修改文案、图标与样式；不触碰 native 契约与存储契约  
**Scale/Scope**: 单文件 UI 调整，1 个现有 ArkUI 组件；无数据规模变化

## Project Structure

### Documentation (this feature)

```text
spec/capture-single-start/
├── spec.md              # 需求规格
└── plan.md              # 本文件
```

### Source Code (repository root)

```text
ohos/entry/src/main/ets/
├── nativeui/
│   ├── NativeCaptureHome.ets   # 唯一改动：空状态去掉重复启动按钮
│   ├── NativeUiStore.ets       # 不改：启停动作通道
│   └── NativeUiTheme.ets       # 不改：空状态布局常量
└── pages/
    └── Index.ets               # 不改：页面装配
```

**Structure Decision**: 沿用现有工程架构与 `nativeui/` 视图目录，不新增 MVVM 目录、页面或组件。该改动属于单点 UI 去重，现有 `NativeCaptureHome` 已同时持有空状态构建逻辑与底部常驻操作栏，直接在原组件内收敛入口即可；新增文件反而会增加无意义的职责边界。改动文件数为 1，足以覆盖需求。

## Complexity Tracking

无架构违规项。

## Research & Decisions

- **Decision**: 移除空状态（`emptyState`）中“未运行且非次级模式”分支里的启动按钮，保留底部常驻启停按钮。  
  **Rationale**: 用户明确指出要删除“等待请求”下方的“开始抓包”；底部按钮始终可见且已承担运行/停止切换，是唯一需要保留的主操作。空状态的职责回归为“说明当前为什么没有数据”。  
  **Alternatives considered**: 删除底部按钮、保留空状态按钮（否决：底部是常驻主操作，删除会破坏运行中“停止”入口）；两个都删、进入页面自动启动（否决：改变产品行为与用户控制权）；把空状态按钮改成文字链接（否决：用户要求去除，且仍属重复入口）。

- **Decision**: `emptyState` 的入参与调用方式保持不变，只删除其中的启动按钮分支。  
  **Rationale**: 过滤空状态仍需要“重置过滤”按钮，次级模式仍需要“无启动入口”的语义；保留统一构建函数可把改动面压到最小。  
  **Alternatives considered**: 为空状态新增“是否显示启动按钮”参数（否决：调用点只有一处且不再需要该能力，新增参数属于冗余抽象）；拆成两个空状态组件（否决：增加维护面，收益为零）。

- **Decision**: 不改动 `running`、`busy`、`rowCount`、`query`、`domain`、`actionsMode` 等状态与派生逻辑，也不改 `NativeUiStore.perform('setCapture', …)` 动作通道。  
  **Rationale**: 需求只涉及可见入口数量；启停、忙碌禁用与过滤行为必须与改动前一致。  
  **Alternatives considered**: 顺带重构空状态或抓包控制逻辑（否决：超出范围，放大回归风险）。

- **Decision**: 不新增资源文案或视觉样式，不调整空状态间距常量。  
  **Rationale**: 删除一个按钮后，`Column` 的 `space` 与 `justifyContent(FlexAlign.Center)` 会自然重排；额外调整会改变既有视觉基线。  
  **Alternatives considered**: 为“按钮已移除”补占位或改文案（否决：无用户价值，且违反“不新增/修改文案”的约束）。

- **Decision**: 验证以真机 UI 为主、构建与完整门禁为辅，不新增仅靠文本匹配的脆弱断言。  
  **Rationale**: 按钮是否可见属于渲染结果，源码字符串计数无法证明空状态分支与运行态行为；真机截图与交互能直接验证按钮唯一性与启停。  
  **Alternatives considered**: 引入 ArkUI 组件测试框架（否决：工程当前无该测试基线，为单按钮改动引入新框架不划算）；仅做源码 grep（否决：不能验证实际渲染与场景分支）。

## Data Model

无新增或修改的数据实体。与可见性相关的既有 UI 状态如下：

| 状态 | 来源 | 对空状态的影响 |
| --- | --- | --- |
| `running` | `NativeUiStore` 运行状态 | 运行中空状态不出现启动入口；底部按钮显示“停止” |
| `busy` | 启停动作进行中 | 底部按钮禁用并显示加载提示，防止重复触发 |
| `rowCount` | 过滤后的请求数量 | 为 0 时进入空状态分支 |
| `query` / `domain` | 搜索与域名过滤 | 任一非空时进入“无匹配”空状态，显示“重置过滤” |
| `secondary` + `feature` | 次级页面与功能标识 | 请求操作模式下空状态不出现启动入口 |

状态迁移保持现状：空列表 + 未运行 → 空状态说明 + 底部“开始抓包”；点击底部按钮 → `busy` → `running`；运行中列表为空 → 空状态说明 + 底部“停止”。

## Contracts & Interfaces

- **UI 契约**：抓包首页空状态由既有 `emptyState(title, hint, filterEmpty)` 构建，调用方与参数不变；空状态内仅保留图标、标题、提示文案，以及 `filterEmpty` 场景的“重置过滤”按钮。
- **操作契约**：启动/停止抓包仅由底部常驻按钮触发，沿用既有动作标识与参数；不新增动作、不改变回调语义。
- **状态契约**：`running`、`busy`、`rowCount`、`query`、`domain`、`secondary`、`feature` 的读写与派生关系不变。
- **兼容契约**：不修改 `module.json5`、native 23 方法/42 功能/13 操作/43 MCP 工具/22 存储路径，不修改 API 20–26 兼容声明。
- **可访问性契约**：底部按钮继续使用既有“开始抓包/停止”文案；空状态移除按钮后，图标、标题与提示仍按既有可访问性文本暴露。
