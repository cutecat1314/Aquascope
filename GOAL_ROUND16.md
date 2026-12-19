# 第十六轮目标（Goal R16）

生成日期：2026-12-15。依据：当前提交 `87e19cf`、`review.md` R12–R15 段落、`docs/ohos-surge-compat.md`、`SKILL.md`、`README_OHOS.md`、`AGENTS.md`、`PLAN_ROUND10.md` 与本次实跑的门禁/审计输出。
本文件只定义"本轮要达成什么、怎么判定达成"，不重复实现细节。

## 一句话目标

在不改契约计数、不越过授权边界、不伪造设备结论的前提下，把 R12–R15 的 Surge 兼容层从"主机可运行、文档口径滞后"推进到 **"口径一致 + 边界有证据 + 设备可验"**：修掉文档与实现的实际矛盾，把已声明的安全/出站边界变成能杀变异的确定性用例，给出坏导入不破坏生效状态的证据，并为设备验收与版本发布产出可执行执行单，最后用一次完整门禁和一张诚实状态表收口。

## 基线（2026-12-15 23:05，实测）

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| Git | `HEAD=87e19cf`，工作区干净；本地领先 `origin/master` **17 个提交（未推送）** | `git status -sb`、`git rev-list --count` |
| 主机门禁 | `ci_native.ps1 -HostOnly` 退出 0，`CI_TOTAL 48.41s`；CTest **66/66**、Node **216/216** | `build/ci-h2head.log`、`review.md` R15 |
| 完整包 | Debug/Release HAP 构建通过，包内容检查通过 | `build/hap-debug-h2head.log`、`build/hap-release-h2head.log` |
| 审计（本次实跑） | `contract_mismatch=0`、`unmapped=0`、`unimplemented=0`、`stale=0`、`capability_gap=0`、`port_pending=0`、`abi_stub=0`、`integration_errors=0`、`blocking=0`、`unverified=11`、`stable_error=63`、`runtime_error=62` | `python tool/audit_coverage.py` |
| 契约 | 23 方法 / 44 功能 / 13 操作 / 51 MCP 工具 / 24 存储路径 / 118 错误码 | `docs/ohos-surge-compat.md` §1、`contracts/` |
| 版本 | 应用仍 **1.0.1 / 1000001** | `ohos/AppScope/app.json5` |
| 设备 | 无设备接入证据（R15 实测 `hdc list targets` 为 `[Empty]`；本次会话 PATH 中无 `hdc`） | `review.md` R15 §6 |
| 已发现的口径矛盾 | `docs/ohos-surge-compat.md` 开头结论段仍写"`[MITM]` 主机名……不会触发 MITM；`requires-body` 会被记录但不改变脚本执行时机"（第 5 行）；§4 仍写"HTTP/2 目前只有缓冲阶段"（第 90 行）——均与 R13/R15 的实现及同文档 §4/§4.1 矛盾 | 本次核对文件原文 |

## 目标不是什么

- 不是把 `unverified` 降到 0——没有设备就保持 11。
- 不是补齐 Surge 全量语义——`PROXY` 选节点、命名捕获组、`%` 解码、更多章节仍不做。
- 不是新增功能面——不新增 MCP 工具、存储路径、错误码、页面路由。
- 不是"把文档改成通过"——每处口径修正都必须与代码/用例的实际行为一致。
- 不是发版——未获授权不改 `app.json5`、不打 tag、不改发布 workflow、不推送本地 17 个提交。

## 完成定义（DoD）

同时满足以下 5 条，才算本轮目标达成：

1. **门禁**：`tool/ci_native.ps1` 完整执行退出码 0（含 Debug/Release HAP 与包内容检查）；CTest ≥ 66、Node ≥ 216（只增不减）；审计 `blocking=0`、`contract_mismatch=0`、`stale=0`、`integration_errors=0`、`unverified=11` 不变；`stable_error=63`、`runtime_error=62` 不因本轮减少。
2. **Tier A 四项**：每项有改动、确定性用例或检查、文档更新、一次变异验证（检查类项目用"故意破坏文档/计数必须报红"验证）和证据块。
3. **口径一致**：全仓（`docs/`、`SKILL.md`、`README*.md`）不再出现与实现矛盾的三处旧表述，且新增的只读一致性检查在门禁中生效并会因漂移报红。
4. **Tier B 三项**：设备验收执行单、版本发布提案、推送决策单各一份，状态明确为"等设备 / 等批准"，不是"已完成"。
5. **诚实与边界**：没有删减或放宽既有用例，没有手改审计计数，没有把 `blocked`/`inconclusive` 写成 pass；`review.md` 只追加不改旧结论；23/44/13/51/24 与 `flutter.` 前缀不变；未读签名材料；未提交、未推送、未改历史（除非单独获批）。

## 范围分层

| 层级 | 内容 | 本轮要求 | 判定 |
| --- | --- | --- | --- |
| **A. 本地必做** | A1 文档口径与防漂移检查；A2 脚本沙箱与 `$httpClient` 拒绝面证据；A3 坏导入不破坏生效状态的原子性证据；A4 头部阶段正文替换的连接/流控边界用例 | 用例/检查 + 文档 + 变异 + 证据块 | 完成 / 失败（失败保留为 blocking，不许写成完成） |
| **B. 外部条件** | B1 设备侧 Surge 验收执行单；B2 版本发布提案；B3 本地 17 提交推送决策单 | 只产出执行单与提案 | 就绪（等条件）/ 阻塞（写清缺什么） |
| **C. 明确不做** | 新工具/存储路径/错误码、Surge 全量语义、契约变更、Flutter 回流、历史重写、系统级权限 | 不做 | 出现即回退 |

## 阶段计划

| 阶段 | 做什么 | 退出条件 | 失败时 |
| --- | --- | --- | --- |
| **P0 基线冻结** | 重跑一次 `tool/ci_native.ps1 -HostOnly`（必要时完整门禁）；记录 CTest/Node 计数、审计计数、日志路径；核对 `docs/ohos-surge-compat.md` 与实现的三处矛盾是否仍存在 | 基线数字写入本轮记录，与上表一致或说明差异原因 | 基线不清不进入 P1 |
| **P1 口径与守卫** | A1：修正过期结论段、HTTP/2 时序描述与 §8 验证记录；核对 §1–§7 逐条与代码/用例一致；新增只读文档一致性检查（Surge 计数与 `tool/contract_extract.py --check` / `storage_inventory.py --check` 输出比对；旧表述黑名单）并接入 `ci_native.ps1` | 旧表述检索为 0；检查通过；故意改错计数/恢复旧句时检查退出非零 | 检查报红不得通过放宽关键词规避 |
| **P2 拒绝面证据** | A2：`$httpClient` 拒绝 http/loopback/私网/链路本地/元数据地址、不跟随 3xx、超限；`File` 沙箱拒绝 `ca_key.pem`、`.native-ca-previous/`、`bodies/`、`history/`、配置/审计文件及大小写、`./`、反斜杠等价路径；`$persistentStore` 至少一条越界/并发确定性用例 | 新增用例在基线上通过；每类至少一次变异被杀 | 只测"允许路径可读"算未完成 |
| **P3 原子性与协议边界** | A3：已生效规则 + 坏文档提交 → 校验失败、旧规则仍按原样匹配、`revision` 不推进、磁盘无部分写入；A4：H2 头部阶段短路后 DATA 流控归还与同连接其他流存活；H1 正文替换后 keep-alive 下一请求正确解析 | 端到端或确定性用例 + 变异 + 文档边界描述更新 | 用纯函数单测代替端到端时序验证需说明理由并保留为缺口 |
| **P4 外部条件包** | B1/B2/B3 各一份执行单/提案 | 3 份文件 + 阻塞/待批准状态 | 不执行需要批准/设备/推送的动作 |
| **P5 收口** | 完整门禁（含 HAP）+ 追加 `review.md` + 状态表 + 改动清单 | DoD 5 条全部满足 | 未满足项写"未完成"，不凑数 |

## 逐项判据

| 条目 | 交付物 | 通过证据 | 仍算未完成的情形 |
| --- | --- | --- | --- |
| A1 口径与守卫 | 文档修正 + 只读一致性检查接入门禁 | 旧表述检索 0 命中；检查退出 0；两类变异（计数改错、旧句回填）均使其非零；diff 记录 | 只改文档不加检查；或检查靠关键词放水 |
| A2 拒绝面证据 | `SURGE.rules` 或新增 CTest 用例 + 文档 §4/§7 对应 | 缺省断言覆盖每类拒绝；每类至少 1 次变异被杀并还原；不访问真实公网 | 允许路径可读但拒绝路径未测；把"代码里有判断"当证据 |
| A3 坏导入原子性 | `PRODUCTION.integration` / `SURGE.rules` 用例 + 文档 | 失败后旧规则命中、`revision` 不变、落盘文件字节未变；变异（先落盘后校验）被杀 | 只测"加载函数返回 false" |
| A4 协议边界 | 端到端用例（`PRODUCTION.protocol` 优先）+ 文档 | H2 短路后同连接第二流正常、DATA 触发窗口耗尽不卡死；H1 keep-alive 第二请求正常；变异杀死 | 用 mock 管道代替真实 socket 且未标注 |
| B1 设备执行单 | 新增执行单文档（或扩展现有设备矩阵） | 前置/步骤/证据格式/判定/回滚齐全；状态"等设备"；`unverified` 仍 11 | 写"已验证"或改审计计数 |
| B2 发布提案 | 提案文档（版本建议、变更清单 R10–R16、tag 计划、Release notes 草案、回滚） | 状态"等批准"；`app.json5` 未改、无新 tag、workflow 未改 | 未批准就改版本号/打 tag |
| B3 推送决策单 | 17 个本地提交摘要、风险、revert 点、建议批次 | 状态"等批准"；未推送 | 自行 `git push` 或改写历史 |

## 不变量（任何阶段都不得破坏）

- 契约：23 原生方法、44 功能、13 操作、51 MCP 工具、24 存储路径、118 错误码、`flutter.` 前缀编码。
- 行为：拦截器优先级（surge `-100` 位于 hosts 与 map/rewrite 之间）、通配符 `*`/转义 `?` 语义、首个匹配胜出、合成响应、抓包/导出字段。
- 依赖：`third_party/brotli`、`zstd`、`quickjs-c-bridge` 保留；不引入 Flutter/Dart。
- 安全：不读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`；不关闭 TLS 校验；不新增系统级权限；不放宽脚本沙箱或 `$httpClient` 出站策略。
- 版本：API 26（`targetAPIVersion=260000026`，兼容下限 `minAPIVersion=60000020`）。
- 证据：测试计数只增不减；设备结论只能来自设备运行。

## 停止与升级

出现以下任一情况，停止当前条目并升级给用户，不自行绕过：

1. 需要批准：推送本地 17 个提交、改版本号/打 tag、改发布 workflow、改契约计数、改写历史。
2. 需要外部条件：设备接入、签名 HAP 安装、系统级工具链变更。
3. 需要改不变量：契约计数、存储路径、拦截器顺序、脚本沙箱拒绝名单的放宽、出站策略放宽。
4. 前提不符：提示词/文档"已知事实"与代码现状不一致且无法用最小改动对齐（先记录"前提不符：<文档> → 实际 <值>"再决定是否继续）。
5. 证据不足：只能拿到主机数据，却要求设备结论。

## 收口产物

本轮结束时至少留下：

- 一份完整门禁日志（`build/ci-r16-*.log`，退出码 0，含 HAP 构建与包内容检查）。
- `review.md` 追加 R16 段落（日期、命令、退出码、CTest/Node 增减、审计计数、变异结果、日志路径、仍未验证项）。
- 状态表：A1–A4 / B1–B3 每项一句结论与证据，未完成项明确写"未完成"。
- B1–B3 三份可独立交给下一次会话的执行单/提案。
- 改动文件清单（按条目分组）与未提交/未推送说明。

## 总目标提示词（可直接投喂）

```text
你的目标：在 Aquascope 鸿蒙原生工程（API 26，工作区 C:/Users/Administrator/Desktop/Aquascope，HEAD 87e19cf）中，把 R12–R15 的 Surge 兼容层收口为"口径一致 + 边界有证据 + 设备可验"。判定标准见 GOAL_ROUND16.md。

先读：AGENTS.md、GOAL_ROUND16.md、review.md 的 R12–R15 四段；再按条目读 docs/ohos-surge-compat.md 的对应章节与 SKILL.md 的 Surge 条目。不要一次读完整个 review.md。

执行顺序：
P0 跑 tool/ci_native.ps1 -HostOnly 记录基线（CTest/Node 计数、审计计数、日志路径），核对文档三处过期表述。
P1 做 A1：修正 docs/ohos-surge-compat.md 开头结论段、§4 HTTP/2 时序描述与 §8 验证记录；逐条核对 §1–§7；新增只读一致性检查（Surge 计数与契约输出比对 + 旧表述黑名单）并接入 ci_native.ps1。
P2 做 A2：为 $httpClient 拒绝面、File 沙箱拒绝面、$persistentStore 边界补确定性用例，每类至少一次变异验证。
P3 做 A3（坏导入不破坏生效状态的原子性）与 A4（H2 短流控归还/同连接其他流、H1 正文替换后 keep-alive）。
P4 写 B1 设备侧 Surge 验收执行单、B2 版本发布提案、B3 本地 17 提交推送决策单，状态标注"等设备/等批准"。
P5 跑完整门禁（含 Debug/Release HAP），追加 review.md，输出状态表与改动清单。

硬性规则：
- 每步先核对"已知事实"，不符就停下写"前提不符：<事实> → 实际 <值>"。
- 不得删用例、放宽断言、改审计计数；不得把 blocked/inconclusive 写成 pass；不得手改 unverified。
- 不得读 .sign/**、根 ohos/build-profile.json5、local.properties；不得提交、推送、改写历史。
- 不得新增 MCP 工具/存储路径/错误码；不得改 23/44/13/51/24 计数与 flutter. 前缀；不得引入 Flutter/Dart。
- 需要批准/设备时，停止并说明，不要绕过。

每完成一条，给出证据块：命令、退出码、CTest/Node 增减、审计计数、变异结果、日志路径。
最终输出：A1–A4 / B1–B3 状态表（完成/失败/就绪/阻塞）、B 类文件路径、仍未验证项、需要用户决策的事项。
```
