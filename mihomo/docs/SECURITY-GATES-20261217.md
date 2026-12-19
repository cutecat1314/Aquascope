# 统一安全与质量门槛核对（2026-12-17）

任务书「四、统一安全与质量门槛」共 9 条。本表逐条给出**当前证据**与**残留风险**；
标注“设备未验证”的项不代表通过，设备恢复后按 `mihomo/docs/P0-DEVICE-RUNBOOK.md` 补证。

| # | 门槛 | 状态 | 证据 | 残留风险 / 说明 |
| --- | --- | --- | --- | --- |
| 1 | 鉴权：secret 非空、不明文硬编码、不进日志；REST/WS 都鉴权 | ✅（主机+代码） | `SecretStore.ets` 首次启动生成 32 位随机 secret 存 Asset Store（加密）；`config.min.yaml` 模板只有 `__SECRET__` 占位；`MihomoController.renderConfig` 只在内存替换后交给 `kernelStart`，落盘的 `config.min.yaml` 不含 secret；`MihomoApi` 所有请求带 `Authorization: Bearer`；`mcp/src/config.ts` 要求 `MCP_SECRET` 非空；设备日志证据为 `secret=<redacted>`（`build/device-test/mihomo-20261216/*-hilog.txt`） | 内核经 `PUT /configs?force=true` 可能把自己合并后的运行配置写回内核 home（app 沙箱 `filesDir/mihomo` 内）。未加密，依赖应用沙箱隔离；未发现进入日志的实例 |
| 2 | CORS：只允许本地受信面板 Origin；禁止 `allow-origins: *` + 空 secret | ✅ | 模板显式 `external-controller-cors.allow-origins: ["http://127.0.0.1"]`、`allow-private-network: true`；无 `*`；secret 恒非空 | 高级面板已于 2026-12-18 19:50 按用户指令删除（应用内无 Web 面板；`mihomoBridge` 已删）；CORS 只影响外部浏览器直连 |
| 3 | 面板来源：静态资源本地 rawfile；禁用 `external-ui-url` 远程 ZIP | ✅（已无面板） | 2026-12-18 19:50 按用户指令删除高级面板（`MihomoPanel`/`PanelBridge`/`rawfile/mihomo_panel`）；全量 grep 无 `external-ui` / `external-ui-url` | 无应用内 Web 面板 |
| 4 | 沙箱路径：按目标内核版本配置 SAFE_PATHS；配置文件权限最小化 | ⚠️ | 内核用环境变量 `SAFE_PATHS`（`constant/path.go:43`）限制规则/provider 路径；App 写入的配置与 provider 全部位于 `filesDir/mihomo`，配置正文不接受任意外部路径 | OHOS 应用无法给 VpnExtension 进程注入 env，`SAFE_PATHS` 未设置；内核 `allowUnsafePath=false` 的默认检查仍在。配置文件创建用 `fs.openSync(CREATE|READ_WRITE)`（默认 0666 & umask，沙箱目录 0700） |
| 5 | MITM：默认关闭、显式授权、可移除证书；不承诺绕过 SSL Pinning | ⚠️ 主机 + 代码 ✅ / 设备待验 | 固定内核 v1.19.35 无 MITM → 独立代理 `mihomo/mitm`（用户确认的方案）；`mitm.enabled` 默认 false，需用户在 MITM 页打开开关并填白名单后扩展才启动代理并注入 `type: http` 出站与规则（`MihomoVpnAbility.ensureMitmProxy`）；CA 私钥 0600 留在沙箱，导出只给 ca.crt；源站 TLS 已改为系统池 + `upstreamCaPaths` 校验（K34）；2026-12-19 证书向导补齐导出/信任检查/安装引导/移除指引/重置二次确认（读不到用户证书库即 `unknown`，不伪造已信任；`MitmCertState` 28/28 用例） | 移除系统已信任 CA 仍由用户在系统设置完成（应用不静默安装/移除；向导提供路径指引与重置本地 CA）；设备全链与 CA 信任未验（设备离线 blocked）；对 SSL Pinning 不做承诺 |
| 6 | 数据保护：抓包/MCP/日志统一脱敏；敏感落盘加密并可清理 | ⚠️ | 连接列表与导出走 `redactConnection`（规则、源 IP/端口、进程路径掩码）；MCP `redact` 覆盖 URL query、headers、`processPath`、`privacy`；日志无 secret/订阅 URL 证据；secret 加密存 Asset Store | 订阅 URL、节点凭证、配置文本以 app 沙箱文件/Preferences 明文保存（未加密）；清理策略=系统“删除应用数据”即清除，没有单独的过期清理。属**接受风险**，需产品确认 |
| 7 | 稳定性：后台回收、断网、配置错误、脚本异常、订阅失败都有恢复/降级 | ✅ 代码 / 📵 设备 | `KernelSupervisor` + `KernelRecovery`（2 次失败重试、最多 3 次重建）；`ConfigReload` 备份/回退；订阅失败不覆盖上次配置；脚本异常结构化错误不崩；断线退避单测 | 设备未验证（80/85 脚本随时可跑） |
| 8 | 可观测性：关键阶段结构化日志，且不含密钥/敏感报文 | ✅ | `mihomo-p1 startup {json}`（五阶段）、内核 `p0-stages.json`、recovery 标记 `mihomo-p1 recovery attempt=N ok=...`、`MCP` stderr 只打 `ready on stdio`；日志样例 `secret=<redacted>` | 设备侧持久化路径是扩展进程沙箱（`/data/storage/el2/base/...`），hdc 不可读，只能靠 hilog 汇总 |
| 9 | 可复现构建：版本、tags、NDK、Go 参数固定并可重复构建 | ✅ | `mihomo/core/build_so.ps1` 固定 `mihomo v1.19.35`、Go 版本参数、`-trimpath -buildvcs=false -buildid=`、固定 tags（`cmfa` 等）；SDK/API 基线见 `docs/ohos-api-compatibility.md`；`tool/ci_native.ps1` 一条命令重建 `.so` + HAP 并跑全部门禁 | Windows 主机同源构建出的是 amd64；arm64 产物需要 DevEco NDK，已在 `mihomo/docs/P0-DEVICE-RUNBOOK.md` 固定步骤 |

## 结论（2026-12-18 12:29 更新）

- 6 条通过或有条件通过：鉴权（1）、CORS（2）、面板来源（3，高级面板已删、无远程面板来源）、MITM（5，按用户确认的独立代理方案，主机 + 代码 ✅ / 设备待验）、可观测性（8）、可复现构建（9）。
- 3 条为**有条件通过**：SAFE_PATHS 未注入 env（4）、敏感落盘未加密（沙箱内明文，6）、稳定性与设备相关项待实机（7）。
- 没有空 secret、没有 `allow-origins: *`、没有远程面板 ZIP、没有默认 MITM——任务书五条硬禁止均未触碰。


## MITM CA 导出边界（2026-12-18 00:30）

- 页面导出的只有证书 ca.crt（PEM）；私钥 ca.key 以 0600 留在应用沙箱，不导出、不进备份、不进 MCP 输出。
- 导出的证书经系统文档选择器写到用户指定位置；应用不做静默安装，证书信任由用户在系统设置里确认。
