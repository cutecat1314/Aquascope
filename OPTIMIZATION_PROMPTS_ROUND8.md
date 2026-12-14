# Aquascope 优化提示词集（第八轮 · 6 项 · 参数契约 / 后台可用性 / 门禁可信度 / 验收补齐）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
本文件承接 `OPTIMIZATION_PROMPTS.md` 至 `OPTIMIZATION_PROMPTS_ROUND6.md`（R7 未出提示词集，其施工与结论见 `PLAN_ROUND7.md` 与 `review.md`），**不覆盖**它们，也不重复已完成施工。规划与优先级见 `PLAN_ROUND8.md`。

## 本轮定位

R7 已全部收口并推送（`c728f74`）：远程边界判定为误报、测试源站链路打通、HTTP/1.1 上游重连、MCP 历史归档读取、Toast 可见性、5.7 大正文缺陷修复与真机复验。

本轮不再补功能，而是处理三类剩余问题：

1. **客户端可直接触发的缺陷**：MCP 参数名/类型不一致，静默降级成误导性错误码。
2. **架构级可用性缺口**：后台 MCP 命令不可用，且超时语义会让客户端重复执行。
3. **可信度与验收欠账**：h2 复用断言偶发失败未定性；5.2/5.1/5.7/5.10/5.6 仍缺证据。

第 4 项需要设备（当前 `hdc list targets` 为空）；第 6 项需要用户授权。

## 本轮基线（2026-12-14 实测，引用前请复核）

- **Git**：`HEAD=c728f74`，`git status --porcelain` **0 条**，`origin/master..master` = 0。
- **门禁**：最近完整门禁对应 `48f3bf4` 内容，**CI_EXIT=0**：CTest **65/65**、Node **191/191**、material-policy 4/4、Debug/Release HAP 与 API 20 兼容包通过、`blocking=0`。`c728f74` 只改文档，未重跑门禁——**不要把该结果写成"当前树已验证"**。
- **审计**（本轮实跑）：`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=48`、`blocking=0`。
- **契约**：23 原生方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径；错误码 105。
- **版本**：SDK `26.0.0.105 Release`、`target=260000026`、`minAPIVersion=60000020`；应用版本仍 1.0.1 / 1000001。
- **设备**：**当前无设备**（`hdc list targets` = `[Empty]`）。
- **外部条件**：自托管 runner 未注册；ASan/UBSan/libFuzzer 本机不可运行；x86_64 未覆盖；API 25 映射未确认、API 27+ 无 SDK/设备；AGC 发布证书与 release profile 未闭环。

## 投喂前必读（所有提示词通用）

- **投喂方式**：只复制对应条目的 ```text 代码块；公共章节是给人看的，不要整份粘贴。
- **通用必读**：`AGENTS.md`、`PLAN_ROUND8.md`。`review.md` 按需读对应段落，不要全量读。
- **不变量**：23/42/13/43/22 契约计数、`contracts/baseline/storage.json` 的 22 条路径、`flutter.` 前缀兼容编码、拦截器优先级与注册顺序、通配符 `*` / 转义 `?` 语义、合成响应行为、抓包与 HAR 既有字段；`third_party/brotli`、`zstd`、`quickjs-c-bridge` 必须保留；禁止重新引入 Flutter/Dart。
- **禁令**：不得读取/打印/提交 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`；未获明确授权不得 `git commit` / `git push` / 改写历史 / 改发布 workflow / 取消跟踪 `dist/unsigned`。
- **门禁**（`-HostOnly` 不算验收）：

  ```powershell
  pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
  # 本机无 pwsh 时：
  powershell -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1
  # 本机 DEVECO_SDK_HOME 可能指向已删除路径，需显式传：
  powershell -NoProfile -ExecutionPolicy Bypass -File tool\ci_native.ps1 -SdkRoot "D:\DevEco Studio\sdk"
  ```

- **计数规则**：不得删用例、放宽断言、改审计计数；CTest ≥ 65、Node ≥ 191 只增不减；重命名/合并用例必须列"旧名 → 新名 + 理由"。
- **诚实性**：`blocked` / `inconclusive` / 未验证不得写成 pass；组件测试通过或 HAP 构建成功不等于生产集成或设备验收。
- **回复格式**：统一按 **"已完成 / 未完成 / 已知边界 / 需要你决策"** 四段，附新增用例名、一次变异验证与证据块。

## 执行协议（所有提示词通用）

0. **事实校验（不动手先做）**：用 `Read`/`Grep` 核对本条"已知事实"点名的文件、行号与行为。任一条不符，先停下写"前提不符：<事实> → 实际 <值>"，不要按过期前提施工。
1. **计划（5–8 行）**：列出要改的文件、要加的用例名、回退方式。需要批准或外部条件的条目必须先给方案。
2. **小步实施**：只动"文件所有权"表里声明的文件；跨 3 个以上目录先拆步，每步可单独回退。
3. **快速验证**：先跑本条末尾的过滤命令，再跑完整门禁；快速验证失败时不要继续加功能。
4. **完整门禁**：退出码 0，并逐项核对计数与审计。
5. **证据块**（回复末尾固定给出）：

   ```text
   命令：<快速验证 + 完整门禁>
   退出码：<0>
   CTest：65 → <新值>（+N）
   Node：191 → <新值>（+N）
   审计：contract_mismatch=0 / integration_errors=0 / unverified=11
   契约：23/42/13/43/22
   变异：<改动> → <用例> 失败 → 已恢复
   日志：build/<name>.log
   ```

   `review.md` 只追加不改旧结论（日期、命令、退出码、日志路径、仍未验证项）。
6. **停止条件**（任一命中就停）：需要联网下载或安装系统包、需要设备或 runner、需要改契约/签名/发布 workflow、需要删除或放宽既有用例、需要改脱敏策略、发现前提与代码不符。
7. **回退**：两次尝试仍无法定位失败，恢复到本条开始前状态，报告失败点与已排除项，不留半成品。

## 文件所有权与冲突

| 条目 | 允许改动 | 不得触碰 |
| --- | --- | --- |
| 1 参数契约 | `native-backend/src/mcp/dispatcher.cpp`、`native-backend/tests/test_mcp_tools.cpp`、`SKILL.md` | `mcp/surface.cpp` 工具表与计数、归档格式、脱敏开关语义 |
| 2 后台可用性 | `native-backend/src/runtime/native_backend.{h,cpp}`、`ohos/entry/src/main/cpp/*`、`ohos/entry/src/main/ets/entryability/EntryAbility.ets`、`ohos/entry/src/main/ets/platform/OhosBackground.ets`、`ohos/entry/src/main/ets/nativeui/NativeUiStore.ets`、`test/ohos_native_backend_ui_test.cjs` | 23 方法签名与既有语义、VPN 启停终态判定逻辑（`vpn_state_mismatch` 语义）、`module.json5` 权限项（需批准） |
| 3 h2 复用 | `native-backend/src/runtime/protocol.cpp`、`native-backend/src/http2/*`、`native-backend/tests/test_production_protocol.cpp` | h2 语义既有断言（除本条明确论证的那一条）、上游重试的幂等规则 |
| 4 验收补齐 | `build/device-test/r8/**`（证据）、`docs/ohos-device-acceptance-matrix.md`（只追加执行记录） | 产品源码、`tool/audit_coverage.py`、`unverified` 计数 |
| 5 策略边界 | `docs/ohos-outbound-egress-policy.md` 或新判定段、`review.md` | `export/exporter.cpp`、`export/redaction.cpp`（未获批不改） |
| 6 版本收口 | 方案文档、`docs/ohos-install-coverage.md` | `AppScope/app.json5`、标签、发布 workflow、`dist/unsigned`（需授权） |

---

## 提示词 1：MCP 参数契约统一与类型严格校验

```text
你在修 Aquascope 的 MCP 参数契约。目标：消除"参数名/类型写错 → 静默降级 → 误导性错误码"，让 AI 客户端拿到可据以纠正的错误。**不新增 MCP 工具（43 不变）**。

已知事实（先核对，不符就停下说明）：
- `native-backend/src/mcp/dispatcher.cpp:716`（`get_flow_detail`）、`:807`（`get_flow_body`）、`:856`（`get_flow_messages`）取整数 `recordId`。
- `dispatcher.cpp:1180`（`export_flow_curl`）、`:1199`（`generate_code`）取整数 `id`；`:1035-1045`（`add_favorite`）取**字符串** `id` 并逐字符校验数字。
- `dispatcher.cpp:58-62` 的 `Number()` 走 `json::Value::AsInt()`；`native-backend/src/storage/json_value.cpp:546-561` 对非 number 类型**直接返回 fallback**（字符串 `"1"` → 0）。
- 工具 schema 中 `id` 与 `recordId` 都已声明为 integer（`native-backend/src/mcp/surface.cpp:85-89`），无需扩字段。
- R7 P1 实测：传错参数时导出返回 `request_expired`、详情返回 `record_not_found`；字符串 `"1"` 被静默解析为 0。

请完成：
1. 统一语义：导出类工具（`export_flow_curl` / `generate_code`）同时接受 `recordId` 与 `id`（两者都传且不一致时报错）；详情/正文/消息类工具同样接受 `id` 别名。43 工具计数与 schema 不变。
2. 严格类型：参数为字符串、布尔、null、负数、小数或超出范围时，返回**显式**错误码（建议 `invalid_record_id`），不得静默当 0；`0` 与"未提供"必须区分。
3. 错误语义归位：参数非法 → `invalid_record_id`；参数合法但记录不存在 → 保持既有 `record_not_found`（详情/正文/消息）与 `request_expired`（导出，语义为记录已释放/过期）不变；不得为了统一而改动既有错误码的既有含义。
4. `add_favorite` 的字符串 id 语义保持不变，但需在文档写清它与整数 `recordId` 的关系（UI 行 id 为字符串）。
5. 用例：别名命中、两者冲突、字符串/负数/小数/null/缺失/越界、合法但不存在、已释放记录；每条确定性可重复。
6. 变异验证：例如把别名解析改回只读 `id` → 别名用例失败 → 恢复。
7. 文档：`SKILL.md` 的 flow 工具参数说明补"可接受 `recordId` 或 `id`"与错误码含义。

约束：不新增工具、不改 `surface.cpp` 工具表、不改 23/42/13/43/22、不改脱敏开关、不改历史归档读取语义。
验收：新用例与变异通过；43 工具不变；完整门禁退出 0。
快速验证：`ctest --test-dir build/native-host -R "MCP" --output-on-failure`。
停止条件：需要改工具 schema 结构、新增错误码进 UI 契约或改既有错误码语义时停下等批准。
回复：四段，附参数解析表、用例名、变异结果、SKILL.md 改动摘要。
```

---

## 提示词 2：后台 MCP 命令可用性（保活 + 推送 + 超时语义）

```text
你在修 Aquascope 的后台 MCP 可用性。目标：应用退到桌面后，只读命令与抓包启停仍能可靠执行；并且超时不再让客户端误以为"未执行"。

已知事实（先核对，不符就停下说明）：
- R7 P3 真机记录（`build/device-test/r7-p3/background-commands.json`）：后台 5 次只读中 3 次超时、2 轮启停 4/4 超时；回前台立即恢复；**后台超时的 `toggle_recording` 实际已生效**。
- 平台命令随快照下发：`native-backend/src/runtime/native_backend.cpp:550-558` 在 `getSnapshot` 写入 `platformCommand`。
- 消费方是 ArkTS 轮询：`ohos/entry/src/main/ets/nativeui/NativeUiStore.ets:213-250`（前台 500 ms / 后台 2000 ms）取到后调用 `setCapture` 再 `reportPlatform`。
- 原生侧阻塞等待回执：`native_backend.cpp:566-597`，30 s 超时返回 `platform_operation_timeout`，随后仍会与请求终态比较（`vpn_state_mismatch` 逻辑不要动）。
- 保活只在 VPN 启动路径申请：`ohos/entry/src/main/ets/entryability/EntryAbility.ets:205-209` 内 `new OhosBackground(...).start()`；`ohos/entry/src/main/ets/platform/OhosBackground.ets:18-60` 用 `backgroundTaskManager.BackgroundMode.DATA_TRANSFER` 连续任务。

请完成：
1. 根因分层：分别确认 (a) MCP 启用但未抓包时是否有保活；(b) 后台时 UI 定时器是否仍触发；(c) 进程是否被系统挂起。用日志/状态证据区分，不要凭推测。
2. 保活范围：把连续任务的持有条件从"VPN 启动中"扩展为"MCP 启用期间"（MCP 关闭即释放，不常驻耗电）；记录 `continuousTaskCancel` 行为与释放路径，确保不与既有 VPN 保活互相取消（参考 `OhosBackground.ets:44-59` 的监听器身份隔离）。
3. 推送取代轮询依赖：原生侧在产生 `platformCommand` 时通过 N-API 线程安全回调通知 ArkTS 执行，轮询保留为兜底；回调对象生命周期必须与 `NativeCore.shutdown` 对齐，C++ 异常不得穿过 N-API 边界。
4. 超时语义：把"30 s 未收到回执"表达为**结果未知**（如 `platform_operation_pending` 或在错误里明确"状态未确认，调用方必须先重读 `get_proxy_status`"），不要让客户端把它当"未执行"；`SKILL.md` 写清重试前必须重读状态。
5. 用例：主机侧覆盖"命令产生 → 推送到达 → 回执"、"推送不可用时轮询兜底"、"关闭期不再回调"、"超时后状态可安全重读"；ArkTS 侧用例覆盖保活随 MCP 开关启停。
6. 变异验证：例如去掉推送注册或把保活条件改回仅 VPN 启动 → 对应用例失败 → 恢复。
7. 设备复测（**仅在设备在线时**）：退后台后连续 5 次只读 + 2 轮启停，记录成功/超时与耗时；设备离线则如实记 `blocked`，不得写成通过。

约束：不改 23 方法签名、不改 `vpn_state_mismatch` 既有语义、不改脱敏、不新增权限（若必须新增权限项，先给方案等批准）、不提交不推送。
验收：主机用例与变异通过；设备项有 5 次以上记录与明确结论（或诚实 blocked）；完整门禁退出 0。
快速验证：`ctest --test-dir build/native-host -R "RUNTIME|MCP" --output-on-failure`；`node --test test/ohos_native_backend_ui_test.cjs`。
停止条件：需要新增权限/后台模式、需要改 23 方法签名或契约、需要改系统设置时停下。
回复：四段，附根因分层证据、保活与推送改动点、用例名、变异结果、设备记录或 blocked 说明。
```

---

## 提示词 3：h2 连接复用偶发失败定性

```text
你在给 Aquascope 的 h2 连接复用断言定性。目标：给出失败复现率与根因，并判定它是产品缺陷还是断言过严。**不允许继续以"偶发"挂着**。

已知事实（先核对）：
- `native-backend/tests/test_production_protocol.cpp:962-989`：6 个线程各发一个 h2 请求，断言 `accepts.load() == 1`（六条流共享一条上游 h2 连接），同时断言 `max_inflight >= 2`。
- `review.md` R6「变异与失败记录」第 4 条：首次完整门禁中该用例失败（其余 64/65 通过），单独复跑与连续 3 次直接运行均通过；当时按残余风险记录，未定位、未修复。
- 上游 h2 复用与重试标记见 `native-backend/src/runtime/protocol.cpp`（`retry_safe` 标记约 `:612-613`，HTTP/1.1 幂等重连约 `:1295-1296`）。

请完成：
1. 复现率：写一个只跑该子项的循环（建议 ≥ 200 次，必要时在并行 CTest 下再跑），记录失败次数与失败时的 `accepts` 值、失败发生的相对时序。
2. 定位：若 `accepts > 1`，判断多出的连接来自产品侧连接池竞争（复用未就绪/并发建连未合并）还是测试侧时序（6 线程同时发起、池尚未建立）。给出代码级依据（加临时日志或用现有计数器），不要凭猜测。
3. 结论二选一：
   - **产品缺陷**（并发下未复用连接）→ 修复并补一条确定性用例覆盖该竞争窗口；说明对连接数、端口占用与性能的影响。
   - **断言过严**（产品行为正确，只是建连窗口内允许第二个连接）→ 明确写出新断言语义与理由，且不得放宽到掩盖真实多连接（例如不得改成 `accepts >= 1`）。
4. 回归：修复/改断言后重复第 1 步的循环，确认失败率为 0，并给出次数。
5. 记录：`review.md` 追加"h2 复用偶发失败已定性"段，含复现率、结论、修复或断言变更、回归次数。

约束：不得删除或弱化其他 h2 断言；不得改 h2 协议语义、幂等重试规则、上游重连条件；不提交不推送。
验收：有复现率数字与明确结论；回归循环失败率为 0；完整门禁退出 0。
快速验证：`ctest --test-dir build/native-host -R "PROTOCOL.production" --output-on-failure --repeat until-fail:50`。
停止条件：需要改 h2 协议语义或放宽多条断言时停下等批准。
回复：四段，附复现率、定位证据、结论、回归次数与 review.md 追加摘要。
```

---

## 提示词 4：设备重连后的验收补齐（5.2 优先）

```text
你在补 Aquascope 的设备验收欠账。目标：在授权设备上把 5.2 / 5.1 / 5.7 / 5.10 / 5.6 逐项落到明确状态。**当前 `hdc list targets` 为空，先确认设备在线；无设备则只输出执行单与 blocked 说明，不要伪造结果。**

已知事实（先核对）：
- 5.2 上轮 **inconclusive**：HTTP 代理入口 4/4 全绿（1 KiB / 1 MiB 上传下载，线路 SHA-256 == 源站头 == 详情头 == `get_flow_body` 分页重组哈希），但 TUN 入口公网请求止于 502。**该轮跑的是 `be36503` 构建，不含 R7 P1 的 HTTP/1.1 上游幂等重连**（`native-backend/src/runtime/protocol.cpp:1295-1296`，随 `48f3bf4` 入库）——用当前 HEAD 复测最可能翻转结论。
- 5.1 仍缺两子项：启动过程中切后台再回前台；错误启动在超时内进入可重试状态。R7 修复后 10/10 次停止不再报 `vpn_state_mismatch`（`build/device-test/r7-fix/`）。
- 5.7：100 KiB 正文缺陷已修复并真机复验（`build/device-test/r7-p5/`），但**迟到响应不覆盖新详情**与**消息标签翻页观察项**未重测，整项未重新判 pass。
- 5.10 **inconclusive**：保存面板、取消/确认、项数增长、HAR 脱敏成立；但系统选择器只授权所选文件，`hdc shell` 对 `/storage/media/100/local/files` 为 Permission denied，已保存文件字节无法比对。
- 5.6 依赖"提示词 2"的后台可用性修复；若未修复，先记录现状再判 blocked。

请完成：
1. 前置记录：提交 SHA、HAP SHA-256、Debug/Release 与签名类型、设备型号/API/系统版本、MCP 工具数、`redactContent` 原值、规则/host/VPN/端口转发初始状态；证据写入 `build/device-test/r8/`，只保留状态、计数、布尔断言、哈希与脱敏截图。
2. 5.2（优先）：用当前 HEAD 构建复测 TUN 入口字节一致性与 TLS h2 逐流记录；与 HTTP 代理入口结果对照。若仍 502，记录请求/响应头、上游错误码与失败阶段，判 fail 而非 inconclusive（前提是链路已确认可达）。
3. 5.1：补两个缺失子项，保留 R7 已有证据不覆盖。
4. 5.7：重测迟到响应与消息翻页；翻页若是"帧数指示"语义，给出代码依据并记为观察项结论。
5. 5.10：换可行路径比对已保存文件字节——优先应用内导出到 `files/exports/` 后比对，或用 picker 返回 URI 回读；若两条路径都不可行，写明原因并保持 inconclusive。
6. 5.6：后台 10 分钟持续采样 + 系统取消与恢复；若后台可用性未修复，如实记 blocked 并指向提示词 2。
7. 清理：停止抓包、还原 `ui_config.json`（`nativeMcp.enabled`、`redactContent`）、清空 fport/rport、确认无 `:vpn`/`vpn-tun` 残留、停止源站、`files/exports/` 无临时残留；不清空用户抓包、不轮换 token、不执行 `clear_session`。
8. 汇总：运行 `tool/device_acceptance.py --only ... --manual ...` 生成摘要，逐项给 pass/fail/inconclusive/blocked 与证据路径。

约束：不改产品源码来迁就测试（必须改先说明等批准）；不关闭内容保护做导出以外的用途；不手改 `unverified`、不改审计计数；不提交不推送；不读签名材料。
验收：五项各有明确状态与证据；清理复核通过；`unverified` 计数如实（审计映射更新需另行核对）。
停止条件：设备不可用、网络策略阻止、需改系统设置或需额外硬件时记录并停下。
回复：四段，附前置记录、五项状态表、关键证据路径、清理复核结果。
```

---

## 提示词 5：HAR 脱敏边界与消息翻页语义判定（先判定，不改行为）

```text
你在给 Aquascope 的两个"策略/语义边界"出判定结论。目标：给出结论、影响面与建议，**未获批准前不改任何行为**。

已知事实（先核对）：
- HAR 脱敏是固定名单 + 大小写不敏感精确匹配：`native-backend/src/export/exporter.cpp:151-152`（`Authorization` / `Cookie` / `Set-Cookie` / `Proxy-Authorization` / `X-Api-Key`），`native-backend/src/export/redaction.cpp:16-25`（`Lower()` 精确比较）。
- R7 P5 实测：`Authorization` 与 `Cookie` 遮蔽为 `***`；自定义 `X-Aq-Secret: synthetic-only-value` **明文导出**；URL userinfo 未构造样例，保留未验证（`build/device-test/r7-p4/case-5.10.json`）。
- 5.7 观察项 R7P4-57-2：消息标签「上一页/下一页」不改变帧列表与 `8 / 8`（`build/device-test/r7-p4/5.7-10/11/12*.jpeg`）；当时记为未确认观察，不判失败。详情页消息标签在 `ohos/entry/src/main/ets/nativeui/NativeRequestDetail.ets`（需自行定位翻页控件与数据源）。

请完成：
1. HAR 脱敏：说明当前策略的准确边界（哪些头会被遮蔽、哪些不会、URL userinfo 的处理逻辑 `redaction.cpp:47-60`）；评估三种选项的影响面与风险——(a) 保持现状并写清文档；(b) 增加可配置名单（配置项落盘位置、迁移、默认值）；(c) 前缀/子串匹配（误伤面、与既有 `X-Api-Key` 的关系）。**给出推荐项与理由，不实施 (b)/(c)**。
2. URL userinfo：确认 `RedactUrlUserInfo` 的实际行为，并说明是否需要补一条主机确定性用例（只加用例不改行为属允许范围）。
3. 消息翻页：定位翻页按钮的数据源与分页参数，判定是"指示的是帧数而非页码"的 UI 语义，还是分页未接线；给出代码依据。若是前者，说明文案是否需要澄清（属 UI 改动，需说明但先不实施）。
4. 文档：把结论写入 `docs/ohos-outbound-egress-policy.md`（或新增判定段）与 `review.md` 追加段。

约束：不改 `export/exporter.cpp`、`export/redaction.cpp` 的行为；不改脱敏名单；不新增配置项；不提交不推送。
验收：两个边界各有明确结论、证据与推荐项；文档已更新；未获批不改行为。
停止条件：结论指向"必须改导出契约/脱敏策略"时停下等批准。
回复：四段，附策略边界表、代码依据、推荐项与影响面。
```

---

## 提示词 6：版本收口 1.1.0 与发布前清单（需授权）

```text
你在给 Aquascope 做版本收口方案。目标：产出可执行的版本与发布前清单，**不执行提交、打标签、改版本号或发布**。

已知事实（先核对）：
- 应用版本仍为 1.0.1 / 1000001（`AppScope/app.json5`），`1.0.1` 标签在 `c69b17f`；HEAD `c728f74` 已在标签之后，且包含 R6/R7 能力：MCP 详情 headers 与正文、列表分页与过滤、历史归档读取、TLS 六码本地化、HTTP/1.1 上游重连、UTF-8 安全分发。
- 版本号规则为 `major*1000000 + minor*1000 + patch`。
- 当前 HAP 为调试签名；AGC 发布证书与 release profile 未闭环（`docs/ohos-install-coverage.md` §8）。
- 外部 blocked：自托管 runner 未注册、ASan/UBSan/libFuzzer 不可运行、x86_64 未覆盖、API 25 映射未确认、API 27+ 无 SDK/设备。
- 约束：发布链路保持现状（不迁移 LFS、不改造发布链路、不取消跟踪 HAP）；未获授权不改发布 workflow。

请完成：
1. 版本建议：按新增兼容性 MCP 能力建议 **1.1.0 / 1001000**；给出与"仅补丁 1.0.2"的取舍理由，并列出该版本应包含的提交范围（按主题，不按 `git add .`）。
2. 发布前清单：逐项列出"必须先完成"的门禁项与"可并行"的外部项，每项标注当前状态（pass / blocked / 未验证）与证据路径；`unverified=11` 必须如实保留。
3. 风险与回滚：说明若发布后发现 MCP 参数或后台命令问题的回滚路径（不改动发布链路的前提下）。
4. 执行单：把需要用户提供的东西写成清单（AGC 凭据、runner、sanitizer 环境、API 20–25 设备、API 25/27+ SDK）。
5. 文档：更新 `docs/ohos-install-coverage.md` 的版本与状态段（只追加/更新状态，不改历史结论）。

约束：不改 `AppScope/app.json5`、不移动标签、不创建 Release、不动 `dist/unsigned`、不改发布 workflow、不提交不推送、不读签名材料。
验收：有版本建议、提交范围、发布前清单、风险回滚与用户执行单；状态如实。
停止条件：任何需要实际改版本号、打标签或发布的动作都停下等授权。
回复：四段，附版本建议、清单表、执行单。
```

---

## 收口

本轮结束时至少留下：

- 提示词 1 的参数解析表、用例与变异记录，`SKILL.md` 更新。
- 提示词 2 的根因分层证据、保活与推送改动、主机用例；设备复测记录或诚实 blocked 说明。
- 提示词 3 的复现率数字、定性结论与回归次数。
- 提示词 4 的五项状态表与证据路径、清理复核结果。
- 提示词 5 的两个边界判定与推荐项。
- 提示词 6 的版本建议与发布前清单。
- 完整门禁日志（退出码 0）、`review.md` 追加段与未完成项的诚实状态表。
