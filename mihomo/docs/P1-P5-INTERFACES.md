# P1-P5 interface definitions and test stubs.

> Phase labels in this early interface inventory are historical. The task book
> defines P1 as startup/recovery/size and P2 as subscriptions/config UI. Current
> progress: P0 device acceptance passed; P1 first increment is documented in
> P1-STARTUP-RECOVERY-20261216.md. Endpoint contracts below are not stage completion evidence.
#
# Scope: this document fixes *what each later phase is allowed to call* and *what it must
# be tested against*, so the phases can start the moment P0 is accepted. It deliberately
# contains no product behaviour: no subscription UI, no rule editor, no capture pipeline.
# A stub that invents data would be worse than no stub, because a page could believe it.
#
# Verified inputs for everything below: mihomo v1.19.35 route registrations
# (`tools/list_routes.ps1`, `hub/route/*.go`) and the captured host responses in
# `build/evidence/`. Endpoint-by-endpoint differences from 完整方案 第 6 篇 are recorded in
# `docs/INTERFACE-DELTA-P0.md`; this file only states what P1-P5 may rely on.

## 1. 共同底座（五条红线落地方式）

| 底座 | 落地位置 | 不允许 |
|---|---|---|
| `external-controller` + 非空 `secret` | `app/ets/data/MihomoApi.ets`（Bearer）、`app/ets/core/MihomoController.ets`（32 位随机 secret 存 preferences） | 不得另起一套 HTTP 客户端；不得把 secret 写进 YAML 落盘或日志 |
| MITM 证书向导 | P3 新建 `app/ets/core/MitmWizard.ets`（只此一处） | 不得在抓包页里再写一份证书逻辑 |
| `connections` 数据源 | `KernelConnectionsResponse`（`app/ets/data/ApiContracts.ets`），P3/P5 共用 | 不得为抓包另建连接表 |
| 内核版本/能力探测 | `GET /version` | 不得按 `buildTime` 猜能力 |
| WS 鉴权 | 普通请求走 `Authorization`，WS 走 `?token=`（DELTA-P0 D5） | 不得假设 `@ohos.net.webSocket` 一定能设自定义 header |
| "危险端点不存在"这个假设 | **不成立**：实测 `/restart`、`/upgrade*`、`PUT|PATCH /configs`、`/configs/geo`、`PATCH /rules/disable` 全部挂载（DELTA-P0 §1.1、`tools/probe_routes.ps1`） | 不得依赖内核自己挡住它们；`ENDPOINTS` 里出现 `/restart`、`/upgrade*`、`/debug/gc` 即被 `check_contracts.ps1` 判红 |

## 2. 逐阶段接口与前置条件

`app/ets/data/ApiContracts.ets` 的 `ENDPOINTS` 是唯一清单（29 条），每条都带 `phase`、
`precondition` 和内核源码出处。要点：

### P1 订阅与节点
- 读：`GET /proxies`、`GET /group`、`GET /providers/proxies`。
- 写：`PUT /proxies/{name}`（选节点）、`DELETE /proxies/{name}`（清 fixed）。
- 订阅重拉：`PUT /providers/proxies/{name}`；健康检查：`GET .../healthcheck`。
- **必须**用 `PUT /configs?force=true` 保存配置（PATCH 不重建监听，DELTA-P0 D6）。
- `PUT /configs` 在我们的构建里**确实可用**（embed mode 未编译进来，DELTA-P0 D13）；
  这既是 P1 的实现路径，也是风险面：拿到 secret 的本地调用就能改内核配置。
- 但 `GET /configs` 只渲染 `General`/`Inbound`，**不回显** `external-controller`、cors 与
  `secret`（DELTA-P0 D14）：面板显示"控制器地址/是否设密码"只能取 preferences 的值，
  不得写 `configs['external-controller']` 这类反读代码（`host_rest_check.ps1` 会判红）。
- 禁止：`POST /restart`（D1）、`POST /upgrade*`（D2）。

### P2 规则与 DNS
- 读：`GET /rules`、`GET /providers/rules`。
- 写：`PATCH /rules/disable`（重启即丢，需在 UI 明说）。
- 规则集合**没有**单集合 GET / healthcheck（D11），面板不得照抄代理集合。
- `GET /dns/query` 在 `dns.enable=false` 时返回 **500** `DNS section is disabled`（D4），必须渲染成"未启用"而不是网络错误。
- 清缓存：`POST /cache/dns/flush`、`POST /cache/fakeip/flush`。

### P3 面板与 MITM
- `GET /traffic`（WS）、`GET /connections`（WS，`interval` 默认 1000 ms）。
- 断开单连接：`DELETE /connections/{id}`。
- MITM 向导与脚本系统共用同一套证书状态，不得各存一份。

### P4 可观测性与 MCP
- `GET /memory`（WS）、`GET /logs?format=structured`（WS，结构化帧见 `KernelLogFrame`）。
- `/storage/{key}` 读写（JSON，≤1 MB，PUT 返回 **204**）。
- 不允许 `/debug/gc`（D3，默认未挂载）。

### P5 抓包
- L1 只用 `KernelConnection` 的元数据；L2 依赖 `sniffer` 配置；L3 才需要 MITM。
- 导出与脱敏在 `capture/` 侧，不把原始报文塞进内核存储。

## 3. 测试桩与它们能证明什么

| 桩 | 位置 | 证明 | **不**证明 |
|---|---|---|---|
| 控制器桩 | `tools/stub/controller_stub.ps1` + `fixtures/` | 客户端/设备脚本能对着真实 HTTP 契约工作；401/204/404 语义正确 | 任何真实内核行为 |
| 契约测试 | `tools/stub/test_stub_contract.ps1` | 16 项断言：三接口、鉴权、storage 往返、connections 判定 | 同上 |
| 设备脚本自检 | `tools/device/test_device_scripts.ps1` | 48 项断言：脚本可解析、判决逻辑对夹具正确、ability 门禁有效、全 `blocked` 时退出 2 | 真机通过 |
| ArkTS 静态检查 | `tools/typecheck_arkts.ps1` | 6 个 ArkTS 文件的类型与 NAPI 调用面 | ArkTS 编译器行为 |

夹具来源：`tools/stub/fixtures/{version,configs,proxies}.json` 是 **2026-12-16 主机实测**
的真实响应（`build/evidence/host-*.json` 原样复制），`connections.json` 是按
`hub/route/connections.go` 的字段手写的样例（未在主机产生真实连接）。

## 4. 各阶段的验收前置（P0 未过不得开工）

| 阶段 | 开工前置 | 判定 |
|---|---|---|
| P1 | P0 六项真机验收全 `pass` | `docs/P0-DEVICE-RUNBOOK.md` 的 `run-all.ps1` 退出 0 |
| P2 | P1 通过 + 规则面板对 `GET /rules` 有真机样本 | 同上 + P2 自己的执行单 |
| P3 | P2 通过 + MITM 向导设计评审 | 同上 |
| P4 | P3 通过 + MCP 工具清单确认 | 同上 |
| P5 | P4 通过 + 抓包脱敏方案确认 | 同上 |

**当前状态**：P0 六项全部 `blocked`（设备已在场，但已安装 bundle 不含 `MihomoVpnAbility`；
HAP 项还缺 `ohos/entry` 集成，两者是同一件事的两面）。因此
P1-P5 只做到"接口定义 + 测试桩"，没有任何功能实现——这是任务书"P0 未过可先写接口与
测试桩，但不得以此代替主链路验收"的直接执行。

## 5. 接口清单与源码出处的自检

`tools/stub/test_stub_contract.ps1` 覆盖了客户端实际会用的路径。为了让
`ApiContracts.ets` 不漂移，`tools/check_contracts.ps1` 会做两件事（无设备可跑）：

1. 从内核源码里重新解析路由（复用 `tools/list_routes.ps1` 的输出），检查
   `ENDPOINTS` 里每条 `source` 指向的文件存在、且该文件里确实注册了对应路径；
2. 检查 `ENDPOINTS` 里没有出现 `INTERFACE-DELTA-P0.md` 标注为禁止的路径
   （`/restart`、`/upgrade`、`/upgrade/ui`、`/upgrade/geo`、`/debug/gc`）。

这样"接口不凭记忆实现"有了机器可查的证据，而不是靠人读文档。
