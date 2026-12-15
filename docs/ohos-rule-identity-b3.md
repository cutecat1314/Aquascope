# 稳定 rule id 评估与迁移方案（R11 档 B3）

日期：2026-12-14。状态：**仅评估与方案，未改代码、未改契约文件、未改存储格式、未新增 MCP 工具**。
基线：`3bdc24b`（见 §1）。约束：23 UI 方法 / 42 features / 13 operations / 43 MCP 工具 / 22 条存储路径 / 106 个错误码保持不变；不读签名材料（`.sign/**`、根 `ohos/build-profile.json5`）。
本文回答：**用稳定 rule id 取代数组索引寻址，是否值得做、怎么做、先决条件是什么、代价与回滚路径在哪**。

## 0. 结论摘要

| 判断项 | 结论 |
| --- | --- |
| 是否建议做稳定 id | **建议做，有条件**：独立立项分三期，且**排在 P0（UI 版本校验）之后**，不与任何其它契约变更同窗 |
| 立刻可做（P0） | UI 编辑器写请求携带 `revision`；不改存储、不改工具 schema、文案已存在（`rules_changed` 已本地化） |
| 主方案（P1/P2） | 存储条目加可选 `id` + 启动一次性回填 + `id`/`index` 双轨寻址；`index` 永不删除 |
| 明确不做 | 删除 `index`、per-rule revision、`id` 进入 sidecar 命名、`id` 作为排序键 |
| 收益边界（重要） | `id` 解决“改错对象”，**不**解决“字段被覆盖”（需 revision），**也不**解决“多实例互写”（已被单写者租约排除） |
| 最大风险 | 升级时一次性迁移写文件 + 一次 `revision` 跳变；与并行中的 B1（zip 导出接线）改同一批文件 |
| 规模 | P0=S；P1=M；P2=M；P3=S（判据见 §9） |
| 前置条件 | 6 条，见 §10 |

一句话：**稳定 id 是“对象身份”层，和现有的“互斥”层（写租约）、“版本”层（`expected_revision`）正交；它不能替代任何一层，也不该被当成并发写问题的通用解。**

## 1. 基线与判据限制

- `git fetch` 后可取到 `3bdc24b`；`master`、`origin/master`、当前 `HEAD` 三者一致，均为 `3bdc24b`。任务指定的备选基线 `ab987ab` **在本仓库不可解析**（shallow 克隆，`git cat-file -t ab987ab` 报 `Not a valid object name`），因此本文以 `3bdc24b` 为基线，**无法给出与 `ab987ab` 的差异**。
- 与 `PLAN_ROUND11.md` 自述有一处不一致：该文件 §四称档 A1 已完成、`contracts/errors.json` 为 109；本检出实测 **106**，且 `platform_state_unconfirmed` / `platform_operation_busy` / `runtime_closed` 在 `contracts/` 与 `NativeUiErrors.ets` 中均不存在。即 **A1 改动不在此基线**。不影响 B3 结论，但引用 R11 数字时以本文实测为准。
- 本沙箱 `which` 只有 `node`，无 `pwsh` / `cmake` / `g++` / `powershell`，无 DevEco SDK、无设备。因此：
  - 已执行且通过的判据只有生成物检查：`python3 tool/contract_extract.py --check`（退出 0）、`python3 tool/storage_inventory.py --check`（退出 0）。
  - `python3 tool/audit_coverage.py` 输出 `blocking: 1`、`integration_errors: 1`（`production_regression_evidence_missing`，缺 CTest 产物 `build/native-host/regression.xml`）；其 `unverified: 0` 是本检出缺少 trace/baseline 文件的假象，**不能**视为审计通过。
  - 未运行 CTest、Node 全量、Debug/Release HAP、设备验收。本文中“实现后会怎样”的判断全部是**代码路径推断**，不是运行证据。

## 2. 现状：索引就是身份

| 层 | 现状 | 证据 |
| --- | --- | --- |
| 存储 | 5 类 MCP 规则文档为 `{"enabled":bool,"list":[...]}`，条目只有业务字段，无 `id` | `native-backend/src/runtime/native_backend.cpp:87-92`（路径）、`312-316`（原样读取，不裁剪条目） |
| 优先级 | 数组顺序即首匹配优先级，重排即改生效结果 | `native-backend/src/interceptors/rewrite.cpp:438-461` |
| 读取 | `list_rules` 给每条摘要写入 `index` | `native-backend/src/mcp/rules.cpp:680-685` |
| 定位 | `Item(kind,index)`；`Remove` 用 `erase(begin()+index)`；`Update` 用 `target_index` 移动 | `native-backend/src/mcp/rules.cpp:630-655`、`747-751`、`796-814` |
| 详情 | `get_rewrite_detail` / `get_script_detail` 回 `index` | `native-backend/src/mcp/rules.cpp:830-847`、`852-866` |
| 版本 | `expected_revision` 可选，比对全局 `version_`，不一致即 `rules_changed` | `native-backend/src/mcp/dispatcher.cpp:1523-1541` |
| 事务 | 一次规则写入 = 多文档原子提交 + `.native-state.json` `version+1` | `native-backend/src/runtime/native_backend.cpp:773-862` |
| UI | 编辑器用 `selected`（整数）+ `item`（字符串化下标）定位 | `native-backend/src/runtime/editor.cpp:61-73`、`252-264`、`285-289`；`ohos/entry/src/main/ets/nativeui/NativeRulePage.ets:39-57` |
| sidecar | 内容寻址（`rewrite/<sha256>.json` 等），与条目身份无关 | `native-backend/src/runtime/native_backend.cpp:788-813` |
| 已有稳定键先例 | `hosts` 用 pattern；`environments`、`client_certificates` 用 `id` | `contracts/rule-schema.json`（`required` 字段） |

结论：**只有 5 类 MCP 规则（block / breakpoint / map / rewrite / script）是纯下标身份**；其它规则类已用 pattern 或 id。

## 3. 风险建模：什么情况下会“指错对象”

| 场景 | 是否真实 | 触发路径 | `id` 能否解决 | `revision` 能否解决 |
| --- | --- | --- | --- | --- |
| S1 UI 保存改到别的规则 | **真实**（不需要并发） | 规则页点开第 2 条 → 期间 MCP 删除第 1 条 → 用户保存，写到原第 3 条。UI 保存无任何版本校验 | 能 | 能（但 UI 目前不带） |
| S2 MCP 拿旧 index 再写 | **真实** | `list_rules` 取 index 后，另一调用删除了前面的条目，再用旧 index 写 | 能 | 能（若客户端带） |
| S3 客户端不带 revision | **真实** | `expected_revision` 是可选参数，省略即保留旧行为（`SKILL.md:80`） | 能 | 不能（未提供） |
| S4 外部恢复 / 备份回滚 | **真实但低频**，未做双进程实验 | 直接改 SupportRoot 改变条目顺序或数量；`revision` 还可能回到旧值（ABA，见 `docs/ohos-rule-semantics-p2.md` §2.2） | 部分能（若备份保留 `id`，同 id 仍指向同一条） | 不能 |
| S5 两个 App 实例并发写 | **不成立** | `LeaseSet` 在构造时独占 8 组 OS 锁，第二实例初始化直接失败（`write_conflict`） | 不改变该行为 | 不改变 |
| S6 VPN 扩展进程写规则 | **不成立** | `VpnTunnelAbility` 是独立进程，只读 `cacheDir` 参数并写 VPN 状态文件，不触及规则存储 | 不涉及 | 不涉及 |

因此需要校正原命题：**“并发与跨进程下指错对象”在当前实现中主要是“同进程内跨调用交错（UI↔MCP、MCP↔MCP）”与“外部文件改动”，不是两个写者真正并发。** 这个校正直接决定收益上限与优先级（见 §5.2）。

## 4. `id` 设计

### 4.1 形态与生成

- 形态：`<prefix>_<32 hex>`，前缀 `blk` / `bkp` / `map` / `rwt` / `scr`，总长 36，字符集 `[a-z0-9_]`。理由：
  - 满足 `IsSafeIdentifier`（≤64、`[A-Za-z0-9._-]`，`native-backend/src/storage/rule_store.cpp:11-22`）；
  - 满足 ArkTS 校验（`item.id` ≤128 且类内唯一，`ohos/entry/src/main/ets/nativeui/NativeAdvancedModels.ets:101-105`）；
  - 前缀让“把 id 贴到别的工具”时能被快速识破。
- 随机源：`RAND_bytes`（已在 `native-backend/src/runtime/native_backend.cpp:33-44` 使用），128 bit。**不使用**时间戳或单调计数器：
  - 时间戳会暗示顺序，而顺序的唯一权威是数组位置；
  - 计数器需要额外持久状态，外部恢复后会重号。
- 生成点唯一：native 侧新入口（Create / Import / 迁移回填）。UI 不生成；`create_*` 不广告 `id`，客户端若传则忽略（与现有“未知属性被允许”一致）。
- 唯一域：类内唯一（工具按类分发，`update_block` 只查 block 文档）；128 bit 随机使跨类碰撞也可忽略。
- 运行期校验：`^[a-z]{3}_[0-9a-f]{32}$`；非法或重复按 §4.3 修复。

### 4.2 持久化位置与字段兼容

- 落点：现有 5 个规则文档条目的 `id` 字段，**不新增存储路径**（22 条不变）。
- 为什么安全：
  - 这 5 个文件在契约里是 `unknown_field_policy: preserve`（`contracts/storage-paths.json` 各规则条目）；
  - 生产加载走 `ReadDocument` 原样解析（`native-backend/src/runtime/native_backend.cpp:312-316`），提交时 `CommitDocuments` 只增删 sidecar 引用字段（`788-815`），不会丢弃未知字段；
  - 带裁剪/校验的 `LoadRuleDocument` 只被 `native-backend/tools/shadow_dump.cpp:78` 与测试使用，**不在生产路径**。
- 不变的部分：sidecar 仍按内容哈希命名（`788-813`）；`id` 不进文件名，也不改变“内容相同的两条规则共享 sidecar”的现状。
- 不能进 `required`：若把 `id` 加进 `contracts/rule-schema.json` 的 `required`，旧文件（无 `id`）会被判非法。它必须是“可选字段 + 迁移后自动出现”。

### 4.3 迁移算法（推荐：启动一次性回填）

1. 执行位置：`LoadRules` 之后、`engine_.Apply` 之前（现状顺序为 `native_backend.cpp:176` → `230`，MCP 在 `306-309` 才启动，窗口合适）。
2. 逐类逐条判定：`id` 缺失 / 非字符串 / 不匹配正则 / 类内重复 → 生成新 `id`（重复时只改后者）；记录是否有改动。
3. 有改动 → 把 5 类文档作为**一次** `CommitDocuments` 提交（单事务、`version+1`、`.bak` 与 journal 由 `storage::PrepareTransaction` 生成，`native-backend/src/storage/transaction_store.h:37-47`）。
4. 无改动 → 不写文件、不涨版本（幂等；正常启动零成本）。
5. 提交失败 → **不阻断启动**：内存保留已分配的 `id`，但不对外输出、不按 `id` 寻址（降级为现状），并记入审计。理由：规则存储可用性优先于 `id` 可用性。
6. 版本跳变：升级后首次启动 `revision + 1`，持有旧 revision 的客户端会收到一次 `rules_changed`。必须在 `SKILL.md:80` 写明“升级迁移会使 revision +1”，避免被当成真实并发冲突。

**不选“惰性回填”**（只在下次写入时补 `id`）：首次写入之前 `list_rules` 拿不到稳定 `id`，`id` 寻址不可用；若只做内存合成 `id`，重启后 `id` 变化，违背“稳定”定义。

### 4.4 回滚

| 层级 | 做法 | 依据 |
| --- | --- | --- |
| R1 旧构建回退（首选） | 直接装回旧包；旧代码把 `id` 当未知字段原样保留，功能不受影响 | §4.2 证据链 |
| R2 事务级 | 迁移提交失败由 `.bak` + journal 自动回滚；崩溃后 `RecoverTransactions` 收尾 | `native-backend/src/storage/transaction_store.h:37-47`；`transaction_store.cpp:186-200`、`238-282`、`335` |
| R3 字段清理（可选） | 离线脚本删除 `item.id`；**不作为 MCP 工具**，不进 `contracts/` | 无运行时依赖 |
| 不可逆点 | 无：`id` 不参与匹配、优先级、sidecar 命名或运行时表构建 | `native-backend/src/interceptors/rewrite.cpp:438-461` |

注意 R1 的前提是“旧构建不裁剪未知字段”，而这条前提本身需要一次**实测**（旧包 + 新数据启动、编辑、保存、再升级）才算证据；本轮无设备，只能给代码推断。

## 5. 对 MCP 工具与 `expected_revision` 的影响

### 5.1 输入 schema（24 个规则工具中 13 个变化，工具总数不变）

| 工具组 | 现状 | 改后 | 备注 |
| --- | --- | --- | --- |
| 6 个 `update_*` | `index` 在 `required` | `required` 改为 anyOf `[id]` / `[index]` | `native-backend/src/mcp/surface.cpp:154-157` |
| 2 个 `get_*_detail` | `index` 在 `required` | 同上 | 同上 |
| 5 个 `remove_*` | anyOf `[index]` / `[enabled]` | anyOf `[id]` / `[index]` / `[enabled]` | `surface.cpp:160-171` |
| 6 个 `create_*` | — | 输入不变（不广告 `id`），**结果**新增 `id` | `rules.cpp:715-728` |
| 24 个规则工具 | 均有 `expected_revision`（`surface.cpp:144`） | 不变 | `test_mcp_http.cpp:604-610` 已固定该断言 |

- `required` 不能继续保留 `index`，否则客户端必须传一个可能已过期的位置，等于没做。
- 同时给 `id` 与 `index` 且指向不同条目 → `invalid_argument`（一致性检查先于任何字段合并）。
- `list_hosts` / `add_host` / `remove_host` / `set_hosts_enabled` 不变：pattern 已是稳定键。

### 5.2 与 `expected_revision` 的关系：语义不变，但要讲清收益边界

- `expected_revision` 仍是**全局配置文档版本**（`native_backend.cpp:166-168`、`820-823`、`856-860`）。本文**不建议**改成 per-rule 或 per-kind（成本见 `docs/ohos-rule-semantics-p2.md` §2.3）。
- 关键事实：**在同一进程内，`expected_revision` 匹配就意味着自读取以来没有提交发生**，因此原来的 `index` 仍指向同一对象。也就是说：**已经正确使用 `expected_revision` 的客户端，`id` 的安全增量接近 0**。
- `id` 的真实增量只有四处：
  1. 不带 `revision` 的客户端（可选参数，旧行为被明确保留）；
  2. UI 编辑器（当前完全没有版本校验）；
  3. 外部恢复 / 备份导致的顺序变化与 revision ABA；
  4. 未来若放开单写者租约，多写者合并需要对象身份。
- 二者正交，组合矩阵：

| 场景 | 仅 `index` | `index`+`revision` | 仅 `id` | `id`+`revision` |
| --- | --- | --- | --- | --- |
| 前序条目被删（位移） | 改错对象 | 拦截 | 命中正确对象 | 命中正确对象 |
| 目标已被删除 | 越界或改错 | 拦截 | `rule_not_found` | `rule_not_found` |
| 同一目标被他人改字段 | 覆盖（丢更新） | 拦截 | **仍覆盖（丢更新）** | 拦截 |
| 外部恢复旧备份 | 可能改错 | 可能误判（ABA） | 同 id 仍正确 | 同 id 仍正确，但版本可能回退 → 需重启/后续单调守卫 |

结论：**`id` 与 `revision` 都不能互相替代**。要兑现完整收益，必须两者并用，并且 UI 也必须带 revision —— 这就是 P0。

### 5.3 结果字段

| 工具 | 新增/保持 |
| --- | --- |
| `create_*` | `{"created":true,"id","index"}` |
| `update_*` | `{"updated":true,"id","index","from_index"?}` |
| `remove_*` | `{"removed":true,"id","index"}` |
| `get_*_detail` | `{"id","index",...}` |
| `list_rules` | 每条摘要新增 `id`，与 `index` 并存 |

位置字段语义不变：`index` 是当前零基位置，`target_index` 是“更新后的最终位置”（`SKILL.md:82`），`id` 不改变这两者，也不承担排序含义。

### 5.4 错误码（需要契约批准）

- 建议新增 `rule_not_found`，`retriable: false`（同样的 `id` 重试不会成功，客户端应重新 `list_rules`）。
- 不能复用 `invalid_index`：语义不同（越界 vs 已删除），否则客户端无法区分“参数写错”与“对象已消失”。
- 契约影响路径：`contracts/errors.json` 由 `contracts/baseline/ui-errors.json` + `core.cpp` 的 `PP_E_*` 扫描生成（`tool/contract_extract.py:91-98`）。**MCP 规则错误码若不进 baseline 就不会出现在 `errors.json`**——现状 `invalid_index`、`url_required`、`host_not_found` 均不在其中，可自查。因此要“可治理”就必须进 baseline，总数 106 → 107；若决定不进，必须在 `SKILL.md` 明确该码不在稳定契约内。
- 定位参数冲突沿用 `invalid_argument`（`baseline` 已有），不新增码。

## 6. `index` 与 `id` 并存的兼容策略

### 6.1 三期开关

| 期 | 行为 |
| --- | --- |
| P1 只输出 | `list_rules`/detail 输出 `id`；写入工具**只接受** `index`；`id` 供客户端缓存与日志 |
| P2 双轨 | 写入与 detail 接受 `id`，`index` 保留；冲突 → `invalid_argument`；未命中 → `rule_not_found` |
| P3 文档降级 | `index` 在 `SKILL.md` 标注为“位置快照，推荐仅用于展示与排序”，**不删除** |

### 6.2 解析顺序（P2）

1. 先做现有类型/取值校验（`ValidateRuleArguments`，`native-backend/src/mcp/rules.cpp:134-225`）。
2. `id` 存在 → 类内查找；同时存在 `index` → 必须解析到同一条，否则 `invalid_argument`。
3. 只有 `index` → 现状路径（含 `target_index` 移动）。
4. `remove_*` 保留 `enabled` 全类开关分支（`rules.cpp:739-744`）。

### 6.3 客户端 / 服务端矩阵

| | 旧服务（无 `id`） | 新服务（有 `id`） |
| --- | --- | --- |
| 旧客户端（只发 `index`） | 现状 | 行为不变（`index` 仍受支持） |
| 新客户端（优先发 `id`） | 需回退到 `index`：先 `list_rules` 检查是否返回 `id` | 全部能力可用 |

### 6.4 UI 侧：可以做到 ArkTS 零改动

- `NativeRulePage` 只把 `NativeEditorItem.id` 当**不透明字符串**回传，并且同时带 `selected` 与 `item`（`NativeRulePage.ets:39-57`）；native 的 `Selection()` 现在只把数字串解析成下标（`editor.cpp:61-73`）。
- 因此把 `Item()` 的 id 改为稳定 id（`editor.cpp:286`）+ 让 `Selection()` 支持 `id`→位置解析，**ArkTS 侧无需修改**；`selected` 仍回整数，`ForEach` 的 key 仍唯一。
- **必须显式保留的一处**：UI 保存是整条替换（`native-backend/src/interceptors/rule_crud.cpp:84-104`）。若表单 JSON 里没有 `id`，`id` 会被抹掉。因此 `Update` 必须强制保留原 `id`、忽略 payload 中的 `id`。这是本方案最容易漏、也最致命的一点（否则每次保存都会换 id，“稳定”名存实亡）。
- `environment` 已有 `id`（`environment-<ms>`，`editor.cpp:300-303`）语义相近但生成方式不同；建议 P2 起新条目统一到同一生成器，**不改已有值**（全仓库无对 `environment.id` 的外部引用，可安全并存）。

## 7. 并发与多实例

| 层 | 机制 | `id` 是否改变它 |
| --- | --- | --- |
| 进程内互斥 | `control_`（recursive mutex）串行化 `CallMcp` 与编辑器写入（`native_backend.cpp:948`、`732`、`775`）；MCP HTTP 线程与 UI 线程互斥 | 否；`id` 只消除“跨调用对象歧义” |
| 字段级丢更新 | UI 保存整条替换（`rule_crud.cpp:98`） | **否**；`id` 正确 ≠ 不丢更新，仍需 revision |
| 多实例互斥 | `LeaseSet` 独占 8 组锁（`native_backend.cpp:49-73`；`write_coordinator.cpp:200-263`），第二实例初始化失败 `write_conflict`；`RecoverStaleLocks` 处理残留（`327-348`） | 否 |
| VPN 扩展进程 | 独立进程，仅共享 VPN 状态文件（`ohos/entry/src/main/module.json5:44-50`；`vpn/VpnTunnelAbility.ets:25-35`；`vpn/VpnState.ets:15-16`） | 否 |
| 外部写入 | 锁不参与、无文件监听；下一次提交以内存快照整体重写 | 部分：恢复后同 `id` 仍指向同一条，但内容冲突仍需 revision / 重启 |

保持的结论：三层各管一件事——**租约管“谁能写”，`revision` 管“自读取后有没有变”，`id` 管“写的是哪一条”**。若未来要放开单写者，必须先补“多写者合并 + revision 单调性守卫”，`id` 只是必要条件之一。

## 8. 迁移成本与风险

### 8.1 实现阶段改动面（本轮不做，仅供估算）

| 文件 | 改动 | 规模 |
| --- | --- | --- |
| `native-backend/src/runtime/native_backend.cpp` | 迁移入口、`id` 生成调用；提交路径不变 | ~80–120 行 |
| `native-backend/src/mcp/rules.cpp` | `MakeItem`/Create、Update、Remove、Detail、ListRules、`id` 解析 | ~120–160 行 |
| `native-backend/src/mcp/surface.cpp` | 13 个工具 schema 的 anyOf 与属性 | ~40–60 行 |
| `native-backend/src/runtime/editor.cpp` | `Selection()` 支持 `id`、`Item()` 输出 `id`、Update 保留 `id` | ~20–30 行 |
| `native-backend/src/interceptors/rule_crud.cpp` | `Update` 保留 `id`、`Import` 去重/回填 | ~20 行 |
| `native-backend/src/storage/rule_store.cpp` | `id` 校验/去重辅助 | ~30 行 |
| 新增 id 生成器（`common` 或 `storage`，需可注入以便 CTest 确定性） | — | ~40 行 |
| 测试：`test_mcp_tools.cpp`、`test_mcp_http.cpp`、`test_native_backend.cpp`、`test_rule_store.cpp`、`test_crud.cpp` | 新增用例 | ~15–20 个 |
| 文档：`SKILL.md`（50/56/80/82/84）、`README_OHOS.md`、`docs/README.md` | 措辞 | 小 |
| 契约基线：`contracts/baseline/ui-errors.json`（+1 码）、`contracts/baseline/storage.json` 的 rule-schema（可选字段声明） | 手工 | 小 |
| 生成物：`mcp-surface.json`、`ui-methods.json`、`errors.json`、`tool-operations.json`、`feature-actions.json` | 全部刷新（源文件哈希写在每个产物里，`tool/contract_extract.py:120-129`） | 小，但重生成前 `--check` 必红 |

### 8.2 风险表

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| 迁移半途崩溃 | 规则文档不一致 | 走 `CommitDocuments` 单事务 + `.bak`/journal；失败降级为无 `id` |
| UI 保存抹掉 `id` | 每次保存换 `id`，稳定性名存实亡 | `Update` 强制保留原 `id`，并补专门负例 |
| 重复 `id`（外部合并/恢复） | 寻址歧义 | 加载期去重（保留前者、后者重生成）+ 记录 issue |
| 升级后一次 `revision+1` | 客户端误报冲突 | `SKILL.md:80` 明示；提示“升级迁移”而非“并发修改” |
| 契约哈希漂移 | `--check` 红、评审成本上升 | 与 B1/B2 串行，不在同窗改 `surface.cpp` / `native_backend.cpp` |
| 既有测试假设 `index` | 回归面大（`test_mcp_tools.cpp` 有 117 处 `index` 断言） | 保留 `index` 语义 → 旧断言继续有效；`id` 用例独立新增 |
| 把 `id` 当排序键 | 优先级错乱（首匹配被改） | 文档明确“数组顺序是唯一优先级来源”，`id` 不参与排序 |
| `environment.id` 混用 | 语义漂移 | 不改已有值；仅新条目使用统一生成器 |

### 8.3 与并行工作的冲突（必须串行）

同事正在做 zip 导出接线（B1），会改 `native-backend/src/mcp/surface.cpp`（若扩展 `exportHar` 语义）、`native-backend/src/runtime/native_backend.cpp`、`contracts/*` 与 `test_mcp_http.cpp`。B3 的实现窗口必须与 B1 串行：先合一方、重生成契约、再动另一方；否则哈希与评审互相踩踏。

## 9. 分期与判据

### P0（前置，S）：UI 编辑器带版本校验

- 改动：`editor.cpp` 规则分支读取请求中的 `revision`，与 `version_` 比对；不一致返回既有 `rules_changed`（已在 `baseline`，`retriable: true`，且 `NativeUiErrors.ets:115` 与三语文案已存在）。
- 判据：主机用例覆盖“UI 读到旧版本 → 保存被拒且不落盘”；不改存储、不改工具 schema、不新增文案。
- 退出条件：S1 场景在用例中可复现并已被拦截。

### P1（`id` 可观测，M）：生成 + 迁移 + 只读暴露

- 改动：`id` 生成器、启动一次性回填、`list_rules`/detail 输出 `id`；写入仍只收 `index`。
- 判据：
  - 迁移幂等：二次启动不写文件、不涨版本（对比 `.native-state.json` 与文件 mtime）；
  - 首次升级：`revision` 恰好 +1；
  - 旧客户端行为逐字节不变（`index` 路径回归通过）；
  - `contract_extract.py --check` 在重生成后退出 0。
- 退出条件：**不要单独发布 P1**——只输出不接受 `id` 时收益接近 0。

### P2（双轨寻址，M）：接受 `id` + 错误码 + UI 切换

- 改动：update/remove/detail 接受 `id`；新增 `rule_not_found`；结果补 `id`；UI 的 `item.id` 改为稳定 `id`（native 解析，ArkTS 零改动）。
- 判据：
  - 目标删除后按 `id` 写 → `rule_not_found`；`id`+错误 `index` → `invalid_argument`；
  - 移动后 `id` 不变，`index`/`from_index` 语义不变；
  - UI 保存不再误改对象（需设备/模拟器走查；无设备则标 `unverified`，不得声称通过）。
- 退出条件：契约计数 23/42/13/43/22 不变、错误码 106 → 107、`audit_coverage.py` 的 `blocking` 归零需 CTest 证据。

### P3（文档降级，S）

- 改动：`SKILL.md` 标注 `index` 为位置快照；评估是否提供离线清理脚本（**不立项、不新增 MCP 工具**）。
- 判据：无代码行为变化；仅文档。

## 10. 建议与前置条件

**建议做**，但顺序与理由如下：

1. 若目标仅是“消除 UI/MCP 互相改错对象”，**先做 P0**：成本 S、不动存储、文案已存在，已能覆盖 §3 的 S1/S2。
2. `id` 的独有收益是 S3/S4（不带 revision 的客户端、外部恢复）与未来多写者；兑现它需要 P1+P2，规模 M。
3. 只做 P1 不同步 P2 没有意义；P3 只是文档。
4. 若工期与风险预算有限，**推荐只做 P0 并把 P1/P2 挂到独立立项**；这是本评估的底线建议。

前置条件（全部满足再开工）：

1. **契约变更批准**：`contracts/baseline/ui-errors.json` +1 码、`contracts/baseline/storage.json` 的 rule-schema 声明、5 个生成物重生成。
2. **与 B1 串行**：`surface.cpp`、`native_backend.cpp`、`test_mcp_http.cpp`、`contracts/*` 不能同窗并行修改。
3. **Windows 自托管 runner 可用**：`tool/ci_native.ps1` 全量（CTest、Node、API 26 Debug/Release HAP、功能审计）。
4. **可安装的 API 26 设备或模拟器**：用于 UI 编辑器走查；否则 `id` 的 UI 收益只能标 `unverified`。
5. **迁移/回滚演练**：用真实旧数据（含 map/rewrite/script 三类 sidecar）演练“迁移 → 旧包回退 → 再升级”。
6. **明确 `rule_not_found` 是否纳入稳定契约**：决定 `errors.json` 106 → 107 与是否需要三语文案。

## 11. 复现与证据

```sh
git rev-parse master origin/master HEAD   # 三者均为 3bdc24b
git cat-file -t ab987ab                   # 失败：不可解析（shallow）
python3 tool/contract_extract.py --check  # 退出 0
python3 tool/storage_inventory.py --check # 退出 0
python3 tool/audit_coverage.py            # blocking:1（缺 build/native-host/regression.xml）
grep -n '"index"' native-backend/src/mcp/rules.cpp
grep -n 'target_index\|expected_revision' native-backend/src/mcp/surface.cpp
grep -rn 'LeaseSet\|write_conflict' native-backend/src/runtime
grep -rn 'selection\|selected' native-backend/src/runtime/editor.cpp
```

代码定位（供评审复核）：`native-backend/src/mcp/rules.cpp:134-225`、`351-423`、`630-655`、`663-690`、`697-729`、`731-756`、`758-825`、`827-866`；`native-backend/src/mcp/surface.cpp:88-93`、`123-171`、`199-290`；`native-backend/src/mcp/dispatcher.cpp:1523-1558`；`native-backend/src/runtime/native_backend.cpp:21-26`、`33-44`、`49-73`、`87-92`、`166-168`、`176`、`230`、`306-316`、`773-862`、`863-907`、`948-997`；`native-backend/src/runtime/editor.cpp:61-73`、`219-337`；`native-backend/src/interceptors/rule_crud.cpp:84-203`；`native-backend/src/storage/rule_store.cpp:11-22`、`61-161`；`native-backend/src/storage/transaction_store.h:37-47`；`native-backend/src/runtime/write_coordinator.cpp:200-263`、`327-348`；`ohos/entry/src/main/ets/nativeui/NativeRulePage.ets:39-57`、`104-127`；`ohos/entry/src/main/ets/nativeui/NativeAdvancedModels.ets:101-105`；`ohos/entry/src/main/module.json5:44-50`；`ohos/entry/src/main/ets/vpn/VpnTunnelAbility.ets:25-35`；`ohos/entry/src/main/ets/vpn/VpnState.ets:15-16`；`SKILL.md:50`、`56`、`80`、`82`、`84`。
