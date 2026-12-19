# Aquascope 后续规划（Plan R17）

生成日期：2026-12-16 06:25。依据：工作区实测（`HEAD=87e19cf` + R16 未提交改动）、`build/ci-r16-full.log`、`review.md` R12–R16、`docs/ohos-surge-compat.md`、`docs/ohos-release-proposal-r16.md`、`docs/ohos-push-decision-r16.md`、`tool/check_surge_docs.py`、`tool/bench_native.py` 与 `native-backend` 源码。
**前提：当前阶段不进行实机验证**——所有设备相关项挂起，只做主机侧可验证的工作。

---

## 一、现状（2026-12-16 06:25 实测）

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| Git | `HEAD=87e19cf`；本地领先 `origin/master` **17 个提交（未推送）**；R16 改动仍在工作区（12 个已修改 + 4 个未跟踪），**未提交** | `git status -sb`、`git diff --stat` |
| 完整门禁 | `tool/ci_native.ps1` 退出 0，`CI_TOTAL 76.35s`；Debug/Release HAP 与 API 20 兼容 HAP 包检查通过 | `build/ci-r16-full.log`（`EXIT=0`） |
| 测试 | CTest **66/66**、Node **216/216**（fail 0） | 同日志 |
| 审计 | `blocking=0`、`contract_mismatch=0`、`stale=0`、`integration_errors=0`、`unverified=11`、`stable_error=63`、`runtime_error=62` | 同日志；`review.md` R16 §7 |
| 契约 | 23 方法 / 44 功能 / 13 操作 / 51 MCP 工具 / 24 存储路径 / 118 错误码 | `contracts/*.json`、`check_surge_docs.py` |
| 版本 | 仍 **1.0.1 / 1000001**，无 tag、无推送 | `ohos/AppScope/app.json5` |
| R16 新增 | `tool/check_surge_docs.py`（已接入 `contracts` 阶段，自检 5/5）、`script::RuleFetchUrlError` + `GuardedRule*Fetch`、H2 关闭流归还连接信用、H1 keep-alive 复用 + H2 流控端到端用例、坏导入原子性用例、B1/B2/B3 三份文件 | `git diff`、实跑 `check_surge_docs.py` 退出 0 |
| 设备 | 无授权设备，**本轮及后续规划均不进行实机验证**；11 项保持 `unverified` | 用户决定 + `review.md` R16 §8 |
| 环境 | MSYS2 g++ 16.2.0 编译 `-fsanitize=address` / `-fsanitize=undefined` 探针均失败（exit 1），sanitizer 仍不可用 | 本次探针 |

---

## 二、复核发现（按严重度排序）

### 2.1 R16 收口记录与实际工作区不符（可信度问题，优先）

`review.md` R16 §3 声称：

- 新增宿主用例文件 `native-backend/tests/test_script_host.cpp`（含 `whoami`/`uid`/`gid`、`$httpClient` 误用、`File` 越界三组）——**该文件不存在**，全仓 `native-backend/tests`、`test/` 中也搜不到 `whoami`/`getuid` 断言。
- "私网与 `169.254.169.254` 得到 `blocked_address`；拒绝发生在建立连接之前"——R16 新增断言只在 `test_script.cpp::TestRuleFetchPolicy`：用桩 handler 验证 URL 语法层（`https` 方案、凭据、CR/LF、2048 长度）在到达 transport 前被拒；**没有任何新断言**在脚本/运行时装配路径上验证私网/元数据字面量的 `blocked_address`（该 token 的现有用例只在 `test_http_client.cpp` 的 `tools::ExecuteHttp` 单元层）。
- 列出的三条变异失败文本（`FAIL: File read rejects a path outside SupportRoot`、`FAIL: $httpClient rejects http`、`FAIL: $httpClient blocks a private address`）在当前测试源码中均不存在，`build/` 下也没有对应变异日志。
- 同一条目 §7 又写"新增用例全部落在既有测试文件内"，与 §3 自相矛盾。

结论：A2 的 URL 层守卫有真实代码与用例，但"私网/元数据拒绝面"与"三组宿主用例"的记录**不可复核**。按"只追加不改旧结论"的约定，R17 必须在 `review.md` 追加勘误并补出真实证据，不得沿用该段表述。

### 2.2 B2 发布提案存在事实错误（等批准文件必须准确）

`docs/ohos-release-proposal-r16.md`：

- `versionCode` 建议 `1000001 → 1000010` 并称"与 1.1.0 语义对齐"——按既有编码 `major*1000000 + minor*1000 + patch`（`review.md` R7 段已写明），**1.1.0 应为 `1001000`**。
- 变更清单轮次错位：把"规则稳定 id、按 id/序号双轨寻址、启动回填"记在 R12、把 Surge 兼容层记在 R13，而 `review.md` 的 R12 = Surge 兼容层基础、R13 = `requires-body`/`[MITM]` 接线、R14 = HTTP/1.1 头部阶段 + 内嵌 Map Local、R15 = HTTP/2 头部阶段/正文替换/类别开关；稳定 id 实现提交（`3000386`、`b488edf`）早于本轮记录，提案引用的 `rule_identity*` 路径也不存在。
- 回滚段写"R16 只新增文档、检查器与两处协议修正"，漏了 R16 的真实运行时改动：`script/host.h` 的出站守卫与 `native_backend.cpp` 的 `GuardedRule*Fetch` 装配（以及 `protocol.cpp` 两处流控归还）。

### 2.3 文档/索引小漂移

- `docs/ohos-surge-compat.md` §8 标题仍是"验证记录（2026-12-15）"，正文已混入 2026-12-16 的 R16 条目。
- `docs/README.md` 未收录 R16 新文档（`ohos-release-proposal-r16.md`、`ohos-push-decision-r16.md`）。
- `tool/check_surge_docs.py` 只核 4 个文档 + 固定行模板；`docs/README.md` 索引、§8 日期不在检查范围。

### 2.4 无正文响应状态码语义不完整（真实代码缺口）

`native-backend/src/runtime/protocol.cpp:864`、`:1447` 只对 `HEAD`/`204`/`304` 抑制正文；`docs/ohos-surge-compat.md` §4 与 `requires-body` 守卫也只排除 `1xx/204/304`。**`205 Reset Content` 与全部 `1xx` 未纳入**：下游可能发出 DATA/正文，上游 205 正文可能进入转发与捕获。属于主机可验证的协议语义缺口，与设备无关。

### 2.5 门禁对临时文件占用仍不健壮（`PLAN_ROUND10.md` P0 遗留）

`tool/ci_native.ps1` 与 `ohos/build-native.ps1` 中没有对 `Failed to delete the file`（`SignHap` 阶段临时文件占用）的单次重试或"环境占用"分类（grep 0 命中）；并发 hvigor/IDE 占住 temp 会让整轮门禁判红且与代码失败无法区分。

### 2.6 性能基准覆盖缺口

现有套件：`p2`（索引/连接/正文/事件/规则/H2 头）、`p3`（HTTP/1.1、h2c、解压、2000 历史、200 HAR、350 规则）、`p3x`（历史 2k/20k/100k、HAR/zip 1k/10k、大小样本解压）、`memory`。**没有 Surge 规则/插件路径的基准**（4096 条规则扫描、URL-REGEX、插件改写/脚本开销），也没有 h2 SSE 长连接指标。zip 导出与大历史已覆盖，不再重复挂账。

### 2.7 待判定风险：Surge 正则的 ReDoS 面

Surge 模块的 `[URL Rewrite]`/`[Map Local]`/`[Header Rewrite]`/`[Script]` 用 `std::regex` ECMAScript 在请求主路径匹配，模式长度上限 4096、无匹配时间预算；恶意模块可用嵌套量词拖住请求线程。本轮只做评估与建议，不改语义（如要收紧需单独批准，因为会改变可导入模块的接受范围）。

---

## 三、范围与明确不做

**本轮做**：记录与提案纠偏、出站拒绝面端到端补证、无正文状态码统一、门禁健壮性、Surge 性能基准、ReDoS 评估。
**本轮不做**：

- **不进行实机验证**：不安装 HAP、不跑 `hdc`、不调用 `device_acceptance.py` 的自动化分支；11 项 `unverified` 与 B1 执行单保持原样，不用 dry-run/主机结果替代。
- B2/B3 的执行（改 `app.json5`、打 tag、`git push`）——等用户单独批准；R16 未提交改动不代替用户决定归属。
- 功能扩张：`PROXY` 节点选择/上游分组、`[URL Rewrite]` 命名捕获与 `%` 解码、更多模块章节、远程模块订阅；UI 表单补 `noResolve`/派生 MITM 主机名展示——只进候选池，需产品批准另排。
- 稳定 rule id 的后续分期、契约计数/存储路径/错误码变更、Flutter/Dart 回流、sanitizer 覆盖声明。

**不变量**：23 方法 / 44 功能 / 13 操作 / 51 MCP 工具 / 24 存储路径 / 118 错误码；拦截器优先级与匹配语义；`third_party/{brotli,zstd,quickjs-c-bridge}` 保留；不读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`；测试计数只增不减；审计计数不手改。

---

## 四、阶段计划

| 阶段 | 内容 | 退出条件 | 失败时 |
| --- | --- | --- | --- |
| **P0 纠偏** | `review.md` 追加 R17 勘误（指明 R16 §3 两处不实记录与三条不可复核变异）；修正 `docs/ohos-release-proposal-r16.md`（1001000、变更清单按实际提交列示、回滚段补 `script/host.h`+`native_backend.cpp`+`protocol.cpp`）；`docs/ohos-surge-compat.md` §8 拆日期；`docs/README.md` 收录两份 R16 文档 | 四份文档改动只涉及记录/索引；`check_surge_docs.py` 仍退出 0；不改任何代码行为 | 不修改 `review.md` 旧段落，只追加 |
| **P1 A1 出站拒绝面补证** | 在**运行时实际装配的路径**上证明私网/环回/链路本地/元数据拒绝：`GuardedRuleFetch`/`GuardedRuleRequestFetch` 对 `https://127.0.0.1:9/`、`https://[::1]/`、`https://10.0.0.1/`、`https://169.254.169.254/latest`、`https://[::ffff:127.0.0.1]/`、`https://[fe80::1]/` 返回 `blocked_address` 且不发包；对 `$httpClient`（`RequestFetchHandler`）同样覆盖；用桩或端口 9 保证不触外网 | 新用例在基线通过；三条变异（去 https 守卫 / `spec.scope` 改 `kAny` / 关 `Guarded*` 包装）分别使对应断言失败并还原；日志留存 | 只测 URL 语法层或只引 `test_http_client` 既有用例算未完成 |
| **P2 A2 无正文语义** | 抽出统一的"状态码允许正文"判定（`HEAD` 或无正文的 `1xx/204/205/304`），用于 HTTP/1.1 与 HTTP/2 下游输出、上游 205/1xx 正文丢弃、`requires-body` 的声明正文判断；同步 `docs/ohos-surge-compat.md` §4 的"排除 1xx/204/304"为含 205 的集合 | H1 合成 205 无正文且 `Content-Length: 0`；H2 合成 205/1xx 不发 DATA；上游 205 正文不进捕获/转发；`requires-body` 守卫对 205 不再要求正文；变异（恢复只判 HEAD/204/304）被杀 | 只改 H1 或只改 H2 算未完成 |
| **P3 A3 门禁健壮性** | `tool/ci_native.ps1`（及必要时 `ohos/build-native.ps1`）对 `Failed to delete the file` 做**有界单次重试**：保留首次日志、仅匹配该串才重试、仍失败则明确标"环境占用，非代码失败"；构建前清理已知 temp 目录 | 离线自检能证明匹配串触发一次重试、其他失败不重试；真实占用场景留一次日志 | 把重试扩大到所有失败或把偶发失败记成"已知问题" |
| **P4 A4 Surge 性能基准** | 在 `native-backend/tests/test_perf_p3.cpp` 或新套件加 Surge 路径基准（如 4096 条混合规则扫描、URL-REGEX 命中/未命中、64 插件表加载）；`tool/bench_native.py` 增套件；记录 median/P95 写入 `docs/ohos-performance-baseline.md` 与 `tool/perf_baseline.json`（只记录；`-Perf` 非阻断） | 至少 1 次可重复采样（≥5 次取 median）并落盘 JSON；数字带采样次数与套件名；不改回归阈值 | 单次采样；用主机数字写设备结论 |
| **P5 A5 ReDoS 评估** | 评估文档：触发面（四类正则章节 + 规则类型 `URL-REGEX`）、现有上限、威胁模型（本地导入社区模块 + 网络请求触发）、缓解选项与成本（拒绝嵌套量词启发式 / 收紧长度 / 超时不可行性说明 / 仅文档边界）；给出"做/不做/何时做"建议 | 文档含具体代码位置、上限值、选项与建议；不改匹配语义 | 未获批就改模块接受范围 |
| **P6 收口** | 完整门禁 `tool/ci_native.ps1`（含 Debug/Release HAP）；追加 `review.md` R17；状态表与改动清单；确认未提交/未推送 | CTest ≥66、Node ≥216；`blocking=0`、`contract_mismatch=0`、`stale=0`、`integration_errors=0`、`unverified=11`、`stable_error=63`、`runtime_error=62` 不变；A1–A5 各有证据块 | 未完成项写"未完成"，不凑数 |

### 为什么是这个顺序

1. P0 先修"已写进 `review.md` 的不实记录"和"等批准的提案数字错误"——它们比任何新代码更能误导后续会话，且不涉及行为改动，成本最低。
2. P1 是 A2 唯一真正缺的证据面；现有测试只证明了 URL 语法层，私网/元数据拒绝必须走运行时装配路径才可信。
3. P2 是真实协议语义缺口（205/1xx），主机可闭环，与 Surge/通用转发都相关。
4. P3 是 `PLAN_ROUND10.md` 遗留的工程可靠项，早做避免下一轮合并再次被偶发占用打红。
5. P4/P5 是记录与判定类事项：先有数字和结论，功能是否扩张留待用户决策。

---

## 五、逐项判据

| 条目 | 交付物 | 通过证据 | 仍算未完成的情形 |
| --- | --- | --- | --- |
| P0 纠偏 | `review.md` R17 勘误 + 修正后的 B2 + §8 日期拆分 + `docs/README.md` 索引 | 文档改动 diff；`check_surge_docs.py` 退出 0；B2 中 `1001000` 与提交清单可核对 | 直接改 R16 旧段落；或只在聊天里说"记错了" |
| A1 出站拒绝面 | 脚本/运行时测试用例 | 6 类字面量目标均返回 `blocked_address` 且未发包；三条变异被杀并还原；日志路径 | 只测 `https` 方案层；或把 `test_http_client` 既有用例当新增证据 |
| A2 无正文语义 | 统一判定 + H1/H2 用例 + 文档 | 205/1xx 在 H1、H2、上游清体、`requires-body` 四处行为一致；变异被杀 | 漏 1xx 或只改单侧协议 |
| A3 门禁健壮性 | 脚本改动 + 自检 + 占用场景日志 | 仅匹配串重试一次、首日志保留、其他失败不重试；注入验证 | 无差别重试全部失败 |
| A4 性能基准 | 基准套件 + JSON + 基线文档 | ≥5 次采样、median/P95、采样次数与套件名、数字与命令 | 单次采样；改阈值为通过 |
| A5 ReDoS 评估 | 评估文档 | 含触发面、上限、威胁模型、两个以上缓解选项与建议 | 未批准就改语义 |

---

## 六、风险

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| P1 用端口 9 或桩测试时误触真实网络 | 违反本机不出网约定或测到外部依赖 | 只对字面量拒绝路径断言；允许路径用桩 handler；不解析外部域名 |
| P2 改动 HTTP/2 下游输出影响既有 H2 用例 | 66/66 变红或破坏既有合成响应语义 | 先落失败用例复现，再改判定；只新增无正文状态码分支 |
| A3 重试掩盖真实构建失败 | 代码缺陷被当环境问题放过 | 仅匹配 `Failed to delete the file` 单次重试；保留首份日志；失败分类写日志 |
| A4 基准受共享主机负载波动 | 基线失真 | 沿用 `bench_native.py` 5 次采样 + median + best 判定；带套件与时间 |
| P0/B2 修改等批准文件被误当批准 | 越权改版本/推送 | 文件状态保持"等批准"；`app.json5` 不动、无 tag、无 push |
| 设备持续不可用 | 11 项长期 `unverified` | 按用户决定不进行实机验证；不降计数、不写 pass |

---

## 七、需要用户决策的事项

1. **R16 工作区归属**：是否批准把当前 R16 改动（12 改 + 3 新增文件）单独提交？R17 是否另起提交？`git push`（17 个本地提交 + 新增）是否另行批准？（默认：本轮不提交、不推送。）
2. **B2 版本方案**：修正为 `1.1.0 / 1001000` 后，是否批准执行改版本与打 `v1.1.0` tag？（默认：只保留修正后的提案，不执行。）
3. **ReDoS 缓解与功能池**：是否排期收紧模块正则/新增 Surge 语义/UI 字段？（默认：只出评估，不排期。）
4. **设备挂起**：确认 11 项 `unverified` 维持原状，直到有授权设备并另行批准。

---

## 八、收口产物

- `review.md` R17 段落（含 R16 勘误、每条命令/退出码/计数/变异/日志路径）。
- 修正后的 `docs/ohos-release-proposal-r16.md`、日期拆分后的 `docs/ohos-surge-compat.md` §8、更新后的 `docs/README.md`。
- A1–A4 的用例/脚本改动与变异证据；A4 的 `build/perf/<date>/` JSON 与 `docs/ohos-performance-baseline.md` 追加段；A5 评估文档。
- 完整门禁日志 `build/ci-r17-*.log`（退出码 0，含 HAP）。
- 状态表（A1–A5 / P0）、改动文件清单、未提交/未推送说明。

---

## 九、总目标提示词（可直接投喂）

```text
你的目标：在 Aquascope 鸿蒙原生工程（工作区 C:/Users/Administrator/Desktop/Aquascope，HEAD 87e19cf + R16 未提交改动）中，按 PLAN_ROUND17.md 完成主机侧工作。当前阶段不做任何实机验证。

先读：AGENTS.md、PLAN_ROUND17.md、review.md 的 R12–R16 段落、docs/ohos-surge-compat.md；不要一次读完 review.md。

执行顺序：
P0 纠正记录与提案：review.md 追加 R17 勘误（R16 §3 的 test_script_host.cpp 不存在、私网 blocked_address 断言与三条变异文本不可复核）；修正 docs/ohos-release-proposal-r16.md 的 versionCode 为 1001000、变更清单按提交列示、回滚段补全；docs/ohos-surge-compat.md §8 拆日期；docs/README.md 收录 R16 两份文档。
P1 补 A1 出站拒绝面证据：在运行时装配路径（GuardedRuleFetch / GuardedRuleRequestFetch + kPublicOnly）证明 127.0.0.1 / [::1] / 10.0.0.1 / 169.254.169.254 / [::ffff:127.0.0.1] / [fe80::1] 在发包前被拒并返回 blocked_address；三条变异（去 https 守卫、scope 改 kAny、去掉 Guarded 包装）分别被杀并还原。
P2 统一无正文状态码判定（HEAD / 1xx / 204 / 205 / 304），覆盖 HTTP/1.1 与 HTTP/2 下游、上游清体、requires-body 守卫；补用例与文档 §4；变异杀死。
P3 门禁对 Failed to delete the file 做有界单次重试并区分环境失败；注入验证。
P4 加 Surge 性能基准并记录 median/P95 到 perf baseline（只记录，不放宽阈值）。
P5 写 ReDoS 评估文档（不改匹配语义）。
P6 跑完整 tool/ci_native.ps1（含 HAP），追加 review.md R17，输出状态表与改动清单。

硬性规则：
- 不进行任何实机验证：不安装 HAP、不跑 hdc、不跑 device_acceptance 自动化；unverified 保持 11，不用主机结果替代设备结论。
- 不提交、不推送、不打 tag、不改 app.json5；B2/B3 保持"等批准"。
- 不删用例、不放宽断言、不手改审计计数；不改 23/44/13/51/24/118；不读 .sign/**、根 ohos/build-profile.json5、local.properties。
- 不改 review.md 旧段落，只追加。

每完成一条给出证据块：命令、退出码、CTest/Node 增减、审计计数、变异结果、日志路径。
最终输出：A1–A5 / P0 状态表、改动文件清单、未提交/未推送说明、仍未验证项、需要用户决策的事项。
```
