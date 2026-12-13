# Tasks: 抓包空状态去除重复“开始抓包”

**Input**: Design documents from `spec/capture-single-start/`
**Prerequisites**: `plan.md`（必需）、`spec.md`（用户故事与优先级）

**Tests**: 本特性未要求新增自动化测试；验证以构建、真机 UI 与完整门禁回归为主。

**Organization**: 任务按用户故事分组，确保每个故事可独立完成与验证。

## Format: `[ID] [P?] [Story] Description`

- **[P]**: 可并行（不同文件、无未完成依赖）
- **[Story]**: 所属用户故事（US1 / US2）
- 每个任务均包含精确文件路径

## Path Conventions

- 现有 HarmonyOS 工程：`ohos/entry/src/main/ets/nativeui/`
- 规格工件：`spec/capture-single-start/`

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: 建立改动前的只读基线，避免误删过滤或次级模式入口。

- [X] T001 核对抓包首页空状态与底部操作栏的现有结构：空状态图标/标题/提示、空状态启动按钮、底部常驻启停按钮及各自出现条件 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 确认空状态调用点与启停动作通道，锁定最小改动边界。

**⚠️ CRITICAL**: 本阶段完成前不得修改任何 UI 文件。

- [X] T002 核对 `emptyState` 的唯一调用点、三个显示分支（过滤空/未运行/运行中）与启停动作通道，确认无其他页面依赖空状态内的启动按钮 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`、`C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeUiStore.ets`

**Checkpoint**: 改动边界已确认，可开始用户故事实现

---

## Phase 3: User Story 1 - 空状态只保留一个开始入口 (Priority: P1) 🎯 MVP

**Goal**: 抓包未运行且列表为空时，“等待请求”空状态不再显示“开始抓包”，底部常驻按钮成为唯一启停入口。

**Independent Test**: 在抓包未运行且无请求时打开抓包页，确认仅底部一个“开始抓包”，点击后正常启动；运行中空状态无启动入口、底部显示“停止”。

### Implementation for User Story 1

- [X] T003 [US1] 移除空状态构建中“未运行且非请求操作模式”的启动按钮分支，保留状态图标、“等待请求”标题与就绪提示 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`
- [X] T004 [US1] 静态复核改动后空状态不再包含启动按钮，底部常驻按钮仍按 `running` 显示“开始抓包/停止”，且 `busy` 禁用与加载反馈未变 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`

**Checkpoint**: US1 可独立完成；空状态无重复启动入口，底部按钮功能不变

---

## Phase 4: User Story 2 - 过滤与次级场景不受影响 (Priority: P2)

**Goal**: 过滤无匹配仍显示“重置过滤”，请求操作等次级模式空列表仍不出现启动入口。

**Independent Test**: 构造搜索/域名过滤无匹配与次级模式空列表，确认“重置过滤”可用、次级模式无“开始抓包”。

### Implementation for User Story 2

- [X] T005 [US2] 确认过滤空状态分支仍保留“重置过滤”按钮及其清除搜索/域名过滤的点击行为，未被本次删除波及 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`
- [X] T006 [US2] 复核 `emptyState` 的入参与唯一调用点未变，请求操作等次级模式仍按原条件不显示启动入口 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`

**Checkpoint**: US1 与 US2 均可独立验证；过滤与次级模式行为保持原样

---

## Phase 5: Polish & Cross-Cutting Concerns

**Purpose**: 确认改动面与工程契约未扩散。

- [X] T007 检查 git diff：仅允许 `NativeCaptureHome.ets` 的 UI 分支删除，不得改动资源文案、状态字段、动作标识、native 契约或 API 兼容配置 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`

---

## Phase 6: Verification

<!-- verification_scope: build+ui -->

**Purpose**: 构建、部署并按用户故事执行真机 UI 验收与完整门禁回归。

- [X] T008 构建项目并修复编译错误：在 `ohos` 目录执行 `devecocli build`，直至构建成功 — `C:\Users\Administrator\Desktop\Aquascope\ohos\`
  - 结果：PASS。`devecocli build` exitCode=0，`BUILD SUCCESSFUL`（33 tasks），首次构建即通过；仅既有 ArkTS 警告，`NativeCaptureHome.ets` 无新增警告。
- [X] T009 部署应用到已连接设备：`devecocli run --skip-build --device <serial>`，记录安装与启动结果；无可用设备时记录 `blocked`，不得声称部署成功 — `C:\Users\Administrator\Desktop\Aquascope\ohos\`
  - 结果：PASS。HUAWEI Mate 80 Pro Max（serial `5MT0226331013880`）安装成功、启动成功、`Smoke: PASS`。后续补充取证时设备锁屏导致重启失败（`10106102`），属环境限制，非应用崩溃。
- [X] T010 运行 UI 验证：US1 在抓包未运行且无请求时确认页面仅有一个“开始抓包”且可启动/停止；US2 构造过滤无匹配确认“重置过滤”可用、进入请求操作次级空列表确认无启动入口；同时检查空状态布局无错位 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\NativeCaptureHome.ets`
  - 结果：US1 PASS（1/3 次）：空状态无启动按钮，整页仅底部一个“开始抓包”；点击后进入运行、底部变“停止抓包”，停止后恢复。US2 PASS（补充真机证据）：启动抓包并经关于页仓库外链产生真实流量，列表捕获 17 条请求（`us2-followup-list.png`）；停止抓包后输入无匹配关键词 `zzzzzz`，列表由 17 条变为 0 条并显示“没有匹配的请求”及“清除筛选”按钮（`us2-followup-filter-empty-nokb2.png`）；点击“清除筛选”后搜索框清空、列表恢复 17 条（`us2-followup-filter-cleared2.png`）；进入“请求操作”次级模式并清空列表，空状态仅显示图标/“等待请求”/提示，无启动入口，底部常驻“开始抓包”保持既有行为（`us2-followup-actions-empty.png`）。证据目录：`C:\Users\ADMINI~1\AppData\Local\Temp\deveco\capture-single-start-20261213\`。后续按用户反馈修复键盘弹起 UI：空状态改为可滚动自适应（可用高度 < 240vp 时紧凑显示，过滤为空时保留可点“清除筛选”），并在 `keyboardHeightChange` 事件中隐藏/恢复底部导航栏；真机验证 `keyboard-current-state.png`（无重叠）、`compact-reset-tapped.png`（清除筛选可用）、`final-nav-hidden.png`（导航栏隐藏）、`final-nav-restored.png`（收起恢复）、`toolbox-ime-nav-hidden.png`（工具箱页同样生效）。
- [X] T011 运行完整门禁 `powershell -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1`（不带 `-HostOnly`），记录退出码、测试计数与打包/审计结果 — `C:\Users\Administrator\Desktop\Aquascope\tool\ci_native.ps1`
  - 结果：PASS。exit 0；CTest 65/65；Node 188/188；material-policy 4/4 + 85 个 `.ets` 0 违规；API 20 `warnings=0 native=4`；Debug/Release HAP 均通过；audit blocking=0；CI_TOTAL 62.18s。键盘/导航栏修复后复跑完整门禁：Node 188/188、material-policy 85 个 `.ets` 0 违规、Debug/Release HAP 均通过、audit blocking=0、CI_TOTAL 61.76s。

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup（T001）**：无依赖，可立即开始。
- **Foundational（T002）**：依赖 T001，阻塞所有用户故事实现。
- **US1（T003–T004）**：依赖 T002；同一文件内顺序执行。
- **US2（T005–T006）**：依赖 T003，确保删除启动按钮时未误伤过滤分支。
- **Polish（T007）**：依赖 T004 与 T006。
- **Verification（T008–T011）**：依赖 T007；按构建 → 部署 → UI → 门禁顺序执行。

### Dependency Graph

```mermaid
graph TD
  T001 --> T002
  T002 --> T003
  T003 --> T004
  T003 --> T005
  T005 --> T006
  T004 --> T007
  T006 --> T007
  T007 --> T008
  T008 --> T009
  T009 --> T010
  T010 --> T011
```

## ⚡ Parallel Execution Guide

| Phase | Tasks | Required Files | Execution Notes |
| --- | --- | --- | --- |
| Setup | T001 | `NativeCaptureHome.ets` | 只读基线核对，先行完成 |
| Foundational | T002 | `NativeCaptureHome.ets`、`NativeUiStore.ets` | 只读核对；确认无其他调用点后才能改 UI |
| US1 | T003, T004 | `NativeCaptureHome.ets` | 同一文件，严格顺序；T003 删除重复入口，T004 静态复核 |
| US2 | T005, T006 | `NativeCaptureHome.ets` | 同一文件，必须在 T003 之后执行，防止误删过滤分支 |
| Polish | T007 | `NativeCaptureHome.ets` | diff 审计，无并行替代 |
| Verification | T008–T011 | `ohos\`、`tool\` | 严格顺序；T010 UI 验证依赖 T009 部署，T011 在 UI 验收后执行 |

## Parallel Example

```text
# 本特性为单文件 UI 改动，无可安全并行的实现任务。
# 仅只读核对可在实现前独立进行：
T001（空状态基线） + T002（调用点与动作通道核对）

# 必须顺序：
T003 → T004 → T005 → T006 → T007
T008 → T009 → T010 → T011
```

## Implementation Strategy

### MVP First

1. 完成 T001–T002：确认空状态结构、调用点与动作通道。
2. 完成 T003–T004：移除重复启动按钮并静态复核。
3. 在 API 26 真机上验证 US1：仅一个“开始抓包”，启停正常。
4. 完成 T005–T006：确认过滤与次级模式未受影响。

### Incremental Delivery

1. US1 完成后即可交付“空状态无重复入口”的核心价值。
2. US2 作为回归确认，保证过滤重置与次级模式行为不变。
3. 最后执行构建、部署、真机 UI 与完整门禁，形成可审计证据。

## Notes

- 全部实现集中在 `NativeCaptureHome.ets`，禁止改动其他 `.ets`、资源、配置与 native 契约。
- 不新增或修改文案、图标、样式与状态字段。
- 无设备时 T009/T010 必须记录 `blocked`，不得用构建结果替代运行时结论。
- 总任务数：11；US1 = 2，US2 = 2；Setup/Foundational/Polish/Verification = 5。
- 并行机会：0（单文件顺序改动）；只读核对 T001/T002 可在实现前独立进行。
- 独立验证标准：US1 = 空状态按钮唯一且底部启停正常；US2 = 过滤重置可用且次级模式无启动入口。
- 建议 MVP：T001–T004（先交付 US1），随后 T005–T011。
