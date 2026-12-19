# P0 接口偏差记录：实际内核 v1.19.35 ↔ 完整方案第 6 篇

生成时间：2026-12-16。范围：只覆盖本仓库实际编译进 `libmihomo.so` 的那一份内核源码（`mihomo/.tools/src/mihomo`，版本 v1.19.35），以及主机实测过的 REST 行为。

## 0. 取证方法（可复核）

| 取证 | 命令 / 位置 | 结论 |
|---|---|---|
| 内核版本 | 主机 `GET /version`（`build/logs/host-rest-check.log`） | `{"version":"v1.19.35","meta":true}` |
| 路由清单 | `powershell -File tools/list_routes.ps1`（读 `hub/route/*.go` 的 `r.Get/Post/Put/Patch/Delete`） | 输出 `ROUTE_COUNT 55`（含 11 行 header 判断噪声，真实注册约 44 条） |
| 路由挂载 | `hub/route/server.go:105-160` | `/configs` `/proxies` `/group` `/rules` `/connections` `/providers/proxies` `/providers/rules` `/cache` `/dns` `/storage` `/restart` `/upgrade`，以及根路由 `/` `/logs` `/traffic` `/memory` `/version` `/ui`；`/debug` 仅 debug 挂载 |
| **路由是否真的挂载（实测）** | `powershell -File tools/probe_routes.ps1` → `ROUTE_PROBE_OK cases=13`，报告 `build/route-probe/route-probe.json` | 用 `GET` 打只注册了 POST/PUT/PATCH 的路径：405 = 已挂载、404 = 未挂载。结果见 §1.1 |
| 主机实测 | `/version` `/configs` `/proxies` 各 200、无 secret 401 | 方案第 6 篇列出的这三条与实现一致 |

> 判据说明：本文件只把"读过源码行"或"主机实跑过"的写成结论；没读的 handler 语义写进第 5 节未验证项。

## 1. 结论

方案第 6 篇的路径与方法**大体正确**（44 条真实注册里，方案列出的 30 余条路径全部存在，写法无误，包括官方修正过的 `/configs/geo` 与 `GET /group/{name}/delay`）。真正的偏差不在"路径写错"，而在三类：

1. **嵌入式场景下不可用或语义错误的端点**（`/restart`、`/upgrade*`）：方案按"独立进程"假设写的，在 `.so` 内会用错语义。
2. **方案未写明的启用条件与鉴权差异**（`/dns/query` 需 `dns.enable`、WS 可用 `?token=`、`/debug/gc` 需 debug 级）。
3. **方案漏列但实现存在的端点**（`GET /`、`/ui`、`/ui/*`、DoH 挂载、`/providers/rules` 的列表）。

另有 1 条对 P0 关键、方案只在第 1 篇泛泛提到而第 6 篇没写的：TUN fd 注入字段 `file-descriptor` **确实被内核支持**，我们的 `config.min.yaml` 写法成立。

### 1.1 最关键的偏差：我们的构建里 **embed mode 是关闭的**

内核源码里有大量 `if !embedMode { ... }` 守卫，注释写着 "disallow restart / upgrade /
update configs in embed mode"。**只有** `hub/route/patch_android.go` 会把它打开：

```go
//go:build android && cmfa
func init() { SetEmbedMode(true) }
```

我们的产物用 `GOOS=linux`、`-tags with_gvisor` 构建（`core/build_so.ps1:57,91-92`），
`android && cmfa` 两个 tag 都不成立，**这个文件根本不参与编译**，
`hub/route/server.go:41` 的 `embedMode = false` 就是最终值。

后果：`/restart`、`/upgrade`、`/upgrade/geo`、`PUT /configs`、`PATCH /configs`、
`POST /configs/geo`、`PATCH /rules/disable` 在我们这个 `.so` 里**全部是挂载可调用的**。
方案第 6 篇没有意识到这一层，我最初的记录也把"embed mode 会挡住"当成了保护 —— 实测证明
没有任何保护，只有"我们不去调"这一条。实测证据（`build/route-probe/route-probe.json`）：

| 请求 | 状态 | 含义 |
|---|---|---|
| `GET /restart` | 405 | 路径已挂载（只注册 POST）→ 嵌入式下**可被调用** |
| `GET /upgrade`、`/upgrade/geo` | 405 | 同上 |
| `GET /upgrade/ui` | 405 | 这条在 `!embedMode` 之外，永远挂载 |
| `GET /configs/geo` | 405 | 同上，`POST /configs/geo` 可用 |
| `GET /rules/disable` | 405 | 同上，`PATCH /rules/disable` 可用 |
| `GET /debug/gc` | 404 | `log-level: info` → `isDebug=false`，确实未挂载（D3 成立） |
| `GET /ui` | 404 | `external-ui` 未设置，确实未挂载 |
| `GET /`、`GET /providers/rules` | 200 | 方案漏列的两条确实存在 |

这条偏差**不改变"不要用 `/restart`"的结论，但改变了理由**：不是"内核不提供"，而是
"内核提供了、我们必须在桥和应用层都不调"。同理，`PUT /configs` 可用这件事对 P1 是好事
（保存配置有 REST 路径），但它同时也是风险面（任何拿到 secret 的调用都能改内核配置）。

## 2. 逐条对照（方案第 6 篇）

| # | 方案条目 | 实际注册（源码） | 结论 |
|---|---|---|---|
| 1 | `GET /configs` | `configs.go:27 r.Get("/")` | 一致 |
| 2 | `PUT /configs?force=true` | `configs.go:29`，`force` 解析在 `configs.go:416` | 一致 |
| 3 | `PATCH /configs` | `configs.go:31` | 一致 |
| 4 | `POST /configs/geo` | `configs.go:30` | 一致 |
| 5 | `POST /restart` | `restart.go:20`（见 D1、§1.1） | 路径一致，**嵌入式下已挂载但语义是错的**（实测 405 = 可调用） |
| 6 | `GET /version` | `server.go:127` | 一致（主机实测 200） |
| 7 | `GET /proxies` | `proxies.go:26` | 一致 |
| 8 | `GET /proxies/{name}` | `proxies.go:30` | 一致 |
| 9 | `PUT /proxies/{name}` | `proxies.go:32` | 一致 |
| 10 | `DELETE /proxies/{name}` | `proxies.go:33` | 一致 |
| 11 | `GET /proxies/{name}/delay` | `proxies.go:31` | 一致 |
| 12 | `GET /group` | `groups.go:21` | 一致 |
| 13 | `GET /group/{name}` | `groups.go:25` | 一致 |
| 14 | `GET /group/{name}/delay` | `groups.go:26` | 一致（方案已注明非 PUT） |
| 15 | `GET /providers/proxies` | `provider.go:18` | 一致 |
| 16 | `GET /providers/proxies/{name}` | `provider.go:22`（嵌套 `:20`） | 一致 |
| 17 | `PUT /providers/proxies/{name}` | `provider.go:23` | 一致 |
| 18 | `GET /providers/proxies/{name}/healthcheck` | `provider.go:24` | 一致 |
| 19 | `GET /providers/proxies/{p}/{name}` | `provider.go:34`（挂在 `:25` 的 `Mount` 下） | 一致 |
| 20 | `GET /providers/proxies/{p}/{name}/healthcheck` | `provider.go:35` | 一致 |
| 21 | `GET /rules` | `rules.go:16` | 一致 |
| 22 | `PATCH /rules/disable` | `rules.go:18` | 一致 |
| 23 | `GET /providers/rules` | `provider.go:115` | 一致 |
| 24 | `PUT /providers/rules/{name}` | `provider.go:118` | 一致；**无**单集合 GET / healthcheck（见 D11） |
| 25 | `GET /connections`（支持 WS） | `connections.go:18`，WS 判定 `:25` | 一致 |
| 26 | `DELETE /connections/{id}` | `connections.go:20` | 一致 |
| 27 | `DELETE /connections` | `connections.go:19` | 一致 |
| 28 | `GET /traffic`（支持 WS） | `server.go:125` | 一致 |
| 29 | `GET /memory`（支持 WS） | `server.go:126` | 一致 |
| 30 | `GET /dns/query` | `dns.go:18`（见 D4） | 路径一致，**有启用前置条件** |
| 31 | `POST /cache/fakeip/flush` | `cache.go:13` | 一致 |
| 32 | `POST /cache/dns/flush` | `cache.go:14` | 一致 |
| 33 | `GET /logs?format=structured` | `server.go:124`，结构化分支 `:489-552` | 一致（见 D14） |
| 34 | `GET/PUT/DELETE /storage/{key}` | `storage.go:16-18` | 一致 |
| 35 | `POST /upgrade`、`/upgrade/ui`、`/upgrade/geo` | `upgrade.go:19`、`:17`、`:20` | 路径一致，**设备侧必须自己禁用**（D2、§1.1：三条实测均 405 = 已挂载） |
| 36 | `PUT /debug/gc` | `server.go:111`（在 `:108` 的 `isDebug` 内） | 路径一致，**默认 404**（D3） |
| 37 | `external-controller-cors.allow-private-network: true` | `config/config.go:219`、默认值 `:603-605` | 字段存在，**默认已为 true**（D8） |
| 38 | GEO 只写 `/configs/geo` | 另有 `POST /upgrade/geo`（`upgrade.go:20`） | 方案未提第二条（D7） |
| 39 | TUN fd 注入（第 1 篇提到，第 6 篇未列） | `config/tun.go:58` `file-descriptor`；`listener/sing_tun/server.go:152-163` 用 `getTunnelName` 反查接口名 | **支持**，我们的配置路径成立（D12） |
| 40 | 方案未列 `GET /`、`GET /ui`、`GET /ui/*` | `server.go:123`、`:149`、`:150` | 漏列（M1） |
| 41 | 方案未列 DoH 挂载 | `server.go:156 r.Mount(dohServer, dohRouter())` | 漏列（M2） |

## 3. 偏差清单（每条：方案说法 → 实际 → 影响 → 我们的做法）

### D1 `/restart` 在嵌入式 `.so` 中不可用
- 方案：`POST /restart` 重启内核。
- 实际：`hub/route/restart.go:20-24` 先 `os.Executable()` 取当前可执行文件，再以该文件重新拉起进程（注释自 AdGuardHome 抄来）。在 HarmonyOS 应用里 `os.Executable()` 是宿主进程（应用本身），重新执行等于递归拉起整个 App。
- **补充（实测，见 §1.1）**：这条路径在我们这个 `.so` 里**是挂载的**（`GET /restart` 返回 405 而非 404），因为 `hub/route/server.go:138` 的 `if !embedMode` 守卫要求 `patch_android.go` 的 `android && cmfa` 才关闭，而我们的 tag 是 `with_gvisor`。所以"内核不会提供它"是错的，**只能靠我们不去调**。
- 影响：P0/P1 若误调会异常重启应用。
- 做法：UI/控制器不使用 `/restart`；"重载"走 `PUT /configs?force=true`，"重启内核"走桥已有 `mihomo_stop()` + `mihomo_start()`。`tools/check_contracts.ps1` 会把 `/restart` 出现在 `ENDPOINTS` 里判为失败。

### D2 `/upgrade*` 设备侧禁用
- 方案：`POST /upgrade`、`/upgrade/ui`、`/upgrade/geo` 更新内核/面板/GEO。
- 实际：`upgrade.go:17-20` 分别调 `DefaultCoreUpdater.Update(execPath, …)` 与 `updateUI`，都要写可执行文件/面板目录（`external-ui`）。
- **补充（实测，见 §1.1）**：`/upgrade/ui` 在 `!embedMode` 守卫之外，永远挂载；`/upgrade`、`/upgrade/geo` 在守卫内，但因 embed mode 未编译进来而同样挂载（实测三条均 405）。
- 影响：`/upgrade` 在沙箱内无意义且危险；`/upgrade/ui` 需要可写 `external-ui` 目录。
- 做法：三条都不在 P0–P5 暴露，且 `ENDPOINTS` 里出现即被 `check_contracts.ps1` 判红；GEO 更新只用 `POST /configs/geo`（D7）。

### D3 `/debug/gc` 仅在 debug 日志级挂载
- 方案：`PUT /debug/gc` 主动 GC（"须 debug 日志级别"）。
- 实际：`server.go:108` `if isDebug { r.Mount("/debug", …) }`，`:111` 是 `r.Put("/gc", …)`。
- 影响：默认 `log-level: info` 下该路径 404，面板做"手动 GC"按钮会一直失败。
- 做法：P4 不提供该按钮；需要 GC 时由内核自身触发。

### D4 `/dns/query` 需要 DNS 段启用
- 方案：`GET /dns/query?name=&type=A` 做 DNS 调试。
- 实际：`hub/route/dns.go:22-26`，`resolver.DefaultResolver == nil` 时返回 **500** `{"message":"DNS section is disabled"}`。
- 影响：P2 DNS 面板必须在 `dns.enable: true` 且内核完成初始化后才能用；否则要按"未启用"渲染而不是报错。
- 做法：P2 接口把 500 + 该 message 映射成"DNS 未启用"状态；不把 500 当网络失败。

### D5 WS 鉴权可用 `?token=`，普通请求只认 header
- 方案：§6.1 "所有请求带 `Authorization: Bearer <secret>`"。
- 实际：`server.go:340-345` WS 升级时允许 `?token=<secret>`；`:351-357` 普通请求只读 `Authorization` 头。`AllowedHeaders` 见 `server.go:86`。
- 影响：ArkTS 的 `@ohos.net.webSocket` 能否设置自定义 header 依赖 API 版本，若不能则必须用 `?token=`。
- 做法：P1 数据层把 WS URL 统一拼 `?token=`（HTTP 仍用 header）；两条都实现，不假设。

### D6 `/configs` 语义：PATCH 改单字段，PUT 才重载
- 方案：`PUT ?force=true` 重载、`PATCH` 改单字段。
- 实际：`configs.go:416` 解析 `force`；`PATCH` 走 `patchConfigs`、`PUT` 走 `updateConfigs`。
- 影响：保存订阅/配置时若只用 PATCH，部分字段（端口、TUN）不会重建监听。
- 做法：P1 "保存配置"用 `PUT /configs?force=true`；仅 UI 即时开关（如 `mode`）用 PATCH。

### D7 GEO 更新有两条路径
- 方案：只写 `POST /configs/geo`。
- 实际：`configs.go:30` 与 `upgrade.go:20 r.Post("/geo")` 都存在。
- 影响：重复实现会让两处状态不一致。
- 做法：只用 `/configs/geo`；`/upgrade/geo` 归入 D2 禁用集合。

### D8 CORS `allow-private-network` 默认已 true
- 方案：要求显式 `external-controller-cors: { allow-private-network: true, allow-origins: [...] }`。
- 实际：`config/config.go:219` 定义字段，`:603-605` 默认 `AllowPrivateNetwork: true`；`allow-origins` 白名单生效于 `:830-831`。
- 影响：无功能影响，但"显式设置"只是可审计性。
- 做法：`config.min.yaml` 保留显式值（便于审阅），文档注明"默认即 true，不是安全开关"。

### D9（对 P0 关键）`file-descriptor` 确实被内核支持
- 方案：第 1 篇提到"TUN fd 注入"，第 6 篇接口表未列。
- 实际：`config/tun.go:58` 有 `file-descriptor`；`listener/sing_tun/server.go:152-163` 在 `options.FileDescriptor > 0` 时用 `getTunnelName(fd)` 反查接口名，`filesystem`/gVisor 两条路径都走同一入口。
- 影响：P0 把鸿蒙 `VpnConnection.create()` 返回的 fd 直接交给内核这条路成立；`file-descriptor: 0` 时才会走"自己创建 TUN"（设备上不可行）。
- 做法：P0 保持 `file-descriptor: __TUN_FD__` 注入；`auto-route: false` 由 VpnExtension 负责路由；`stack: gvisor` 保持（红线：不删 gVisor）。

### D10 `/connections` WS 的 `interval`
- 方案：`/connections?interval=1000`。
- 实际：`connections.go:36-46` 解析 `interval`，默认 `1000` ms，`time.NewTicker` 在 `:64` 推动，非法值回落 1000。
- 影响：面板把刷新压到 200 ms 只是本地更频繁，服务端仍按 interval 推。
- 做法：P3 面板固定 1000 ms，不追求更细。

### D11 规则集合与代理集合不对称
- 方案：§6.4 只列 `GET /providers/rules` 与 `PUT /providers/rules/{name}`。
- 实际：`provider.go:113-120`，规则集合确实没有单集合 GET、没有 healthcheck（代理集合 `:20-26` 才有）。
- 影响：P2 规则面板不能照抄代理集合的"详情 + 测速"结构。
- 做法：P2 规则面板只做"列表 + 更新"，详情从 `GET /rules` 的 extra 字段取。

### D12 `/logs?format=structured` 的实际形态
- 方案：`GET /logs?level=&format=structured`。
- 实际：`server.go:471-479` 定义 `LogStructured{Type, Payload, Time, Fields}`，`:489-491` 判断 `format == "structured"`，`:536-552` 输出结构化 JSON；非 structured 时走纯文本。
- 影响：P4 日志面板可以按 `Fields` 做列渲染，不必正则解析文本。
- 做法：P4 用 structured；文本模式仅作兜底。

### D13 `PUT /configs` 与 `PATCH /configs` 在我们的构建里可用（对 P1 是必要条件）
- 方案：假定嵌入式模式会禁用配置写入，因此对"保存配置"的实现路径语焉不详。
- 实际：`configs.go:28-32` 的 `if !embedMode` 不生效（§1.1），`PUT /configs`、`PATCH /configs`、`POST /configs/geo` 都挂载；实测 `GET /configs/geo` 返回 405 即证明该子树存在。
- 影响：P1"保存配置"可以直接用 `PUT /configs?force=true`（D6 已说明 PATCH 不重建监听）；同时意味着任何拿到 secret 的本地调用都能改内核配置，secret 的保管不能松。
- 做法：P1 用 `PUT /configs?force=true` 保存；secret 仍只在 preferences 里、日志与 YAML 里都不出现。

### D14 `GET /configs` 不回显控制器块（secret 不外泄，但面板也不能反读）
- 方案：第 6 篇把 `/configs` 当作"当前配置"的整体视图，隐含能读回 `external-controller` 与端口。
- 实际：`hub/route/configs.go:134-137` 的 `getConfigs` 只渲染 `executor.GetGeneral()`；
  `General`（`config/config.go:48`）内嵌的是 `Inbound`（`:73`），只含 port/socks-port/redir-port/
  tproxy-port/mixed-port/tun/tuic-server/ss-config/vmess-config/authentication/skip-auth-prefixes/
  lan-*/allow-lan/bind-address/inbound-tfo/inbound-mptcp，**没有** `external-controller`、
  `external-controller-cors`、`secret`。实测 `/configs` 返回的 36 个键里三者全无。
- 影响：面板要显示"控制器地址"和"是否有密码"只能读自己 preferences 里的值；试图从 `/configs`
  反读会永远拿到 undefined。反过来这也是一层保护：secret 不会被任何 REST 响应带出去。
- 做法：`tools/host_rest_check.ps1` 增加三条断言（三者必须**不**出现在 `/configs` 里），
  `app/ets/core/MihomoController.ets` 的控制器地址与 secret 一律来自 preferences；
  `docs/P1-P5-INTERFACES.md` 里 P1 的"当前配置"只展示 `General` 里的字段。

## 4. 方案未覆盖但实现存在的端点

| 编号 | 实际端点 | 源码 | 对 P0–P5 的意义 |
|---|---|---|---|
| M1 | `GET /`（hello）、`GET /ui`、`GET /ui/*` | `server.go:123`、`:149`、`:150` | 若要用内核内置面板（第 2 篇 ArkWeb 方案）需设 `external-ui`；P3 先自研页面，不依赖 |
| M2 | DoH 挂载 `cfg.DohServer` | `server.go:156`、`doh.go:31`（要求 `Content-Type: application/dns-message`） | P2 若做 DoH 需另配；P0–P1 不做 |

## 5. 未验证项（不得当作已验证）

1. 只按路由注册行与主机三接口核对了"路径/方法/启用条件"；`/configs` 各字段的**语义**（哪些字段 PATCH 后即时生效）未逐字段读 handler。
2. `/group/{name}/delay`、`/proxies/{name}/delay` 的响应结构与超时行为只在源码层确认存在，未在主机实测（无可用代理节点）。
3. `/connections`、`/traffic`、`/memory`、`/logs` 的 WS 推送帧格式未实测（主机只有 REST 检查）。
4. 设备侧 `/configs` 的实际返回值（含 `tun` 段与 `file-descriptor` 是否回显）未取，需真机跑 P0 真机项的接口记录脚本。
5. `POST /configs/geo` 需要下载 GEO 文件，本机与设备均未触发。
