# Aquascope 优化提示词集（第六轮 · 7 项 · 落库 / MCP 能力 / 门禁修漏 / 收口版）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
本文件承接 `OPTIMIZATION_PROMPTS.md` 至 `OPTIMIZATION_PROMPTS_ROUND5.md`，**不覆盖**它们，也不重复其中已完成的施工。规划与优先级见 `PLAN_ROUND6.md`。

## 本轮定位

R5 已收口：快照热路径、HAR 增量哈希、索引锁外 I/O、MCP 有界并发、UI 列表量化、门禁阶段计时。
R5 之后又完成：沉浸式系统材质全局禁用（API 26 适配 + API 20–25 零分支兼容）、抓包空状态去重、键盘弹起时底部导航栏避让。**这三个特性已在 API 26 真机验证，但尚未提交。**

本轮不再做安全策略、解析语料、h2 语义、性能热路径，而是处理三类剩余问题：

1. **成果悬空**：13 条改动未提交，其中含两个已真机验证的特性。
2. **产品能力断链**：MCP 流量工具的数据在索引层已存在，分发层没有暴露（详情无 headers、curl 无 headers/body、列表无分页过滤、搜索仅 URL）。
3. **门禁漏洞**：`storage_inventory.py --check` 不校验 `writers.md` 内容，清单已落后于源码却不报 stale。

第 1、6 项需要批准；第 7 项需要外部资源。未获条件时只允许产出方案/执行单/证据模板。

## 本轮基线（2026-12-13 实测，引用前请复核）

- **门禁**：最近完整门禁（2026-12-13，`spec/capture-single-start/tasks.md` T011）退出码 0；CTest **65/65**、Node **188/188**；material-policy 自检 4/4 + 真实扫描 85 个 `.ets` 0 违规；API 20 兼容构建 `warnings=0 native=4`；Debug/Release HAP 通过；audit `blocking=0`；CI_TOTAL ≈ **62 s**。
- **审计**：`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。
- **契约**：23 原生方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径；`contract_extract.py --check` 与 `storage_inventory.py --check` 均退出 0。
- **版本**：SDK `apiVersion=26`、`version=26.0.1.120`、`releaseType=Beta1`；`minAPIVersion=60000020`、`targetAPIVersion=260001026`；已发布 1.0.1 未签名 HAP。
- **Git**：`git status --porcelain` 共 **13** 条（9 修改 + 4 未跟踪）；`master` 领先 `origin/master` **0** 个提交。
- **未跟踪项**：`spec/`（两个已完成特性的 spec/plan/tasks）、`tool/check_material_policy.py`、`ohos/20261213011554_apiChange.csv`、`ohos/20261213011607_apiChange.csv`。
- **外部条件**：`hdc list targets` 当前为空；自托管 runner 未注册；ASan/UBSan 与 libFuzzer 本机不可运行；SDK 为 Beta1（上架需 Release 类型）；AGC 发布证书与 release profile 未闭环。

## 投喂前必读（所有提示词通用）

- **投喂方式**：只复制对应条目的 ```text 代码块；公共章节是给人看的，不要整份粘贴。
- **通用必读**：`AGENTS.md`、`PLAN_ROUND6.md`。`review.md` 按需读对应段落，不要一次全量读。
- **不变量**：23/42/13/43/22 契约计数、`contracts/baseline/storage.json` 的 22 条路径、`flutter.` 前缀兼容编码、拦截器优先级与注册顺序、通配符 `*` / 转义 `?` 语义、合成响应行为、抓包与 HAR 既有字段；`third_party/brotli`、`zstd`、`quickjs-c-bridge` 必须保留；禁止重新引入 Flutter/Dart。
- **禁令**：不得读取/打印/提交 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；未获明确授权不得 `git commit` / `git push` / 改写历史 / 改发布 workflow / 取消跟踪 `dist` HAP。
- **门禁**（`-HostOnly` 不算验收）：

  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
  # 本机无 pwsh 时：
  powershell -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1
  ```

- **计数规则**：不得删用例、放宽断言、改审计计数；CTest ≥ 65、Node ≥ 188 只增不减；重命名/合并用例必须列"旧名 → 新名 + 理由"。
- **诚实性**：`blocked` / `inconclusive` / 未验证不得写成 pass；组件测试通过或 HAP 构建成功不等于生产集成或设备验收。
- **回复格式**：统一按 **"已完成 / 未完成 / 已知边界 / 需要你决策"** 四段，附新增用例名、一次变异验证与证据块。

## 执行协议（所有提示词通用）

0. **事实校验（不动手先做）**：用 `Read`/`Grep` 核对本条"已知事实"点名的文件、行号与行为。任一条不符，先停下写"前提不符：<事实> → 实际 <值>"，不要按过期前提施工。
1. **计划（5–8 行）**：列出要改的文件、要加的用例名、回退方式。需要批准或外部条件的条目必须先给方案。
2. **小步实施**：只动"文件所有权"表里声明的文件；跨 3 个以上目录先拆步，每步可单独回退。
3. **快速验证**：先跑本条末尾的过滤命令，再跑完整门禁；快速验证失败时不要继续加功能。
4. **完整门禁**：退出码 0，并逐项核对计数与审计。
5. **证据块**（回复末尾固定给出）：

   ```text
   命令：<快速验证 + 完整门禁>
   退出码：<0>
   CTest：65 → <新值>（+N）
   Node：188 → <新值>（+N）
   审计：contract_mismatch=0 / integration_errors=0 / unverified=11
   变异：<改动> → <用例> 失败 → 已恢复
   日志：build/<name>.log
   ```

   `review.md` 只追加不改旧结论（日期、命令、退出码、日志路径、仍未验证项）。
6. **停止条件**（任一命中就停）：需要联网下载或安装系统包、需要设备或 runner、需要改契约/签名/发布 workflow、需要删除或放宽既有用例、需要改脱敏策略、发现前提与代码不符。
7. **回退**：两次尝试仍无法定位失败，恢复到本条开始前状态，报告失败点与已排除项，不留半成品。

## 文件所有权与冲突

| # | 主要改动 | 不要动 | 冲突处理 |
| --- | --- | --- | --- |
| 1 | Git 索引与提交（只读盘点 + 获批后提交）；可新增 `.gitignore` 条目 | 任何源码语义、发布 workflow、`dist/` 跟踪状态 | 必须最先执行；后续条目都建立在干净基线上 |
| 2 | `native-backend/src/mcp/dispatcher.cpp`、`tests/test_mcp.cpp`、`tests/test_mcp_tools.cpp`、`SKILL.md` | `mcp/surface.cpp`（43 工具名）、`query/capture_index.*`、`tools/advanced.*`、脱敏判定 | 与 3 共用 `dispatcher.cpp`：先 2 后 3 |
| 3 | `native-backend/src/mcp/dispatcher.cpp`、`tests/test_mcp.cpp`、`SKILL.md` | 同上；不改 `kSummaryWindow`（索引层常量） | 在 2 之后执行 |
| 4 | `tool/storage_inventory.py`、`contracts/writers.md`（由生成器写入）、`test/test_storage_inventory*.py` 或等价用例 | 其他 `contracts/**`、`tool/audit_coverage.py` | 与其他条目无冲突 |
| 5 | `docs/ohos-ci-gate.md`、`docs/ohos-api-compatibility.md`、`docs/ohos-device-acceptance-matrix.md`、`AGENTS.md`（仅口径文字） | `tool/build_sdk_compat.ps1` 的拒绝逻辑、任何源码 | 与 7 共用文档：先 5 后 7 |
| 6 | `docs/ohos-outbound-egress-policy.md`、方案文档；获批后才动 `contracts/**`、`NativeUiErrors.ets`、`resources/**` | `tools/http_client.*` 的 TLS 分类逻辑 | 与其他条目无冲突 |
| 7 | `docs/ohos-install-coverage.md`、`docs/ohos-ci-gate.md`、`build/device-test/` | 签名材料、发布 workflow、`dist/` | 与 5 共用文档：先 5 后 7 |

## 七项状态总览

| # | 主题 | 可执行性 | 当前状态（证据） | 本轮要做的事 |
| --- | --- | --- | --- | --- |
| 1 | 工作区收敛与提交 | **需批准**（commit/push） | 13 条未提交；领先 0 提交 | 切片计划 + 卫生检查；获批后提交推送 |
| 2 | MCP 详情与导出能力 | 本地 | 索引已有 headers，MCP 未暴露（`dispatcher.cpp:147-163`、`429-474`） | 详情含 headers；curl/代码生成含 headers 与正文 |
| 3 | MCP 列表分页与搜索 | 本地 | `ListFlows` 不收参数；搜索仅 URL（`dispatcher.cpp:71-145`） | 分页 + 过滤参数；搜索字段扩展 |
| 4 | 契约新鲜度门禁 | 本地 | `--check` 只判 `writers.md` 存在（`storage_inventory.py:248-250`） | 内容级校验 + 变异验证 |
| 5 | 版本模型收口 | 本地 | API 25 无映射；API 27+ 未开始 | 25 判定流程 + 27+ 清单模板 + 口径一致性 |
| 6 | TLS 错误码入 UI | **需批准**（契约扩展） | native 已细分 6 个 `tls_*`；UI 契约无对应项 | 映射表与文案草案；获批后实现 |
| 7 | 发布准备与外部条件 | **需外部资源** | SDK Beta1；无发布签名；设备未连；runner 未注册 | 上架前置盘点 + 执行单，状态标 blocked |

---

### 提示词 1：工作区收敛与提交切片（commit / push 需明确批准）

```text
你在收敛 Aquascope 的工作区。任务：把 13 条未提交改动按逻辑切片提交并推送。**git commit / git push 需要用户明确批准**；未获批准时只允许只读盘点与切片计划，不得执行任何 Git 写操作。

已知事实（2026-12-13 实测，先核对）：
- `git status --porcelain` 共 13 条：9 个修改 + 4 个未跟踪。
- 修改项：`docs/ohos-ci-gate.md`（材质禁用段）、`ohos/.cache/.tsbuildinfo`、`ohos/.cache/.tsbuildinfo.linter`、`ohos/entry/src/main/ets/entryability/EntryAbility.ets`（字体注册 try/catch + keyboardHeightChange）、`ohos/entry/src/main/ets/nativeui/NativeCaptureHome.ets`（空状态去重 + 紧凑布局 + Scroll）、`ohos/entry/src/main/ets/nativeui/NativeNavigation.ets`（IME 打开时隐藏导航）、`ohos/entry/src/main/module.json5`（UIMaterial metadata）、`test/ohos_native_build_test.py`（打包断言）、`tool/ci_native.ps1`（material-policy 阶段）。
- 未跟踪项：`spec/`（capture-single-start 与 ui-material-disable 的 spec/plan/tasks）、`tool/check_material_policy.py`、`ohos/20261213011554_apiChange.csv`、`ohos/20261213011607_apiChange.csv`。
- `master` 领先 `origin/master` 0 个提交；1.0.1 已发布，标签 `1.0.1` 指向 `c69b17f`。
- 历史教训：`git add ohos` 曾误带入 `ohos/.deveco-tmp`（53 个设备转储约 19 MB），已用 `reset --soft` 回退并把 `/ohos/.deveco-tmp/`、`/ohos/dfx-reports/` 加入 `.gitignore`。按路径 add 前必须先看 untracked。
- `ohos/.cache/.tsbuildinfo*` 是构建缓存，不应进入提交。

请完成：
1. 只读盘点：逐条判断"应提交 / 应忽略 / 需用户决定"。特别判断两个 `apiChange.csv`（DevEco 生成的 API 变更报告）该忽略还是提交，并给出理由；判断 `ohos/.cache/` 是否应加入 `.gitignore`。
2. 切片计划：按逻辑分组给出提交序列，每组列文件清单与建议提交信息。至少区分：材质禁用（module.json5 + check_material_policy.py + ci_native.ps1 + 打包断言 + 文档）、抓包单入口与键盘避让（三个 .ets）、spec 工件。
3. 卫生检查（只读）：确认没有任何签名材料、构建产物、设备转储、`.sign/**`、`ohos/build-profile.json5`、`local.properties` 会进入提交；确认契约计数未变。
4. 版本判断：本次改动是否需要升 versionName/versionCode。参考事实：1.0.0 标签曾指向旧提交，`-AllowExistingTag` 会让发布工作流按旧标签取产物，所以发版必须升版本。只给判断，不改 `ohos/AppScope/app.json5`（除非获批）。
5. 获批后执行：按切片逐个 `git add <明确路径>` → `git commit` → 全部完成后 `git push`；每次 add 前先 `git status --porcelain` 复核。推送偶发 `CONNECT tunnel failed, response 502` 时重试即可，`ls-remote` 正常不必怀疑凭据。
6. 收口：完整门禁退出码 0；`git status --porcelain` 为空；`git rev-list --count origin/master..master` 为 0。

约束：未获批准不得执行任何 Git 写操作；不得改写历史；不得 `git add .` 或 `git add ohos` 这类宽路径；不得改发布 workflow；不得取消跟踪 `dist/unsigned`；不得读取 `.sign/**`、`ohos/build-profile.json5`。
验收：未获批时交付盘点表 + 切片计划 + 版本判断；获批后工作区干净、远端同步、门禁退出码 0。
快速验证：`git status --porcelain`；`git diff --stat`；`python tool/contract_extract.py --check`。
停止条件：需要 commit/push/改历史/改 workflow/取消跟踪 dist 时，停下等批准。
回复：按四段写，附盘点表（每条：路径 → 应提交/应忽略/待决定 + 理由）、切片序列、版本判断、当前批准状态。
```

---

### 提示词 2：MCP 详情与导出能力补齐（headers / 正文）

```text
你在补齐 Aquascope 的 MCP 流量工具能力。任务：把索引层已经持有、但分发层没有暴露的请求头与正文接到 `get_flow_detail`、`export_flow_curl`、`generate_code` 上。**不新增 MCP 工具（43 计数不变）、不改索引结构、不改脱敏策略。**

已知事实（2026-12-13 实测，先核对）：
- `query::RecordSummary`（`native-backend/src/query/capture_index.h:38-58`）已含 `request_headers`、`response_headers`、`reason`、`protocol`、`epoch`、`sequence`、`applied_version`、`released`。
- `McpCallResult GetFlowDetail`（`mcp/dispatcher.cpp:147-163`）只返回 `SummaryJson`，而 `SummaryJson`（同文件 L56-67）只有 7 个字段：recordId / method / url / status / requestBytes / responseBytes / startedMs，**不含任何 header**。
- `ExportFlowCurlTool`（`mcp/dispatcher.cpp:429-444`）只填 `request.method` 与 `request.url`。
- `GenerateCodeTool`（`mcp/dispatcher.cpp:446-474`）同样只填 method + url；`fetch` 与 `python` 分支是手拼字符串。
- `tools::CurlRequest`（`tools/advanced.h:30-35`）**已支持** `headers`（`vector<pair<string,string>>`）与 `body`；`tools::CurlExport`（`tools/advanced.cpp:461-505`）会剔除 `content-length`、过滤 `accept-encoding` 中的 br、并输出 `--data` 与 `--compressed`。
- UI 编辑器路径已用满这些字段（`runtime/editor.cpp:376-382`），可作为正确用法参考。
- 脱敏：`GetFlowBody` 在 `context.redact_content` 为真时返回 `raw_content_redacted`（`mcp/dispatcher.cpp:166-172`）。**headers 暴露必须遵守同一开关。**

请完成：
1. `get_flow_detail`：在 `SummaryJson` 之外，为详情返回增加 `requestHeaders` / `responseHeaders`（`[{name, value}]`）、`reason`、`protocol`。保持 `list_flows` 的摘要字段不变（避免列表体积膨胀）。脱敏开关开启时，headers 按既有策略处理——先核对 `redact_content` 当前对 headers 的语义，若无既有定义则按"开启时不返回 header 明文、返回标记"处理，并在文档写明。
2. `export_flow_curl`：填入 `request_headers`；请求正文从 body store 读取（参考 `GetFlowBody` 的 `Meta` + `Read` 用法），并遵守 `redact_content`、长度上限与"不记录正文"的既有约束。给出超长正文的截断或分页策略，并写进返回字段（例如 `bodyTruncated`）。
3. `generate_code`：三个语言分支统一走 `tools::CurlExport` / 等价结构化生成，不再手拼字符串；headers 与正文的处理与第 2 条一致。
4. 用例：每个改动补确定性用例（`tests/test_mcp.cpp` 或 `tests/test_mcp_tools.cpp`），覆盖：详情含 headers、curl 含 headers、curl 剔除 content-length、body 存在与不存在、脱敏开启时行为、released 记录的行为。
5. 变异验证：例如把 headers 填充删掉 → 对应用例失败 → 恢复后通过。
6. 文档：同步更新 `SKILL.md` 中"current limits"里关于 `get_flow_detail` 与 `export_flow_curl`/`generate_code` 的描述——当前文本明确写着"returns the flow summary ... not a full header/body detail view"和"include only method and URL"，改动后必须改写，不得让文档继续说旧话。

约束：不新增 MCP 工具、不改 `mcp/surface.cpp` 的 43 个工具名、不改 `query/capture_index.*`、不改 `tools/advanced.*`、不放宽脱敏、不改 23/42/13/43/22 契约计数、不把 headers 写进日志。
验收：详情与导出能力可用；用例覆盖上述场景；变异验证通过；`SKILL.md` 与实现一致；完整门禁退出码 0。
快速验证：`ctest --test-dir build/native-host -R "MCP" --output-on-failure`；`node --test test/ohos_native_backend_ui_test.cjs`。
停止条件：需要新增 MCP 工具、需要改脱敏策略或契约、需要改索引结构时，停下等批准。
回复：按四段写，附新增用例名、返回字段清单、脱敏行为说明、变异结果。
```

---

### 提示词 3：MCP 列表分页与搜索范围

```text
你在补齐 Aquascope 的 MCP 列表与搜索能力。任务：让 `list_flows` 接受分页与过滤参数，并评估 `search_flows` 的搜索字段扩展。**不新增 MCP 工具、不改索引层常量。**

已知事实（2026-12-13 实测，先核对）：
- `constexpr uint32_t kListLimit = 200;`（`mcp/dispatcher.cpp:14`）。
- `ListFlows(context)`（`mcp/dispatcher.cpp:71-91`）**签名不接收 arguments**，固定 `Query(0, kListLimit, &page)`，返回 `records` + `total`。分发处 `if (name == "list_flows") return ListFlows(context);`（约 L637）直接丢弃 `arguments_json`。
- `SearchFlows`（`mcp/dispatcher.cpp:94-145`）：先 `Query(0, kListLimit, &page)`，把每条 summary 转成 `SearchDocument`（只有 record_id/method/url/status/started_ms），再 `query.fields = {query::SearchField::kUrl}`，只搜 URL。
- 索引层 `kSummaryWindow = 200`（`query/capture_index.h:22`）——这是索引侧窗口，与 MCP 的 `kListLimit` 是两个常量，不要混改。
- `SKILL.md` 明确写着 `list_flows` "currently ignores filtering/paging arguments"、`search_flows` "searches URLs only among the same current-index batch of up to 200 records"。

请完成：
1. `list_flows`：接受 `offset` / `limit`（默认与上限需明确，例如默认 50、上限 200），并评估是否接受 `method` / `status` / `host` 过滤。**先核对 `query::Query` 与 `query::Search` 现有能力**，只接入已存在的过滤维度，不要为了参数在索引层新造能力。若某维度索引不支持，就不接该参数，并在文档写明"不支持"而不是静默忽略。
2. 保持向后兼容：不传参数时的行为必须与现在一致（或明确记录行为变化及理由）。`total` 语义保持为索引总数，不因分页改变。
3. `search_flows`：评估把 `fields` 从 `{kUrl}` 扩展到包含 method / status 的可行性与代价（需要先确认 `query::SearchField` 有哪些枚举值）。若可行则实现并补用例；若代价过高（需要索引层改造），给出量化理由并保持现状，**不要静默跳过**。
4. 明确"搜索范围仍是当前内存索引的 200 条窗口"这一限制是否可改进；不可改进时在 `SKILL.md` 保留说明。
5. 用例：分页边界（offset 越界、limit 为 0、limit 超上限）、过滤命中与不命中、默认行为回归、空索引。
6. 变异验证：例如把 `offset` 忽略 → 分页用例失败 → 恢复。
7. 文档：同步 `SKILL.md` 中 `list_flows` / `search_flows` 的限制描述。

约束：不新增 MCP 工具、不改 `mcp/surface.cpp`、不改 `query/capture_index.*`（含 `kSummaryWindow`）、不改 23/42/13/43/22、不放宽脱敏。
验收：分页与已支持的过滤可用；默认行为有回归用例；不支持的维度在文档写明；完整门禁退出码 0。
快速验证：`ctest --test-dir build/native-host -R "MCP" --output-on-failure`。
停止条件：需要在索引层新增过滤能力或改 `kSummaryWindow` 时，停下给方案。
回复：按四段写，附参数清单（名称/类型/默认值/上限/是否支持）、新增用例名、变异结果、未支持维度的量化理由。
```

---

### 提示词 4：契约新鲜度门禁修复（writers.md 内容校验）

```text
你在修复 Aquascope 的一个门禁漏洞。任务：让 `tool/storage_inventory.py --check` 校验 `contracts/writers.md` 的**内容**，而不只是存在性。

已知事实（2026-12-13 实测，先核对）：
- `storage_inventory.py` 的 `--check` 分支（约 L236-251）对 `writers.md` 只做存在性判断：`if not (CONTRACTS / "writers.md").exists(): print("missing writers.md", ...)`，**不比较内容**。
- 写入分支（约 L263）直接 `(CONTRACTS / "writers.md").write_text(writers, ...)`。
- 实测：执行写入模式会改写 `contracts/writers.md` 共 15 行——既有写入点行号漂移（`capture/materialize.cpp`、`runtime/capture_session.cpp`、`tls/cert_authority.cpp` 等），并**新增两个未登记的写入点**：`runtime/certificate_editor.cpp:117`（CA 导出写盘）与 `runtime/native_backend.cpp:705`（`.aquascope/config.cnf` 原子替换）。
- 实测：执行 `--check` 却返回**退出码 0**，不报 stale。即仓库内清单已落后于源码，门禁不会发现。
- `build_writers()`（约 L200）从源码提取写入点并生成 Markdown。
- 门禁阶段 `contracts`（`tool/ci_native.ps1:55`）会调用该脚本的 `--check`。
- 注意：本次分析中该文件已被恢复原状，`contracts/` 当前无未提交改动。

请完成：
1. 修复 `--check`：把 `writers.md` 纳入内容比较，与其他 `generated` 项一致（`path.read_text(encoding="utf-8") != payload` 即 stale）。
2. 决定清单的处置：既然清单已落后，先跑一次写入模式更新 `contracts/writers.md`，把两个新写入点登记进去；**这是本条唯一允许的 `contracts/` 改动**，且必须在回复中列出新增与漂移的条目。
3. 评估新增写入点是否需要纳入存储事务/写入协调审计视野（`runtime/write_coordinator.cpp`）；若需要，给出方案而不是直接改协调逻辑。
4. 用例：为 `--check` 补确定性测试（例如 `test/test_storage_inventory*.py` 或等价位置），覆盖：清单一致 → 退出 0；清单被篡改 → 退出非 0 且报 `writers.md`；清单缺失 → 退出非 0。
5. 变异验证：手工改 `contracts/writers.md` 一行 → `--check` 失败 → 恢复后通过；再验证完整门禁的 `contracts` 阶段确实会因此失败。
6. 文档：在 `docs/ohos-tracked-verification-evidence.md` 或 `docs/ohos-ci-gate.md` 记录该漏洞、修复与两个新写入点。

约束：除 `contracts/writers.md`（由生成器写入）外不改其他 `contracts/**`；不改 22 条存储路径；不改 `tool/audit_coverage.py`；不改 23/42/13/43/22 计数；不提交、不推送。
验收：`--check` 能捕获内容漂移；用例覆盖三种情形；变异验证通过；完整门禁退出码 0；`writers.md` 已含两个新写入点。
快速验证：`python tool/storage_inventory.py --check`（改前应报 stale writers.md）；`python tool/storage_inventory.py`（更新清单）；再 `--check`（应退出 0）。
停止条件：需要改 22 条存储路径、写入协调语义或其他契约文件时，停下给方案。
回复：按四段写，附清单 diff 摘要（新增/漂移条目）、新增用例名、变异结果、写入协调评估结论。
```

---

### 提示词 5：版本模型收口（API 25 判定流程 / API 27+ 清单模板）

```text
你在收口 Aquascope 的版本模型口径。任务：给 API 25 一个不靠猜测的判定流程，为 API 27+ 产出适配清单模板，并清理文档里残留的旧口径。

已知事实（2026-12-13 实测，先核对）：
- 三层模型（`AGENTS.md:8`）：API 26 / 26.0.1.120 为编译、目标与验收基线；API 20–25 为向下兼容范围（最低 `60000020`）；API 27+ 为向上适配，未验证不得声称完成。
- `tool/build_sdk_compat.ps1` 支持 `-Api 20–24`（20=6.0.0(20)、21=6.0.1(21)、22=6.0.2(22)、23=6.1.0(23)、24=6.1.1(24)），校验 `SdkVersion` 与 `-Api` 一致并要求 `targetAPIVersion=260001026`；API 25 未在官方清单，脚本默认拒绝猜测。
- 兼容包均由 API 26 编译器降低 `compatibleSdkVersion` 构建（不是旧 SDK 编译）；NDK 目标为通用 `aarch64-linux-ohos`，未证明旧系统 syscall 兼容。
- API 20–21 无 `protectProcessNet`，自环保护依赖包名过滤（`docs/ohos-api-compatibility.md`、`docs/ohos-device-acceptance-matrix.md`）。
- 签名包实测 `minAPIVersion=60000020`、`targetAPIVersion=260001026`、`apiReleaseType=Beta1`。

请完成：
1. API 25：**不要猜映射**。给出"官方清单缺失时的判定流程"（查证来源 → 找到则补映射并跑 `-Api 25` 构建 + 包测试 → 找不到则保持拒绝并记录），结论写进 `docs/ohos-ci-gate.md` 的版本矩阵。不得用相邻版本号推断。
2. API 27+：产出适配清单模板（需核对的 `.d.ts` 能力、行为变更评审项、必须重跑的基准与用例、设备验证项、措辞规则），并明确"当前无 API 27 SDK，本轮不产出适配结论"。
3. 低版本风险登记：把"API 20–21 无 `protectProcessNet` → 自环保护靠包名过滤"与"通用 native 目标未证明旧 syscall"写成设备验收前置检查项（进 `docs/ohos-device-acceptance-matrix.md`），不要用代码改动掩盖。
4. 一致性检查：确认 `AGENTS.md`、三语 README、`docs/ohos-ci-gate.md`、设备矩阵中没有残留"API 26 独占"表述或旧基线数字（如 CTest 63 / Node 156）；发现就改文档，不要改代码迁就。当前正确基线是 CTest 65 / Node 188。
5. 顺带核对：本次新加的 `ohos.arkui.UIMaterial.state` metadata 在版本文档中是否有正确描述（API 26 生效、API 20–25 安全忽略、无运行时分支）。

约束：不改 `ohos/build-profile.json5`（需授权）、不降低 target、不把兼容包说成旧 SDK 验证、不预称 API 27+ 完成、不改契约计数、不改源码。
验收：若仅文档改动，仍需说明未改代码并跑一次门禁或给出不跑的理由；版本矩阵与风险登记已更新。
快速验证：`python test/ohos_native_build_test.py`（配合 `AQUASCOPE_TEST_HAP`）；`powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_sdk_compat.ps1 -Api 20`（已有档位抽查）。
停止条件：需要联网查官方映射而环境不允许时，记录"待查证"并保持脚本拒绝；需要改受保护构建配置时停。
回复：按四段写，附映射判定流程与结论、适配清单模板、文档一致性修正清单。
```

---

### 提示词 6：TLS 细分错误码入 UI 契约（需批准）

```text
你在收口 Aquascope 的出站错误可见性。任务：把 native 已细分的 TLS 失败码接到 UI 错误契约与三语文案上。**扩展错误契约需要用户批准**；未获批准时只允许产出映射表、文案草案与文档更新，不得改 `contracts/**`、`NativeUiErrors.ets` 与资源文件。

已知事实（2026-12-13 实测，先核对）：
- `native-backend/src/tools/http_client.cpp`（约 L500-533）已把 TLS 失败细分为 `tls_init_failed`、`tls_certificate_expired`、`tls_hostname_mismatch`、`tls_untrusted_chain`、`tls_certificate_invalid`、`tls_handshake_failed`。
- `contracts/baseline/ui-errors.json` **没有** `tls_*`（只有 `client_certificate_expired`）；`ohos/entry/src/main/ets/nativeui/NativeUiErrors.ets` 也没有对应 `case`，未知码回退原文。
- 剩余窗口（`review.md` 已记录）：DNS 与阻塞 `connect` 不可即时中断；WebSocket 判定与连接之间仍有窗口；`remote_url` 只校验与持久化、不拉取；`confirm:true` 不是真人审批。

请完成：
1. 映射方案：6 个 `tls_*` → 现有错误码或新增码 → 三语文案 key（`resources/{base,en_US,zh_CN}/element/string.json`）→ 用户可见文案；给出"复用现有码 vs 新增码"的取舍与影响面（`contracts/baseline/ui-errors.json`、`contracts/errors.json`、`NativeUiErrors.ets`、相关 Node 用例）。
2. 未获批准时：只写方案与文案草案，**不改**契约与资源；获批后再实现，并为每个码补一条解析断言用例。
3. 文档：更新 `docs/ohos-outbound-egress-policy.md` 的"仍然防不住的边界"，把 DNS / connect 不可中断、WebSocket 窗口、`remote_url` 不拉取写成明确条目；不得把 `confirm:true` 描述成真人审批。
4. 不要改 native 的 TLS 分类逻辑（已完成），不要为了文案改 `kPublicOnly` 等出站策略。

约束：未获批准不改契约基线与资源文件；不改 23/42/13/43/22；不关闭 TLS 校验；不新增权限。
验收：未获批时交付方案 + 影响面清单；获批后完整门禁退出码 0 且每个码有用例。
快速验证：`node --test test/ohos_native_backend_ui_test.cjs`；`ctest --test-dir build/native-host -R "ADV.http|TLS.mitm" --output-on-failure`。
停止条件：需要改 `contracts/**` 或新增错误码时，停下等批准。
回复：按四段写，附映射表、影响面清单与当前批准状态。
```

---

### 提示词 7：发布准备与外部条件包

```text
你在为 Aquascope 做发布准备盘点与外部条件执行单。任务：产出一份"上架前置盘点表"和四份外部条件执行单。**本条不执行任何需要签名材料、设备、runner 或联网安装的动作。**

已知事实（2026-12-13 实测，先核对）：
- SDK：`apiVersion=26`、`version=26.0.1.120`、`releaseType=Beta1`——**应用市场上架需要 Release 类型 SDK**。
- 签名：HAP 已签名但 profile 类型未核；`hap-sign-tool verify-app` 对 Release 包返回 `verify-app success`。**不得读取 `.sign/**` 或签名配置**。
- 安装四道门（`docs/ohos-install-coverage.md`）：版本门（min=API 20，通过）、形态门（phone+tablet+2in1，通过）、ABI 门（仅 arm64-v8a，x86_64 未覆盖）、签名门（未闭环）。
- x86_64 若要覆盖：`build_openssl_ohos.ps1` 增 ABI 参数 + CMake 按 `OHOS_ARCH` 选 OpenSSL 目录 + 模块级 `abiFilters` 增项（模块级文件，非根签名文件）。
- 设备：`hdc list targets` 当前为空；11 项设备验收（`tool/device_acceptance.py --list`：5.1/5.2/5.3/5.4/5.5/5.6/5.7/5.10/5.13/5.14/5.16）仍 blocked，`unverified=11`。
- runner：自托管 runner 未注册；`.github/workflows/native-gate.yml` 已有 Preflight（SDK 断言、20 GB、长路径）。
- sanitizer：ASan/UBSan 与 libFuzzer 本机不可运行（`mingw-w64-ucrt-x86_64-compiler-rt` 已装但只有 builtins/fuzzer/profile，无 asan/ubsan）。
- 发布瘦身：`dist/unsigned/*.hap` 继续跟踪（方案 C），未获批不得迁移。

请完成：
1. 上架前置盘点表：逐项列"阻塞项 / 前置条件 / 责任方 / 当前状态 / 可验证的判定方式"。至少覆盖：SDK releaseType、AGC 发布证书、release profile、x86_64 ABI（若需要）、`unverified=11`、应用市场审核材料（截图、隐私政策、权限说明）。**不要读取或推断任何签名秘密**。
2. 设备 11 项执行单：更新事实（设备当前未连接），保留每项的"前置 / 步骤 / 通过标准 / inconclusive / 清理"结构，标注 blocked 原因。不改 `unverified` 计数。
3. runner 执行单：预检 → 注册 → 成功运行 → 失败运行两次的完整步骤与证据格式（run URL、run id、commit SHA、runner 名/标签、SDK 行、CTest/Node 计数、HAP 哈希、artifact SHA-256）。引用 `docs/ohos-ci-gate.md:98` 的既有证据要求。
4. sanitizer 执行单：写明当前不可用的具体原因与"要具备什么才能跑"，不得把不可用写成"已通过"。
5. 发布瘦身：只更新事实与差异，保留方案 C，不迁移、不改 workflow、不取消跟踪。
6. 差异说明：与 R4/R5 的执行单相比，哪些条件变了、哪些没变。

约束：不读 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；不执行设备、runner、联网安装；不改 `unverified` 计数；不提交、不推送；不把 blocked 写成 pass。
验收：五份产物齐备且状态标注正确；无任何越权动作。
快速验证：`python tool/device_acceptance.py --list`；`python tool/device_acceptance.py --dry-run --only 5.4,5.14 --out build/device-test/dryrun-r6.json`（dry-run 不接触设备）。
停止条件：需要设备、runner、签名材料或联网安装时，停下并记录 blocked。
回复：按四段写，附五份产物的路径、阻塞项清单、需要用户决策的事项。
```

---

## 建议顺序

1. **提示词 1**（工作区收敛；获批后提交，后续所有改动建立在干净基线上）
2. **提示词 4**（契约新鲜度门禁；纯本地、改动小、修掉审计盲区）
3. **提示词 2**（MCP 详情与导出；产品价值最高）
4. **提示词 3**（MCP 列表分页与搜索；与 2 共用文件，在 2 之后）
5. **提示词 5**（版本模型收口；纯文档）
6. **提示词 6**（TLS 错误码方案；契约扩展需批准）
7. **提示词 7**（发布准备与外部条件包）

每条完成后更新 `review.md` 的证据与残余风险；`unverified=11` 保持不变，直到真实设备证据出现。若某条判定为"不做"，必须留下量化理由与可见性补救，而不是静默跳过。

## 本轮明确不做

- 不重新引入 Flutter/Dart 或任何跨平台源码树；不改 23/42/13/43/22 契约计数、`flutter.` 前缀兼容编码、拦截器优先级与通配符语义。
- 不新增 MCP 工具（`history_id` 归档读取属于新增能力，本轮只做方案评估，不实现）。
- 不为暴露 headers 而放宽脱敏策略；不改 `kSummaryWindow`、`kMaxRetainedFramesPerRecord`。
- 不改普通大正文整段缓冲的语义（64 MiB 上限保持不变）。
- 不改 h2c CONNECT 默认字节隧道语义；不做 h2 优先级树与服务端推送。
- 不提交、不推送、不改写历史、不改发布 workflow、不取消跟踪 `dist` HAP（除非单独获批）。
- 不读取或输出 `.sign/**`、`ohos/build-profile.json5`、`local.properties`。
- 不把 sanitizer 不可用写成"已通过"，不把 `blocked` / `inconclusive` 写成 pass，不把主机测试当成设备验收；不删用例、不放宽断言、不改审计计数。
