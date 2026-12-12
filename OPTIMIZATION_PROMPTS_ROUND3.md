# Aquascope 优化提示词集（第三轮 · 仅本地可执行项）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
每条可独立投喂，建议一次只跑一条，跑完完整门禁再进下一条。第一、二轮已落地的项不再重复，本文件只保留**不需要额外批准、不依赖外部条件（runner / 授权设备）**的本地项。

## 投喂前必读（所有提示词通用）

- 先读 `AGENTS.md`、`review.md`、`docs/ohos-upstream-h2.md`、`docs/ohos-parser-hardening.md`、`docs/ohos-performance-baseline.md`、`docs/ohos-device-acceptance-matrix.md`。
- 禁止重新引入 Flutter/Dart 或其工具链；`third_party/brotli`、`zstd`、`quickjs-c-bridge` 必须保留。
- 不得改动契约基线来“消红灯”：23 个原生方法、42 个功能、13 个操作、43 个 MCP 工具、`contracts/baseline/storage.json` 的 22 条路径与旧 `flutter.` 前缀保持不变。
- 不得读取或输出 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；不得重写 git 历史，除非单独获批。
- 每条改动后执行完整门禁（`-HostOnly` 不算验收）：

  ```powershell
  $env:PATH = 'C:\msys64\ucrt64\bin;' + $env:PATH
  powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"
  ```

  本机没有 `pwsh` 时用上面的等价命令；有 `pwsh` 时按 AGENTS.md 的命令。
- 当前基线（2026-12-11，日志 `build/ci-r2-p6b.log`，退出码 0）：CTest 64/64、Node 159/159、兼容 26/26、Debug/Release 包检查各 8/8、审计 `blocking=0` / `contract_mismatch=0` / `integration_errors=0` / `unverified=11`；`stable_error=53`、`runtime_error=46`。
- **已落地、不要回退**：
  - 出站安全：`tools::OutboundScope` 公网/内网分级、IPv4/IPv6 完整分类（含 IPv4-compatible、6to4、Teredo 解包）、重定向次数与目标限制、正文上限、总超时、可取消读取、C++ 异常不穿 QuickJS C 边界。
  - 依赖与可复现：`tool/deps_inventory.py --check` 已入门禁，`docs/native-dependencies.md` 记录版本/许可证。
  - 性能：`tool/bench_native.py` 覆盖端到端转发、h2c、解压、历史、HAR、组合规则；`wildcard200k` 由约 1743 ms 降到约 102 ms。
  - 解析健壮性：HTTP/1.1 头名 token 与控制字符校验、`head_too_large`、`invalid_content_length`/`conflicting_content_length`、ERANGE；HTTP/2 帧长度/流 ID、HPACK 索引/Huffman/CONTINUATION/动态表上限；逐项变异记录在 `docs/ohos-parser-hardening.md`。
  - 上游 h2：SSE 逐 DATA 转发、h2 `101` 返回 `upstream_h2_upgrade_not_supported`、**串行连接复用池**（`UpstreamH2Pool`，流 ID 递增、`DrainIdle` 判活、失效连接幂等重试）。
  - 发布瘦身：方案 A/B/C 已写，你已选择 C（保持 `dist` HAP 跟踪），不要擅自迁移。
- 现有工具：性能 `tool/bench_native.py`（`-Perf` 非阻断、`-PerfCheck` 阻断、当前未启用）；设备验收 `tool/device_acceptance.py`（本轮不执行，仅作参考）。
- 组件测试通过或 HAP 构建成功不等于生产集成或设备验收；缺失能力保留为 blocking 或 unverified，不许删用例、放宽断言、改计数。

---

### 提示词 1：上游 h2 真并发多路复用与连接池健壮性

```text
你在维护 Aquascope 鸿蒙原生工程的 C++ 代理层。任务：把当前“串行复用”的上游 h2 连接池升级为真正的并发多路复用，同时修掉池本身的健壮性问题。先方案后实现。

已知事实：
- `native-backend/src/runtime/protocol.cpp` 已有 `UpstreamH2Pool` + `PooledH2Connection`：按 `scheme://authority(|client-cert)` 分键，条目用 `busy` 互斥量独占一个 Exchange，流 ID 从 1 按 2 递增，`DrainIdle` 零等待判活，失效连接仅对幂等方法（GET/HEAD/OPTIONS/PUT/DELETE/TRACE）重试一次。
- 因此当前**同一连接上不会有两条并发流**，并发请求到同一源站仍各开一条连接。`docs/ohos-upstream-h2.md` 明确写着“仍未实现：同一连接上的并发多路复用”。
- 需要点名并处理的已知弱点：(a) `Acquire` 持有池互斥量期间执行 `DrainIdle` 的 socket 读取；(b) 每源站上限是“软”的，`Prune` 只淘汰失效/超时条目，突发并发会留下超过 4 条空闲连接；(c) 没有全局条目上限；(d) 复用命中时 `e->upstream_connections` 为 0，需要确认 HAR/UI/导出不会把它误判成“无上游”。
- 不得改变拦截器优先级/注册顺序、通配符 `*` 与转义 `?` 语义、合成响应行为、抓包/导出字段。

请完成：
1. 给出多路复用设计：单读线程 demultiplex（每流队列 + 条件变量）、所有 socket/SSL 读写串行化在同一把连接锁下、写侧流控与请求正文交错、GOAWAY 向所有在飞流广播、RST_STREAM 只影响单流、空闲与总超时归属。写清锁顺序（连接锁 → 流锁，禁止反向）与死锁规避。
2. 实现时保持 `UpstreamH2` 的对外语义不变：一个 Exchange 仍然只看到一个 `http1::ResponseHead` 与一段正文/数据流；SSE 逐 DATA 转发、101 拒绝、块尾 WINDOW_UPDATE 规则不变。
3. 补并发用例：同一源站两条并发 GET 必须共用 1 条 TCP/TLS 连接、两条响应正文各自正确；一条流被 RST 不影响另一条；GOAWAY 后新请求改走新连接；客户端取消一条流时另一条仍完成。
4. 修池健壮性：`DrainIdle` 移出池锁（或改为在条目锁下执行）；每源站与全局条目上限都要硬性生效；补对应的并发压力用例（例如同一源站 20 条并发请求后条目数不超过上限）。
5. 明确若判定“不做多路复用”，必须给出量化理由（复杂度、故障面、设备端收益），并把并发上限写进文档；不要只把“未实现”改成“已实现”。

约束：不得引入无上限缓冲；不得让 HTTP/1.1 客户端看到 h2 请求行；不得删除既有 h2 用例（含 `sequential h2 requests reuse one negotiated origin connection`、`a closed idle origin leg is replaced ...`、三条 h2 SSE 用例）。
验收：完整门禁退出码 0；CTest 与 Node 计数只增不减；审计保持 `blocking=0`、`contract_mismatch=0`。回复按“设计 / 已实现 / 已知边界”三类列出，给出新增用例名与一次变异验证（退回串行时必须失败）。
```

### 提示词 2：数据面畸形输入与长时运行稳定

```text
你在维护 Aquascope 鸿蒙原生工程的 C++ 数据面。任务：补齐 TUN/隧道数据面的畸形输入处置与长时运行稳定性证据，不改正常转发行为。

已知事实：
- `docs/ohos-code-fixes.md` 记录：IPv4 分片不再被误当成独立报文解析，但**未实现分片重组，处理方式是丢弃**，且不宣称支持分片流量。
- `docs/ohos-parser-hardening.md` 记录尚未覆盖：IPv6 扩展头、QUIC、TLS record 层模糊语料、真实网络随机变异。
- `docs/ohos-device-test.md` 只验证过后台 5/10/20 秒，10 分钟以上的稳定性未验证；设备侧仍未验证项保持 `unverified=11`。
- 出站分类器已覆盖 IPv6（含 IPv4-compatible、6to4、Teredo），但数据面本身的 IPv6 报文处置没有对应用例。

请完成：
1. 列出 TUN/隧道读路径上所有长度/协议字段的信任点（源码位置），逐个给出畸形输入（截断、长度欺骗、选项越界、分片、非首分片、IPv6 扩展头链）当前的实际处置：丢弃、报错还是崩溃风险。
2. 为可主机复现的部分补确定性用例（不引入随机种子），保证每次运行一致；对“丢弃”的分支要断言有稳定错误码或明确计数，不能静默。
3. 增加一个可主机运行的短时浸泡测试（例如固定迭代次数下的持续转发 + 反复建连/断连 + 并发上限边界），断言无 fd 泄漏、无内存单调增长、无死锁；把迭代次数与判定写成可复现的固定值，不要做成偶发失败的随机压测。
4. 若决定实现 IPv4 分片重组，必须先给上限（并发重组上下文数、每包最大分片数、总超时）与 DoS 分析；否则保持“丢弃”并写进文档与 `SKILL.md`。
5. 把新增覆盖与仍缺口更新到 `docs/ohos-parser-hardening.md` 与 `docs/ohos-capture-chain-test.md` 的覆盖表。

约束：不得用“捕获所有异常并返回成功”掩盖错误；不得改变协议语义或抓包字段；不得把未验证项写成已通过。
验收：完整门禁退出码 0；审计保持 `blocking=0`、`unverified=11`。回复给出信任点清单、新增用例、防住的缺陷与仍需设备验证的项。
```

### 提示词 3：sanitizer 与模糊测试工具链落地

```text
你在维护 Aquascope 鸿蒙原生工程的构建与测试。任务：把 ASan/UBSan（以及可行的覆盖引导模糊测试）真正跑起来并留下证据，而不是只在文档里写“不可用”。

已知事实（2026-12-11 实测）：
- `native-backend/CMakeLists.txt` 已有默认关闭的 `option(AQUASCOPE_SANITIZE ...)`，探测失败时 `FATAL_ERROR`；实测 `-DAQUASCOPE_SANITIZE=ON` 输出 `AQUASCOPE_SANITIZE requested but the toolchain lacks ASan/UBSan runtime`。
- 本机 GCC 16.2.0；`C:\msys64` 下 `*asan*`/`*ubsan*` 文件为 0；`clang++` 存在但 `lib\clang\23\lib\windows` 只有 `builtins/fuzzer/fuzzer_interceptors/fuzzer_no_main/profile`；`clang++ -fsanitize=fuzzer` 对 `x86_64-w64-windows-gnu` 报 `unsupported option`；PATH 无 `cl.exe`。

请完成：
1. 安装缺失运行库（例如 `mingw-w64-ucrt-x86_64-clang` 的 compiler-rt，或带 C++ AddressSanitizer 组件的 MSVC），记录**具体包名/版本/安装命令**；如果本机策略不允许安装，给出可在另一台机器复现的确切步骤并明确本轮仍未验证。
2. 装好后在独立目录（`build/native-sanitize`，不得用于 HAP 交叉编译）跑完整 CTest，把失败/泄漏/未定义行为逐条修掉或记录为已知问题；不要用 `ASAN_OPTIONS=detect_leaks=0` 之类的开关把问题关掉。
3. 若 libFuzzer 可用，为 HTTP/1.1 头解析、`DecodeChunked`、HPACK 解码、HTTP/2 帧解析各建一个 harness，固定种子跑有界时长（写清 `-runs`/`-max_total_time`），把崩溃与耗时记录进文档；模糊测试**不得**进入门禁。
4. 若仍不可用，更新 `docs/ohos-parser-hardening.md` 的“不可用”表格，写清检查项、命令与输出，不夸大结论。
5. 无论哪种结果，都要保证普通构建与完整门禁不受影响（sanitizer 目录与 fuzz harness 不得进入 `tool/ci_native.ps1` 的阻断路径）。

约束：不得把 sanitizer 选项默认打开；不得提交第三方二进制或 fuzz 语料大文件；不改契约。
验收：完整门禁退出码 0；回复给出安装内容、运行命令、sanitizer/fuzz 结果（或不可用的确切原因）与新增/修改文件。
```

### 提示词 4：性能基准收敛与阻断阈值

```text
你在维护 Aquascope 原生工程的性能基准。任务：为第二轮新增的 h2 连接池路径补基准，并就“是否启用阻断阈值”给出有依据的结论。

已知事实：
- `tool/bench_native.py` 支持多次运行、median/P95、`--write-baseline`、`--check`（超过基线 2 倍且绝对差 >5 ms 才判回归）；`tool/perf_baseline.json` 已记录主机基线；`-Perf` 非阻断、`-PerfCheck` 阻断且**当前未启用**。
- `native-backend/tests/test_perf_p3.cpp` 覆盖端到端转发、h2c、解压、历史、HAR、组合规则；未覆盖“复用命中 vs 新建连接”的差异，也没有池并发场景。
- 设备侧性能与大正文 RSS 仍未测量，`unverified=11` 不变。

请完成：
1. 增加可稳定复现的指标：同源站 N 次串行请求在“复用命中”和“每次新建”两种路径下的耗时与建连次数；池并发上限压力下的吞吐/延迟；正文 1 KiB / 1 MiB / 8 MiB 的转发与 RSS 峰值。
2. 固定样本、并发、预热、迭代与度量口径，写进 `docs/ohos-performance-baseline.md`；设备项标注未验证。
3. 用数据回答是否启用 `-PerfCheck`：给出建议阈值、波动容忍与依据（P95 波动范围），并说明在共享 CI 主机上误报风险。若建议启用，默认只对“波动小且绝对差有业务意义”的子集阻断。
4. 若发现热点，先给对比数据再改，单次改动可回退并补回归；不要做“看起来更快”的重写。
5. 复核复用命中时 `upstream_connections` 为 0 是否影响 HAR/UI 展示，若影响则给出最小修复。

约束：不得为性能改协议语义、抓包字段、拦截器顺序或合成响应；不得引入无上限缓冲；不得用单次采样改写基线。
验收：完整门禁退出码 0；`-Perf` 能产出新报告；回复给出新增指标、基线、是否启用 `-PerfCheck` 的结论与仍未覆盖项。
```

### 提示词 5：TLS 边界、证书锁定与不支持的协议

```text
你在维护 Aquascope 原生工程的 TLS 与协议支持边界。任务：把“能做但没做”和“明确不支持”分清楚，并让用户可诊断。

已知事实：
- `docs/ohos-capture-chain-test.md` 记录未覆盖：证书锁定（pinning）App、IPv6、长时间运行稳定性。
- `docs/ohos-upstream-h2.md` 明确未实现 HTTP/3、服务端推送、h2 优先级树；`docs/ohos-parser-hardening.md` 未覆盖 TLS record 层。
- 现有能力：mTLS 客户端证书匹配、上游 CA 目录、h2 ALPN、`101` 明确拒绝并返回 `upstream_h2_upgrade_not_supported`、客户端证书按 host 匹配。
- 设备信任链（系统 CA 手动信任）只能在授权设备验证，保持 `unverified=11`。

请完成：
1. 审计证书校验路径：pinning App 连接失败时，用户看到的是哪条错误码与哪层信息？给出源码位置，并确保失败**不静默成功**、不降级为明文、不把证书错误吞成超时。
2. 为可主机复现的情形补用例：证书链失败、过期、主机名不匹配、CA 目录缺文件、客户端证书被服务端拒绝；每项断言稳定错误码与可诊断消息。
3. TLS record 层与 ClientHello 解析（若有）补畸形语料：截断 record、超长 record、非法 version、ALPN 列表异常；解析失败必须拒绝连接而不是继续。
4. 为 HTTP/3/QUIC、ECH、服务端推送写出明确处置（拒绝/忽略/降级）并在 UI 与 `SKILL.md` 中可见；不要伪造支持。
5. 把“仍需设备验证”的项（pinning 真实 App、系统 CA 信任）写进 `docs/ohos-native-form-coverage.md` 与设备矩阵引用，不减少 `unverified`。

约束：不得关闭 TLS 校验；不得把证书失败改写成成功；不得引入忽略错误的兼容开关。
验收：完整门禁退出码 0；`integration_errors=0`、`blocking=0`。回复给出错误码表、用例名、防住的缺陷与仍需设备确认的项。
```

### 提示词 6：失败语义与错误码审计

```text
你在维护 Aquascope 原生工程。任务：审计“失败是否一定失败”，确保没有任何路径把错误吞成成功或 200。

已知事实：
- 审计当前统计 `stable_error=53`、`runtime_error=46`，`blocking=0`、`integration_errors=0`；这些计数来自 `tool/audit_coverage.py` 与原生错误目录，**不得为了好看改计数**。
- 代理路径已有大量稳定错误码（如 `upstream_h2_reset`、`upstream_h2_goaway`、`upstream_h2_timeout`、`response_stream_cancelled`、`invalid_content_length`、`blocked` 等），但拦截器脚本、MCP 工具、导出/导入、存储写入的失败是否都映射成稳定码尚未系统核对。
- 抓包时若响应头已发出，错误只能体现在记录与 UI 上，不能改写成成功。

请完成：
1. 逐个模块列出“可能失败但返回成功”的候选点：脚本 hook 异常、map/rewrite 规则编译失败、MCP 工具参数非法、导入导出 IO 失败、原子写失败、索引重建失败、JSON 解析失败。给出源码位置与当前行为。
2. 对每处判定：应当返回稳定错误码、应当保留部分成功、还是应当中断。修掉“吞错误”的路径，并保证错误码不随意改名（改名必须同步契约与文档）。
3. 补用例：每类失败至少一条，断言错误码而非仅断言“失败”；对“响应已开始后的失败”断言记录里带错误且客户端收到明确终止（不是静默截断）。
4. 核对 UI 展示：错误码是否能在详情页/日志看到，是否有“已保存”但其实失败的情况；持久化字段要与后端 serializer/config manager 同步，不能只在界面改默认值。
5. 输出一张错误码对照表（模块 / 触发条件 / 错误码 / 是否可见），写进 `review.md` 或新建小节，不新增重复错误码。

约束：不得删除既有错误码；不得用 `catch (...) { return ok; }` 掩盖；不得放宽任何断言。
验收：完整门禁退出码 0；审计计数不得减少；回复给出候选点清单、已修项、新增用例与仍需人工确认的展示问题。
```

---

## 建议顺序

1. 提示词 1（上游 h2 多路复用与池健壮性，价值最高）
2. 提示词 2（数据面畸形输入与浸泡，风险低）
3. 提示词 6（失败语义审计，横切面）
4. 提示词 5（TLS 边界与不支持项，本地可验证部分）
5. 提示词 3（sanitizer/fuzz 落地，需装工具链）
6. 提示词 4（性能基准收敛与阈值决策）

每条完成后更新 `review.md` 的证据与残余风险，并保留“设备未验证”计数，直到真实证据出现。若某条判定为“不做”，必须留下量化理由与可见性补救，而不是静默跳过。

## 本轮已排除（按要求）

以下三项需要额外批准或外部条件，本文件不再收录，避免投喂后卡在等待：

- h2c CONNECT 逐流旁路解析（tap）：会改变现有字节隧道语义，需先批准方案。
- 自托管 runner 首次落地：本机无 `.runner`/`Runner.Listener`，Actions 无 `Native gate` 记录。
- 11 项设备验收与实机 UI：`hdc list targets` 为 `[Empty]`，无授权设备；审计保持 `unverified=11`。
