# 规则语义判定（R10 P2）

日期：2026-12-14。状态：**仅判定，未实施**。
范围：`update_redirect` 的 no-op 语义、`revision` 粒度、规则定位与跨进程写入三项，以及批量启停/排序专用工具/试运行三项功能取舍。
约束遵守情况：契约仍为 23 方法 / 42 features / 13 operations / 43 MCP 工具 / 22 条存储路径；未改存储格式；未新增 MCP 工具；未改拦截器语义。本文所有结论均来自当前源码与静态/审计检查，**不代表已经实现改动**。

## 0. 判定摘要

| 项 | 结论 | 影响面 | 迁移成本 |
| --- | --- | --- | --- |
| 1 `update_redirect` 成功但无变更 | **建议改（先加可观测字段，错误码另议）** | MCP 客户端、重定向运行时、2 个用例文件、`SKILL.md` | S（加字段）／M（改成错误） |
| 2 `revision` 是全局配置文档版本 | **保持整体模型；建议改两处推进版本的行为** | MCP 乐观并发、UI 保存、HTTPS 开关、`.native-state.json` | S |
| 3a 数组索引、无稳定 rule id | **保持索引寻址（本轮）；补 UI 版本校验** | 编辑器保存、MCP 全部规则工具、规则存储与 sidecar | M（UI 校验）／L（稳定 id） |
| 3b 跨进程/多实例同写 SupportRoot | **保持单写者机制；建议改错误可观测性与外部写入检测** | `LeaseSet`、初始化失败路径、错误本地化、备份/外部写入 | S／M |
| 4 批量启停 | **不做**（不新增工具、不改 `update_*` 契约） | — | — |
| 5 排序专用工具 | **不做**（`target_index` 已覆盖） | — | — |
| 6 试运行 | **不做**（本版本） | — | — |

## 1. `update_redirect` 对不存在的 redirect operation

### 1.1 现状与代码路径

`update_redirect` 与 `update_rewrite` 在分发层是同一个实现：

- `native-backend/src/mcp/dispatcher.cpp:1441-1443`：两者都调用 `RuleUpdate(context, "rewrite", arguments)`。
- `native-backend/src/mcp/rules.cpp:758-825`：`RuleService::Update` 只要求 `index` 合法；`target_url` 是**可选**字段（`native-backend/src/mcp/surface.cpp:240-245` 只给它 `minLength:1`，未加入 `required`；`required` 只有 `index`，见同文件 `154-157`）。
- `native-backend/src/mcp/rules.cpp:511-521`：`target_url` 的落点是遍历 `items`，只对 `Text(operation, "type") == "redirect"` 的 operation 写入 `redirectUrl`；**没有任何匹配时直接跳过**。
- `native-backend/src/mcp/rules.cpp:815-824`：无论是否匹配到，统一返回 `{"updated":true,"index":...}`；`target_index` 未变化时也没有 `changed/applied` 一类字段。
- 分发层 `native-backend/src/mcp/dispatcher.cpp:1539-1550` 只补 `revision`，不会补充“是否真正变更”。

因此至少存在四种“成功但无变更”：

1. `{"index":0}`：只有索引，没有任何字段 → `updated:true`，规则不变。
2. `{"index":0,"target_url":"https://new/*"}`，但该规则的 `items` 为空或没有 `type=="redirect"` 的 operation → `updated:true`，规则不变。
3. operation 用别名 `op:"redirect"` 声明：校验与运行时都接受 `op`（`native-backend/src/mcp/rules.cpp:119-132`、`native-backend/src/interceptors/rewrite.cpp:329-332`），但 `target_url` 补丁只认 `type` → 不匹配、不写入。
4. 规则自身 `type` 不是 `redirect`，但 `items` 里恰好有 `type=="redirect"`：补丁会写进存储，运行时 `FindRedirect` 只挑 `rule.kind==kRedirect`（`native-backend/src/interceptors/rewrite.cpp:438-466`），`redirectUrl` 永远不会生效。

运行时还有第二层静默：`RewriteRedirect` 在规则内找不到启用的 redirect item 时返回空串（`native-backend/src/interceptors/rewrite.cpp:468-480`），即“规则命中了但什么都不做”。

### 1.2 现有评测为什么没发现

`native-backend/tests/test_mcp_tools.cpp:350-358` 只断言 `update_redirect` 返回 `ok`，从未断言 `redirectUrl` 变成新值，也没有“无 redirect operation”的负例。`tool/audit_coverage.py` 检查的是方法/工具/操作/存储计数与端口，不检查单个工具的结果字段语义。

### 1.3 影响面

- 调用方（AI 客户端或脚本）会向用户报告“已修改重定向”，但规则未变；随后 `get_rewrite_detail` 才暴露差异。
- 受影响工具：`update_redirect`，以及共享同一实现的 `update_rewrite`（同样接受空更新）。
- 受影响文件：`native-backend/src/mcp/rules.cpp`、`native-backend/src/mcp/surface.cpp`、`native-backend/src/interceptors/rewrite.cpp`、`native-backend/tests/test_mcp_tools.cpp`、`SKILL.md`。
- 不影响存储格式与工具计数：即使加返回字段，也仍是 43 工具、22 路径。

### 1.4 结论：建议改

推荐分两级，先做不破坏兼容的一级：

- **A（推荐先做，S）**：在 `Update` 的返回里增加 `changed:false`、`matchedOperations:0`（有变更时为 `true` 与匹配数），`get_rewrite_detail` 保持不变。同步补两个负例：只有 `index`、`target_url` 无匹配 operation；并补一个 `op:"redirect"` 别名用例，明确它是否应被 `target_url` 命中。
- **B（需契约评审，M）**：当显式提供 `target_url` 但没有匹配的 redirect operation 时返回 `redirect_operation_missing`；完全不提供任何可更新字段时返回 `invalid_argument`。这会把“成功”改为“失败”，属于可观察行为变更，必须同步 `SKILL.md` 与 MCP 客户端说明。

不建议让 `update_redirect` 自动创建 redirect operation：`create_rewrite` 允许 `operations` 为空（`native-backend/src/mcp/rules.cpp:403-410`），自动创建会改变“更新”与“创建”的边界，并掩盖调用方参数错误。

### 1.5 迁移成本

- A：约 1 个 C++ 文件 + 1 个测试文件 + 文档；无存储迁移、无契约哈希重生成。
- B：额外影响客户端错误分支与 `SKILL.md` 的“empty update `target_url` returns `invalid_argument`”表述；仍需确认是否把 `op` 别名纳入补丁匹配（否则 B 仍会漏判第 3 种情形）。

## 2. `revision` 是全局配置文档版本，不是规则版本

### 2.1 现状

- 版本来源：`native-backend/src/runtime/native_backend.cpp:166-168` 从 `.native-state.json` 的 `version` 读取，缺省 1，进程内保存为 `version_`。
- 递增点：`CommitDocuments` 在事务成功后写 `{"version": version_+1}`（`native-backend/src/runtime/native_backend.cpp:820-823`）并 `++version_`（同文件 `856-860`），随后 `SyncMcpRules()` 把 `mcp_rules_.set_revision(version_)`（`863-907`）。
- 读取点：`RuleService::revision()` 被分发层用于 `expected_revision` 比较（`native-backend/src/mcp/dispatcher.cpp:1531-1540`），成功结果统一加 `revision`（`1543-1558`）。
- 推进版本的非规则路径：
  - `SetConfig("https", ...)` 走 `CommitDocuments(documents_, ...)`（`native-backend/src/runtime/native_backend.cpp:739-746`），即代理/HTTPS 开关也会推进规则版本。
  - UI 规则页保存/删除/上下移/全局开关都走 `CommitDocuments`（`native-backend/src/runtime/editor.cpp:242-275`）。
  - UI 保存不做内容相等判断：`RuleCrud::Update/Move` 无条件 `Commit`（`native-backend/src/interceptors/rule_crud.cpp:95-158`），因此“内容完全相同的保存”也会推进版本；对比设置页有显式序列化比较（`native-backend/src/runtime/editor.cpp:876-885`）。
- 只有 MCP 路径在提交前做 `before/after` 序列化比较，未变化就不提交、不推进版本（`native-backend/src/runtime/native_backend.cpp:957-980`）。

### 2.2 影响

- 语义是“整个配置存储的版本”，不是“某一类规则的版本”。客户端持有 revision 时，任何一类的写入、以及 UI 的一次保存，都会让它过期。
- 误报冲突：用户在 UI 改了 block，MCP 客户端改 rewrite 会收到 `rules_changed`；`enable_ssl_proxying` 也会推进版本，从而让规则客户端误判规则被改。
- 无法区分“规则确实变了”和“别处保存了一次”。当前 `SKILL.md:80` 已如实写明这一点，所以这是**已文档化的粗粒度**，不是隐藏缺陷。
- 进程重启后版本从文件恢复，跨会话仍有意义；但若通过备份/外部工具把 `.native-state.json` 回退到旧值，下一次提交会重新使用已经用过的 revision，持有旧 revision 的客户端可能把新状态误认为“未变化”（ABA）。当前代码没有单调性校验。
- 版本还作为事务日志的 `base_version`（`native-backend/src/runtime/native_backend.cpp:841-855`、`native-backend/src/storage/transaction_store.cpp:238-282`），改成按类别版本会同时改动事务与恢复语义。

### 2.3 结论：保持整体模型，建议改两处行为

- **保持**：不引入 per-kind revision，不改 `.native-state.json` 结构。理由：那会同时改存储格式、事务 `base_version`、恢复流程与契约说明，成本远高于收益；而 `expected_revision` 的用途是“防止跨调用覆盖”，全局版本已经足够安全（只是偏保守）。
- **建议改 1（S）**：`SetConfig("https")` 改为只提交配置（复用 `CommitConfig`），不再重写全部规则文档，也不推进规则版本。影响：`enable_ssl_proxying` 不再让规则客户端误报 `rules_changed`；需要确认 `enableSsl` 变更与规则快照无耦合（`ConfigureProtocol` 已单独读取 `config_`）。
- **建议改 2（S）**：UI 规则保存/移动前做序列化比较，内容相同则跳过提交，与设置页行为一致。影响：去掉“同一内容保存也推进版本”的噪声。

### 2.4 迁移成本

两处都是内部行为调整：不改存储字段、不改 MCP 工具参数、不改契约计数。需要补的用例是“HTTPS 开关不推进规则 revision”“相同内容保存不推进 revision”，并同步 `SKILL.md:80` 的措辞。

## 3. 数组索引、稳定 rule id 与跨进程写入

### 3.1 现状：索引就是身份

- 存储里每类规则是数组，条目只有 `url/name/type/enabled` 等业务字段，没有 `id`（`native-backend/src/mcp/rules.cpp:351-423`）；`environment` 有 `id`，但不在 MCP 规则工具范围内。
- 读写都以零基下标定位：`Item(kind,index)`（`native-backend/src/mcp/rules.cpp:630-655`）、`Remove` 的 `erase(begin()+index)`（`731-756`）、`Update` 的移动（`794-814`）。
- 顺序即优先级：`RewriteTable::Find` 返回第一个匹配且启用的规则（`native-backend/src/interceptors/rewrite.cpp:438-461`），`MapTable::Find`、`BlockTable` 同样是线性首匹配。所以 `target_index`/上移下移改的是**生效优先级**，不只是展示顺序。
- 删除会使后续索引整体前移，`SKILL.md:50` 已提醒“先记录索引再删除”。
- UI 规则页用查询里的 `selected`/`item` 下标定位并直接保存（`native-backend/src/runtime/editor.cpp:61-73`、`232-258`），**没有版本校验**；如果期间 MCP 删除或移动了规则，保存会作用到另一条规则。MCP 侧至少有 `expected_revision`（可选）。
- sidecar 用内容哈希命名（`request_map/<sha256>.json`、`.aquascope/rewrite/<sha256>.json`、`scripts/<sha256>.js`，见 `native-backend/src/runtime/native_backend.cpp:788-813`），不是规则身份；相同内容的两条规则会共享同一文件。

### 3.2 影响

- 索引 API 简单、与 UI 列表天然一致，但“删除/重排后索引失效”必须由调用方自己重读；跨调用并发时，MCP 有可选保护，UI 没有。
- 稳定 id 能消除位移问题，但会牵动：条目结构（新字段）、导入/导出、sidecar 命名或引用、UI 选中项、MCP 参数（`id` 与 `index` 双轨兼容）、旧数据迁移与回滚，以及 5 个契约哈希的重生成。工具数量不变，但 `mcp-surface`/`ui-methods` 的输入描述会变。

### 3.3 结论：保持索引寻址；补 UI 版本校验；稳定 id 暂不做

- **保持**：本轮不改存储结构，不引入 `ruleId`。理由：迁移面覆盖存储、事务、导入导出、UI 与 MCP 双轨参数，属于 L 级改动；当前规则页有上移/下移与 `target_index`，MCP 有 `expected_revision`，已能在“先重读再写”的纪律下安全工作。
- **建议改（M）**：编辑器保存/删除/移动请求携带上一次读取的版本（可复用规则版本），不一致时返回可重试错误并让页面刷新，而不是静默写到位移后的下标。这是 UI 请求载荷变化，不改存储、不改工具计数。
- **若未来做稳定 id（L）**：必须先定义唯一性与生成时机（创建时生成、导入时保留或重建）、与 sidecar 的关系、以及 `index`/`id` 双轨的弃用窗口；并准备一次性迁移与回滚脚本。届时应单独立项，不与规则语义修补混在一起。

### 3.4 跨进程/多实例同写 SupportRoot

现状机制：

- `NativeBackend` 构造时创建 `LeaseSet`，对 config/rules/certs/prefs/history/favorites/remote/mcp 共 8 个资源组各取一把**进程生命周期内不释放**的 OS 独占锁（`native-backend/src/runtime/native_backend.cpp:49-73`；`native-backend/src/runtime/write_coordinator.cpp:200-229`）。
- 锁是非阻塞的：第二个写者拿到 `write_conflict`；同一协调器重复获取是 `busy`；epoch 过旧是 `stale_epoch`（`native-backend/src/runtime/write_coordinator.cpp:200-229`、`260-263`）。
- 残留锁文件在启动时按 pid 是否存活清理（`RecoverStaleLocks`，`327-348`）；正常释放时刻意不删除 inode（`231-244`）。
- 已有主机用例覆盖“同组第二实例冲突”“陈旧 epoch 拒绝”“残留锁文件需恢复后才能写入”（`native-backend/tests/test_write_coordinator.cpp:33-56`、`122-149`）。

结论与边界：

- **保持**单写者机制。它在进程层面消除了并发写导致的互相覆盖，比“多写者+合并”简单且可证明。
- **代价**是第二实例不是降级为只读/排队，而是**初始化直接失败**：`LeaseSet` 构造抛错 → `NativeBackend` 构造失败 → `NativeCore.initialize` 拿到错误串（`ohos/entry/src/main/ets/backend/native/NativeCore.ets:19-40`），`NativeUiStore.start` 把它直接显示为错误（`ohos/entry/src/main/ets/nativeui/NativeUiStore.ets:163-167`）。而 `write_conflict`/`stale_epoch` 目前**不在** `contracts/errors.json`，也没有 `NativeUiErrors` 分支，用户会看到原始标识符。
- **外部写入不受保护**：通过备份恢复、文件同步或调试工具直接改 SupportRoot 时，锁不参与；运行中没有文件监听，变化不会被发现，下一次提交会以内存快照覆盖外部改动（最后写者胜）。
- **建议改 1（S）**：把 `write_conflict`/`stale_epoch` 纳入错误契约与三语本地化，并在初始化失败文案中区分“另一个实例正在运行”与“数据损坏”。这会改 `contracts/errors.json` 与生成哈希，需要走契约变更流程。
- **建议改 2（M）**：在提交前比对关键文件的哈希/大小（或记录 `.native-state.json` 之外的 generation），发现外部变更时拒绝提交并提示重启，而不是静默覆盖。不改存储格式，但需要定义检查范围与性能上限。

## 4. 三项功能取舍

| 项 | 判断 | 理由 | 若未来要做的最小形态 |
| --- | --- | --- | --- |
| 批量启停 | **不做** | 已有类目级开关（`remove_*(enabled)`，`native-backend/src/mcp/rules.cpp:739-744`；`set_hosts_enabled`；编辑器 `save_global`）与逐条 `update_*(enabled)`。批量要么新增第 44 个工具，要么改 `update_*` 参数，都会动契约；还要定义“部分成功/全有或全无”，与现在“一次调用一次事务、一个 revision”相冲突。规则写入不是热路径，逐条调用足以覆盖现状。 | 若确有大规模导入后统一关闭的需求，用“先 `list_rules` 取索引与 revision，再逐条 `update_*`”的客户端脚本；只有在规则规模与调用次数被实测证明是瓶颈后，再评审批量参数 |
| 排序专用工具 | **不做** | `target_index` 已表达“更新后的最终零基位置”，`target_index==index` 是 no-op，移动结果返回 `index`+`from_index`（`SKILL.md:82`）；UI 有上移/下移（`native-backend/src/runtime/editor.cpp:259-264`）。专用排序要新增工具并定义比较键、稳定性、跨类目顺序，且排序会直接改变首匹配优先级（`rewrite.cpp:438-461`），误用代价高。 | 若要做，只做“按当前 URL/名称稳定排序”的显式操作，先预览新顺序与受影响的首匹配规则，再单次提交 |
| 试运行 | **不做** | 真正的试运行必须跑同一条拦截器链：脚本规则会在宿主执行 QuickJS 并允许 public-only `fetch`（`SKILL.md:72`），不是只读操作；只做 URL 匹配的“试运行”无法验证 operation 效果，容易给出错误安全感。接入 MCP 需要新工具（43→44）或新 operation（13→14），都属于契约变更。现有替代是主机 C++ 拦截器用例与一次真实捕获。 | 若要做，限定为“给定规则类别+索引+样本 URL，只返回是否命中、命中的首条规则与将要执行的 operation 列表”，明确不执行脚本、不发网络、不写存储；并单独评审契约 |

## 5. 未实施与未达成声明

- 本文不含任何代码、契约、存储或工具改动；撰写后重新运行 `python3 tool/contract_extract.py --check` 与 `python3 tool/storage_inventory.py --check` 仍退出 0。
- 本沙箱没有 `build/native-host/`、CMake/CTest、DevEco SDK 与设备，因此：
  - `python3 tool/audit_coverage.py` 当前输出 `blocking:1`、`integration_errors:["production_regression_evidence_missing"]`；原因是缺少 CTest 生成的 `build/native-host/regression.xml`，不是本轮引入的代码回归，也**不能**据此声称审计通过。
  - 该检出同时缺少 `.codeartsdoer/specs/ohos_native_backend/requirements-trace.md` 与 `reports/baseline.json`，所以 `unverified` 显示 0；规划中的 `unverified=11` 无法在本沙箱复现，本文不引用为已复现证据。
  - 未运行完整门禁、未构建 HAP、未执行 Node/CTest 全量用例、未做设备验收。
- 第 3.4 节的“外部写入覆盖”是基于“无文件监听 + 内存快照提交”的代码推断，未做真实双进程实验；`write_conflict` 的进程级行为有主机用例支撑，但未在真机多实例场景验证。

## 6. 复现命令

```sh
python3 tool/contract_extract.py --check
python3 tool/storage_inventory.py --check
python3 tool/audit_coverage.py            # 本沙箱期望 blocking:1（缺 regression.xml）
git grep -n "target_url" native-backend/src/mcp/rules.cpp
git grep -n "FindRedirect\|RewriteRedirect" native-backend/src/interceptors/rewrite.cpp
git grep -n "LeaseSet\|write_conflict" native-backend/src/runtime
```

代码定位（供评审复核）：`native-backend/src/mcp/rules.cpp:511-521`、`758-825`；`native-backend/src/mcp/dispatcher.cpp:1441-1443`、`1531-1558`；`native-backend/src/mcp/surface.cpp:154-157`、`240-245`；`native-backend/src/interceptors/rewrite.cpp:329-344`、`438-480`；`native-backend/src/runtime/native_backend.cpp:49-73`、`166-168`、`739-746`、`755-772`、`773-862`、`957-995`；`native-backend/src/runtime/editor.cpp:219-337`；`native-backend/src/runtime/write_coordinator.cpp:163-263`、`327-348`；`native-backend/tests/test_mcp_tools.cpp:350-358`；`native-backend/tests/test_write_coordinator.cpp:33-56`、`122-149`。
