# 性能基线与回归阈值（主机）

本轮只建立主机基准与采集口径，不把主机数字当作设备结论，也不因为首轮数字“看起来差”就调阈值。设备侧仍需按[设备验收矩阵](ohos-device-acceptance-matrix.md)单独验收。

## 入口与运行

- 基准程序：`build/native-host/aquascope_test_perf.exe`（CTest `PERF.p2`）、`aquascope_test_perf_p3.exe`（`PERF.p3`）与 `aquascope_test_perf_surge.exe`（`PERF.surge`，R17 新增）。
- 采集脚本：`tool/bench_native.py`，默认 5 次、丢弃一次预热，输出 `build/perf/<YYYYMMDD>/host-<suite>.json`，包含每个指标的 median/P95 与全部样本。
- 首次基线：`tool/perf_baseline.json`（仅记录；`p2`/`p3` 两套件，R17 增加 `surge`）。
- 可选回归检查：`python tool/bench_native.py --suite p2 --check`（或 `p3`/`all`）。仅当最佳样本同时超过基线的 2 倍且绝对差大于阈值才判回归；`ms` 绝对门槛 5 ms，`us` 为 0。吞吐类 `req/s`、`MiB/s` 与字节数指标不参与“变差”判定，字节数变化视为固定负载被改动。
- 门禁集成：`tool/ci_native.ps1 -Perf` 依次非阻断运行 `p2`、`p3`、`p3x`、`surge`；`-PerfCheck` 才因回归失败。默认完整门禁不运行基准。

## 覆盖

| ID | 指标 | 说明 |
| --- | --- | --- |
| P2-PERF-01 | `add1000`、`summary`、`queryAll` | 索引写入 1000 条、摘要、全量分页 |
| P2-PERF-02 | `connect200`、`accept200` | 200 连接建立/接受 |
| P2-PERF-03 | `append1MiB`、`flush1MiB` | 正文存储 1 MiB 分块写入与 flush |
| P2-PERF-04 | `push300`、`popLatencyAvg` | 事件桥背压与出队延迟 |
| P6-PERF-01 | `wildcard200k`、`regex20k` | 200 个主机 × 1000 条通配规则，以及 20k 次 URL 正则匹配 |
| P6-PERF-02 | `encodeDecode2000` | 2000 条 h2 请求头的 HPACK 编码 + 解码 |
| P3-PERF-01 | `total`、`perRequest`、`requestsPerSecond`、`keepAlive*` | 200 次新建连接 HTTP/1.1 转发 + 50 次 keep-alive 转发，固定 1 KiB 响应 |
| P3-PERF-02 | `total`、`perStream`、`streamsPerSecond` | 经真实 h2 客户端/代理会话的 100 个 h2c 流（测试夹具，非设备 h2c CONNECT） |
| P3-PERF-03 | `gzip/br/zstd MiB/s` | 256 KiB 固定可压缩样本解压 |
| P3-PERF-04 | `commit`、`load`、`loadPerEntry` | 2000 条历史提交与加载 |
| P3-PERF-05 | `export`、`perRecord` | 200 条记录的 HAR 导出 |
| P3-PERF-06 | `apply`、`run`、`perRequest` | 350 条规则、500 次组合匹配 |

## 首轮基线（Windows 主机，2026-12-10）

P2 原始首轮值；`wildcard200k` 后来因直接通配匹配与正则缓存从约 1743 ms 降至约 102 ms，`tool/perf_baseline.json` 记录的是优化后的输入基线，没有为掩盖回归而保留旧值。

| 指标 | median |
| --- | --- |
| add1000 | 0.945 ms |
| summary | 0.109 ms |
| queryAll | 0.237 ms |
| connect200 | 11.339 ms |
| accept200 | 0.015 ms |
| append1MiB | 8.737 ms |
| flush1MiB | 2.045 ms |
| push300 | 0.321 ms |
| popLatencyAvg | < 0.001 ms |
| wildcard200k（优化后基线） | 约 102 ms |
| regex20k | 64.642 ms |
| encodeDecode2000 | 29.819 ms |

P3 参考区间（同机三次采样的 median；共享主机负载会让 `total` 明显波动，回归判定使用最佳样本）：

| 指标 | 参考值 |
| --- | --- |
| HTTP/1.1 200 次新建连接转发 | 约 3.2–4.9 s；16–24 ms/请求 |
| keep-alive 50 次 | 约 0.30–0.64 s |
| h2c 100 流 | 约 5–6.2 s |
| gzip/br/zstd 解压 | 约 0.9 GiB/s（固定高可压缩样本，不代表真实流量） |
| 历史 2000 条加载 | 约 12 ms；约 6 µs/条 |
| HAR 200 条导出 | 约 20 ms；约 100 µs/条 |
| 350 规则 × 500 请求 | 约 82 ms；约 163 µs/请求 |

## 本轮优化与依据

1. `common/match.cpp`：无正则元字符的模式改为直接通配匹配；正则按“表达式 + 大小写”缓存最多 512 个编译结果。`wildcard200k` 从约 1743 ms 降到约 102 ms。
2. `MatchHostWildcard` 统一走 `Match`：保留 `*` 与转义 `?` 的既有语义，同时修正 `.`、`?` 曾被当成正则元字符的问题；含正则语法的旧规则仍走正则路径。新增缓存隔离/淘汰、字面点号/问号与预算测试。

## R4 实测：内存、规模、导出、真实压缩（2026-12-11/12，Windows 主机）

以下均为**主机**数据，不是设备 RSS/帧率。每个数字来自 `tool/bench_native.py` 的固定 loopback/临时目录负载；峰值工作集用 `GetProcessMemoryInfo.PeakWorkingSetSize`，每个正文大小/是否抓包都用独立进程，避免上一档峰值污染。完整 JSON：`build/perf/r4-memory-summary.json`、`build/perf/r4-p3x-probe.json`、`build/perf/20261211/host-p2.json`、`host-p3.json`。

### 1. 响应正文峰值工作集（单次，MiB）

测量夹具的 origin 也按 16 KiB 分块发送，避免把源站的 64 MiB 预构造字符串算进代理进程；普通客户端仍保留完整响应用于校验，SSE 客户端只保留 128 B 尾部。

| 正文 | 不抓包峰值 WS | 抓包峰值 WS | SSE 流式+frame 预览峰值 WS | BodyStore 落盘 | 说明 |
| --- | ---: | ---: | ---: | ---: | --- |
| 1 KiB | 8.75 | 8.84 | 8.91 | <0.01 | 基线进程约 9 MiB |
| 1 MiB | 10.70 | 10.89 | 9.18 | 1.00 | 普通路径在内存/spill；SSE 不累积响应正文 |
| 8 MiB | 17.68 | 24.80 | 18.02 | 8.00 | 普通抓包多一份 8 MiB `Exchange`/append 拷贝 |
| 64 MiB | 74.15 | 136.82 | 18.11 | 64.00 | 普通路径的代理缓冲 + 客户端校验 + append；SSE 不随正文增长 |

**整段缓冲位置**：HTTP/1.1 非 SSE 响应在 `ProtocolSession::Exchange` 的 `e->response_body` 累积；`Body()` 的 16 KiB chunk 只是临时串。上游 h2 非 SSE 在 `UpstreamH2` 的 `*body += event.data`，完成后 `e->response_body = std::move(body)`。`CaptureSession::Record` 再把 `exchange.response_body` 交给 `BodyStore::Append`；BodyStore 预算 64 MiB（`NativeBackend` 构造），超出后按 body spill 到文件，因此**抓包存储不是 64 MiB 峰值的唯一来源**，但 `Append`/JSON 序列化会产生临时拷贝。

**frame 预览上限（本轮新增）**：原先 `CaptureIndex::frames_` 为每个 SSE/WS 事件保留一条最多约 4 KiB 的 JSON，长连接下无界增长。现在每记录最多保留 2,000 条；达到上限时把最后一条替换为现有 `clipped:true` 的提示标记并丢弃后续预览，`FrameCount` 稳定在 2,000，BodyStore 仍接收全部原始 chunk。`QUERY.index` 新增长度与标记断言；关闭上限的变异被杀死（2 条断言失败）。这不是丢弃抓包正文，只限制内存中的事件预览索引。

**上限/拒绝策略（本轮已落地）**：普通请求/响应与 h2 非 SSE 累计缓冲上限 64 MiB；超限停止追加并返回 `request_body_too_large` / `response_body_too_large`，不再无限增长。Content-Length 路径可在读取前按长度拒绝；chunked/直到关闭路径在累计超过时拒绝。SSE 是显式流式例外：不累积到 `response_body`，但有 60 秒空闲超时、单事件 data/未结束行 1 MiB 上限与上述 2,000 条预览上限；`capture_.bytes` 仍逐 chunk 写 BodyStore。**尚未做**“普通大正文边转发边写 BodyStore、响应拦截器旁路”的流式重构；因此 64 MiB 以内仍有多份拷贝，设备内存压力需单独实测。

### 2. 历史/搜索/归档规模（单次，ms；峰值 WS 为进程峰值）

| 记录数 | commit | 冷启动 load | 列表首/末页（每次） | URL 搜索最后页 | HAR 归档首页 | HAR 归档末页 | 峰值 WS |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2,000 | 10.25 | 11.95 | <0.001 | 0.57 | 0.15 | 2.61 | 12.5 MiB |
| 20,000 | 88.74 | 123.36 | <0.001 | 5.86 | 0.14 | 25.16 | 47.2 MiB |
| 100,000 | 439.39 | 616.74 | <0.001 | 28.87 | 0.17 | 126.54 | 193.6 MiB |

**前提修正**：`CaptureIndex::Query` 用 `order_[size-offset-index]` 直接取页，分页成本与 offset 无关；`HistoryCoordinator::Page` 也是区间复制。真正线性的是 (a) `query::Search` 全量扫描并收集所有命中，(b) `HistoryCoordinator::ReadArchivePage` 为 HAR 行从文件头逐行跳过 offset。100k 时归档末页约 127 ms、load 约 617 ms、索引/文档构造使峰值接近 200 MiB，已不适合在 UI 线程做冷启动或全量搜索。

**可回退改进方案（未改 `capture_index.cpp`，因为测得的瓶颈不在该文件）**：先给 HAR 归档建“行偏移检查点”（每 1,024 行记录文件偏移与 generation），末页从最近 checkpoint 顺序读最多 1,024 行；索引损坏/generation 变化时回退当前全扫描。搜索保持现有语义，先把超时/分页下推为分批扫描与命中窗口，不建未经基准验证的全文索引。只有在设备/主机 A/B 证明收益后才改持久化定位格式；不得改变旧归档可读性与 `flutter.` 兼容编码。

### 3. HAR / zip 导出（单次，512 B 请求体 + 512 B 响应体/条）

| 记录数 | HAR 耗时 | HAR µs/条 | HAR 峰值 WS | zip 耗时 | zip µs/条 | zip 峰值 WS |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 105.35 ms | 105.35 | 14.6 MiB | 22.30 ms | 22.30 | 62.2 MiB* |
| 10,000 | 1,135.69 ms | 113.57 | 62.2 MiB* | 217.29 ms | 21.73 | 62.2 MiB* |

\* 同进程先跑 10k HAR 再跑 zip，峰值被前一档抬高，**不能**解释为 zip 自身需要 62 MiB。代码事实：HAR 逐条 `Query` 一页后逐记录写 `FILE*`，请求/响应正文按最多 65,535 字节读取并分块 base64；`ExportHar` 结束后为计算 SHA-256 又用 `ReadFileBytes` 读全量 HAR 到内存（10k 约 21.6 MB）。zip 的 `AddBodyEntry` 按 64 KiB 从 BodyStore 读、计算 CRC 并直接写盘，中央目录只保存每条名称/CRC/大小/偏移；**不在内存拼全量 zip**。但 zip 尚未接入正式导出服务/UI（仅测试目标使用），因此这里证明的是 writer 能力，不是“产品已有 zip 导出入口”。

### 4. 1/8 MiB 文本与二进制解压吞吐（单次，MiB/s）

| 负载 | gzip 1 MiB / 8 MiB | br 1 MiB / 8 MiB | zstd 1 MiB / 8 MiB |
| --- | ---: | ---: | ---: |
| 重复 JSON 风格文本 | 1125.4 / 1093.6 | 987.2 / 1081.8 | 1124.4 / 1463.6 |
| 固定种子伪随机二进制 | 1258.8 / 1314.9 | 1378.9 / 1356.1 | 1434.7 / 1636.4 |

压缩后大小：文本 1 MiB gzip 3,130 B、br 98 B、zstd 148 B；8 MiB 分别 24,480 / 98 / 821 B。二进制基本不可压缩（约等于原长）。这些是解压固定样本的主机吞吐，不代表设备或真实混合流量。

**解压炸弹防护**：`DecompressPreview` 原有输出字节上限（调用方多为 8 MiB）；R4 经批准新增默认 **512 倍压缩比**上限，且仅在输出达到 **1 MiB** 后启用，避免小载荷因压缩头被误伤。流式解码每 16 KiB 检查，超限返回 `compression_ratio_limit`（`ratio_hit=true`），字节上限仍返回 `preview_limit`。显式传 `ratio=0` 仅供基准/明确需要完整预览的调用；不是关闭字节上限。变异：令比例判断恒 false 后，`gzip expansion ratio rejected before full output` 失败（KILLED），已恢复。

### 5. h2 SSE 60 秒边界与逐事件延迟

手动真实墙钟运行 `RUN_SSE_IDLE_60S=1`：首个 h2 SSE DATA 后 **60,036.6 ms** 触发空闲关闭，整个 `PRODUCTION.protocol` 0 failures；日志 `build/r4-sse-h2-idle60.err`。默认门禁不跑这 60 秒长用例。未测设备休眠、系统回收、后台 VPN 与真实网络抖动；客户端提前断连由 `client disconnect during SSE closes the upstream exchange` 覆盖。

主机 loopback 逐事件延迟夹具：源站每 10 ms 发送一个带序号事件，200/200 完整到达；从源站调用 send 到客户端识别完整事件，**avg 0.127 ms、P95 0.197 ms、max 0.268 ms**（单次，`build/perf/r4-sse-latency.json`）。该数字只表示本机代理转发开销，不含真实网络、TLS、设备调度或弱网；P95 样本数 200 个事件，不是 5 次重复运行的 P95。

### 6. `-PerfCheck` 决策（5 次重复，丢弃 1 次预热）

`p2`/`p3` 各 5 次：p3 全部 23 个数值指标变异系数 ≤15%；p2 有 9/12 ≤15%，`flush1MiB` CV≈95%（1.7–6.6 ms），`accept200` CV≈46%（绝对值 <0.04 ms），不适合绝对阈值阻断。`keepAliveTotal` 约 9%，HTTP 新建连接总耗时约 3.6%，但共享 runner 上仍易受调度影响。

**建议：默认仍不开启 `-PerfCheck`（本轮未改默认）。** 若用户批准启用，只对以下“绝对成本有业务意义且波动小”的子集阻断，并继续使用当前“最佳样本 >2× 基线且超过绝对地板”的规则：

- `P6-PERF-01.wildcard200k`、`regex20k`、`P6-PERF-02.encodeDecode2000`；
- `P2-PERF-01.add1000/queryAll`（仅在绝对差 >5 ms 时；当前亚毫秒指标实际不会触发）；
- `P3-PERF-04.commit/load`（2k 旧负载）、`P3-PERF-05.export/perRecord`；
- 新增 `P3-PERF-HISTORY-100000.archiveLast/searchLast` 在积累 ≥5 次独立基线后再纳入，当前单次采样不改基线。

**不纳入阻断**：`flush1MiB`、`accept200`、所有 `req/s`/`MiB/s`/峰值 WS/字节数（字节负载变化仍应单独断言）、100k 规模与 64 MiB 内存（运行时间和机器内存差异大）。共享 CI 主机的误报风险来自杀毒/Windows Defender、MSYS2 调度、CPU 节能与并行 HAP 构建；建议 runner 独占 benchmark 步骤、固定电源模式、至少 5 次采样，并保留人工重跑证据。`p3x` 只以 `-Perf` 非阻断输出，等 5 次以上稳定样本后再决定白名单。

### 7. Surge 模块热路径（R17 新增，5 次采样）

新套件 `surge`（`native-backend/tests/test_perf_surge.cpp` → `build/native-host/aquascope_test_perf_surge.exe`）补上此前缺失的 Surge 规则/插件路径基准。采样命令：

```
python tool/bench_native.py --suite surge --iterations 5 \
  --out build/perf/2026-12-16/host-surge.json --write-baseline
```

5 次采样 + 1 次丢弃预热，JSON 含每次 `samples[]` 与 `min/median/p95`；`tool/perf_baseline.json` 同时写入 `surge` 套件的 median（`min`/`median` 两列，P95 只在报告 JSON 中）。表中数字取同一天第二次 5 次采样（两次采样 median 相差 <2%），与 `tool/perf_baseline.json` 记录的是同一批样本。

| 用例 | 负载 | min | median | P95 |
| --- | --- | ---: | ---: | ---: |
| `P7-PERF-01.load` | 4096 条混合规则 + 4 个插件（含改写/Map Local/Header/Script/MITM 段）一次性加载 | 15.279 ms | 15.387 ms | 15.579 ms |
| `P7-PERF-02.hitNearEnd` | 命中倒数第二条规则的 200 次查询（≈全表扫描） | 198.367 ms | 200.164 ms | 201.893 ms |
| `P7-PERF-02.missFullScan` | 无命中、走完全部 4096 条（含 128 条 URL-REGEX）的 200 次查询 | 216.230 ms | 218.138 ms | 218.502 ms |
| `P7-PERF-02.perQueryHit` / `perQueryMiss` | 上面两项的单次查询成本 | 0.992 / 1.081 ms | 1.001 / 1.091 ms | 1.009 / 1.093 ms |
| `P7-PERF-03.match` | 512 条 URL-REGEX 规则 × 200 次匹配（每次命中不同规则，平均扫一半） | 90.083 ms | 90.841 ms | 96.979 ms |
| `P7-PERF-03.perQuery` | 单次 URL-REGEX 查询成本 | 0.450 ms | 0.454 ms | 0.485 ms |

读法（主机 Debug 构建、24 线程、loopback 无关）：

- 加载 4096 条规则 + 4 个插件约 15 ms，属于可接受的配置变更成本；但它是**一次性**成本，不是每请求成本。
- 每请求约 1.0–1.1 ms 的规则扫描发生在**单线程请求路径**上，其中约 0.46 ms/次来自 URL-REGEX（512 条规则全量）；混合表 4096 条里只有 128 条正则时约 1 ms。全表未命中比命中倒数第二条只贵约 9%，说明成本主要随“规则条数 × 正则条数”走，而不是随命中位置走。
- 这是 **Debug（`-g`、无优化）** 主机数字，Release 会显著更低；不得据此推断设备耗时，也不得把 Debug 数字当作回归阈值。

**为什么没有新增 h2 SSE 长连接指标**：§5 已有 60 秒真实墙钟空闲边界与 200 事件 loopback 逐事件延迟（P95 0.197 ms），长连接指标的关键量（空闲超时、事件延迟）已被覆盖；再补一个“连接存活时长的吞吐”指标需要真实时钟与设备侧网络条件，主机 loopback 重复测只会得到一个与流量无关的数字，因此本轮不新增，缺口仍在 §覆盖缺口 中登记。

**只记录、不阻断**：该套件已加入 `tool/ci_native.ps1` 的 `-Perf`/`-PerfCheck` 循环（与 `p2`/`p3`/`p3x` 并列，3 次采样输出 `build/perf/ci/host-surge.json`），`-PerfCheck` 默认关闭且本轮未改默认；`surge` 基线只写入 median，不作为通过条件。用例内的 `ok` 只是 5000 ms/20000 ms 级别的“明显失控”护栏，不是性能门槛。

## API 26 落点（本轮未改 ArkTS）

- 没有使用 `appMemoryOptimizer.evictFilePages/evictModuleFilePages`：主机测量不能证明设备主要占用来自自身 `.so/.hap/.hsp` 文件页；该 API 又只接受这些类型、不能回收导出文件页。只有设备 `hidumper`/Profiler 证明文件页是主因后才评估，并处理 `16000163/16000164`。
- 不新增内存监听：截至 2026-12-12 源码中**并不存在**已接入的 `UIAbility.onMemoryLevel`，因此不能写成“继续复用已有回调”。当前也没有可安全独立释放的大型纯缓存，未新增会清空列表/用户状态的回调；设备 A/B 证明需要后再评估，并避免在回调中同步释放 UI 组件或使用已移除的高版本列表内存策略。
- `LazyForEachOptions{customComponentFreezeMode, releaseStrategy}` 与 `@Reusable({memoryOptimizationStrategy})` 的 2000+ 行对比属于提示词 9 的实机执行单；没有设备数字前不修改 UI，也不声称“更省内存”。
- 设备 RSS/帧率必须用设备侧 `hidumper`/`hiprofiler` 等实际可用工具，本页 `PeakWorkingSetSize` 只代表 Windows 主机进程。

## 覆盖缺口

- 设备侧转发吞吐/延迟、VPN/TUN 开销与内存峰值：必须按设备矩阵单独测量；本轮只有主机 WS。
- 大正文已测到 64 MiB 并有累计上限，但**普通响应仍整段缓冲**，尚未做“边转发边落盘/拦截器旁路”的流式重构；设备内存压力与 64 MiB 拒绝行为仍需验证。
- zip writer、1k/10k HAR/zip、2k/20k/100k 历史、1/8 MiB 文本/二进制解压已有主机数字；尚未做 ≥5 次稳定基线，因此 `perf_baseline.json` 未加入这些新指标，也未据此开启阻断。
- h2 SSE 60 秒主机空闲边界、200 事件 loopback 延迟与 64 MiB 流式峰值已测；设备后台/系统取消/弱网、真实 TLS 网络延迟与客户端提前断连的设备侧计时仍未覆盖。
- `capture_.bytes` 的 BodyStore 预算在 `NativeBackend` 为 64 MiB，超出后 spill；但多连接总磁盘/内存、BreakpointQueue 与事件桥的叠加峰值未在本轮做多连接压力测试。
- Surge 基准目前只覆盖“表加载 + 规则扫描 + URL-REGEX”三段；插件改写（Header/Map Local/URL Rewrite）与 QuickJS 脚本执行的每请求开销**未测量**，因此不能据此宣称插件路径已达标。设备侧同项亦未测。

## 已标记的隐患（未做未经验证的优化）

1. `native-backend/src/runtime/rule_engine.cpp` 每次 Exchange 遍历全部规则；本轮只降低单次匹配成本，没有按主机/URL 前缀建索引。
2. `native-backend/src/query/capture_index.cpp` 的分页查询与历史加载仍是线性切片；更大历史下的退化未测。
3. 上游响应正文在 `ProtocolSession::Exchange` 中整段缓冲（含 h2 路径），大正文内存峰值随响应线性增长，尚无流式上限基准。
4. 正则缓存是进程级有界缓存（512 项），只缓存成功编译；大量不同规则会淘汰旧项，但不会无限增长。
