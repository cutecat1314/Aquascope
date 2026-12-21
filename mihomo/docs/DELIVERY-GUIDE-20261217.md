# 交付与使用指南（2026-12-17）

本文件是交付层索引：构建、安装、使用、故障排查、脚本开发、MCP 接入、验收证据与已知问题。
细节以各专项文档为准，避免两处维护同一份命令。

## 1. 构建

前置：DevEco Studio（API 26 SDK，`DEVECO_SDK_HOME`）、仓库内 Go 工具链由脚本自备。

```powershell
# 内核 arm64 c-shared + NAPI 适配层（Release 剥离调试信息；Debug 版默认）
# 同一脚本还会构建 goja 引擎并复制到 entry 的 libs/arm64-v8a（随 HAP 内置，无需单独命令）
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/core/build_so.ps1 -Release

# HAP（内部会调用上面两步并做 ARM64 一致性与符号检查）
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Release
```

产物：`.so` 在 `build/arm64/<Debug|Release>/`，HAP 在 `build/native-delivery/<Debug|Release>/`。
引擎 `libmihomo_script.so`（13.66 MB）作为签名 libs 随包内置，Release HAP 约 104 MB、Debug 约 110 MB。
注意：HarmonyOS 只允许 dlopen 应用 `libs` 下的 .so；放在 `filesDir` 或 rawfile 再改权限都无法加载。
签名配置由用户环境提供，本仓库不读取、不打印签名材料（见 `AGENTS.md`）。
API 20 兼容构建每次会生成数 GB 的 `build/sdk-compat/api20-*` 隔离树（18:24 曾占满系统盘）；
CI 默认只保留最新一份，要保留全部时设 `AQUASCOPE_KEEP_SDK_COMPAT=1`。

## 2. 安装

```powershell
hdc install build/native-delivery/Release/entry-default-signed.hap
# 开发入口（仅 Debug 包，写入自动恢复故障注入标志用）
hdc shell aa start -a EntryAbility -b com.aquascope.app --ps mihomoDev start
```

设备运维细节（HAP 推送、代理链路、hilog 抓取、20 次起停）见 `mihomo/docs/P0-DEVICE-RUNBOOK.md`。

## 3. 首次使用

1. 打开应用 → 「配置」：粘贴/导入 Clash 订阅或最小配置（没有订阅也可先用内置 DIRECT 模板）。
2. 首页 → 「启动代理」：系统弹出 VPN 授权后建立 TUN；启动阶段写入
   `filesDir/mihomo/p1-startup.json` 与 hilog `mihomo-p1 startup {json}`。
3. 「策略/节点」「规则」「订阅」「连接」「脚本」「模块」「MCP」「DNS」页分别在
   `MihomoIndex`（首页入口）与各分页中；当前策略、规则开关、订阅段、连接排序都会持久化。
4. 停止/重启走首页按钮；异常退出后由 `KernelSupervisor`/`KernelRecovery` 尝试恢复。

## 4. 故障排查

| 现象 | 先看 | 说明 |
| --- | --- | --- |
| 启动失败/卡在授权 | `p1-startup.json` 的 stage、hilog `mihomo-p1 startup` | stage `secret/render/start/verify` 定位到具体环节 |
| 代理不生效 | `/configs` 的 `tun.enable`、`/proxies` 当前节点 | 内核 controller 只在 127.0.0.1:9090 |
| 反复掉线 | hilog `mihomo-p1 recovery attempt=` | 标志文件由 Debug 入口写；Release 无注入 |
| 脚本不执行 | 脚本页“引擎未安装”、hilog `mihomo-script bundled engine` | 引擎已随 HAP 内置并在宿主启动时自动安装；升级引擎才需填 URL + SHA-256 下载 |
| MCP 工具失败 | `MCP_SECRET`、`hdc fport tcp:19090 tcp:9090` | 先 `GET /version`，再跑 `verify-device.mjs` |
| 配置改坏 | 订阅页“恢复上次配置”按钮 | 回退到备份，不在失败时覆盖当前配置 |

通用：`build/device-test/` 与 `build/device-evidence/` 是脚本证据目录；`hdc shell hilog -x` 取全量日志。

## 5. 脚本开发（Surge 兼容子集）

- 声明格式与任务书一致：`http-request <url> script-path=... requires-body=1 max-size=...`、
  `cron "m h dom mon dow" script-path=...`。
- 已实现全局对象：`$request`、`$response`、`$done`、`$httpClient`、`$persistentStore`、
  `$notification`、`console`；每个脚本独立 VM，默认 800 ms 超时，`$done` 二次调用/缺省/非对象都有测试。
- `$httpClient` **只允许** `http://127.0.0.1:<external-controller 端口>`，且需要 secret；
  外域请求会被拒绝（4 条 Go 测试）。HTTPS 报文改写由独立 MITM 代理执行（`mihomo/mitm`，见 `mihomo/docs/MITM-PLAN.md` §9/§10）；真机全链待验。
- 详述与限制：`docs/P4-SCRIPT-ENGINE-20261217.md`。

## 6. MCP 接入

```json
{
  "mcpServers": {
    "aquascope": {
      "command": "node",
      "args": ["C:/path/to/repo/mcp/dist/index.js"],
      "env": {
        "MCP_CONTROLLER_URL": "http://127.0.0.1:9090",
        "MCP_SECRET": "<与设备上生成的 secret 相同>"
      }
    }
  }
}
```

- 工具：`get_version`、`get_configs`、`get_proxies`、`get_connections`、`get_recent_connections`、
  `get_traffic`、`select_proxy`、`test_delay`、`test_group_delay`、`update_subscription`、`write_configs`；
  全部脱敏，输出不含 secret/订阅 URL/请求体。
- 设备侧：`hdc fport tcp:19090 tcp:9090` 后把 `MCP_CONTROLLER_URL` 指到 `http://127.0.0.1:19090`；
  或跑 `mihomo/tools/device/90-mcp-device.ps1` 自动完成上述步骤并写证据。
- 可选 HTTP 传输（回环 + Origin 白名单）：`MCP_HTTP_PORT`，无效 Origin 返回 403；
  默认只开 stdio。详见 `docs/P5-MCP-20261217.md` §5。

## 7. 无设备主机验收（一键）

设备不在时，用主机侧单入口跑完所有不依赖真机的门槛：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo\tools\host-acceptance.ps1 -StartupRuns 3
```

依次执行 6 步并各自留日志：`tool/check_mihomo_entry.py`（入口副本/配置/HAP 符号契约）、
`mihomo/tools/typecheck_arkts.ps1`（ArkTS/SDK 替身）、`mihomo/tools/p0_check.ps1`
（内核 arm64 构建、NAPI、C ABI/rest 生命周期、五条红线）、`mcp/tools/verify-kernel.mjs`
（MCP ↔ 真实内核 v1.19.35，15 项）、`mcp/tools/verify-http.mjs`（回环 HTTP/Origin 7 项）、
`mihomo/tools/profile-startup.ps1`（启动基线）。证据写入
`build/device-evidence/host-acceptance-<时间戳>/`，含每步 `.log` 与 `summary.json`。

**边界**：它是主机证据，不是实机验收。MCP 两步要求先有 `build/tmp/mcp-kernel/mihomo.exe`
与 `mcp/` 的 `npm run build`；设备项仍以 `TASK-BOOK-STATUS.md` 中的 📵 条目为准。

另有一条**拓扑级**主机验证（可选，需要 `build/tmp/mcp-kernel/mihomo.exe` 与 `build/tmp/mitm-host.exe`）：
`mihomo\tools\verify-kernel-mitm-host.ps1` 启动真实内核，用 `type: http` outbound 把 `example.com`
送进本地 MITM 代理，验证“内核 → 出站代理 → MITM 解密”这条设备同款链路，成功输出
`KERNEL_MITM_HOST_OK`。`host-acceptance.ps1 -IncludeKernelMitm` 可把它并入一键流程（二进制缺失时自动跳过）。

## 8. 验收证据索引

| 证据 | 位置 |
| --- | --- |
| 阶段完成度矩阵（P0–P5 + 验收） | `mihomo/docs/TASK-BOOK-STATUS.md` |
| 真机验收记录（2026-12-17，SGT-AL10） | `mihomo/docs/DEVICE-ACCEPTANCE-20261217.md` |
| 安全门槛 9 条核对 | `mihomo/docs/SECURITY-GATES-20261217.md` |
| 主机启动基线（5 次 + inittrace） | `mihomo/docs/P1-STARTUP-RECOVERY-20261216.md` 末节 |
| MCP 与真实内核实测（15/15） | `docs/P5-MCP-20261217.md` §4 |
| 脚本引擎与 goja 体积/性能 | `docs/P4-SCRIPT-ENGINE-20261217.md` |
| 无设备主机验收（6/6） | `build/device-evidence/host-acceptance-20261217-194440/summary.json` |
| 无设备主机验收（7/7，含内核→MITM 链路） | `build/device-evidence/host-acceptance-20261218-011100/summary.json` |
| 统一 CI 门禁 | `tool/ci_native.ps1`；最近 `build/logs/round12-ci.log` |
| 已知问题 | `mihomo/docs/KNOWN-ISSUES-20261217.md` |
