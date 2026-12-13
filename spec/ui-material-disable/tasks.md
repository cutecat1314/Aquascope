# Tasks: 禁用沉浸式系统材质（API 26 适配 + API 20–25 兼容）

**Input**: Design documents from `C:\Users\Administrator\Desktop\Aquascope\spec\ui-material-disable\`
**Prerequisites**: `plan.md`（技术方案）、`spec.md`（用户故事与验收标准）

**Organization**: 任务按用户故事分组；US1/US2 为 P1，US3 为 P2。

## Format

`[ID] [P?] [Story] Description with exact file path`

- **[P]**: 可并行（不同文件、无未完成依赖）
- **[Story]**: 对应 `spec.md` 中的用户故事
- 所有路径均为绝对路径

## Path Conventions

- 模块配置：`C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\module.json5`
- ArkTS 源码：`C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\`
- 门禁脚本：`C:\Users\Administrator\Desktop\Aquascope\tool\`
- 测试：`C:\Users\Administrator\Desktop\Aquascope\test\`
- 文档：`C:\Users\Administrator\Desktop\Aquascope\docs\`

---

## Phase 1: Setup

**Purpose**: 确认基线状态与受保护边界，避免把既有未提交改动误当成新实现。

- [X] T001 核对 `git status`、`git diff` 与现有 metadata 条目，记录工作区基线；确认只改非签名文件，不读取 `ohos\build-profile.json5` 的签名配置 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\module.json5`
- [X] T002 [P] 逐项核对 8 处 `showAlertDialog`、Toast 与文本选择菜单的 options，确认均未显式设置 `backgroundColor`、`backgroundBlurStyle`、`shadow`，把调用点清单作为 T008 的输入 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\`

**Checkpoint**: 基线、受影响面与保护边界清晰，可开始实现。

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: 建立“禁止 import uiMaterial”的自动化门禁，作为所有故事共享的兼容红线。

**⚠️ CRITICAL**: T004 完成前不得进入 Verification；US3 的独立测试依赖本阶段。

- [X] T003 创建 `tool\check_material_policy.py`：递归扫描 `ohos\entry\src\main\ets` 下 `.ets`，命中 `uiMaterial`/`systemMaterial` 的静态 import、动态 import 字符串或成员调用即非零退出；忽略注释中的说明文字；提供 `--self-test`，用临时夹具覆盖“干净文件、uiMaterial import、systemMaterial 调用、注释提及”四类场景 — `C:\Users\Administrator\Desktop\Aquascope\tool\check_material_policy.py`
- [X] T004 在 `tool\ci_native.ps1` 的 ArkTS 阶段接入 `tool\check_material_policy.py --self-test` 与默认真实扫描，任一失败即终止门禁并保留输出 — `C:\Users\Administrator\Desktop\Aquascope\tool\ci_native.ps1`

**Checkpoint**: 门禁可独立运行；任何 `uiMaterial` 回归都会被拦截。用户故事可以开始。

---

## Phase 3: User Story 1 - API 26 设备恢复不透明背板 (Priority: P1) 🎯 MVP

**Goal**: entry 模块级 metadata 全局禁用沉浸式系统材质，8 处确认框、Toast 与文本选择菜单恢复不透明背板。

**Independent Test**: 构建 HAP 后检查 `module.json` 含指定 metadata；在 API 26 支持材质设备上打开 8 个确认框、Toast 与长按菜单，确认无材质折射。

### Implementation for User Story 1

- [X] T005 [US1] 确认并固化 `module.json5` 的 module 级 metadata：键 `ohos.arkui.UIMaterial.state`、值为小写 `disable`、位于 `type: "entry"` 模块且与 `pages` 同级；若工作区已有条目则核对，不重复添加 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\module.json5`
- [X] T006 [US1] 在现有 HAP 构建测试中新增断言：打包后的 `module.json` 必须包含该 metadata 键且值为 `disable`，缺失或大小写不符即失败 — `C:\Users\Administrator\Desktop\Aquascope\test\ohos_native_build_test.py`
- [X] T007 [US1] 回归核对 8 处弹窗、`NativeUiStore.ets` Toast 与 `NativeSystemBars.ets` 系统栏逻辑，确认无需逐组件材质调用、无 `systemMaterial`、无 `MaterialProbe`，且系统栏取色路径未被改动 — `C:\Users\Administrator\Desktop\Aquascope\ohos\entry\src\main\ets\nativeui\`

**Checkpoint**: US1 配置与构建产物断言完成；26 设备视觉验证留待 Verification。

---

## Phase 4: User Story 2 - API 20–25 行为零变化 (Priority: P1)

**Goal**: 证明旧系统把 metadata 当作未知条目忽略，兼容构建与既有渲染路径不变。

**Independent Test**: 用 API 20 兼容构建生成完整 HAP，确认高版本 API 警告为 0、native 库为 4、target 不变；文档中的旧系统结论可复现。

### Implementation for User Story 2

- [X] T008 [US2] 在 `docs\ohos-ci-gate.md` 追加“沉浸式系统材质禁用与 API 20–25 兼容（2026-12-13）”章节：官方依据、配置契约、8+1+菜单受影响清单、三档验证矩阵及各自通过标准 — `C:\Users\Administrator\Desktop\Aquascope\docs\ohos-ci-gate.md`
- [X] T009 [US2] 运行 API 20 兼容构建并记录结果：`tool\build_sdk_compat.ps1 -Api 20 -Configuration Debug`，确认 warnings=0、native=4、min=60000020、target=260000026；失败不得写成通过 — `C:\Users\Administrator\Desktop\Aquascope\tool\build_sdk_compat.ps1`

**Checkpoint**: 旧系统兼容结论有文档与构建证据；不引入任何版本判断代码。

---

## Phase 5: User Story 3 - 维护者获得可追溯说明与回滚路径 (Priority: P2)

**Goal**: 文档记录代码红线、门禁命令、备选 B/C 否决理由与一行回滚；门禁可证明会拦截回归。

**Independent Test**: 阅读 `docs\ohos-ci-gate.md` 即可复现判定；运行门禁自检与真实扫描均为 0；向临时夹具注入 `uiMaterial` 时门禁失败。

### Implementation for User Story 3

- [X] T010 [US3] 在 T008 章节中补充：代码红线（禁止 `uiMaterial`/`systemMaterial`）、门禁命令与退出码、备选 B（逐组件 `systemMaterial`）与 C（保留 DEFAULT）的否决理由、回滚步骤（删除 metadata，无缓存/版本耦合） — `C:\Users\Administrator\Desktop\Aquascope\docs\ohos-ci-gate.md`
- [X] T011 [US3] 运行 `python tool\check_material_policy.py --self-test` 与默认真实扫描，确认四类夹具判定正确、真实源码 0 违规；记录命令、输出与退出码作为证据 — `C:\Users\Administrator\Desktop\Aquascope\tool\check_material_policy.py`

**Checkpoint**: 维护者可独立复现红线检查、理解否决理由并安全回滚。

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: 确认契约、存储与 native 计数不回归，改动面最小。

- [X] T012 [P] 运行契约与库存检查：`python tool\contract_extract.py --check`、`python tool\storage_inventory.py --check`、`python tool\check_native_only.py`，确认 23 方法/42 功能/13 操作/43 MCP 工具/22 存储路径计数不变 — `C:\Users\Administrator\Desktop\Aquascope\tool\`
- [X] T013 复核完整 diff：仅允许 `module.json5`、`tool\check_material_policy.py`、`tool\ci_native.ps1`、`test\ohos_native_build_test.py`、`docs\ohos-ci-gate.md` 与 `spec\ui-material-disable\` 变化；确认无 `canIUse`/`apiAvailable`/`MaterialProbe` 新增 — `C:\Users\Administrator\Desktop\Aquascope\`

**Checkpoint**: 改动面与契约计数符合 spec 约束。

---

## Phase 7: Verification

<!-- verification_scope: build+ui -->

**Purpose**: 构建、部署并按三档矩阵做 UI 验证；无设备时如实记录 blocked。

- [X] T014 构建项目并修复编译错误：优先 `devecocli build`；本项目完整 native HAP 使用原生命令，直至成功 — `C:\Users\Administrator\Desktop\Aquascope\ohos\`
  - 结果：PASS。`devecocli build` exit 0，`BUILD SUCCESSFUL`；build_fix_attempts=1/10。A/B 对照后恢复 metadata 复建，HAP 内 `metadata=[{'name':'ohos.arkui.UIMaterial.state','value':'disable'}]`。
- [X] T015 部署应用到设备/模拟器：`devecocli run --skip-build`；若无可用 target，记录 `blocked` 与 `hdc list targets` 证据，不得声称部署成功 — `C:\Users\Administrator\Desktop\Aquascope\ohos\`
  - 结果：PASS（真机）。HUAWEI Mate 80 Pro Max（API 26 Release，serial 5MT0226331013880）安装并启动成功，`Smoke: PASS`；恢复 metadata 后重装复验仍 PASS。
- [X] T016 运行 UI 验证（`verify_ui`），逐条执行：US1 打开任一确认框、Toast、长按文本菜单，预期背板不透明且无材质折射；US2 在 API 20/21 冷启动、启停 VPN、打开确认框与 Toast，预期与改动前一致；US3 查阅门禁文档并运行策略扫描，预期说明完整、扫描 0 违规 — `C:\Users\Administrator\Desktop\Aquascope\docs\ohos-ci-gate.md`
  - 结果：US1 PASS（API 26 真机）：确认框背板像素采样 `(248,248,249)`（页面底色被遮罩压暗，背板不透明、无折射）；长按 SHA-256 弹出版本系统文本选择菜单（复制/翻译/分享/搜索）正常；状态栏/导航栏正常。Toast 日志完整挂载但截图不可见，且移除 metadata 的 A/B 默认构建出现相同 `AceTheme ... not contains toast_pattern` 警告与相同表现，判定为既有主题问题，非本改动回归。US2 BLOCKED（无 API 20/21 真机；仅完成 API 20 构建 warnings=0）。US3 PASS（文档齐全，自检 4/4，真实扫描 85 文件 0 违规）。
- [X] T017 运行完整门禁 `pwsh -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1`（不带 `-HostOnly`），记录退出码、CTest/Node 计数、Debug/Release/API20 包结果与审计计数 — `C:\Users\Administrator\Desktop\Aquascope\tool\ci_native.ps1`
  - 结果：PASS（以 Windows PowerShell 5.1 等价命令执行）。exit 0；CTest 65/65；Node 188/188；material-policy 4/4 + 0 违规；API20 warnings=0 native=4；Debug/Release HAP 各 10/10；audit blocking=0。恢复 metadata 后最终复跑仍 exit 0（CI_TOTAL 61.37s）。
- [X] T018 汇总三档矩阵证据：26 支持设备、26 不支持/低算力设备、API 20/21 分别记录实际结果或 `blocked` 原因；不得用构建结果替代运行时结论 — `C:\Users\Administrator\Desktop\Aquascope\spec\ui-material-disable\`
  - 结果：26 支持设备：US1 PASS（确认框不透明、文本选择菜单正常；Toast 不可见经 A/B 判定为既有主题问题）；26 不支持/低算力设备：BLOCKED（无该类设备，metadata 可设置但无效果由官方文档背书）；API 20/21：运行时 BLOCKED（无设备），构建 PASS（warnings=0 native=4）；静态扫描、契约计数、完整门禁 PASS。未用构建结果替代运行时结论。

---

## Dependencies & Execution Order

### Dependency Graph

```mermaid
graph TD
  T001 --> T005
  T001 --> T003
  T002 --> T008
  T003 --> T004
  T003 --> T011
  T004 --> T011
  T004 --> T017
  T005 --> T006
  T005 --> T007
  T005 --> T009
  T008 --> T010
  T010 --> T013
  T008 --> T013
  T005 --> T013
  T006 --> T014
  T009 --> T017
  T010 --> T014
  T013 --> T014
  T014 --> T015
  T015 --> T016
  T014 --> T017
  T016 --> T018
  T017 --> T018
  T012 --> T018
```

## ⚡ Parallel Execution Guide

| Phase | Tasks | Required Files | Execution Notes |
| --- | --- | --- | --- |
| Setup | T001, T002 | `module.json5`、`nativeui\` | 只读核对，可并行 |
| Foundational | T003, T004 | `tool\check_material_policy.py`、`tool\ci_native.ps1` | T004 依赖 T003；不得跳过 |
| US1 | T005, T006, T007 | `module.json5`、`test\ohos_native_build_test.py`、`nativeui\` | T005 先行；T006/T007 依赖 T005 |
| US2 | T008, T009 | `docs\ohos-ci-gate.md`、`tool\build_sdk_compat.ps1` | T008 依赖 T002；T009 依赖 T005 |
| US3 | T010, T011 | `docs\ohos-ci-gate.md`、`tool\check_material_policy.py` | T010 依赖 T008（同文件顺序写）；T011 依赖 T003/T004 |
| Polish | T012, T013 | `tool\`、仓库根 | T012 可并行；T013 需前置完成 |
| Verification | T014–T018 | `ohos\`、`docs\`、`tool\` | 严格顺序；无 target 时 T015/T016 记 blocked |

## Parallel Example

```text
# 可同时启动：
T001（基线核对） + T002（弹窗 options 核对）
T003（策略扫描器） + T008（兼容文档初稿）

# 必须顺序：
T003 → T004 → T011
T005 → T006
T008 → T010
T014 → T015 → T016
```

## Implementation Strategy

### MVP First

1. 完成 T001–T005：基线、策略扫描骨架与 metadata 固化。
2. 完成 T006：用 HAP 产物断言证明配置进入包内。
3. 完成 T008/T010：形成可审计的兼容说明。
4. 在 API 26 设备上做 US1 独立验证。

### Incremental Delivery

1. Setup + Foundational → 门禁就绪。
2. US1 → 构建断言 + 26 视觉验证。
3. US2 → API 20 构建与旧系统结论。
4. US3 → 文档、红线与回滚。
5. Verification → 完整门禁与三档证据。

## Notes

- 禁止在业务代码中出现 `uiMaterial`/`systemMaterial`，包括注释之外的动态 import 字符串。
- 不新增 `canIUse`/`apiAvailable` 分支，不添加 `MaterialProbe`。
- 设备不可用时，T015/T016/T018 必须写 `blocked`，不得用构建或静态扫描替代运行时验收。
- 所有命令输出、退出码与 HAP 版本值作为证据保留。

**Summary**

- **Total tasks**: 18
- **Per story**: US1 = 3（T005–T007）；US2 = 2（T008–T009）；US3 = 2（T010–T011）；Setup/Foundational/Polish/Verification = 11
- **Parallel opportunities**: T001/T002；T003 与 T008；T012 与文档收尾
- **Independent test criteria**: US1 = HAP metadata 断言 + 26 设备视觉；US2 = API 20 构建 warnings=0；US3 = `--self-test` 四类夹具 + 真实扫描 0 违规
- **Suggested MVP**: T001–T007（配置 + 构建断言 + 基线核对）
