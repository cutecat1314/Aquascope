# Aquascope 优化提示词集（第五轮 · 10 项 · 热路径 / 导出 / 索引 / 并发 / 门禁收口版）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
本文件承接 `OPTIMIZATION_PROMPTS.md`（R1 治理）、`OPTIMIZATION_PROMPTS_ROUND2.md`、`OPTIMIZATION_PROMPTS_ROUND3.md`、`OPTIMIZATION_PROMPTS_ROUND4.md`，**不覆盖**它们，也不重复其中已完成的施工。

## 本轮定位（与 R4 的差异）

R4 已收口：出站四条边、离线依赖缓存 + SDK 断言 + 产物指纹、主机性能测量、HTTP/1.1 / h2 / HPACK 畸形语料、上游 h2 并发多流 + trailers/GOAWAY/SSE 边界、压缩比上限、64 MiB 正文上限、frame 预览上限。
R4 之后又完成：HarmonyOS 6.0（API 20）最低版本与 API 20–24 兼容构建、三层版本模型、VPN 授权观察与竞态修复、前后台轮询（500 ms / 2000 ms）、快照单次 `JSON.parse`、行搜索索引与元数据缓存、域名分组复用筛选结果、空态组件与对比度/触控优化。

因此本轮**不再做**安全策略、解析语料、h2 语义、兼容构建这些已完成主题，而是转向当前代码里仍可被证据指出的四类剩余成本：

1. **重复计算**：每 500 ms 的快照在 C++ 内做"序列化 → 解析 → 再序列化"，空闲时也不短路。
2. **内存与锁**：HAR 导出一次性取全量记录 + 整文件回读算哈希；索引在锁内做文件 I/O；released 记录不释放。
3. **并发**：MCP HTTP 服务单线程串行处理连接。
4. **工程化**：门禁无阶段计时、三次完整 HAP 构建、115 个未提交条目、API 25/27+ 口径待收口。

每条可独立投喂，建议一次只跑一条，跑完完整门禁再进下一条。第 6（契约扩展）、7（`-PerfCheck` 启用）、8（commit/push）、10（外部条件）需要批准或外部资源，未获条件时只允许产出方案/脚本/证据模板。

## 本轮基线（2026-12-12 实测，引用前请复核）

- **门禁**：最新完整门禁 `build/ci-display-opt1.exit.txt` 为 `CI_EXIT=0`；CTest **64/64**、Node **184/184**；API 20 / Debug / Release 包测试各 **9/9**；审计 `contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`（见 `review.md` 追加段）。
- **契约**：23 原生方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径；`flutter.` 前缀兼容编码不变。
- **版本**：SDK `apiVersion=26`、`version=26.0.1.120`、`releaseType=Beta1`；签名 HAP `minAPIVersion=60000020`、`targetAPIVersion=260001026`、`compileSdkVersion=26.0.1.120`；兼容包 API 20–24 已建（`build/sdk-compat/artifacts/`），API 25 映射未知，API 27+ 未开始。
- **工作区**：`git status --porcelain` 共 **115** 条（102 修改 + 13 未跟踪）；`master` 领先 `origin/master` **3** 个提交；未 commit、未 push。
- **外部条件**：`hdc list targets` 为空（11 项设备验收仍 blocked、`unverified=11` 未减少）；自托管 runner 未注册；ASan/UBSan 与 libFuzzer 本机不可运行；发布瘦身保持方案 C（`dist/unsigned/*.hap` 继续跟踪）。

## 投喂前必读（所有提示词通用）

- **投喂方式**：只复制对应条目的 ```text 代码块；公共章节是给人看的，不要整份粘贴。
- **通用必读**：`AGENTS.md`、`review.md`（尤其 R4 追加段与"解析后列表显示计算优化"）。其余文档按每条提示词点名阅读，不要一次全量读。
- **不变量**：23/42/13/43/22 契约计数、`contracts/baseline/storage.json` 的 22 条路径、`flutter.` 前缀、拦截器优先级与注册顺序、通配符 `*` / 转义 `?` 语义、合成响应行为、抓包与 HAR 既有字段；`third_party/brotli`、`third_party/zstd`、`third_party/quickjs-c-bridge` 必须保留；禁止重新引入 Flutter/Dart。
- **禁令**：不得读取/打印/提交 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；未获明确授权不得 `git commit` / `git push` / 改写历史 / 改发布 workflow / 取消跟踪 `dist` HAP。
- **门禁**（`-HostOnly` 不算验收）：

  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
  # 本机无 pwsh 时：
  $env:PATH = 'C:\msys64\ucrt64\bin;' + $env:PATH
  powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"
  ```

- **计数规则**：不得删用例、放宽断言、改审计计数；CTest ≥ 64、Node ≥ 184 只增不减；重命名/合并用例必须列"旧名 → 新名 + 理由"。
- **测量规则**：性能/内存改动必须"先测基线 → 再改 → 再复测"，给出采样次数与单位；不得用单次采样改写 `tool/perf_baseline.json`；主机数字不得冒充设备数据。
- **诚实性**：`blocked` / `inconclusive` / 未验证不得写成 pass；组件测试通过或 HAP 构建成功不等于生产集成或设备验收。
- **回复格式**：统一按 **"已完成 / 未完成 / 已知边界 / 需要你决策"** 四段，附新增用例名、一次变异验证与证据块。

## 执行协议（所有提示词通用）

0. **事实校验（不动手先做）**：用 `Read`/`Grep` 核对本条"已知事实"点名的文件、行号与行为。任一条不符（例如行号漂移、常量已改、某能力已实现），先停下写"前提不符：<事实> → 实际 <值>"，不要按过期前提施工。
1. **计划（5–8 行）**：列出要改的文件、要加的用例名、回退方式。需要批准或外部条件的条目（第 6/7/8/10）必须先给方案。
2. **小步实施**：只动"文件所有权"表里声明的文件；跨 3 个以上目录先拆步，每步可单独回退。
3. **快速验证**：先跑本条末尾的过滤命令，再跑完整门禁；快速验证失败时不要继续加功能。
4. **完整门禁**：退出码 0，并逐项核对计数与审计。
5. **证据块**（回复末尾固定给出）：

   ```text
   命令：<快速验证 + 完整门禁>
   退出码：<0>
   CTest：64 → <新值>（+N）
   Node：184 → <新值>（+N）
   审计：contract_mismatch=0 / integration_errors=0 / unverified=11
   变异：<改动> → <用例> 失败 → 已恢复
   日志：build/<name>.log
   ```

   `review.md` 只追加不改旧结论（日期、命令、退出码、日志路径、仍未验证项）。证据落点：门禁日志 `build/ci-r5-<item>.log`，设备报告 `build/device-test/`，性能报告 `build/perf/`。
6. **停止条件**（任一命中就停）：需要联网下载或安装系统包、需要设备或 runner、需要改契约/签名/发布 workflow、需要删除或放宽既有用例、需要改协议语义、发现前提与代码不符。
7. **回退**：两次尝试仍无法定位失败，恢复到本条开始前状态，报告失败点与已排除项，不留半成品。

## 文件所有权与冲突

| # | 主要改动 | 不要动 | 冲突处理 |
| --- | --- | --- | --- |
| 1 | `native-backend/src/runtime/native_backend.cpp`、`runtime/capture_session.{h,cpp}`、`tests/test_native_backend.cpp`、`tests/test_production_protocol.cpp`、ArkTS 快照测试 | `contracts/**`、`ohos/entry/src/main/cpp/napi_init.cpp` 注册表 | 与 3 共用 `capture_session.cpp`：先 1 后 3 |
| 2 | `native-backend/src/export/exporter.{h,cpp}`、`tests/test_export*.cpp`、`docs/ohos-performance-baseline.md` | `export/zip.*`、`export/job.*`（只判定不接入）、HAR 既有字段 | 与 3 共用 `capture_index` 读路径：先 2 后 3 |
| 3 | `native-backend/src/query/capture_index.{h,cpp}`、`tests/test_query.cpp`、`tests/test_capture.cpp` | DTO 字段、`QueryStatus` 语义、`kMaxRetainedFramesPerRecord` | 与 2 共用索引；与 1 共用 `capture_session.cpp` |
| 4 | `native-backend/src/mcp/http_server.{h,cpp}`、`tests/test_mcp_http.cpp`、`tests/test_mcp.cpp` | 43 工具、鉴权/确认、绑定策略、`kMaxRequestBytes` | 与 1/2/3 无文件冲突 |
| 5 | `ohos/entry/src/main/ets/nativeui/**`（仅列表/分组渲染）、`test/ohos_native_backend_ui_test.cjs` | 文案与三语资源语义、搜索/分组语义、原生分页常量 | 与 1 共用快照测试：先 1 后 5 |
| 6 | `docs/ohos-outbound-egress-policy.md`、方案文档；获批后才动 `contracts/**`、`NativeUiErrors.ets`、`resources/**` | `tools/http_client.*` 的分类逻辑 | 与 4 无冲突；未获批不得改契约 |
| 7 | `tool/ci_native.ps1`（仅计时与可回退提速）、`tool/bench_native.py`（仅在获批时）、`docs/ohos-ci-gate.md` | 阶段集合、退出码语义、证据集合、审计计数 | 与 9 共用版本文档 |
| 8 | 只读 git 命令 + 切片计划文档 | 任何写 git 索引/历史的动作 | 与全部条目共享工作区，必须最后做 |
| 9 | `tool/build_sdk_compat.ps1`（仅在映射有官方依据时）、`docs/ohos-ci-gate.md`、`docs/ohos-device-acceptance-matrix.md`、三语 README | `ohos/build-profile.json5`、target 版本 | 与 7 共用文档 |
| 10 | `docs/ohos-device-acceptance-matrix.md`、`docs/ohos-native-ui-device-followup.md`、`docs/ohos-ci-gate.md`、`docs/github-unsigned-release.md` | 设备、runner、发布 workflow、`unverified` 计数 | 与 9 共用设备矩阵 |

## 十项状态总览

| # | 主题 | 可执行性 | 当前状态（证据） | 本轮要做的事 |
| --- | --- | --- | --- | --- |
| 1 | 快照轮询热路径 | 本地 | C++ 每轮"序列化→解析→序列化"（`native_backend.cpp:441-484`）；ArkTS 同步调用、500 ms（`NativeUiStore.ets:213-254`） | 去往返 + 脏标记短路 + 写入点覆盖矩阵 |
| 2 | 导出路径 | 本地 | HAR 一次性取全量 + 整文件回读算哈希（`exporter.cpp:222-255`）；`ExportBody` 已是增量哈希 | 增量哈希 + 分页取数 + 取消语义核对 |
| 3 | 抓包索引 | 本地 | released 记录不释放（`capture_index.cpp:124-134`）；`BodyPage` 锁内做文件 I/O（L228-273） | released 压缩 + I/O 出锁 + 规模测量 |
| 4 | MCP 并发 | 本地 | 单线程串行 accept + 处理（`mcp/http_server.cpp:181-193`） | 量化 → 有界并发 + 超限策略 |
| 5 | UI 列表与分组 | 本地（实机 blocked） | 分组 `ForEach`、主列表 `LazyForEach`（`NativeCaptureHome.ets:308-330`）；各页 `ForEach` 由原生分页界定 | 量化真实上限 → 只改必要项 |
| 6 | TLS 错误码入 UI | **需批准**（契约扩展） | native 已细分 6 个 `tls_*`（`http_client.cpp:500-533`）；`contracts/baseline/ui-errors.json` 与 `NativeUiErrors.ets` 无对应项 | 映射表与文案方案，等批准后实现 |
| 7 | 门禁计时与提速 | 本地（`-PerfCheck` 启用需批准） | 全串行、三次完整 HAP 构建、无任何计时（`tool/ci_native.ps1:31-119`） | 阶段计时 → 可回退提速 → 白名单建议 |
| 8 | 工作区收敛 | **需批准**（commit/push） | 115 条未提交、领先 3 提交 | 提交切片计划 + 卫生检查（只读） |
| 9 | 版本模型收口 | 本地 | API 20–24 已建；API 25 映射未知；API 27+ 未开始 | 25 判定流程 + 27+ 适配清单模板 + 文档一致性 |
| 10 | 外部条件包 | **需设备 / runner / 批准** | R4 执行单已就绪；条件未变 | 只更新事实与差异，输出 blocked |

---

### 提示词 1：快照轮询热路径（去掉序列化往返 + 脏标记短路）

```text
你在优化 Aquascope 鸿蒙原生工程的快照轮询热路径。任务：消除每轮快照在 C++ 内的"序列化 → 解析 → 再序列化"往返，并在状态未变化时短路，同时保证 UI 绝不会看到陈旧状态。先读 AGENTS.md 与 review.md 的"快照单次解析优化"段。

已知事实（2026-12-12 实测，行号可能漂移，先核对）：
- `native-backend/src/runtime/native_backend.cpp:441-484` `NativeBackend::Snapshot()`：`L442 auto value = Parse(capture_.Snapshot());` 先取 `CaptureSession::Snapshot()`（`runtime/capture_session.h:41` 返回 `std::string`）的整份 JSON 字符串并解析回 `json::Value`，补 `recoveredCorruptBodies` / `error` / `port` / `confirmClear` / `presentation{theme,locale,accent,bottomNavigation,pausedCount}` / `running` / `platformCommand` 后，`L483 return json::Serialize(value);`。即每轮 1 次序列化 + 1 次解析 + 1 次序列化。
- ArkTS：`nativeui/NativeUiStore.ets:213-219` 前台 500 ms、后台 2000 ms `setInterval`；`L228-254 refresh()` 使用**同步** `NativeCore.invoke('getSnapshot','')`（`backend/native/NativeCore.ets:41-51` → `core.dispatch`），在 UI 线程执行；`L260-263 parseSnapshot` 限制 payload ≤ 4 MiB 且只 `JSON.parse` 一次；`L266` 校验 `items.length ≤ 200`；`L314-322` 仅在行变化时发布 `nativeUiItems`。
- 快照内容来源：抓包索引（`query/capture_index.h:21 kSummaryWindow=200`）、capture 状态、preferences/presentation、`running`、`platformCommand`（`native_backend.cpp:472-482`）、`recovered_corrupt_bodies_`、`history_error_`。
- 后台不能停止轮询：它同时承担 MCP `platformCommand` 分发职责（review.md 已记录"后台完全停止轮询"方案被否决）。

请完成：
1. 消除往返：给 `CaptureSession` 增加返回 `json::Value` 的快照入口（或在 `NativeBackend::Snapshot()` 内直接组装），对外仍返回同样的字符串；用"同一状态连续两次输出逐字节相同 + 与改动前输出一致"的用例锁住行为。
2. 脏标记短路：引入快照 revision（每个会改变快照的写入点递增，或由廉价指纹组成），revision 未变时直接返回上一份缓存字符串。必须列出**全部**写入点清单（索引 Add/Update/UpdateIdentity/UpdateDetails/AppendFrame/Release/Clear、capturing/listening、preferences 写入、presentation 变更、paused 计数、platform_request/receipt、history_error_、recovered_corrupt_bodies_），并为每个写入点写一条"变更后快照必须变化"的用例。
3. 测量：同一夹具下 N=100 次轮询的 C++ 侧序列化/解析次数与耗时（改前/改后），空闲态是否降为 0 次重建；给出采样次数与单位。
4. 变异：从 revision 中故意漏掉一个写入点（例如 `AppendFrame`），对应的"变更后快照必须变化"用例必须失败。

约束：不改 23 个原生方法、不改快照 JSON 的字段与顺序、不改 `platformCommand` 的分发时序与后台 2000 ms 行为；宁可少短路一个字段，也不要留下永久陈旧的 UI；不引入新的缓存过期语义。
验收：完整门禁退出码 0；CTest/Node 只增不减；给出序列化次数与耗时对比表。
快速验证：`ctest --test-dir build/native-host -N` 核对用例名后跑 `-R "PRODUCTION.integration|NATIVE.backend|QUERY.index" --output-on-failure`；`node --test test/ohos_native_backend_ui_test.cjs`；再跑完整门禁。
停止条件：若消除往返需要改 `capture_session.h` 的公开签名并影响 HAP 编译单元列表，先报告；若某个写入点无法纳入 revision，放弃该字段的短路并说明。
回复：按四段写，附写入点覆盖矩阵、序列化次数/耗时表、新增用例名与变异结果。
```

---

### 提示词 2：导出路径（HAR 增量哈希 + 分页取数）

```text
你在优化 Aquascope 的导出路径。任务：让 HAR 导出不再一次性取全量记录、不再整文件回读算哈希，同时保持 HAR 内容、顺序、字段与脱敏策略完全不变。先读 `native-backend/src/export/exporter.{h,cpp}` 与 `query/capture_index.{h,cpp}`。

已知事实（2026-12-12 实测，先核对）：
- `export/exporter.cpp:222-255 ExportHar`：`L229 index->Query(0, 0xffffffffu, &page)` 一次性取全量；`query/capture_index.cpp:99-122 Query` 在 `L104` 的 `mutex_` 下把全部 `RecordSummary`（含 `request_headers` / `response_headers` 向量）拷贝进一个 `QueryPage`；写盘结束后 `L250-253 storage::ReadFileBytes(target_path, &content)` 把整个 HAR 读回内存算 `crypto::Sha256Hex(content)`。
- `export/exporter.cpp:167-220 ExportBody` 已是增量哈希：`L185 crypto::Sha256 hasher;`、`L207 hasher.Update(chunk);`、`L218 report.sha256 = hasher.FinalHex();`，可直接对照。
- `export/exporter.cpp:140-165 WriteHarRecord`：正文按 65535 字节（3 的整数倍，Base64 对齐）分段 `store->Read` + `EVP_EncodeBlock` 流式写；`runtime/native_backend.cpp:418` 复用它写单条记录。
- 导出链路：`runtime/app_services.cpp:494-531`（`ExportBodyService` / `ExportHarService`）→ ArkTS `platform/OhosDocuments.ets:180-196 exportNativeFile`（`NativeCore.invokeAsync` → JobRunner 工作线程；暂存到 `filesDir/exports` 后 `L126-148 saveNativePath` 分块复制到系统保存面板 URI）。导出已不在 UI 线程，native 侧内存与锁才是问题。
- `export/zip.{h,cpp}`（`AddEntry` 需完整字符串 L112-147；`AddBodyEntry` 从 BodyStore 流式 L149-202）与 `export/job.{h,cpp}`（`JobManager`）**只在 `tests/test_export_service.cpp` 中使用**，生产无调用；UI 只暴露 `exportBody` / `exportHar`（`NativeRequestDetail.ets:227/346`、`NativeUiStore.ets:493`），`backend/services/ExportService.ets:1` 的 `'zip'` 只是类型声明。

请完成：
1. 增量哈希：与 `ExportBody` 一致边写边 `Update`，删除整文件回读；用小样本断言 `ExportReport.sha256` 与旧实现对同一内容完全一致。
2. 分页取数：按页 `Query(offset, pageSize)` 循环取，**输出顺序与字段必须与现状一致**（现状为 `offset=0` 起从最新到最旧）；给出页大小常量与理由；测量 1k / 10k / 100k 记录下的峰值内存与索引锁持有时间（改前/改后）。
3. 取消语义：分页后 `CancelToken`（`exporter.h:16-20`）仍必须删除半成品文件（与 `ExportBody` 的 `RemoveTarget` 一致），补一条"取消后无残留文件"用例。
4. zip / JobManager：只做判定，不要顺手接入。给出"接入现有导出入口且不新增 23 方法 / 13 操作 / 43 工具"的可行性结论；若判定不接入，写明理由，并把 `ExportService.ets` 的 `'zip'` 类型与 `docs/ohos-device-acceptance-matrix.md` 5.10 的"zip（若 UI 提供）"口径对齐。
5. 变异：把分页改回一次性 `Query(0, 0xffffffffu)`，峰值内存 / 锁时长用例必须失败。

约束：不改 HAR 既有字段与脱敏策略、不改 `ExportReport` 语义、不新增契约计数、不引入无上限缓冲、不改导出入口的方法名。
验收：完整门禁退出码 0；给出内存 / 锁时长对比表（含采样次数）与 sha256 等价性证据。
快速验证：`ctest --test-dir build/native-host -R "EXPORT.service|EXPORT.core|QUERY.index" --output-on-failure`（先 `-N` 核对用例名），再跑完整门禁。
停止条件：若分页会改变 HAR 记录顺序或字段，停下报告；若取消语义与 `ExportBody` 不一致，先对齐再改。
回复：按四段写，附对比表、等价性证据、zip / JobManager 判定与变异结果。
```

---

### 提示词 3：抓包索引（released 记录内存 + 锁内 I/O）

```text
你在优化 Aquascope 的抓包索引。任务：让已释放（released）记录不再长期占用内存，并让正文分页的文件 I/O 移出索引锁，同时保持 DTO 字段、状态码语义与 UI 展示不变。先读 `native-backend/src/query/capture_index.{h,cpp}`。

已知事实（2026-12-12 实测，先核对）：
- `query/capture_index.h:18-25`：`kHeaderPageSize=32`、`kBodyPageBytes=4096`、`kFramePageSize=50`、`kSummaryWindow=200`、`kMaxRetainedFramesPerRecord=2000`；存储为 `std::deque<uint64_t> order_` + `std::map<uint64_t, RecordSummary> records_` + `frames_` + `frames_capped_`（L93-98）。
- `query/capture_index.cpp:124-134 Release`：只置 `released=true` 并 `frames_.erase`，`records_` / `order_` 仍保留完整 `RecordSummary`（method / url / reason / 请求响应头向量）；`Query`（L99-122）与 `Summary`（L77-97）仍会把 released 行返回给调用方。
- `query/capture_index.cpp:228-273 BodyPage`：`L234` 持 `mutex_` 期间调用 `body_store_->Meta`（L251）与 `body_store_->Read`（L267），即**文件 I/O 在索引锁内**，会阻塞数据面的 `Add` / `Update` / `AppendFrame`（`runtime/capture_session.cpp:189-207`）。
- 帧预览已有 2000 条上限与 clipped 标记（`capture_index.cpp:144-180`）。

请完成：
1. released 压缩：先核对 UI / 导出 / HAR 对 released 行实际读取哪些字段（`NativeUiStore`、`NativeRequestDetail`、`export/exporter.cpp`），再把 released 记录压缩为最小占位（保留仍被读取的字段，释放 headers / reason 等）。仍被读取的字段必须保留并写明。测量 100k 会话下索引内存（改前/改后）。
2. 锁内 I/O 外移：`BodyPage` 在锁内只取 `body_id` 与必要元数据，锁外执行 `Meta` / `Read`；保证 `kReleased` / `kNotFound` / `kInvalidOffset` 的返回语义不变；补一条"`BodyPage` 并发不阻塞 `AppendFrame`"的确定性用例（用计数或时序断言，不靠 sleep 猜）。
3. 规模测量：2k / 20k / 100k 记录下的 commit、首页 `Summary`、翻到末页、`FramePage` 与搜索路径的耗时与内存；判断 `std::map` 节点开销是否为主要成本，给出是否需要更紧凑结构的结论（先结论，不要先改结构）。
4. 变异：把 `BodyPage` 的 I/O 放回锁内，或把 released 压缩改成"连仍被读取的字段一起释放"，对应用例必须失败。

约束：不改 DTO 字段、`QueryStatus` 语义与 UI 展示；不删记录、不改 `kMaxRetainedFramesPerRecord` 的既有语义；不引入无上限缓存。
验收：完整门禁退出码 0；给出内存 / 耗时对比表与语义不变证据。
快速验证：`ctest --test-dir build/native-host -R "QUERY.index|CAPTURE.core|EXPORT.service" --output-on-failure`，再跑完整门禁。
停止条件：若 released 压缩会让 UI 出现空字段或改变导出内容，停下先报告字段依赖清单。
回复：按四段写，附字段依赖清单、对比表、新增用例名与变异结果。
```

---

### 提示词 4：MCP HTTP 服务有界并发

```text
你在优化 Aquascope 的 MCP HTTP 服务并发。任务：把"accept 后同步处理"的单线程模型改成有界并发，消除慢连接对其他 MCP 请求的队头阻塞，同时保持鉴权、确认、工具顺序与错误码不变。先读 `native-backend/src/mcp/http_server.{h,cpp}` 与 `contracts/mcp-surface.json`。

已知事实（2026-12-12 实测，先核对）：
- `mcp/http_server.cpp:181-193 Loop()`：`accept` 之后**同步**调用 `HandleConnection(client)`，整个 MCP 服务单线程串行处理；`L195-205` 每连接 2 s 收发超时；`L215` 请求头受 `kMaxRequestBytes` 限制。
- 对照实现：`runtime/capture_session.cpp:148-187` 已是"每连接线程 + `L158 active_.size() >= 200` 上限（超限直接 `CloseConnection`）"。
- MCP 是 43 个工具的自动化面；鉴权 / `confirm` 确认语义、loopback 绑定策略、错误码表都不得改变。

请完成：
1. 先量化：构造两个并发客户端，A 发起一个耗时较长的工具调用（用现有夹具或可控延迟），测量 B 的完成时间；给出当前串行模型的实测数字与采样次数。
2. 有界并发：引入工作线程或线程池，给出上限常量与超限策略（排队或稳定错误，二选一并说明理由）；保证单连接内请求顺序、鉴权、确认与错误码不变；不得引入无界线程；不得让慢连接永久占用唯一处理线程。
3. 用例：并发完成（B 在阈值内完成）、超限行为（稳定错误或排队语义）、单个连接异常不影响其他连接、`Stop()` 仍能回收线程且不泄漏。
4. 变异：把上限设为 1 或把处理改回同步，B 的时延用例必须失败。

约束：不改 43 个工具、不改鉴权 / 确认 / 绑定策略、不改错误码表、不改 `kMaxRequestBytes` 语义；不得把 MCP 暴露到非 loopback。
验收：完整门禁退出码 0；给出并发前后时延表与新增用例名。
快速验证：`ctest --test-dir build/native-host -R "MCP.http|MCP.tools|MCP.core" --output-on-failure`，再跑完整门禁。
停止条件：若并发会改变 `confirm` 确认语义或工具执行顺序，停下先出方案。
回复：按四段写，附时延表、上限常量与超限策略、新增用例名与变异结果。
```

---

### 提示词 5：UI 列表与分组渲染量化（本地可测部分）

```text
你在优化 Aquascope 鸿蒙原生 UI 的列表渲染。任务：先量化每个列表的真实数据上限，只对确实可能超阈值的列表做虚拟化改造；实机帧率与内存仍无设备，必须标 blocked。先读 `ohos/entry/src/main/ets/nativeui/NativeCaptureHome.ets`、`NativeHistoryPage.ets`、`NativeUiStore.ets` 与 `native-backend/src/query/capture_index.h`。

已知事实（2026-12-12 实测，先核对）：
- `nativeui/NativeCaptureHome.ets:308-330`：分组模式用 `ForEach(this.domainRows)`（数据来自 ≤200 行快照的域名聚合），非分组模式用 `LazyForEach(this.source)` + `cachedCount(NativeUiTheme.LIST_CACHE)`。
- 历史 / 收藏 / 暂停 / 重放 / 规则 / 工具箱等页面使用 `ForEach`（如 `NativeHistoryPage.ets:124-151` 的 archives / requests / headers / body），数据由原生分页界定（`NativeHistoryQuery(action, token, offset, recordIndex)`；`capture_index.h` 的 `kHeaderPageSize=32`、`kSummaryWindow=200`）。
- 快照边界：`NativeUiStore.ets:266` 校验 `items.length ≤ 200`，`L261` 限制 payload ≤ 4 MiB；行对象复用与 `sameSummary` 缓存已在 `NativeTrafficItem.ets` 实现。
- 实机项（帧率 / 内存 / 字号 / 暗色 / 键盘 / 保存面板）仍 blocked，R4 第 9 条的执行单已就绪。

请完成：
1. 量化：把每个 `ForEach` 的**真实数据上限**（来自哪个原生分页常量或查询参数）列成表；只有上限可能超过阈值（例如 >200 行或 >100 组）的才进入改造候选。
2. 改造方案：对候选列表复用现有 `NativeTrafficSource`（`IDataSource`）模式改为 `LazyForEach`，保持 key 稳定、行为与文案不变；不得为"看起来更快"改导航、分组顺序或搜索语义。
3. 域名分组：评估是否需要虚拟化；上限 ≤200 组时给出"不需要改造"的量化理由，若改则保持首现顺序、计数与选择行为不变。
4. 测试：新增 / 扩展 Node 用例断言"上限内不重复创建行"与"达到上限时行为不变"；不得修改既有标签 / 编码期望。
5. 实机项继续标 blocked，不得用主机测试或 HAP 构建冒充实机结论。

约束：不改契约、不改文案与三语资源语义、不改搜索 / 分组语义、不得为了配合虚拟化把原生分页边界调大；不改 `NativeUiTheme` 既有取值（除非给出对比度证据）。
验收：完整门禁退出码 0；给出上限表与改造前后对比（创建行数 / 重建次数）；实机项仍标 blocked。
快速验证：`node --test test/ohos_native_backend_ui_test.cjs test/ohos_native_ui_labels_test.cjs`；`ctest --test-dir build/native-host -R "QUERY.index" --output-on-failure`；再跑完整门禁。
停止条件：若某页上限由原生分页保证且 ≤200，直接写"不需要改造"并给证据，不要改代码。
回复：按四段写，附上限表、改造清单（或不需要改造的证据）与新增用例名。
```

---

### 提示词 6：TLS 细分错误码入 UI 契约（需批准）+ 出站剩余窗口

```text
你在收口 Aquascope 的出站错误可见性。任务：把 native 已细分的 TLS 失败码接到 UI 错误契约与三语文案上。**扩展错误契约需要用户批准**；未获批准时只允许产出映射表、文案草案与文档更新，不得改 `contracts/**`、`NativeUiErrors.ets` 与资源文件。

已知事实（2026-12-12 实测，先核对）：
- `native-backend/src/tools/http_client.cpp:500-533` 已把 TLS 失败细分为 `tls_init_failed`、`tls_certificate_expired`、`tls_hostname_mismatch`、`tls_untrusted_chain`、`tls_certificate_invalid`、`tls_handshake_failed`。
- `contracts/baseline/ui-errors.json` **没有** `tls_*`（只有 `client_certificate_expired`，L78）；`ohos/entry/src/main/ets/nativeui/NativeUiErrors.ets` 也没有对应 `case`，未知码回退原文（review.md"出站文案"段）。
- 剩余窗口（review.md 已记录）：DNS 与阻塞 `connect` 不可即时中断；WebSocket 判定与连接之间仍有窗口；`remote_url` 只校验与持久化、不拉取；`confirm:true` 不是真人审批。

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

### 提示词 7：门禁阶段计时与提速（`-PerfCheck` 启用需批准）

```text
你在优化 Aquascope 的本地门禁效率。任务：先给门禁加阶段计时并量化耗时分布，再提出可回退的提速方案；不得改变门禁的阶段集合、退出码语义与证据集合。先读 `tool/ci_native.ps1`、`tool/bench_native.py` 与 `docs/ohos-ci-gate.md`。

已知事实（2026-12-12 实测，先核对）：
- `tool/ci_native.ps1:31-97` 全串行：`contract_extract --check` → `storage_inventory --check` → `check_native_only` → `deps_inventory --check` → `build_ohos_native.ps1 -Mode Host` → 全部 `test/ohos_*_test.cjs`（`node --test` 自动发现）→ `shadow_compare` → `check_ohos_entry` →（非 `-HostOnly`）必要时 `build_openssl_ohos.ps1` → `build_sdk_compat.ps1 -Api 20` + 包测试 → `Debug` / `Release` 各自 `FullHap` + `test/ohos_native_build_test.py` + `tool/artifact_hashes.py` → `tool/audit_coverage.py`。
- `tool/ci_native.ps1:101-119`：性能阶段仅在 `-Perf` / `-PerfCheck` 下运行（p2 / p3 / p3x，`--iterations 3`）；`-PerfCheck` 默认关闭。
- 脚本**没有任何阶段计时**（无 `Stopwatch` / `Measure-Command`）。
- `tool/bench_native.py:182-208 check_baseline`：只比较基线中已存在的指标，按比率上限 + 绝对地板判定回归。

请完成：
1. 先测量：给每个阶段加计时，输出 `build/ci-stage-timing.json`（阶段名、秒、是否阻断），不改任何判定；跑一次完整门禁给出耗时分布。
2. 提速方案（逐条可回退，先给方案再实施）：识别重复工作（OpenSSL 复用、三次 HAP 构建之间可共享的 native 目标、重复 CMake 配置、包测试与指纹的重复解包），逐条给出"预计省多少秒 + 风险 + 回滚"；PowerShell 5.1 下若并行，必须说明进程、日志与退出码语义，不得让失败被吞。
3. 不得改变：阶段集合、退出码语义、证据集合（`artifact-hashes-*.json`、包测试 9/9、审计输出）、`-HostOnly` / `-SkipCompatBuild` 的"非验收"定位。
4. `-PerfCheck`：基于 ≥5 次采样的 P95 波动给出白名单子集建议与共享主机误报风险；**默认仍不启用**，启用需用户批准。
5. 变异：把某个阶段改成"失败但继续"（或跳过包测试），门禁必须仍然失败。

约束：不删阶段、不放宽断言、不改审计计数；不得把非阻断阶段改成阻断（除非该条单独获批）；不得把 `-SkipCompatBuild` 变成发布证据的默认路径。
验收：完整门禁退出码 0；交付 `build/ci-stage-timing.json`、提速前后对比与回滚说明。
快速验证：`powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -HostOnly`（仅调试，不算验收），再跑完整门禁。
停止条件：若提速需要跳过任何既有检查或改变产物集合，停下；`-PerfCheck` 启用需批准。
回复：按四段写，附阶段耗时表、提速清单（含风险与回滚）、`-PerfCheck` 建议与批准状态。
```

---

### 提示词 8：工作区收敛与提交切片（commit / push 需明确批准）

```text
你在为 Aquascope 的工作区收敛做准备。任务：把当前 115 个未提交条目切成可独立构建与门禁的提交片，并给出风险与卫生检查结果。**本条只产出计划与只读检查结果，不得执行 git add / commit / push / stash / 改写历史。**

已知事实（2026-12-12 实测，先核对）：
- `git status --porcelain` 共 115 条：102 个修改 + 13 个未跟踪（`GOAL_ROUND4.md`、`OPTIMIZATION_PROMPTS_ROUND3.md`、`OPTIMIZATION_PROMPTS_ROUND4.md`、`docs/ohos-parser-hardening.md`、`native-backend/tests/test_perf_p3.cpp`、`ohos/entry/src/main/ets/nativeui/NativeEmptyState.ets`、`NativeSegmentButton.ets`、`ohos/entry/src/main/ets/vpn/VpnAuthorization.ets`、`test/ohos_vpn_authorization_test.cjs`、`test/ohos_vpn_authorization_lifecycle_test.cjs`、`tool/artifact_hashes.py`、`tool/build_sdk_compat.ps1`、`tool/sdk_version_check.py`）。
- `master` 领先 `origin/master` 3 个提交；R2–R4 与后续 UI / 性能优化的全部成果只在工作区，未 commit、未 push。
- 禁令：不得读取 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；未获授权不得 commit / push / 改写历史；发布链路保持方案 C（`dist/unsigned/*.hap` 继续跟踪）。

请完成（只读）：
1. 切片：按"轮次 / 主题 + 文件所有权"把 115 条分成若干可独立构建与门禁的提交片（例如 R2 安全与解析、R3 h2 并发、R4 出站 / 依赖 / 性能 / 解析语料、API 20–24 兼容与版本模型、VPN 授权与竞态、UI 优化与轮询、工具脚本与文档）；每片给出文件清单、依赖顺序、单独门禁命令与预期计数。
2. 风险清单：哪些文件跨片耦合（`tool/ci_native.ps1`、`contracts/**`、`review.md`、`AGENTS.md` 等），跨片时如何拆分或合并；`review.md`"只追加不改旧结论"的约束如何在切片中保持。
3. 卫生检查（只读）：`git diff --check`；`git status --ignored` 确认 `build/`、`.sign/`、`build-profile.json5`、`dist` 的忽略 / 跟踪状态与现状一致；用文件名与路径判断待提交集合中没有签名材料或密钥（**不要打开内容**）。
4. 推送前置：自托管 runner 未注册时远端门禁不会运行，说明"先推还是先等 runner"的取舍；分支保护状态未知，需记录。
5. 明确写出：未获批准前不执行 `git add` / `commit` / `push`、不 `git stash`（存在丢失未跟踪文件的风险）、不改历史。

约束：不提交、不推送、不改历史、不取消跟踪 `dist` HAP、不改发布 workflow；不读取签名配置内容。
验收：切片计划（文件清单 + 顺序 + 每片门禁）+ 风险与卫生检查结果 + 明确的"等待批准"状态。
快速验证：`git status --porcelain`、`git diff --stat`、`git diff --check`（全部只读）。
停止条件：任何需要写 git 索引或历史的动作，立即停。
回复：按四段写，附切片表、风险清单，以及需要用户批准的具体命令。
```

---

### 提示词 9：版本模型收口（API 25 映射 / API 27+ 适配清单）

```text
你在收口 Aquascope 的版本模型口径。任务：给 API 25 一个不靠猜测的判定流程，为 API 27+ 产出适配清单模板，并清理文档里残留的旧口径。先读 `AGENTS.md`、`tool/build_sdk_compat.ps1`、`docs/ohos-ci-gate.md`。

已知事实（2026-12-12 实测，先核对）：
- 三层模型（`AGENTS.md`）：API 26 / 26.0.1.120 为编译、目标与验收基线；API 20–25 为向下兼容范围（最低 HarmonyOS 6.0 / `60000020`）；API 27+ 为向上适配，未验证不得声称完成。
- `tool/build_sdk_compat.ps1` 支持 `-Api 20–24`（20=6.0.0(20)、21=6.0.1(21)、22=6.0.2(22)、23=6.1.0(23)、24=6.1.1(24)），校验 `SdkVersion` 与 `-Api` 一致并要求 `targetAPIVersion=260001026`；API 25 未在官方清单，脚本默认拒绝猜测。
- 兼容包均由 API 26 编译器降低 `compatibleSdkVersion` 构建（不是旧 SDK 编译）；NDK 目标为通用 `aarch64-linux-ohos`，未证明旧系统 syscall 兼容；API 20–21 无 `protectProcessNet`，自环保护依赖包名过滤。
- 签名包实测 `minAPIVersion=60000020`、`targetAPIVersion=260001026`。

请完成：
1. API 25：不要猜映射。给出"官方清单缺失时的判定流程"（查证来源 → 找到则补映射并跑 `-Api 25` 构建 + 包测试 → 找不到则保持拒绝并记录），结论写进 `docs/ohos-ci-gate.md` 的版本矩阵；不得用相邻版本号推断。
2. API 27+：产出适配清单模板（需要核对的 `.d.ts` 能力、行为变更评审项、必须重跑的基准与用例、设备验证项、措辞规则），并明确"当前无 API 27 SDK，本轮不产出适配结论"。
3. 低版本风险登记：把"API 20–21 无 `protectProcessNet` → 自环保护靠包名过滤"与"通用 native 目标未证明旧 syscall"写成设备验收前置检查项（进 `docs/ohos-device-acceptance-matrix.md`），不要用代码改动掩盖。
4. 一致性检查：确认 `AGENTS.md`、三语 README、`docs/ohos-ci-gate.md`、设备矩阵中没有残留"API 26 独占"或旧基线数字（如 CTest 63 / Node 156）；发现就改文档，不要改代码迁就。

约束：不改 `ohos/build-profile.json5`（需授权）、不降低 target、不把兼容包说成旧 SDK 验证、不预称 API 27+ 完成、不改契约计数。
验收：若仅文档改动，仍需说明未改代码并跑一次门禁或给出不跑的理由；版本矩阵与风险登记已更新。
快速验证：`python test/ohos_native_build_test.py`（配合 `AQUASCOPE_TEST_HAP`）；`pwsh -File tool/build_sdk_compat.ps1 -Api 20`（已有档位抽查）。
停止条件：需要联网查官方映射而环境不允许时，记录"待查证"并保持脚本拒绝；需要改受保护构建配置时停。
回复：按四段写，附映射判定流程与结论、适配清单模板、文档一致性修正清单。
```

---

### 提示词 10：外部条件包（runner / 设备 11 项 / 实机 UI / sanitizer / 发布瘦身）

```text
你在更新 Aquascope 的外部条件执行单。任务：只把本轮新增事实与差异补进 R4 已产出的执行单，**不重复 R4 已写内容，不伪造通过**。先读 `docs/ohos-device-acceptance-matrix.md`、`docs/ohos-native-ui-device-followup.md`、`docs/ohos-ci-gate.md`、`docs/github-unsigned-release.md` 与 `tool/device_acceptance.py`。

已知事实（2026-12-12 实测，先核对）：
- R4 已为发布瘦身 / runner / 设备 11 项 / 实机 UI 产出执行单与证据模板；当前状态：发布瘦身 = 等批准（用户选 C）、runner = 无 runner、设备 = `hdc list targets` 为空且 `tool/device_acceptance.py --dry-run` 退出 2（`{"blocked":11}`）、实机 UI = 无设备。
- sanitizer：本机无 `cl.exe` / VS、WSL 未安装、无 libasan / libubsan；`AQUASCOPE_SANITIZE=ON` 会明确 FATAL_ERROR（正确行为，不要改成静默跳过）。
- 本轮新增事实：签名包 `minAPIVersion=60000020` / `targetAPIVersion=260001026`；兼容包 API 20–24 已建；API 20–21 无 `protectProcessNet`；API 25 映射未知；`unverified=11` 未减少。

请完成：
1. 设备 11 项：把"按 API 档位验收"写进矩阵——同一套 11 项在 API 26 设备与 API 20–25 设备上分别记录；API 20–21 额外前置检查自环保护（包名过滤是否生效）；不得把 API 26 的历史结果外推到低版本。
2. 实机 UI：在矩阵里补本轮新增 UI 改动的验收点（空态组件、分段按钮选中态、对比度与 44 vp 触控、`RESIZE_WITH_CARET` 键盘避让、前后台 500 / 2000 ms 轮询、快照单次解析、行搜索与元数据缓存），每项给截图 / 录屏与判定格式。
3. runner：预检必须断言 SDK `26.0.1.120` 与 `releaseType=Beta1`，并说明"`master` 领先 3 个提交且工作区未提交时，远端拿不到最新 workflow"。
4. sanitizer：只更新"当前不可用 + 可复现安装路径（MSVC ASan 或 WSL2）"，不要重复"安装 compiler-rt"。
5. 发布瘦身：保持方案 C，仅记录"本轮仍不迁移、不改 workflow、不取消跟踪"的证据行。
6. 无条件时输出 blocked 清单与"需要用户提供什么"，不得写 pass。

约束：不操作设备 / VPN、不注册 runner、不安装系统包、不改发布 workflow、不改 `unverified` 计数。
验收：四份执行单的事实更新 + blocked 状态表；`tool/device_acceptance.py --dry-run` 仍退出 2。
快速验证：`python tool/device_acceptance.py --dry-run`；`node --test test/ohos_device_acceptance_test.cjs`。
停止条件：`hdc list targets` 为空即停；不得用主机测试或 HAP 构建冒充设备验收。
回复：按四段写，附更新后的前置检查清单、blocked 表与需要用户提供的东西。
```

---

## 建议顺序

1. **提示词 1**（快照热路径：纯本地、收益最高、风险可控）
2. **提示词 2**（导出增量哈希 + 分页取数）
3. **提示词 3**（索引内存与锁）
4. **提示词 4**（MCP 有界并发）
5. **提示词 7**（门禁计时与提速；`-PerfCheck` 启用需批准）
6. **提示词 5**（UI 列表上限量化与必要改造）
7. **提示词 6**（TLS 错误码方案；契约扩展需批准）
8. **提示词 9**（版本模型收口）
9. **提示词 8**（提交切片计划；commit / push 需批准）
10. **提示词 10**（外部条件包）

每条完成后更新 `review.md` 的证据与残余风险；`unverified=11` 保持不变，直到真实设备证据出现。若某条判定为"不做"，必须留下量化理由与可见性补救，而不是静默跳过。

## 本轮明确不做（避免投喂后卡住）

- 不重新引入 Flutter/Dart 或任何跨平台源码树；不改 23/42/13/43/22 契约计数、`flutter.` 前缀兼容编码、拦截器优先级与通配符语义。
- 不改普通大正文整段缓冲的语义（`native-backend/src/runtime/protocol.cpp:26-51` 的 64 MiB 上限保持不变）；流式重构需要单独方案与批准。
- 不新增 zip 导出入口、不新增 MCP 工具、不新增 UI 方法（契约计数不变）；`export/zip.*` 与 `export/job.*` 本轮只做判定。
- 不改 h2c CONNECT 默认字节隧道语义；不做 h2 优先级树与服务端推送。
- 不提交、不推送、不改写历史、不改发布 workflow、不取消跟踪 `dist` HAP（除非单独获批）。
- 不读取或输出 `.sign/**`、`ohos/build-profile.json5`、`local.properties`。
- 不把 sanitizer 不可用写成"已通过"，不把 `blocked` / `inconclusive` 写成 pass，不把主机测试当成设备验收；不删用例、不放宽断言、不改审计计数。
