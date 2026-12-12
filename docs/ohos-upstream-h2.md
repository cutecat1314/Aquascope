# 上游 h2 协商与 h2c CONNECT 边界

本文记录提示词 4 的方案、实现与已知边界。实现集中在 `native-backend/src/runtime/protocol.cpp`，测试集中在 `native-backend/tests/test_production_protocol.cpp`。

## 结论

| 边界 | 结论 |
| --- | --- |
| 源站只接受 HTTP/2 | 已实现：TLS ALPN 协商 h2 后按 h2 帧发送请求，源站选择 http/1.1 时保持原路径 |
| 明文 h2c 经 `CONNECT` 逐流抓包 | 不实现逐流解析；记录显式标注为不透明 `TCP tunnel`，不再显示成 `HTTP/1.1` |

## 方案一：源站腿协商 h2（已实现）

### 触发与分派

- 开关沿用持久化配置 `enabledHttp2`（默认 `false`，见 `ConfigStore.ets` 与 `NativeBackend::ConfigureProtocol`），不新增配置键，因此 `contracts/baseline/storage.json` 不变。
- 仅在 `https` 且 `StartClientTls(..., options_.http2, ...)` 的 ALPN 实际选中 `h2` 时进入 h2 路径；`http://` 明文源站与未选 h2 的源站继续走原有 HTTP/1.1 序列化。
- 复用 `http2::H2Connection(false)`、`http2::FromH1Request`、`http2::FromH2Response` 与现有 HPACK/流控实现，没有新增第二套 h2 编解码。

### 请求与响应

- 发送固定前言、空 SETTINGS、单流 HEADERS（无正文时带 END_STREAM），正文按 `SendWindow` 分块发送。
- 接收侧处理 SETTINGS ACK、PING ACK、WINDOW_UPDATE、RST_STREAM、GOAWAY；每收到 DATA 之外的数据帧都会给对端补充接收窗口，最后一帧不再补窗口，避免对端关闭后的无意义写入。
- 总超时 30 秒；SSE 响应头发出后改为 60 秒无数据空闲超时。
- 响应仍回填同一个 `interceptors::Exchange`，因此拦截器顺序/优先级、通配符规则、合成响应、抓包索引、正文存储与 HAR/zip 导出语义不变。

### 连接复用与并发多路复用（2026-12-11 第二轮）

- 同一次抓包会话内共享一个 `UpstreamH2Pool`（`ProtocolOptions::h2_pool`，由 `CaptureSession` 持有并在配置变更时 `ClearUpstreamH2Pool` 失效）。池键为 `scheme://authority` 再按是否命中客户端证书追加 `|client-cert`，避免把带证书的连接交给不该出示证书的主机。
- **同一连接支持多条并发流**：每个 Exchange 在 `Acquire` 时预留容量，发送 HEADERS 时在连接锁内分配严格递增的奇数流 ID 并注册 `H2StreamCall`；读侧由一个线程在 `io_mutex` 内读取，`H2Connection::Receive` 与事件分派在 `mu` 内完成，HEADERS/DATA/RST 按 `stream_id` 投递到各流自己的队列。响应拦截器、SSE 回调与正文消费都不持有连接锁，因此慢消费者不会阻塞其他流。
- 锁序固定为：池 mutex → 连接 `mu`；`mu` → `io_mutex`。`PumpH2Events` 在取池锁前释放 `mu`。socket 读写都在 `io_mutex` 内串行，避免同一个 SSL/BIO 的 retry 状态被并发读写破坏。
- 收到 SETTINGS 前每条连接只允许一条流在飞，其他请求等待而不是新建连接；收到首个 SETTINGS 后按 `SETTINGS_MAX_CONCURRENT_STREAMS`（上限 100）放开。未携带该设置时使用 RFC 默认 100。
- 连接级 DATA 窗口在读侧立即补；流级窗口由所属 Exchange 消费后补，避免一条慢流耗尽连接窗口后连其他流的 WINDOW_UPDATE 都发不出。
- RST_STREAM 只标记对应流；GOAWAY/EOF/协议错误标记该连接上所有在飞流并淘汰连接。若失败发生在收到响应头之前、方法幂等（GET/HEAD/OPTIONS/PUT/DELETE/TRACE）且是复用连接，会在重新 `Acquire` 得到的另一条连接上重试一次；不满足条件就按稳定错误码失败，不静默改写结果。
- **硬上限**：每源站最多保留 4 条、全局最多 64 条；创建中的连接用 `pending_`/`pending_global_` 计数，避免并发突发同时突破上限。超过上限的新连接不登记进池，只服务当次 Exchange。全局紧张时先淘汰其他源站的空闲腿；池满时 `Acquire` 最多等待 30 秒，超时返回 `upstream_h2_pool_exhausted`。空闲 60 秒淘汰；配置变更立即失效。
- `Exchange::upstream_connections` 仍表示“本请求实际新建的物理连接数”，复用命中为 0。该字段不进入抓包记录/HAR/UI 序列化，只供拦截器链内部使用，因此不会被误展示为“无上游”。
- 仍未实现：h2 优先级树、服务端推送；连接复用是**按源站串行分配、可并发多流**，不做跨源站代理连接合并。

### 失败与回退

- 源站不支持 h2：ALPN 返回 `http/1.1`，直接走原 HTTP/1.1 路径，这是正常降级，不是重试。
- 源站选中 h2 后帧损坏、被重置或超时：本次 Exchange 失败，客户端收到 502 与稳定错误码（如 `upstream_h2_reset`），不静默改写成成功。
- 客户端请求行仍为 HTTP/1.1；只有 ALPN 明确选择 h2 的源站腿使用 h2 帧。

### 已知边界

- 上游 h2 已支持同一连接上的并发多流；但每条连接仍只有一个读线程、写帧在连接锁内串行，不做 h2 优先级调度或服务端推送。
- 并发上限受源站 `SETTINGS_MAX_CONCURRENT_STREAMS`、每源站 4 条与全局 64 条约束；达到上限后请求排队（最多 30 秒）而不是无限建连。
- 上游 h2 的 `text/event-stream` 自 2026-12-11 起逐 DATA 转发：响应头先经 `onResponse` 拦截器，再以 HTTP/1.1 chunked 发给客户端；每个 DATA 同时进入 `capture_.bytes`，完整 SSE 事件进入 `capture_.frame`。普通响应仍整段缓冲后交给现有响应拦截器。
- SSE 长连接在响应头发出后使用 60 秒无数据空闲超时（不是从请求开始的总时长）；源站正常 END_STREAM 后结束。客户端断连会使写入失败并终止本次上游读取。没有事件重放、`Last-Event-ID` 重连或服务端推送。
- 上游 h2 收到 `101` 时返回稳定错误 `upstream_h2_upgrade_not_supported`，不会把 h2 响应当成 HTTP/1.1 Upgrade 或静默切换协议；WebSocket 仍只走 HTTP/1.1 上游 101 路径。
- 未实现 HTTP/3、服务端推送、上游 h2 优先级树。

## 方案二：h2c CONNECT 逐流抓包（不实现）

明文 h2c 经 `CONNECT` 时，当前保持“按字节原样隧道”。要做到逐流记录，需要在隧道中部识别 h2 前言、解析帧与 HPACK、维护双向流状态与流控，同时还要保证原始字节转发、重放、断点与导出一致。这会引入新的解析状态、缓冲上限与故障面，且与“字节透传”不变量直接冲突，因此本轮不做。

替代行为（已实现）：`CONNECT` 记录使用 `tcp://host:port` 或 `tls://host:port`，`protocol` 标记为 `TCP tunnel` / `TLS tunnel`，详情页不再把它误标成 `HTTP/1.1`。2026-12-11 起，该协议字段也进入首页列表元数据与关键词搜索；HAR 条目额外写入 `_aquascopeOpaqueTunnel:true` 和 `_aquascopeTunnelProtocol`，避免把隧道标记误当成 HAR `httpVersion`。仍只有一条 `CONNECT` 记录，不包含逐流 HTTP 头/正文。

## 测试与变异

新增/更新用例（`PRODUCTION.protocol`、`HTTP2.core`、`ohos_native_vpn_chain_test.cjs`）：

- `origin leg negotiates ALPN h2 and crosses upstream flow control`：只接受 h2 的源站返回 70000 字节响应，覆盖 ALPN、h2 请求帧、上游流控（超过 65535 窗口）与完整正文。
- `posted body crosses the negotiated h2 origin leg byte for byte`：20000 字节 POST 正文经 h2 DATA 帧往返一致。
- `h2 origin SSE response head arrives before upstream completes`、`h2 origin SSE first DATA is forwarded before END_STREAM`、`h2 origin SSE preserves event bytes and terminates chunking`：源站发出首个事件后保持连接，测试必须在 END_STREAM 前收到响应头和首个 chunk，随后核对第二个事件与 chunked 结束符。去掉 `UpstreamH2` 的 SSE 分派（退回整段缓冲）后，首条早到断言失败；已做临时变异并恢复。
- `literal name index 33 is not parsed as a dynamic table size update`：HPACK 解码器把 `01xxxxxx`（名字索引 ≥32，如 `date`）误判为 `001xxxxx` 动态表尺寸更新，导致 Node 源站的响应被当成 `hpack_invalid_index`；本轮修复并加回归。
- `h2c CONNECT is labelled as an opaque tunnel, not HTTP/1.1`：隧道记录协议字段为 `TCP tunnel`。
- 既有 `h2 client streams are forwarded with an HTTP/1.1 request line` 保持：源站只支持 h1 时仍写 HTTP/1.1。
- `HTTPS with ALPN h2 is decrypted and captured per stream`：Node 安全 h2 源站端到端通过，响应逐流进入抓包。

- `sequential h2 requests reuse one negotiated origin connection`：同一客户端 h2 连接上连续两条 GET，源站只接受 1 次 TCP/TLS，第二条以 stream 3 到达并返回 `origin-reuse-3`。
- `a closed idle origin leg is replaced instead of failing the request`：源站每次响应后立即关闭连接，第二条请求仍返回 `served-2` 且源站接受 2 次连接，证明失效连接被丢弃/重试而不是变成 502。
- `six simultaneous requests share one origin h2 connection`：6 个并发客户端请求必须全部成功，源站记录的最大同时在飞流 ≥2 且只接受 1 次连接。
- `a reset origin stream fails only its own request` / `the neighbouring stream completes after RST_STREAM`：一条流被 RST 时同连接的另一条流正常完成，连接不被淘汰。
- `a request cut by GOAWAY is not reported as a valid response` / `a request after GOAWAY succeeds on a fresh origin connection`：GOAWAY 中断的请求不会被伪造成成功，后续请求走新连接。
- `all requests complete with max_concurrent_streams=1` / `per-origin pool retains at most four connections`：源站强制单流并发时 8 条并发流全部完成，且池内保留连接数 ≤4。

变异验证：把 `StartClientTls` 的 h2 协商参数临时改回 `false`，新用例 `origin leg negotiates ALPN h2 ...` 立即失败；恢复后通过。把 SETTINGS 通告的 `max_concurrent` 强制改为 1 后，并发用例因源站接受多条连接而失败（变异 KILLED），随后恢复。早期“禁用复用”变异同样被复用用例杀死；失效连接由幂等重试兜底。

## R4：trailers / GOAWAY / SSE 边界（2026-12-11）

### 现状与选择

- **trailers：明确丢弃但保留可见标记。** 第二个及之后的 HEADERS 块仍进入 HPACK 解码并参与 END_STREAM，但不转换成 HTTP/1.1 trailer。每收到一个 trailer 块，`H2StreamCall::trailers_dropped` 加一；成功结束时写入内部响应头 `X-Aquascope-H2-Trailers-Dropped: <n>`。该头保留在 `Exchange`/抓包响应头/HAR 元数据中，但在发给 HTTP/1.1 客户端、h2 客户端或 SSE 响应头之前统一剥离。没有新增 HAR 字段，也没有把 `grpc-status` 误当成初始响应头。选择“转发 trailer”会改变 chunked 终止与导出字段面，本轮不做。
- **GOAWAY：按 RFC 7540 last-stream-id 区分。** 读侧收到 GOAWAY 后遍历该连接的流：`id > last_stream_id` 标记 `retry_safe=true`，`id <= last_stream_id` 标记 false；随后仍淘汰整条连接。重试条件新增 `call->retry_safe`，因此“已被源站处理”的流不会因幂等方法而盲目重放，高于 last-stream-id 的流仍可在未收到响应头时安全重试一次。新请求走新连接。
- **SSE：新增有界事件解析。** `SseParser::Feed` 返回 bool 与 `sse_event_too_large`；未结束行缓冲上限 1 MiB + 64 KiB，单个未分发事件的 data 累计上限 1 MiB。超限终止该次上游处理，不继续无界追加；已转发的原始 chunk 不收回。普通多行事件、注释、CRLF、`event/id/retry` 语义不变。`capture_.frame` 仍只保存事件 data 的既有截断 JSON（4 KiB），不是无界事件副本。
- **正文上限**：普通 HTTP/1.1 请求、普通响应及 h2 非 SSE 响应累计缓冲均执行 64 MiB 上限（Debug 测试可通过 `g_test_buffered_body_limit` 降低阈值，Release/OHOS 固定 64 MiB）；超限返回 `request_body_too_large` / `response_body_too_large`。SSE 属于显式流式路径，不按总时长/总字节截断，但受 60 秒空闲超时与单事件 1 MiB 限制。

### 新增确定性用例与实测

- `h2 response DATA followed by trailers completes normally`（同一用例同时断言内部标记不上 HTTP 线、抓包响应头计数为 1）。
- `h2 HEADERS END_STREAM completes empty response`、`zero-length h2 DATA before END_STREAM completes`。
- `RST-interrupted SSE is not terminated as a clean chunked EOF`；`client disconnect during SSE closes the upstream exchange`。
- `GOAWAY at/below last-stream-id is not replayed`、`processed stream is not retried after GOAWAY`、`new stream after GOAWAY uses a fresh origin connection`。
- `STREAMS.core`：`sse unterminated event is bounded before unbounded growth` 与累计 data 上限。
- 60 秒真实空闲：手动设置 `RUN_SSE_IDLE_60S=1` 运行 `PRODUCTION.protocol`，实测 `SSE_H2_IDLE_MS=60036.6`，进程 0 failures，日志 `build/r4-sse-h2-idle60.err`。默认门禁不启用该长用例；未测设备后台休眠/系统取消。
- 变异：把 `id <= last_stream_id` 强制改为 `retry_safe=true` 后，`GOAWAY at/below last-stream-id is not replayed` 失败（KILLED），恢复后通过。把正文上限判断改为 `false` 后，`buffered response over ceiling is not forwarded as success` 失败（KILLED），恢复。

## h2c CONNECT 逐流方案（仅方案，未获批准，不实现）

当前 `Tunnel()` 仍是字节透传，默认协议语义、HAR 的 `_aquascopeOpaqueTunnel` / `_aquascopeTunnelProtocol` 与拦截器顺序不变。逐流抓包需要：

1. **状态机**：在识别出的 h2c 前提升级点后分别维护 client/server preface、SETTINGS、HPACK encoder/decoder、每流状态（id、headers、body、END_STREAM/RST）与 GOAWAY last-stream-id；无法识别或协商失败必须回到/保持字节隧道，不能中断原连接。
2. **解析位置**：只在 `Tunnel` 的双向 pump 之前插入新的 `H2StreamObserver`，不得复用上游 `UpstreamH2Pool`（那是代理自己发起的源站连接），也不把观察到的流变成代理重放/拦截的请求。
3. **双向流控与缓冲**：观察不能消耗或篡改原窗口更新；为每个方向设置有界解析队列（建议每流 1 MiB 头/正文预览、每连接 16 MiB 待处理字节），超限进入“opaque fallback”并只保留隧道计数，绝不阻断已建立的字节转发。
4. **一致性**：一个 CONNECT 记录下增加子流索引（不改既有 HAR 顶层字段）；重放/断点/脚本若要作用于子流，必须另行批准，否则明确只读抓包。导出需说明 body 是观察副本还是完整正文，避免与现有 `capture_.bytes` 双写。
5. **故障与代价**：HPACK 状态必须双向独立且与帧顺序一致；乱序/丢帧/压缩炸弹会增加 CPU、内存和故障面；每个连接新增解析线程/队列，高并发 VPN 下主机与设备开销需单独基准。
6. **默认关闭开关位设计**：建议新增持久化配置 `h2cStreamInspect`（默认 `false`），并在审计/功能清单中以“experimental, requires approval”显示；开关关闭时完全不分配 HPACK/流状态。**本轮不新增存储键、不改契约、不实现开关**；若批准，需同步 `storage.json` 的 22 条路径之外的配置字段策略、ArkTS 配置序列化、审计映射和回滚测试。
7. **API 26**：CONNECT 失败时用 `createVpnObserver().onAuthorizationResult` 区分用户拒绝授权；上游 socket 的 `protect(socketFd)` / `protectProcessNet()` 防自环必须在设备阶段确认。`getSystemNetPortStates()`/`queryTraceRoute()` 只用于诊断，不进热路径。

**结论：未获“改变字节隧道默认语义/新增子流数据模型”的批准前，不实现。** 若只做只读观察而不改变转发，也仍需批准上述配置与 HAR 子流模型。

## 门禁

`tool/ci_native.ps1` 完整执行（含 CTest、Node 测试、Debug/Release HAP 与功能审计），审计保持 `blocking=0`、`contract_mismatch=0`，设备项仍是 `unverified=11`。
