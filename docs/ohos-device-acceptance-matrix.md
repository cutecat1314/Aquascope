# 鸿蒙设备验收矩阵

本矩阵把《需求追踪》中的 11 项“未验证”条目变成可执行验收步骤。它只记录证据，不改变 `tool/audit_coverage.py` 的判定：在没有授权设备和新证据之前，审计中的 `unverified` 仍是 11 项。

验收入口：[tool/device_acceptance.py](../tool/device_acceptance.py)。脚本不会因为主机测试通过或 HAP 构建成功就输出 `pass`；没有设备时全部为 `blocked`。

## 分级

| 级别 | 含义 | 本矩阵条目 |
| --- | --- | --- |
| `auto` | 脚本可在授权设备上创建并清理唯一临时状态 | 5.4 |
| `semi` | 脚本负责连接与断言，需要人先准备环境/操作页面 | 5.1、5.2、5.7、5.13、5.14 |
| `manual` | 依赖系统面板、系统证书信任、后台策略或人工判断，只能提交人工记录 | 5.3、5.5、5.6、5.10、5.16 |

`5.14` 的 MCP 鉴权/确认/默认脱敏子项由 `--automated` 执行；其余远程与界面部分仍需人工确认。`5.4` 仅在 `--automated` 且用户授权临时规则时执行。

## 运行方式

```powershell
# 只列出条目，不接触设备
python tool/device_acceptance.py --list

# 校验选择、证据与清理计划；不调用 hdc
python tool/device_acceptance.py --dry-run --only 5.4,5.14 --out build/device-test/dryrun.json

# 授权设备上执行可自动化子集（5.4 会临时创建并删除一条 map-local 规则）
python tool/device_acceptance.py --hdc "D:\Appdata\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe" `
  --device <target> --automated --only 5.4,5.14

# 人工执行其余条目后提交脱敏记录
python tool/device_acceptance.py --hdc <hdc> --device <target> --manual build/device-test/manual.json
```

退出码：`0` 全部 `pass`；`2` 存在 `blocked`/`inconclusive` 或调用参数错误（证据不完整）；`1` 存在断言失败（产品失败）。报告只写入被忽略的 `build/device-test/`，键名与文本模式会递归脱敏。

## 条目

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

### 5.14 MCP、鉴权、确认与远程边界（semi，`--automated` 覆盖 MCP 子项）

- 前置：MCP 仅 loopback；通过 hdc fport 或受控转发访问；token 只在进程内存；使用合成参数。
- 步骤：无 token 与错误 token 请求；`tools/list` 计数；无 `confirm` 的破坏性工具；默认 body 读取；审计内容；远程边界人工确认。
- 通过：401/限流生效；工具数 43 且 `confirmationRequired` 齐全；无确认的 `send_request`/`clear_session` 被拒绝；`get_flow_body` 返回 `raw_content_redacted`；审计不含 token；loopback 之外不可直接访问；`remote_url` 不被当成已实现更新。
- inconclusive：转发断开、设备休眠、token 无法由授权测试者取得或网络策略阻止反向连接。
- 清理：移除 fport；不轮换用户 token（除非用户明确要求）；不执行 `clear_session`。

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
8. 确认设备确实只允许 loopback MCP，且端口转发由授权测试者建立（5.14）。

## 与审计的关系

- 这些条目在获得设备证据前保持 `unverified`；本工具不会把 `blocked`、主机测试或 HAP 构建结果写入通过。
- 通过证据应保留在 `build/device-test/`（已忽略），只提交状态、计数、哈希与步骤说明。

## R4 执行单：无设备阻塞与解锁步骤（2026-12-11）

> **当前版本策略（2026-12-12 更新）**：**API 26 是编译、目标和验收基线；API 20–25 是向下兼容范围，最低 HarmonyOS 6.0 / API 20；API 27+ 是向上适配范围。** API 20/21/22 已完成完整 native HAP 编译和 ArkTS 高版本警告检查，但没有对应旧 SDK/真机运行证据。以下“API 26 才继续”是 R4 当时的历史执行条件，不再是新的版本门槛。API 20–25 设备可按本矩阵验收，结果必须按实际 API 单独记录，不能沿用 API 26 的通过结论；API 27+ 设备还需先完成对应 SDK 的适配与行为评审。

**状态：`blocked: no authorized device`。** 实测 `<SDK>/default/openharmony/toolchains/hdc.exe list targets` 输出 `[Empty]`（退出码 0 不代表有设备）；`python tool/device_acceptance.py --dry-run` 退出 2，报告 `{"blocked": 11}`，最新 JSON 在 `build/device-test/2026-12-11/`。没有安装 APK/HAP、没有操作 VPN、CA 或设备数据；审计 `unverified=11` 不变。

### 需要用户提供/授权

1. 一台 API 26（`minAPIVersion=260001026`；当时低于 26 直接 blocked）的 HarmonyOS 设备、可用 USB 线与开发者模式/USB 调试授权。
2. 明确允许安装测试 HAP、创建/停止 VPN、安装并信任**测试 CA**、建立 hdc 端口转发；5.16 还需要可恢复的旧数据副本与覆盖安装许可。
3. 测试期间保持解锁、不休眠；5.6 需要允许 VPN 后台运行至少 10 分钟并观察系统取消。

### 解锁后的固定顺序与命令

当前解锁设备可以是 API 20–24 或 26；必须按设备实际 API 选择对应 HAP，不得再沿用“低于 26 全部 blocked”的旧条件。API 25/27+ 没有已验证映射或适配结论，单独标记。先把实际 `hdc`、target、型号、系统版本、API 写入 `build/device-test/preflight-r4.json`（脱敏，不含 token/证书/正文）：

```powershell
$hdc = 'D:\Appdata\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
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
