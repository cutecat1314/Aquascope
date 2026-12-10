# 宿主隧道链路验证与构建门禁恢复

日期：2026-12-07。本轮只在工作区内就地增量推进：未重置仓库、未重建工程、未改动设备侧状态，未执行任何设备、VPN 或安装操作。

## 本轮子目标

1. 恢复可复现的主机与打包门禁。本轮开始时工作区没有任何 `build/` 产物，`tool/audit_coverage.py` 报 `blocking=1`（`production_regression_evidence_missing`），P6 结论无法复现。
2. 为 P7 尚未验收的“浏览器 → VPN → 原生代理 → 抓包正文一致性”补齐宿主端生产集成证据，作为实机复验的前置条件。
3. 修复阻碍上述门禁可复现的真实缺陷，不以改计数、覆盖样本或跳过用例的方式关闭缺口。

## 现状与发现

| 发现 | 影响 |
| --- | --- |
| `build/` 为空，`build/native-host/regression.xml` 缺失 | 审计 `blocking=1`，`ci_native.ps1` 的生产集成证据不成立 |
| `ohos/local.properties`、`ohos/build-profile.json5` 缺失 | hvigor 报 “Cannot find project build file build-profile.json5”，HAP 无法打包。两者都在 `.gitignore` 中（属本机文件），仓库提供 `ohos/build-profile.example.json5` 供引导 |
| `tool/build_openssl_ohos.ps1` 在 Windows PowerShell 5.1 下三处失败 | OHOS OpenSSL 无法交叉编译，HAP 的 `aquascope_core.so` 缺少 TLS 依赖，包无法产出 |

### build_openssl_ohos.ps1 的三处缺陷与修复

1. **`curl` 被解析成 `Invoke-WebRequest` 别名**：Windows PowerShell 5.1 把 `curl` 映射为别名，`-L --max-time` 被当作非法参数。改为显式解析 `curl.exe`，缺失时回退 `Invoke-WebRequest -UseBasicParsing`。
2. **`--prefix="$prefix` 被拆成两个参数**：5.1 的解析器把 `--prefix=` 与路径分成两个 argv，Configure 收到空前缀并报 “Directory given with --prefix MUST be absolute”。改为先把 `--prefix=<dir>` 拼进变量再传参，pwsh 与 5.1 都得到单一参数。
3. **前缀本身是相对路径**：`$WorkDir` 默认 `build/openssl-src`，`Join-Path` 后仍为相对路径，Configure 的绝对路径校验必然失败。现在把工作目录锚定到仓库根目录。

三处修复都不改变 pwsh 下的既有行为，也不涉及任何签名或密钥材料。

## 新增宿主端到端链路验证

P7 的“浏览器完整路径与正文一致性”原本只有实机一项证据。本轮新增宿主端生产集成链路，覆盖设备上的同一条调用链：

`ArkTS VpnTunnel.ets`（真实实现，由 SDK 的 TypeScript 编译器编译）→ TCP 回环 `CONNECT` → `runtime::NativeBackend` 生产后端（与设备 N-API 同一实现）→ 真实源站 → 生产抓包索引 / 正文服务。

- 新增 `native-backend/tools/proxy_host.cpp`：启动生产后端并把生产方法派发（`getSnapshot`、`getDetail`、`getBody` 等 23 个 UI 方法中的真实入口）暴露为 stdin/stdout 协议，仅在 `BUILD_TESTING` 下构建，不进入 HAP，也不属于 `production_sources.cmake`。
- 新增 `test/ohos_native_vpn_chain_test.cjs`：用真实 `VpnTunnel.ets` 驱动该后端，四个用例逐字节比对客户端收到的正文、生产抓包索引与正文服务返回值。
  1. HTTP：客户端收到的正文、生产索引中的 URL（含自定义端口）、`getBody` 文本、`getDetail` 响应头一致。
  2. 请求侧：POST 正文逐字节落在请求侧正文存储，`Host`、`Content-Length` 与实际一致。
  3. 二进制：包含 `0x00`/`0xff` 的载荷在线路上与正文存储中逐字节一致（`auto` 模式自动转 hex，比对整段 hex 渲染）。
  4. HTTPS：客户端经 CONNECT 隧道完成 TLS 握手并信任代理证书，明文正文与抓包正文一致。
- 门禁接入：`tool/ci_native.ps1` 的 node 阶段加入该文件；`test/README.md` 记录用法与前置条件。

## 验证结果

| 检查 | 主机 | SDK 编译 | 设备 |
| --- | --- | --- | --- |
| 契约与存储一致性（`contract_extract --check`、`storage_inventory --check`） | 通过 | 不适用 | 不适用 |
| C++ 主机构建与 CTest | 通过 63/63 | 不适用 | 不适用 |
| ArkTS/Node 门禁（含新增 4 项链路用例） | 通过 62/62 | 不适用 | 不适用 |
| 固定兼容样例 | 通过 26/26 | 不适用 | 不适用 |
| ArkTS 入口检查（无 Flutter 引用） | 通过 | 通过 | 不适用 |
| Debug HAP 打包与原生库合同检查 | 通过 8/8 | 通过 | 未验证 |
| Release HAP 打包与原生库合同检查 | 通过 8/8 | 通过 | 未验证 |
| 功能门禁审计 | `blocking=0`、`contract_mismatch=0`、`integration_errors=0` | 不适用 | 不适用 |
| 宿主 ArkTS 隧道 → 生产后端链路 | 通过 4/4 | 不适用 | 未验证 |
| 设备浏览器完整路径、升级回退、后台与性能矩阵 | 不适用 | 不适用 | 未验证（需独立授权） |

审计仍保留 11 项“未验证”条目，全部是设备项，没有被本轮结论覆盖。

## 产物

| 产物 | SHA-256 |
| --- | --- |
| `build/native-delivery/Debug/entry-default-unsigned.hap` | `A35E588E35D3F488C4149F2506A17694B9F780A29C705DCE38E692402CCA86E5` |
| `build/native-delivery/Release/entry-default-unsigned.hap` | `D86F8C97BDCC531B34D9744FA400E08A89241944B2DA679F8E1DE83BDF469569` |

两个包都是 **未签名** 包：本机工作区没有 `.sign/**` 与真实签名配置，本轮按 `ohos/build-profile.example.json5` 生成了不含签名材料的 `ohos/build-profile.json5`，hvigor 报 “No signingConfig found for product default”。包内容检查通过（仅原生库，无 flutter_assets）。安装与升级验证仍需使用用户自有的签名包。

## 变更文件

- `tool/build_openssl_ohos.ps1`：curl 解析、`--prefix` 传参、工作目录绝对化三处修复。
- `ohos/local.properties`、`ohos/build-profile.json5`：本机引导文件（均在 `.gitignore` 中），不含签名材料。
- `native-backend/tools/proxy_host.cpp`、`native-backend/CMakeLists.txt`：生产后端宿主进程与构建目标（仅 `BUILD_TESTING`）。
- `test/ohos_native_vpn_chain_test.cjs`、`test/README.md`：端到端链路用例与说明。
- `tool/ci_native.ps1`：把新用例纳入门禁。
- 原始工作区 `.codeartsdoer/specs/ohos_native_backend/tasks.md`、`requirements-trace.md`：曾登记 `P7-CHAIN-01`。这两个文件是被 Git 忽略的本机证据，不随仓库分发；可跟踪的验证入口见[门禁与审计证据索引](ohos-tracked-verification-evidence.md)。

## 复现命令

```powershell
$env:DEVECO_SDK_HOME = 'D:\Appdata\DevEco Studio\sdk'
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Debug
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Release
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
python tool/contract_extract.py --check
python tool/storage_inventory.py --check
node --test test/ohos_native_vpn_chain_test.cjs
```

本机没有 `pwsh`，上述命令改用 Windows PowerShell 5.1（`powershell -NoProfile -ExecutionPolicy Bypass -File ...`）执行；本轮修复后两者都可运行。CI 日志：`build_ci.log`。

## 2026-12-07 补充：门禁红灯修复（h2c 隧道 / 断言 / 样本检查）

本轮复测发现上一轮记录的“62/62 通过”已不可复现：`node --test test/ohos_native_vpn_chain_test.cjs` 实际为 5 通过、2 失败，`ctest` 的 `FIXTURE.compat` 也会失败。本轮只做主机侧修复，未执行任何设备、VPN 或安装操作。

### 1. h2c prior knowledge 经明文 CONNECT 被当作 HTTP/1.1

| 项 | 内容 |
| --- | --- |
| 现象 | 客户端 `ERR_HTTP2_ERROR: Protocol error`，h2c 隧道完全不可用 |
| 根因 | `VpnTunnel.ets` 对非 TLS 载荷只标记 `X-Aquascope-Transport: http`；`ProtocolSession::Handle` 的 CONNECT 分支直接进入 `Http()`，把前言 `PRI * HTTP/2.0` 解析成请求行并改写上游，h2 客户端收到 HTTP/1.1 应答 |
| 修复 | 明文 CONNECT 分支先读首部；命中 h2c 前言则回填首部与 `SM\r\n\r\n` 后走原样 `Tunnel()`。上游目前只有 HTTP/1.1 客户端，代理不能伪造 h2c 终止，因此按字节中继是唯一保真做法 |
| 回归 | `native-backend/tests/test_production_protocol.cpp` 新增 CONNECT + 前言 + SETTINGS 原样透传断言；把修复临时退回旧行为后该断言确实失败（变异验证），恢复后通过 |

**已知边界**：h2c 明文流量在抓包索引中表现为一条 `CONNECT tcp://host:port` 记录，不产生逐流记录与正文解码。TLS 上的 HTTP/2 仍走完整解密、解析与逐字节抓包，这是浏览器实际使用的路径。该边界已在此登记，不属于静默降级。

### 2. 两条用例的断言本身写错

- SSE：源站写 `鸿蒙事件`，断言却写成乱码 `鸿蒙浜嬩欢`。改为共享常量 `SSE_EVENT`，源站与断言共用同一字面量。
- HTTP/2：驱动把正文编码为 base64 返回，断言直接在 base64 串里找明文 `ohos-chain:`。改为先解码再断言。

### 3. `generate.py --check` 会破坏工作区

- 现象：检查失败后 `test/fixtures/ohos_native_compat` 只剩部分文件；本机批量删除保护（阈值 50）会中断脚本的“先全删再重建”。
- 修复：`--check` 改为在临时目录生成后与工作区比对，不再删除或改写已提交样本；`generate`（无参数）仍原地重建。规则生成器 `generate_rulesets` 的输入/输出根目录改为跟随调用方。
- 附带约束：CTest 固定使用 Python 3.12（`CMakeLists.txt` 中的解释器路径）。`gzip.compress` 的输出随 zlib 版本变化，用其他解释器执行 `generate.py` 会改写 `raw.gzip.bin` 并让检查失败。样本必须用 3.12 生成。

### 本轮验证结果

| 检查 | 主机 | SDK 编译 | 设备 |
| --- | --- | --- | --- |
| `PRODUCTION.protocol`（含新增 h2c 回归） | 通过 | 不适用 | 不适用 |
| CTest 全量 | 通过 63/63 | 不适用 | 不适用 |
| ArkTS/Node 门禁（5 个文件） | 通过 65/65 | 不适用 | 不适用 |
| `ohos_native_vpn_chain_test.cjs` | 通过 7/7（修复前 5/7） | 不适用 | 不适用 |
| `generate.py --check`（Python 3.12） | reproducible（78 个样本文件） | 不适用 | 不适用 |
| Debug / Release HAP 打包与包检查 | 通过 8/8、8/8 | 通过 | 未验证 |
| 功能门禁审计 | `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11` | 不适用 | 未验证（需独立授权） |

日志：`build_ci3.log`（`ci_native.ps1` 退出码 0）。修复前失败日志：`build_ci.log`（上一轮）、本轮首次 `build_ci2.log`。

本轮产物（未签名，仅证明编译与包结构）：

| 产物 | SHA-256 |
| --- | --- |
| `build/native-delivery/Debug/entry-default-unsigned.hap` | `17acc953c360ca1685b955a59aee5d8bfa92629e0bd6fa3f5674b3909b897bf7` |
| `build/native-delivery/Release/entry-default-unsigned.hap` | `ebc8f672edf697c551db4cd92758085b2dd6d28f35f027a653bc21ed6bb9e26c` |

### 变更文件

- `native-backend/src/runtime/protocol.cpp`：h2c 前言常量与明文 CONNECT 分支的前言嗅探。
- `native-backend/tests/test_production_protocol.cpp`：h2c 经 CONNECT 的字节透传回归。
- `test/ohos_native_vpn_chain_test.cjs`：SSE 常量、H2 断言解码。
- `test/fixtures/ohos_native_compat/generate.py`：`--check` 改为临时目录生成，不再破坏工作区。

## 2026-12-07 补充二：浏览器主路径（HTTPS + ALPN h2）的两个真实缺陷

上一轮的链路用例只覆盖 HTTPS/1.1 与明文 h2c，浏览器实际使用的「HTTPS 上协商 h2」没有任何宿主证据。本轮补上该用例后立刻暴露两个生产缺陷，均已按根因修复。

### 1. HPACK 带索引名的字面量把静态表默认值粘在值前面

| 项 | 内容 |
| --- | --- |
| 现象 | 每个 h2 请求到源站变成 `//path`（`:path` 多一个 `/`）；`accept-encoding` 一类头会变成 `gzip, deflategzip, deflate` |
| 根因 | `HpackDecoder::DecodeString` 对「复用索引名」的字面量先 `Lookup` 出整条静态/动态表项，再解码值。非 Huffman 分支用 `*out = substr(...)` 是覆盖，Huffman 分支走 `HuffmanDecode` 是**追加**，于是 `:path` 的静态默认值 `/` 留在了前面。Node 与所有浏览器默认对头值做 Huffman 编码，因此真实流量必中 |
| 修复 | `DecodeString` 入口 `out->clear()`，让「值」始终替换表项默认值 |
| 回归 | `test_http2.cpp`：①编码器产出 `:path` `/zz?index=0` 与 `accept-encoding` `gzip, deflate` 的 Huffman 字面量，解码必须完全相等；②直接喂 Node 客户端真实抓到的 HPACK 字节 `82 04 89 63dfbff0d5485f3003`，断言 `:path` 为 `/zz?index=0`。临时退回修复后两条断言均失败（变异验证） |

### 2. 客户端 h2 版本号泄漏到上游 HTTP/1.1 请求行

| 项 | 内容 |
| --- | --- |
| 现象 | 源站返回 400（Node：`Parse Error: Expected dot`），h2 页面全部打不开 |
| 根因 | `FromH2Request` 把 `version` 设为 `HTTP/2`；`Exchange` 改写上游请求时只重置了 method/target/headers，请求行被序列化成 `GET /x HTTP/2` |
| 修复 | `Exchange` 写上游前置 `request.version = "HTTP/1.1"`；同类风险一并处理 `http1::transaction.cpp` 的 `outgoing.version`（该路径会把调用方版本原样序列化） |
| 回归 | `test_production_protocol.cpp` 的 h2 多路复用段新增上游请求行记录，断言 `GET /large HTTP/1.1`、`GET /small HTTP/1.1` 存在且 `GET /large HTTP/2` 不存在。退回修复后两条断言失败（变异验证） |

### 3. 顺带修正的两处一致性问题

- `ProtocolSession::H2` 原先硬编码 `scheme="https"`，直连明文 h2（无 CONNECT）时抓包 URL 会记成 `https://`。改为由调用方传入 scheme（明文前言 `http`、TLS 分支 `https`）。
- 新增用例的源站是 `allowHTTP1` 的 h2 服务器：代理上游只讲 HTTP/1.1，源站必须同时注册 `request` 处理器，否则请求无人应答（这是用例自身缺陷，已按双面应答修正）。

### 新增端到端用例

`HTTPS with ALPN h2 is decrypted and captured per stream`：客户端在 TLS 握手中协商 `h2`，经隧道发起两条并发流；断言每条流的正文与源站字节完全一致、抓包索引里是**两条独立记录**（不是一条 CONNECT）、`getBody` 返回的正文与线路一致。

### 本轮验证结果

| 检查 | 主机 | SDK 编译 | 设备 |
| --- | --- | --- | --- |
| `HTTP2.core`（含两条 HPACK 回归） | 通过 | 不适用 | 不适用 |
| `PRODUCTION.protocol`（含上游请求行回归） | 通过 | 不适用 | 不适用 |
| CTest 全量 | 通过 63/63 | 不适用 | 不适用 |
| ArkTS/Node 门禁（5 个文件） | 通过 66/66 | 不适用 | 不适用 |
| `ohos_native_vpn_chain_test.cjs` | 通过 8/8（本轮新增 1 项） | 不适用 | 不适用 |
| Debug / Release HAP 打包与包检查 | 通过 8/8、8/8 | 通过 | 未验证 |
| 功能门禁审计 | `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11` | 不适用 | 未验证（需独立授权） |

日志：`build_ci4.log`（`ci_native.ps1` 退出码 0）。本轮产物（未签名）：

| 产物 | SHA-256 |
| --- | --- |
| `build/native-delivery/Debug/entry-default-unsigned.hap` | `8f473caf7424677ff8c8d5b40581a86a642758fc1755bc7c66ebe84fa60edfd8` |
| `build/native-delivery/Release/entry-default-unsigned.hap` | `0ae80efed57af638418b13dcaf6d4ab909ed6e45999e7c842a1f5d372d4338cd` |

### 变更文件

- `native-backend/src/http2/hpack.cpp`：`DecodeString` 先清空输出。
- `native-backend/src/runtime/protocol.cpp`：上游请求行固定 HTTP/1.1；`H2` 增加 scheme 参数。
- `native-backend/src/runtime/protocol.h`：`H2` 签名。
- `native-backend/src/http1/transaction.cpp`：上游请求行版本固定 HTTP/1.1。
- `native-backend/tests/test_http2.cpp`、`native-backend/tests/test_production_protocol.cpp`：四条回归断言与上游请求行记录。
- `test/support/ohos_capture_driver.cjs`：ALPN 支持、TLS h2 连接、可指定 path/源站。
- `test/ohos_native_vpn_chain_test.cjs`：新增 ALPN h2 用例。

## 剩余风险与下一步前置条件

1. **设备侧仍未验证**：修复后最终包的浏览器完整路径、H2/WebSocket/SSE/MQTT/mTLS 完整矩阵、系统保存/取消与分享、升级回退、长时间后台与性能，全部仍为“未验证”，需要独立授权后执行。
2. **未签名包不能安装**：本机缺少 `.sign/**`，产出只能证明编译与包结构正确；实机安装需用户自有签名配置重新打包。
3. **宿主链路不等价于 TUN**：新用例覆盖 ArkTS 隧道到生产后端的字节保真，但系统 VPN 授权、TUN 文件描述符、路由与系统证书信任仍只能在设备上判定。
4. **工作目录为 gitignore 的本机文件**：`ohos/build-profile.json5` 由本轮按示例生成，若用户本机已有同名文件会与之冲突，需以用户文件为准重新打包。
5. **上游只讲 HTTP/1.1**：客户端 h2 在代理处终止后，源站腿固定使用 HTTP/1.1（ALPN 只提供 `http/1.1`）。只接受 h2 的源站（`h2`-only，公网极少）会失败；若要支持需新增 h2 上游客户端，属独立特性，不在本轮范围。
6. **h2c 明文仍是透明中继**：经 CONNECT 的明文 h2 只有一条 `CONNECT tcp://host:port` 记录，无逐流抓包。TLS 上的 h2 已在本轮补齐逐流解密、抓包与正文一致性证据。
