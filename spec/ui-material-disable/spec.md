# Feature Specification: 禁用沉浸式系统材质（API 26 适配 + API 20–25 兼容）

**Created**: 2026-12-13
**Status**: Draft
**Input**: 用户提供的兼容性结论与修订后执行清单（补上 API 兼容维度）

## Overview

HarmonyOS 26.0.0 Beta1 起，Dialog、Toast、AlphabetIndexer 和文本选择菜单默认开启沉浸式系统材质，会改变现有不透明背板视觉。本特性通过 entry 模块级配置全局声明材质状态为禁用，使 API 26 设备恢复既有视觉，同时保证 API 20–25 的渲染路径与现状完全一致。

该能力自 26.0.0 引入，官方明确“在不支持沉浸式材质的设备上可设置但无效果”；因此本方案不需要任何运行时版本分支、能力探测或双写代码路径，是本工程唯一“零运行时分支、天然向下兼容”的改法。

## User Scenarios & Testing *(mandatory)*

### User Story 1 - API 26 设备恢复不透明背板 (Priority: P1)

用户在 API 26 且支持沉浸式材质的设备上打开 8 处确认对话框、触发 Toast、长按文本选择菜单，看到与改动前一致的不透明背板，没有材质折射或半透明叠加。

**Why this priority**: 这是本特性的直接目标；26 是编译、目标与验收基线，视觉漂移会直接影响全部用户。

**Independent Test**: 在 API 26 设备上依次打开 8 个确认框、Toast 和文本长按菜单，对照改动前截图检查背板是否不透明。

**Acceptance Scenarios**:

1. **Given** API 26 且支持沉浸式材质的设备，**When** 打开任意确认对话框，**Then** 背板不透明且无材质折射。
2. **Given** 同上环境，**When** 触发 Toast 或长按可复制文本，**Then** 弹层与文本选择菜单同样不呈现系统材质效果。
3. **Given** 同上环境，**When** 切换页面与主题，**Then** 状态栏/导航栏颜色仍由现有系统栏推导逻辑正常决定。

---

### User Story 2 - API 20–25 行为零变化 (Priority: P1)

使用 API 20/21 设备（兼容范围 20–25）冷启动应用、启停 VPN、打开 8 个确认框和 Toast，界面与功能与改动前逐像素一致，不出现配置解析警告、崩溃或模块缺失。

**Why this priority**: 兼容性是本次修订的核心维度；配置项不能按版本隔离，必须证明旧系统把它当作未知条目安全忽略。

**Independent Test**: 在 API 20/21 设备上执行冷启动、VPN 启停、对话框与 Toast 流程，与改动前基线截图和日志对比。

**Acceptance Scenarios**:

1. **Given** API 20/21 设备，**When** 冷启动应用，**Then** 启动成功，无 module.json5 解析警告或白屏。
2. **Given** 同上环境，**When** 启停 VPN 并打开任一确认框，**Then** 行为、文案与背板视觉与改动前一致。
3. **Given** 同上环境，**When** 触发 Toast，**Then** 显示位置、时长与背景与改动前一致。

---

### User Story 3 - 维护者获得可追溯的兼容说明与回滚路径 (Priority: P2)

维护者在现有 CI 门禁文档中查阅到兼容结论、三档验证矩阵、被否备选方案及回滚步骤；代码侧有自动化检查阻止引入 26 专属材质模块。

**Why this priority**: 保证后续维护不会因“看起来可以按版本分支”而重新引入 API 20 运行时风险，并使变更可审计、可回滚。

**Independent Test**: 阅读 `docs/ohos-ci-gate.md` 新增章节即可复现三档判定；向源码注入一条 uiMaterial 引用后门禁必须失败。

**Acceptance Scenarios**:

1. **Given** 门禁文档已更新，**When** 维护者查阅，**Then** 能看到官方依据、三档通过标准、备选 B/C 与否决理由、回滚操作。
2. **Given** 源码中存在 uiMaterial/systemMaterial 引用，**When** 运行兼容门禁，**Then** 检查以非零退出并指出文件位置。
3. **Given** 需要回滚，**When** 删除模块级 metadata 条目，**Then** 恢复默认行为，无需清理缓存或调整版本号。

---

### Edge Cases

- API 26 但不支持沉浸式材质或低算力设备：设置本身无效果，结果应与支持设备一致；不得把“未生效”误判为缺陷。
- API 20–25：该 metadata 为未知条目，应被通用 name/value 容器忽略，渲染路径不变。
- API 27+：若未来材质语义或默认值变化，必须重新核对官方文档后另行适配，不得沿用本轮结论。
- 未来新增对话框若显式设置背景/模糊/阴影：默认材质本就不会开启，但全局 disable 仍应保持生效，不得依赖逐个组件的脆弱前提。
- 文本选择菜单与 AlphabetIndexer 不由业务代码创建，只能依赖全局配置覆盖。

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: entry 模块必须声明模块级 metadata，键为 `ohos.arkui.UIMaterial.state`。
- **FR-002**: 该 metadata 的 value 必须取官方 `MaterialState.DISABLE` 对应的小写 `disable`，不得使用数值 `2`、`enabled`、`default` 或其他拼写。
- **FR-003**: 该 metadata 必须位于 `type` 为 `entry` 的模块，且位于 module 级（不得放入 ability 级）。
- **FR-004**: 应用代码禁止直接 import `uiMaterial`（包括从 `@kit.ArkUI` 命名导入），禁止调用 `systemMaterial`；该模块 26.0.0 才引入，API 20 上不可用。
- **FR-005**: 不得引入 `canIUse`、`apiAvailable` 或任何运行时版本分支来实现本需求；配置即事实。
- **FR-006**: 实施前必须核实 8 处 `showAlertDialog` 是否显式设置 `backgroundColor`、`backgroundBlurStyle` 或 `shadow`；本工程现状均未设置，因此必须执行全局 disable。
- **FR-007**: 必须建立三档兼容验证矩阵：API 26 + 支持材质设备、API 26 + 不支持/低算力设备、API 20/21；每档给出不同判断标准。
- **FR-008**: 必须提供自动化门禁：扫描 ArkTS 源码，发现 `uiMaterial` 或 `systemMaterial` 的 import/引用即失败，并输出位置。
- **FR-009**: 必须在 `docs/ohos-ci-gate.md` 追加变更说明，包含兼容结论、三档矩阵、备选方案 B/C 与否决理由、回滚步骤。
- **FR-010**: 回滚方式必须为删除该 metadata 条目，不涉及缓存清理或版本号调整。
- **FR-011**: 不得改变 native 23 个方法、42 个功能、13 个操作、43 个 MCP 工具、22 个存储路径，以及现有 min/target 版本值。
- **FR-012**: 不得新增 `MaterialProbe` 或任何启动时材质探测；不添加日志、不调用 `getMaterialInfo`。

### Key Entities

- **材质状态配置**：模块级键值对，键固定为官方约定名称，值对应官方枚举的禁用语义；全局作用于 Dialog、Toast、AlphabetIndexer 与文本选择菜单。
- **受影响弹层清单**：8 个确认对话框调用点、1 个 Toast 调用点、文本选择菜单；用于回归核对，不作为逐个配置对象。

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 在 API 26 + 支持材质设备上，8 个确认框、Toast、文本选择菜单的背板全部不透明，材质折射出现次数为 0（设备可用时）。
- **SC-002**: 在 API 26 + 不支持/低算力设备上，结果与 SC-001 一致；不出现因“未生效”产生的视觉差异。
- **SC-003**: 在 API 20/21 设备上，冷启动、VPN 启停、8 个确认框与 Toast 的界面与改动前基线逐像素一致，配置解析警告为 0。
- **SC-004**: API 20–24 兼容构建全部成功，高版本 API 警告为 0，native 库为 4，target 保持 260000026。
- **SC-005**: 源码扫描中 `uiMaterial`/`systemMaterial` 引用为 0；注入样例后门禁 100% 失败并可定位。
- **SC-006**: 完整门禁 `tool/ci_native.ps1` 退出码为 0，既有测试计数不减少。

## Assumptions

- 官方文档结论成立：`uiMaterial` 及 `MaterialState` 起始版本为 26.0.0；不支持设备的设置为“可设置但无效果”；`MaterialState.DISABLE` 值为 2，语义为所有组件禁止开启，即使主动设置材质参数也不生效。
- `metadata` 自 API 9 起就是通用 name/value 容器，API 20–25 不会解析该 name，因此旧版本渲染路径与现状完全一致。
- 8 处 `showAlertDialog` 当前均未设置背景色/模糊/阴影；Toast 仅设置 message 与 duration（已核对源码）。
- 当前无真机（`hdc` 不在 PATH，历史记录为 `[Empty]`），三档运行时验证中设备项只能记为 blocked；本地以构建、静态扫描与既有测试作为可执行证据。
- 不添加可选探针；用户已明确“配置即事实”更省事。
- 工作区已有未提交的 metadata 改动，将作为本轮实现的起点核对，而非重新设计。

## Open Questions

- [ ] 是否提供已授权的 API 20/21 与 API 26 真机以完成三档运行时验收？当前答案：未提供，相关项保持 blocked。
