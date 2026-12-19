# 鸿蒙设备验收矩阵

本矩阵把《需求追踪》中的 11 项“未验证”条目变成可执行验收步骤。它只记录证据，不改变 `tool/audit_coverage.py` 的判定：在没有授权设备和新证据之前，审计中的 `unverified` 仍是 11 项。

验收入口：[tool/device_acceptance.py](../tool/device_acceptance.py)。脚本不会因为主机测试通过或 HAP 构建成功就输出 `pass`；没有设备时全部为 `blocked`。

## 分级

| 级别 | 含义 | 本矩阵条目 |
| --- | --- | --- |
| `auto` | 脚本可在授权设备上创建并清理唯一临时状态 | 5.4 |
| `semi` | 脚本负责连接与断言，需要人先准备环境/操作页面 | 5.1、5.2、5.7、5.13 |
| `manual` | 依赖系统面板、系统证书信任、后台策略或人工判断，只能提交人工记录 | 5.3、5.5、5.6、5.10、5.16 |

`5.14` 的旧内嵌 MCP 服务已退役（返回 `blocked: retired`）；当前 8-tool mihomo MCP 由 `mihomo/tools/device/90-mcp-device.ps1` 自动验证。`5.4` 仅在 `--automated` 且用户授权临时规则时执行。

## 运行方式

```powershell
# 只列出条目，不接触设备
python tool/device_acceptance.py --list

# 校验选择、证据与清理计划；不调用 hdc
python tool/device_acceptance.py --dry-run --only 5.4,5.14 --out build/device-test/dryrun.json

# 授权设备上执行可自动化子集（5.4 会临时创建并删除一条 map-local 规则）
python tool/device_acceptance.py --hdc "D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe" `
  --device <target> --automated --only 5.4,5.14

# 人工执行其余条目后提交脱敏记录
python tool/device_acceptance.py --hdc <hdc> --device <target> --manual build/device-test/manual.json
```

退出码：`0` 全部 `pass`；`2` 存在 `blocked`/`inconclusive` 或调用参数错误（证据不完整）；`1` 存在断言失败（产品失败）。报告只写入被忽略的 `build/device-test/`，键名与文本模式会递归脱敏。

## 条目

### 低版本与原生库前置门（R6，先于具体用例）

以下两项不是代码已修复的结论，而是 API 20–24 设备验收的必查风险；API 25 尚无映射，API 27+ 另需前向适配：

1. **API 20–21 自环保护**：这两档没有 `VpnConnection.protectProcessNet`，TCP/UDP `getSocketFd` 也不可用，当前依赖自身包名过滤避免代理流量重新进入隧道。必须在 **API 20 与 API 21 真机**分别验证 HTTP/HTTPS 经 VPN 的请求不会回环、白/黑名单与自身包名剔除有效、启停后无残留 socket。出现连接自环、代理超时或 tun 流量异常即 `fail`；无法区分流量是否来自自身时记 `inconclusive`，不得仅凭构建通过判为安全。
2. **旧系统原生符号/syscall**：兼容包由 API 26 NDK sysroot 链接到通用 `aarch64-linux-ohos` 目标，未证明旧系统具备全部 libc/libc++ 符号或 syscall。安装后先验证 `libaquascope_core.so` 等 4 个原生库加载、VPN 启动、TLS 握手、QuickJS 脚本、zstd/brotli 与历史写入；保留 `hilog` 中动态链接器错误。任一符号缺失或原生崩溃即 `fail`，不得用“ArkTS 高版本警告为 0”替代。需要更强证据时，用对应 API 的 sysroot 重新链接并比对 `readelf --dyn-syms`，该工作尚未完成。

设备实际 API 与 HAP `minAPIVersion/targetAPIVersion/compileSdkVersion` 必须一起记录。API 22–24 虽有 `protectProcessNet`，仍需验证实际调用与失败回退；API 20–25 的兼容包均由 API 26 编译器降低版本构建，不等于对应旧 SDK 编译或真机验证。

### 5.1 VPN/API 启停与快速重启（semi）

- 前置：已签名测试包；用户授权 VPN；停留首页；记录测试前 VPN 状态。
- 步骤：启动→停止→启动；启动过程中切后台再回前台；记录状态文件、`vpn-tun` 与错误码。
- 通过：每次状态与系统 VPN 图标一致；无残留 tun；启动在约定时间内完成；无崩溃；结束状态回到测试前。
- inconclusive：用户手动切换/停止 VPN、授权弹窗未完成、设备被其他 VPN 占用或 hdc 断连。
- 清理：停止本次启动的会话；仅当测试前为运行态才恢复运行。

### 5.2 TUN 转发与字节一致性（semi）

- 前置：测试源站经 USB reverse 可达；区分 TUN 与 HTTP 代理路径；准备 1 KiB、1 MiB 二进制样本。
- 步骤：固定 HTTP/HTTPS 路径上传与下载各一次；比对线路、正文存储与导出哈希。
- 通过：状态码/响应头符合预期；发送、接收、getBody、导出 SHA-256 一致；TLS h2 有逐流记录而非只有 CONNECT。
- inconclusive：DNS/外部源站故障、用户切换网络、请求未经过 TUN、客户端绕过 VPN。
- 清理：移除本次端口转发、临时源站和测试规则；保留用户原有 VPN 状态。

### 5.3 CA 安装、信任与 mTLS（manual）

- 前置：用户在系统设置中手动安装/信任测试 CA；准备仅用于测试的站点与客户端证书；不得把真实私钥写入证据。
- 步骤：未信任时失败、信任后浏览器成功、客户端证书选择/取消、证书导入/导出面板。
- 通过：信任状态与浏览器结果一致；证书页状态正确；取消不改变现有 CA；mTLS 成功/失败原因可见且不含私钥。
- inconclusive：用户跳过系统证书警告、系统策略禁止安装、测试站点不可用或无法确认实际使用的证书。
- 清理：经用户确认后删除仅为测试安装的 CA/客户端证书；恢复原代理/VPN 设置。

### 5.4 拦截规则与合成响应（auto）

- 前置：MCP 已启动；知道设备代理端口；用户授权临时 map-local 规则；探测 URL 唯一。
- 步骤：记录 map 全局 `enabled`；创建唯一规则（固定 209 与正文）；经转发代理发送请求；核对响应与索引；finally 按 index 删除并核对恢复。
- 通过：响应为设定的 209 与固定正文；请求在索引可见；规则数量与全局 `enabled` 恢复；审计不含 token/正文。
- inconclusive：MCP 转发失败、设备休眠、用户同时修改同一规则集、全局 map 已禁用或探测 URL 已存在。
- 清理：按创建返回的 index 删除；若索引漂移则按唯一 URL 定位；禁止清空全部规则或改动其他规则。

### 5.5 断点拦截、修改、放行、丢弃与取消（manual）

- 前置：测试请求可重复；用户准备在断点页面操作；设置较短超时避免永久挂起。
- 步骤：分别触发请求/响应断点；修改 URL、头、正文；放行、丢弃、取消各一次；验证超时与迟到决定。
- 通过：只有明确放行的请求到达源站；修改在线路与抓包中一致；丢弃/取消有明确结果；迟到决定不影响新请求。
- inconclusive：用户未在超时前操作、页面被系统回收、外部网络中断或无法区分旧/新请求。
- 清理：恢复断点全局开关；丢弃本次 pending 项；不删除用户已有断点规则。

### 5.6 VPN 后台、系统取消与恢复（manual）

- 前置：保持测试 VPN 不被人为切换；记录开始时间、系统版本和后台任务策略；准备 10 分钟以上采样。
- 步骤：退到桌面并定期请求固定 `/ping`；记录进程、扩展、状态文件与系统取消；分别测试正常返回与手动取消。
- 通过：声明的后台窗口内服务连续；系统取消后 VPN/状态一致且流量不进入失效隧道；恢复动作可用。
- inconclusive：用户手动停止/切换 VPN、清理后台、重启设备、省电策略干预或 USB 断连；该段只能标记 `inconclusive`，不能算通过或失败。
- 清理：结束采样进程；移除转发；按用户意愿保留或停止 VPN。

### 5.7 详情、分页、HEX/TEXT 与流帧（semi）

- 前置：已有 HTTP、二进制、WebSocket、SSE/MQTT 测试记录；详情页可打开。
- 步骤：切换 headers/body/tree/messages、TEXT/HEX、offset 翻页；离开页面后再进入；检查旧请求迟到响应。
- 通过：元数据与正文一致；页边界和截断提示正确；旧请求不覆盖新详情；无永久 loading 或原始错误码直出。
- inconclusive：测试记录被清空、无法定位唯一请求、字体/屏幕导致控件不可见或系统终止页面。
- 清理：关闭详情页；不删除用户记录；释放仅用于测试的 body/frame 引用。

### 5.10 HAR/zip/正文导出与系统保存面板（manual）

- 前置：准备含已知合成敏感头的测试记录；用户操作保存/取消面板；确认导出目录。
- 步骤：导出 HAR、正文、zip（若 UI 提供）；在系统面板保存与取消各一次；核对文件存在、哈希、脱敏与临时文件清理。
- 通过：保存文件可解析且字节正确；取消不产生成功提示/残留暂存；HAR 敏感头和 URL userinfo 已遮蔽；无令牌/私钥进入证据。
- inconclusive：用户无法操作面板、文件选择器超时、存储位置不可访问或无法取得导出文件。
- 清理：经用户确认删除本次导出的临时副本；保留用户选择的目标文件。

### 5.13 工具箱、脚本与二维码/分享（semi）

- 前置：准备无真实秘密的输入；QuickJS 测试脚本无外网依赖；分享目标可由用户识别。
- 步骤：运行 JSON/编码/AES/时间等代表工具；执行脚本正常/超时/取消；打开二维码与系统分享并取消。
- 通过：输出与固定向量一致；超时/取消有反馈且可再次运行；分享内容正确；脚本不能读取受保护的偏好/证书路径。
- inconclusive：用户取消分享、目标应用不可用、系统面板失败或输入被输入法自动改写。
- 清理：清除测试输入和临时脚本；不删除用户已有脚本。

### 5.14 MCP 边界（已退役）

- A2 裁决 4 已下线旧抓包栈的 51 个 MCP 工具与 App 内嵌 MCP 服务；`tool/device_acceptance.py --only 5.14` 现在返回 `blocked`（`retired`），不再连接旧 HTTP bearer 端点。
- 当前 MCP 执行面是 `mcp/` 的 8 个 mihomo 工具（stdio + loopback controller）。设备链由 `mihomo/tools/device/90-mcp-device.ps1`（`run-all.ps1` 的 `mcp-device` 步骤）验证，覆盖控制器转发、8 个工具、参数校验与写操作回读。
- 本项不再要求 token/确认/body 脱敏子项；那些语义属于已删除的抓包 MCP 契约，不得从旧报告复制为当前通过证据。

### 5.16 旧偏好/历史升级与兼容迁移（manual）

- 前置：准备可恢复的测试数据副本，含旧 `flutter.` 键前缀、StringList 编码、旧历史/规则；不得在唯一生产数据上试验。
- 步骤：覆盖安装并启动；核对配置、规则、历史、收藏；再导出/重启；必要时回退。
- 通过：22 个存储路径语义不变；旧偏好与 StringList 可读；未知字段不丢失；无数据删除/重置；升级后新写入可再次读取。
- inconclusive：没有安全备份、签名不同导致无法覆盖安装、系统拒绝降级/恢复或测试数据来源不明。
- 清理：仅在用户确认后恢复原有数据；删除测试副本和证据中的敏感正文。

## 需要人工介入的清单

1. 安装并信任测试 CA（5.3）。
2. 在系统保存面板选择保存/取消（5.10）。
3. 在断点页面修改、放行、丢弃、取消（5.5）。
4. 保持 VPN 10 分钟以上并观察系统取消（5.6）。
5. 识别并操作二维码/分享目标（5.13）。
6. 提供可恢复的旧数据副本并确认覆盖安装（5.16）。
7. 授权 `--automated` 在设备上临时创建/删除 map-local 规则（5.4）。
8. ~~确认设备确实只允许 loopback MCP，且端口转发由授权测试者建立（5.14）~~：旧内嵌 MCP 已退役；当前 8-tool mihomo MCP 由 `90-mcp-device.ps1` 自动验证。

## 与审计的关系

- 这些条目在获得设备证据前保持 `unverified`；本工具不会把 `blocked`、主机测试或 HAP 构建结果写入通过。
- 通过证据应保留在 `build/device-test/`（已忽略），只提交状态、计数、哈希与步骤说明。

## R4 执行单：无设备阻塞与解锁步骤（2026-12-11）

> **当前版本策略（2026-12-12 更新）**：**API 26 是编译、目标和验收基线；API 20–25 是向下兼容范围，最低 HarmonyOS 6.0 / API 20；API 27+ 是向上适配范围。** API 20/21/22 已完成完整 native HAP 编译和 ArkTS 高版本警告检查，但没有对应旧 SDK/真机运行证据。以下“API 26 才继续”是 R4 当时的历史执行条件，不再是新的版本门槛。API 20–25 设备可按本矩阵验收，结果必须按实际 API 单独记录，不能沿用 API 26 的通过结论；API 27+ 设备还需先完成对应 SDK 的适配与行为评审。

**状态：`blocked: no authorized device`。** 实测 `<SDK>/default/openharmony/toolchains/hdc.exe list targets` 输出 `[Empty]`（退出码 0 不代表有设备）；`python tool/device_acceptance.py --dry-run` 退出 2，报告 `{"blocked": 11}`，最新 JSON 在 `build/device-test/2026-12-11/`。没有安装 APK/HAP、没有操作 VPN、CA 或设备数据；审计 `unverified=11` 不变。

### 需要用户提供/授权

1. 一台 API 26（`targetAPIVersion=260000026`，`minAPIVersion=60000020`）的 HarmonyOS 设备、可用 USB 线与开发者模式/USB 调试授权。
2. 明确允许安装测试 HAP、创建/停止 VPN、安装并信任**测试 CA**、建立 hdc 端口转发；5.16 还需要可恢复的旧数据副本与覆盖安装许可。
3. 测试期间保持解锁、不休眠；5.6 需要允许 VPN 后台运行至少 10 分钟并观察系统取消。

### 解锁后的固定顺序与命令

当前解锁设备可以是 API 20–24 或 26；必须按设备实际 API 选择对应 HAP，不得再沿用“低于 26 全部 blocked”的旧条件。API 25/27+ 没有已验证映射或适配结论，单独标记。先把实际 `hdc`、target、型号、系统版本、API 写入 `build/device-test/preflight-r4.json`（脱敏，不含 token/证书/正文）：

```powershell
$hdc = 'D:\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
& $hdc list targets
& $hdc -t <target> shell param get const.product.model
& $hdc -t <target> shell param get const.ohos.apiversion
# 只有 target 非空且 API 属于已验证范围才继续；否则对应项保持 blocked。
python tool/device_acceptance.py --hdc $hdc --device <target> `
  --manual build/device-test/manual-r4.json

# 安装与日志示例；HAP 必须与设备 API、构建哈希匹配。
& $hdc -t <target> install -r <signed.hap>
& $hdc -t <target> shell hilog -r
# 复现后导出到 build/device-test/<case>-hilog.txt，再脱敏掉正文、Cookie、token、证书与地址。
& $hdc -t <target> shell hilog -x > build/device-test/<case>-hilog.txt
```

按依赖顺序执行：5.1 → 5.3 → 5.2 → 5.4 → 5.5 → 5.6 → 5.7 → 5.10 → 5.13 → 5.14 → 5.16。某项前置不满足记 `blocked` 并跳到下一项；环境问题（弹窗未完成、休眠、断连）记 `inconclusive`，产品错误记 `fail`，不得用重跑掩盖不稳定。

每项证据必须含：case id、时间戳、构建提交与 HAP SHA-256、前置条件、执行命令/人工步骤、期望、实际、判定、日志/截图/录屏相对路径、脱敏说明。截图命名 `5.x-<step>-<timestamp>.png`；录屏同理。`build/device-test/` 已忽略，只把报告 JSON 的哈希与判定摘要写入 `review.md`。

### API 26 观测点与回滚

- 5.1：`createVpnObserver().onAuthorizationResult` 区分“用户拒绝授权”和真正启动失败；拒绝记 inconclusive/用户决定，不记产品 fail。快速重启后确认旧 tun fd/session 不串流。另需回归 2026-12-12 的 `THREAD_BLOCK_6S`：隧道建立后保持前台并触发空闲 GC（切换页面、输入、等待），连续启停 ≥5 次，确认 `hilog` 中 `NETMANAGER_EXT: finalize VpnObserver` 不再出现在主线程、无 `THREAD_BLOCK_3S/6S`，且每次会话复用同一观察者；出现任一卡死记 fail 并附 `appfreeze` 报告。
- 5.2/5.6：验收人员可使用设备系统已有的网络诊断工具辅助确认流量接管与恢复；本轮没有在应用内新增 `getSystemNetPortStates()`、`queryTraceRoute()` 页面或调用，不将其记为已适配功能。
- 5.4/5.7：优先 `@ohos.UiTest` 的笔/键/速度参数和显式等待，不用固定 sleep 猜状态。
- 5.10：验证系统保存面板保存与取消；取消不得显示成功或留下暂存文件。
- 5.16：只在数据副本上覆盖安装；失败时按备份恢复，不删除用户数据。

**审计边界**：即使设备证据通过，也不得手改 `tool/audit_coverage.py` 或 `unverified`；先在 `review.md` 记录“该项已验收”，等代码/审计映射同步后由工具更新。当前 11 项全部 blocked，不是 pass。

## R6 外部条件执行单（2026-12-13，`blocked: no authorized device`）

实测 `<SDK>/default/openharmony/toolchains/hdc.exe list targets` 输出 `[Empty]`。`python tool/device_acceptance.py --list` 仍列出 5.1/5.2/5.3/5.4/5.5/5.6/5.7/5.10/5.13/5.14/5.16 共 11 项；`--dry-run --only 5.4,5.14 --out build/device-test/dryrun-r6.json` 退出 2，JSON 为 `blocked:2`、`device.available:false`、`deviceConclusion:not_verified`。dry-run 没有安装 HAP、启动 VPN、创建规则或建立端口转发。

解锁时仍按每项既有“前置 / 步骤 / 通过标准 / inconclusive / 清理”执行，并在报告中增加 R6 低版本前置门结果。证据必须包含：target、型号、系统 API、HAP SHA-256、源码提交、签名包类型（只记录 debug/release 结论，不导出或打印证书/私钥/profile 内容）、实际步骤、判定、脱敏日志/截图和清理结果。API 20–21 必须额外记录自环保护，API 20–24 必须记录原生库加载与符号相关崩溃检查；API 25 等映射确认后再选包，API 27+ 先完成前向适配。

**与 R4/R5 的差异**：设备从“曾用于 API 26 特性验证”变为当前未连接；本轮没有新增真机结论，也没有减少 `unverified=11`。此前 API 26 材质/单入口/键盘验证仅覆盖各自场景，不等于上述 11 项全部通过。

---

# R7 未覆盖项补测计划（2026-12-13）

本计划承接 R6 真机专项，不把已有“自动子集 PASS”扩大为整项验收。每轮先记录：提交 SHA、HAP SHA-256、Debug/Release 与签名类型、设备型号/API/系统版本、MCP 工具数、`redactContent` 原值、规则/host/VPN/端口转发初始状态。证据统一写入 `build/device-test/r7/<case>-api<API>-<timestamp>.json`，只保留状态、计数、布尔断言、哈希和脱敏截图/日志；不得保存 token、Authorization、Cookie、私钥、完整正文或生成代码中的秘密。

**总退出原则**：每个缺口最终必须落到 `pass / fail / blocked / inconclusive / not reachable in production` 之一。环境缺失写 `blocked`，用户操作或外部网络干扰写 `inconclusive`，产品断言失败写 `fail`；不得通过重跑覆盖首次失败，也不得手改 `unverified`。

## P0：先恢复可信的 VPN 启停基线（建议最先执行）

对应 **5.1** 与 R6 的 `vpn_state_mismatch`。当前仅有一次启动成功和最终停止证据，连续 stop→restart→stop 出现状态不匹配，因此不能验收“快速重启/状态一致/无残留”。

1. 重启手机后只运行本项，避免其他规则和端口转发干扰。
2. 记录初始 `running`、`:vpn` PID、UI 状态和是否存在 `vpn-tun`；执行 5 组“启动→运行→停止”，其中第 3 组在启动后立即切后台再回前台，第 5 组连续快速停止/重启一次。
3. 每次同时核对 MCP `get_proxy_status.running`、UI 文案、扩展进程、`NetworkVpnManager`/`VpnTunnel` 日志和实际抓包请求；等待以状态事件为准，不用固定长 sleep 代替断言。
4. 通过标准：无 `vpn_state_mismatch`、无 2203002/2200003、无残留扩展/tun，UI 与原生状态一致，错误启动能在超时内进入可重试状态，原 VPN 状态恢复。
5. 若复现 mismatch：保留完整时间线和提交/HAP，转为产品缺陷；不要靠 force-stop 或重启手机掩盖。若授权弹窗、用户切 VPN、USB 断连，则记 `inconclusive`。
6. 清理：停止本次会话，仅当测试前已运行才恢复运行；移除本次 fport，不清空记录。

## P1：补齐 MCP 流量边界与工具覆盖

### P1-A：真实上游响应头与正文边界

在当前 API 26 设备上，通过 `hdc reverse` 连接授权的本机测试源站，准备仅含合成数据的 `/headers`、`/text`、`/binary`、`/large-65537`、`/utf8-split` 端点。先确认请求确实经过设备代理/TUN，再测试；不要使用真实业务站点或用户已有抓包。

| 子项 | 操作与断言 | 通过标准 |
| --- | --- | --- |
| 真实请求/响应头 | 请求带固定 `X-Mcp-Verify`、重复头、单引号值；源站返回 `X-Origin-Test` 与重复响应头 | 保护关闭时详情请求/响应头名称和值正确，重复头不丢失；重新开启保护后均为空或按既有递归策略脱敏 |
| 大文本截断 | 发送 65537 字节文本 | `bodyBytes=65536`、`bodyTotalBytes=65537`、`bodyTruncated=true`、`bodyStatus=truncated`；生成代码明确不完整 |
| UTF-8 边界 | 让多字节字符恰好跨越 64 KiB 截断点 | 不输出非法 UTF-8；仅丢弃不完整尾字符，`bodyBytes` 与状态如实记录 |
| 二进制/NUL | 发送含 NUL、`0xFE/0xFF` 的正文 | `bodyStatus=binary_body_omitted`、不生成 `--data` 文本；`get_flow_body` 仍以 base64 返回原始字节并可哈希比对 |
| 无 body / body 元数据缺失 | 对无请求体记录导出；用可控测试替身验证 metadata 缺失分支 | 分别返回 `absent`、`body_meta_missing`，不得生成看似完整的正文；真实设备无法制造缺失元数据时，该分支保留主机覆盖并注明 |
| released | 先追踪 `CaptureIndex::Release()` 的真实生产调用路径 | 若存在可达操作，验证详情/body/export 按现有语义拒绝；**当前检索未发现生产调用点，不能虚构触发方式**。若无可达路径，标记 `not reachable in production`，或另行批准增加仅测试构建的调试入口 |

每次只对合成记录临时关闭 `redactContent`，结束立即恢复原值并再次读取详情确认。测试源站、reverse 和 fport 全部清理。

### P1-B：43 个工具按风险分组补全

不建议在真实用户库上一次性盲目调用。先导出/备份测试数据或使用隔离测试 SupportRoot；每组前后用 `list_rules`、`list_hosts` 和 UI 对应列表核对，只按唯一 URL/name/pattern/index 清理。

| 组 | 待补工具 | 验证方式与通过标准 |
| --- | --- | --- |
| 规则完整往返 | `create_breakpoint`、`update_breakpoint`、`remove_breakpoint`、`create_redirect`、`update_redirect`、`update_map_local`、`set_hosts_enabled` | 每类使用唯一临时项，覆盖创建、读取/更新、启用/禁用、删除；索引漂移时按唯一 URL 重新定位，最终数量和全局 enabled 恢复。真实断点暂停/放行另在 5.5 验证 |
| 收藏与历史 | `add_favorite`、`list_histories` | 对合成 record 添加收藏，在 UI 核对后经 UI 删除（当前没有对应 MCP 删除工具）；历史列表核对 offset/limit/generation，只读，不删除归档 |
| SSL/代理/抓包状态 | `get_ssl_proxying_list`、`enable_ssl_proxying`、`set_system_proxy`、`toggle_recording` | 先记录原值；只对测试规则或合成域名启用/禁用，验证实际返回与 UI/原生状态。若产品明确为 VPN 托管且返回 `system_proxy_is_vpn_managed`，按该既有契约判定，不把“不能设置”误记为失败；结束恢复原状态 |
| 请求发送/重放 | `send_request`、`replay_flow` | `send_request` 先验证 loopback 被 `blocked_address` 拒绝；成功路径使用用户授权的公网 HTTPS 测试端点（public-only），不得为绕过限制改用私网。`replay_flow` 对本地测试源站执行并核对状态/正文；两者都必须 `confirm:true`，结束不保留 replay 临时项 |
| 破坏性行为 | `clear_session`、token 轮换（UI） | `clear_session` 只在隔离数据集或用户明确批准后验证“无 confirm 拒绝 + confirm 仅清当前会话”；当前真实库有 5 条记录，禁止直接清空。token 轮换会使现有客户端失效，仅在用户明确要求时于 UI 执行并立即更新测试客户端，测后恢复可用连接 |

### P1-B2：43 工具覆盖对账索引

“已过”表示 R6 已有真机正向/边界证据，但不代表所有参数组合；“待补”按 P1-A/P1-B/P1-C 执行。后续每轮只更新本表状态，不删除历史证据。

| 状态 | 工具 |
| --- | --- |
| 已过（待补参数矩阵） | `get_proxy_status`、`list_rules`、`list_hosts`、`get_rewrite_detail`、`get_script_detail`、`get_script_template`、`get_certificate_status`、`list_histories`、`list_flows`、`search_flows`、`get_flow_detail`、`get_flow_body`、`export_flow_curl`、`generate_code`、`create_block`、`update_block`、`remove_block`、`create_rewrite`、`update_rewrite`、`remove_rewrite_rule`、`create_script`、`update_script`、`remove_script`、`add_host`、`remove_host`、`create_map_local`、`remove_map_rule`、`toggle_recording` |
| 待补：流帧/生命周期 | `get_flow_messages`：准备 SSE/WebSocket 合成记录，验证 start/count、默认拒绝、保护关闭后读取、释放/重启后的错误；与 5.7 同步 |
| 待补：规则往返 | `create_breakpoint`、`update_breakpoint`、`remove_breakpoint`、`create_redirect`、`update_redirect`、`update_map_local`、`set_hosts_enabled` |
| 待补：证书/代理状态 | `get_ssl_proxying_list`、`enable_ssl_proxying`、`set_system_proxy` |
| 待补：收藏/历史写入 | `add_favorite`（list_histories 已过；收藏删除走 UI） |
| 待补：受控外部动作 | `send_request`、`replay_flow` |
| 待补：隔离数据/明确批准 | `clear_session` |

每个工具至少记录：正常路径 1 条、必要确认/权限拒绝 1 条、无效 id/参数 1 条；只读工具不制造写入，破坏性工具不得在真实用户数据上试错。

### P1-C：完整 5.14 的剩余部分

1. **审计内容**：通过 `hdc shell -b com.aquascope.app cat data/storage/el2/base/files/mcp-audit.jsonl` 在设备侧统计本次 tool/outcome；报告只记录条数和布尔断言：不含 token、Authorization、Cookie、正文和完整参数。不要把审计原文复制进对话或仓库。
2. **远程边界**：确认 MCP 仅监听 loopback；从另一台同局域网设备/主机对设备 LAN IP 的 9127 做一次受控连接尝试，应不可达。不得扫描端口或暴露到公网；临时 fport 只绑定测试主机并在 finally 删除。
3. **确认与限流**：连续错误 token 达到阈值后验证 429 与过期恢复；不要影响用户已有 token。`send_request`/`clear_session` 无确认拒绝已覆盖，确认后的成功路径按 P1-B 的隔离条件执行。
4. **UI 与生命周期**：MCP 页面启动/停止、端口非法值、保护开关、复制/轮换分别验证；后台轮询期间发一个只读 `platformCommand`，确认命令回执与后台 MCP 分发不中断。

## P2：需要人工配合的设备矩阵项

每项沿用矩阵中“前置 / 步骤 / 通过 / inconclusive / 清理”，以下是一轮可执行安排：

| 项目 | 需准备 | 本轮关键动作与证据 |
| --- | --- | --- |
| 5.2 TUN 字节一致性 | USB reverse、授权本地源站、1 KiB/1 MiB 二进制样本 | 分别经 TUN 与 HTTP 代理上传/下载；比对线路字节、body store、get_body base64 与导出 SHA-256；保存 HTTP/2 逐流记录。DNS/源站异常或无法确认路径记 inconclusive |
| 5.3 CA/mTLS | 用户安装并信任测试 CA、测试站点和客户端证书 | 未信任失败、信任后成功、证书选择/取消、CA 导入/导出；只记录错误码和是否泄露私钥。不得使用真实生产证书 |
| 5.5 断点 | 可重复合成请求、用户操作断点页面 | 请求/响应断点各执行修改、放行、丢弃、取消；核对线路与索引一致、超时和迟到决定不影响新请求；恢复全局开关并清理 pending |
| 5.6 后台与系统取消 | 至少 10 分钟、固定 `/ping`、允许后台运行 | 退后台持续采样，记录扩展/进程/状态；再测试系统取消与恢复。用户清理后台、切换 VPN 或 USB 断连只能记 inconclusive |
| 5.7 详情/HEX/TEXT/流帧 | HTTP、二进制、SSE、WebSocket 合成记录 | 切换 headers/body/tree/messages、TEXT/HEX、offset 翻页、离开重进和迟到响应；核对页边界、截断提示、旧响应不覆盖新详情。不要用 P1 的 MCP 断言替代 UI 手势与渲染证据 |
| 5.10 导出与系统面板 | 含合成敏感头的记录、可写保存目录 | HAR、正文、zip（若提供）分别保存与取消；核对解析、哈希、脱敏、临时文件清理和取消无成功提示 |
| 5.13 工具箱/脚本/二维码/分享 | 固定输入向量、无外网脚本、用户识别分享目标 | JSON/编码/AES/时间对照固定向量；脚本正常、超时、取消后可再运行；二维码和系统分享取消/成功各一次；验证受保护路径不可读 |
| 5.16 旧数据迁移 | 可恢复的旧 `flutter.` 前缀数据副本、StringList 样例、允许覆盖安装的同签名包 | 先备份，再覆盖安装、重启、核对 22 路径/规则/历史/收藏与未知字段；在 UI 和 MCP 各做一次新写入并重启复读。失败按备份恢复，不在唯一生产数据上试验 |
| 5.14 整项 | P1-C 完成 | 汇总自动子集、远程边界、审计、UI 与生命周期证据后，才可在人工报告中给出整项 pass/fail |

人工记录可按 `tool/device_acceptance.py --manual` 的现有格式提供：每个 case id 对应 `status/reason/observations`，再运行：

```powershell
python tool/device_acceptance.py --hdc "<SDK>\default\openharmony\toolchains\hdc.exe" `
  --device 5MT0226331013880 --manual build/device-test/r7/manual.json `
  --only 5.1,5.2,5.3,5.5,5.6,5.7,5.10,5.13,5.14,5.16 `
  --out build/device-test/r7/manual-summary.json
```

## P3：API 20–24、API 25/27+ 与发布外部条件

1. **逐档设备验证**：每台设备记录实际 API，安装与该 API 匹配且经授权签名的测试 HAP。现有兼容包由 API 26 SDK 降版本构建，**不能标成旧 SDK 编译或旧系统已验证**。
   - API 20/21：优先验证无 `protectProcessNet` 时的自身包名过滤、TCP/UDP 无回环、启停后无残留。
   - API 22：验证 `protectProcessNet` 实际调用和失败回退；API 23/24 同时核对 socket fd 路径。
   - API 20–24：安装后先检查 4 个原生库加载、VPN 启动、TLS、QuickJS、zstd/brotli、历史写入和 `hilog` 动态链接错误；再抽跑 5.1、5.2、5.4、5.7、5.14、5.16。
   - 若出现符号缺失或原生崩溃，保留 `.so`、未定义符号与崩溃栈对应关系，判 `fail`；需要旧 sysroot 重新链接时另立构建任务。
2. **API 25**：仍保持 `blocked: official mapping unconfirmed`；取得权威 `x.y.z(25)` 映射后才允许 `-Api 25` 构建，再重复上述验证，不得从 24 推断。
3. **API 27+**：当前无 SDK/设备结论。先完成 `.d.ts`、行为变更、NDK、VPN/窗口/后台/证书差异评审，再按前向适配矩阵执行，不能写“全兼容”。
4. **发布条件**：自托管 runner 完成一次成功和两次受控失败运行；ASan/UBSan/libFuzzer 在具备运行库的环境执行；AGC 发布证书/profile、release 签名候选包 `verify-app`、市场截图/隐私政策/权限说明分别留证。它们不属于当前 API 26 手机可独立完成的项目，继续标 `blocked`，不得写成设备验证通过。

## 建议执行顺序与完成定义

1. **第 1 轮（无需人工）**：P0 的 mismatch 定位 → P1-A 测试源站与边界 → P1-C 审计/远程边界。
2. **第 2 轮（隔离数据）**：P1-B 规则、SSL/代理、replay/send；`clear_session` 必须等隔离数据集就绪。
3. **第 3 轮（人工配合）**：5.2、5.3、5.5、5.6、5.7、5.10、5.13、5.16，按用户可用时间拆分，不必一次完成。
4. **第 4 轮（外部设备）**：API 20–24 逐档；25/27+ 与 runner/sanitizer/发布材料保持独立阻塞清单。

只有当每项都有明确最终状态、清理复核和脱敏证据，且 `review.md` 已追加实际结果，才称为“未覆盖项已收口”。即使全部主机和 API 26 测试通过，也不自动减少 `unverified=11`；审计映射更新必须另行核对。

---

# R8 代码侧判定与设备待验证项（2026-12-14）

## 消息分页语义（对应 R7P4-57-2）

详情页消息标签的“上一页/下一页”**已接线**：`NativeRequestDetail.ets` 的 `frameOffset` 以 25 条为一页，上一页取 `max(0, offset-25)`，下一页取 `frames.next`，按钮 enabled 分别由 `offset>0` 与 `next<total` 控制。中间文本是 `${frames.next} / ${frames.total}`，即“本页结束下标 / 总帧数”，**不是当前页码 / 总页数**。

因此 8 条帧时点击翻页无变化符合当前数据量（只有 1 页），不是“分页未接线”。若产品希望显示“1/1 页”，属于 UI 文案调整，需另行实施与三语验证；本轮不改。真机若观察到按钮在应禁用时仍可点击，需单独按渲染/ enabled 状态取证。

## 5.10 已保存文件字节比对的可行路径

系统保存选择器只授权用户选中的文件，`hdc shell` 直接读取 `/storage/media/100/local/files` 会被拒绝。下一轮设备执行按以下顺序取证，不要把“无法读取”写成通过：

1. 优先在应用内导出到 `context.filesDir/exports/`（或既有 `exports/` 目录），用 `hdc file recv` 从应用沙箱可读路径取回，再与源站正文/`get_flow_body` 重组结果比对 SHA-256；该路径验证导出器字节，不验证系统选择器授权后的落盘副本。
2. 若必须验证用户通过选择器保存的那份文件，在应用内通过 picker 返回的 URI 重新以读模式打开并计算哈希（可在导出完成后增加一次性“校验已保存文件”调试动作，或用现有测试入口），不要依赖 `hdc shell` 直接读媒体库。
3. 两条路径都不可行时，5.10 保持 `inconclusive` 并记录具体权限错误；不得用“保存面板出现且 Toast 成功”替代字节比对。

## 5.6 后台 MCP 命令：代码修复已落地，设备仍 blocked

代码侧已做三项改动，但**尚无设备证据**，5.6 不因此转为 pass：

1. MCP 运行期间持有独立的 `DATA_TRANSFER` 所有者句柄，与 VPN 句柄共存，最后一个释放才停止系统后台任务；
2. 原生产生 `platformCommand` 时通过 N-API TSFN 主动推送，快照 2 s 轮询保留为兜底，ArkTS 按命令 id 去重；
3. 30 s 未收到回执改为 `platform_state_unconfirmed`，请求保持 pending，迟到回执仍接受；客户端必须先 `get_proxy_status` 再决定是否重试。

设备恢复后需重新执行“后台连续 5 次只读 + 2 轮启停 + 10 分钟持续采样”，并记录系统是否仍冻结进程或取消连续任务。主机与 ArkTS 组件测试不能替代该结论。

---

# R7 P5 实执行记录（2026-12-13，API 26 / SGT-AL10 / 7.0.0.130）

本轮按上文 P2 的前置记录要求执行 **5.2 / 5.7 / 5.10** 三项。产物集中在 `build/device-test/r7-p4/`：`preflight.json`（提交 `be36503`、Debug HAP SHA-256、设备/API/系统、43 工具、`redactContent` 原值、规则/hosts/VPN/转发初始状态）、逐项 `case-5.2.json` / `case-5.7.json` / `case-5.10.json`、`manual.json`、`acceptance-summary.json` 与仅含合成数据的 UI 截图。`tool/device_acceptance.py --only 5.2,5.7,5.10` 输出 **fail 1 / inconclusive 2**，`deviceConclusion: not_verified`、`hostOnly: true`，未改 `unverified`。

| 项目 | 最终状态 | 已确认 | 未确认 / 缺陷 |
| --- | --- | --- | --- |
| 5.2 | **inconclusive** | HTTP 代理入口 4/4（1 KiB/1 MiB 上传下载）：线路 SHA-256 == 源站头 == 详情头 == `get_flow_body` 分页重组哈希；二进制导出 `binary_body_omitted` 且 `bodyTotalBytes` 如实 | TUN 入口公网请求止于 502（无头），TUN 字节一致性、TLS h2 逐流记录、完成的上游响应均未确认。临时 `hosts.json` 映射导致原生后端未启动，该探针立即还原并排除在判定外，不重跑覆盖 |
| 5.7 | **fail** | 手势切换头部/正文/JSON/消息、请求/响应、自动/TEXT/HEX/JSON；HEX 转储正确；SSE 消息页 8 帧；离开重进新详情正确；无永久 loading | **R7P4-57-1**：100 KiB 正文标签渲染原始错误码 `native_dispatch_failed`、`0-0 / 0 B`、正文空（同页 90 B 正常），违反"不得把原始错误码直接抛到 UI"，大正文页边界/截断提示无法验证。观察项：消息标签翻页按钮无响应（不判失败） |
| 5.10 | **inconclusive** | 系统面板取消显示「已取消」且无成功提示、确认显示「已保存」；Download 项数 38→39（`body.bin`）→40（`capture.har`）；`files/exports/` 前后均空；HAR 中 `Authorization`/`Cookie` 遮蔽为 `***`；UI 无 zip 导出入口 | 系统选择器只授予所选文件权限，已保存文件字节/SHA-256/可解析性无法与源比对；URL userinfo 脱敏未构造样例；自定义 `X-Aq-Secret` 明文保留属既有固定名单策略边界，不记回归 |

后续待办（不覆盖首次失败证据）：

1. ~~修复 R7P4-57-1 后单独重跑 5.7 的大正文与页边界子项，保留原 `5.7-15-large-body-p1.jpeg` 失败证据。~~ **2026-12-13 已完成，见下方「R7 P6 修复与复验」；首次失败证据原样保留。**
2. TUN 入口字节一致性与 TLS h2 逐流记录需**可确认路径**的受控源站；不得再用导致后端不启动的 hosts 映射方式。
3. 5.10 需提供可读取的保存目标或授权导出通道，才能完成哈希/解析比对与 URL userinfo 脱敏验证。
4. 其余 5.3 / 5.5 / 5.6 / 5.13 / 5.16 / 5.14 与 P0 / P1-B / P3 仍按上文计划未执行；`unverified=11` 不降。

清理复核：抓包停止，`ui_config.json` 还原 `enabled=false, redactContent=true`，`hosts.json` 还原，`fport ls` 为 `[Empty]`（该 hdc 版本 `fport ls` 同时列出正向/反向任务），设备 9127/9099/18080 无 LISTEN、无 `vpn-tun` 与 `:vpn` 进程，主机测试源站进程已结束，`files/exports/` 为空。

---

# R7 P6 修复与复验（2026-12-13，R7P4-57-1）

**根因**：`AppServices::LooksBinary()` 只看前 256 字节的 NUL；合成样本首个 NUL 在第 408 字节并含非法 UTF-8 字节，auto 模式判为文本，原始二进制进入 JSON 字符串，经 N-API UTF-8 转换后 ArkTS `JSON.parse` 失败，`NativeCore.invoke` 返回 `native_dispatch_failed` 且该码未本地化，最终把原始错误码显示到 UI。

**修复**：`app_services.cpp`（整页 `codec::IsValidUtf8` + 控制字符检测；显式 TEXT/JSON 对二进制降级 hex；末尾 UTF-8 守卫）、`json_value.cpp`（`SerializeString` 校验 UTF-8 序列并转义游离高字节）、`NativeUiErrors.ets`（三个 N-API 边界码本地化）与三份 `string.json` 资源。变异验证（退回旧判定 → 新用例失败 → 恢复通过）、CI 门禁 `build/ci-r7-fix.log` 退出 0（CTest 65/65、Node 191/191、Debug/Release HAP 通过、`blocking=0`、契约与审计计数不变）。

**真机复验**（`build/device-test/r7-p5/case-5.7-fix.json`，7 张截图，新 Debug HAP `6f2144aa…`）：100 KiB 记录在 auto 模式显示 hex 转储与 `0–4096 / 102400 B`，无错误码；「下一页」生效为 `4096–8192 / 102400 B`（hex 偏移 `00001000`）；TEXT / HEX / JSON 显式模式均安全显示 hex，不再出现 `native_dispatch_failed` 或 `invalid_json`。

**状态**：R7P4-57-1 判为 **fixed_and_reverified**，覆盖大正文、TEXT/HEX/JSON、页边界与 offset 翻页子项。按"不覆盖首次失败"原则，P4 的 fail 证据与 `acceptance-summary.json` 的 fail 1 / inconclusive 2 保留不变；迟到响应、消息标签翻页观察项未重测，**5.7 整项不重新宣布 pass**，5.2 / 5.10 仍为 inconclusive。设备与主机清理复核同 P5 标准全绿。

---

## R16 Surge 兼容层设备验收执行单（2026-12-16，`blocked: no authorized device`）

状态：**等设备**。本轮 `hdc list targets` 未执行（无授权设备、会话 PATH 无 `hdc`），`python tool/device_acceptance.py --list` 的 11 项仍为 `unverified`，本文件不改变审计计数，也不含任何设备结论。

### 前置条件

1. 已授权设备（API 20–26，优先 API 26 Release 基线），`hdc list targets` 非 `[Empty]`。
2. 已安装本轮 Debug HAP（`build/native-delivery/Debug/entry-default-signed.hap`），记录其 SHA-256。
3. 设备时间与主机一致；主机侧有可用 HTTP 服务（用于验证 rewrite/map-local/脚本改写）。
4. 客户端已信任本机 CA（仅 `[MITM]` 用例需要），并记录信任状态。
5. 记录初始状态：`ui_config.json` 的 `enabled`/`redactContent`、`hosts.json` 是否存在、`request_surge.json`/`request_plugin.json` 是否存在、`hdc fport ls` 输出。

### 固定顺序

1. **导入与短路**：用 MCP `create_plugin` 提交一个含 `[Rule]` + 插件的模块（REJECT 规则 + `http-request` 脚本），`setConfig` 打开 `plugin` 类，`list_rules` 确认 `plugins` 与 `surgeRules` 计数。
2. **REJECT 短路**：在设备浏览器访问被 REJECT 的域名，判定点为"连接被拒绝且抓包列表出现该请求"，而不是 DNS 失败。
3. **头部阶段（HTTP/1.1）**：模块脚本 `requires-body=false`，访问一个会上传正文的页面；断言脚本在正文上传前返回（页面立刻得到合成响应），且 `[Map Local]` 内嵌文件路径直接返回模块内正文。
4. **头部阶段（HTTP/2）**：访问 h2 站点，脚本返回 `status:418`；断言响应在页面上传完成前出现，且同一页面上的第二个请求仍能完成（连接未被拖死）。
5. **正文替换**：模块脚本在头部阶段返回 `body`，上游换成记录端；断言上游收到替换正文与重算后的 `Content-Length`，HTTP/1.1 同连接第二个请求仍被服务。
6. **`requires-body=true` 守卫**：对无正文请求只发声明，断言脚本被跳过且 trace 出现 `surge-plugin:requires-body-skip:<plugin>`。
7. **`[MITM]` 加入解密**：模块声明 `[MITM]` 主机，`get_ssl_proxying_list` 的 `moduleMitmHostnames` 含之；实际访问该主机，断言出现解密后的请求详情；再用用户黑名单排除同一主机，断言回到原始 TLS 透传。
8. **沙箱与出站拒绝**：模块脚本读 `../../ca.key`、`bodies/`、`history/`，断言 `File` 返回错误而不是内容；脚本 `$httpClient.get('http://…')` 与私网地址断言 `insecure_fetch_scheme`/`blocked_address`。

### 判定

- 每步只能落到 `pass / fail / blocked / inconclusive / not reachable in production`。
- 允许写 `fail`；不得因"主机用例通过"写成设备 `pass`。
- HTTP/2 流控归还（第 4 步的"连接未被拖死"）是设备上唯一能验的部分；主机侧已有确定性用例 `PRODUCTION.protocol`，设备不通过即视为生产集成未达成。

### 证据格式

`build/device-test/r16/<case>-api<API>-<timestamp>.json`：只保留状态、计数、布尔断言、HAP SHA-256、提交 SHA、设备型号/API、脱敏截图与日志；不得保存 token、Cookie、完整正文、私钥或代码中的秘密。每个用例附"初始状态 / 实际步骤 / 判定 / 清理结果"。

### 清理与回滚

1. 关闭抓包与 VPN；`ui_config.json` 还原 `enabled=false, redactContent=true`。
2. 删除本轮导入的 `request_surge.json`/`request_plugin.json` 或恢复导入前字节；确认 `hosts.json` 复原。
3. `hdc fport ls` 清空（正/反向都清），确认 9127/9099/18080 无 LISTEN、无 `vpn-tun` 与 `:vpn` 进程。
4. 若第 7 步改过黑名单，恢复原值并重新导出 `get_ssl_proxying_list` 记录。
