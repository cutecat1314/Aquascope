# Aquascope 后续规划（Plan R7）

生成日期：2026-12-13 21:10。依据：当前提交树（`be36503`）、`review.md`、`docs/`、设备实测与代码核对。
本文件回答：**现在剩下什么问题、下一步先做什么、怎么判定做完**。

---

## 一、现状

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| 代码基线 | 纯鸿蒙原生，ArkTS 85 个 `.ets` + C/C++ 161 个源文件 | `ohos/entry/src/main/ets`、`native-backend/src` |
| 版本 | SDK `26.0.0.105 / Release`，target `260000026`，`apiReleaseType=Release` | `build/ci-r6-tls.log` |
| 契约 | 23 方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径；错误码 105 | `contract_extract.py --check` 退出 0 |
| 门禁 | CTest 65/65、Node 190/190、material-policy 4/4、`blocking=0`、`CI_TOTAL 95.55 s` | `build/ci-r6-tls.log`（CI_EXIT=0） |
| Git | 工作区干净，`origin/master..master` = 0，10 个提交已推送 | `git status`、`git log` |
| 审计 | `unverified=11`、`stable_error=53`、`runtime_error=46` 未变 | `python tool/audit_coverage.py` |
| 设备 | `5MT0226331013880` 在线（API 26 Release） | `hdc list targets` |
| 真机证据 | VPN 启停 10/10 无 `vpn_state_mismatch`、无残留扩展/tun；MCP 导出与保护开关已验证 | `review.md` R7 段 |

R6 计划里的七条提示词全部完成，P0 落库已收口。**下一轮不再是"补能力"，而是"收口未定结论 + 打通验收前提"。**

---

## 二、分析：真正剩下的问题

### 2.1 安全结论未定（优先级最高，因为它可能是漏洞）

`review.md` R7 记录：从主机对 `10.18.213.203:9127` 做单次 TCP connect **成功**，但同一时刻设备 `netstat -tln` 只有 `127.0.0.1:9127 LISTEN`，且主机自身只有 `192.168.66.162`。

三个事实互相矛盾，只有三种可能：

1. 该地址不属于本机也不属于该手机（同网段另一设备/网关），探测打到了别的服务 —— 那 R7 的"远程可达"结论是误判，应撤回。
2. 手机确实在非 loopback 接口上接受了连接 —— 那是 `mcp/http_server.cpp` 的绑定限制失效，属**安全缺陷**，必须修。
3. 中间有转发（USB 网络共享、系统代理、adb/hdc 转发残留）—— 需说明转发来源，并确认匿名请求为何得到 `RemoteDisconnected` 而不是 401。

**这一条不能停在 `inconclusive`。** 它是本仓库唯一一处"可能已暴露但未定性"的安全问题，成本很低就能判定。

### 2.2 验收前提缺失：设备到测试源站不可达（阻塞多个验收项）

R7 尝试用主机临时源站验证响应头、64 KiB 截断、UTF-8 切分与二进制正文，结果：

- `hdc rport tcp:18080 tcp:18080` + 源站绑定 `127.0.0.1:18080` → 设备侧 **502 `connect_failed`**。
- 源站改绑 `0.0.0.0`、走主机 LAN `192.168.66.162:18080` → **502 `connect_timeout`**（设备在 `10.18.213.x` 网段）。

这条不解决，5.2（TUN 字节一致性）、5.7（详情/流帧）、5.10（导出）与 R6 导出能力的真机验收都无法进行。**它是当前所有设备验收的总前提，价值高于任何单点功能。**

### 2.3 产品能力断点：MCP 读不到历史归档

`HistoryCoordinator` 已有 `ReadArchivePage`、`ResolveLocator`（`capture/materialize.cpp:304,348`），UI 历史页已在用（`runtime/editor.cpp:834`），但 MCP 的 flow 工具只读当前内存索引，`list_histories` 只返回元数据。AI 助手能看到"有 3 个归档"，却打不开任何一个 —— 和 R6 修掉的"详情没有 headers"是同一类断链，底层能力齐备，只差接线。

接入方式有两种，**只有第二种不改 43 工具计数**：

- 新增 `open_history` 工具 → 43 变 44，需批准；
- 给 `get_flow_detail` / `get_flow_body` / `search_flows` 增加可选 `historyId` → 计数不变，但要处理"历史记录没有内存帧"的语义。

### 2.4 生命周期与时序：后台命令、5.1 剩余子项

- R7 观察到一次 MCP 请求在应用退到桌面后超时，回前台恢复。平台命令依赖 UI 轮询（前台 500 ms / 后台 2000 ms），后台能否稳定执行未验证。
- 5.1 的"启动过程中切后台再回前台""错误启动在超时内进入可重试状态"两项未覆盖，所以整项仍不能判 PASS。

### 2.5 用户可见缺陷：Toast 不可见（影响面比预想小）

`AceTheme ... not contains toast_pattern!` 警告伴随 Toast 只有阴影、无内容。核对调用点：全应用只有 **2 处**（`NativeUiStore.ets:346` 收藏成功、`:566` 复制成功），不是全局提示失效。SDK 的 `ShowToastOptions` 支持 `backgroundColor` / `textColor`（`@ohos.promptAction.d.ts`），可用应用自有配色绕过缺失的主题 pattern —— 但根因仍是假设，需先确认。

### 2.6 外部阻塞（未变）

AGC 发布证书与 release profile（当前包未签名）、自托管 runner 未注册、ASan/UBSan 不可运行、x86_64 未覆盖、API 25 无映射 / API 27+ 无 SDK。盘点表见 `docs/ohos-install-coverage.md` §8。

---

## 三、规划

### 3.1 阶段

| 阶段 | 主题 | 内容 | 退出条件 |
| --- | --- | --- | --- |
| **P0** ✅ | 安全定性 | 判定 `10.18.213.203:9127` 到底是什么 | **已完成**：判定为误报。主机 Mihomo TUN（`198.18.0.1`）+ `HTTP(S)_PROXY=127.0.0.1:57304` 的透明代理代答了 connect；不可路由的 TEST-NET-3 地址与未监听端口同样"成功"。`StartMcp()` 固定绑 `127.0.0.1`。证据 `build/device-test/r7-p0/mcp-remote-boundary-verdict.json` |
| **P1** ✅ | 打通验收前提 | 让设备能访问一个受控测试源站 | **已完成**：`hdc rport tcp:18080 tcp:18080` + 设备浏览器取到源站内容。抓包 200 记录证明 R6 响应头修复在真机成立（11 请求头 / 12 响应头 / 1900 字节 gzip 正文 / curl 全 `-H`）。502 根因（HTTP/1.1 上游无重试）已修复，3 个新用例通过，CTest 65/65 |
| **P2** | 产品接线 | MCP 历史归档读取（扩参数，43 不变）+ `search_flows` 字段评估 | 详情/正文/搜索可按 `historyId` 读取；无新增工具；用例 + 变异 |
| **P3** | 缺陷与生命周期 | Toast 显式配色；后台命令可靠性 | Toast 真机可见；后台 MCP 命令连续 5 次成功或给出明确边界 |
| **P4** | 外部条件 | 签名、runner、sanitizer、x86_64、API 25/27 | 只更新执行单与状态，不假装完成 |

> P1 说明：5.2/5.7/5.10 的**逐项**真机验收尚未逐条走完，源站链路与 R6 导出能力已证实可用；剩余项属于按验收矩阵逐条执行的工作量，不是新的阻塞。

### 3.2 为什么是这个顺序

1. **安全结论不能带病前进。** 一个"可能暴露但没定性"的端口，会让后续所有"仅 loopback"的说法失去可信度。
2. **验收前提是乘数。** 源站不通，设备验收只能写 blocked；打通后一次能解锁 4–5 个条目。
3. **产品接线成本最低、收益明确**，且和 R6 已建立的模式一致（底层已有、只差暴露）。
4. Toast 与后台命令是"小而实"的收尾，不阻塞别人，放在 P3 避免抢占 P0/P1 的时间。

### 3.3 判据

| 条目 | 交付物 | 通过证据 | 仍算未完成的情形 |
| --- | --- | --- | --- |
| P0 远程边界 | 判定报告 + 必要的代码修复 | 设备全量监听表、主机侧带/不带 token 的响应、地址归属证据 | 只做一次 connect 就写"可能可达" |
| P1 测试源站 | 可达方案 + 5.2/5.7/5.10 证据 | 设备侧 200 与正文哈希一致；HAR/正文导出比对 | 用主机测试代替设备结果 |
| P2 历史读取 | 代码 + 用例 + `SKILL.md` 更新 | `historyId` 路径有断言；43 工具不变；变异验证 | 新增工具却没获批；或只改文档 |
| P3 Toast | 代码 + 真机截图 | 截图可见文案；暗色/亮色都可见 | 只改代码没截图 |
| P3 后台命令 | 结论或修复 | 后台连续 5 次 MCP 命令的成功/失败记录 | 用单次超时下结论 |
| P4 外部 | 执行单更新 | 状态如实标 blocked | 把 blocked 写成 pass |

### 3.4 风险

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| 远程边界真是漏洞 | 已发布版本可能暴露 MCP | 若确认，优先修复并评估是否需要新版本 |
| 源站始终不可达 | 设备验收长期 blocked | 退而用设备本机测试服务（`127.0.0.1` 源站 + 代理自身），或明确记录不可达原因 |
| 历史归档格式与内存索引不同 | 读取语义混乱 | 先只做只读分页，不承诺帧级消息 |
| 签名材料缺失 | 无法上架、第三方无法安装 | 需 AGC 凭据，属用户侧 |

### 3.5 明确不做

- 不新增 MCP 工具、不改 23/42/13/43/22 与 22 条存储路径（`historyId` 走扩参数）。
- 不改拦截器语义、通配符规则、脱敏策略、64 MiB 正文上限。
- 不读 `.sign/**`、`ohos/build-profile.json5`、`local.properties`。
- 不把 `blocked` / `inconclusive` 写成 pass；不删用例、不放宽断言、不改审计计数。
- 不为了"看起来完成"而降 `unverified`。

---

## 四、可直接投喂的任务卡

### 卡 1：MCP 远程边界定性

```text
你在给 Aquascope 的 MCP 远程边界定性。目标：判定 R7 记录的"主机对 10.18.213.203:9127 单次 TCP connect 成功"到底是什么，给出结论或修复，不允许停在 inconclusive。

已知事实（先核对）：
- `review.md` R7 段：TCP connect 成功；随后无 token 的 tools/list 被 RemoteDisconnected，未收到 401。证据 `build/device-test/r7/mcp-remote-tcp-probe.json`。
- `native-backend/src/mcp/http_server.cpp:123-127` 明确拒绝非 127.0.0.1 绑定。
- 设备当时 `netstat -tln` 只有 `127.0.0.1:9127 LISTEN`；主机只有 `192.168.66.162`，不持有 10.18.213.203。

请完成：
1. 地址归属：确认 10.18.213.203 属于谁（设备当前 LAN 地址、USB 网络共享网关、还是同网段其他主机）。用设备 `ip addr`、主机 `Get-NetIPAddress`、`arp -a` 交叉验证，写清楚依据。
2. 设备侧全量监听：`netstat -tlnp`（或等价命令）列出所有 LISTEN 及其绑定地址，确认 9127 是否只有 loopback。
3. 主机侧行为对比：对同一地址端口分别做 (a) 无 token 请求、(b) 带正确 token 请求，记录响应码/断开方式；再对 `127.0.0.1:<fport>` 做同样两组，确认是不是同一个服务。
4. 结论三选一：地址不属该手机（R7 误判，撤回该条）/ 绑定限制失效（安全缺陷，给出修复方案与验证）/ 存在转发（说明转发来源与匿名请求被断的原因）。
5. 若需临时启用 MCP 或建 fport，用完必须恢复：`ui_config.json` 原样写回、`hdc fport` 清空、无 `:vpn` 与 `vpn-tun` 残留；token 不写入日志或报告。

约束：不做端口扫描（只测已知地址与端口）；不改 `mcp/http_server.cpp` 的绑定策略除非确认是缺陷且用户批准；不读签名材料。
验收：有明确结论与证据文件；设备与主机状态已恢复。
停止条件：需要改绑定策略、改契约或需要新设备时停下说明。
回复：四段（已完成/未完成/已知边界/需要你决策），附地址归属证据、监听表、两组响应对比、结论。
```

### 卡 2：打通设备可达的测试源站

```text
你在解除 Aquascope 设备验收的前提阻塞。目标：让 API 26 设备经应用代理访问一个受控测试源站并取到确定内容，然后补 5.2 / 5.7 / 5.10 与 R6 导出能力的真机证据。

已知事实（先核对）：
- R7 失败记录：源站绑 127.0.0.1:18080 + `hdc rport tcp:18080 tcp:18080` → 设备侧 502 `connect_failed`；改绑 0.0.0.0 走主机 LAN 192.168.66.162:18080 → 502 `connect_timeout`。证据 `build/device-test/r7/origin-body-boundaries.json`。
- 设备在 10.18.213.x 网段，主机在 192.168.66.162，两者可能不同网段。
- 代理的 TUN 会排除本应用自身流量；源站不可达要区分"转发没建立"与"代理连不上"。

请完成：
1. 先测连通性而不经过代理：设备上 `curl`/`hdc shell` 直接访问候选源站，确认 reverse/forward 是否真的建立（`hdc fport ls`、`hdc rport` 用法、端口是否被占用）。
2. 逐层定位 502：分别记录"代理收到的上游地址"、"DNS/解析结果"、"TCP connect 是否成功"、"TLS 是否介入"。必要时用设备本机 `127.0.0.1` 源站（应用代理可访问自身 loopback）作为对照。
3. 打通后按 `docs/ohos-device-acceptance-matrix.md` 执行 5.2（1 KiB / 1 MiB 上传下载与 SHA-256 一致）、5.7（详情分页、HEX/TEXT、流帧）、5.10（HAR/zip/正文导出与保存面板），逐项给证据；同时补 R6 的响应头、64 KiB 截断、UTF-8 切分、二进制正文真机断言。
4. 清理：停止源站、清空 fport/rport、恢复 redactContent、确认无 `:vpn`/`vpn-tun` 残留、未清空用户抓包。

约束：不关闭内容保护做导出以外的用途；不改产品代码来迁就测试（若必须改，先说明并等批准）；不把主机测试当设备结果。
验收：设备侧有 200 与正文哈希一致的证据；5.2/5.7/5.10 逐项状态（pass/fail/inconclusive + 原因）。
停止条件：网络策略禁止跨网段访问、需要改设备网络设置或需要额外硬件时，记录并停下。
回复：四段，附连通性矩阵、502 定位过程、各验收项状态与证据路径。
```

### 卡 3：MCP 历史归档读取（不改 43 工具）

```text
你在把 Aquascope 的 MCP 接到历史归档上。目标：让 AI 助手能读取已保存的历史抓包，而不是只看到元数据。**不新增 MCP 工具（43 不变）**，通过可选 `historyId` 扩展已有工具。

已知事实（先核对）：
- `capture::HistoryCoordinator` 已有 `ReadArchivePage(path, offset, limit)` 与 `ResolveLocator(path, locator, ...)`（`capture/materialize.cpp:304,348`），UI 历史页已在用（`runtime/editor.cpp:834`）。
- `ListHistories`（`mcp/dispatcher.cpp:499`）只返回 name/path/requestLength/fileSize/createTime 等元数据。
- `get_flow_detail` / `get_flow_body` / `get_flow_messages` 只按内存索引的 `recordId` 查找；`SKILL.md` 明确写着 flow 工具不接受 history_id。
- 历史归档没有内存流帧，`get_flow_messages` 对历史应返回明确错误而不是空数组。

请完成：
1. 读 `materialize.h` 的 `ArchiveReadReport` / `ArchiveLocator`，确认能拿到什么（摘要字段、header、正文 offset/length、行号）。
2. 设计：`historyId`（归档 name 或 path 的稳定标识）+ 可选 `recordIndex`；`get_flow_detail` 返回历史摘要与 headers；`get_flow_body` 按 offset/length 从归档读；`get_flow_messages` 返回 `frames_unavailable_for_history`。
3. 安全：遵守 `redact_content`（与内存路径同一开关），不返回私钥/证书内容，路径必须限定在历史目录内（拒绝 `..` 与绝对路径逃逸）。
4. 用例：历史详情、分页正文、越界 offset、非法 historyId、路径逃逸、脱敏开启、`frames_unavailable_for_history`；每个用例确定性可重复。
5. 变异验证：例如去掉路径限定 → 逃逸用例失败 → 恢复。
6. 文档：更新 `SKILL.md` 的 flow 工具说明与限制段。

约束：不新增工具、不改 `mcp/surface.cpp` 的工具表、不改 23/42/13/43/22、不放宽脱敏、不把历史写入当前索引。
验收：可按 historyId 读详情与正文；43 工具不变；用例与变异通过；完整门禁退出 0。
快速验证：`ctest --test-dir build/native-host -R "MCP|HISTORY" --output-on-failure`。
停止条件：需要新增工具或改归档格式时停下等批准。
回复：四段，附字段映射、用例名、变异结果、SKILL.md 改动摘要。
```

### 卡 4：Toast 可见性与后台命令

```text
你在修两个用户可见问题。目标：让 Toast 在真机上可见；给"后台 MCP 命令是否可靠"一个结论。

已知事实（先核对）：
- `NativeUiStore.ets:552` 的 `showToast({ message, duration: 1500 })` 未设颜色；调用点只有 2 处（`:346` 收藏成功、`:566` 复制成功）。
- 真机截图只见阴影、无内容；日志有 `AceTheme ... not contains toast_pattern!`；A/B 移除材质 metadata 后表现相同，故非材质改动回归（`docs/ohos-ci-gate.md:231`）。
- SDK `ShowToastOptions` 支持 `backgroundColor` / `textColor`（`api/@ohos.promptAction.d.ts`）。
- R7 观察到一次应用退到桌面后 MCP 请求超时，回前台恢复；前台轮询 500 ms、后台 2000 ms。

请完成：
1. Toast 根因：先确认 `toast_pattern` 缺失去自哪里（应用未提供 theme 资源 / 系统主题解析 / `setColorMode` 影响），不要直接猜。给出证据（日志、资源清单）。
2. 修复：用应用自有配色显式设置 `backgroundColor` 与 `textColor`（取 `app.color.native_surface` / `native_text`，随明暗模式变化），确保暗色与亮色都可读；若根因是主题资源缺失，优先补资源而不是硬编码。
3. 真机验证：亮色与暗色各截一张可见 Toast 的图；记录调用点与文案。
4. 后台命令：在应用退到桌面后，连续执行 5 次只读 MCP 命令与 2 次启停，记录成功/超时；给出"后台可用/不可用/有条件"的结论，不要用单次结果定性。
5. 文档：更新 `docs/ohos-ci-gate.md` 的 Toast 条目与 `review.md`。

约束：不改 23/42/13/43/22；不改脱敏；不为验证关闭内容保护；不提交、不推送除非获批。
验收：Toast 真机可见（两张截图）；后台命令有 5 次以上记录与结论；门禁退出 0。
停止条件：需要改系统主题或新增权限时停下。
回复：四段，附根因证据、截图路径、后台命令记录、门禁计数。
```

---

## 五、收口产物

本轮结束时至少留下：

- 一份远程边界结论（含地址归属与两组响应对比），不允许 inconclusive。
- 一份测试源站可达方案 + 5.2/5.7/5.10 的逐项状态。
- `historyId` 读取能力（或明确"未获批"）与用例、变异记录。
- Toast 两张真机截图；后台命令记录与结论。
- 完整门禁日志（退出码 0）与 `review.md` 追加段。
- 未完成项的诚实状态表。
