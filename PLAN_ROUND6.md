# Aquascope 后续规划（Plan R6）

生成日期：2026-12-13。依据：当前工作区实测、`review.md`、`AGENTS.md`、`OPTIMIZATION_PROMPTS_ROUND5.md`、`spec/` 下两个已完成特性、Git 状态与门禁产物。
本文件回答三个问题：**项目现在在哪、接下来先做什么、怎么判定做完了**。可投喂提示词见 `OPTIMIZATION_PROMPTS_ROUND6.md`。

> **2026-12-13 20:40 状态更新（本节优先于下文历史分析）**
> - SDK 已从 `26.0.1.120 / Beta1`（`D:\Appdata\...`，目录已删除）切换到 `26.0.0.105 / Release`（`D:\DevEco Studio\sdk`）；基线 target 为 `260000026`，`apiReleaseType=Release`。**"上架需 Release SDK" 这一阻塞已解除**，签名仍未闭环。
> - R6 提示词 2、3、4、5 已执行（MCP 详情/导出、列表分页与过滤、`writers.md` 内容级校验、版本模型收口），并有真机证据；提示词 1（提交）与 6（TLS 错误码入契约）仍未执行。
> - 未提交改动已从 13 条增长到 37 条；`master` 仍与 `origin` 同步（领先 0）。**P0 落库的紧迫性上升，而不是下降。**
> - 下文"1.1 已站稳的部分"中的门禁计数与版本行写于切换 SDK 之前，已被本轮实测覆盖：CTest 65/65、Node 188/188、material-policy 4/4、audit `blocking=0`、`CI_TOTAL` 约 82 s。

---

## 一、现状分析

### 1.1 已经站稳的部分

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| 技术栈 | 纯鸿蒙原生：ArkTS/ArkUI 85 个 `.ets` + C/C++ 161 个源文件，N-API 桥接 | `ohos/entry/src/main/ets`、`native-backend/src` |
| 版本模型 | API 26 / 26.0.0.105 Release 为编译与验收基线（target `260000026`）；API 20–24 兼容包已建；API 25 无官方映射、API 27+ 未开始 | `docs/ohos-api-compatibility.md`、`tool/build_sdk_compat.ps1` |
| 契约 | 23 原生方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径，`--check` 通过 | `python tool/contract_extract.py --check` 退出 0 |
| 门禁 | 8 阶段：contracts → native-host → arkts-node → material-policy → shadow-and-entry → harmony-packages → audit → performance | `tool/ci_native.ps1` |
| 最近完整门禁 | CTest 65/65、Node 188/188、material-policy 4/4 + 85 `.ets` 0 违规、API 20 `warnings=0 native=4`、Debug/Release HAP 通过、audit `blocking=0`、CI_TOTAL ≈ 62 s | `spec/capture-single-start/tasks.md` T011（2026-12-13） |
| 审计 | `contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46` | `python tool/audit_coverage.py` |
| 发布 | 1.0.1 未签名 HAP 已发布到 GitHub Release，`master` 与 `origin` 同步（领先 0） | `git rev-list --count origin/master..master` = 0 |
| 真机 | HUAWEI Mate 80 Pro Max（API 26，serial `5MT0226331013880`）已用于 VPN 冻屏修复、材质禁用、抓包单入口、键盘避让四轮验证 | `review.md`、`spec/capture-single-start/tasks.md` |

工程成熟度判断：**已越过"能跑"阶段，进入"可维护性收口 + 产品能力补齐"阶段**。安全策略、协议解析、h2 语义、兼容构建、性能热路径（R5 第 1–5、7 项）都已完成并有证据。剩下的不是同一类问题。

### 1.2 本次分析新发现的两个问题

#### 发现 A：契约新鲜度门禁存在真实漏洞（工程风险，中）

`tool/storage_inventory.py` 的 `--check` 分支（`storage_inventory.py:248-250`）只判断 `contracts/writers.md` **是否存在**，不比较内容。实测：

- 执行 `python tool/storage_inventory.py`（写入模式）会改写 `contracts/writers.md` 共 15 行：既有写入点行号漂移（`materialize.cpp`、`capture_session.cpp`、`cert_authority.cpp` 等），并**新增两个此前未登记的写入点**——`runtime/certificate_editor.cpp:117`（CA 导出写盘）与 `runtime/native_backend.cpp:705`（`.aquascope/config.cnf` 原子替换）。
- 执行 `python tool/storage_inventory.py --check` 却返回 **退出码 0**，不报 stale。

结论：仓库内的写入点清单已经落后于源码，但门禁不会发现。`writers.md` 的用途是登记"谁在写盘"，用于存储事务与写入协调审计——清单失真意味着新增的证书导出与配置发布路径没有被纳入审计视图。**该改动已回退，工作区 `contracts/` 保持原状。**

#### 发现 B：MCP 流量工具存在"数据在底层、能力没暴露"的缺口（产品价值，高）

索引层 `query::RecordSummary`（`query/capture_index.h:38-58`）**已经持有** `request_headers`、`response_headers`、`reason`、`protocol`、`epoch`、`sequence`、`applied_version`；`tools::CurlRequest`（`tools/advanced.h:30-35`）**已经支持** `headers` 与 `body`，`tools::CurlExport` 会正确处理 `content-length` 剔除与 `accept-encoding` 中的 br 过滤，UI 编辑器路径（`runtime/editor.cpp:376-382`）也已用满这些字段。

但 MCP 分发层没有把它们传出去：

| 工具 | 现状（已核实） | 位置 |
| --- | --- | --- |
| `list_flows` | `ListFlows(context)` **不接收任何参数**，无分页、无过滤，固定取 `Query(0, 200)` | `mcp/dispatcher.cpp:71-91`、`637` |
| `search_flows` | `fields = {kUrl}` 只搜 URL；搜索范围是当前 200 条窗口，不搜正文/请求头/历史归档 | `mcp/dispatcher.cpp:94-145` |
| `get_flow_detail` | 只返回 `SummaryJson` 的 7 个字段（recordId/method/url/status/请求响应字节/startedMs），**不含任何 header** | `mcp/dispatcher.cpp:147-163` |
| `export_flow_curl` | 只填 `method` + `url`，`headers`/`body` 留空 | `mcp/dispatcher.cpp:429-444` |
| `generate_code` | 同上；`fetch`/`python` 分支是手拼字符串 | `mcp/dispatcher.cpp:446-474` |
| 全部 flow 工具 | 不接受 `history_id`，只读当前内存索引；`list_histories` 仅返回元数据 | 全文件无 `history_id` |

`SKILL.md` 已诚实记录这些限制，所以这不是 bug，而是**未完成的产品能力**。对"把抓包流量交给 AI 助手分析"这个核心场景，AI 拿不到请求头、拿不到可复现的 curl、搜不到正文、看不到历史归档——产品价值链在最后一公里断掉。

补齐成本低：不新增工具（43 计数不变）、不改索引结构、不改存储契约，只是把已有字段接到已有工具的返回上。

### 1.3 仍然悬空的事项

| # | 事项 | 性质 | 现状 |
| --- | --- | --- | --- |
| 1 | **13 条改动未提交**，其中含两个已在真机验证完成的特性（材质禁用、抓包单入口 + 键盘避让） | 风险 | 已验证代码不在版本库，设备或磁盘故障即丢失 |
| 2 | R5 第 6 项：TLS 细分错误码入 UI 契约 | 需批准 | native 已细分 6 个 `tls_*`，UI 契约与三语文案无对应项 |
| 3 | R5 第 9 项：版本模型收口 | 本地可做 | API 25 判定流程缺失；API 27+ 清单模板缺失 |
| 4 | R5 第 10 项：外部条件包 | 需设备/runner | 设备 11 项验收未启动；自托管 runner 未注册；ASan/UBSan 不可用 |
| 5 | 发布侧 | 需外部资源 | SDK 已切换为 `26.0.0.105 Release`（该项解除）；AGC 发布证书 + release profile 未闭环；本机 `signingConfigs` 为空，当前包未签名；x86_64 未覆盖 |
| 6 | `unverified=11` | 需设备 | 设备当前未连接（`hdc list targets` 为空），但今天早些时候做过真机验证 |

---

## 二、后续规划

### 2.1 排序原则

1. **先止损，再增值。** 已验证未提交的代码优先落库。
2. **优先做"底层已有、只差接线"的改动。** 收益明确、回归面小、不动契约计数。
3. **需要批准/外部条件的事项只产出执行单**，不假装完成。
4. **不为了指标好看而动审计计数**，`unverified=11` 保持到有真实设备证据。

### 2.2 阶段计划

| 阶段 | 主题 | 条目 | 退出条件 |
| --- | --- | --- | --- |
| **P0 落库** | 把已验证工作提交 | 提示词 1 | 13 条改动按逻辑切片提交并推送；`master` 与 `origin` 同步；完整门禁退出码 0 |
| **P1 增值** | MCP 流量工具能力补齐 | 提示词 2、3 | 详情含 headers；curl/代码生成含 headers 与正文；列表支持分页与过滤；每个改动有用例 + 一次变异验证 |
| **P2 修漏** | 契约新鲜度门禁 | 提示词 4 | `--check` 能捕获 `writers.md` 内容漂移；变异验证：故意改源码写入点 → 门禁失败 → 恢复 |
| **P3 收口** | 版本模型 + TLS 错误码 | 提示词 5、6 | API 25 判定流程与 API 27+ 清单模板入文档；TLS 映射表与文案草案完成（实现等批准） |
| **P4 外部** | 发布准备 + 外部条件 | 提示词 7 | 上架前置盘点表 + 设备 11 项/runner/sanitizer 执行单，状态明确标注 |

### 2.3 优先级与理由

| 优先级 | 条目 | 理由 |
| --- | --- | --- |
| **P0** | 提交已验证改动 | 唯一存在"成果丢失"风险的事项；且后续所有改动都应建立在干净基线上 |
| **P1** | MCP 能力补齐 | 产品价值最高、成本最低、不改契约计数；直接决定 AI 接入场景能否成立 |
| **P1** | 契约新鲜度修复 | 门禁漏洞会让后续所有"写入点审计"结论失真；修复本身是几十行 |
| **P2** | 版本模型收口 | 纯文档与流程，但影响对外承诺的准确性 |
| **P2** | TLS 错误码 | 用户可见的错误提示质量；实现需批准，先出方案 |
| **P3** | 发布准备 | 阻塞上架，但依赖外部证书与 SDK 类型，本轮只能盘点 |
| **P3** | 设备 11 项 / runner / sanitizer | 依赖外部条件，本轮只更新执行单 |

### 2.4 明确不做

- 不重新引入 Flutter/Dart；不改 23/42/13/43/22 契约计数、22 条存储路径、`flutter.` 前缀兼容编码。
- 不改拦截器优先级与注册顺序、通配符 `*` / 转义 `?` 语义、合成响应行为。
- 不新增 MCP 工具（`history_id` 读取属于新增能力，本轮只做方案评估，不实现）。
- 不为 MCP 详情暴露而放宽 `redact_content` 脱敏策略——headers 暴露必须与既有"保护抓取内容"开关一致。
- 不读取 `.sign/**`、`ohos/build-profile.json5`、`local.properties`。
- 不把 `blocked` / `inconclusive` 写成 pass；不删用例、不放宽断言、不改审计计数。

### 2.5 完成定义（DoD）

同时满足才算本轮规划达成：

1. **P0 完成**：工作区干净，`master` 与 `origin` 同步，完整门禁退出码 0。
2. **P1 完成**：MCP 五个流量工具的能力缺口有代码 + 用例 + 文档（`SKILL.md` 同步更新）+ 一次变异验证；契约计数不变。
3. **P2 完成**：`storage_inventory.py --check` 能捕获 `writers.md` 漂移，变异验证通过。
4. **P3 完成**：版本模型与 TLS 两份文档产出，实现类改动标注"等批准"。
5. **诚实性**：`unverified=11` 未因本轮减少；`review.md` 只追加；未完成项写"未完成"。

### 2.6 停止与升级

出现以下情况停下并交给用户决定，不自行绕过：

1. 需要 `git commit` / `git push` / 改写历史 / 改发布 workflow / 取消跟踪 `dist` HAP。
2. 需要改契约计数、新增 MCP 工具、改存储路径或脱敏策略。
3. 需要设备、runner、联网安装系统包。
4. 提示词"已知事实"与代码不符（先写"前提不符：<事实> → 实际 <值>"，不按过期前提施工）。
5. 只能得到主机数据却要求设备结论。

---

## 三、当前风险登记

| 风险 | 影响 | 缓解 |
| --- | --- | --- |
| 已验证改动未提交 | 设备/磁盘故障导致两个特性成果丢失 | P0 立即处理 |
| `writers.md` 陈旧且门禁不报 | 写入点审计视图失真，新写入路径未纳入 | P2 修复校验逻辑 |
| MCP 能力缺口 | AI 接入核心场景价值链断裂 | P1 补齐 |
| 签名配置为空 | 当前包未签名，第三方无法安装，也无法上架 | 需 AGC release 证书 + release profile；本项目约定不读 `.sign/**` |
| 无发布签名 | 第三方无法安装 | 需 AGC 证书 + release profile |
| `unverified=11` | 11 项设备行为无运行时证据 | 设备可用时按矩阵逐项验收 |
| 系统侧 VPN finalizer 无界锁 | 极端时序仍可能冻屏 | 应用侧已规避，系统侧未修；保留回归步骤 |
