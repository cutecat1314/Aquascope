# 网络链路分析：一次请求在 Aquascope 内的完整路径（2026-12-21）

本轮只做只读取证，不改代码。目标是回答两件事：一次请求在 App 内到底经过哪些段、每段耗时与失败归因现在能看到多少、看不到多少。

## 一、端到端链路

```
App（被代理应用）
  │  ① DNS 查询（发往 VpnConfig.dnsAddresses = 223.5.5.5）
  ▼
TUN 设备（172.19.0.1/24，MTU 1400，gvisor 栈，auto-route=false）
  │  ② ArkTS 侧已装默认路由 + dns-hijack any:53
  ▼
mihomo 内核（DNS fake-ip 198.18.0.1/16，listen 127.0.0.1:1053）
  │  ③ 规则匹配（优先级见下）
  ├── 未命中 MITM 规则 ──► 出站代理/DIRECT ──► 源站（不解密，仅在 /connections 留一行）
  └── 命中 MITM 规则 ──► HTTP 代理 127.0.0.1:8899（Go）
        │  ④ CONNECT host:443
        ▼
      Go MITM（mihomo/mitm）
        │  ⑤ 允许名单判定（allowfile.go，500ms 轮询 allow.txt）
        ├── 未列出 ──► tunnel()：直连目标 443，双向 io.Copy，Tunneled=true，不解密
        └── 已列出 ──► tls.Server(临时签发证书) ──► 解密
              │  ⑥ 请求体捕获 + 请求 hooks（block/map/rewrite）
              ▼
            源站（transport：TLS1.2+，RootCAs=系统根+upstreamCaPaths，可选 upstream 链）
              │  ⑦ 响应体捕获 + 响应 hooks
              ▼
            写回客户端 ──► 记录落盘（records + capture/*.json + body 文件）
```

### 规则优先级（实际生效顺序）

1. `MITM` 解密规则 —— `MitmRoutes.ets:300` 把 `- {name: MITM, type: http, server: 127.0.0.1, port: 8899}` 与逐主机规则 `splice(rulesAt + 1, 0, ...)` 插在 `rules:` **最前面**。
2. 模块规则 —— `ModuleRules.ets:383-389` 插在 rules 块末尾，但遇到 catch-all（`MATCH`/`FINAL`）时插在该行**之前**。
3. 模板自带规则（`config.min.yaml` 只有 `MATCH,DIRECT`）。

所以 `MITM > 模块规则 > 模板规则 > MATCH`。

### 启动顺序（决定「为什么有时抓不到」）

`MihomoVpnAbility.startSession()`（L204-312）严格按此顺序：

1. `ensureMitmProxy()` —— **先起 Go 代理**（`MitmApi.ets:425 startProxyWithAllowList`），失败则返回空 hosts，后面一条规则都不注入。
2. 读内核模板 → `applyMitmRoutes()` 注入代理与规则 → `syncModuleRulesAtStart()` 合并模块规则。
3. `createVpnConnection().create(tunConfig)` 拿 TUN fd。
4. `controller.start(template, tunFd)` —— 内核 init/secret/render/start/verify 五段。

含义：代理没起来时链路完全不断（只是没有 MITM 段），不会出现「规则指向不存在的监听」。反过来，**代理起来后若允许名单文件写入失败**，`startProxyWithAllowList` 会退回内联列表（`MitmApi.ets:429-436`），此时页面改名单必须重启代理才生效。

## 二、分段计时的真实口径

`mihomo/mitm/timing.go` 的 `stageClock` 是唯一的分段数据源（内核侧无任何逐请求计时导出，见第三节）。`snapshot()` 的算法：

| 字段 | 计算 | 起点问题 |
| --- | --- | --- |
| `dnsMs` | `start → dnsDone` | 起点是交换开始，**包含读请求体与请求 hooks 的时间**；连接复用或无需解析时为 0 |
| `connectMs` | `start → connectDone` | **累计值**，已含 DNS |
| `tlsMs` | `start → tlsDone` | **累计值**，已含 DNS + TCP；TLS1.3 0-RTT/复用连接为 0 |
| `uploadMs` | `ready → wroteReq`，`ready` 取 `tlsDone > connectDone > start` | 不含内核排队与规则匹配 |
| `waitMs` | `wroteReq → firstByte` | 纯源站首字节等待，口径最干净 |
| `downloadMs` | `firstByte → start+total` | 终点是整条交换结束，**混入写回客户端的时间** |
| `hooksMs` | 两阶段脚本耗时累加 | **未从任何段扣除**，与 upload/wait/download 重叠 |
| `totalMs` | 记录实际耗时 | — |

只有 `dnsMs` 被夹到 `totalMs` 以内（`timing_test.go:TestStageClockClampsToTheRecordedTotal`）。

由此产生三个可观测的口径偏差：

- **逐段相加会超总时长**。UI 的 `timingSegments()`（`MitmRecords.ets:287`）按 DNS→连接→TLS→上传→等待→下载→脚本 顺序展示并跳过 0 值段，但连接/TLS 是累计值，人工相加会重复计算 DNS 与 TCP。
- **脚本段与网络段重叠**。`hooksMs` 是独立计时，upload/wait/download 没有扣除它，慢脚本会同时抬高两处数字。
- **下载段包含回写**。`downloadMs` 的终点是 `start+total`，客户端慢读也会被算进「下载慢」。

## 三、覆盖范围与盲区

已覆盖（能拿到逐请求分段）：MITM 解密后的每一次 HTTP 交换，含请求/响应 hooks、合成响应、失败交换（`p.fail()` 先 `finish()` 再回 502，所以失败也有分段）。

未覆盖（完全不可见）：

1. **内核段**。`mihomo/core/mihomo-bridge/main.go` 只导出 `init/start/stop/is_running/set_log_level/script_*`，没有任何逐请求计时或追踪接口。TUN 收包、规则匹配、出站连接、fake-ip 映射的耗时只能靠「客户端看到的总时长 − MITM totalMs」倒推。
2. **非 MITM 流量**。未进允许名单的请求只有内核 `/connections` 的一行快照（`ConnectionsModel.ets`，`MAX_ROWS=200`，15s 采样，历史 500 条），没有分段、没有 body、失败只表现为「连接消失」。
3. **盲隧道内部**。`proxy.go:349 tunnel()` 直连目标 443（**不走上游**），双向 `io.Copy` 只统计字节数；握手是否成功、TLS 版本、证书错误全部丢失，`Stage` 只在 dial 失败时写 `dial`。
4. **客户端 TLS 失败**。`proxy.go:329-337` 直接 `rec.add` 一条 `Stage: stageClientTLS` 记录，`DurationMs` 手动取 `time.Since(startedAt)`，但**没有 `clock`、不产生 `timing` 分段**（不经 `stampDuration`），UI 只能显示「客户端拒绝代理证书」而说不出握手耗时。
5. **DNS 真实耗时**。内核 fake-ip 模式下客户端 DNS 在 TUN 内被劫持到内核 `127.0.0.1:1053`，MITM 侧看到的 `dnsMs` 是 Go dialer 自己的解析（App 进程按 `VpnAppFilter` 排除自身出 TUN，所以解析走系统 DNS），与客户端感知的 DNS 不是同一个东西。
6. **连接复用命中率**。`reused` 只记录 Go transport 是否复用，无法区分「内核复用了到 MITM 的连接」还是「MITM 复用了到源站的连接」。

## 四、失败归因链路

失败归因只有一处分类点：`upstream.go:164 originErrorClass()`，顺序固定：

1. `*tls.CertificateVerificationError` → `tls`
2. `*net.OpError{Op=="dial"|"proxyconnect"}` → `dial`
3. 文本含 `proxyconnect` 或前缀 `socks connect` → `dial`
4. 有上游且文本命中 400–511 状态短语 → `rejected`
5. `context.DeadlineExceeded` → `timeout`
6. 兜底 → `origin`（描述文本前缀 `upstream`）

`stageForOriginClass()` 再映射成 11 个 stage 之一，`MitmRecords.ets:238 stageLabel()` 翻成中文，`stageSummary()` 拼成「失败于：<中文>（<stage>）」。

已知归因弱点：

- **超时先于拒绝**。分类顺序里 `rejected` 在 `timeout` 之前，但上游返回 5xx 时 Go 通常先拿到响应头，不会进 error 分支；真正容易误判的是「上游 CONNECT 超时」，它同时满足 `proxyconnect` 与 `DeadlineExceeded`，会归成 `dial` 而非 `timeout`。
- **`stageOrigin` 语义过宽**。明文 HTTP 腿的 `req.Write` 失败、`http.ReadResponse` 失败都归 `origin`，无法区分「写请求失败」与「读响应失败」。
- **客户端断连吞掉原因**。`serve.go:262-271` 先判 `req.Context().Err() != nil` → `stageClient`，于是「客户端取消」会覆盖真实的源站错误，即使源站其实已经失败。
- **无重试**。整条链路没有任何自动重试；`stageTimeout`/`stageRejected` 之后直接 502，客户端看到的是代理生成的错误页而不是源站响应。

## 五、关键参数（排障时先看这些）

| 项 | 值 | 位置 |
| --- | --- | --- |
| MITM 监听 | `127.0.0.1:8899` | `MitmApi.ets:96`、`proxy.go:93` |
| 允许名单文件 | `filesDir/mihomo/mitm/allow.txt`，**500ms** 轮询 | `MitmApi.ets:104`、`allowfile.go:29` |
| 记录上限 / body 上限 | 200 条 / 1 MiB | `MitmApi.ets:100-101` |
| body 保留条数 | `BodyKeep` 默认 100（超过即 `cleanBodies`） | `proxy.go:111-112`、`serve.go:346` |
| 源站拨号 / 首字节 / 空闲 | 15s / 60s / 60s | `serve.go:38-40` |
| CONNECT 读超时 | 120s（TLS 握手成功后清零） | `proxy.go:274` |
| TUN | `172.19.0.1/24`、MTU 1400、DNS 223.5.5.5 | `MihomoVpnAbility.ets:55-58` |
| 内核 DNS | fake-ip `198.18.0.1/16`，`listen 127.0.0.1:1053`，`dns-hijack any:53` | `config.min.yaml:57-68` |
| 连接快照 | 15s 采样、200 行、历史 500 条 | `ConnectionLibrary.ets:20-22`、`ConnectionsModel.ets:74` |

## 六、结论与建议（按收益排序）

1. **把 `connectMs`/`tlsMs` 改成段内增量**，并新增 `queueMs = start → ready`。这是纯 Go 侧改动，一次改完 UI 的「逐段相加」才成立；同时把 `hooksMs` 从 upload/wait/download 里扣除或明确标注为重叠。
2. **给 `client-tls` 补 timing 分段**。现在这类记录有 `DurationMs` 但没有 `timing`，是唯一「有记录无分段」的路径；用 `stageClock` 包住 CONNECT 读取与 TLS 握手即可。
3. **盲隧道记录补充结果字段**（握手成功/失败、TLS 版本、失败原因）。`tunnel()` 目前只统计字节，而它恰恰是「为什么这个域名没解密」的答案所在。
4. **区分客户端断连与源站失败**。`serve.go` 先判 `req.Context()` 导致真实原因被覆盖，建议先取 `err` 分类、仅当 `err == nil` 才归 `stageClient`。
5. **内核侧至少要暴露规则命中与出站耗时**。当前只能倒推，一旦出现「慢在内核」就无据可查；最小改动是在 bridge 里加一个「最近 N 条连接的分段」查询接口，而不是改内核计时。
6. **文档层面**：`docs/ohos-native-vpn-chain.md` 与 `docs/ohos-capture-chain-test.md` 是旧栈时期产物，命令与路径已过期，应以本文为准。

## 七、本轮未做的验证

- 未在真机跑链路压测（设备 `5MT0226331013880` 未接入，`hdc list targets` 为 `[Empty]`）。
- 未验证 upstream 链（HTTP CONNECT / SOCKS5）的实际分段表现，仅按代码路径推断。
- 未测 `upstreamCaPaths` 与系统根证书同时存在时的握手耗时差异。
