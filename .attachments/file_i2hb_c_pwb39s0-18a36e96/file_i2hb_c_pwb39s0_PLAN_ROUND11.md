# Aquascope 功能规划与完善（Plan R11）

生成日期：2026-12-14。依据：`3bdc24b` 代码树、`contracts/*.json`、`review.md` R8–R10 段、`docs/ohos-upstream-h2.md`、`docs/ohos-parser-hardening.md`、`MQTT_CAPTURE.md`，以及本轮对 `native-backend/src` 的实现核对。
本文件回答：**功能上还缺什么、哪些能立刻补、哪些必须先获批**。

---

## 一、功能面现状

| 维度 | 现状 | 证据 |
| --- | --- | --- |
| 契约规模 | 23 UI 方法 / 42 功能 / 13 操作 / 43 MCP 工具 / 22 存储路径；错误码 106 | `contracts/*.json` |
| 审计 | `unimplemented=0`、`capability_gap=0`、`blocking=0`、`unverified=11` | `python tool/audit_coverage.py` |
| 门禁 | `CI_EXIT=0`：CTest 65/65、Node 206/206、API26 OK、COMPAT_OK、HAP 双包通过 | `build/ci-verify-3bdc24b.log` |
| 已实现但未接线 | `exporting::ZipWriter`、`exporting::JobManager` 只有测试调用，生产无调用方 | `grep ZipWriter/JobManager` |
| 未实现（文档已声明） | h2 优先级树与服务端推送、HTTP/3、IPv4 分片重组、IPv6 转发、`remote_url` 拉取、进程/应用归属 | `docs/ohos-upstream-h2.md`、`docs/ohos-parser-hardening.md`、`MQTT_CAPTURE.md`、`SKILL.md` |

审计的 `unimplemented=0` 只说明"契约里声明的能力都有实现"，**不等于功能完备**：缺口集中在"已实现但未接线"和"文档已声明不做"两类。

---

## 二、缺口清单（按可实施性分档）

### 档 A：契约安全，可立即补（本轮实施）

**A1 平台命令状态提示闭环**

`native_backend.cpp` 会返回 `platform_state_unconfirmed`（30 秒回执超时但操作可能已生效）、`platform_operation_busy`（已有命令在途）、`runtime_closed`（后端正在关闭），但这三个码：

- 不在 `contracts/baseline/ui-errors.json`，也不在 `contracts/errors.json`；
- `NativeUiErrors.ets` 没有映射，UI 只能回退显示原始标识符。

结果是用户切到后台再回来时，看到的是一串内部代号而不是可执行提示。这是 `review.md` 明确记为"未完成"的一项。补法：三个码进入 UI 映射 + 三语文案 + 稳定错误契约（`retriable` 分别为 true / true / false），并保持"未确认时不自动重试"的既有语义。

### 档 B：需要批准（涉及契约或产品语义变更）

| 项 | 内容 | 契约影响 | 风险 |
| --- | --- | --- | --- |
| B1 zip 导出接线 | 把已有 `ZipWriter` + `JobManager` 接入导出入口，支持"选中记录 → HAR + 正文打包为 zip"，带进度与取消 | **23 → 24 UI 方法**（或扩展 `exportHar` 语义） | 中；涉及导出契约与脱敏边界 |
| B2 规则批量操作 | 批量启停、按类别排序专用工具 | **43 → 45 MCP 工具** | 中；`expected_revision` 语义要一并定义 |
| B3 稳定 rule id | 用持久 id 取代数组索引，解决并发下的"指错对象" | 存储格式 + 工具 schema | 高；需要迁移与回滚方案 |
| B4 `remote_url` 拉取 | 按 public-only 出站策略拉取并缓存远程脚本 | 无新工具，但改变"仅校验不拉取"的既有语义 | 高；安全边界与缓存失效策略 |

### 档 C：长期或平台受限（不建议本轮）

- h2 优先级树 / 服务端推送、HTTP/3：协议工作量巨大且当前无用户可感知收益
- IPv4 分片重组、IPv6 转发：现为"丢弃并如实标注"，强行支持会带来安全与稳定性风险
- 进程/应用归属：HarmonyOS 侧无对应能力，`MQTT_CAPTURE.md` 已如实声明
- 大正文流式、HAR 末页/全量搜索线性：属性能优化，不是功能缺失

---

## 三、本轮实施（档 A1）

### 3.1 改动

1. `ohos/entry/src/main/ets/nativeui/NativeUiErrors.ets`：新增三个 `case`。
2. `resources/{base,en_US,zh_CN}/element/string.json`：新增三条文案，说明"状态未确认时请回到应用核对，不要重复操作"。
3. `contracts/baseline/ui-errors.json`：新增三条稳定错误名（`platform_state_unconfirmed` retriable=true、`platform_operation_busy` retriable=true、`runtime_closed` retriable=false），随后重新生成 `contracts/errors.json`。
4. `test/ohos_native_ui_labels_test.cjs`：新增专项回归，固定三个错误码的 `retriable` 语义、资源映射及带详情后缀时的解析行为。
5. 不改 23/42/13/43/22，不改原生返回码，不改重试语义。

### 3.2 判据

- 三个码在 `contracts/errors.json`、`NativeUiErrors.ets`、三语文案中同时存在；
- 标签测试（"契约里的每个码都必须有映射与资源"）通过；
- 完整门禁退出 0，`blocking=0`；
- 契约计数 23/42/13/43/22 不变，错误码 106 → 109。

### 3.3 风险

| 风险 | 应对 |
| --- | --- |
| 新增稳定错误名影响既有客户端 | 仅追加，不改已有码与语义；`retriable` 与原生行为一致 |
| 文案暗示"操作已生效"造成误判 | 文案明确"可能已完成，请先核对状态再决定是否重试" |
| 标签测试对资源键集合敏感 | 三语同步新增，保持键集合一致 |

---

## 四、完成结果（2026-12-14）

- 三个错误码已进入稳定契约，`contracts/errors.json` 总数为 109；23 UI 方法 / 42 功能 / 13 操作 / 43 MCP 工具保持不变。
- `base`、`en_US`、`zh_CN` 文案和 `NativeUiErrors.ets` 映射已同步，带 `:detail` 后缀时仍解析为同一本地化提示。
- 专项界面/状态测试 53/53 通过；完整门禁退出 0：CTest 65/65、ArkTS Node 207/207、API 20 兼容包、API 26 Debug/Release HAP 均通过。
- 功能审计：`unimplemented=0`、`capability_gap=0`、`blocking=0`；设备侧仍有 `unverified=11`，未以主机构建代替实机验收。
- 构建仍报告既有的 ArkTS/系统能力警告，本轮未新增警告处理或扩大功能范围。

## 五、需要你决定的

1. **档 B 哪些做**（B1 zip 导出最接近"补完已有能力"，但要动 23 方法契约）。
2. **B3 稳定 rule id** 是否立项评估（只出方案不动代码）。
3. **档 C** 是否维持"如实声明不做"。

未获批准前，本轮只做 A1，不新增工具、不改存储格式、不改版本号。
