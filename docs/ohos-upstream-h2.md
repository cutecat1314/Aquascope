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
- 总超时 30 秒；连接数、并发与现有“一次 Exchange 一条上游连接”模型一致，没有引入多路复用或连接池。
- 响应仍回填同一个 `interceptors::Exchange`，因此拦截器顺序/优先级、通配符规则、合成响应、抓包索引、正文存储与 HAR/zip 导出语义不变。

### 失败与回退

- 源站不支持 h2：ALPN 返回 `http/1.1`，直接走原 HTTP/1.1 路径，这是正常降级，不是重试。
- 源站选中 h2 后帧损坏、被重置或超时：本次 Exchange 失败，客户端收到 502 与稳定错误码（如 `upstream_h2_reset`），不静默改写成成功。
- 客户端请求行仍为 HTTP/1.1；只有 ALPN 明确选择 h2 的源站腿使用 h2 帧。

### 已知边界

- 上游 h2 不建立多路复用，也不复用连接；每个请求重新连接，与现有模型一致但吞吐低于真正的 h2 客户端。
- 上游 h2 响应当前整段缓冲后交给现有响应路径；SSE 在上游 h2 下不是逐事件实时推送，WebSocket 的 101 升级也不适用于 h2。
- 未实现 HTTP/3、服务端推送、上游 h2 优先级树。

## 方案二：h2c CONNECT 逐流抓包（不实现）

明文 h2c 经 `CONNECT` 时，当前保持“按字节原样隧道”。要做到逐流记录，需要在隧道中部识别 h2 前言、解析帧与 HPACK、维护双向流状态与流控，同时还要保证原始字节转发、重放、断点与导出一致。这会引入新的解析状态、缓冲上限与故障面，且与“字节透传”不变量直接冲突，因此本轮不做。

替代行为（已实现）：`CONNECT` 记录使用 `tcp://host:port` 或 `tls://host:port`，`protocol` 标记为 `TCP tunnel` / `TLS tunnel`，UI 与导出不再把它误标成 `HTTP/1.1`。

## 测试与变异

新增/更新用例（`PRODUCTION.protocol`、`HTTP2.core`、`ohos_native_vpn_chain_test.cjs`）：

- `origin leg negotiates ALPN h2 and crosses upstream flow control`：只接受 h2 的源站返回 70000 字节响应，覆盖 ALPN、h2 请求帧、上游流控（超过 65535 窗口）与完整正文。
- `posted body crosses the negotiated h2 origin leg byte for byte`：20000 字节 POST 正文经 h2 DATA 帧往返一致。
- `literal name index 33 is not parsed as a dynamic table size update`：HPACK 解码器把 `01xxxxxx`（名字索引 ≥32，如 `date`）误判为 `001xxxxx` 动态表尺寸更新，导致 Node 源站的响应被当成 `hpack_invalid_index`；本轮修复并加回归。
- `h2c CONNECT is labelled as an opaque tunnel, not HTTP/1.1`：隧道记录协议字段为 `TCP tunnel`。
- 既有 `h2 client streams are forwarded with an HTTP/1.1 request line` 保持：源站只支持 h1 时仍写 HTTP/1.1。
- `HTTPS with ALPN h2 is decrypted and captured per stream`：Node 安全 h2 源站端到端通过，响应逐流进入抓包。

变异验证：把 `StartClientTls` 的 h2 协商参数临时改回 `false`，新用例 `origin leg negotiates ALPN h2 ...` 立即失败；恢复后通过。

## 门禁

`tool/ci_native.ps1` 完整执行（含 CTest、Node 测试、Debug/Release HAP 与功能审计），审计保持 `blocking=0`、`contract_mismatch=0`，设备项仍是 `unverified=11`。
