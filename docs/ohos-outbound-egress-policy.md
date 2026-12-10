# 出站访问策略（native HTTP/WebSocket 客户端）

适用代码：`native-backend/src/tools/http_client.{h,cpp}`。本文记录哪些调用方可以访问本机与私网、策略在哪里执行、以及仍然防护不到的边界。

## 1. 为什么按调用方分级

威胁不是"程序访问网络"，而是**不可信输入决定目标地址**。用户手输 URL、重放自己抓到的包、控制局域网设备都是正常功能；脚本与 MCP 客户端则可能被规则包、第三方 agent 或提示注入驱动。若全局封私网，远程设备控制、用户自建上报服务与本地 mock 源站会一并失效。

因此 `HttpSpec::scope` 有两档，默认值是严格档，调用方必须显式放宽：

| 档位 | 允许 | 拒绝 |
| --- | --- | --- |
| `kPublicOnly`（默认） | 公网单播地址 | loopback、私网、链路本地、组播、保留、云元数据 |
| `kLocalNetwork` | 公网 + loopback + 私网（含 CGNAT） | 链路本地、组播、保留、云元数据 |

云元数据与保留地址在任何档位都拒绝。

## 2. 各调用方的档位

| 调用方 | 位置 | 档位 | 理由 |
| --- | --- | --- | --- |
| 脚本 `fetch` | `runtime/native_backend.cpp` `SetFetch` | `kPublicOnly` + 8 MiB 正文上限 | 规则脚本可来自共享规则包，属不可信输入 |
| MCP `send_request` | `mcp/dispatcher.cpp` | `kPublicOnly` | MCP 客户端是外部 agent |
| 上报 webhook | `runtime/native_backend.cpp` 上报循环 | `kLocalNetwork` | 用户自建服务常在内网 |
| 远程设备控制 | `remote/remote.cpp` | `kLocalNetwork` | 功能本身面向局域网设备 |
| 请求发送/重放 | `runtime/editor.cpp` | `kLocalNetwork` | 用户手输或手选，属用户动作 |
| replay 执行 | `runtime/editor.cpp`、`tools/replay.cpp` | `kLocalNetwork` | 同上；持久化条目不带档位，执行前显式放宽 |
| WebSocket | `runtime/editor.cpp` | `kLocalNetwork` | 同上 |

## 3. 执行点

1. **解析后分类**：`Connect()` 对 `getaddrinfo` 的每个候选调用 `getnameinfo(NI_NUMERICHOST)`，把结果交给 `ClassifyOutboundAddress`。检查的是即将 `connect` 的那个地址，因此十进制整型 IP、八进制/十六进制写法、`::ffff:` 映射以及重绑定 DNS 的应答都会按真实地址判定。
2. **失败语义**：被拒时返回稳定 token `blocked_address`，不回显具体网段，避免向不可信调用方泄露内网拓扑。
3. **总时长**：`timeout_ms` 是整次交换的预算，不是单次 `recv`。每次读之前按剩余预算刷新 `SO_RCVTIMEO`，超预算返回 `timeout`。这挡住了"每次只发一个字节"的滴水式挂起。
4. **响应体**：`HttpSpec::max_body_bytes` 默认 64 MiB，调用方只能调低；脚本 `fetch` 用 8 MiB。
5. **重定向**：不跟随。3xx 原样返回状态与响应体，`Location` 目标不会被访问。
6. **TLS**：`SSL_CTX` 固定走 `ConfigureClientTrust`（`ca_directory`/`ca_pem`），没有关闭校验的入口。

## 4. 地址分类表

IPv4：`169.254.169.254`、`100.100.100.200` → `metadata_address`；`0/8`、`240/4`（含 `255.255.255.255`）、`192.0.2/24`、`198.51.100/24`、`203.0.113/24`、`198.18/15` → `reserved_address`；`127/8` → `loopback_address`；`169.254/16` → `link_local_address`；`224/4` → `multicast_address`；`10/8`、`172.16/12`、`192.168/16`、`100.64/10` → `private_address`。

IPv6：`fd00:ec2::254` → `metadata_address`；`::` → `reserved_address`；`::1` → `loopback_address`；`fc00::/7` → `private_address`；`fe80::/10` → `link_local_address`；`ff00::/8` → `multicast_address`；`2001:db8::/32`、`64:ff9b::/96`（NAT64 可绕过 v4 判定）→ `reserved_address`；`::ffff:0:0/96` 解包后按 IPv4 判定。非数字输入 → `unclassified_address`（宁可拒绝，也不放行未检查的目标）。

## 5. 仍然防不住的边界

- **公网可达即放行**：脚本仍可访问任意公网地址，包括云上同租户服务。
- **DNS 竞态**：`ExecuteHttp` 检查的是解析结果，检查与连接之间没有再次解析，因此不存在"检查 A、连接 B"的窗口；但**上游 DNS 缓存投毒**仍可让一个公网域名指向内网地址——此路径已被地址分类拦住，代价是这类域名直接不可用。
- **WebSocket 有窗口**：`ExecuteWebSocket` 先用 `getaddrinfo` 判定，再交给 `net::Stream::Connect` 重新解析，两步之间存在短暂窗口。唯一调用方是用户手输 URL 的 WebSocket 页，风险有限，未改为自定义解析。
- **链路本地一律拒绝**：`169.254/16` 与 `fe80::/10` 在两档都拒绝，因此依赖链路本地发现（如部分 IoT/打印机）的场景不可用。
- **重定向不跟随**：需要跟随 `Location` 的场景（多数 OAuth 流程）必须由调用方自己循环，且不会获得本策略的保护。
- **`confirm:true` 不是真人审批**：MCP 破坏性工具的确认由客户端声明，不能证明有人操作。

## 6. 验证

- `native-backend/tests/test_http_client.cpp`：地址分类表（27 条）、严格档拒 loopback、元数据双栈拒绝、总时长、重定向不跟随、调用方正文上限。
- `native-backend/tests/test_mcp_tools.cpp`：`send_request` 对 loopback 返回 `blocked_address`，`replay_flow` 仍可访问本地源站。
- 变异验证：把 `ClassifyOutboundAddress` 改成恒放行，上述用例 20+ 条断言失败；去掉总时长检查，`deadline is not stretched by per-recv timeouts` 失败。
