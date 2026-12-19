# P3 实时连接列表（WS `/connections`）

> 阶段：P3 第一批（代码完成，实机未验证）
> 日期：2026-12-17
> 依据：任务书 P3 前四项、`mihomo/docs/INTERFACE-DELTA-P0.md` D5、`P1-P5-INTERFACES.md` §P3。

## 1. 数据链路

- WS：`ws://127.0.0.1:9090/connections?token=<secret>&interval=1000`。内核 WS 升级允许 `?token=`（`server.go:340-345`），普通 HTTP 仍走 `Authorization: Bearer`；`@ohos.net.webSocket` 在低 API 上不能稳定带 header，因此统一用 token 参数，且 URL 永不写日志。
- 帧结构：内核每个 tick 推 `{"downloadTotal":…,"uploadTotal":…,"connections":[…]}`；模型同时兼容单连接增量 `{id,metadata,…}` 以便后续版本变化，未知帧返回错误而不清空列表。
- 断开：`DELETE /connections/{id}` → 204（`hub/route/connections.go:20`）；关闭后本地先删行，下一帧内核快照会再次校正。

## 2. 代码

| 文件 | 职责 |
|---|---|
| `mihomo/app/ets/data/ConnectionsModel.ets` | 帧解析（快照/增量）、`ConnectionRow` 排序（start 新→旧）、每页上限 200 行、字节/时长格式化、`processLabel`（process→processPath 基名）、`maskSensitiveText`（Authorization/Cookie/token/secret 默认掩码）、`removeConnection` |
| `mihomo/app/ets/data/ConnectionsSocket.ets` | WS 生命周期：`start/stop/isRunning`；指数退避 1s→10s；页面隐藏 `stop()`，回到前台 `start()`；二进制帧明确报错而不是静默丢弃 |
| `mihomo/app/ets/pages/MihomoRequests.ets` | 「请求」tab（2026-12-18 的 Loon 式五栏重构中取代独立页 `MihomoConnections.ets`，该文件与 `mihomo/pages/MihomoConnections` 路由已删除）：实时列表（状态、累计流量、搜索过滤、暂停/继续、逐行断开、导出 CSV `writeConnectionsCsv`）、内核探测与 VPN 启停、跳控制台；`@Prop secondary` 供 `capture｜records｜requestActions` 覆盖层复用；`aboutToAppear` 建 `ConnectionsSocket`、`aboutToDisappear` 停止 |
| `mihomo/app/ets/pages/MihomoDashboard.ets` | 「仪表」tab：内核版本/运行状态、VPN 启停、模式切换（rule/global/direct）、连接数与累计流量快照、代理组/节点/规则/模块/脚本计数与 MITM 监听状态 |
| `mihomo/app/ets/data/MihomoApi.ets` | `closeConnection(id)`（DELETE，复用带 Bearer 的 HTTP 通道） |
| `mihomo/app/ets/data/ApiContracts.ets` | 连接元数据补 `process`；`KernelRuleEntry.extra` 抽成具名接口（修 ArkTS `arkts-no-obj-literals-as-types`） |

## 3. 进程与 L2 边界

- 模板新增 `find-process-mode: always`：`strict` 只对直连解析进程，`always` 对所有连接解析，P3 列表的进程列才可靠。
- L1 默认开启（就是 `/connections` 元数据）；sniffer（L2，全量域名）仍为注释样例，按需启用——它会改写流量元数据，不能在默认模板里静默打开。

## 4. 验证

- `test/ohos_mihomo_connections_test.cjs` 7/7：字节/时长格式、进程回退、快照排序与上限、增量 upsert、垃圾/未知帧保留旧表、掩码、本地移除。
- `typecheck_arkts.ps1` TYPECHECK_OK（21 文件）；`check_mihomo_entry.py` MIHOMO_ENTRY_OK；Debug HAP `BUILD SUCCESSFUL 5s269ms`。
- 全量 CI 退出 0，`CI_TOTAL 73.17s`：Node **303/303**（连接测试 10/10）、CTest **69/69**、`COMPAT_OK api=20 warnings=0`、Debug+Release HAP OK、audit `blocking: 0`、unverified 11；HAP Debug 81,499,210 B `D599D729…`，Release 75,654,271 B `AB85BC40…`。
- audit 的 `unverified` 仍包含“WS 推送帧格式未实测”（主机只有 REST 检查）与设备阶段项，本轮不据此宣称完成。

## 5. 边界

- 设备 `hdc list targets` 仍 `[Empty]`：WS 帧、进程列、断开操作、后台暂停均未真机验证。
- 设备恢复后 P3 清单：启动 VPN 产生 TCP+UDP 流量 → 列表出现非空行；进程列非“—”；断开某行后内核 204 且该行在下一帧消失；切后台 5 分钟无持续 WS 帧、回前台自动恢复。

## 6. MITM / L3 能力边界（任务书 P3 第 5 项）

- 事实核对：固定内核 `mihomo/.tools/src/mihomo` 的 Go 源码对 `mitm`（大小写不敏感）**零命中**，controller 只暴露 REST/WS/pprof；该内核版本没有 HTTPS 解密拦截器。
- 因此本阶段**不实现证书向导**：没有签名拦截方时，安装 CA 只会造成“装完即可抓包”的误解。`MihomoMitm` 页面明确列出：L1 可用、L2 sniffer 按需、L3 body 查看与 P4 `requires-body` 改写被阻塞。
- 升级到带 MITM 的内核需要重做裁剪、ABI/体积/许可复核并回归 P0–P2 门禁；原生 TLS 代理是独立子系统。二者都需用户决策，本轮不擅自引入。
- 该边界同时写入 `MihomoMitm` 页面与 `review.md`，audit 的 `unverified` 继续保留设备项；不把“状态页”记作 MITM 向导完成。

## 7. 长跑与导出保留（2026-12-17 20:52–21:15）

- 新增设备长跑脚本 `mihomo/tools/device/95-soak.ps1`：5 s 采样 `hidumper --mem`/`/proc/<pid>/status` 的
  VPN 扩展进程 PSS 与 controller 字节计数，每 30 s 让系统浏览器打开 QUIC/HTTPS 页面产生 TUN 流量。
  10 分钟实测（120 采样，证据 `build/device-evidence/soak-20261217-2051/`）：VPN PID 不变、
  PSS 中位数 97110 → 108697 kB（+11587 kB，阈值 16384）、0 controller 失败、约 14.2 MB 流量。
  这是“无持续增长”的窗口证据，不是“大流量”或断线注入证明，P3 #7/#9 仍按 ⚠️ 记录。
- `ConnectionsExport.ets` 增加保留策略：`RETAIN_EXPORTS=20`、`RETAIN_DAYS=7`，每次导出成功后
  `cleanupOldExports` 清理旧文件（失败不影响导出）；`parseExportFileTime` 从文件名还原时间。
  `toRow` 对 `host/process/rule/chains` 应用 `maskSensitiveText`，导出与展示使用同一掩码值。
- 测试：`test/ohos_mihomo_export_test.cjs` 5/5；连接测试 11/11（新增掩码断言）；
  `typecheck_arkts.ps1` TYPECHECK_OK 30 文件；`check_mihomo_entry.py` MIHOMO_ENTRY_OK。
  详见 `mihomo/docs/SOAK-20261217.md`。
- 全量 CI 21:17–21:20：`EXIT=0`、`CI_TOTAL 80.61s`，CTest 69/69、Node 362/362、compat warnings=0、
  Debug+Release HAP OK、audit blocking 0；HAP Debug 81,713,608 B `89A750F0…`、Release 75,730,758 B `719BF878…`
  （`build\logs\round16-ci.log`）。
