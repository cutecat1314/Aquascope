# R16 本地提交推送决策单（2026-12-16，状态：等批准）

本文件只做决策准备。**没有**执行 `git push`，没有改写历史，没有创建/删除远端分支或 tag。`origin/master` 停留在 `d6c601d`，本地 `master` 领先 **17** 个提交。

## 1. 事实

- 分支：`master` → `origin/master`，`ahead 17`。
- 远端基线：`d6c601d fix: harden r11 export and compatibility`。
- 本地 HEAD：`87e19cf feat(surge): header phase on HTTP/2 and header-phase body replacement`。
- 工作区另有 R16 未提交改动（见第 4 节），不在本决策单的 17 个提交内。
- 本轮没有向远端推送任何东西；B2 的 tag/发布提案与本单相互独立，都需要各自批准。

## 2. 17 个提交与建议批次

### 批次 A：API 26 基线与工作区同步（7 个，最低风险）

| 提交 | 主题 | 内容 |
| --- | --- | --- |
| `236765f` | feat: update workspace | 工作区同步 |
| `138ad25` | feat: update workspace | 工作区同步 |
| `fe0b184` | feat: update workspace | 工作区同步 |
| `00e48c4` | feat: update workspace | 工作区同步 |
| `8f50a35` | feat: update workspace | 工作区同步 |
| `4e87f8b` | chore: record the API 26 adaptation round | 基线/矩阵/能力守卫记录 |
| `ad32f69` | feat: update workspace | 工作区同步 |

风险：多为整树同步提交，单条 revert 影响面大；若需回退批次 A，应整批 revert 而不是逐条挑。

### 批次 B：文档/交付物合并（4 个，低风险）

| 提交 | 主题 |
| --- | --- |
| `fb9c0cb` | merge: bring r11-sync deliverables from agent branch |
| `8210173` | merge: bring rule identity B3 design doc from agent branch |
| `98552c8` | merge: bring R10 plan attachment from agent branch |
| `4e0dc73` | merge: record API 26 adaptation branch |

风险：均为合并提交，revert 需要 `-m 1`；内容以文档为主。

### 批次 C：规则身份与 MCP 双轨寻址（1 个，中风险）

| 提交 | 主题 |
| --- | --- |
| `a455329` | merge: bring UI render state optimization from agent branch |

风险：涉及 UI 渲染状态缓存；若设备上出现快照不刷新，回退点就是这条。

### 批次 D：Surge 兼容层（3 个，中风险，建议单独一批）

| 提交 | 主题 |
| --- | --- |
| `2ecb1ca` | feat(surge): add Surge rule/plugin compatibility layer |
| `dfbed7b` | feat(surge): wire requires-body guard and [MITM] decryption opt-in |
| `4a43d5a` | feat(surge): run header-only scripts before the body and serve embedded Map Local |

风险：新增 MCP 工具（45→51）、新文档种类（`request_surge.json`/`request_plugin.json`）。回退点：`2ecb1ca^`；回退后新增文档会被忽略而不是报错（加载器只处理已知种类），但仍建议同时回退 UI 表单。

### 批次 E：HTTP/2 头部阶段（1 个，中风险）

| 提交 | 主题 |
| --- | --- |
| `87e19cf` | feat(surge): header phase on HTTP/2 and header-phase body replacement |

风险：改的是 `runtime/protocol.cpp` 的转发主路径。回退点：`87e19cf^`（即批次 D 末尾）。

### 工作区（未提交，不属于 17 个）

R16 的代码与文档改动仍在工作区：`native-backend/src/runtime/native_backend.cpp`、`native-backend/src/runtime/protocol.cpp`、`native-backend/src/script/host.h`、`native-backend/tests/*`、`tool/ci_native.ps1`、`tool/check_surge_docs.py`、`docs/*`、`contracts/writers.md`。推送决策批准后，建议把 R16 另做一个提交再推送，而不是把 17 个提交与 R16 混在一起。

## 3. 推送建议（待批准）

1. 先推批次 A+B（11 个提交）：`git push origin master`，观察 CI/远端是否接受整树同步提交。
2. 再推批次 D+E（4 个）：这两批是本轮特性的主体，失败时单独 revert。
3. 批次 C 可随 A+B 一起推，但它改 UI 渲染缓存，出问题时的定位成本高于其余提交。
4. 不 force push，不 rebase 已推送历史；若远端拒绝，先拉取再合并，保持 17 个提交的可追溯性。

## 4. 阻塞项

1. 用户批准推送范围（全部 17 个 / 仅某几批）。
2. 完整门禁（含 HAP）绿并留日志；`review.md` R16 与状态表已写。
3. 若要求"先推再补 R16"，需用户明确接受远端在 R16 收口前处于中间状态。
