# 九项治理与加固交付审查

审查日期：2026-12-10。范围：用户批准的九条提示词（文档、仓库治理、安全、错误路径、设备验收、协议边界、性能、CI、表单本地化）。本文件只记录证据与残余风险，不替代设备验收。

## 最终门禁

`powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"` 退出码 0：

- CTest 63/63；Node 156/156（新增设备验收 5 项、schema 覆盖 1 项）；兼容样例 26/26；Debug/Release 包检查 8/8 ×2。
- 审计：`blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。
- 契约与存储：`contract_extract.py --check`、`storage_inventory.py --check` 通过；23 methods / 42 features / 13 operations / 43 MCP tools / 22 storage paths 未变。

## 已完成任务与证据

| 任务 | 主要文件 | 验证 |
| --- | --- | --- |
| 1 文档口径 | `MQTT_CAPTURE.md`、`SKILL.md`、`docs/README.md`、`README_OHOS.md`、`docs/ohos-tracked-verification-evidence.md` | 失效 Flutter/Android 命令与 `.codeartsdoer` 链接已改；契约检查通过 |
| 2 仓库治理 | `.gitignore`、`ohos/.gitignore`、`ohos/entry/.gitignore` | 删除失效平台段；`git check-ignore` 验证 `*.log`、`build/`、`.sign/`、`build-profile.json5`、`dist` 仍生效；dist 与日志仅给方案未执行 |
| 3 设备验收矩阵 | `tool/device_acceptance.py`、`docs/ohos-device-acceptance-matrix.md`、`test/ohos_device_acceptance_test.cjs` | dry-run/脱敏/缺设备 blocked/5.14 契约/5.4 失败仍清理，5/5 通过；无授权设备，未改审计 |
| 4 协议边界 | `native-backend/src/runtime/protocol.cpp`、`src/http2/hpack.cpp`、`tests/test_production_protocol.cpp`、`tests/test_http2.cpp`、`docs/ohos-upstream-h2.md` | 只接受 h2 的源站、70000 字节流控、POST 正文往返、不透明隧道标注；ALPN 关闭变异后新用例失败 |
| 5 安全加固 | `src/mcp/*`、`runtime/native_backend.cpp`、`runtime/editor.cpp`、`export/redaction.cpp`、`script/host.cpp`、ArkTS MCP 页与三语资源 | loopback、Bearer、默认脱敏、body/frame 拒绝、12 个确认工具（本轮为 12，工具总数 43）、脚本路径限制；相关 C++/Node 用例通过 |
| 6 性能基线 | `native-backend/tests/test_perf.cpp`、`tool/bench_native.py`、`tool/perf_baseline.json`、`tool/ci_native.ps1`、`docs/ohos-performance-baseline.md` | 首轮基线已记录；`-Perf` 非阻断、`-PerfCheck` 才阻断；缺口与 4 处隐患已列 |
| 7 CI 门禁 | `.github/workflows/native-gate.yml`、`docs/ohos-ci-gate.md` | YAML 解析通过；`publish-unsigned.yml` 无 diff；未在真实 runner 运行 |
| 8 错误路径 | ArkTS 错误码映射、`NativeUiStore`、`NativeCore`、三语资源、`contracts/baseline/ui-errors.json` | 初始化失败停止轮询、可重试、12 个错误码本地化与契约一致；正常/失败/取消用例通过 |
| 9 表单本地化 | `docs/ohos-native-form-coverage.md`、`test/ohos_native_ui_labels_test.cjs` | 42 功能均有承载界面；无原始 JSON 表单；schema 字段标题全覆盖，新测试通过 |
| 10 出站安全（第二轮） | `native-backend/src/tools/http_client.{h,cpp}`、`runtime/native_backend.cpp`、`mcp/dispatcher.cpp`、`remote/remote.cpp`、`runtime/editor.cpp`、`tools/replay.cpp`、`docs/ohos-outbound-egress-policy.md` | 地址分类 + 双档策略 + 总时长 + 正文上限；`ADV.http` 27 条分类断言与 6 组运行时用例通过；`send_request` 拒 loopback，`replay_flow` 保持可用 |
| 11 依赖可复现（第二轮） | `tool/deps_inventory.py`、`docs/native-dependencies.md`、`third_party/README.md`、`third_party/quickjs-c-bridge/AQUASCOPE-SOURCE.md`、`tool/ci_native.ps1` | 依赖表、固定值与许可证记录入库；`--check` 纳入门禁；清空 `build/native-host` 后重新配置并跑完 63 项测试通过 |

## 审查发现

1. **已修复（阻断级）**：HPACK 解码把 `01xxxxxx` 误判为 `001xxxxx` 动态表尺寸更新，名字索引 ≥32（如 `date`）时破坏 Node h2 源站响应。修复后新增 `literal name index 33 ...` 回归；变异条件为恢复旧位掩码。
2. **已修复（测试级）**：Node h2 测试源站同时注册 `stream` 与 `request`，升级后两条回调都写响应。改为只走 h2 面，避免假失败。
3. **已知边界（不阻断）**：上游 h2 不复用连接、SSE 在上游 h2 下整段缓冲、h2c CONNECT 仍为不透明隧道（已标注 `TCP tunnel`/`TLS tunnel`）。
4. **已知边界（安全）**：`confirm:true` 不是真人审批；关闭保护后可读原始正文；`remote_url` 拉取/缓存仍未实现。
   - 2026-12-10 第二轮已收口：脚本 `fetch` 与 MCP `send_request` 改为 public-only 出站策略（拒 loopback/私网/链路本地/组播/保留/云元数据，按解析后地址判定），总时长按墙钟预算生效，脚本正文上限 8 MiB，3xx 不跟随 `Location`。用户手输、重放、远程设备与上报 webhook 保持局域网可达。详见 `docs/ohos-outbound-egress-policy.md`。剩余边界：脚本仍可访问任意公网、WebSocket 判定与连接之间有窗口、链路本地场景不可用。
5. **已知边界（验收）**：11 项设备项仍 `unverified`；`hdc list targets` 为空，本轮未操作设备/VPN。
6. **已知边界（性能）**：端到端转发吞吐、解压、历史加载、HAR 导出未建立基准；主机数据不代表设备。
7. **已知边界（CI）**：自托管工作流未实际运行；runner 需本机提供 `ohos/build-profile.json5` 与 SDK。
8. **已知边界（可复现构建）**：首次 OHOS 构建仍需联网取 OpenSSL 3.0.15 归档（已固定 SHA-256）；SDK 26.0.1.120 由外部安装、未做版本断言；宿主 zlib/brotli/OpenSSL 随 MSYS2 漂移（宿主 brotli 1.2.1 对 vendored 1.1.0）；产物字节级复现未断言。详见 `docs/native-dependencies.md`。

## 需要用户决策

- `dist/unsigned/Aquascope-1.0.0-unsigned.hap`（约 9.8 MB）：已复核查证，**不能直接 `git rm --cached`**。`tool/publish_unsigned.ps1` 会把 HAP 提交进标签，`.github/workflows/publish-unsigned.yml` 在标签检出的 `dist/unsigned/` 中校验并上传该文件（`publish-unsigned.yml:57-67,108`）；移除后发布会报 `artifact not found`。本轮保持跟踪；若要瘦身，需要先单独改造发布链路（改用 Git LFS 并在 workflow 开启 `lfs: true`，或改由自托管构建产出资产），这属于新的发布行为变更。
- 根目录 13 个 `build_*.log`（合计约 2.32 MB）：已归档到被忽略的 `build/logs/20261210/`，根目录不再堆积；未删除内容。
- 是否在真实自托管 runner 上首次运行 `native-gate.yml`，以及是否需要启用 `-PerfCheck`：本机无法注册 runner，仍需外部执行。

## 评分（1-5）

- 范围与证据：4/5。九项均有可复现证据，但设备项与 CI runner 未实测。
- 代码质量与不变量：4/5。契约、存储、拦截器与工具数量保持不变；上游 h2 仍有未覆盖场景。
- 如实性：5/5。未改审计判定、未删用例、未放宽断言；失败与边界均保留。

结论：在“无授权设备、无自托管 runner”的当前条件下，可交付的代码、文档、脚本与主机证据已完成；设备验收与真实 CI 运行仍需外部条件。
