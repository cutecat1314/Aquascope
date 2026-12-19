# R16 版本发布提案（2026-12-16，状态：等批准）

本文件只是**提案**：没有改动 `ohos/AppScope/app.json5`，没有打 tag，没有修改任何 release workflow，也没有推送。执行需要用户明确批准。

## 1. 建议版本

| 项 | 当前值 | 建议值 | 理由 |
| --- | --- | --- | --- |
| `versionName` | `1.0.1` | `1.1.0` | R12–R16 是特性新增（稳定规则 id、Surge 兼容层、头部阶段、h2 流控修正），不是补丁级 |
| `versionCode` | `1000001` | `1001000` | 沿用既有编码 `major*1000000 + minor*1000 + patch`（`1.1.0` → `1001000`）；不动签名与 `build-profile.json5` 的非密字段以外内容 |

不建议本轮顺带调整 `minAPIVersion`（60000020）或 `targetAPIVersion`（260000026）：版本策略的改动需要独立的 SDK 与设备验证，本轮没有设备证据。

## 2. 变更清单（R10–R16）

| 轮次 | 内容 | 主要落点（提交） |
| --- | --- | --- |
| R10 | API 26 适配基线、验收矩阵、能力守卫 | `contracts/`、`docs/ohos-device-acceptance-matrix.md`（`98552c8`、`4e0dc73`） |
| R11 | 稳定 rule id、启动回填、按 id/序号双轨寻址；同步/导出加固 | `native-backend/src/storage/rule_store.cpp`、`src/mcp/rules.cpp`、`src/runtime/editor.cpp`（`3000386`、`b488edf`、`d6c601d`） |
| R12 | Surge 规则/插件兼容层基础（`[Rule]`、`[URL Rewrite]`、`[Map Local]`、`[Header Rewrite]`、插件模块、`$httpClient`/`$persistentStore`） | `native-backend/src/interceptors/surge.cpp`、`src/script/`、`contracts/rule-schema.json`（`2ecb1ca`） |
| R13 | `requires-body` 守卫接线、`[MITM]` 主机名加入解密范围 | `interceptors/surge.cpp`、`runtime/native_backend.cpp`、`runtime/rule_engine.cpp`（`dfbed7b`） |
| R14 | 请求头部阶段钩子（HTTP/1.1）、模块内嵌 Map Local 正文 | `interceptors/chain.cpp`、`runtime/protocol.cpp`（`4a43d5a`） |
| R15 | HTTP/2 头部阶段、头部阶段正文替换（`Content-Length` 重算）、类别开关不再静默 | `runtime/protocol.cpp`、`src/mcp/rules.cpp`（`87e19cf`） |
| R16（未提交） | 文档口径检查器、脚本沙箱与出站守卫装配、坏导入原子性、h2 关闭流归还连接信用 + HTTP/1.1 keep-alive 复用证据 | `tool/check_surge_docs.py`、`native-backend/src/script/host.h`、`runtime/native_backend.cpp`（`GuardedRule*Fetch`）、`runtime/protocol.cpp`、`tests/` |

## 3. tag 计划（待批准后执行）

- 建议 tag：`v1.1.0`，注释 tag，指向本轮收口提交（含 R16 文档与代码）。
- 打 tag 前必须：完整门禁绿（`tool/ci_native.ps1` 含 Debug/Release HAP）、`review.md` 追加 R16、`contracts/writers.md` 已重新生成、工作区干净。
- 不创建 GitHub Release、不推 tag、不触发 workflow，直到 B3 的推送决策单独批准。

## 4. Release notes 草案

标题：`Aquascope 1.1.0 — Surge 兼容层收口与协议边界加固`

要点：

1. 新增 Surge 规则与插件模块兼容层：`[Rule]`、`[URL Rewrite]`、`[Map Local]`（含模块内嵌文件）、`[Header Rewrite]`、插件脚本、`$httpClient`、`$persistentStore`。
2. 请求头部阶段：HTTP/1.1 与 HTTP/2 都能在上传正文前决策（合成响应、REJECT、改写 method/url/headers/body）。
3. 头部阶段正文替换：上游收到替换正文与重算后的 `Content-Length`，HTTP/1.1 连接保持可复用。
4. `[MITM]` 主机名真正加入解密范围（仍受用户黑名单与 `enableSsl` 总开关约束）。
5. 脚本沙箱与出站策略：`File` 只允许 SupportRoot 相对路径，`$httpClient` 仅 https 且拒绝私网/元数据地址。
6. 修复：坏导入不再破坏已生效规则与落盘文件；HTTP/2 关闭流上的 DATA 现在归还连接级流控信用，避免整条连接被拖死。
7. 已知边界不变：`PROXY` 只放行不选节点；设备侧 VPN/MITM/真机脚本行为仍未验证。

## 5. 回滚

- 代码回滚点：`87e19cf`（R15 收口提交）。R16 尚未提交，回滚 R16 需撤销工作区改动，涉及 `native-backend/src/script/host.h` 的出站守卫、`runtime/native_backend.cpp` 的 `GuardedRuleFetch`/`GuardedRuleRequestFetch` 装配，以及 `runtime/protocol.cpp` 两处关闭流流控归还；不涉及数据迁移。
- 数据回滚：无新增存储路径（仍 24 条），`request_surge.json`/`request_plugin.json` 是新增文档而非路径变更；旧偏好编码未改。
- 发布回滚：删除 `v1.1.0` tag 并把 `versionName`/`versionCode` 复原为 `1.0.1`/`1000001`；不需要清理远端资产（本轮不发布资产）。

## 6. 阻塞项（不批准就不得执行）

1. 用户批准版本号变更与 tag 计划。
2. 完整门禁（含 HAP）在本机通过并留 `build/ci-r16-*.log`。
3. B3 推送决策单独批准；本提案不包含任何推送动作。
