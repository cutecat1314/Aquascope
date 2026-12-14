# Aquascope 后续规划（Plan R10）

生成日期：2026-12-14。依据：当前提交树（`08831f0`）、`review.md` R8/R9 段落、`PLAN_ROUND8.md`、`docs/ohos-device-acceptance-matrix.md`、今日合并 trae 分支的实际踩坑记录，以及 `tool/audit_coverage.py` 实跑。
本文件回答：**R9 之后还剩什么、先做什么、怎么判定做完**。

---

## 一、现状（R10 起点，2026-12-14 20:00 实测）

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| Git | `HEAD=08831f0`，`git status --porcelain` **0 条**，本地领先 `origin/master` **4 个提交（未推送）** | `git log`、`git rev-list --count` |
| 门禁 | 合并后完整门禁 `CI_EXIT=0`，`CI_TOTAL 94.50 s`：CTest **65/65**、Node **199/199**（fail 0）、material-policy PASS、API 20 `COMPAT_OK`（warnings=0、native=4）、Debug/Release HAP 构建 + 内容检查通过 | `build/ci-r8-merge2.log` |
| 审计 | `contract_mismatch=0`、`stale=0`、`blocking=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=48` | 本轮实跑 `python tool/audit_coverage.py` |
| 契约 | 23 方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径 | `contract_extract.py --check`、`storage_inventory.py --check` 退出 0 |
| 版本 | 应用仍 **1.0.1 / 1000001**；SDK `26.0.0.105 Release`、`target=260000026` | `ohos/AppScope/app.json5` |
| 设备 | **无设备**（`hdc list targets` = `[Empty]`） | 本轮实跑 |
| 新并入 | `8a0c04a` 快进合并 3 个 trae 提交（22 文件 +311/−99，ArkTS 页面与三语文案），`08831f0` 本地重生成 5 个契约哈希 | `git log --stat` |

> 门禁数字对应 `08831f0` 的源码内容；合并的 UI 改动只经过编译、标签测试与内容检查，**没有逐文件审查记录，也没有设备证据**。

---

## 二、分析：真正剩下的问题

### 2.1 契约哈希与工作区换行耦合（今天已实际打翻一次）

`tool/contract_extract.py:23` 直接对工作区文件做 `sha256(path.read_bytes())`。今天快进合并 trae 分支后，`--check` 立刻报 5 个契约 stale（`ui-methods`、`feature-actions`、`tool-operations`、`errors`、`mcp-surface`），本地重新生成才恢复；该分支的哈希是在另一套换行环境下生成的。

这不是一次性事故：**任何在不同换行环境（Linux runner、云端 agent）生成并推送的提交，都会让本机与 CI 的 `--check` 变红**。后果有两种，都很糟——要么每轮被迫重生成、制造噪声提交（本轮已发生），要么有人开始把 `--check` 失败当"可忽略"。

修法明确、风险低：哈希前把 CRLF 归一化为 LF（或统一走 `git hash-object`），一次性重新生成全部契约，并加"同一内容在 CRLF/LF 两种工作区哈希一致"的回归测试。**这是唯一"已经造成实际返工"的工程问题，应排第一。**

### 2.2 门禁对并发构建/文件占用不健壮

今天首轮门禁 `build/ci-r8-merge.log` 在 `SignHap` 阶段失败：

```text
Failed to delete the file: ...\ohos\entry\build\default\intermediates\default\temp\signConfigCheckJson.json
```

重跑即通过。同一台机器上可能同时存在 IDE、其他 agent 会话或残留 hvigor 进程，占住临时文件就会让整轮门禁判红，且错误信息与"代码有问题"无法区分。修法：构建前清理该 temp 目录、对 `Failed to delete the file` 做一次重试并保留首次日志；或在检测到并发 hvigor 时早失败并明确提示"环境占用，非代码失败"。**判红成本高、修复成本低。**

### 2.3 刚并入的 UI 改动未经审查

3 个 `feat: update workspace` 提交没有 review 记录，且引入了一个需要确认的拷贝语义：

- `NativeAdvancedModels.ets:36-46` 新增 `NativeEditorResult.snapshot()`，逐字段赋值——`fields`、`actions`、`items` 是**共享引用**，不是深拷贝；原实现是 `JSON.parse(JSON.stringify(...))` 再回填 `fields`。
- `NativeToolPages.ets` 的 `switchMode` 只在 `output.length > 0` 时清空输出；`NativeScriptPages.ets`、`NativeHistoryPage.ets` 也有行为改动。
- 现有 Node 测试只做静态标签/资源断言（`test/ohos_native_ui_labels_test.cjs` 247 行，读源码匹配 `case '...'` 与 `$r('app.string.*')`），**没有任何用例覆盖 `snapshot` 或 `switchMode`**。

风险不是"一定错了"，而是**把未审查的代码当已验收**：门禁绿只说明能编译、字符串齐、包结构对。

### 2.4 MCP 规则语义遗留（判定为主，不施工）

R9 阶段 B 明确留了三件事：`update_redirect` 对不存在 redirect operation 的"成功但无变更"语义；`revision` 是全局配置文档版本而非规则版本；规则仍用数组索引、没有稳定 rule id，也不解决跨进程/多实例同写一个 SupportRoot。批量启停、排序专用工具、试运行同样未做。

这些都属于**契约或存储变更**，需要先出结论与影响面，获批后再动。本轮只做判定。

### 2.5 设备验收 11 项（blocked）

`5.1 / 5.2 / 5.3 / 5.4 / 5.5 / 5.6 / 5.7 / 5.10 / 5.13 / 5.14 / 5.16` 全部 `unverified`，`hdc list targets` 为空。没有设备时能做的只有两件事：把 runbook 写成"设备一插上就能一条命令跑"的形式，以及把 5.10 的字节比对路径（应用内 `files/exports/` 导出后比对，或 picker 返回 URI 回读）先定下来。**不得用主机结果替代，也不得手改 `unverified`。**

### 2.6 文档口径滞后

`expected_revision`、`target_index`、`platform_state_unconfirmed` 目前只出现在 `SKILL.md` 与 `review.md`；`README_OHOS.md` 和 `docs/` 索引没有同步。外部读者（尤其是接 MCP 的客户端作者）会按旧文档理解重试语义。

### 2.7 版本与发布（需授权）

应用仍是 1.0.1 / 1000001，标签停在 R6 之前。R7–R9 增加了上游重连、历史归档读取、`expected_revision`、`target_index`、后台命令推送等能力，按现有规则建议 **1.1.0 / 1001000**。`dist/unsigned` 9.8 MB 仍按用户 R2 的选择"保持现状"。本轮只出提案与清单，不执行。

### 2.8 性能与解析（低优先，长期挂账）

主机侧已覆盖 HTTP/1.1、h2c、解压、历史、HAR、组合规则基准；**未测**：zip 导出、>2000 条历史、HAR 末页与全量搜索、真实压缩流量、h2 SSE 长连接；设备侧转发/VPN、大正文 RSS 全未测。解析侧缺 IPv6 扩展头、QUIC、TLS record 层的确定性语料；本机无 ASan/UBSan/libFuzzer，**不得把 CTest 语料通过表述为"已完成模糊测试"**。

---

## 三、规划

### 3.1 阶段

| 阶段 | 主题 | 内容 | 退出条件 |
| --- | --- | --- | --- |
| **P0** | 工程可信度 | 契约哈希换行归一化（含 `storage_inventory`/`deps_inventory` 核查）+ 一次性重生成 + CRLF/LF 一致性回归；门禁对 `SignHap` 文件占用做清理/单次重试并区分"环境失败"与"代码失败"；同步 `README_OHOS.md` 与 docs 索引的 R8/R9 新语义 | `--check` 在 CRLF 与 LF 两种工作区都退出 0；门禁连续 3 次退出 0；文档无残留旧语义 |
| **P1** | 并入改动审查 | 逐文件审查 3 个 trae 提交；明确 `snapshot()` 的共享引用语义（或改为深拷贝）；为 `snapshot`/`switchMode`/脚本页与历史页改动补静态或逻辑用例 | 每个文件有审查结论；新增用例能杀死"把 snapshot 改成返回原对象"的变异；门禁 0 |
| **P2** | 规则语义判定 | `update_redirect` no-op、`revision` 粒度、稳定 rule id 三项各出结论 + 影响面 + 迁移成本；批量启停/排序工具给"做/不做"判断 | 结论写入 `docs/`；未获批不动契约、不动存储格式 |
| **P3** | 设备验收准备 | `device_acceptance.py` 增加 `--preflight`（HAP 哈希、签名类型、`redactContent` 默认值、规则/host/VPN 初始状态一次采集）；5.10 字节比对路径定稿；设备解锁后的固定顺序写死 | 无设备时 `--preflight` 能跑出 `blocked` 报告；有设备时按 5.2→5.1→5.7→5.10→5.6→其余顺序逐项落 pass/fail/inconclusive |
| **P4** | 版本与发布 | 1.1.0 / 1001000 提案、发布前清单、tag 与 Release notes 草案 | 用户批准后才执行；未批准则维持 1.0.1 并把提案留在文档 |
| **P5** | 性能与解析补测 | zip 导出、>2000 历史、HAR 末页搜索的主机基准；IPv6 扩展头/TLS record 确定性语料 | 有数字或明确"未测"；不得声称 sanitizer 覆盖 |

### 3.2 为什么是这个顺序

1. **P0 已经被真实返工过**，且它决定后面每一轮"门禁通过"是否可信。修完再谈别的，否则每次合并都要重复今天这一出。
2. **P1 是"刚入库、未审查"的代码**，越晚审越难回溯责任边界；而且 `snapshot()` 的共享引用一旦被后续页面就地修改就会变成数据串扰，属于便宜的早期拦截。
3. **P2 只出结论不施工**，不与 P0/P1 抢时间；但必须先有结论，否则 P4 发布说明写不清"规则并发保护到什么程度"。
4. **P3 需要设备**，无设备时把自动化前置做完即可，属于"把等待时间变成准备时间"。
5. **P4 需授权**；**P5 是长期挂账**，有余力再推。

### 3.3 判据

| 条目 | 交付物 | 通过证据 | 仍算未完成的情形 |
| --- | --- | --- | --- |
| P0 契约归一化 | 生成器改动 + 重生成 + 回归用例 | 同一内容 CRLF/LF 两套工作区 `--check` 均 0；连续 3 次门禁 0 | 只在本机重生成一次，没改生成器；或放宽 `--check` 跳过哈希 |
| P0 门禁健壮性 | 脚本改动 + 失败日志 | 人为占用 temp 文件后门禁能给出"环境占用"结论或重试成功 | 把偶发失败记成"已知问题"不再处理 |
| P1 并入审查 | 审查记录 + 用例 + 必要时修复 | 逐文件结论；变异杀死；门禁 0 | 只写"编译通过、测试通过"就算审查完 |
| P2 语义判定 | 结论文档 | 三项各含"保持/建议改 + 影响面 + 迁移成本" | 未获批就改契约或存储格式 |
| P3 设备准备 | `--preflight` + runbook | 无设备时产出 `blocked` 报告；有设备时逐项有状态 | 用主机结果代替设备结论 |
| P4 版本 | 提案 + 清单 | 版本号建议、清单、tag 计划、回滚方式 | 未授权就改 `app.json5` 或打 tag |
| P5 补测 | 基准/语料 | 数字或明确未测 | 把单次采样写成统计基准 |

### 3.4 风险

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| 哈希归一化改变既有契约文件内容 | 一次性 5 个文件 diff，历史哈希不可比 | 单独提交、说明"仅哈希口径变化"、保留改动前后 `--check` 日志 |
| 门禁重试掩盖真实构建失败 | 把代码问题当环境问题放过 | 只在错误串匹配 `Failed to delete the file` 时重试一次，首次日志必留 |
| `snapshot()` 改为深拷贝引入性能开销 | 大列表页面复制成本上升 | 先测 `items` 规模下的复制耗时；若昂贵则明确"共享引用只读"契约并用断言保护 |
| 规则稳定 id 方案过大 | 契约/存储迁移风险 | P2 只出方案与成本，不实施 |
| 设备长期不可用 | 11 项长期 blocked | P3 只做准备；不降 `unverified`，不把 blocked 写成 pass |

### 3.5 明确不做

- 不新增 MCP 工具，不改 23/42/13/43/22 与 22 条存储路径（P2 获批除外）。
- 不改拦截器语义、通配符规则、脱敏名单、64 MiB 正文上限。
- 不读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`；不打印签名配置。
- 不把 `blocked` / `inconclusive` 写成 pass；不手改 `unverified`；不删用例、不放宽断言。
- 未获授权不推送本地领先的 4 个提交、不打 tag、不改版本号、不改发布 workflow。

---

## 四、里程碑与决策点

| 里程碑 | 内容 | 前置 |
| --- | --- | --- |
| M1 工程可信度 | P0 + P1 完成，门禁连续 3 次绿 | 无（纯主机） |
| M2 语义收口 | P2 结论落文档，规则并发/顺序能力边界写清 | M1 |
| M3 设备验收 | 11 项逐项落状态 | 需授权设备 + M1 |
| M4 发布 | 1.1.0 构建、tag、Release notes | 需授权 + M3（至少 5.2/5.6/5.14 有结论） |

需要你决定的四件事：

1. **P0 的哈希归一化**是否执行（会一次性重生成 5 个契约文件，只改哈希口径）。
2. **本地领先的 4 个提交**是现在推送，还是等 P0/P1 做完一起推。
3. **P2 的三项语义变更**是否只要方案，还是允许其中某项直接实施（推荐先只要方案）。
4. **P4 版本 1.1.0** 与设备/runner 是否提供。

---

## 五、收口产物

本轮结束时至少留下：

- 契约生成器的归一化改动、重生成结果与 CRLF/LF 双工作区验证日志。
- 门禁脚本的环境失败区分逻辑与一次真实占用场景的日志。
- 3 个 trae 提交的逐文件审查记录与新增用例（含变异结果）。
- 三项规则语义的结论文档。
- `device_acceptance.py --preflight` 与 5.10 字节比对路径说明。
- 1.1.0 提案（未获批则明确标注"未执行"）。
- 完整门禁日志（退出码 0）与 `review.md` 追加段，以及未完成项的诚实状态表。
