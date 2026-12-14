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
3. **总时长与取消**：`timeout_ms` 是整次交换的预算，不是单次 `recv`。每次读之前按剩余预算刷新 `SO_RCVTIMEO`，超预算返回 `timeout`。这挡住了"每次只发一个字节"的滴水式挂起。`HttpSpec::cancelled` 可传入取消谓词；可取消请求的接收等待按最多 100 ms 切片观察标志，等待中的响应返回 `cancelled`。脚本 `fetch` 使用本次脚本剩余 deadline（且不超过 1500 ms），map/script 规则会收到代理运行状态；停止会话可中断响应等待。DNS 与阻塞 `connect` 仍受原有连接超时约束，不是即时取消。
4. **响应体**：`HttpSpec::max_body_bytes` 默认 64 MiB，调用方只能调低；脚本 `fetch` 用 8 MiB。
5. **重定向**：**默认不跟随**（含 `kLocalNetwork`，保留既有行为与 `TestRedirectNotFollowed`）。仅当用户动作调用方显式设置 `HttpSpec::follow_redirects=true` 且 scope 为 `kLocalNetwork` 时才跟随；`kPublicOnly` 即使误设该标志也强制不跟随。跟随上限 `max_redirects` 默认 3、硬上限 `kMaxRedirectHops=5`，每跳重新解析并经同一分类器；https→http 返回 `redirect_downgrade_rejected`；只在源不变时保留 `Authorization`/`Cookie`/`Proxy-Authorization`，跨源全部剥离；303（以及 301/302 的非 GET/HEAD）改为 GET 并丢弃正文与 `Content-Length`/`Content-Type`；所有跳共享最初的墙钟预算与正文上限，不重置。超限返回 `redirect_limit`。
6. **TLS**：`SSL_CTX` 固定走 `ConfigureClientTrust`（`ca_directory`/`ca_pem`），没有关闭校验的入口。握手失败按 `SSL_get_verify_result` 细分：证书过期/尚未生效 → `tls_certificate_expired`；主机名/IP 不匹配 → `tls_hostname_mismatch`；无法找到可信签发者、签名失败、自签名/链不受信 → `tls_untrusted_chain`；其他校验错误 → `tls_certificate_invalid`；没有校验结果的握手失败仍是 `tls_handshake_failed`。这些码目前作为工具结果返回；`contracts/baseline/ui-errors.json` 未新增条目（契约计数不变），ArkTS 对未知码回退显示原始码，三语本地化需在获批扩展错误契约后补齐，不能声称已有译文。
7. **请求行/头注入**：`ParseUrl` 拒绝控制字符与裸空格；`ExecuteHttp` 要求 method 是 HTTP token、头名是 token、头值不含 CR/LF（允许水平制表符）。不合法时在连接前分别返回 `invalid_url`、`invalid_method`、`invalid_header`。这避免脚本/MCP 提供的 URL 或头把额外请求行注入上游。
8. **remote_url 元数据**：MCP `create_script`/`update_script` 额外校验 `remote_url`：仅允许 http/https、最长 2048、不得含 CR/LF 或 userinfo，失败返回 `invalid_remote_url`。该字段仍只持久化、不拉取。

## 4. 地址分类表

IPv4：`169.254.169.254`、`100.100.100.200` → `metadata_address`；`0/8`、`240/4`（含 `255.255.255.255`）、`192.0.2/24`、`198.51.100/24`、`203.0.113/24`、`198.18/15` → `reserved_address`；`127/8` → `loopback_address`；`169.254/16` → `link_local_address`；`224/4` → `multicast_address`；`10/8`、`172.16/12`、`192.168/16`、`100.64/10` → `private_address`。

IPv6：`fd00:ec2::254` → `metadata_address`；`::` → `reserved_address`；`::1` → `loopback_address`；`fc00::/7` → `private_address`；`fe80::/10` → `link_local_address`；`ff00::/8` → `multicast_address`；`2001:db8::/32`、`64:ff9b::/96`（NAT64 可绕过 v4 判定）→ `reserved_address`；`::ffff:0:0/96`、IPv4-compatible `::/96`、6to4 `2002::/16` 与 Teredo `2001:0000::/32` 解包内嵌 IPv4 后按 v4 判定。反解失败的候选地址按 `unclassified_address` 拒绝，不再继续连接。非数字输入 → `unclassified_address`（宁可拒绝，也不放行未检查的目标）。

## 5. 仍然防不住的边界

- **DNS / 阻塞 `connect` 不能即时取消**：地址分类覆盖实际解析候选，响应读取可按剩余 deadline 与取消谓词切片，但 `getaddrinfo` 和已经进入的阻塞 `connect` 不受 100 ms 取消轮询控制；停止会话后仍可能等待系统连接超时。不得把“响应等待可取消”描述成所有网络阶段都可立即中断。
- **公网可达即放行**：脚本仍可访问任意公网地址，包括云上同租户服务。
- **DNS 竞态**：`ExecuteHttp` 检查的是解析结果，检查与连接之间没有再次解析，因此不存在"检查 A、连接 B"的窗口；但**上游 DNS 缓存投毒**仍可让一个公网域名指向内网地址——此路径已被地址分类拦住，代价是这类域名直接不可用。
- **WebSocket 判定与连接之间仍有窗口**：`ExecuteWebSocket` 只解析一次，选中第一个通过分类的数字地址，再用 `net::Stream::ConnectResolved(AI_NUMERICHOST)` 直连该地址，因此不存在二次 DNS 重绑定窗口，TLS SNI 与 Host 仍使用原域名；但地址分类、连接建立和升级不是原子操作，路由/VPN 变化仍可能改变实际路径。DNS 与阻塞 `connect` 不能即时取消；若首个允许地址连接失败，当前不会自动尝试另一个已解析候选。
- **链路本地一律拒绝**：`169.254/16` 与 `fe80::/10` 在两档都拒绝，因此依赖链路本地发现（如部分 IoT/打印机）的场景不可用。
- **重定向默认不跟随**：未显式开启 opt-in 的调用方（包括脚本与 MCP）需要自行处理 `Location`，且不会获得跟随保护；开启跟随的本地用户动作只覆盖 http(s)，不覆盖 WebSocket 升级。
- **`remote_url` 只保存地址**：MCP `create_script`/`update_script` 的 `remote_url` 仅校验并持久化，**不下载、不缓存、不执行远程内容**，也不存在“已同步”状态。UI/文档不得暗示它已经拉取规则。若未来实现受控拉取，必须另走 https + `kPublicOnly` + 8 MiB + 总时长 + 内容哈希与失败不覆盖旧规则的方案。
- **TLS 错误文案尚未本地化**：细分码尚未进入错误契约，界面目前显示原始稳定码；这不影响诊断，但不能称为已完成三语翻译。
- **`confirm:true` 不是真人审批**：MCP 破坏性工具的确认由客户端声明，不能证明有人操作。

## 6. TLS 细分错误码进入 UI 的映射（2026-12-13 已实施）

用户批准后实施。native 的 TLS 分类逻辑未改，`23/42/13/43/22` 产品能力计数不变；错误码条目由 99 增至 105，这是错误清单长度，不是能力计数。

### 6.1 为什么 6 个码全部新增

`client_certificate_expired` 表示 mTLS 客户端证书过期，和服务器证书链、主机名或握手初始化不是同一故障，复用会误导排查；`tls_handshake_failed` 也不能吞掉其余五类，否则失去 native 已有的细分价值。因此 6 个码各自新增，native 原码继续作为 `code`/诊断依据。

| native 码 | ArkTS/资源 key | base / en_US | zh_CN | retriable |
| --- | --- | --- | --- | --- |
| `tls_init_failed` | `native_error_tls_init_failed` | TLS initialization failed | TLS 初始化失败 | false |
| `tls_certificate_expired` | `native_error_tls_certificate_expired` | Server certificate expired or not yet valid | 服务器证书已过期或尚未生效 | false |
| `tls_hostname_mismatch` | `native_error_tls_hostname_mismatch` | Server certificate does not match hostname | 服务器证书与主机名不匹配 | false |
| `tls_untrusted_chain` | `native_error_tls_untrusted_chain` | Server certificate chain not trusted | 服务器证书链不受信任 | false |
| `tls_certificate_invalid` | `native_error_tls_certificate_invalid` | Server certificate invalid | 服务器证书无效 | false |
| `tls_handshake_failed` | `native_error_tls_handshake_failed` | TLS handshake failed | TLS 握手失败 | true（可能为临时网络/对端故障） |

文案沿用现有 `native_error_*` 的简短句式，不写长句指引；排查建议留在本节与错误提示之外。文案不得建议关闭 TLS 校验或全局信任所有证书。

### 6.2 实施记录

1. `contracts/baseline/ui-errors.json`：6 条按字母序插在 `stale_handle` 与 `tool_input_limit` 之间；`python tool/contract_extract.py` 重新生成 `contracts/errors.json`（105 条）与来源哈希，未手改计数。
2. `ohos/entry/src/main/ets/nativeui/NativeUiErrors.ets`：6 个 `case`；未知码仍回退原文，`code:detail` 前缀匹配保留。
3. `resources/{base,en_US,zh_CN}/element/string.json`：各新增 6 个 `native_error_tls_*`，三语齐全。
4. 测试：`test/ohos_native_ui_labels_test.cjs` 新增 `TLS failures keep six distinct messages and the retriable flag`，断言契约存在、只有 `tls_handshake_failed` 可重试、六条文案互不相同、`code:detail` 前缀命中、未知码回退原文；原有的"每个契约码都有本地化文案"与"每个 key 在三种语言都存在"两条用例自动覆盖新增码。
5. 变异：删除 `tls_untrusted_chain` 的 case → 两条用例失败并点名该码 → 恢复后 12/12 通过。
6. 回退：移除 6 个 case、6×3 资源键与 6 条契约条目并重新生成契约；不涉及持久化数据迁移。

### 6.3 未覆盖

设备上未制造真实的证书过期、主机名不匹配、不受信链与握手失败场景，真机只验证过既有错误提示路径。真实 TLS 场景的设备证据按验收矩阵单独记录，不用组件测试代替。

## 7. HAR 脱敏边界判定（2026-12-14，仅结论，未改行为）

代码依据：`native-backend/src/export/redaction.cpp`、`native-backend/src/export/exporter.cpp`。

| 数据 | 当前行为 |
| --- | --- |
| `Authorization`、`Cookie`、`Set-Cookie`、`Proxy-Authorization`、`X-Api-Key` | 头名**大小写不敏感精确匹配**后，值替换为 `***`（配置默认替换符） |
| 其他请求/响应头（含自定义 `X-Aq-Secret`、`X-Auth-Token`） | **不脱敏**，按原值写入 HAR |
| URL userinfo（`https://user:pass@host/...`） | 保留 scheme/host，把 `://` 后到 `@` 的整段用户信息替换为 `***`；已有主机用例覆盖 |
| PostData 文本 | 按 `RedactText` 的既有规则处理；不是按 JSON 字段名递归脱敏 |

结论：

1. 这是**固定名单**策略，不是“所有可能敏感的头”策略。R7 P5 真机样本中 `X-Aq-Secret` 明文导出属于当前既定边界，不是回归；但 UI 与导出说明应让用户知道“不在名单内的头会原样导出”。
2. **推荐保持默认名单不变**。前缀/子串匹配会把 `X-Api-Key-Id`、`X-Auth-Request-*` 等不一定是秘密的头一并遮蔽，且改变既有 HAR 字节与用户预期；自定义名单会新增持久化配置项与迁移面，属于导出契约变更，需单独批准。
3. 若后续要增强，建议方案是“**可配置额外敏感头 + 默认名单不变 + 导出前预览命中数量**”，而不是默认改成子串匹配；配置需落入既有 `nativeMcp`/导出设置的持久化体系，并补迁移与三语文案。本轮不实施。
4. 该结论不改变 `redactContent`（MCP 正文保护）语义，也不改变“导出成功不代表已检查文件内容”的验收要求。

## 8. 验证

- `native-backend/tests/test_http_client.cpp`：地址分类表（含 IPv4 映射/compatible/6to4/Teredo）、严格档拒 loopback、元数据双栈拒绝、总时长、重定向默认不跟随、显式 opt-in 跟随且跨源剥离凭据、跳数上限、公网档即使置位也不跟随、WebSocket 私网解析在连接前拒绝、不受信 CA 映射为 `tls_untrusted_chain`、Content-Length/chunked/直到连接关闭三种正文边界与上限、URL/method/header CRLF 注入拒绝且不发起连接、活动读取等待中的取消。
- `native-backend/tests/test_script.cpp`：取消谓词传入 fetch handler、阻塞 handler 在取消后返回、C++ 异常不穿过 QuickJS 的 C 调用边界。
- `native-backend/tests/test_mcp_tools.cpp`：`send_request` 对 loopback 返回 `blocked_address`，`replay_flow` 仍可访问本地源站；`remote_url` 拒绝 userinfo/非 http(s)，接受无凭据 https。
- 变异验证：把 `ClassifyOutboundAddress` 改成恒放行，上述用例 20+ 条断言失败；去掉总时长检查，`deadline is not stretched by per-recv timeouts` 失败；把重定向 `cross_origin` 恒为 false，`cross-origin redirect strips Authorization/Cookie` 失败（已恢复）。
