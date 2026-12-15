# 九项治理与第二轮优化交付审查

审查日期：2026-12-10；第二轮复核与补充：2026-12-11。范围：用户批准的第一轮九条提示词，以及第二轮 `OPTIMIZATION_PROMPTS_ROUND2.md` 的九项。本文件只记录证据与残余风险，不替代设备验收或真实 CI 运行。

## 最终门禁

2026-12-11 最后一次完整命令：

`powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"`

日志 `build/ci-r3-p1.log`（上一轮 `build/ci-r2-p6b.log`），退出码 0：

- CTest 64/64；Node 159/159；兼容样例 26/26；Debug/Release 包检查 8/8 ×2。
- 审计：`blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。
- 契约与存储：`contract_extract.py --check`、`storage_inventory.py --check`、`deps_inventory.py --check` 通过；23 methods / 42 features / 13 operations / 43 MCP tools / 22 storage paths 未变。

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
| 10 出站安全（第二轮） | `native-backend/src/tools/http_client.{h,cpp}`、`runtime/native_backend.cpp`、`mcp/dispatcher.cpp`、`remote/remote.cpp`、`runtime/editor.cpp`、`tools/replay.cpp`、`docs/ohos-outbound-egress-policy.md` | 地址分类 + 双档策略 + 总时长 + 正文上限；`ADV.http` 地址分类与运行时用例通过；`send_request` 拒 loopback，`replay_flow` 保持可用 |
| 11 依赖可复现（第二轮） | `tool/deps_inventory.py`、`docs/native-dependencies.md`、`third_party/README.md`、`third_party/quickjs-c-bridge/AQUASCOPE-SOURCE.md`、`tool/ci_native.ps1` | 依赖表、固定值与许可证记录入库；`--check` 纳入门禁；清空 `build/native-host` 后重新配置并跑完 63 项测试通过 |
| R2-1 出站安全补充 | `tools/http_client.*`、`mcp/rules.cpp`、`script/host.*`、`runtime/native_backend.cpp`、`rule_engine.cpp`、`docs/ohos-outbound-egress-policy.md` | URL/method/header 注入拒绝且不连接；`remote_url` 仅校验并持久化、仍不拉取；fetch 正文 8 MiB、1500 ms 且受脚本剩余 deadline 约束；活动读取可取消；C++ 异常不穿 QuickJS C 边界；相关 C++ 用例通过 |
| R2-3 性能 | `tests/test_perf_p3.cpp`、`common/match.cpp`、`tool/bench_native.py`、`tool/perf_baseline.json`、`docs/ohos-performance-baseline.md` | 新增 HTTP/1.1、h2c 夹具、解压、历史、HAR、组合规则指标；`wildcard200k` 约 1743→102 ms；`-Perf`/`-PerfCheck` 保持非阻断/显式阻断；设备与大正文 RSS 未测 |
| R2-4 解析健壮性 | `http1/parser.cpp`、`http2/{frame,hpack}.cpp`、`tests/test_http1.cpp`、`test_http2.cpp`、`test/ohos_vpn_regression_test.cjs`、`docs/ohos-parser-hardening.md` | 确定性畸形/截断语料与修复；头部上限、冲突/溢出长度、ERANGE、版本/token、帧长度/流 ID、HPACK 索引/Huffman/CONTINUATION/动态表上限；逐项变异记录；2026-12-11 复核 sanitizer 与 libFuzzer 均不可用（无 libasan/libubsan、clang 仅 builtins/fuzzer/profile 且 `-fsanitize=fuzzer` 不支持 mingw 目标、无 cl.exe），`AQUASCOPE_SANITIZE=ON` 实测明确报错，未声称 sanitizer 通过 |
| R2-5 发布瘦身方案 | `docs/github-unsigned-release.md` | A Git LFS / B 自托管现场构建 / C 保持现状对比；推荐条件与临时标签验证清单；**未执行迁移、未改发布 workflow、未改写历史**，等待用户选择 |
| R2-6 h2 边界补充 | `runtime/protocol.cpp`、`runtime/capture_session.{h,cpp}`、`export/exporter.cpp`、ArkTS 列表/详情状态、`tests/test_production_protocol.cpp`、`docs/ohos-upstream-h2.md` | h2c CONNECT 仍为字节隧道但 UI/搜索/HAR 明确标为不透明；上游 h2 SSE 头/首事件在 END_STREAM 前转发并记录 bytes/frames；h2 101 明确不支持；2026-12-11 先补齐串行复用，随后按第三轮提示词 1 实现**同连接并发多流**（每流队列、单读者 demux、RST 单流隔离、GOAWAY 广播、SETTINGS 并发度、每源站 4/全局 64 硬上限、创建预留、30s 池满等待、幂等重试）；并发/RST/GOAWAY/上限用例连续 5 轮通过，`max_concurrent=1` 变异被杀死 |
| R3-1 并发 h2 与传输修复 | `runtime/protocol.cpp`、`net/stream.{h,cpp}`、`tests/test_production_protocol.cpp`、`docs/ohos-upstream-h2.md` | 多路复用之外修复两个被并发读暴露的既有缺陷：自定义 BIO 在 `SO_RCVTIMEO`/WOULDBLOCK 时未设置 retry 标志导致 SSL 对象被污染；`Stream::Read` 现在记录并区分可重试与致命读错误，socket 读写由同一 I/O 锁串行。新增 4 组场景（6 流共享、RST 隔离、GOAWAY、`MAX_CONCURRENT_STREAMS=1` 下 8 流与保留上限）；完整门禁 `build/ci-r3-p1.log` 通过 |
| R2-7 CI 静态落地核查 | `.github/workflows/native-gate.yml`、`docs/ohos-ci-gate.md`、`test/test_native_only.py` | 改为 PS 5.1、补 ctest/Python 3.12 预检、修 Node summary 正则；`clean:false` 防删 runner-local 签名配置；禁 fork PR 在该 runner 执行；静态断言 7/7；**真实成功/失败运行未发生** |
| R2-8/9 设备准备 | `tool/device_acceptance.py --dry-run`、`docs/ohos-device-acceptance-matrix.md`、`docs/ohos-native-form-coverage.md` | 2026-12-11 dry-run 报告 `build/device-test/dryrun-round2.json`：11/11 blocked、targetCount=0；未操作设备/VPN，未改审计；UI 字体/暗色/长列表/键盘/保存面板仍待实机 |

## 审查发现

1. **已修复（阻断级）**：HPACK 解码把 `01xxxxxx` 误判为 `001xxxxx` 动态表尺寸更新，名字索引 ≥32（如 `date`）时破坏 Node h2 源站响应。修复后新增 `literal name index 33 ...` 回归；变异条件为恢复旧位掩码。
2. **已修复（测试级）**：Node h2 测试源站同时注册 `stream` 与 `request`，升级后两条回调都写响应。改为只走 h2 面，避免假失败。
3. **已知边界（不阻断）**：上游 h2 已支持同连接并发多流（2026-12-11），但不实现 h2 优先级树与服务端推送；h2c CONNECT 仍为不透明隧道（已标注 `TCP tunnel`/`TLS tunnel`，并进入列表、搜索与 HAR 元数据）。上游 h2 SSE 已改为逐 DATA 转发，101 明确返回 `upstream_h2_upgrade_not_supported`；没有实现事件重放或 WebSocket over h2。
4. **已知边界（安全）**：`confirm:true` 不是真人审批；关闭保护后可读原始正文；`remote_url` 拉取/缓存仍未实现。
   - 2026-12-10 第二轮已收口：脚本 `fetch` 与 MCP `send_request` 改为 public-only 出站策略（拒 loopback/私网/链路本地/组播/保留/云元数据，按解析后地址判定），总时长按墙钟预算生效，脚本正文上限 8 MiB，3xx 不跟随 `Location`。用户手输、重放、远程设备与上报 webhook 保持局域网可达。详见 `docs/ohos-outbound-egress-policy.md`。
   - 2026-12-11 补充：脚本 fetch 可随代理运行状态取消并继承脚本剩余 deadline；但 DNS 与阻塞 connect 仍不能即时中断，WebSocket 判定与连接之间仍有窗口，脚本仍可访问任意公网，链路本地场景不可用。`remote_url` 的新校验只防止危险字段持久化，不代表远程内容已被下载或执行。
5. **已知边界（验收）**：11 项设备项仍 `unverified`；`hdc list targets` 为空，本轮未操作设备/VPN。`--dry-run` 的 11 个 blocked 是预期证据不完整状态，不是失败，也不是通过。
6. **已知边界（性能）**：已补 HTTP/1.1、h2c 测试流、解压、历史、HAR 与组合规则基准；设备转发/VPN、大正文 RSS、zip 导出、>2000 条历史、真实压缩流量与 h2 SSE 长连接性能仍未测。主机数据不代表设备。
7. **已知边界（CI）**：自托管工作流仍未真实运行。本机前置齐全，但无 `.runner` 注册/进程，GitHub 无 `Native gate` run；成功运行、故意失败运行、artifact 下载与分支保护均待外部执行。当前本地提交也尚未推送。
8. **已知边界（可复现构建）**：首次 OHOS 构建仍需联网取 OpenSSL 3.0.15 归档（已固定 SHA-256）；SDK 26.0.1.120 由外部安装、未做版本断言；宿主 zlib/brotli/OpenSSL 随 MSYS2 漂移（宿主 brotli 1.2.1 对 vendored 1.1.0）；产物字节级复现未断言。详见 `docs/native-dependencies.md`。
9. **已知边界（解析测试）**：仍缺 IPv6 扩展头、QUIC、TLS record 层模糊语料与真实网络随机变异；ASan/UBSan 因本机 GCC 缺运行库未执行。不得把 CTest 畸形语料通过表述为“已完成模糊测试/sanitizer 验证”。

## 需要用户决策

- `dist/unsigned/Aquascope-1.0.0-unsigned.hap`（约 9.8 MB）：方案对比已写入 `docs/github-unsigned-release.md`。**2026-12-11 用户明确选择“暂保持现状”（C）**，所以本轮不迁移 LFS、不改自托管发布、不取消跟踪 HAP、不改写历史；后续变更需重新获批。
- 根目录 13 个 `build_*.log`（合计约 2.32 MB）：已归档到被忽略的 `build/logs/20261210/`，根目录不再堆积；未删除内容。
- **2026-12-11 用户选择暂不提供 runner/设备**：R2-7 真实运行、R2-8/9 设备与实机 UI 继续保持未验证；不提交、不推送也未获明确授权，因此当前改动只在工作区。是否启用 `-PerfCheck` 仍由以后决定。

## 评分（1-5）

- 范围与证据：4/5。九项均有可复现证据，但设备项与 CI runner 未实测。
- 代码质量与不变量：4/5。契约、存储、拦截器与工具数量保持不变；上游 h2 仍有未覆盖场景。
- 如实性：5/5。未改审计判定、未删用例、未放宽断言；失败与边界均保留。

结论：第二轮本地可做的代码、测试、基准与方案已落地（含 2026-12-11 补齐的上游 h2 串行连接复用）；R2-5 执行、R2-7 真实成功/失败运行、R2-8/9 设备与实机 UI 仍需你的选择、授权设备或外部 runner。目标尚不能按“9 项全部验收完成”标记完成。

---

# R4 追加证据（2026-12-11/12，第四轮）

本节只追加，不改写以上 R2/R3 结论。依据 `OPTIMIZATION_PROMPTS_ROUND4.md` 与 `GOAL_ROUND4.md`；未提交、未推送、未改历史。工作区还包含此前几轮未提交改动，以下文件清单按本轮实际触碰分组，不把全部 63 个变更文件都算作 R4 新增。

## 1. 门禁与基线

- P0：`build/ci-r4-p0.log`，`CI_EXIT=0`；CTest 64/64、Node 159/159；审计 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。
- P1 检查点：`build/ci-r4-p1.log`，退出 0；提示词 1/2 后 CTest 64/64、Node 159/159。
- **最终完整门禁**：`build/ci-r4-final3.log`，`build/ci-r4-final3.exit.txt` 为 `CI_EXIT=0`（前一次 `ci-r4-final2.log` 也为 0，最终差异是补齐 frame 预览上限与性能夹具）。CTest **64/64**、Node **162/162 pass / 0 fail**（新增 3 个顶层 VPN 语料用例；其余新增断言位于既有测试可执行文件）；Debug/Release HAP 均构建并通过 native-only 内容检查。
- 最终审计：`blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`；`23 methods / 42 features / 13 operations / 43 MCP tools / 22 storage paths` 与 `flutter.` 前缀未变。`contract_extract.py --check`、`storage_inventory.py --check`、`check_native_only.py` 均通过。
- SDK 实际元数据：`<SDK>/default/openharmony/ets/oh-uni-package.json`，`apiVersion=26`、`platformVersion=26.0.1`、`version=26.0.1.120`、`releaseType=Beta1`。最终 HAP 内 `module.json`：`minAPIVersion=targetAPIVersion=260001026`、`compileSdkVersion=26.0.1.120`、`apiReleaseType=Beta1`。
- 产物指纹：`build/artifact-hashes-debug.json`、`build/artifact-hashes-release.json`，直接从对应 HAP 记录四个 `.so` 的 SHA-256/大小及上述 API 字段；仅为 fingerprint，不是字节级可复现证明。

## 2. 九项状态

| # | 状态 | 本轮证据 / 未完成边界 |
| --- | --- | --- |
| 1 出站四条边 | **完成（本地）** | 重定向默认不跟随、仅 local opt-in 且逐跳重分类/剥离凭据/降级拒绝/共享预算；WS 解析后地址钉扎；TLS 失败细分；`remote_url` 明确只保存不拉取。新增/更新 `TestRedirectFollowOptIn`、`TestRedirectHopLimit`、`TestWebSocketBlockedBeforeConnect`、`TestTlsFailureClassification`；跨源变异 KILLED。TLS 新错误码未入 UI 契约，三语本地化仍待获批。 |
| 2 依赖与可复现 | **完成（本地）** | `build/deps-cache` 固定 SHA-256 缓存、缺失默认报错、`-AllowDownload` 显式联网；SDK 断言接入 `deps_inventory`/门禁；HAP+四 `.so` 指纹。无效代理下缓存命中 `build/ci-r4-p1-offline-cache.log` 退出 0；缺失 `...offline-missing.log` 退出 1；损坏归档 `...offline-corrupt.log` 哈希不符退出 1；把脚本内固定 SHA-256 改为全零后缓存校验同样拒绝（`build/r4-deps-mutation2.log` 为 `OpenSSL archive hash mismatch`，退出 1），随后逐字节恢复并确认脚本解析 0 错误、`deps_inventory --check` 通过；SDK 人为不匹配退出 1、覆盖开关退出 0。 |
| 3 性能缺口 | **完成（主机范围）；设备未验证** | 新增 1 KiB/1/8/64 MiB 独立进程峰值 WS、2k/20k/100k 历史与归档/搜索、1k/10k HAR/zip、1/8 MiB 文本/二进制解压、h2 SSE 60s 与 200 事件延迟；普通缓冲加 64 MiB 上限、解压比 512x+1 MiB 地板、frame 预览 2,000 条/记录。64 MiB 抓包普通响应峰值 136.82 MiB，SSE+frame 约 18.11 MiB 且不随 8→64 MiB 增长；SSE 单次 loopback avg/P95 0.127/0.197 ms。5 次 p2/p3 样本用于 `-PerfCheck` 白名单建议；默认仍不开启，本轮未向 `perf_baseline.json` 写入新指标/新值（该文件在工作区的既有改动来自前一轮）。设备 RSS/帧率、普通正文流式重构仍未做。 |
| 4 解析与 sanitizer | **完成（语料与结论）；sanitizer 阻塞于工具链** | 发现真实自写解析在 ArkTS `VpnHost.ets`，经批准补 TLS/SNI 与 IPv6 扩展头/分片语料，VPN Node 16/16；IPv6 长度与 record 边界变异均 KILLED。ASan/UBSan 仍不可运行：无 `cl.exe`/VS、WSL 未安装（退出 50），已给 MSVC/WSL2 可复现步骤，未声称通过；QUIC/真实随机变异/模糊测试未做。 |
| 5 发布瘦身 | **就绪，等批准** | `docs/github-unsigned-release.md` 追加量化（packs 2.68 MiB、dist 历史 11 blob/9.40 MiB/5 commits/1 tag、LFS 未装）与 A/B 执行单、回滚；继续 C，未改 `publish-unsigned.yml`、未装 LFS、未碰历史。 |
| 6 h2 完整性 | **完成（本地）；CONNECT 仅方案** | trailers 丢弃并以内部响应头计入抓包/HAR、不上客户端线；GOAWAY last-stream-id 控制重试；空响应/零 DATA/RST/提前断连用例；SSE 单事件/行 1 MiB 上限。60s h2 空闲实测 `SSE_H2_IDLE_MS=60036.6`、0 failures（`build/r4-sse-h2-idle60.err`）。GOAWAY 与正文上限、SSE/压缩比变异均 KILLED。h2c CONNECT 仍为字节隧道，默认关闭的 `h2cStreamInspect` 仅为设计，未新增存储键/契约。 |
| 7 自托管 runner | **阻塞：no runner；执行单就绪** | 无 `.runner`/Runner 进程/真实 Native gate URL。workflow 预检补 SDK 26.0.1.120、20 GB、长路径，证据增加 SDK/API 字段；`docs/ohos-ci-gate.md` 有注册、成功、故意失败与回滚步骤。本地 7 项 native-only 测试通过不冒充 CI。 |
| 8 11 项设备验收 | **阻塞：no authorized device；执行单就绪** | `hdc list targets=[Empty]`；dry-run 退出 2、`{"blocked":11}`（`build/device-test/2026-12-11/`）。`docs/ohos-device-acceptance-matrix.md` 记录授权需求、顺序、证据格式、API26 观测与回滚；`unverified` 未改。 |
| 9 实机 UI | **阻塞：no device；矩阵/执行单就绪** | `ohos_native_ui_labels_test.cjs` 9/9 仅证明标签/编码；字号×主题×形态、2000+ 列表 A/B、键盘、保存面板矩阵已写入 `docs/ohos-native-form-coverage.md`。无截图/录屏，未改 UI 或标签期望，未减少 `unverified`。 |

## 3. 本轮新增的最小所有权例外（均已分别询问并获批准）

1. `codec/compression.{h,cpp}`、`tests/test_codec.cpp`：压缩比上限（提示词 3）。
2. `runtime/protocol.cpp`、`tests/test_production_protocol.cpp`：64 MiB 普通正文累计上限（提示词 3），同时用于提示词 6。
3. `VpnHost.ets`、`VpnPacket.ets`、`VpnTunnel.ets`、`test/ohos_vpn_regression_test.cjs`：真实 ArkTS TLS/IPv6 解析语料与边界（提示词 4）。
4. `streams/sse.{h,cpp}`、`tests/test_streams.cpp`：SSE 单事件/行上限（提示词 6）。
5. `query/capture_index.{h,cpp}`、`tests/test_query.cpp`：长 SSE/WS 的内存 frame 预览原先无界；经提示词 3 授权后补 2,000 条/记录上限与 clipped 标记（不新增 DTO/HAR 字段，正文仍全部进 BodyStore）。
6. `tool/ci_native.ps1`：SDK 显式断言、非阻断产物指纹、`p3x` 非阻断性能采集（提示词 2 第 5 条与提示词 3 接线）。

未改 `native-backend/CMakeLists.txt` 的 HAP 源文件列表；仅给宿主 p3 测试加入既有 `export/zip.cpp` 与 psapi。未改拦截器顺序、通配符、存储路径、契约计数、HAR 既有字段或 CONNECT 默认语义。

## 4. 仍未验证 / 需要用户决策

- **设备**：11 项功能验收、实机 UI/帧率/内存、VPN 授权拒绝、后台取消、CA/mTLS、保存面板、旧数据迁移；需 API26 授权设备与明确许可。
- **runner**：注册、推送授权、成功与故意失败两次真实运行、artifact 哈希与分支保护。
- **sanitizer/fuzz**：需安装带 ASan 的 MSVC 或启用 WSL2/Linux；当前不得标记通过。
- **发布**：A/B 迁移需重新批准；当前继续 C。是否启用 `-PerfCheck` 也需另行批准，建议仅对白名单稳定子集。
- **产品缺口**：普通大正文仍整段缓冲（已有 64 MiB 上限），HAR 末尾为算 SHA-256 会重读全文件，zip writer 尚未接入正式导出入口，HAR 归档末页与全量搜索仍线性；这些均有实测方案，未做未经验证的持久化/协议重构。
- **出站文案**：TLS 细分错误码要进入三语 UI，需先批准扩展错误契约；当前未知码回退原文。

**工作区状态**：所有改动未提交、未推送；`master` 仍领先 `origin/master` 3 个既有提交。未读取 `.sign/**`、`ohos/build-profile.json5` 或 `local.properties`，未安装系统包、未改 git 历史。

---

# R4 后续 UI 优化证据（2026-12-12，只追加）

用户要求完成 R4 后继续优化完善 UI，并授权自动选择方案、无需逐项审批。本轮沿用既有配色、卡片与三语体系，未改业务契约、持久化格式、存储路径、拦截器或错误码。

## 改动与理由

1. **减少无效列表刷新**：`NativeTrafficItem.sameSummary()` 比较全部展示字段；`NativeUiStore.apply()` 仅在成员、顺序或字段变化时发布 `nativeUiItems`。相同快照仍更新运行状态、总数、错误与外观，既有行对象和 `@ObjectLink` 保持不变。
2. **空态可恢复**：新增独立 `NativeEmptyState.ets`，接入历史、收藏、暂停、重放、规则、工具箱；抓包页保留专属空态并增加启动抓包、全部记录或重置筛选动作。历史归档空态可直接导入 HAR，暂停空态可前往断点规则。
3. **选择与朗读语义**：新增 `NativeSegmentButton.ets`，以 `@Prop` 而不是 `@Builder` 值参数承载选中态，避免高亮不刷新；补 `accessibilitySelected`、请求状态/元数据/长按说明，底部导航同步选中状态。
4. **可读性与触控**：浅色 muted/success/代码色在静态 surface/track/tint 上达到 4.5:1；派生 accent 同时对 track 与其自身 10% 混合底色做亮/暗两套 4.5:1 校验，保存的 accent 不改写。主要操作最小高度向 44vp 收口，表单排序按钮由 40vp 提升至 44vp。
5. **键盘**：根 `UIContext` 设置 `RESIZE_WITH_CARET`，表单和工具仍由可滚动列表承载。实际软键盘遮挡、焦点跟随、返回与回弹未在设备上验证。
6. **测试支撑**：`test/support/native_runtime.cjs` 在显式提供 `DEVECO_SDK_HOME` 时不再读取 `ohos/local.properties`。这是测试路径的隐私/确定性收紧，不改变未提供环境变量时的既有行为。

## 验证证据

- 最终完整门禁（含动态 10% accent 底色校验）：`build/ci-r4-ui-final2.log`，退出码文件 `build/ci-r4-ui-final2.exit.txt` 为 `CI_EXIT=0`；此前 `ci-r4-ui-final.log` 也为 0，但不包含最后加强的 tint 算法。
- CTest **64/64 passed**；Node **165/165 pass / 0 fail**（R4 基线 162，新增 3 个顶层测试：相同快照不重复发布、空态/选择语义、颜色对比度；另有既有调色板与迁移断言加强）。
- Debug/Release HAP 均构建、签名并通过 native-only 内容检查；SDK 仍为 API 26 / 26.0.1.120 / `minAPIVersion=targetAPIVersion=260001026`。
- 最终审计：`blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。23/42/13/43/22 契约计数与 `flutter.` 前缀未变。
- `contract_extract.py --check`、`storage_inventory.py --check`、`check_native_only.py` 通过；`git diff --check`（本轮关键文件）退出 0。
- 过程失败均保留：`build/ui-debug-hap.log` 记录首轮 ArkTS 的 ResourceStr/导入/枚举错误，修复后 `ui-debug-hap2/3/4.log` 成功；`build/ci-r4-ui2.log` 记录拆分共享组件前的 Node 失败，最终 `ui3` 与 `ui-final` 完整通过。没有删除失败日志或改审计结论。

## 未验证 / 边界

- 2026-12-12 `hdc list targets=[Empty]`；`tool/device_acceptance.py --dry-run` 退出 **2**、`{"blocked":11}`，报告 `build/device-test/2026-12-12/acceptance-044933.json`。
- 未取得新设备截图/录屏，因此不声称实机视觉、字号放大、暗色、横屏/分屏、2000+ 列表帧率/内存、软键盘或保存面板通过；`unverified=11` 未减少。
- 本轮没有将历史/收藏/重放等有原生分页或数量边界的 `ForEach` 贸然改为新的虚拟列表；抓包主列表继续使用已验证的 `LazyForEach` 与内存优化策略。
- 所有改动仍未提交、未推送；未读取签名配置或 `local.properties`。后续实机步骤已追加至 `docs/ohos-native-ui-device-followup.md`。

---

# HarmonyOS 6.0+ 兼容收口（2026-12-12，只追加）

用户先后要求“对更多 SDK 兼容”和“只支持鸿蒙系统 6.0 以上系统”。最终范围以此为准：**最低 HarmonyOS 6.0 / API 20，不再追求 API 12–19**；编译工具链继续使用已锁定的 API 26 / 26.0.1.120。

## 实施

1. 公开配置 `ohos/build-profile.example.json5` 与 native 探针模板改为 `compatibleSdkVersion: "6.0.0(20)"`。README 三语明确“HarmonyOS 6.0（API 20）及以上”。
2. 新增 `tool/build_sdk_compat.ps1`：在 `build/sdk-compat/` 生成隔离、无签名工程，不读取或复制受保护的根 `build-profile.json5`/`local.properties`；构建完整 ArkTS+NDK HAP，校验 `module.json` 的 `minAPIVersion`，并把官方“API supported since …”高版本警告作为失败。支持 20/21/22 的版本映射，拒绝低于 60000020 的目标。
3. `ci_native.ps1` 默认增加 API 20 完整兼容包及其 9 项内容测试；仅本地调试可用 `-SkipCompatBuild`，发布证据不得跳过。缺少 OpenSSL 时先执行既有固定 SHA-256 校验的 OHOS 构建。
4. `ohos_native_build_test.py` 新增最低系统断言：公开模板必须为 6.0.0(20)，交付 HAP `minAPIVersion >= 60000020`；显式提供 `DEVECO_SDK_HOME` 时不再读取 `local.properties`。
5. 移除 API 26 专属 `@Env/WithEnv` 与两处 `LazyForEachMemOptStrategy` 第三参数；字号改为 `EntryAbility` 启动及配置变化时通过应用级 `setFontSizeScale` 夹取到 0.9–1.3。状态点由 API 26 资源色 `Circle.fill` 改为通用 `Row.backgroundColor`。VPN `protectProcessNet`（API 22）继续通过结构接口与 `typeof` 保护。
6. 为 API 12–17 临时加入的 CA/分享/字号降级分支已撤回；API 20 本身包含系统 CA 路径、分享完成事件、`RESIZE_WITH_CARET` 和 `accessibilitySelected`。UI 优化中的空态、刷新收敛、对比度与语义保留。

## 构建与测试矩阵

| 档位 | 实际结果 | `minAPIVersion` | 高版本 API 警告 | 原生库 | 证据 |
| --- | --- | ---: | ---: | ---: | --- |
| API 20 / 6.0.0 | 完整 Debug HAP + 9/9 包测试 | 60000020 | 0 | 4 | `build/sdk-compat/artifacts/api20-20261212-060635.json` |
| API 21 / 6.0.1 | 完整 Debug HAP | 60001021 | 0 | 4 | `build/sdk-compat/artifacts/api21-20261212-055228.json` |
| API 22 / 6.0.2 | 完整 Debug HAP | 60002022 | 0 | 4 | `build/sdk-compat/artifacts/api22-20261212-055239.json` |
| API 26 / 当前发布 SDK | Debug/Release HAP + 各 9/9 包测试 | 以本机受保护配置的实际产物为准；本次门禁通过 ≥60000020 断言 | 不适用 | 4 | `build/ci-harmonyos6-final.log` |

最终完整门禁：`build/ci-harmonyos6-final.exit.txt` 为 **CI_EXIT=0**；CTest **64/64**，Node **165/165 pass / 0 fail**，API 20 包与 Debug/Release 包均 **9/9**。审计保持 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`；23/42/13/43/22 契约计数未变。`git diff --check` 通过。

API 20 无签名安装包：`build/sdk-compat/artifacts/Aquascope-api20-debug-unsigned.hap`（15,104,679 字节，最终门禁重新生成）。

## 边界与未验证项

- 本机只安装了 **API 26 SDK**。上述 20/21/22 是使用该编译器、以较低 `compatibleSdkVersion` 完成的构建和官方 API 警告检查，**没有安装或调用 API 20/21/22 旧版 SDK**，不能称为旧 SDK 工具链矩阵已验证。
- NDK 生成 `aarch64-linux-ohos` 通用目标，未得到显式 API 级别后缀；因此未证明所有原生系统符号或 syscall 在 6.0 上可用。需要旧设备运行验收，不能仅凭 HAP 与 DT_NEEDED 检查排除原生兼容问题。
- `hdc list targets=[Empty]`，没有 API 20–25 真机证据；API 26 的历史结果不外推。API 20–25 的安装、启动、VPN、CA、扫码/分享、键盘和长列表仍按设备矩阵待验，`unverified=11` 未减少。
- 按项目禁令，本轮未读取或修改 `ohos/build-profile.json5`，也未读取 `.sign/**`。因此本机既有签名工程若仍写 API 26，其签名包属于 6.0+，但**不是最低 API 20 包**。若要让正式签名包也声明 API 20，需在 DevEco 中把该产品的 `compatibleSdkVersion` 改为 `6.0.0(20)`，或由用户明确授权修改该文件后重新构建验证。
- 历史 `GOAL_ROUND4.md`、`OPTIMIZATION_PROMPTS_ROUND4.md` 与 R4 设备段落保留当时“API 26 独占/低于 26 blocked”的事实，不回写篡改；当前策略以本节及更新后的 README、CI 文档为准。

## 用户授权后的本机签名包落点（2026-12-12，追加）

用户随后明确授权修改受保护的 `ohos/build-profile.json5`。操作仅针对唯一的 `compatibleSdkVersion`：`26.0.1` → `6.0.0(20)`；`targetSdkVersion=26.0.1` 保持不变。未打印 signingConfigs、证书、Profile、密码或密钥内容，未读取 `.sign/**`。该本机文件仍被 Git 忽略，不属于提交差异。

重新运行完整门禁：`build/ci-signed-api20-final.exit.txt` 为 **CI_EXIT=0**，日志 `build/ci-signed-api20-final.log`。CTest **64/64**、Node **165/165**、API 20 隔离包及 Debug/Release 包测试各 **9/9**；审计仍为 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。

直接读取最终签名 HAP 的 `module.json`，结果如下；不是仅依据模板或构建命令推断：

| 配置 | 路径 | minAPIVersion | targetAPIVersion | compileSdkVersion | 原生库 | SHA-256 |
| --- | --- | ---: | ---: | --- | ---: | --- |
| Debug | `build/native-delivery/Debug/entry-default-signed.hap` | 60000020 | 260001026 | 26.0.1.120 / Beta1 | 4 | `30cee33052d2f378e7837d186c2073556dadfd19c2d0dd46ba8b8f292ccaea0f` |
| Release | `build/native-delivery/Release/entry-default-signed.hap` | 60000020 | 260001026 | 26.0.1.120 / Beta1 | 4 | `6308e04b71e5aa18b23b69e290097d7ce030dc550c9b850c6bb71cd9a105c960` |

使用 SDK 自带 `hap-sign-tool.jar verify-app` 对两个最终 HAP 独立校验，退出码均为 **0**，输出 `verify: Verify success` 与 `verify-app success`；日志位于 `build/sign-verification/{Debug,Release}-verify.log`。验证时临时导出的证书链和 Profile 已删除。

本次只证明签名产物的最低 API 声明、包内容与签名完整性；没有安装到设备，也没有改变 API 20–25 真机及原生 syscall 尚未验收的边界。

## 三层版本模型确认：26 基线 / 20–25 兼容 / 27+ 适配（2026-12-12，追加）

用户进一步明确：**“api26为版本基线 26以下为兼容 以上为适配”**。落地定义为：

| 范围 | 定位 | 当前要求与结论 |
| --- | --- | --- |
| **API 26 / 26.0.1.120** | 编译、目标与验收基线 | `targetSdkVersion=26.0.1`，HAP `targetAPIVersion=260001026`；SDK 与完整 CI 继续固定在该基线。 |
| **API 20–25** | 26 以下的向下兼容范围 | 最低为 HarmonyOS 6.0 / API 20 / `60000020`，不包含 API 12–19。兼容包只降低 `compatibleSdkVersion`，目标仍为 26；23–25 需使用准确系统版本映射另行构建。 |
| **API 27+** | 26 以上的向上适配范围 | 需对应 SDK、行为评审与设备验证；当前未安装更高版本 SDK，也无适配通过结论。不得因 `min/target=26` 或系统版本更高而预称完成。 |

实施：公开模板和 native 探针显式加入 `"targetSdkVersion": "26.0.1"`；`build_sdk_compat.ps1` 限定 `-Api 20–25`，校验 `SdkVersion` 与 `-Api` 一致，并要求最终 `targetAPIVersion=260001026`。`ohos_native_build_test.py` 同时断言最低 API 与目标基线，默认 `min=60000020`；其他兼容档位可通过 `AQUASCOPE_EXPECTED_MIN_API` 指定期望值。`AGENTS.md`、三语 README、CI/设备/发布文档已统一口径。

验证：首次 CI 在新增范围检查处失败，原因是把六位系统版本编码 `60000020` 错与 API 级别 `26000000` 比较；已改为读取括号中的 API 编号并重跑，不将失败的首次执行记为通过。修正后 `build/ci-version-model-api26-baseline.exit.txt` 为 **CI_EXIT=0**：CTest **64/64**、Node **165/165**，API 20 与 Debug/Release 包测试各 **9/9**；审计仍为 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。

补充兼容矩阵（均保持 `target=260001026`、高版本 API 警告 0、4 个 native 库，包测试 9/9）：

- API 20：`min=60000020`，结果 `build/sdk-compat/artifacts/api20-20261212-060635.json`（本轮 CI 重新生成同名 HAP）。
- API 21：`min=60001021`，结果 `build/sdk-compat/artifacts/api21-20261212-073618.json`。
- API 22：`min=60002022`，结果 `build/sdk-compat/artifacts/api22-20261212-073630.json`。

最终正式签名包直接读取值：Debug/Release 均为 `min=60000020`、`target=260001026`、`compile=26.0.1.120`。本次重建后的 SHA-256：

- Debug `build/native-delivery/Debug/entry-default-signed.hap`：`69a47e9a0bac1e275e22cbbee7099a1b83235b3d1a9bcbc309642881eb98c67f`。
- Release `build/native-delivery/Release/entry-default-signed.hap`：`4eed9fa9bcf23daeafdc28ccd16a8e91cd23683d04a9fd52d72408afe93cea60`。

`git diff --check` 通过。上述两个新哈希的 HAP 已重新通过官方 `verify-app`，Debug/Release 均退出 0 并输出 `Verify success` / `verify-app success`，日志仍为 `build/sign-verification/{Debug,Release}-verify.log`。设备、旧 SDK 与原生 syscall 边界不变，API 27+ 适配尚未开始。

## API 26 现有功能适配与 API 20–24 兼容实施（2026-12-12）

用户选择“现有功能全量适配”，不新增网络诊断页面或契约。规格与任务见 `.trae/specs/api26-adaptation-api20-compat/`；系统域矩阵见 `docs/ohos-ci-gate.md` 的“现有系统能力适配矩阵”。

### 本轮代码与测试

- 新增 `VpnAuthorization.ets`：通过 `await import('@ohos.net.vpnExtension')` 懒加载 API 26 `createVpnObserver`，兼容直接/default/vpnExtension 导出结构。generation 与 start token 共同隔离加载中停止、旧会话、重复回调；只在当前启动仍 starting 时发布 `vpn_authorization_denied`，允许事件不提前标记 running。注册失败、模块缺失和注销异常均不阻断原有启动路径。
- `EntryAbility` 在扩展启动前注册观察器，在状态完成、异常、停止及 UI 销毁时注销；新增三语拒绝原因。
- `VpnTunnel` 仅新增 `buildVpnConfigForTest()` 测试入口；新增白名单/黑名单自身排除、重复包名、API 20–21 无 `protectProcessNet` 回归。工作区原有 IPv6 分片改动不属于本轮新增，未回退。
- 未接入 `onMemoryLevel`：核实当前没有已存在的回调，也没有可安全独立清理的大型纯缓存；更新了 `docs/ohos-performance-baseline.md` 的失实描述，未清空用户数据或正在使用的列表状态。
- `build_sdk_compat.ps1` 增加官方映射 23=`6.1.0(23)`、24=`6.1.1(24)`；API 25 未在官方总清单列出，默认拒绝猜测。

### 最终验证

完整门禁 `build/ci-api26-adaptation-final2.exit.txt`：**CI_EXIT=0**，日志 `build/ci-api26-adaptation-final2.log`。CTest **64/64**、Node **175/175**；API 20、Debug、Release 包测试各 **9/9**。审计：`blocking=0`（审计 JSON 未单列 blocking 字段，整体门禁通过）、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`，契约计数未改。

20–24 最终完整 native Debug HAP 矩阵，日志 `build/api26-adapt2-api{20..24}.log` 与对应 `*-package.log`：

| API | compatibleSdkVersion | minAPIVersion | target | 高版本警告 | native 库 | 包测试 |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 20 | 6.0.0(20) | 60000020 | 260001026 | 0 | 4 | 9/9 |
| 21 | 6.0.1(21) | 60001021 | 260001026 | 0 | 4 | 9/9 |
| 22 | 6.0.2(22) | 60002022 | 260001026 | 0 | 4 | 9/9 |
| 23 | 6.1.0(23) | 60100023 | 260001026 | 0 | 4 | 9/9 |
| 24 | 6.1.1(24) | 60101024 | 260001026 | 0 | 4 | 9/9 |

API 24 初次包测试曾因规格把 `6.1.1` 的编码误写为 `60100024` 而失败；按编码规则和实际 HAP 更正为 `60101024` 后重跑通过，没有修改测试期望去迁就错误产物。

最终正式签名 HAP 直读均为 `min=60000020`、`target=260001026`、`compile=26.0.1.120`、4 个 native 库：

- Debug：15,291,261 bytes，SHA-256 `a655080d07f1c378c4df4cefd5e9db38d92647850a9bbcf8ac85de0d25279828`。
- Release：10,115,033 bytes，SHA-256 `fca70a761035c9683bda56bce0ab346e9c6f671d2471ef59f943c8eadd813c9a`。

### 未完成与边界

- `hdc list targets` 仍为 `[Empty]`，11 项设备审计未减少。授权弹窗、动态 import 的真实模块形态、VPN 防自环、CA、分享、后台、键盘/字体/长列表及内存行为均需真机验证。
- 20–24 均使用 API 26 编译器降低 compatibleSdkVersion，不是安装对应旧 SDK 编译；通用 `aarch64-linux-ohos` native 目标也不证明旧系统 syscall 兼容。
- API 20–21 没有 `protectProcessNet`，TCP/UDP `getSocketFd` 又始于 23；当前依赖自身包名过滤，真实防自环效果是低版本重点设备风险。
- API 25 映射未知；API 27+ 未开始适配。未执行 commit/push。独立复核结论将在 `.trae/specs/api26-adaptation-api20-compat/review.md` 记录。

### 独立复核后的竞态修复与最终重跑

第二次独立复核发现两个本地生命周期缺陷：动态 import pending 时停止，旧流程仍可能调用 `startVpnExtensionAbility`；系统后台取消未注销观察器。已在 `EntryAbility` 的 await 后增加 request/token 二次校验，并在 `stopForBackgroundCancellation()` 立即 `vpnAuthorization.stop()`。新增两个确定性异步回归，最终授权/竞态/观察器测试 10/10、VPN 全套 16/16。

最终完整门禁改用 `build/ci-api26-adaptation-final3.exit.txt`：**CI_EXIT=0**，CTest **64/64**、Node **177/177**，API 20/Debug/Release 包测试各 **9/9**，审计仍 `contract_mismatch=0`、`integration_errors=0`、`unverified=11`。正式签名包新哈希：

- Debug `ef8a22fa09dca7c7c10439dcade2bc5aa0eed2b0a4b6cba95d84da5642df5a5b`。
- Release `97e4cfa61203ac2fd39699d93330a9bac0d33bb9bd7573c123fa56ee27a5c3fa`。

以上述新哈希为准；先前 `final2` 计数与哈希仅保留为中间证据。设备矩阵已补充 `hdc -t <target> install -r <signed.hap>`、hilog 清理/导出/脱敏步骤，并明确 API 20–24/26 按实际设备 API 验收。

### 后续健壮性与后台轮询优化

在不增加产品功能、不改变原生契约的前提下完成三项小范围优化：

1. 启动等待超时不再先调用会递增 token 的 `cancelStart()`；`catch -> stopped(token, message)` 现在能把超时错误写入原会话。截止时若扩展已发布终态，running/error 优先于超时。预启动授权拒绝会阻止 `startVpnExtensionAbility`。
2. `VpnAuthorization` 在注册前发布 observer/callback/token，拒绝时先注销再通知，覆盖注册期间同步回调；旧回调重复触发不会重复拒绝。
3. `NativeUiStore` 前后台轮询间隔改为前台 500 ms、后台 2000 ms，重复生命周期事件保持单一定时器。

后台方案经过一次独立复核纠正：最初“后台完全停止轮询”会同时停止 `getSnapshot` 中的 MCP `platformCommand` 分发，可能使外部操作等待 30 秒，因此该方案未保留。最终实现继续后台命令泵，只降低快照频率。新增回归实际触发后台 `platformCommand id=7 enabled=false`，验证 `stopCapture` 一次及 `id=7` 成功回执；另覆盖同步拒绝、预启动拒绝、超时 token、截止时 running 优先。

最终证据：`build/ci-opt-final2.exit.txt` 为 **CI_EXIT=0**，CTest **64/64**、Node **182/182**、API20/Debug/Release 包测试各 **9/9**，审计 `unverified=11`、无 integration error。API 21–24 最终代码构建均 `COMPAT_OK`、warnings=0、native=4，包测试通过，日志为 `build/ci-opt-final2-api{21..24}.log` 及对应 `*-package.log`。第二次独立复查结论为 **PASS**，原 MCP 阻断项关闭；定向 UI 测试 26/26。

最终签名 HAP（官方 `verify-app` 均 exit 0、verify success）：

- Debug `86c92e5b649af0e78cf933a82bcfa44d20210f3f3e870e8f73d9f00e0704cbaf`。
- Release `6c8c3610c29c5e2cef4314aac74cbbfcf64b7a196946e1df91a480a3ff5b89e1`。

两者 `minAPIVersion=60000020`、`targetAPIVersion=260001026`。真实后台冻结、进程回收、MCP 30 秒端到端时延、授权弹窗和省电效果仍需真机；无设备状态未改变，未减少 11 项 unverified。未 commit/push。

### 快照单次解析优化

`NativeUiStore.refresh()` 原来对同一份 `getSnapshot` 输出执行两次 `JSON.parse`：一次在 `apply()` 内，另一次读取 `platformCommand`。本轮保留公共 `apply(string)`，新增内部 `parseSnapshot()` 与 `applySnapshot(state)`；轮询只解析一次，再把同一已验证对象用于 UI 和平台命令。校验、异常捕获、行复用和命令分发顺序不变。

新增测试对同一快照的解析次数计数：旧实现为 2，新实现为 1；原有畸形数据原子性、行顺序、主题和后台 MCP 回执测试全部保留。UI 与迁移定向测试 **35/35**，独立只读复核 **PASS**，确认 `applySnapshot` 不改写 state/row/command。

最终 `build/ci-snapshot-perf1.exit.txt`：**CI_EXIT=0**，CTest **64/64**、Node **183/183**、API20/Debug/Release 包测试各 **9/9**。API 24 另行重建并通过：`COMPAT_OK`、`minAPIVersion=60101024`、target=260001026、warnings=0、native=4、包测试 9/9；日志 `build/ci-snapshot-perf1-api24.log` 与 `...-package.log`。本轮未重新构建 API 21–23，不将旧构建作为本次源码证据。

最终签名 HAP 经 `verify-app` 验证成功：

- Debug `6e40b0173a17c7fb0c0ad3b56bd87cecc53bd30bba2709cc061c6c1f8a44f26d`。
- Release `3346175089dd07f3bac9100a0df9b7dcd3c29ee5376ad09c6ee5c98206c7f5e1`。

两者 min=60000020、target=260001026。优化结论仅为每轮快照 JSON 解析由 2 次降为 1 次；未进行真机耗时、CPU 或内存基准，不报告未经测量的提升百分比。未 commit/push。

### 解析后列表显示计算优化

在不改变布局、文案、搜索规则和导航的前提下，减少快照之后的重复派生计算：

1. `NativeTrafficItem` 缓存扁平化并小写化的搜索索引，以及时间/协议/大小/耗时元数据；只有 `sameSummary=false` 并执行 `update()` 时失效。空闲快照只更新 totals/running 等状态，不会反复清空缓存。
2. `NativeCaptureHome` 的正文和无障碍文本共用同一份 `metadataText()`；搜索关键词的空格分词从逐行执行改为每轮筛选一次。
3. `syncRows()` 基于同一份筛选结果生成 `domainRows`，域名 `ForEach` 不再在 build 中调用 `domains()` 并重复执行搜索。Map 首现顺序、计数、rowCount 和域名选择行为不变。

新增行缓存回归，验证搜索/元数据可重复读取、path/bytes 更新后失效、未变化快照不改变派生值。UI 与迁移定向测试 **36/36**；独立复核 **PASS**，确认 ArkTS V1 `@Observed` 私有缓存合法、搜索语义不变、`domainRows` 无 `@Watch` 循环。

最终 `build/ci-display-opt1.exit.txt`：**CI_EXIT=0**，CTest **64/64**、Node **184/184**、API20/Debug/Release 包测试各 **9/9**。API 24 最终代码构建 `COMPAT_OK`、min=60101024、target=260001026、warnings=0、native=4、包测试 9/9，日志 `build/ci-display-opt1-api24.log` 及 `...-package.log`。API 21–23 未在本轮重建。

最终签名 HAP 经官方 `verify-app` 成功：

- Debug `4dc19e1c3278e27ace8c5132c3e2b8b2a9557a5f80c6858e4cefd90bfa93bead`。
- Release `9cc64a09b6842935e2bf4787f055c607e27c52998752c798f60c4bd98401cd51`。

两者 min=60000020、target=260001026。尚未进行真机首次渲染、滚动帧率、域名分组刷新和无障碍朗读实测，因此不宣称具体帧率或续航提升。未 commit/push。

## R5 本地性能代码项（2026-12-12）

范围为 `OPTIMIZATION_PROMPTS_ROUND5.md` 的代码项 1–5、7；未执行需批准的契约扩展、`-PerfCheck`、Git 写操作、发布或设备事项。

1. 快照：`CaptureSession::SnapshotValue()` 消除 JSON 序列化→解析→再序列化；`CaptureIndex::revision` 与完整可见字段键共同缓存最终字符串。覆盖 Add/Update/UpdateIdentity/UpdateDetails/AppendFrame/Release/Clear、capturing/listening/port、preferences/presentation、pausedCount、platform request/receipt、history error、recovered count。`AppendFrame/Release` 不改变当前 DTO，只要求推进修订号并重建，不要求 JSON 字节变化。200 行、100 次/轮、5 轮：改前 5.17–5.54 ms/次，改后 7.2–7.7 µs/次；首份与逐次输出 SHA-256 均为 `617d2543b04b8cafbd9147a2a63e9db597a76f1b1c91939d1ccabf5491a821cb`。identity 漏增修订号变异被 `TestSnapshotRevision` 捕获并恢复。
2. HAR：固定初始 ID 窗口（保持 Query 的 newest-first 倒序），逐条 `Find(include_released=true)`，避免全量 headers 与 offset 分页在新增时漂移；Clear 会删除半成品并返回 `query_window_changed`。`Sha256` 随每次 `fwrite` 更新，删除整文件回读。257 条顺序/唯一性、空文件 SHA、预取消空文件清理、增量哈希与整文件 SHA 一致。1k/10k 无正文基准：64.43/567.32 ms，峰值工作集 9/23 MB；未建立同夹具改前峰值，故不宣称实测内存降幅，100k HAR 未测。未接入 zip/JobManager：生产入口只有 exportBody/exportHar，现有 zip/job 仅测试使用，接入会扩大范围且无当前 UI 入口。
3. 索引：`BodyPage` 仅在索引锁内读取 body id/released 状态，`Meta/Read` 移到锁外；并发 `AppendFrame` 确定性闸门测试通过，锁内 I/O 变异按预期失败并恢复。released 行仍被 `Query/Summary/Find(include_released)` 和 HAR 读取 method/url/status/reason/protocol/headers/bytes/time，因此未清空这些字段，也未宣称 released 内存收益。2k/20k/100k 规模：Add 平均 1.09/1.04/0.96 µs，首页 200 行 165.5/147.9/133.5 µs，末页 200 行 273.6/134.4/164.1 µs，全量 Query 1.93/13.74/69.17 ms，URL 扫描 51.9/288.2/1958 µs，FramePage 约 1.2 µs，工作集约 8/28/118 MB。结论：暂不替换 `std::map`，主要成本是全量查询/搜索与 headers 复制；上述为单次采样，不是统计基准。
4. MCP HTTP：4 worker + 4 总连接槽（pending/active），槽满接受后直接关闭；单连接仍单请求、Connection: close，鉴权/确认/loopback/请求上限不变。双客户端注入 200 ms 工具延迟，B 的 5 次平均由改前 157.4 ms 降至改后 5.6–5.8 ms。新增并发完成、连接上限、异常隔离、Stop 回收；worker/上限改为 1 的变异被并发用例捕获并恢复。真实工具共享状态仍依赖既有 `control_` 等锁，未做 TSan/全工具并发压力验证；`Stop()` 不能强制终止永不返回的 invoke。
5. UI：实时快照与列表硬上限 200，历史记录/归档已有 offset 分页，未发现 10k/50k 同屏数据源，因此不做 V2/Repeat 或额外虚拟化重构，保持现有稳定 ID/LazyForEach。
7. 门禁：`ci_native.ps1` 增加阶段耗时与总耗时；CTest 默认通过 `CTEST_PARALLEL_LEVEL=4` 并发，可用 `AQUASCOPE_CTEST_JOBS=1` 回退串行，`build_ohos_native.ps1` 调用保持原样。完整门禁 `build/r5-code-full2.exit.txt` 为 CI_EXIT=0：CTest 64/64、Node 184/184、API20/Debug/Release 包测试各 9/9、审计 blocking=0/integration_errors=0/unverified=11；阶段总计 199.94 s（native-host 22.36 s、ArkTS/Node 147.71 s、HAP 28.59 s）。脚本所有权调整及变异恢复后，`build/r5-code-hostonly2.exit.txt` 为 CI_EXIT=0；最终 Host 回归与 `python tool/audit_coverage.py` 再次通过（integration_errors=0），但未在最后一次仅恢复变异后重建 HAP。`-PerfCheck` 未启用，未改性能阈值。

仍未验证：真机、100k HAR、改前 HAR 同夹具峰值、并发真实 MCP 工具压力、TSan、实际 UI 帧率与内存。未 commit/push。

---

# 抓包中断（设备冻屏）根因与修复（2026-12-12，只追加）

用户报告“抓包不成功”。在授权设备 `5MT0226331013880`（Mate 80 Pro Max，HarmonyOS 7.0.0.130）复现：启动抓包后 1–2 分钟内应用被系统强杀，VPN 扩展随之退出，列表停留在 0 条。

## 证据与根因

- 两次冻屏：`ohos/.deveco-tmp/appfreeze-20261212.txt`（19:12:01）与本次 20:42:20，均为 `THREAD_BLOCK_6S`，随后 `RecordAppWithReason ... killId:2000`。
- 主线程栈两次一致：`__pthread_mutex_timedlock` → `shared_mutex::lock` → `EventManager::DeleteAllListener()` → `CreateVpnObserver::$_4::invoke`（NAPI finalizer）→ `ArkFinalizersPack::ProcessAll` → `uv_io_cb`。
- 时序：隧道建立后 `VpnAuthorization.stop()` 释放系统 `VpnObserver` 的唯一 JS 引用 → 空闲 GC → 主线程执行 finalizer → 系统无超时抢锁阻塞 7.2 s。
- 20:42 复现时 VPN 扩展已创建 tun fd 32 并收到 TCP SYN，说明抓包链路已启动；进程被杀后才表现为“抓不到”。

## 修复（应用侧规避系统缺陷）

1. `VpnAuthorization.ets` 新增模块级 `processObserver`：进程生命周期内只创建一个系统 `VpnObserver`，跨 `stop()`、跨 Ability 实例复用；`stop()` 只注销回调，不再释放对象，使 finalizer 不进入 UI 线程。
2. 新增 `attached` 状态与注册后二次校验：被 stop/restart 取代的会话不会把过期回调留在复用的观察者上；并发 `start()` 只创建一个原生观察者。
3. `EntryAbility.ets` 在隧道建立后的 `stop()` 处加注释，防止后续重新引入释放逻辑。
4. 测试自身的确定性缺陷：`ohos_native_vpn_chain_test.cjs` 的 ALPN h2 用例在 `finally` 等待 `origin.close()`，而代理按设计把上游 h2 连接留在池中，服务端 `close()` 永远等不到会话结束，导致门禁整体挂起。改为先销毁该用例观察到的 session 再关闭 origin。

## 测试与设备验证

- 新增 3 个 Node 回归：跨 stop 与新 Ability 复用同一观察者、并发 start 只创建一个、Ability 重启复用；定向授权/生命周期 **17/17** 通过。
- 重新构建并安装 Debug HAP 后，20:45–20:57 设备实测：启动抓包记录 0→12 条，包含 `example.com` HTTPS 解密记录；停止/重新开始一次；全程无 `THREAD_BLOCK`、无 `NETMANAGER_EXT: finalize VpnObserver`。旧包在同一设备约 84 s 即冻屏。
- 完整门禁 `build/ci-capture-fix2.log`，`build/ci-capture-fix2.exit.txt` 为 **CI_EXIT=0**：CTest **64/64**、Node **187/187 pass / 0 fail**、API20/Debug/Release 包测试各 **9/9**；审计 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`；契约计数未变。`CI_TOTAL 87.27 s`。
- `docs/ohos-ci-gate.md` 的 VPN 授权行与 `docs/ohos-device-acceptance-matrix.md` 的 5.1 已补充“观察者进程级保留”和冻屏回归步骤。

## 边界

- 系统侧 `EventManager::DeleteAllListener()` 的无界锁等待未修复；本改动只是让观察者不进入 GC finalizer。进程退出阶段的 finalizer 仍可能存在，但不影响使用中的抓包。
- 仅在本机 API 26 设备验证；API 20–25 设备仍需按矩阵回归，`unverified` 未减少。
- 设备上的 12 条记录包含本次诊断请求（`example.com`、系统同步等），未清空用户数据。未 commit/push。

---

# 设置保存路径收窄与去冗余（2026-12-12，只追加）

设置页（`network` / `preferences` / `domains` / `apps` / `clientCertificates` / `remote` / `reports` / `highlight`）原先每次“保存”都走规则事务：序列化并重写 6 份规则文档（含脚本/映射 sidecar 哈希）、写 receipt 与 config、用新链重校验规则快照、再 apply 一次规则引擎、重同步 MCP 规则；即使内容没变也照做。`ui_config.json` 与普通配置文档同样无条件重写。UI 侧没有已保存快照，保存按钮始终可点，系统返回键在文档页没有监听，逐字输入还会对整份 editor 状态做一次 `JSON.parse(JSON.stringify())`。

## 改动

1. `NativeBackend::CommitConfig`：设置只发布 `.aquascope/config.cnf`（单文件原子替换）并调用 `ConfigureProtocol()`；不递增规则版本、不重写规则文档、不重同步 MCP。`editor.cpp` 的配置分支改用该路径，并在 `LoadConfig` 规范化结果与 `config_` 序列化一致时整体短路（不写盘、不重配协议）。
2. 偏好与普通配置文档：`SavePreferences()` 先读 `ui_config.json`，内容相同则跳过替换；`clientCertificates` / `remote` / `reports` 等文档在序列化内容未变时跳过写入。
3. `NativeDocumentPage`：记录 native 确认过的 `saved` 快照，新增 dirty 判定；保存按钮在无改动/无效/忙碌时禁用，`save` 在无改动时直接返回；返回（含系统返回 `nativeUiDiscardRequested`）在有未保存改动时弹“未保存/放弃”确认；逐字输入改为浅拷贝 editor 状态，不再整份 JSON 往返。
4. 新增 CTest `PRODUCTION.settings`（`native-backend/tests/test_settings_editor.cpp`）：无改动保存不改规则版本/规则文件/config 文件；端口变更只更新 config 且不 bump 版本；重复保存同一文档跳过写盘；非对象配置被拒且不覆盖已发布配置；偏好主题保存/跳过/重启后保留。

## 证据

- 基准（本机 msys64 ucrt64，Debug，400 条 block 规则，5 次平均，含一次配置变更）：改前“无改动保存”157.34 ms、“配置变更保存”165.82 ms；改后 0.23 ms / 11.86 ms。单机单次会话采样，不是统计基准，也不代表设备数据。
- 变异验证：把 `CommitConfig` 换回 `CommitDocuments`，`PRODUCTION.settings` 以 “configuration save does not bump the rule version” 失败，恢复后通过。
- CTest **64 → 65/65**；Node **188/188**；`tool/ci_native.ps1 -HostOnly` 通过（contracts / native-host / arkts-node / shadow-and-entry / audit，audit `blocking=0`、`integration_errors=0`、`unverified=11` 未变）。
- Debug 与 Release HAP 均重建通过（`build/native-delivery/{Debug,Release}/entry-default-signed.hap`）；API 20 兼容包与包内容测试本轮未重跑。

## 边界

- 配置保存不再改变规则版本是本次的设计结果；依赖“任意保存都会 bump version”的假设不存在于现有测试与 UI，但设备上的规则归属显示未复测。
- 未实机验证未保存确认框、键盘避让、系统返回与触控；保存仍是显式操作，没有引入自动保存/防抖。
- 设置仍只接受整份文档合并；本次只去掉无改动与规则文档的冗余写入，未改为字段级 patch。

---

# API 兼容性分析（2026-12-12，只追加）

用户要求分析 API 兼容性。本轮只做只读分析、兼容包重建与一份新文档，未改业务代码、未改 `build-profile.json5`、未 commit/push。

## 方法

新增 `tool/api_compat_scan.py`：索引 SDK `.d.ts`（`openharmony/ets` 与 `hms/ets` 的 `api/`、`component/`、`arkts/`）的 `@since`，解析源码的 `@kit.*` 具名/默认/动态导入，比对 `--min-api 20`。判定分 `GUARDED`（同文件有 `typeof`/`canIUse`）、`STRUCT`（成员由同文件 `interface` 声明，只能经受守卫的工厂产出）、`UNGUARDED`。有 `UNGUARDED` 时退出码 1。

## 结果

- 85 个 `.ets`、51 个具名导入（解析 43）、7 个命名空间导入（解析 7）。未解析的 4 个符号 `UIAbility`(9)、`wantAgent`(9)、`fileIo`(9)、`VpnExtensionAbility`(11) 均远低于下限，缺口不掩盖高版本依赖。
- 高于 API 20 的引用 4 处，全部在 VPN 代码：`exports.createVpnObserver`(26.0.0, GUARDED, `VpnAuthorization.ets:120`)、`observer.onAuthorizationResult`(26.0.0, STRUCT, :65)、`observer.offAuthorizationResult`(26.0.0, STRUCT, :76)、`protectedConnection.protectProcessNet`(22, GUARDED, `VpnTunnel.ets:144`)。无 `UNGUARDED`，扫描退出码 0。
- 变异验证：删掉 `VpnTunnel.ets` 的 `typeof ... !== 'function'` 守卫后，同一行报 `UNGUARDED`、退出码 1；恢复后回到 `GUARDED`/0。
- 编译器盲区：`build/sdk-compat/api12-20261212-052955.log` 在 API 12 下能报出 `since 13`(2)、`since 14`(1)、`since 5.1.0`(1)，证明告警机制有效；但 API 20 下 0 条，因为上述 4 处分别走动态 `import()`、本地 `interface` 接收者与 `as` 转换，编译期不可见。**`warnings=0` 不能单独作为兼容性结论。**
- 兼容构建（本次源码，22:50）：API 20/21/22/23/24 全部 `COMPAT_OK`，`warnings=0`、`native=4`、`target=260001026`，`minAPIVersion` 依次 `60000020/60001021/60002022/60100023/60101024`。HAP 大小 20–23 为 15,158,969，24 为 15,180,117（未定位差异来源）。证据 `build/sdk-compat/artifacts/api{20..24}-20261212-2250*.json|log`。
- 原生侧：只用 11 个 N-API 函数，均属 NAPI 1–3（API 9 起）；NDK sysroot 为 API 26，旧系统 libc/libc++ 符号可用性仍未证明。
- HMS kit：`@kit.ScanKit`/`@kit.ShareKit` 来自 `hms`，`@since` ≤ 20，但运行时依赖 HMS Core，构建通过不等于设备可用。

## 产物

- `docs/ohos-api-compatibility.md`（新增，含口径、方法、结果、行为差异、未验证项、复现命令）。
- `docs/README.md` 索引新增一行。
- `tool/api_compat_scan.py`（新增，只读工具，退出码可作门禁）。
- `build/api-compat-scan.json`（本次扫描结果快照，构建产物目录）。

## 边界

- 只有 API 26 真机（`5MT0226331013880`，HarmonyOS 7.0.0.130），兼容包未安装运行，`unverified` 仍为 11，未减少。
- 扫描是名字级的：接口属性访问、`this.xxx` 派生属性不纳入；`oh_modules` 无外部依赖。
- API 25 无官方映射未构建；API 27+ 未评估。

---

# 安装与运行覆盖（API 26 各机型，2026-12-12，只追加）

用户要求"支持 API 26 的所有机型安装运行"。本轮只读分析 + 两个新工具 + 一份新文档，未改源码、未改 `build-profile.json5`、未签名、未 commit/push。

## 四道门

1. **版本门**：Release 签名包 `minAPIVersion=60000020`（API 20），任何 API 26 设备满足；`targetAPIVersion=260001026` 不构成安装门槛。
2. **形态门**：`deviceTypes=['phone','tablet','2in1']`，覆盖 API 26 商用形态；tv/wearable 为产品选择而非缺陷。
3. **ABI 门**：仅 `arm64-v8a`（4 个 `libs/arm64-v8a/*.so`），覆盖全部商用 HarmonyOS 设备；x86_64 仅模拟器/OpenHarmony x86 镜像，未覆盖。
4. **签名门**：包已签名（`hap-sign-tool verify-app` → `number of block is: 1`、`Digest verify result: true`、`verify-app success`，签名块 102,766 字节）；profile 类型未核（约定不读 `.sign/**` 与签名配置），故"任意设备可装"未闭环。

## 运行侧

- 新增 `tool/syscap_audit.py`：按**调用点**解析声明 `@syscap`，与 `ets/api/device-define/<type>.json` 求差。结果：21 项 OpenHarmony 能力，`default`/`tablet`/`2in1` 全部声明，**无缺失**；另 3 项 HMS 能力（SystemShare、Scan.Core、Scan.ScanBarcode）不在 OpenHarmony 设备表，由 HMS Core 提供。
- 粗筛（模块级 syscap）曾误报 `Window.SessionManager`，来自 `@ohos.window` 的分屏/快照接口，本应用未调用；改为调用点判定后消失。
- 高版本 API 守卫沿用 `tool/api_compat_scan.py`：4 处全 `GUARDED`/`STRUCT`，无 `UNGUARDED`。
- 新增 `tool/hap_install_profile.py`：读 `module.json` + `libs/` + 中央目录前的签名块，输出 min/target/deviceTypes/ABI/签名状态与逐门判定；签名检测用"中央目录偏移 − 最后一个本地条目结束位置"，未签名包为 0。
- 该工具修正了两处早期判断错误：`minAPIVersion` 是编码值（60000020）需解码为 API 20；HarmonyOS HAP 的签名块位于中央目录之前，不在 `META-INF/`，也不在文件尾部。

## 未闭环

1. 需 AGC 发布证书 + release profile 重新签名，才能任意机型安装。
2. 本机唯一 SDK 为 `26.0.1.120 / Beta1`，包带 `apiReleaseType=Beta1`，应用市场上架需 Release 类型 SDK。
3. 若需覆盖 x86_64：`build_openssl_ohos.ps1` 增 ABI 参数 + CMake 按 `OHOS_ARCH` 选 OpenSSL 目录 + `ohos/entry/build-profile.json5` 的 `abiFilters` 增项（模块级文件，非根签名文件）。
4. 未在 API 20–25 或非 arm64 设备实装；本机仅 API 26 arm64 一台。

## 产物

- `docs/ohos-install-coverage.md`（新增）、`docs/README.md` 索引、`docs/ohos-api-compatibility.md` 交叉引用。
- `tool/hap_install_profile.py`、`tool/syscap_audit.py`（新增，只读）。
- `build/syscap-audit.txt` / `build/syscap-audit.json`（本次审计快照）。

---

# 提交与 1.0.1 发布（2026-12-12，只追加）

工作区 133 项改动（111 修改 + 22 新增）按逻辑分组提交并推送，随后构建 Release 包并发布未签名 HAP。

## 提交

| 提交 | 范围 |
| --- | --- |
| `128bd8d` feat(native) | 46 个原生文件：解析/HPACK/流/SSE/导出/索引/MCP 并发/配置保存，含 CTest |
| `b41909b` feat(ohos) | ArkTS/资源/CPP：VPN 观察者进程级保留、高版本 API 守卫、空态与分段按钮、列表缓存、保存去冗余；`.gitignore` 增加设备临时目录 |
| `fb848a5` test(gate) | 兼容/安装/设置回归与 6 个只读工具、CTest 并发与阶段计时、门禁工作流、探针工程升到 API 26 |
| `604f08a` docs | R2–R5 证据、API 兼容性、安装覆盖、解析加固，索引与 AGENTS 版本策略 |
| `7952863` chore(release) | versionName 1.0.0 → 1.0.1、versionCode 1000000 → 1000001 |

首次提交时 `git add ohos` 误带入 `ohos/.deveco-tmp` 的 53 个设备转储（含截图，约 19 MB）；因尚未推送，用 `reset --soft` 回退、补忽略规则后重提，最终历史中不含这些文件。

## 门禁

`build/ci-release-101.log`、`build/ci-release-101.exit.txt`：**CI_EXIT=0**，CTest **65/65**、Node **188/188 pass / 0 fail**、审计 `contract_mismatch=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`；Debug/Release 签名 HAP 与 API 20 兼容包均构建并通过内容检查；`CI_TOTAL 82.82s`。

## 发布

- 包：`Aquascope-1.0.1-unsigned.hap`，9,989,135 字节，`sha256 14ac0527…6062c`，`minAPIVersion=60000020`、`targetAPIVersion=260001026`、`compileSdkVersion=26.0.1.120`、`apiReleaseType=Beta1`、`libs/arm64-v8a` 4 个。
- `tool/publish_unsigned.ps1 -SkipBuild` 提交 `dist/unsigned`（`c69b17f` release: unsigned HAP 1.0.1）、打标签 `1.0.1` 并推送 `master` 与标签；远端 `master` 与本地同步。
- `publish-unsigned` 工作流校验 SHA-256/大小/`module.json`/`resources.index`/`libs/` 后创建 Release：<https://github.com/cutecat1314/Aquascope/releases/tag/1.0.1>，资产 3 个（HAP、`.sha256`、`manifest.json`），`published_at 2026-12-12T15:35:11Z`，非 draft/pre-release。
- 该包**未签名**，不能直接 `hdc install`；签名私钥仍只在本机。

## 边界

- 版本号提升到 1.0.1 是本轮决定：`1.0.0` 标签已指向旧提交，`-AllowExistingTag` 会让工作流按旧标签取产物，故必须升版本。
- 未改动签名配置与根 `ohos/build-profile.json5`；未在 API 20–25 设备实装。

---

# 切换到 Release SDK（2026-12-13，只追加）

用户要求“使用 Release SDK”，安装 DevEco Studio 26.0.0 Release（`D:\DevEco Studio`，版本 `26.0.0.865`），SDK 为 `HarmonyOS 26.0.0 / 26.0.0.105 / Release`（含 `default/hms`）。

- 先提供的 `D:\Appdata\sdk` 是 OpenHarmony SDK（18/20/23/26.0.0），hvigor 报 `00303312 Cannot find the corresponding SDK version`，不能用于本工程的 HarmonyOS 运行时（工程使用 `@kit.ScanKit` / `@kit.ShareKit`）。
- 仅修改受保护构建配置中的非密版本字段：`targetSdkVersion: '26.0.1' → '26.0.0'`；`compatibleSdkVersion: '6.0.0(20)'` 不变。未读取或打印签名段。
- 用户环境变量 `DEVECO_SDK_HOME` 与 `ohos/local.properties` 的 `hwsdk.dir` 均指向 `D:\DevEco Studio\sdk`。
- 工具与门禁同步：`tool/sdk_version_check.py`、`tool/deps_inventory.py`、`tool/artifact_hashes.py`、`tool/build_sdk_compat.ps1`、`test/ohos_native_build_test.py`、`native-gate.yml` 的 SDK/目标断言改为 `26.0.0.105` / `260000026` / Release。
- 验证：Debug/Release HAP 构建成功；`module.json` 为 `min=60000020`、`target=260000026`、`compile=26.0.0.105`、`apiReleaseType=Release`。API 20–24 兼容包全部重建，`warnings=0 native=4`。
- 完整门禁 `tool/ci_native.ps1 -SdkRoot "D:\DevEco Studio\sdk"` 退出码 0：CTest 65/65、Node 188/188、audit `blocking=0`、CI_TOTAL 72.93s。
- 边界：新 IDE 下 `signingConfigs` 为空，hvigor 跳过签名，当前 HAP 为 unsigned；上架仍需 AGC 发布证书 + release profile。设备未连接，`unverified=11` 不变。

---

# R6 本地能力与门禁收口（2026-12-13，只追加）

## 前提复核与批准状态

- R6 提示词称工作区 13 条改动；开始时实测 `git status --porcelain` 为 **40 条（34 修改 + 6 未跟踪）**，包含此前 SDK/兼容/发布文档工作。`master` 领先 `origin/master` 0。按停止条件未执行任何 Git 写操作。
- R6 的 SDK `26.0.1.120 Beta1` 前提已过时；实测 `apiVersion=26 platformVersion=26.0.0 version=26.0.0.105 releaseType=Release`，HAP `min=60000020 target=260000026 compile=26.0.0.105`。
- 第 1 项只交付盘点/切片/版本判断；第 6 项只交付 TLS 映射与文案草案，未改错误契约、`NativeUiErrors.ets` 或资源；第 7 项外部条件保持 blocked。未读取 `.sign/**`、根 `ohos/build-profile.json5` 或 `local.properties`。

## 已完成实现

### MCP 详情、导出、列表与搜索

仅改 `native-backend/src/mcp/dispatcher.cpp`、`native-backend/tests/test_mcp_tools.cpp` 与 `SKILL.md`；43 个工具名、索引结构、共享 `tools/advanced.*` 均未变。

- `get_flow_detail`：保留原 7 个摘要字段，增加 `protocol/reason/requestHeaders/responseHeaders/headersRedacted`；HTTP/2 伪头不进入 MCP 头数组。保护开启时头数组为空；关闭后返回普通头，生产结构化脱敏仍识别敏感 `{name,value}`。
- `export_flow_curl` / `generate_code`：共享请求头与正文前缀；剔除 `Content-Length`、过滤 `Accept-Encoding` 的 `br`，三种语言一致。curl 使用 `--data-raw` 并转义单引号，避免 `@file` 读取与 shell 引号破坏；fetch 用二元头数组保留重名头，Python 用 requests 字典并合并重名头，字符串经 JSON 编码。
- 正文最多前 **65536 字节**，返回 `bodyStatus/bodyBytes/bodyTotalBytes/bodyLimitBytes/bodyTruncated`。状态包括 `included/truncated/absent/body_meta_missing/read_failed/redacted/binary_body_omitted`；NUL、非法 UTF-8 或截断处不完整的 UTF-8 正文不作为文本输出，仍可用 base64 `get_flow_body`。保护开启时不带捕获头/正文并清洗生成代码中的 URL 秘密；关闭后才导出完整可用数据。释放记录仍为 `request_expired`。
- `list_flows`：`offset` 默认 0，`limit` 默认/上限 200，保持无参数最多 200 条与 newest-first；`total` 始终为索引总数，新增 `matchedTotal/nextOffset/hasMore/offset/limit`。支持精确 `method` 与 `status`，复用现有 `query::Search`，仅扫描最近 200 条；`windowScoped/windowSize/windowCapacity/windowLimited` 明确范围。`host` 无索引能力，返回 `host_filter_not_indexed`，不静默忽略。非法 offset/limit/method/status 分别返回 `invalid_offset/invalid_limit/invalid_method/invalid_status`。
- `search_flows`：关键词由仅 URL 扩展为 URL + method；仍只搜索最近 200 条摘要，不搜 header/body/归档；新增 `windowTotal/windowSize/windowLimited`。

新增/扩展的确定性覆盖位于 `TestDispatch`：分页 offset/limit、越界 offset、零/超限 limit、method/status 命中与不命中、过滤后越界、host 拒绝、method 搜索、详情头脱敏/解开/伪头、curl 头/正文/Content-Length/br/引号、fetch/python 头与正文、无 body、64 KiB 截断、二进制正文、redacted、released。未新增独立 CTest 注册项。

### `writers.md` 内容新鲜度

- `tool/storage_inventory.py --check` 现对 `writers.md` 做全文比较：缺失 `missing writers.md`，漂移 `stale writers.md`，均退出 1。
- 生成器只更新 `contracts/writers.md`；22 条存储路径与其他契约未变。新增 `certificate_editor.cpp:117`（CA 导出副本）与 `native_backend.cpp:705`（`.aquascope/config.cnf` 原子替换），其余为既有写入点行号漂移。
- 写入协调评估：config 写入在 `control_` 与配置组租约内，是单文件原子替换，不参与多文档规则事务；CA 导出是 `exports/` 副本而非权威 CA 激活。当前无需修改 `write_coordinator.cpp`；未来跨进程设置写入或导出/恢复并发时需重评。
- `native-backend/tests/test_storage_inventory.py` 从 10 个方法增至 13 个，新增 `test_writers_content_check_accepts_current_inventory`、`test_writers_content_check_rejects_tampering`、`test_writers_content_check_rejects_missing_file`，使用临时契约目录与函数替身。

### 文档与外部条件

- `docs/ohos-ci-gate.md`：API 25 官方映射查证/显式 `-SdkVersion` 流程；API 27+ 七域适配模板与措辞规则；runner 成功/失败证据模板；sanitizer blocked 原因；writers 漏洞与修复。
- `docs/ohos-device-acceptance-matrix.md`：新增 API 20–21 自环包名过滤与 API 20–24 旧 NDK syscall/符号前置门；记录设备 `[Empty]` 与 dry-run `blocked=2`。
- `docs/ohos-install-coverage.md`：R6 上架盘点（Release SDK 已满足；AGC 证书/profile、签名候选包、版本标签、x86_64 决策、11 项设备、市场材料、隐私合规、runner、sanitizer 状态）与发布顺序。
- `docs/ohos-outbound-egress-policy.md`：DNS/connect 不可即时取消、WebSocket 非原子窗口、`remote_url` 不拉取、`confirm:true` 非真人审批；6 个 `tls_*` 码的独立新增映射、三语文案草案、retriable 与获批后影响面。未实施契约扩展。
- `.gitignore`：忽略 `/ohos/.cache/` 与 `/ohos/*_apiChange.csv`。已跟踪的两个 `.tsbuildinfo*` 仍需获批后 `git rm --cached`；忽略不会自动取消跟踪。

## 变异与失败记录

1. `writers.md` 追加一行 → `storage_inventory.py --check` 退出 1 并报 `stale writers.md`；完整 `ci_native.ps1 -HostOnly` 在 contracts 阶段退出 1、`Native check failed`。恢复后 SHA-256 与备份一致，检查退出 0。
2. 删除 `BuildExportRequest` 的 headers 填充 → curl/fetch/python 三条新断言失败；恢复后通过。
3. 让无过滤 `list_flows` 的 `Query` 固定从 0 开始 → offset 与越界两条断言失败；恢复源码哈希后重编译通过。恢复时曾因 `Copy-Item` 保留旧 mtime 出现 “no work to do”，更新时间戳强制重编译后通过，未把旧二进制结果当恢复证据。
4. 第一次完整门禁 `build/r6/full-gate.log` 退出 1：`PRODUCTION.protocol` 的 `six simultaneous requests share one origin h2 connection` 失败，其余 64/65 通过。单独复跑及连续 3 次直接运行均通过；随后以 CTest 并行 2 跑完最终门禁。该首次波动保留为残余风险，未声称已定位/修复 h2 连接复用。
5. 一次门禁后修改状态字符串，单独审计出现 `production_regression_stale`；重新运行主机测试和完整门禁后归零。未触摸 `regression.xml`，未改审计器。为不增加既有降级计数，新状态使用 `host_filter_not_indexed/body_meta_missing/binary_body_omitted`，最终 `stable_error=53/runtime_error=46`。

## 最终验证

命令：

```powershell
python tool/contract_extract.py --check
python tool/storage_inventory.py --check
python native-backend/tests/test_storage_inventory.py
ctest --test-dir build/native-host -R "MCP|STORAGE.contract" --output-on-failure
node --test test/ohos_native_backend_ui_test.cjs
powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot $env:DEVECO_SDK_HOME
```

- 最终完整日志 `build/r6/full-gate-final.log`、退出文件 `build/r6/full-gate-final.exit.txt`：**CI_EXIT=0**，`CTest 65/65`（新增的是 STORAGE Python 方法，不是 CTest 项）、`Node 188/188 pass / 0 fail`；存储 Python **13/13**。
- API 20：`COMPAT_OK min=60000020 target=260000026 warnings=0 native=4`；Debug/Release HAP 包测试各 **10/10**。
- 审计：`contract_mismatch=0 / integration_errors=0 / unverified=11 / stable_error=53 / runtime_error=46`，`blocking=0`；23/42/13/43/22 不变。`CI_TOTAL 82.00s`。
- HAP：`min=60000020 target=260000026 compile=26.0.0.105 releaseType=Release`，phone/tablet/2in1、arm64-v8a、4 个原生库；当前 **unsigned**。Release SHA-256 `915ae5162c705e936ad237485702d0a7e3d174386be71e3ca3221709ca75038f`，Debug `e0ad9f194c882268878de8e2aabf7687c7cad4640d23626b3269139f3175599f`，API20 兼容包 `254251b9b7e9bd6676eab24133e9e43d47c999da1d6a8b026e9ebe33c5c1200a`。这些哈希只对应本轮未签名构建，不覆盖未来签名包。

## 第 1 项：最终工作区盘点与建议切片（未执行）

开始基线为 40 条；完成 R6 后最终 `git status --porcelain` 为 **46 条、暂存 0**，`origin/master..master=0`。以下按最终路径归类；“提交”均指**获得明确 Git 授权后**，本轮没有 add/commit/push。

| 路径 | 判断与理由 |
| --- | --- |
| `native-backend/src/mcp/dispatcher.cpp`、`native-backend/tests/test_mcp_tools.cpp` | 应提交：R6 MCP 能力与回归；独立 `feat(mcp): expose flow headers and scoped paging` 切片 |
| `tool/storage_inventory.py`、`native-backend/tests/test_storage_inventory.py`、`contracts/writers.md` | 应提交：门禁修复、3 个测试与生成清单；独立 `fix(contracts): verify writers inventory content` 切片 |
| `SKILL.md`、`docs/ohos-outbound-egress-policy.md` | 应提交：MCP 新行为、TLS 草案与出站边界；可拆 MCP 文档和 TLS 文档两个提交 |
| `.gitignore` | 应提交：忽略可再生成缓存/API 报告；与缓存卫生切片一起 |
| `ohos/entry/src/main/module.json5`、`tool/check_material_policy.py`、`tool/ci_native.ps1`、`test/ohos_native_build_test.py`、`docs/ohos-ci-gate.md`（材质段）、`spec/ui-material-disable/` | 应提交：已做 API26 特定真机验证的材质禁用及门禁/spec；建议 `feat(ohos): disable immersive system material` |
| `ohos/entry/src/main/ets/entryability/EntryAbility.ets`、`NativeCaptureHome.ets`、`NativeNavigation.ets`、`spec/capture-single-start/` | 应提交：抓包单入口、空态/紧凑布局、IME 避让及生命周期；建议独立 `fix(ohos): consolidate capture entry and keyboard avoidance` |
| `AGENTS.md`、`README.md`、`README_CN.md`、`README_OHOS.md`、`docs/ohos-api-compatibility.md`、`docs/ohos-native-form-coverage.md`、`docs/ohos-native-vpn-chain.md`、`docs/ohos-vpn-startup-and-test-gate.md`、`docs/ohos-capture-chain-test.md` | 应提交：既有 API20–25/26.0.0 口径更新；其中部分文件也含历史 R4/R5 修改，按文档快照提交或另行 hunk 拆分 |
| `docs/ohos-ci-gate.md`、`docs/ohos-device-acceptance-matrix.md`、`docs/ohos-install-coverage.md` | 应提交但含多层内容：既有 SDK/真机记录 + R6 版本/执行单；与 R6 文档一起提交，保留只追加历史 |
| `.github/workflows/native-gate.yml` | 应提交（既有 SDK 断言更新），但属于 workflow 变更，需在 Git 授权中单独点名；不与 `publish-unsigned.yml` 混称“未改 workflow” |
| `.github/workflows/publish-unsigned.yml`、`tool/publish_unsigned.ps1`、`docs/github-unsigned-release.md` | 需单独决定：仅 Release SDK 注释/路径更新，但涉及发布链路；本轮未改这些内容。建议获批后独立 `docs(release): update local Release SDK baseline`，不夹带 MCP/契约代码 |
| `tool/build_sdk_compat.ps1`、`tool/sdk_version_check.py`、`tool/artifact_hashes.py`、`tool/deps_inventory.py`、`tool/build_ohos_native.ps1`、`ohos/build-profile.example.json5`、`test/native_probe/ohos/build-profile.json5`、`third_party/README.md`、`docs/native-dependencies.md` | 应提交：Release SDK/目标 `260000026`、DevEco 路径与依赖证据收口；建议 `build: align Release SDK verification`，与功能代码分开 |
| `review.md` | 应提交：R6 与既有未提交证据；只追加，不回写旧结论 |
| `OPTIMIZATION_PROMPTS_ROUND6.md` | 建议提交：与 R5 提示词一样属于已跟踪的任务输入；是否入库由维护者决定 |
| `PLAN_ROUND6.md` | 待决定：规划过程件；`PLAN_ROUND5.md` 未跟踪，若保持惯例可本地保留不提交 |
| `ohos/.cache/.tsbuildinfo`、`ohos/.cache/.tsbuildinfo.linter` | 不应提交：构建缓存且已跟踪。`.gitignore` 后仍显示修改；需明确批准 `git rm --cached` 才会从索引移除，文件保留本地 |
| `ohos/20261213011554_apiChange.csv`、`ohos/20261213011607_apiChange.csv` | 不应提交：DevEco 可再生成的 API/UX 扫描报告，含本机代码位置；已加入忽略，历史若需审计可另存脱敏摘要 |
| `spec/feature.json` | 待决定：位于未跟踪 `spec/` 根，可能是既有需求追踪输入；提交前需确认来源与是否应和两个特性 spec 同切片，不能用 `git add spec/` 宽路径带入 |

卫生结论：未发现 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`、`.deveco-tmp`、`dfx-reports`、HAP/APK、设备转储进入最终 porcelain 清单；暂存区为空。`test/native_probe/ohos/build-profile.json5` 是已跟踪的公开探针模板，不是受保护的根签名配置。

建议提交顺序：① SDK/构建/依赖与既有文档；② 材质禁用；③ 抓包入口/键盘；④ writers 门禁；⑤ MCP；⑥ R6 文档/证据/提示词。发布 workflow 注释与缓存取消跟踪单独点名。每步使用明确路径，禁止 `git add .` 或 `git add ohos`；add 前复核 porcelain，提交后跑完整门禁，全部获批后再 push。

版本判断：当前 `1.0.1/1000001`，`1.0.1` 标签在 `c69b17f`，HEAD `f8fb77d` 已在其后且还有未提交功能。新发布必须升版本；按现有 `major*1000000 + minor*1000 + patch` 形式，新增兼容性 MCP 能力建议 **1.1.0 / 1001000**；若只按补丁发布则至少 **1.0.2 / 1000002**。本轮未改 `AppScope/app.json5`，也未移动标签；具体版本与发布需另行批准。

---

# R6 真机验证尝试（2026-12-13，只追加）

用户告知设备已接入并授权使用现有调试签名、只处理本应用 VPN 残留。实际设备：HUAWEI Mate 80 Pro Max / `SGT-AL10` / serial `5MT0226331013880` / API 26 / `7.0.0.130(SP6C00E130R5P3)`。设备原有包为 `1.0.1(1000001)`、debug provision、`compileSdkVersion=26.0.1.120`、`target=260001026`、`releaseType=Beta1`，**不是**本轮 Release SDK/R6 构建。

## 可确认结果

1. **应用启动**：`aa start -a EntryAbility -b com.aquascope.app` 成功，`pidof com.aquascope.app` 与 `ps` 均观察到进程；force-stop 后重启得到新 PID 33192。未观察到应用主进程崩溃堆栈，但这不等同全部功能正常。
2. **5.14 自动子集：PASS（仅旧包的鉴权/确认/脱敏子集，不是整项 5.14 验收）**。报告 `build/device-test/r6/5.14-old-package.json`：匿名请求 401、错误 token 被拒、`tools=43`、`confirmationRequired=12`、`send_request`/`clear_session` 无确认被拒、默认 `get_flow_body` 返回 `raw_content_redacted`、审计未包含 token；临时 fport 清理成功。loopback 之外不可直接访问、远程边界和 UI 部分未在本轮覆盖，因此 `unverified` 不减少。
3. **5.4 合成响应：响应本身成功，整项未通过**。首次因 map-local 全局关闭返回 `inconclusive`（`5.4-old-package.json`）。通过 UI 临时启用后，创建唯一规则成功，经本地代理得到 **209**，正文长度 27、SHA-256 `fa9062d71a6689b4ad08b82671c960c353dbdc54808fa9773f95c79fa5dac423` 匹配；但抓包处于停止状态，`synthetic_flow_not_indexed`，脚本返回 fail（`5.4-old-package-after-ui-enable.json`）。这应解释为**测试前置“开始抓包/索引可见”不满足**，不是合成响应失败。finally 已删除规则（rules=0）、恢复原 enabled=true、移除两个 fport。之后已通过 UI 将 map-local 总开关恢复为测试前 **false / 0 rules**，MCP 只读复核确认；最终 `fport ls=[Empty]`、无 VPN 扩展进程。
4. **VPN 5.1：FAIL/BLOCKED（旧包真实故障证据）**。启动抓包时，VPN 扩展尝试 create，系统 `NetworkVpnManager` 报 `forbit setup, vpn exist already`，应用连续 3 次 `2203002 VPN exist already, please execute destroy first`，随后停止扩展并回到“已停止”。`aa force-stop` 并重启后再次复现同样 3 次失败。未取得授权弹窗或用户拒绝证据，也未取得正常 tun/转发证据。系统设置页面导航未成功，未能确认/断开可能残留的系统 VPN 会话；不再盲目重试。5.2/5.6 因此也不具备执行前提。
5. **R6 新 MCP 功能：未验证，部署被签名阻断**。当前 `ohos/entry/build/default/outputs/default` 只有 18:17 的 unsigned Release 包；既有 Debug/Release `entry-default-signed.hap` 是 13:39/13:43 的旧 Beta1 产物，未复用。`devecocli run --skip-build --device ... --module entry@default` 在 `ohos/` 下明确报 `Target device is a real device, but the artifact for 'entry' is not signed`。`devecocli signature generate --product default` 报 `Failed to automatically generate signatures. Run devecocli auth login to sign in.`；未执行交互登录、未读取/打印 `.sign/**`、根签名配置或账号材料。
6. **旧包字段对照**：`list_flows` 仅返回 `records,total`，没有 R6 的 `matchedTotal/nextOffset/windowScoped`，确认旧包不能用于证明本轮分页、详情 headers、curl/代码生成改动。证据 `build/device-test/r6/old-package-mcp-fields.json`。

## 结论与下一步

- 本轮没有把任何完整的 5.1/5.2/5.4/5.6/5.7/5.10/5.13/5.14/5.16 标记为通过；`unverified=11` 保持不变。5.14 仅记录自动子集 PASS，5.4 仅记录 209 合成响应成功与索引前置失败。
- 要验证 R6 新代码，需要用户在 DevEco 完成登录/调试签名，或提供当前源码对应的可安装签名包；不要使用旧 Beta1 signed HAP 冒充新构建。
- VPN 2203002 需要用户在系统 VPN 设置中确认是否存在“观澜”或其他残留连接；若有其他 VPN，不应由代理应用强制销毁。清理后先单独验证启动/停止，再决定是否重跑 5.4 索引与 5.1。
- 证据位于 `build/device-test/r6/`（已忽略），包括脱敏 JSON、布局、截图、部署/签名失败日志与应用 hilog 过滤文件；token、规则正文和私有配置未写入这些证据。

## 解锁后追加：R6 新包已安装，VPN 仍阻断（2026-12-13 19:00）

用户完成 DevEco 账号登录后，`devecocli signature generate --product default` 退出 0，生成调试签名与新的 signed HAP；未读取或打印 `.sign/**`、私钥、证书、profile 或完整签名配置。`devecocli run --skip-build --device ... --module entry@default` 明确输出 `App installed successfully` 与启动成功。设备侧复核：`target=260000026`、`compileSdkVersion=26.0.0.105`、`releaseType=Release`、debug provision，主进程 PID 58543；signed HAP SHA-256 `4227bd4ccfba5e60791b04b657bf7363cf4fd4a1766c1a4290e2c54e07242325`，版本仍为 1.0.1/1000001。该包是自动签名命令重新构建的 Debug 包，不是此前的 Release 未签名 HAP。

### 新包已通过的真机检查

- `list_flows` 返回 `records,total,matchedTotal,offset,limit,nextOffset,hasMore,windowScoped,windowLimited`；空索引 `total=0`、`limit=50`、`nextOffset=0`。这直接证明 R6 分发代码已在设备运行。
- 空索引参数：`limit=0` 与 `limit=201` 均返回 `invalid_limit`；`host` 返回 `host_filter_not_indexed`；method 过滤且 offset=1 返回 `invalid_offset`；不存在详情返回 `record_not_found`；不存在导出 id 返回 `request_expired`。见 `build/device-test/r6/r6-empty-index-checks.json`。
- 5.14 自动子集在新包再次 PASS：43 工具/12 确认标记、鉴权、确认、默认 body 拒绝、审计无 token、fport 清理均通过。见 `build/device-test/r6/5.14-r6-package.json`。仍不是完整 5.14 验收。

### 仍未通过/未验证

- 用户清理 VPN 残留后，错误由旧包的 `2203002 VPN exist already` 变为新包连续 3 次 **`2200003 System internal error`**，随后启动失败。`toggle_recording(enabled=true,confirm=true)` 返回同样错误，`get_proxy_status.running=false`。系统日志在扩展退出后出现 `vpnObj_ is null`，但不足以确定根因；未修改系统 VPN 设置、未重启设备。5.1 仍不能判通过，5.2/5.6 仍无前提。
- 因产品“开始抓包”依赖 VPN 启动，当前无法生成新的索引记录；R6 详情 headers、curl/fetch/python headers+body、64 KiB 截断、敏感头与正文导出、released 记录等**有数据真机验证仍未完成**。不能用空索引错误码或主机测试替代。
- 最终无 fport 残留、无 VPN 扩展进程；`unverified=11` 不变。下一步需先恢复设备 VPN 创建能力（必要时由用户在系统设置确认/重启设备后单独验证），或提供不依赖 VPN 的受控本地代理抓包入口；再用合成请求完成 5.4/5.7 与 R6 导出真机验收。

## 重启手机后的真机恢复与合成流量验证（2026-12-13 19:13–19:20）

经用户明确授权执行 `hdc shell reboot`（仅测试手机，不是主机）。设备约 5 秒后重新上线；`sys.boot_completed` 在该 HarmonyOS 上持续返回参数读取失败，但包管理与 Ability 启动已恢复，观澜正常启动（PID 20197）。此参数不作为启动完成判据。

### 已取得的通过证据

- **VPN 启动恢复**：点击“开始抓包”后，页面显示“运行中”，`:vpn` 进程 PID 20647；系统 `NetworkVpnManager` 完成 `SetUp interface name:vpn-tun`、网络注册和本应用 UID 排除，应用日志 `own traffic excluded from the tunnel`、`vpn started, tun fd: 32`，并观察到实际 TCP 包拦截。`get_proxy_status.running=true`。重启前的 2203002/2200003 未再出现。
- **5.4 自动项 PASS（完整临时规则流程）**：报告 `build/device-test/r6/5.4-r6-vpn-running.json`。唯一 map-local 规则创建成功，本地代理返回 209 与固定正文，索引可见；finally 删除规则、恢复 enabled、清理 fport 成功。之后 UI 复核 map-local 最终为 **false / 0 rules**。
- **R6 搜索/分页/过滤有数据验证通过**：合成记录 `recordId=3`、GET、status=209。`search_flows(query=p6-accept-)` 命中 1；`list_flows(method=GET)` matched=1 且 `windowScoped=true`；`status=209` matched=1 且仅含 id 3；DELETE matched=0；`offset=1,limit=1` 返回 1 条、`nextOffset=2`、`hasMore=true`。见 `r6-synthetic-flow-checks-redacted.json`、`r6-filter-and-cleanup.json`。
- **R6 详情/导出的默认保护行为通过**：对合成记录 3，`get_flow_detail` 返回 `protocol=HTTP/1.1`、`requestHeaders=[]`、`responseHeaders=[]`、`headersRedacted=true`；curl/fetch/python 均生成代码，`headersIncluded=false`、`bodyStatus=redacted`、`bodyBytes=0`、`bodyTruncated=false`；`get_flow_body` 返回 `raw_content_redacted`。没有为了测试而关闭用户的内容保护开关，因此保护关闭后的真实 headers/body 导出、64 KiB 截断和二进制正文仍只有主机确定性覆盖，未标为真机通过。
- **清理**：最终 UI“已停止”、原生 `running=false`、记录总数 3（未清空用户数据）、无 `:vpn` 进程、`fport ls=[Empty]`，map-local 关闭且 0 条规则。

### 不能扩大的结论

- 通过 MCP 连续执行 stop→restart→stop 时，第一次停止与最后一次停止返回 **`vpn_state_mismatch`**；restart 成功且 `running=true`。随后实际进程退出、UI 与原生状态均为停止。该状态竞争/调用时序问题需单独复现，不能据此把 5.1 的“快速重启、状态一致、无残留”整项判 PASS。证据 `vpn-stop-restart-stop.json`。
- 5.2 的 1 KiB/1 MiB 上传下载与哈希一致性、5.6 后台 10 分钟/系统取消、5.7 完整 HEX/TEXT/流帧与迟到响应、5.10 系统保存面板、5.13 工具箱/脚本/分享、5.16 旧数据迁移仍未执行，`unverified=11` 保持不变。
- 本次只验证 API 26 设备；API 20–21 自环与旧 NDK syscall 风险仍无设备证据。

## MCP 真机专项验证（2026-12-13 19:30–19:45，API 26 新 Debug 包）

设备与包同上：`5MT0226331013880`、`target=260000026`、`compile=26.0.0.105 Release`。通过临时 fport 访问设备 loopback MCP；token 只在测试进程内读取，未写入日志/报告。测试使用唯一 `mcp-verify-*` / `p6-accept-*` 合成 URL、头和正文，没有导出既有真实流量。

### PASS（有设备响应与断言）

- **鉴权/目录**：`tools/list` HTTP 200，工具 **43**、`confirmationRequired=true` **12**；匿名 401、错误 token 拒绝由同机 5.14 自动子集覆盖。`list_histories`、`list_hosts`、`get_script_template`、`get_certificate_status` 只读调用成功。
- **合成 POST 数据**：创建唯一 map-local 规则，经设备代理发送 POST，得到 **209**，响应正文匹配，生成 `recordId=4`，随后删除规则。请求包含合成 `X-Mcp-Verify`、带单引号的 `X-Mcp-Quote`、Authorization、Content-Length、`Accept-Encoding: gzip, br` 和 26 字节文本正文。
- **默认保护**：`get_flow_detail.headersRedacted=true`，请求/响应头数组为空；curl/fetch 的 `headersIncluded=false`、`bodyStatus=redacted`、`bodyBytes=0`；`get_flow_body` 返回 `raw_content_redacted`。测试前 `redactContent=true`，结束后已恢复并再次核对为 true，详情头重新为空。
- **保护临时关闭后的完整导出**：仅对本次合成记录验证并立即恢复。详情返回 8 个请求头，合成头和单引号值匹配；curl/fetch/python 均含方法、合成头和正文；curl 剔除 Content-Length、过滤 `br`、正确转义单引号并保留 `--compressed`；fetch 保留二元头数组；python 生成 requests 字典与 `data=...`；`get_flow_body` base64 解码后与 26 字节原始正文逐字节一致。证据 `mcp-full-export-assertions.json`。
- **搜索/分页/过滤**：`search_flows(query=POST)` 命中 record 4；GET/status=209/DELETE、offset/limit、window 字段此前已在同一包用合成记录验证。
- **代表性写入往返**：block、rewrite、script 均完成 create → update/detail → remove；host 完成 add → 通过 `list_hosts` 定位 → remove。最终 blocks/rewrites/scripts/mapLocal 均为 0，测试 host 残留 0。没有执行 `clear_session`、replay、外部 `send_request`、token 轮换或系统代理切换。

### 测试脚本修正与未覆盖边界

- 一次性编排曾误用 `list_rules` 查找 host；该接口按设计不返回 host 列表，因此报 `test host not found`。改用 `list_hosts` 后确认并删除了 1 个测试 host，未误删其他规则。该过程不是产品功能失败。
- map-local 全局开关最初为 false，经 UI 临时开启，结束后恢复 **false / 0 rules**。抓包通过 MCP 启动并在结束后停止，`running=false`；记录总数 5 保留，未清空。最终无 `:vpn` 进程、无 fport，MCP 仍按原设置启用。
- 本条是**代表性工具与 R6 流量链路验收**，不是 43 个工具逐一全参数覆盖，也不是完整 5.14（远程网络边界、UI 全部操作、审计文件内容等仍需另验）。响应头在合成 map 记录中为 0，故只验证了响应头数组字段与默认保护，未宣称“真实上游响应头导出”通过；64 KiB 截断、二进制正文、released 记录仍只有主机测试。
- `unverified=11` 不变；本次证据位于 `build/device-test/r6/`，包括 `mcp-post-fixture.json`、`mcp-readonly-protected.json`、`mcp-full-export-assertions.json`、`mcp-write-roundtrip.json`、`mcp-host-cleanup.json`。其中完整导出断言只保存布尔结果和计数，不保存秘密或生成代码。

## R7 第一轮：VPN 时序、审计与源站边界尝试（2026-12-13 20:00–20:18）

### 已确认问题：停止调用的 `vpn_state_mismatch` 可稳定复现

`build/device-test/r7/vpn-five-cycles.json`：连续 5 轮启动均成功，5 轮最终 `running=false`、无 `:vpn` PID，停止状态在 **0.01–0.03 秒**内收敛；但 **5/5 次停止 MCP 调用都返回 `vpn_state_mismatch`**。第 3 轮包含 Home/回前台，第 5 轮包含快速 stop→restart；没有发生启动失败或残留进程。

代码证据：`native-backend/src/runtime/native_backend.cpp:594-596` 在平台命令回执到达时要求 `vpn_running_ == enabled`；`NativeUiStore.ets:245-249` 在 `setCapture` Promise 完成后调用 `reportPlatform`，而 `reportPlatform`（约 L523-527）立即读取 `platform.running()`。停止 Promise 完成与状态文件刷新之间存在时序窗口，回执可能仍带旧 `running=true`。这是有代码与真机证据的状态竞测/时序缺陷，不应仅归因于 MCP 客户端。本轮未修改产品代码，5.1 仍不能判整项 PASS；后续应让停止回执携带操作终态或等待状态收敛，并补“停止延迟刷新”的确定性测试。

### 审计安全：PASS（仅本次读取与模式检查）

`mcp-audit-safety.json`：应用沙箱内 `mcp-audit.jsonl` 可读，共 205 行；实际 token 未出现，Bearer、authorization、cookie/set-cookie 明文与私钥标记的模式命中均为 0。未把审计原文复制到报告。该结果不替代完整审计字段/时间戳/工具 outcome 契约检查。

### 远程边界：代码仅 loopback，但 LAN TCP 可达路径待查

`mcp-remote-tcp-probe.json` / `mcp-remote-anonymous.json`：设备实际地址 `10.18.213.203`，从主机对 `10.18.213.203:9127` 的单次 TCP connect **成功**；随后一次无 token HTTP `tools/list` 被 `RemoteDisconnected` 断开，未收到 401。`mcp/http_server.cpp:123-127` 明确拒绝非 `127.0.0.1` 绑定，因此不能据此声称服务监听 0.0.0.0，也不能声称远程 HTTP 已通过鉴权。可能存在系统/USB/网络转发或代理路径，需后续结合 socket 监听、来源地址和 HTTP Host 校验专项确认；在结论明确前，远程边界保持 **inconclusive**，不得写成“仅 loopback 已验证”。

### 真实响应头/正文边界：blocked，未取得有效源站样本

- 主机临时 HTTP 源站先绑定 `127.0.0.1:18080`，通过 `hdc rport tcp:18080 tcp:18080` 建立 reverse；设备代理访问返回 **502 `connect_failed`**。
- 改为绑定 `0.0.0.0` 后，经主机 LAN `192.168.66.162:18080` 访问返回 **502 `connect_timeout`**。设备实际 LAN 为 `10.18.213.203`，与主机的 `192.168.66.x` 路径可能不同。
- 四次 `/headers`、`/large`、`/binary`、`/utf8-split` 均只得到 502（record 18–21），**不是有效源站响应**，因此没有用于响应头、64 KiB 截断、UTF-8 或二进制通过结论。证据 `origin-body-boundaries.json` 保留失败状态。
- 源站进程已停止，临时 fport/reverse 最终为空；`redactContent` 已恢复 true。需要先解决设备到测试源站的可达性（授权同网段源站、可用 reverse 或设备本机测试服务），再重跑 P1-A。不能通过关闭 VPN 后不重建转发的方式推断结果。

### 其他状态

测试期间一次 MCP 请求超时发生在应用退到桌面后；切回前台后 `running=true,busy=false`，只读请求恢复。该现象提示后台平台命令处理需要纳入 5.14 生命周期测试，但单次超时不能直接定为产品缺陷。未清空抓包、未轮换 token、未执行 clear_session；`unverified=11` 不变。

---

# R7 缺陷修复：停止回执终态、SDK 路径前置、构建缓存跟踪（2026-12-13，只追加）

用户要求"查看存在的问题并进行修复"。本轮只做三处有证据的问题修复，未改契约计数、未改脱敏策略、未提交/推送、未读签名材料。

## 1. `vpn_state_mismatch`：停止回执携带操作终态（产品缺陷，已修复）

**根因**：`NativeUiStore.reportPlatform` 在回执里用 `platform.running()` 取状态，而该读取发生在 `startCapture`/`stopCapture` Promise 完成之后、系统 VPN 状态文件刷新之前，因此停止时仍读到 `running=true`。native `NativeBackend::PlatformCapture`（`native_backend.cpp:595`）把回执值与请求值比较，`true != false` → 每次停止都返回 `vpn_state_mismatch`。R7 真机证据为 5/5 次停止复现（`build/device-test/r7/vpn-five-cycles.json`）。

**修复**：`reportPlatform(id, error, running?)` 增加可选的终态参数；命令无错误时由调用方传入本次命令的终态（`payload === 'true'` 与 `command.enabled`），失败路径仍读实际平台状态，平台错误因此保持可见。native 侧的比较逻辑未改，仍能在"平台报告无错但终态与请求不符"时失败。

**测试**：新增 Node 用例 `capture receipts carry the command terminal state instead of a lagging platform read`，用"命令成功后平台读数仍是旧值"的夹具复现时序窗口，断言停止回执 `running=false`、启动回执 `running=true` 且 `error` 为空。

**变异验证**：把 `reportPlatform(command.id, '', command.enabled)` 改回 `reportPlatform(command.id, '')` → 该用例失败（`pass 29 / fail 1`）→ 恢复后 `30/30`。

**边界**：该修复让"停止成功"不再被误报为状态不匹配；**残留 tun/扩展仍由设备验收（5.1）判定**，不由这条在带校验证明。设备侧未复测，因此 5.1 仍不能判整项 PASS。

## 2. 门禁对过期 SDK 路径的失败信息（工程可用性，已修复）

**现象**：本机 `DEVECO_SDK_HOME` 的 Machine 作用域仍是已删除的 `D:/Appdata/DevEco Studio\sdk`（User 作用域已是 `D:/DevEco Studio\sdk`），已运行进程继承旧值。`tool/ci_native.ps1` 因此先跑完 contracts 阶段，再在 `deps_inventory.py --check` 处抛出 `SDK metadata unavailable under ...`，看起来像代码失败。

**修复**：脚本在设置 `DEVECO_SDK_HOME` 后立即校验 SDK 根是否含 `default/openharmony/ets/oh-uni-package.json` 或 `ets/oh-uni-package.json`，否则抛出明确指出"用 `-SdkRoot` 传 DevEco SDK 目录"的错误。两种受支持布局都接受，与 `tool/sdk_version_check.py` 的解析一致。

**未做**：未修改机器级环境变量（需管理员权限，且 User 作用域已正确，新进程会取到正确值）；本轮所有命令显式传 `-SdkRoot`。

## 3. 构建缓存文件仍被 Git 跟踪（仓库卫生，已修复）

`.gitignore` 已加入 `/ohos/.cache/`，但两个文件此前已被跟踪，忽略规则对它们无效，仍持续出现在 `git status` 与 diff 中。已 `git rm --cached ohos/.cache/.tsbuildinfo ohos/.cache/.tsbuildinfo.linter`，文件保留在磁盘、仅移出索引。该改动只是暂存区删除，未提交。

## 4. 文档口径与代码不一致（已修正）

`spec/capture-single-start/plan.md`、`spec/ui-material-disable/{plan,spec,tasks}.md` 仍写 `target 260001026 / 26.0.1`，与切换 Release SDK 后的 `260000026 / 26.0.0` 冲突。已改为当前值。`dist/unsigned/RELEASE_NOTES.md` 的 `26.0.1.120 (Beta1)` 描述的是已发布的 1.0.1 产物，属历史事实，未改。

## 门禁

`build/ci-r6-fix.log`、`build/ci-r6-fix.exit.txt`：**CI_EXIT=0**。CTest **65/65**、Node **189/189**（188 → +1）、material-policy 自检 4/4 + 85 个 `.ets` 0 违规、Debug/Release HAP 与 API 20 兼容包通过、审计 `blocking=0`/`contract_mismatch=0`/`integration_errors=0`/`unverified=11`/`stable_error=53`/`runtime_error=46`；`CI_TOTAL 92.17 s`。

## 边界

- `unverified=11` 不变；`vpn_state_mismatch` 的修复未在设备上复测（设备当前未连接），只做了主机确定性验证。
- 未提交、未推送；工作区仍有 37 条未提交改动，`master` 与 `origin` 同步。
- 未改契约计数（23/42/13/43/22）、脱敏策略、拦截器语义或存储路径。

## R7 修复的真机验证：停止回执不再报 `vpn_state_mismatch`（2026-12-13 20:50–21:00）

设备 `5MT0226331013880`（API 26 Release）。安装含修复的 Debug 包（`build/native-delivery/Debug/entry-default-signed.hap`，2026-12-13 20:48 构建），复现 R7 同一序列：MCP `toggle_recording` 连续 5 轮 start→stop，共跑 2 次。

### 结果

| 轮次 | 启动返回 | 停止返回 | 扩展进程（运行中 → 停止后） | 收敛（启动/停止） |
| --- | --- | --- | --- | --- |
| 第 1 组 5/5 | `running=true`，无错误 | `running=false`，**无错误** | PID 存在 → 空 | 0.01–0.02 s / 0.01–0.03 s |
| 第 2 组 5/5 | `running=true`，无错误 | `running=false`，**无错误** | 42759/42963/43047/43095/43145 → 空 | 0.01–0.02 s / 0.01–0.02 s |

- **10/10 次停止不再返回 `vpn_state_mismatch`**（R7 修复前为 5/5 次返回该错误）。
- 每轮停止后 `com.aquascope.app:vpn` 进程数为 0、`vpn-tun` 接口数为 0；结束后 `get_proxy_status.running=false`。
- 证据：`build/device-test/r7-fix/vpn-five-cycles-after-fix.json`、`vpn-five-cycles-after-fix-run2.json`、编排脚本 `mcp_cycles.py`。

### 方法与环境说明

- MCP 原本关闭。为取得可复现证据，临时把设备 `files/ui_config.json` 的 `nativeMcp.enabled` 置为 `true` 并重启应用；验证后已恢复原文件（`enabled=false`）并再次重启，`netstat` 无 9127 LISTEN（仅余 TIME_WAIT），`hdc fport` 已删除、为空。
- 令牌只从设备配置读取并在测试进程内使用，未写入日志或报告；`redactContent` 全程保持 `true`，未改内容保护。
- 未创建或删除任何规则、未清空抓包、未轮换令牌。

### 结论边界

- 该证据只覆盖"启停回执与状态收敛、无残留扩展/tun"。5.1 仍包含"启动过程中切后台再回前台"与"错误启动在超时内进入可重试状态"两个子项，本轮未覆盖，**5.1 整项仍不判 PASS**；`unverified` 保持 11。
- 只在 API 26 单台设备验证；API 20–25 无设备证据。

## R6 落库：提交切片、门禁与推送（2026-12-13 21:00）

按 `PLAN_ROUND6.md` 的 P0 执行。用户明确批准提交并推送。48 条未提交改动按主题切成 8 个提交，推送前对提交后的树重跑完整门禁。

| 提交 | 范围 |
| --- | --- |
| `76ddb2a` feat(mcp) | `dispatcher.cpp`、`test_mcp_tools.cpp`、`SKILL.md`：详情/导出补 headers 与正文、列表分页与过滤 |
| `0becc75` feat(ohos) | `module.json5`、`EntryAbility`、`NativeCaptureHome`、`NativeNavigation`、`check_material_policy.py`：材质禁用、空态去重、键盘避让 |
| `83cbf80` fix(ohos) | `NativeUiStore.ets`、`ohos_native_backend_ui_test.cjs`：停止回执携带操作终态 |
| `0f46cfb` chore(sdk) | 23 个文件：基线迁到 `26.0.0.105 Release`、`target=260000026`、工具与工作流断言、文档路径 |
| `c74e73d` fix(gate) | `storage_inventory.py`、`test_storage_inventory.py`、`writers.md`、`ci_native.ps1`：契约内容校验 + SDK 根前置校验 |
| `48337bf` chore(git) | `.gitignore` 增规则，两个 `.tsbuildinfo` 移出索引（文件保留在磁盘） |
| `bec03bb` docs | 门禁文档、安装覆盖、出站策略的 TLS 草案、`review.md` 的 R6/R7 证据 |
| `0dd6030` docs(plan) | `PLAN_ROUND6.md`、`OPTIMIZATION_PROMPTS_ROUND6.md`、`spec/` 两个特性规格 |

- **门禁**：`build/ci-r6-commit.log`、`build/ci-r6-commit.exit.txt` 为 **CI_EXIT=0**；CTest **65/65**、Node **189/189**、material-policy 自检 4/4 + 85 个 `.ets` 0 违规、Debug/Release HAP 与 API 20 兼容包通过、审计 `blocking=0`/`contract_mismatch=0`/`integration_errors=0`/`unverified=11`/`stable_error=53`/`runtime_error=46`；`CI_TOTAL 95.57 s`。
- **变异验证（契约校验）**：在 `contracts/writers.md` 追加一行 → `--check` 退出 **1** 并报 `stale writers.md` → 恢复后退出 **0**，`contracts/` 无残留改动。
- **推送**：首次 `git push` 报 `schannel: failed to receive handshake`（已知偶发），重试后 `f8fb77d..0dd6030 master -> master`；`git rev-list --count origin/master..master` 为 0。
- **未变**：23/42/13/43/22 契约计数、22 条存储路径、`flutter.` 前缀编码、脱敏策略、`unverified=11`。未改发布 workflow 的语义、未取消跟踪 `dist/unsigned`、未读签名材料。

## R6 提示词 6：TLS 细分错误码进入 UI 契约（2026-12-13 21:05）

用户批准扩展错误契约后实施。native 的 TLS 分类逻辑未改。

### 改动

1. `contracts/baseline/ui-errors.json`：新增 6 条（`tls_certificate_expired`、`tls_certificate_invalid`、`tls_handshake_failed`、`tls_hostname_mismatch`、`tls_init_failed`、`tls_untrusted_chain`），按字母序插在 `stale_handle` 与 `tool_input_limit` 之间；只有 `tls_handshake_failed` 标 `retriable: true`。错误条目 **99 → 105**，这是错误清单长度，不是 23/42/13/43/22 产品能力计数。
2. `contracts/errors.json` 由 `python tool/contract_extract.py` 重新生成（105 条，按码排序），其余契约文件仅因 `baseline/ui-errors.json` 来源哈希变化而更新。
3. `NativeUiErrors.ets`：6 个 `case`，位置与契约一致；未知码仍回退原文，`code:detail` 前缀匹配保留。
4. `resources/{base,en_US,zh_CN}/element/string.json`：各新增 6 个 `native_error_tls_*`，文案沿用现有 `native_error_*` 的简短句式。
5. `docs/ohos-outbound-egress-policy.md` §6 从"草案（待批准，未实施）"改为"已实施"，表内文案改为实际值，新增实施记录与未覆盖说明。

### 测试

- 新增 `TLS failures keep six distinct messages and the retriable flag`（`test/ohos_native_ui_labels_test.cjs`）：断言 6 个码都在契约里、只有 `tls_handshake_failed` 可重试、六条文案互不相同、`code:detail` 前缀命中同一文案、未知码回退原文。
- 原有两条用例自动覆盖新增码：`every contract error code resolves to a localized message` 与 `every mapped error code exists in base, zh_CN and en_US resources`。
- **变异验证**：删除 `tls_untrusted_chain` 的 case → 两条用例失败并点名 `contract error codes without a message: tls_untrusted_chain` → 恢复后 **12/12**。

### 门禁

`build/ci-r6-tls.log`、`build/ci-r6-tls.exit.txt`：**CI_EXIT=0**；CTest **65/65**、Node **189 → 190**、material-policy 自检 4/4 + 85 个 `.ets` 0 违规、Debug/Release HAP 与 API 20 兼容包通过、审计 `blocking=0`/`contract_mismatch=0`/`integration_errors=0`/`unverified=11`/`stable_error=53`/`runtime_error=46`；`CI_TOTAL 95.55 s`。

### 边界

- 未在设备上制造真实的证书过期、主机名不匹配、不受信链与握手失败场景；真机只覆盖既有错误提示路径，真实 TLS 场景仍需单独设备证据。
- 未关闭 TLS 校验、未新增权限、未改 `kPublicOnly` 出站策略、未改 native 分类。

## R7 P0：MCP 远程边界判定为误报（2026-12-13 21:14）

R7 记录的"远程边界 inconclusive"（主机对 `10.18.213.203:9127` TCP connect 成功、匿名请求 `RemoteDisconnected`）**撤回**，判定为误报。

### 判定依据

| 事实 | 观测 |
| --- | --- |
| MCP 关闭时主机仍能连上该端口 | 是（应用未监听任何端口） |
| `203.0.113.5:9127`（TEST-NET-3，不可路由） | 主机 TCP connect **成功** |
| `10.18.213.203:59999`（设备未监听端口） | 主机 TCP connect **成功** |
| 主机 `arp -a` 中 `10.18.213.203` | 无条目 |
| 主机网络 | Mihomo TUN `198.18.0.1`，`HTTP(S)_PROXY=127.0.0.1:57304` |
| 设备接口 | `rmnet0=10.18.213.203/32`（蜂窝），`wlan0` 无 IPv4 |
| 设备 9127 监听 | 仅 `127.0.0.1:9127 LISTEN`（MCP 开启时） |

连不可路由的 TEST-NET-3 地址和未监听端口都"成功"，说明 connect 由主机侧透明代理代为完成，与设备无关。匿名 `tools/list` 被 `RemoteDisconnected` 也是代理侧行为。

代码层面再次印证：`NativeBackend::StartMcp()` 固定绑定 `"127.0.0.1"`，注释明确拒绝 legacy 的 all-interface 配置，所以不存在对外暴露的路径。

证据：`build/device-test/r7-p0/mcp-remote-boundary-verdict.json`。

## R7 P1：设备抓包链路打通，502 根因定位（2026-12-13 21:15–21:25）

### 打通方法

R7 的 502 是配置问题，不是网络限制。设备没有 `curl`/`nc`/`wget`/`busybox`，改用：

1. 主机起受控源站 `build/device-test/r7-p1/origin.py`（18080）；
2. `hdc rport tcp:18080 tcp:18080` 反向转发；
3. 设备浏览器 `com.aira.browser` 访问 `http://127.0.0.1:18080/ping` —— **取到内容**，证明转发可用。

`set_system_proxy` 与 `toggle_recording` 实现相同，只切换抓包、不改系统代理参数（`persist.sys.http_proxy` 未变），因此 loopback 流量不进 TUN。改用公网流量验证。

### 抓包验收结果

`vpn-tun` 接口 `UP`（`10.0.0.2/32`），流量进入代理。10 条记录中 2 条 200、8 条 502。

**200 记录（id=3，`https://neverssl.com/`）证明 R6 修复在真机成立**：

- `requestHeaders` **11 条**（Host / UA / Accept / Accept-Language / Sec-Fetch-* 等真实值）；
- `responseHeaders` **12 条**（Date / Server: Apache/2.4.68 / Upgrade: h2,h2c 等）；
- 正文 1900 字节可读（gzip 原始字节）；
- `export_flow_curl` 输出含全部 `-H`，`generate_code`（python）同样带完整 headers 字典。

### 502 根因（真实缺陷，已修）

8 条 502 的响应正文是 `response_head_incomplete`（1 条为 `upstream_tls_verification_failed`）。

`ProtocolSession` 的 HTTP/1.1 上游路径**没有任何重试**：`upstream->Head()` 失败即 `return false`，外层回 502。而同一函数的 h2 路径有 `reused && !headers_seen && retry_safe && Idempotent` 的重试。新建上游在建连后被对端重置或握手关闭时，幂等请求也会直接 502。

修复：HTTP/1.1 上游在"尚未收到任何响应头"时，对幂等方法重连一次；写失败与非幂等方法不重放。新增 3 个用例：幂等重试成功（源站 accept 2 次）、POST 不重放仍 502、重试走新连接。

### 工具参数不一致（未修，记录）

`get_flow_detail` 用 `recordId`，`export_flow_curl`/`generate_code` 用 `id`。传错参数时导出返回 `request_expired`（语义误导），详情返回 `record_not_found`。且字符串形式的 `"1"` 被 `AsInt` 静默解析为 0，同样报 `record_not_found`。属于参数校验缺陷，未在本轮修改。

### P1 验证结果（2026-12-13 21:30–21:45）

修复已落地并验证：

- `native-backend/src/runtime/protocol.cpp`：HTTP/1.1 上游加入一次性重连。条件为 `(call == nullptr || call->retry_safe) && Idempotent(method)`，且仅限 `attempt == 0` 且"未收到任何响应字节"（`Head()` 失败）。写失败同样走该分支；响应头解析失败（`response_head_incomplete`）**不**重试，因为源站可达且在应答。
- `native-backend/tests/test_production_protocol.cpp`：新增 3 个用例，覆盖幂等重试成功、POST 不重放、重试使用新连接。

**测试调试中发现的两个问题（值得记录）**：

1. 用例最初走的是 `Tunnel()` 而非 `Exchange()`。`ConnectProxy` 发的 `CONNECT` 不带 `X-Aquascope-Transport: http`，而测试配置 `enableSsl=true`，代理无法把隧道内容当明文解密，于是回退到字节转发。用例因此完全没执行到被测代码。已给 `ConnectProxy` 增加 `transport` 参数，用例显式声明明文 HTTP 事务。
2. 源站 handler 读完请求头后直接 `return`，socket 仍有未读入站字节，Windows 栈回 RST 而非 FIN。改为先 `shutdown(fd, 0)` 半关闭再释放，才真实模拟"源站在应答前关闭"。

**门禁结果**：`ctest` **65/65 全部通过**（含 `PROTOCOL.production`）；`contract_extract.py --check` 与 `storage_inventory.py --check` 均无差异，23 方法 / 42 特性 / 13 操作 / 43 MCP 工具不变。

**设备清理**：`ui_config.json` 已还原为 `nativeMcp.enabled=false, redactContent=true`；`hdc fport`/`rport` 规则已全部移除；应用已 force-stop，`vpn-tun` 接口消失，9127 无监听。

## R7 P2：MCP 历史归档读取接线（2026-12-13 21:55–22:00）

按卡 3 完成：**不新增 MCP 工具（43 不变）**，通过可选 `historyId` 扩展 `get_flow_detail` / `get_flow_body` / `get_flow_messages` / `search_flows`，把 `list_histories` 从"只有元数据"变成可打开的归档。

### 实现与字段映射

`native-backend/src/mcp/dispatcher.cpp` 新增匿名命名空间辅助：`HistoryTarget`、`SafeArchiveName`、`ResolveHistoryTarget`、`ReadHistoryEntry`、`HarHeadersJson`、`ReadHarPayload`、`DecodeBase64`（带校验的严格 base64 解码）。`historyId` 可传归档 stem（`list_histories` 的 `name`）、带 `.txt` 的文件名或绝对路径；`ResolveHistoryTarget` 只从 `HistoryIndex` 里匹配已登记条目，并校验 `candidate.parent_path() == history_dir`、`SafeArchiveName(filename)`，所以 `..`、分隔符、盘符与目录外条目分别落到 `invalid_history_id` / `history_not_found` / `history_path_outside_support`，identifier 本身从不参与路径拼接。

| 工具 | 历史分支行为 |
| --- | --- |
| `get_flow_detail` | `source:"history"`、`historyId`、`historyPath`、`recordIndex`、`method`/`url`/`status`/`reason`/`protocol`/`startedDateTime`、`requestHeaders`/`responseHeaders`（`HarHeadersJson`）、`headersRedacted`、`framesAvailable:false` |
| `get_flow_body` | 读 HAR `postData`/`content` 内联 base64 或纯文本，解码后按 `direction`/`offset`/`length`（4096 默认、65536 上限）切片，返回 `totalBytes`、`base64`、`length`；坏 base64 报 `body_decode_failed` |
| `get_flow_messages` | 返回 `frames_unavailable_for_history`（归档不保存内存流帧），不返回空数组 |
| `search_flows` | 整份归档按 URL/method 大小写不敏感匹配，返回 `source:"history"`、`recordIndex` 命中、`total`、`hasMore`，不再受 200 条内存窗口限制 |

`redact_content` 与内存路径同一开关：开启时详情头数组为空且 `headersRedacted:true`，正文请求直接 `raw_content_redacted`。没有把归档写回当前索引，也没有改归档格式。

### 用例与变异

`native-backend/tests/test_mcp_tools.cpp` 新增独立 `TestHistoryArchive`（与 `TestDispatch` 隔开，不影响既有计数断言），覆盖：stem/文件名/绝对路径三种标识、越界与负 `recordIndex`、未知与空 `historyId`、四类逃逸标识、索引条目指向目录外、分页/越界 offset/超长 length 的正文、请求正文、缺失正文、`frames_unavailable_for_history`、脱敏开启时头与正文拒绝、`search_flows` 归档命中/大小写/分页/空结果/未知归档、以及"无 `historyId` 时四个工具保持原有实时行为"。

**变异验证**：把 `ResolveHistoryTarget` 的 `candidate.parent_path() != history_dir` 检查临时改为永假 → `FAIL: mcp detail refuses an index entry outside the history directory`（`aquascope_test_mcp_tools` 退出 1）→ 恢复后退出 0。该用例是为让"去掉路径限定"这一变异真正可检出而新增的；此前四类逃逸用例因 identifier 不参与路径构造，去掉限定不会失败，属于覆盖缺口，已补上。

### 顺带修掉的两个断点

1. `get_flow_detail` 对 `1710000000000.txt` 不识别：`Materialize` 把 `out->name` 写成 stem（无后缀），`ResolveHistoryTarget` 原先只比 `entry.name`/stem/`entry.path`。已加入 `candidate.filename().string()` 比较。
2. Windows 绝对路径经 JSON-RPC 传输时含 `\\`，而 `json_value.cpp` 的 `Parser` 对未知转义直接 `Fail("invalid_escape")`，导致整条请求不可解析；`test_mcp_http.cpp` 的 "escaped separators in tool arguments" 用例正是这个场景。改为**保留反斜杠与其后字符**（`value.push_back('\\'); value.push_back(escape)`），`Serialize` 会把它重新转义为 `\\`；`test_crud.cpp` 的 `TestJsonStringEscapes` 与 `test_mcp_http.cpp` 的转义回归用例覆盖。

### 文档与门禁

`SKILL.md` 更新：Prerequisites、flow 工具说明、`list_histories` 段、`search_flows`、详情/正文/消息子项、Known boundaries 全部改为支持 `historyId`，并写明 `recordIndex` 语义、脱敏与路径限定边界。

`python tool/contract_extract.py --check` 与 `python tool/storage_inventory.py --check` 均退出 0（23 方法 / 42 特性 / 13 操作 / 43 MCP 工具 / 22 存储路径不变）。完整门禁 `tool/ci_native.ps1` **退出 0**（`build/ci-r7-p2.log`，UTF-16）：CTest 65/65、Node 190/190、material-policy 4/4、Debug/Release HAP 各 10/10、`blocking: 0`、`CI_TOTAL 96.52s`；审计 `unverified=11`、`stable_error=53` 未变，`runtime_error` 46→48（历史分支新增错误路径），不是手改计数。P3 的 ArkTS 与文档改动落地后又跑了一次最终门禁，同样 **退出 0**（`build/ci-r7-p3.log`，`CI_TOTAL 90.30s`）。

## R7 P3：Toast 可见性与后台命令（2026-12-13 22:00–22:15）

### Toast 根因、修复与真机证据

根因不是材质 metadata 回归，也不是 `Index.ets:49` 的 `setColorMode`：设备 `hilog` 的 `AceTheme ... not contains toast_pattern!` 表明运行时 `ohos_theme` 未解析出 toast pattern；SDK `previewer/common/resources/entry/resources.txt` 里 `toast_pattern` 属于 `ohos_toast_pattern`（id `125829889`）的系统主题资源，应用侧只有 `base/dark/element/color.json` 的应用配色资源（无 `theme`/`pattern` 资源），无权也无必要补系统主题。因此按卡 4 用应用自有配色显式设置：`NativeUiStore.notify()` 的 `showToast` 增加 `backgroundColor: $r('app.color.native_surface')` 与 `textColor: $r('app.color.native_text')`（`ShowToastOptions` 自 API 12 支持，兼容范围 20–25 覆盖），随明暗模式自动切换，不硬编码色值。

真机 `5MT0226331013880`（API 26 Release）安装 22:04 构建的 Debug HAP，走「工具箱 → URL → 输入 → 编码 → 复制结果」触发 `NativeUiStore.perform('copyText')` 后的 notify：

| 模式 | 截图 | 观测 |
| --- | --- | --- |
| 暗色（跟随系统） | `build/device-test/r7-p3/toast-dark.jpeg` | 深灰圆角背板 + 浅色文字「已复制到剪贴板」，清晰可读 |
| 浅色（偏好页切 light 并保存） | `build/device-test/r7-p3/toast-light.jpeg` | 白色圆角背板 + 深色文字，键盘弹出时自动避让，清晰可读 |

验证后偏好已恢复「跟随系统」。`docs/ohos-ci-gate.md` 的 Toast 条目已补根因、修复与证据。

### 后台 MCP 命令结论：**后台不可用，回前台即恢复**

`build/device-test/r7-p3/background_commands.py` 在 `uitest uiInput keyEvent Home` 后连续执行 5 次只读命令与 2 轮启停（每轮 start→stop），证据 `build/device-test/r7-p3/background-commands.json`：

| 序列 | 命令 | 结果 | 耗时 |
| --- | --- | --- | --- |
| 前台基线 | `get_proxy_status` | OK | 13 ms |
| 后台 1 | `get_proxy_status` | OK | 6.7 ms |
| 后台 2 | `list_histories` | OK | 21.5 ms |
| 后台 3–5 | `list_flows` / `list_rules` / `get_certificate_status` | 均 `TimeoutError`（30 s） | ≈30 s |
| 后台 2 轮启停 | `toggle_recording` ×4（`confirm:true`） | 4/4 超时 | ≈30 s |

回前台后 `get_proxy_status` 立即成功，9127 仍为 `127.0.0.1 LISTEN`，据此判定：**平台命令依赖 UI 轮询（前台 500 ms / 后台 2000 ms），应用退到桌面后进程被挂起，MCP 命令在后台不可用**；不是服务崩溃或端口关闭。

**重要边界**：回前台读到 `running:true`，说明后台那次已超时的 `toggle_recording` 启动**实际生效了**。因此后台超时不能当作"未执行"，调用方重试前必须重读状态，否则可能重复启停。已显式停止抓包，`vpn-tun` 与 `:vpn` 均无残留；`ui_config.json` 还原为 `nativeMcp.enabled=false, redactContent=true`，`hdc fport` 清空，应用 force-stop。

## R7 P4：外部条件状态（未变，不假装完成）

`docs/ohos-install-coverage.md` §8 的执行单状态保持原样：AGC 发布证书、release profile、自托管 runner 成功+受控失败演练、ASan/UBSan/libFuzzer、x86_64 覆盖、API 25 映射与 API 27+ SDK/设备、AGC 市场材料均为 **blocked**。本轮设备在线改变了"有设备可用"这一事实；P5 已逐项执行 5.2 / 5.7 / 5.10 三项（判定 inconclusive / fail / inconclusive），其余 8 项仍未齐，`unverified=11` 不降。

## R7 P5：5.2 / 5.7 / 5.10 逐项设备验收（2026-12-13 22:20–22:40）

前置记录 `build/device-test/r7-p4/preflight.json`：提交 `be36503`、Debug HAP `1d252f2a…`、设备 `5MT0226331013880`（SGT-AL10 / API 26 / 7.0.0.130）、MCP 43 工具（12 个需确认）、初始 `nativeMcp.enabled=false, redactContent=true`、规则组全空、记录 0、无转发/无 VPN 残留。证据统一在 `build/device-test/r7-p4/`，只含状态、计数、布尔断言、哈希与合成数据截图；`manual.json` 经 `tool/device_acceptance.py --only 5.2,5.7,5.10` 生成 `acceptance-summary.json`（**fail 1 / inconclusive 2**，`deviceConclusion: not_verified`，`hostOnly: true`）。

链路：主机合成源站 `127.0.0.1:18080`（仅合成数据）、`fport 19127→9127` / `19099→9099`、`rport 18080→18080`、抓包会话启动。临时关闭 `redactContent` 仅用于哈希比对，结束全部还原。

### 5.2 TUN 转发与字节一致性：**inconclusive**

`case-5.2.json`、`case_5_2.py`。HTTP 代理入口 **4/4 全通过**：1 KiB / 1 MiB 上传与下载，线路响应 SHA-256 == 源站 `X-Aq-Sha256` == 详情头 == `get_flow_body` 分页 base64 重组哈希；导出 curl 对二进制上传返回 `binary_body_omitted` 并如实给出 `bodyTotalBytes`。

未确认项：TUN 入口的公网请求最终停在 **502**（无请求/响应头），因此 TUN 入口字节一致性、TLS h2 逐流记录、完成的上游响应均无法断言。曾尝试用临时 `hosts.json` 把 TUN 流量导向受控源站，结果原生后端未启动（9127/9099 无 LISTEN）；该探针**立即还原配置并排除在判定之外**，不作为产品断言，也不重跑覆盖。按矩阵"DNS/源站异常或无法确认路径记 inconclusive"定级。

### 5.7 详情、分页、HEX/TEXT 与流帧：**fail（发现产品缺陷）**

`case-5.7.json` + 18 张 UI 手势截图（`5.7-*.jpeg`），MCP 只用于造合成记录，不以 MCP 断言替代渲染证据。

正常部分：头部/正文/JSON/消息、请求/响应、自动/TEXT/HEX/JSON 均由手势切换；HEX 转储含偏移与字节列；SSE 记录消息页列出 **8 条流帧**（`8/8`，`5.7-09-sse-messages.jpeg`）；非流记录消息页为空态 `0 / 0` 且无永久 loading；离开重进后新 URL/头分页正确，旧响应未覆盖新详情。

**缺陷 R7P4-57-1（产品级）**：`GET /download?size=102400` 的正文标签渲染原始内部错误码 **`native_dispatch_failed`**、字节区间 `0-0 / 0 B`、正文为空、`复制当前页` 禁用（`5.7-15-large-body-p1.jpeg`）；同页 90 B 正文正常（`5.7-02-body.jpeg`）。该状态在多次导出面板往返后仍持续，不是瞬时 loading，违反 5.7 "不得把原始错误码直接抛到 UI" 的通过标准；大正文的页边界与截断提示因此无法验证。

观察项 R7P4-57-2：消息标签的「上一页/下一页」不改变帧列表与 `8 / 8`（`5.7-10/11/12`），因指示可能是帧数而非页码，仅记为未确认观察，不判产品失败。

### 5.10 导出与系统保存面板：**inconclusive**

`case-5.10.json` + 9 张面板截图（`5.10-*.jpeg`）。系统保存面板「选择路径」（仅可访问所选文件）行为成立：取消（×）显示「已取消」且无成功提示；确认（✓）显示「已保存」；Download 项数 `38 → 39`（`body.bin`）`→ 40`（`capture.har`）；`files/exports/` 在之前/期间/之后均为空，无临时残留；更多操作页无 zip 导出入口（矩阵已注明"若 UI 提供"）。

HAR 脱敏核对（`session.har`，6 条合成记录）：`Authorization` 与 `Cookie` 均遮蔽为 `***`；自定义 `X-Aq-Secret: synthetic-only-value` 仍明文——现有 `WriteHarRecord` 采用固定敏感头名单，任意自定义头不归类，属**既有策略边界而非本轮回归**；URL userinfo 未构造样例，保留未验证。

未确认项：系统选择器只授予所选文件访问权限，`hdc shell` 对 `/storage/media/100/local/files` 为 Permission denied，应用身份 shell 又是另一沙箱视图，因此**已保存文件的字节、SHA-256 与可解析性无法与源比对**；项数增长与「已保存」提示只是间接证据。按矩阵定级 inconclusive，不写成通过。

### 清理复核

抓包已停止；`ui_config.json` 还原为 `enabled=false, redactContent=true`；`hosts.json` 还原；`fport ls` 为 `[Empty]`（该 hdc 版本 `fport ls` 同时列出正向/反向任务，`rport ls` 不是合法命令）；设备侧 9127/9099/18080 无 LISTEN、`vpn-tun` 与 `:vpn` 进程均无；主机源站进程已结束，18080 无监听；`files/exports/` 为空。未改产品源码、未改 `unverified` 计数、未提交。

## R7 P6：修复 R7P4-57-1 并真机复验（2026-12-13 22:45–23:00）

**根因链**（`build/device-test/r7-p5/case-5.7-fix.json`）：`AppServices::LooksBinary()` 只扫描前 256 字节的 NUL，而合成样本第一个 NUL 在第 408 字节，且含 0xFE/0xFF 等非法 UTF-8 字节；auto 模式因此判为 text，把原始二进制塞进 JSON 字符串。该结果经 `napi_create_string_utf8` 传给 ArkTS 后 `JSON.parse` 失败，`NativeCore.invoke` 返回稳定错误码 `native_dispatch_failed`，详情页又未本地化该码，于是直接显示原始内部错误码与 `0-0 / 0 B`。这解释了"90 B 正常、100 KiB 失败且稳定复现"。

**修复（4 处 + 资源）**：
- `app_services.cpp`：`LooksBinary` 改为整页 `codec::IsValidUtf8` + C0 控制字符检测（复用既有 `codec/text_preview.h`，未新造轮子）；显式 TEXT / JSON 模式对二进制页安全降级为 hex；末尾再加一道 UTF-8 守卫。
- `json_value.cpp`：`SerializeString` 逐序列校验 UTF-8，合法多字节原样保留，游离高字节转义为 `\u00XX`，保证任何 dispatch 结果都是合法 UTF-8，防止同类问题在头值、流帧、MCP 输出等路径重演。
- `NativeUiErrors.ets`：`native_dispatch_failed`、`native_not_initialized`、`native_initialization_failed` 三个 N-API 边界码纳入本地化；`base`/`en_US`/`zh_CN` 三份 `string.json` 同步新增资源（键集保持一致）。

**验证**：
- `test_app_services.cpp` 新增 `TestBinaryBodyPage`（同一确定性 100 KiB 样本，auto/text/json 三种模式都断言 payload 合法 UTF-8、可解析、mode=hex、hex 偏移与 `total`/`next` 正确；合法中文 UTF-8 仍为 text）与 `TestSerializeUtf8Safety`；`test/ohos_native_ui_labels_test.cjs` 新增"N-API 边界错误码不得原样渲染"用例。
- **变异验证**：把 `LooksBinary` 退回旧的 256 字节 NUL 扫描 → 新增用例失败（exit 1）→ 恢复后通过，证明用例确实抓住了旧缺陷。
- 完整门禁 `build/ci-r7-fix.log` **CI_EXIT=0**（93.34 s）：CTest 65/65、Node **191/191**、material-policy 4/4、Debug/Release HAP 各 10/10、`blocking=0`；契约 23/42/13/43/22 不变，审计 `unverified=11`、`stable_error=53`、`runtime_error=48` 均未变；`contract_extract.py --check` 与 `storage_inventory.py --check` 退出 0。

**真机复验**（新 Debug HAP `6f2144aa…`，设备 SGT-AL10 / API 26）：重新生成 100 KiB 合成记录后，用 UI 手势打开详情 → 正文（auto）显示 hex 转储 `00000000…`、`0–4096 / 102400 B`，无错误码、「复制当前页」可用；点「下一页」变为 `4096–8192 / 102400 B`、hex 偏移 `00001000`；TEXT / HEX / JSON 三种显式模式均安全显示 hex，不再出现 `native_dispatch_failed` 或 `invalid_json`。7 张截图在 `build/device-test/r7-p5/`。

**诚实边界**：本轮只重跑大正文、页边界与 offset 翻页子项；P4 的首次失败证据保留不覆盖，迟到响应与消息标签翻页观察项未重测，**5.7 整项不重新宣布 pass**；5.2 / 5.10 的 inconclusive 判定不变。设备与主机已按 P5 同样标准清理（抓包停、config 还原、fport `[Empty]`、无监听/VPN 残留、源站停止、`exports/` 空）。

## R7 落库：新版本构建、门禁与推送（2026-12-13 23:00）

用户要求"构建新版本并推送代码"，即对本轮改动给出提交/推送批准。工作区 20 个修改文件 + 未跟踪的 `PLAN_ROUND7.md` 合成 **1 个提交** `48f3bf4`（`fix(ohos): R7 round-up - upstream retry, archive MCP, UTF-8-safe dispatch`，21 files / +1602 / -44）。按 R6 惯例，`/build/` 下的门禁日志、设备截图与 HAP 产物不纳入源码提交。

- **新版本构建**：完整门禁 `build/ci-r7-release.log`（工具限制从 Bash 调用 PowerShell，且 `pwsh` 不在 PowerShell 工具 PATH，故用 Windows PowerShell 5.1 进程级放行执行策略后运行 `tool/ci_native.ps1`）。脚本正常结束、`CI_TOTAL 96.16 s`：CTest **65/65**、Node **191/191**、material-policy 自检 4/4、API 20 兼容包与 Debug/Release HAP 均 `BUILD SUCCESSFUL` 且内容检查通过、`blocking=0`；契约 23/42/13/43/22 与审计 `unverified=11`/`stable_error=53`/`runtime_error=48` 未变。
- **产物**：`build/native-delivery/Release/entry-default-signed.hap`（10,296,630 B，SHA-256 `8a6cf562219326ad847cf524dbadb86afa6e73464cfdf5164359350e892887a4`）、`build/native-delivery/Debug/entry-default-signed.hap`（15,435,409 B，SHA-256 `78b9b6f223b8969f4666ca52ce4bd334aa4941a52a5c24a1a78bfd2f4efb0f39`）、`build/artifact-hashes-{debug,release}.json`。manifest 明确仅为指纹，不是可复现构建证明。未打标签、未改 `AppScope/app.json5` 版本号、未创建 Release、未动 `dist/unsigned`。
- **推送**：`git push origin master` 一次成功（`be36503..48f3bf4  master -> master`，无 schannel 重试），`git rev-list --count origin/master..master` = 0，工作区干净。未读签名材料。

## R7 收口状态表（诚实）

| 条目 | 状态 | 证据 / 未完成原因 |
| --- | --- | --- |
| P0 远程边界定性 | **完成** | `build/device-test/r7-p0/mcp-remote-boundary-verdict.json`，判定误报并撤回 inconclusive |
| P1 设备源站可达 | **完成（链路）** | `build/device-test/r7-p1/`，200 记录证明 R6 响应头修复；502 根因已修 + 3 用例 |
| 5.2 / 5.7 / 5.10 逐项真机验收 | **已逐项执行；5.7 缺陷已修复复验** | P4 报告 `build/device-test/r7-p4/`：5.2 **inconclusive**（代理入口 4/4 全绿，TUN/TLS h2 未确认）、5.7 **fail**（100 KiB 正文渲染 `native_dispatch_failed`）、5.10 **inconclusive**（面板/暂存/脱敏成立，已保存文件字节不可取）；`acceptance-summary.json` fail 1 / inconclusive 2，其余 8 项矩阵未执行。P6 已修复 5.7 根因并在真机复验大正文/页边界/offset 翻页（`build/device-test/r7-p5/case-5.7-fix.json`），首次失败证据保留、整项不重判 pass |
| P2 历史归档读取 | **完成** | 代码 + `TestHistoryArchive` + 变异 + `SKILL.md` + 完整门禁退出 0 |
| P3 Toast | **完成** | 两张真机截图、根因证据、`docs/ohos-ci-gate.md` 更新 |
| P3 后台命令 | **完成（结论为不可用）** | 9 次记录 + 回前台恢复证据；未改产品代码，作为已知边界记录 |
| 完整门禁日志 | **完成** | `build/ci-r7-p2.log`（96.52 s）、`build/ci-r7-p3.log`（90.30 s）与修复后 `build/ci-r7-fix.log`（93.34 s，Node 191/191）均 `CI_EXIT=0`；推送前 `build/ci-r7-release.log`（96.16 s）脚本正常结束、`blocking=0` |
| 外部条件 P4 | **blocked** | 需 AGC 凭据 / runner / 工具链镜像 / 额外设备，非代码问题 |
| 提交与推送 | **完成** | `48f3bf4` 已推送 `origin/master`（`be36503..48f3bf4`），`origin/master..master` = 0；详见「R7 落库」段 |

---

# R8 执行记录（2026-12-14，工作区未提交）

依据 `PLAN_ROUND8.md` 与 `OPTIMIZATION_PROMPTS_ROUND8.md` 执行。起点 `c728f74`、工作区干净；本段所有结果对应本轮工作区改动，**尚未 commit/push**。

## 1. 完成项与证据

| 项 | 状态 | 证据 |
| --- | --- | --- |
| P0 MCP record id 契约 | **完成** | `dispatcher.cpp`：`recordId`/`id` 互为别名，覆盖 detail/body/messages/export curl/generate_code；字符串、布尔、null、负数、小数、0、溢出、两别名冲突 → `invalid_record_id`；合法但不存在仍为 `record_not_found` / `request_expired`。新增 18 组断言；变异①非法类型放行、②禁用别名均被用例抓住后恢复。`SKILL.md` 已写明 |
| P1 后台命令代码侧 | **完成（主机/ArkTS）；真机 blocked** | 新增 N-API `setCommandListener` TSFN 推送，快照轮询保留并按 id 去重；超时由 `platform_operation_timeout` 改为 `platform_state_unconfirmed`，请求不再被假回执关闭，迟到回执仍接受；MCP/VPN 使用命名所有者共享 `DATA_TRANSFER` 任务，最后一个释放才停止；MCP-only 任务被系统取消不再误停未运行的 VPN；回前台强制重同步。新增后端 3 组并发用例、Node 推送去重与所有者保活用例；OHOS Debug/Release HAP 构建通过 |
| P2 h2 复用偶发失败 | **已定位并修复** | 修复前：首轮 15 次 1 次 accepts=2；随后 40 次中 2 次（总 55 次 3 次），请求均成功。日志证明 `Acquire` 两次扫描之间 SETTINGS 到达，第一次不可共享、第二次已非 negotiating，误开第二条连接。合并为单次持锁判定后连续 25 轮 0 失败；完整门禁中的 PRODUCTION 用例通过 |
| P4 策略/语义判定 | **结论完成，未改行为** | HAR 为固定 5 头名单 + URL userinfo 遮蔽；建议保持默认名单，可配置额外头需另行批准。消息翻页已接线（25/页），中间文本是“本页结束下标/总帧数”而非页码；8 帧只有 1 页。详见 `docs/ohos-outbound-egress-policy.md` §7 与 `docs/ohos-device-acceptance-matrix.md` R8 段 |
| P5 版本收口 | **方案完成，未改版本** | 建议 1.1.0 / 1001000（备选 1.0.2），发布前清单、提交切片与回滚见 `docs/ohos-install-coverage.md` R8 段 |
| P3 设备验收 | **blocked（无设备）** | 本轮 `hdc list targets` = `[Empty]`；5.2 需用含上游重连修复的当前 HEAD 复测，5.1/5.7/5.10/5.6 均未执行，不改变 `unverified=11` |

## 2. 最终门禁

```text
命令：powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\DevEco Studio\sdk"
日志：build/ci-r8-final3.log
退出码：0
CTest：65/65（100%）
Node：194/194，fail 0
material-policy：4/4
API 20 兼容包：COMPAT_OK，warnings=0，native=4
HAP：Debug + Release contents check passed；官方 verify-app 均 success（2026-12-14 08:59）
  Debug   sha256=cfb0e88caeecc8b2234a829dd6ab4c5dae86594c0db9a52e4d9235f38dce3311
  Release sha256=d9eb38351d23e5b69e251a8d1e9029f624a3c4436dfccd99174272d95d832f97
  日志：build/r8-verify-Debug.log、build/r8-verify-Release.log
审计：contract_mismatch=0 / integration_errors=0 / unverified=11 / stable_error=53 / runtime_error=48 / blocking=0
契约：contract_extract --check=0；storage_inventory --check=0；23/42/13/43/22 未变
```

过程中的失败与处理（均未隐藏）：

1. `storage_inventory --check` 因 `native_backend.cpp` 行号漂移报 `stale writers.md`；运行生成器仅更新两处行号，`contracts/writers.md` 无路径/写入语义变化。
2. `ohos_native_build_test.py` 的生产集成锚点仍查找已移除的 `platform_operation_timeout`，改为新状态 `platform_state_unconfirmed`。
3. 新增后端并发用例在并行 CTest 下因 sleep/读取时序失败 3 项；改为条件变量等待命令与状态，连续 5 次单独运行通过。
4. 审计一度报 `production_regression_stale`：CTest 后曾触碰测试文件时间戳（内容已还原）。未改审计规则，最终重新运行完整门禁后清零。

## 3. 未完成 / 边界

- **真机全部未验**：后台连续 5 次只读 + 2 轮启停 + 10 分钟、5.2 TUN/h2、5.1 两子项、5.7 迟到响应/翻页、5.10 文件字节均无新证据；不得把主机/ArkTS 结果写成设备通过。
- TSFN 仅在 OHOS 编译通过，线程调度、后台冻结与系统取消的真实行为仍需设备验证；若系统直接冻结进程，连续任务也不能保证命令执行。
- `platform_state_unconfirmed` 未新增 UI 错误码映射：它由 MCP 客户端读取，UI 的 `setCapture` 失败仍走既有错误文本；若要在 UI 单独提示需另走错误码契约。
- 未提交、未推送、未打标签、未改 `AppScope/app.json5`、未动签名/发布配置与 `dist/unsigned`。
- 外部 blocked 不变：AGC release 证书/profile、自托管 runner、ASan/UBSan/libFuzzer、x86_64、API 25 映射、API 27+ SDK/设备。

## 4. P0 提示词 1 逐项收口（2026-12-14 09:16）

按原提示词 7 项重新对照后，发现并补齐首轮遗漏，**未改变 43 工具与 `surface.cpp` schema**：

1. `get_flow_messages` 原先直接 `FramePage`，未知/已释放记录返回 `frames_not_found`；现先 `Find(recordId)`，未知/已释放返回 `record_not_found`，记录存在但帧偏移非法仍返回 `frames_not_found`。历史归档分支在 live 检查之前返回 `frames_unavailable_for_history`，不受影响。
2. `get_flow_body` 增加显式记录存在性检查：未知/已释放为 `record_not_found`，记录存在但无正文仍为 `body_not_found`（原有语义）。
3. 非法参数矩阵补齐五个工具的缺失、字符串、布尔、null、数组、0、负数、小数、指数、溢出与双别名冲突；另加未知/已释放的 body/messages 用例和帧偏移反向用例。
4. `add_favorite` 按原提示词要求**保持原行为**：字符串 `id`，空/非数字/未知仍为 `request_expired`。`SKILL.md` 已说明它与整数 `recordId` 的区别，并如实记录通用 `tools/list` 目前把所有 `id` 标成 integer 的工具级例外；逐工具 schema 修正属于单独的契约变更，本轮未做。
5. 变异验证：禁用 messages 的 `Find` 存在性检查后，“未知 id”和“已释放记录”两条用例失败；恢复后 `aquascope_test_mcp_tools.exe` 通过。此前非法类型放行与禁用 `id` 别名两轮变异仍有效。

补漏后的完整门禁：

```text
日志：build/ci-r8-p0-complete.log；退出码 0
CTest 65/65；Node 194/194；material-policy 4/4
API 20：COMPAT_OK，warnings=0，native=4
Debug/Release HAP contents check passed；官方 verify-app 均 success
  Debug   sha256=0fe24e8db23664176eb3389bcff36ef5875156f98c7b3bce468b6d94263dab38
  Release sha256=c14962b260135e8d0412d1ad6f5299c98c74a6cdbe14d3ac458412a6eae2c3dc
  日志：build/r8-p0-verify-Debug.log、build/r8-p0-verify-Release.log
审计：blocking=0，unverified=11，integration_errors=0；contract/storage --check 均为 0
```

上述新 HAP 哈希取代本文件第 2 节的较早哈希作为本轮最终构建；较早验签记录仍保留，不回改历史。P0 的设备侧行为不涉及新的设备操作，MCP 实际客户端调用仍可在设备恢复后随 5.x 一起抽查。

## 5. R8 整体审查整改（2026-12-14）

### 5.1 已修复

1. **平台命令 listener 生命周期**：`PlatformListenerRegistration` 由 backend 与每次派发共享；N-API `CommandPush` 随最后一个引用释放，替换 listener 不再提前释放 worker 仍可能调用的 TSFN。`Stop()` 在锁外摘除 listener，并等待其他线程的非阻塞 push 提交退出；回调线程自身重入 `Stop()` 不等待自己。等待期间平台命令以 `runtime_closed` 结束，正常 30 秒超时仍为 `platform_state_unconfirmed`。
2. **MCP 后台保活状态**：owner 仅在启动成功后保留；失败 acquire 撤销本次 owner。Ability 串行化开关操作，成功后才提交 `mcpBackgroundHeld`，失败标记 dirty 并回滚 UI 状态；系统取消代际防止旧启动成功覆盖取消。失败后的重试发生在显式 MCP 状态同步、回前台或再次启用时，**不在每次后台轮询中自动重启**，避免持续失败时反复调用系统接口或立即撤销系统取消。
3. **收藏契约**：`add_favorite.id` 的 `tools/list` schema 为 `["string","integer"]`，历史字符串和数字 JSON 均接受；空、非数字、0、负数、小数、布尔和溢出返回 `invalid_record_id`，合法但不存在/释放的记录保持 `request_expired`。
4. **MCP HTTP framing**：实际正文不足声明的 `Content-Length`、EOF/读取失败或长度不一致均返回 400 并关闭连接，不进入鉴权后的 JSON 分发。真实 socket 用例使用“完整合法 JSON 前缀 + 更大 Content-Length + EOF”，确认旧实现会调用工具。
5. **历史分页**：`list_histories.offset/limit` 在 uint32 转换前严格校验；负数、字符串、小数、溢出分别返回 `invalid_offset` / `invalid_limit`，limit 上限 200，显式 0 仍返回空页。

### 5.2 失败与变异记录

- 首次完整门禁 `build/ci-r8-review-fixes.log` 退出 1：API 20 ArkTS 编译发现 `throw error` 违反 `arkts-limited-throw`。两处均改为仅抛 `Error` 实例；`build/r8-fix-api20-retry.log` 的 `COMPAT_OK` 确认修复。
- 生命周期测试最初误把 `Stop()` 导致的 `runtime_closed` 写成 `platform_state_unconfirmed`，并遗漏 mock 启动计数；这些测试预期/夹具错误已修正，未放宽产品断言。
- 变异 1：取消 `Stop()` 的在飞派发等待 → 生命周期测试因“Stop waits for another thread's active push submission”失败；恢复后通过。
- 变异 2：同时跳过 EOF 与正文长度检查 → 短正文测试因未返回 400 且到达工具分发而失败；恢复后通过。
- 变异 3：关闭共享十进制解析的范围检查 → `add_favorite` 溢出及既有 record id 溢出用例失败；恢复后通过。
- 所有临时代码均已恢复；变异日志保留在 `build/r8-review-mutation-*.log`。

### 5.3 验证与边界

最终完整门禁为 `build/ci-r8-review-verified.log` / `build/ci-r8-review-verified-exit.txt`，`CI_EXIT=0`：CTest 65/65、Node 199/199、API 20 `COMPAT_OK`（warnings=0、native=4、min=60000020、target=260000026），审计 `blocking=0`、`integration_errors=0`、`unverified=11`。

最终 HAP contents check 与官方 `verify-app` 均通过（日志 `build/r8-review-verified-verify-Debug.log`、`build/r8-review-verified-verify-Release.log`）：

```text
Debug   sha256=523986e2ea28ea5ec5a4bdf578555c2d8d451821895a96b894f4da631c303e7f
Release sha256=b35fd111490d66a7a204818ed0b0ae071e40f1215c0a4a621c30820c6ead23e1
```

设备相关 `unverified=11` 未手工下调；TSFN 的真实线程调度、进程冻结、后台连续任务和系统取消仍需设备验证。未提交、未推送、未改版本号或签名配置。

## 6. R9 流量规则 MCP 控制阶段 A（2026-12-14）

### 6.1 范围与实现

- 保持 43 个 MCP 工具、23 个原生方法、42 项功能、13 个操作和 22 个存储路径不变；未新增排序、批量、试运行或弱网工具。
- 24 个规则查询/写入工具改用工具级 schema：必填 `index`/`url`/`urls`/`pattern`/`enabled`（按工具实际语义）、block/rewrite/host 枚举、map 状态码 100–599、字符串 `urls` 或数组、字符串 map headers、数组 operations；未知扩展字段继续允许。
- `RuleService` 在合并或修改文档前检查已存在字段的 JSON 类型、整数范围、状态码、headers、operations、urls、枚举和别名冲突。错误统一为 `invalid_argument`；负数/越界 index 保持 `invalid_index`，缺失 URL 保持 `url_required`，非法 remote URL 保持 `invalid_remote_url`。
- `interceptRequest`/`intercept_request`、`interceptResponse`/`intercept_response`、`remoteUrl`/`remote_url` 均参与读取；双别名值冲突返回 `invalid_argument`。
- `update_rewrite` 现在可更新已提供的 `type` 和整个 `operations` 数组，未提供字段保留；`create_redirect` 缺失、空或非字符串 `target_url` 返回 `invalid_argument`。
- `DispatchTool` 与生产 `NativeBackend::CallMcp` 均在任何工具默认执行/确认前拒绝畸形 JSON（`invalid_arguments`），避免解析失败后按空参数创建、删除或启停规则。

### 6.2 测试与变异

- `test_mcp_tools.cpp` 覆盖 20 组非法参数、拒绝后原规则不变、别名、map/rewrite/redirect 合法写入、畸形 JSON 不产生默认 block。
- `test_mcp_http.cpp` 通过真实 `tools/list` 校验规则 schema。
- `test_native_backend.cpp` 验证生产入口的非法更新不增加 applied version、不进入持久化，畸形删除在默认参数执行前拒绝，随后真实 map 流量仍保持原响应。
- 变异：关闭状态码范围检查后，非法状态码用例失败；恢复。将 `CallMcp` 解析失败改回空对象默认值后，畸形删除生产用例失败；恢复。日志为 `build/r9-mutation-status.log`、`build/r9-mutation-json.log`。
- 源码契约和存储 writer 行号已重新生成，`--check` 均通过。

### 6.3 验证与未覆盖边界

最终完整门禁：`build/ci-r9-rule-mcp-verified.log` / `build/ci-r9-rule-mcp-verified-exit.txt`，`CI_EXIT=0`：CTest 65/65、Node 199/199、API 20 `COMPAT_OK`（warnings=0、native=4、min=60000020、target=260000026），审计 `blocking=0`、`integration_errors=0`、`unverified=11`。Debug/Release 内容检查与官方 `verify-app` 均通过：

```text
Debug   sha256=0b78b58e19b031ba8552ebc13ecfdc2cf686ce4fd0437419583232ac5f57d573
Release sha256=ec663693bf1ba20f1ef8761806cbaf13341dab41bbd1c9491796f08050f5c716
```

未改变通配符/正则 matcher、拦截器顺序、持久化格式或敏感信息策略。规则索引仍是数组索引，MCP 与 UI 并发修改的 stale-update 防护、规则移动排序、`update_redirect` 对不存在 redirect operation 的“成功但无变更”语义留待后续单独决策。真实设备上的规则命中、VPN 流量与重启恢复仍需设备验收，主机测试不能替代。

### 6.4 阶段 A 二次对照收口（同日）

逐项对照 24 个规则工具的 schema、读取字段和更新路径后，补齐首轮遗漏：

- `update_block` 与 `update_rewrite` 现在和创建路径一样校验枚举、`operations` 及操作字段；`remoteUrl` 与 `remote_url` 均做字符串类型检查。
- rewrite operation 同时检查直接字段和 `values` 嵌套对象：`type`/`op`、字符串字段、`enabled`、`useRegex`/`use_regex`、`statusCode`/`status_code`（0–599 整数）以及 headers 的字符串/字符串数组值。schema 同步描述该嵌套结构。
- 创建 breakpoint 时 camelCase `interceptRequest`/`interceptResponse` 不再通过校验后被忽略，已与 snake_case 统一读取并断言持久化。
- schema 补齐 map/script `name`、rewrite `target_url`/`type`/`operations` 的实际适用范围、非空 URL/target/pattern/script URL、删除工具 `index`/`enabled` 两种形式的 `anyOf`；`get_rewrite_detail` 不再声明会被忽略的 `enabled`，`create_rewrite` 不声明不会生成 redirect operation 的 `target_url`。未知扩展字段仍允许。
- 更新已有规则时显式拒绝空 `url`（`url_required`）和空 `target_url`（`invalid_argument`），均在合并前返回；空 `remote_url` 仍用于清除元数据。未修改 `update_redirect` 的既有 no-op 行为或删除确认流程。
- 新增独立原子性测试：非法更新返回后完整 `RuleService::State()` 必须逐字节不变；真实 HTTP `tools/list` 对 17 个创建/更新/详情工具的 required 字段及 5 个删除工具的 anyOf 做表驱动检查。
- 变异：移除 `update_block` 枚举检查 → 4 个断言失败；移除 `update_rewrite` operations 校验 → 多个拒绝/原子性断言失败；恢复创建路径只读 snake_case → camelCase 持久化断言失败。均已恢复并复跑通过，日志为 `build/r9a-mutation-block.log`、`build/r9a-mutation-operations.log`、`build/r9a-mutation-alias.log`。

最终完整门禁：`build/ci-r9a-rule-schema-closeout.log` / `build/ci-r9a-rule-schema-closeout-exit.txt`，`CI_EXIT=0`，`CI_TOTAL=80.17s`：CTest 65/65、Node 199/199、API 20 `COMPAT_OK`（warnings=0、native=4），契约/存储检查通过；审计 `contract_mismatch=0`、`stale=0`、`blocking=0`、`integration_errors=0`、`unverified=11`。43 个 MCP 工具计数不变。

本轮精确重建 HAP 的内容检查与官方 `verify-app` 均成功，日志为 `build/r9a-rule-schema-verify-Debug.log`、`build/r9a-rule-schema-verify-Release.log`：

```text
Debug   sha256=c83e21e9374036f9fc795c86ac504908b6c603d608f333c4cbc5474495c64440
Release sha256=67bfc1709f2e9ca1bf755e4b88af6155390103e9524f0a0d88522bdca74c1c4b
```

临时验签证书/Profile 导出已删除，仅保留非秘密日志。未提交、未推送、未改版本号或签名配置；上一节哈希仅属于较早构建，不覆盖本节最终证据。

### 6.5 规则顺序控制与乐观并发保护（阶段 B，计划已批准）

按 `.trae/documents/rule-order-concurrency_plan.md` 实施，未新增 MCP 工具，43 个工具计数不变：

- 六个 `update_block`、`update_breakpoint`、`update_map_local`、`update_rewrite`、`update_redirect`、`update_script` 接受可选 `target_index`。其语义是字段更新完成后的最终零基数组位置；越界/负数为 `invalid_index`，非整数/溢出为 `invalid_argument`。目标范围在字段合并前检查，字段与移动在同一次候选状态和生产提交中完成；成功移动返回最终 `index` 与 `from_index`，相同位置为 no-op。
- 24 个规则查询/写入工具接受可选 `expected_revision`，成功 JSON 增加 `revision`。该值复用 `.native-state.json` 的全局配置文档 `version`，不是按类别独立的规则版本；代理/HTTPS 等其他配置文档提交也可能使其递增。省略参数保持旧客户端行为。
- 不匹配时在执行工具前返回可重试 `rules_changed`，不改变规则、不增加 `applied_version`。HTTP MCP 失败结果通过 `structuredContent.current_revision` 提供当前版本；`NativeUiErrors.ets` 和 base/zh_CN/en_US 文案已同步，契约 `retriable=true`。
- 生产路径在同一 `control_` 锁内完成预检、Dispatch、`CommitDocuments` 与 `SyncMcpRules`；成功提交后返回新版本，no-op 返回当前版本，提交失败不伪造新版本。重启后从状态文件恢复 revision。
- 测试覆盖首↔尾及反向移动、no-op、非法目标原子性、stale update/remove/host、重读后成功、省略 revision 的旧客户端、生产持久化与重启恢复、真实 HTTP structuredContent。变异：关闭 revision 冲突检查导致 5 个断言失败；关闭实际移动导致 3 个断言失败，均已恢复并通过。
- 明确边界：revision/index 不是稳定 rule id，不解决跨进程或多实例同写一个 SupportRoot；未实现批量启停、排序专用工具、试运行或 `update_redirect` no-op 语义变更。

最终完整门禁：`build/ci-r9b-rule-order-revision.log` / `build/ci-r9b-rule-order-revision-exit.txt`，`CI_EXIT=0`，`CI_TOTAL=78.54s`：CTest 65/65、Node 199/199、API 20 `COMPAT_OK`（warnings=0、native=4）、Debug/Release HAP 内容检查通过；审计 `contract_mismatch=0`、`stale=0`、`blocking=0`、`integration_errors=0`、`unverified=11`。契约/存储生成及 `--check`、`git diff --check` 均通过。

本轮精确 HAP 的官方 `verify-app` 成功，日志 `build/r9b-rule-order-verify-Debug.log`、`build/r9b-rule-order-verify-Release.log`：

```text
Debug   sha256=9c8ba990894e5d822097cea0e29af0ae073bfeb02983adc956352d478f656d0b
Release sha256=bf23e1f69d89240dca26246ff69ed98350c5754138f5d05ed30e73eeeb1c1f3b
```

验签临时导出已清理。`hdc list targets` 仍为 `[Empty]`，真机规则移动、MCP/UI 交叉操作、VPN 命中及重启恢复未做设备验收。未提交、未推送、未改版本号或签名配置。

## R8/R9 落库：提交与推送（2026-12-14 19:23）

用户要求"推送代码至仓库"，即对 R8（`PLAN_ROUND8.md`）与 R9 阶段 A/B 的工作区改动给出提交/推送批准。工作区 **41 个修改文件 + 2 个未跟踪计划文档**合成 **1 个提交** `15996a0`（`feat(ohos): R8/R9 round-up - MCP record id contract, background listener, rule ordering and revision guard`，43 files / +2939 / -107）。按 R6/R7 惯例，`build/` 下的门禁日志、设备截图与 HAP 产物不纳入源码提交。

- **门禁**：沿用推送前最后一次完整运行 `build/ci-r9b-rule-order-revision.log` 与 `build/ci-r9b-rule-order-revision-exit.txt`（2026-12-14 19:18，`CI_EXIT=0`，`CI_TOTAL 78.54 s`）：CTest **65/65**、Node **199/199**、API 20 兼容包 `COMPAT_OK`（warnings=0、native=4）、Debug/Release HAP 内容检查通过；审计 `contract_mismatch=0`、`stale=0`、`blocking=0`、`integration_errors=0`、`unverified=11`、`stable_error=53`、`runtime_error=48`；契约 23/42/13/43 与存储 22 项未变。该次运行覆盖全部源码改动（工作区源码最新 mtime 19:16，日志结束 19:18）；提交后未重跑门禁，仅追加本段文档。
- **未包含**：未打标签、未创建 Release、未改 `AppScope/app.json5` 版本号、未动 `dist/unsigned`、未读 `.sign/**` 或根 `ohos/build-profile.json5`、未改签名配置。
- **推送**：`git push origin master` 一次成功（`c728f74..15996a0  master -> master`），`git rev-list --count origin/master..master` = 0；`git ls-remote origin refs/heads/master` = `15996a0160d28b41d455ef84880a57184d40fe46`。未出现 schannel 重试。
- **诚实边界**：真机 11 项仍 `unverified`，本轮无设备接入，不得把主机/ArkTS 结果写成设备通过；TSFN 后台推送仅通过 OHOS 编译与主机用例；`platform_state_unconfirmed` 仍无独立 UI 错误码映射；外部 blocked（AGC 证书/profile、自托管 runner、ASan/UBSan/libFuzzer、x86_64、API 25 映射、API 27+ SDK/设备）不变。

# R10 M1 执行记录：契约哈希归一化、门禁占用重试、并入改动审查（2026-12-14）

执行范围：`PLAN_ROUND10.md` 的 M1（P0 工程可信度 + P1 并入改动审查）。本轮**没有**完整门禁环境（无 Windows、无 DevEco SDK、无 CMake/CTest、无设备），因此下列结论分成"本沙箱实测"与"未验证"两类，未验证项不以组件结果顶替。

## 0. 检出与审查目标

- 沙箱检出（`/workspace/Aquascope-hl59z8ge`）初始 HEAD 为 `6514845`（`docs: record the R8/R9 commit set...`），即三个 `feat: update workspace` 提交的**父提交**；工作区干净，但 `contract_extract.py --check` 已报 5 个契约 stale（见 §1）。
- 远端 `refs/heads/trae/agent-0df14c87170848ef` = `8a0c04a`，其祖先依次为 `9ea4680`、`4a9c78a`、`6514845`。以只读 `git fetch` 取回后 `git merge --ff-only 8a0c04a`，工作树才与规划描述的并入内容一致；`git diff --stat 6514845 8a0c04a` = **22 files, +311 / −99**，与 `PLAN_ROUND10.md` 完全吻合。
- 用户所述本地 `a7c7579`（三提交压成一条）不在远端；内容与 `8a0c04a` 相同，本条按内容审查，提交号差异不影响结论。未推送、未打 tag、未改版本号。

## 1. P0 契约哈希归一化

### 根因（实测证据）

`tool/contract_extract.py:23` 原先用 `sha256(path.read_bytes())`。逐源比对记录值与两种换行字节：

| 源文件 | 记录值 = CRLF 字节 | 记录值 = LF 字节 |
| --- | --- | --- |
| `native-backend/src/runtime/router.cpp` | 是 | 否 |
| `native-backend/src/tools/features.cpp` | 是 | 否 |
| `native-backend/src/tools/tools.cpp` | 是 | 否 |
| `native-backend/src/mcp/surface.cpp` | 是 | 否 |
| `native-backend/src/core/core.cpp` | 是 | 否 |
| `ohos/entry/src/main/ets/nativeui/NativeAdvancedModels.ets` | 是 | 否 |
| `contracts/baseline/ui-errors.json` | 是 | 否 |

7/7 全部匹配 CRLF 字节，证明并入分支在 CRLF 工作区生成契约，Linux 检出必然 stale。`surface.cpp`、`core.cpp` 在该分支中**内容未变**却哈希变化，是同一根因的直接后果。

### 改动

`tool/contract_extract.py` 新增 `canonical_bytes()`：哈希前 `replace(b'\r\n', b'\n')`，`source()` 改用该函数。一次性重生成 5 个契约文件（`ui-methods`、`feature-actions`、`tool-operations`、`errors`、`mcp-surface`），变更仅 35 个 `sha256` 值（5 文件 × 7 源），`count`、条目、行号、23/42/13/43 均未变；`contracts/` 其余文件与 `storage_inventory` 生成的 22 条路径未动。

### 日志（改动前 → 改动后）

- 改动前（LF 工作区）：`Stale native contracts: ui-methods.json, feature-actions.json, tool-operations.json, errors.json, mcp-surface.json`，退出 1。
- 改动后 `--check`：`Native contracts are up to date`，退出 0。
- 全量 CRLF 副本（776 个文本文件转 CRLF）：contract/storage/deps 三项 `--check` 退出 0；在该副本内重新生成契约后与 LF 工作区逐字节一致（0 个差异文件）。

### `storage_inventory` / `deps_inventory` 核查

两者都不哈希文件字节：`storage_inventory.py` 用 `read_text()`（通用换行）比较生成内容与源码行号，`deps_inventory.py` 用 `read_text(errors='replace')` 做 pin 文本匹配并读取 `VERSION` 后 `strip()`，因此本身与换行无关。核查结论"无需改动"，并由新增用例在 CRLF 工作区实证（§3）。

## 2. P0 门禁对 hvigor 临时文件占用的健壮性

`tool/build_ohos_native.ps1`：新增 `Clear-HvigorTemp`，`Invoke-Hvigor` 改为最多两次尝试：

1. `FullHap` 前先清理 `ohos/entry/build/default/intermediates/**/temp`（只删临时目录）。
2. 失败输出匹配 `Failed to delete the file` 时，把首次日志写到 `build/logs/hvigor-attempt1.log`，清理后**只重试一次**；重试成功打印 `HVIGOR_ENVIRONMENT_RETRY` 并注明首次失败属环境占用。
3. 重试后仍是同一错误：抛 `HVIGOR_ENVIRONMENT_BLOCKED`，附 `build/logs/hvigor-attempt2.log`，结论写明"环境占用，非代码失败"，并提示若日志同时含编译诊断则按代码失败处理。
4. 不匹配该错误串的失败不重试，保持 `HAP build failed with exit code N`。

验证方式（本沙箱，Linux + PowerShell 7.4.6 + 假 hvigor 脚本）：

- 两脚本 `Parser::ParseFile` 均无语法错误。
- 锁一次 → 清理后重试成功、`hvigor-attempt1.log` 存在、temp 目录已删除。
- 锁持续 → `HVIGOR_ENVIRONMENT_BLOCKED`，两份日志都在。
- 纯编译错误 → 不重试、无日志目录、结论为代码失败。
- 锁 + 编译错误混合 → 重试后仍报环境结论，但消息显式要求按日志中的编译诊断处置。

**未验证**：Windows PowerShell 5.1 + 真实 hvigor 下的 `SignHap` 场景、真实并发占用复现；不把脚本分支模拟写成门禁已验证。

## 3. P1 逐文件审查（22 个文件）

| 文件 | 改动 | 结论 |
| --- | --- | --- |
| `contracts/errors.json` | 7 个哈希 | 仅换行口径差异，条目/计数未变；由 P0 归一化取代，重生成后稳定 |
| `contracts/feature-actions.json` | 7 个哈希 | 同上 |
| `contracts/mcp-surface.json` | 7 个哈希 | 同上，43 工具与 setup/auth 未变 |
| `contracts/tool-operations.json` | 7 个哈希 | 同上，13 操作未变 |
| `contracts/ui-methods.json` | 7 个哈希 | 同上，23 方法未变 |
| `NativeAdvancedModels.ets` | 新增 `NativeEditorResult.snapshot()` | **通过（附契约）**：见 §4 裁定，浅拷贝 + 只读数组契约 + 用例钉住 |
| `NativeAdvancedPage.ets` | 删除未使用的 `copyData()` | 通过：全仓无引用，删除后无悬空调用 |
| `NativeDocumentPage.ets` | `copy()` 改为调用 `snapshot` | 通过：与原内联实现逐字段等价，注释同步 |
| `NativeFeatureHub.ets` | 搜索空态改用 `NativeEmptyState` + `native_search_empty_hint` + 清空动作 | 通过：与其它列表页空态一致；标签用例已登记 `NativeFeatureHub.ets` |
| `NativeHistoryPage.ets` | catch 分类 native 错误码，文本改用 `NativeUiErrors.resolve` | 通过：已知码显示具体消息，未知文本回退 HAR 恢复提示，符合"不显示裸标识符"红线；用例钉住 |
| `NativeMcpPage.ets` | 记录 `confirmedPort`，运行中改端口给 `native_mcp_port_pending` 提示 | 通过：只影响提示，不改变启动参数读取时机；无契约变更 |
| `NativePausedPage.ets` | `resume`/`drop` 成功后退出编辑态 | 通过：避免对已结束请求继续显示旧字段；仅 UI 状态 |
| `NativeReplayPage.ets` | 新增 `result()` 展示并复制 `data.output`，`run` 提示改 `native_replay_done` | 通过：仅在有输出时渲染；无分页/正文上限变化 |
| `NativeRequestDetail.ets` | 正文空态 `native_body_empty`；tree 页加"复制 JSON"按钮 | 通过：空态不改变 hex/text 判定顺序（空文本优先），复制按钮在空文档时禁用 |
| `NativeRulePage.ets` | `copy()` 改为 `snapshot` | 通过：与原实现等价 |
| `NativeScriptPages.ets` | 5 处 `copy()` 改 `snapshot`；WebSocket `run()` 返回布尔、`send()` 等确认后再清草稿；空态文案改专用键 | 通过：草稿只在原生确认成功后清空；空草稿发送保留既有消息，与新提示一致；用例钉住 |
| `NativeToolPages.ets` | 4 处 `copy()` 改 `snapshot`；新增 `switchMode` 清空旧结果；XML 提示改 `native_format_done`；JSON 树新增原文粘贴/应用 | 通过：方向切换不再把旧结果显示成新方向；`applySource` 先校验 JSON，`act()` 先应用再格式化；用例钉住 |
| `VpnTunnelAbility.ets` | 读取代理参数改为循环 `readSync` 直到填满并 `finally` 关闭 | 通过：修复短读导致 JSON 截断回落默认参数；`stat.size` 为 0 时保持空串 |
| `base/element/string.json` | 10 个新键 + `native_ws_hint` 改写 | 通过：键在三语言齐全（标签用例 ok） |
| `en_US/element/string.json` | 同上 | 通过：与 base 值一致 |
| `zh_CN/element/string.json` | 同上 | 通过：中文翻译与语义一致，无占位符错配 |
| `test/ohos_native_ui_labels_test.cjs` | 空态清单加入 `NativeFeatureHub.ets` | 通过：断言未放宽，仅登记新页面 |

观察（不构成缺陷、未改）：`switchMode` 不清空 `notice`/`error`，切换方向后旧提示可能短暂残留；`send()` 在 `!active` 时 `busy` 不会被复位，属既有模式。

## 4. `snapshot()` 共享引用裁定

选择"**浅拷贝 + 只读数组契约 + 用例断言**"，不改深拷贝：

- 语义与合并前一致：原实现 `JSON.parse(JSON.stringify(...))` 后仍执行 `data.fields = this.data.fields`，`fields` 本来就是共享引用；本次只是把同一语义提取为 `snapshot`，并把 `items`/`actions` 从"深拷贝"变为"共享"。
- 安全性依据：全仓检索未发现对 `items`/`actions` 的原地写（无 `push`/`splice`/下标赋值），页面只做 `fields[].value` 原地编辑后重新赋值 `data`；旧状态对象随即被丢弃，没有跨页面或跨请求共享。
- 性能依据：`items` 上限 100、`output` 上限 512 KiB、`fields[].value` 上限 512 KiB，按键即深拷贝的代价落在 UI 线程；浅拷贝只换顶层身份。
- 保护措施：`NativeAdvancedModels.ets` 的注释写成显式契约（数组只读、不得跨 re-parse 保留快照）；`test/ohos_native_page_behavior_test.cjs` 断言"返回新身份、标量隔离、数组共享"，任何一侧（改成返回原对象或改成深拷贝）都必须显式修改该用例才能通过。

## 5. 新增用例与变异结果

新增/扩展用例：

- `native-backend/tests/test_contract_extract.py`：`test_source_stamp_is_identical_for_crlf_and_lf`、`test_check_passes_in_a_crlf_workspace`。
- `native-backend/tests/test_storage_inventory.py`：`test_check_passes_in_a_crlf_workspace`。
- `test/test_native_only.py`：`test_dependency_pins_survive_crlf_provenance_records`。
- `test/ohos_native_page_behavior_test.cjs`（新文件，7 个用例，被 `ohos_*_test.cjs` 通配自动纳入门禁）：snapshot 身份/字段完整/标量隔离/数组共享、14 处 `copy()` 必须走 snapshot、Unicode `switchMode` 行为、WebSocket 草稿时序、JavaScript 控制台来源、历史页错误分类。

变异（逐个注入后运行上述用例，随后还原）：

| 变异 | 结果 |
| --- | --- |
| `contract_extract.source()` 改回 `read_bytes()` | 2 个用例失败（含 CRLF 工作区集成用例） |
| `snapshot` 改为 `return source;` | 3 个用例失败（身份、标量隔离、switchMode） |
| `switchMode` 删除 `next.output = ''` | 1 个失败（旧结果未清空） |
| WebSocket `send()` 先清草稿再 await | 1 个失败（时序断言） |
| 历史页 catch 固定 `native_history_failed` | 1 个失败（分类丢失） |
| 任一页面 `copy()` 改为 `return this.data;` | 1 个失败（14 处 wiring 断言） |

## 6. 判据状态（诚实）

| 条目 | 状态 | 证据/缺口 |
| --- | --- | --- |
| P0 契约哈希归一化 | **完成（主机实测）** | 两套工作区 `--check` 均 0；CRLF 副本重生成与 LF 逐字节一致 |
| P0 连续 3 次完整门禁 | **未达成** | 无 Windows/PowerShell 5.1/DevEco/CMake/CTest，`ci_native.ps1` 无法运行 |
| P0 门禁占用重试 | **脚本逻辑已验证，真实场景未验证** | PowerShell 7.4.6 + 假 hvigor 四场景；Windows + 真实 hvigor 未跑 |
| P0 文档同步 | **完成** | `README_OHOS.md` 增 R8/R9 MCP 语义段与哈希口径；`docs/README.md` 增索引；`docs/ohos-ci-gate.md` 增两节 |
| P1 逐文件审查 | **完成** | §3 22 行结论 |
| P1 用例与变异 | **完成（本沙箱执行）** | §5；Node 7/7 通过，5 个变异全部杀死 |
| CTest 65/65 | **未执行** | 无 CMake/CTest |
| Node 199/199 | **未执行** | 需 `DEVECO_SDK_HOME`；本沙箱仅 13 个标签用例中的 10 个可跑（3 个需 SDK），另多个套件因缺 `ohos/local.properties` 与 SDK 无法启动 |
| `check_native_only.py` | **环境失败** | 缺 `ohos/oh-package-lock.json5`（被 `ohos/.gitignore` 忽略，需 `ohpm install` 生成），非代码失败 |
| Debug/Release HAP | **未构建** | 无 SDK/Hvigor |
| 设备验收 11 项 | **不变（unverified）** | 无设备，`hdc list targets` 未获取；不手改状态 |
| 契约计数 | **未变** | 23/42/13/43、22 条存储路径 |

## 7. 边界

未推送、未打 tag、未改版本号、未改发布 workflow；未读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`；未改拦截器语义、通配符规则、脱敏名单、64 MiB 正文上限与表单 schema。本轮对 `.ets` 只做了注释级修改（`snapshot` 契约说明），未改任何 ArkTS 行为，因此不需要重新验证 ArkTS 编译；但 HAP 构建本身本轮未执行。

---

# R10 P2 执行记录：规则语义判定（2026-12-14，仅判定，未实施）

依据 `PLAN_ROUND10.md` 的 P2 交付物。本轮**只写结论**：未动契约（23/42/13/43/22 不变）、未动存储格式、未新增 MCP 工具、未改拦截器语义、未改 ArkTS 行为。完整结论、代码行号与迁移成本见 [docs/ohos-rule-semantics-p2.md](docs/ohos-rule-semantics-p2.md)。

## 1. 三项结论

| 项 | 结论 | 关键证据 |
| --- | --- | --- |
| `update_redirect` 的“成功但无变更” | **建议改**：先加 `changed`/`matchedOperations`（兼容），错误码方案另评审 | `rules.cpp:511-521` 只给 `type=="redirect"` 的 operation 写 `redirectUrl`，未匹配也返回 `updated:true`（`815-824`）；`target_url` 在 schema 中可选（`surface.cpp:240-245`），`index` 才是必填；`test_mcp_tools.cpp:350-358` 只断言 `ok`。另有 `op:"redirect"` 别名、规则 `type` 非 redirect 两种静默失效路径 |
| `revision` 是全局配置文档版本 | **保持整体模型**，建议改两处推进版本的行为：HTTPS 开关不再走 `CommitDocuments`；UI 相同内容保存跳过提交 | 版本来自 `.native-state.json`（`native_backend.cpp:166-168`），`CommitDocuments` 每次成功都 `++version_`（`820-823`、`856-860`）；`SetConfig("https")` 也走该路径（`739-746`）；编辑器保存/移动无内容比较（`editor.cpp:242-275`、`rule_crud.cpp:95-158`）。`SKILL.md:80` 已如实写明粗粒度，故属已文档化限制而非隐藏缺陷；不引入 per-kind revision（会牵动事务 `base_version` 与存储结构） |
| 数组索引 / 无稳定 rule id / 跨进程同写 | **保持索引寻址**（本轮不做稳定 id）+ **建议补 UI 版本校验**；跨进程**保持单写者机制**，建议补错误本地化与外部写入检测 | 条目无 `id`（`rules.cpp:351-423`），顺序即优先级（`rewrite.cpp:438-461` 首匹配），删除导致位移；UI 保存无版本校验（`editor.cpp:61-73`、`232-258`）而 MCP 有可选 `expected_revision`。`LeaseSet` 在构造时独占 8 组锁并持有一生（`native_backend.cpp:49-73`、`write_coordinator.cpp:200-229`），第二实例初始化失败；`write_conflict`/`stale_epoch` 未入 `contracts/errors.json` 与 UI 本地化；外部直接改 SupportRoot 不受锁保护且无监听 |

## 2. 三项功能：做/不做

| 项 | 判断 | 理由摘要 |
| --- | --- | --- |
| 批量启停 | **不做** | 已有类目级开关（`remove_*(enabled)`、`set_hosts_enabled`、`save_global`）与逐条 `update_*(enabled)`；新增工具=44，改参数=动契约，且要定义部分失败语义，与“一次调用一次事务、一个 revision”冲突 |
| 排序专用工具 | **不做** | `target_index` 已是“更新后的最终零基位置”，`target_index==index` 为 no-op；专用排序要定义比较键与稳定性，且会直接改变首匹配优先级，误用代价高 |
| 试运行 | **不做（本版本）** | 真实试运行要跑同一拦截器链，脚本规则会执行 QuickJS 与 public-only `fetch`，不是只读；只做 URL 匹配的试运行无法验证 operation 效果；接入需新工具或新 operation，属契约变更 |

## 3. 评测与未达成项（诚实）

- `python3 tool/contract_extract.py --check`、`python3 tool/storage_inventory.py --check` 本轮撰写后仍退出 0；契约计数与 22 条存储路径未变。
- `python3 tool/audit_coverage.py` 本沙箱输出 `blocking:1`、`integration_errors:["production_regression_evidence_missing"]`：缺少 CTest 生成的 `build/native-host/regression.xml`，不是本轮引入的回归，也**不能**据此声称审计通过。规划中的 `unverified=11` 在本检出同样无法复现，因为 `.codeartsdoer/specs/ohos_native_backend/requirements-trace.md` 与 `reports/baseline.json` 不存在；本文不把 `unverified=0` 当作有效结论。
- 未运行完整门禁、未构建 Debug/Release HAP、未跑 CTest/Node 全量、无设备。
- “外部写入会覆盖内存快照”是代码推断（无文件监听 + 提交时整体重写），未做双进程实验；`write_conflict` 的进程级行为有 `test_write_coordinator.cpp:33-56`、`122-149` 支撑，但未在真机多实例验证。

## 4. 边界

未推送、未打 tag、未改版本号、未改发布 workflow；未读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`。本轮新增 `docs/ohos-rule-semantics-p2.md` 与 `docs/README.md` 索引一行，其余为审查记录。

---

# R11 档 B3 评估记录：稳定 rule id（2026-12-14，仅方案，未实施）

依据 `PLAN_ROUND11.md` 档 B3 的“只出方案不动实现”。本轮**未改代码、未改契约文件、未改存储格式、未新增 MCP 工具**；未触碰 `contracts/`、`native-backend/`、ArkTS 源码与对应测试文件（另一同事正在做 zip 导出接线）。完整方案、代码行号与迁移/回滚步骤见 [docs/ohos-rule-identity-b3.md](docs/ohos-rule-identity-b3.md)。

## 1. 基线

- `git fetch` 后 `3bdc24b` 可取；`master`、`origin/master`、`HEAD` 三者一致，即基线为 `3bdc24b`。备选基线 `ab987ab` 在本仓库不可解析（shallow 克隆，`git cat-file -t` 报 `Not a valid object name`），**无法给出与它的差异**。
- 与 `PLAN_ROUND11.md` §四自述不一致：本检出 `contracts/errors.json` 为 **106**（非 109），且 `platform_state_unconfirmed` / `platform_operation_busy` / `runtime_closed` 在 `contracts/` 与 `NativeUiErrors.ets` 中均不存在，即 **A1 改动不在此基线**。引用 R11 数字以本文实测为准。

## 2. 结论

| 项 | 结论 | 关键证据 |
| --- | --- | --- |
| 是否做稳定 id | **建议做，有条件且分期**；排在 P0（UI 版本校验）之后，与 B1/B2 串行 | 收益边界见下格 |
| `id` 的真实收益 | 只覆盖：不带 `expected_revision` 的客户端、UI 编辑器（无版本校验）、外部恢复导致的重排与 revision ABA、未来多写者 | `SKILL.md:80`；`editor.cpp:252-258`；`docs/ohos-rule-semantics-p2.md` §2.2 |
| 已正确带 `expected_revision` 的客户端 | **`id` 的安全增量接近 0**：同进程内 revision 匹配即意味着没有提交发生，旧 `index` 仍指向同一对象 | `native_backend.cpp:820-823`、`856-860`；`dispatcher.cpp:1531-1540` |
| 原命题校正 | “跨进程并发互写”在当前实现下不成立：`LeaseSet` 独占 8 组锁使第二实例初始化直接失败；VPN 扩展是独立进程但不写规则存储 | `native_backend.cpp:49-73`；`write_coordinator.cpp:200-263`；`module.json5:44-50`；`VpnState.ets:15-16` |
| `id` 不能替代什么 | 不能替代 revision（同一目标被整条替换时仍丢更新）；不能替代租约（多实例互斥） | `rule_crud.cpp:84-104`（UI 保存整条替换） |
| 不做 | 删除 `index`、per-rule revision、`id` 进 sidecar 命名、`id` 作为排序键 | `rewrite.cpp:438-461`（数组顺序即优先级） |

## 3. 方案要点

- **生成与持久化**：`<prefix>_<32 hex>`（`blk`/`bkp`/`map`/`rwt`/`scr`），`RAND_bytes` 128 bit，不用时间戳/计数器；写入现有 5 个规则文档条目的可选 `id` 字段，**不新增存储路径**（22 条不变）。5 个文件在契约里是 `unknown_field_policy: preserve`，生产加载原样解析、提交只改 sidecar 引用字段，所以旧构建会保留 `id`。
- **迁移**：`LoadRules` 之后、`engine_.Apply` 之前做一次性回填；有改动才提交，走 `CommitDocuments` 单事务（一次 `version+1`）；幂等，二次启动零写入；失败降级为“无 id、按 index”，不阻断启动。
- **回滚**：首选装回旧包（`id` 被当作未知字段保留）；事务层有 `.bak` + journal 与 `RecoverTransactions`；离线清理脚本可选且不进契约；无不可逆点。
- **MCP 影响**：24 个规则工具中 13 个输入 schema 变化（6 `update_*`、2 detail 的 `required [index]` → anyOf `[id]`/`[index]`；5 `remove_*` 的 anyOf 变三项），工具总数不变；`expected_revision` 语义保持不变，二者正交不可互替；结果补 `id`；新增 `rule_not_found`（`retriable:false`），须进 baseline 才会出现在 `errors.json`（106 → 107）。
- **并存策略**：P1 只输出 `id`、P2 双轨寻址、P3 把 `index` 文档化为“位置快照”但不删除；同时给 `id` 与冲突 `index` → `invalid_argument`。
- **UI 侧**：`NativeRulePage` 把 `item.id` 当不透明字符串回传，native 解析即可，**ArkTS 零改动**；但 `RuleCrud::Update` 整条替换，必须强制保留原 `id`，否则每次保存都换 id。
- **分期**：P0 UI 版本校验（S）→ P1 id 可观测（M，**不可单独发布**）→ P2 双轨寻址（M）→ P3 文档降级（S）。
- **前置条件**：契约变更批准；与 B1 串行（同改 `surface.cpp`/`native_backend.cpp`/`test_mcp_http.cpp`）；Windows runner 全量门禁；可安装设备做 UI 走查；迁移/回滚演练；确定 `rule_not_found` 是否入稳定契约。

## 4. 判据与未达成项（诚实）

- 已执行并通过：`python3 tool/contract_extract.py --check`、`python3 tool/storage_inventory.py --check` 均退出 0；契约计数 23/42/13/43、22 条存储路径、106 个错误码未变。
- `python3 tool/audit_coverage.py` 本沙箱输出 `blocking:1`、`integration_errors:["production_regression_evidence_missing"]`（缺 `build/native-host/regression.xml`），不是本轮引入的回归，也**不能**据此声称审计通过。
- 本沙箱无 `pwsh`/`cmake`/`g++`/`powershell`、无 DevEco SDK、无设备，因此未跑 CTest/Node 全量、未构建 Debug/Release HAP、未做设备与多实例验证。方案中“实现后会怎样”的判断均为代码路径推断；“旧构建保留未知字段”这一回滚前提也需要一次实测（旧包 + 新数据）才算证据。

## 5. 边界

未推送、未打 tag、未改版本号、未改发布 workflow；未读 `.sign/**`、根 `ohos/build-profile.json5`、`local.properties`。本轮新增 `docs/ohos-rule-identity-b3.md` 与 `docs/README.md` 索引一行，`review.md` 仅追加本节，其余文件未改动。

---

# R12 续写与验证记录：Surge 规则/插件兼容层（2026-12-15）

本轮起点：`HEAD=a455329`，工作区有上一轮未提交的 Surge 兼容层改动（55 个修改文件 + 3 个新文件），契约已重新生成。本轮**重新读取源码、复跑门禁、补齐文档、修掉验证中暴露的问题**，不新增功能面。

## 1. 功能面（已在工作区，本轮未扩展语义）

| 层 | 内容 |
| --- | --- |
| 原生 | `native-backend/src/interceptors/surge.{h,cpp}`（1409 行）：9 种规则类型 + `RULE-SET`、`[Rule]`/`[URL Rewrite]`/`[Map Local]`/`[Header Rewrite]`/`[Script]` 模块章节、`$done`/`$persistentStore`/`$notification`/`$httpClient` 预置；`RuleEngine::Apply` 以优先级 `-100` 插入拦截器链 |
| 脚本宿主 | `script::FetchRequest` + `RequestFetchHandler`（method/headers/body），`__scriptResult` 在待处理 job 之后读取，`$done` 可覆盖旧式返回值 |
| 数据 | `request_surge.json` / `request_plugin.json`（SupportRoot，`set` + `list`，`request_surge` 额外顶层键 `ruleSets`），稳定 id 前缀 `srg`/`plg`，启动时单事务补齐 |
| MCP | 6 个工具（45→51）、`set_rules_enabled`/`sort_rules` 的 `kind` 扩到 7 类、`list_rules` 增 `surgeRules`/`plugins` |
| ArkTS | `FeatureRouter` 功能 42→44、表单 schema/labels、功能卡片/图标、三语文案 |

## 2. 本轮实际发现并修复的问题

### 2.1 门禁在本机会话中的 `%TEMP%` 限制（环境，非代码）

直接跑 CTest 时有 25 个用例以 `filesystem error: cannot create directories: Permission denied [C:\Users\ADMINI~1\AppData\Local\Temp\...]` 失败或 `0xc0000409` 崩溃。逐项定位后确认：当前执行环境禁止**子进程**写入真实 `%TEMP%`，而 PowerShell 自身可写；把 `TEMP`/`TMP` 指向 `build/tmp` 后同一批用例全部通过。

- 结论：**不是代码回归**，但该环境下必须带 TEMP 重定向复跑门禁，否则结果不可信。
- 处置：本轮所有门禁与 CTest 复跑均显式设置 `TEMP`/`TMP`，并把该说明写入 `docs/ohos-surge-compat.md`。未修改测试代码去规避环境限制。

### 2.2 `MCP.tools` 的真实失败：Windows 路径拼 JSON（测试缺陷）

环境问题排除后仍剩 1 个失败：`mcp detail accepts the archive path as historyId`。`native-backend/tests/test_mcp_tools.cpp` 把 `historyId` 直接用字符串拼进 JSON，Windows 归档路径里的 `\b`（`...\build\...`）和 `\t`（`...\tmp\...`）是**合法 JSON 转义**，解析后 identifier 被改成含退格/制表符的错误值，因此 `history_not_found`。

- 生产解析逻辑没有错：`ResolveHistoryTarget` 的比较、目录约束与 `SafeArchiveName` 均正常。
- 修复：新增 `JsonQuote()` 并对该断言转义；同一文件的其余断言与生产代码未改。修复后 `MCP.tools` 通过。
- 该失败在 Linux（正斜杠路径）上不会出现，属于 **Windows 专属测试缺陷**，不是本轮 Surge 改动引入。

### 2.3 脚本 `File` 沙箱可读抓包正文/历史（安全加固）

Surge 模块脚本与既有脚本规则共用 SupportRoot 沙箱，`File` 只拒绝凭据/事务/MCP 审计文件，`bodies/` 与 `history/` 未被拒绝：导入的社区模块可以枚举用户抓包正文与归档。本轮把两者加入 `kDeniedPrefixes`，并在 `test_script.cpp` 增加两条否定断言（`history/...`、`bodies/...` 均返回 sandbox 错误）。`$persistentStore` 使用的 `surge_store.json` 不受影响。

### 2.4 设备验收工具的契约计数未同步（门禁真实失败）

`tool/device_acceptance.py` 仍写死 `EXPECTED_MCP_TOOLS = 45`、`EXPECTED_CONFIRMATION_TOOLS = 12`，设备用例 fixture（`test/ohos_device_acceptance_test.cjs`）也按 45/12 造数据。Surge 加入后工具数为 51、需确认工具为 14，HostOnly 的 node 阶段因此先红了一次。已同步两处常量与 fixture（`45/12 → 51/14`）及用例断言，`ohos_device_acceptance_test.cjs` 5/5 通过。这条属于"契约计数变更后必须全仓搜索"的遗漏，不是 Surge 逻辑错误。

### 2.5 合成响应的 reason phrase（小修）

`ApplySyntheticResponse` 把任意状态码的原因短语都写成 `"OK"`（`code == 200 ? "OK" : "OK"`），Map Local 缺失文件也固定写死 200/404 两种。改为 `ReasonForStatus()` 映射（200/201/204/301/302/303/304/307/308/400/401/403/404/405/429/500/502/503，未知码留空），并补 `Map Local` 404 与脚本合成 403 的 reason 断言；同时删除一段 `set-header` 空值处理的空 `if`。

## 3. 验证结果（本机，2026-12-15）

| 检查 | 结果 | 证据 |
| --- | --- | --- |
| 契约/存储清单 | 通过 | `contract_extract.py --check`、`storage_inventory.py --check` 退出 0；计数 **23 方法 / 44 功能 / 13 操作 / 51 MCP 工具 / 24 存储路径 / 118 错误码** |
| `ci_native.ps1 -HostOnly` | **退出 0** | `build/ci-hostonly-surge-final3.log`，`CI_TOTAL 44.28s`；contracts/native-host/arkts-node/material-policy/api26-config/shadow-and-entry/audit 全过 |
| CTest | **66/66** | 含 `SURGE.rules`（规则解析/匹配/拒绝短路/模块解析/运行时改写/脚本/`$httpClient`/`$persistentStore`/id/6 工具） |
| Node ArkTS 替代测试 | **216/216** | `ℹ tests 216 / pass 216 / fail 0`；新增 surge/plugin 表单用例 |
| 功能审计 | 通过 | `blocking:0`、`contract_mismatch:0`、`stale:0`、`integration_errors:0`、`unverified:11`（设备项未动） |
| Debug HAP | 成功 | `build/native-delivery/Debug/entry-default-signed.hap`，包内容检查通过 |
| Release HAP | 成功 | `build/native-delivery/Release/entry-default-signed.hap`，包内容检查通过 |

说明：上述门禁与两个 HAP 均在**最终源码**（含 `host.cpp` 沙箱加固、`surge.cpp` reason phrase 与测试补充、设备验收计数同步）之后重跑/重出，Debug/Release 包内容检查均通过。

## 4. 文档与契约同步

- 新增 [docs/ohos-surge-compat.md](docs/ohos-surge-compat.md)：数据契约、匹配语义、策略表、章节矩阵、脚本 API、UI/MCP、边界、验证记录。
- `docs/README.md` 增加索引行；`README_OHOS.md` 增加 R12 段落并把 `expected_revision` 工具数改为 32。
- `SKILL.md`：工具数 45→51、新增 surge/plugin 工具与章节语义、`expected_revision` 26→32、`sort_rules` 优先级顺序、`File` 沙箱新增拒绝 `bodies/`、`history/`。
- `AGENTS.md`：契约计数改为 23/44/13/51，存储路径 22→24 并注明两个 Surge 文档。
- `tool/device_acceptance.py` 与 `test/ohos_device_acceptance_test.cjs`：MCP 工具/需确认数 45/12→51/14。
- 未改版本号、未改发布 workflow、未推送、未打 tag。历史文档（如 R7 设备矩阵中的 43 工具）按"历史计数不被后续文档覆盖"的约定保持原样。

## 5. 未完成/仍需证据

1. **设备侧 11 项**仍为 `unverified`：无设备，未安装、未跑 VPN/转发/MITM，也未在设备上验证 QuickJS 插件行为。本文件不给出设备结论。
2. **HAP 与最终源码一致性**：本轮已在最终源码后重出 Debug/Release HAP；此后任何源码改动都需要重新出包，本记录不对后续改动背书。
3. **`requires-body` 未生效**：只解析保存，不改变请求脚本拿到的 body 时机（文档已标注为边界，未实现）。
4. **`[MITM]` 未接线**：主机名只记录，不触发解密；`PROXY`/命名组只放行不选节点。
5. **`$persistentStore` 的 `surge_store.json`** 是脚本数据，不在 24 条存储路径与事务内；外部改写不被感知（已写入边界）。
6. **多实例/跨进程**：仍受既有写租约限制，未做双进程实验。

---

# R13 接线记录：`requires-body` 与 `[MITM]`（2026-12-15）

R12 把两项标为"只记录、不生效"。本轮把两者接进真实链路，仍然**不新增契约计数**（23/44/13/51、24 路径、118 错误码不变），不新增存储文件，不改写入配置。

## 1. `[MITM]` → TLS 解密

- **解析**：`ParseSurgeModule` 现在去掉 `%APPEND%` 前缀、保留 `-host` 排除项、丢弃空项；`SurgeTable::MitmHostnames()` 对启用插件取并集并去重（保持顺序）。
- **快照**：`RuleEngine::Apply` 成功后保存该并集（带互斥量），`SurgeMitmHostnames()` 按值返回；插件增删、禁用或改模块后，下一次规则提交/重启即重算。
- **决策**：新增 `runtime::DecryptHostAllowed(config, module_hostnames, host)`，`ConfigureProtocol` 用它替代原来的白名单/黑名单内联逻辑。顺序是：黑名单命中 → 否；未启用白名单 → 是；白名单命中 → 是；否则模块正向项命中 → 是（模块 `-项` 命中 → 否，只撤销模块自己的加入）。`enableSsl` 仍是总开关。
- **可见性**：`get_ssl_proxying_list` 在持久化配置上追加 `moduleMitmHostnames` 与 `moduleMitmCount`，说明哪些主机因模块而进入解密范围。
- **不落盘**：模块主机名不写 `config.cnf`、不进规则事务、不推进 `expected_revision`；测试直接断言配置文件中不含这些主机名。

安全取舍：模块声明会扩大解密范围，这是 Surge 模块的预期语义，但**不能**覆盖用户显式黑名单或关闭 SSL 总开关；要让用户可核对，列表通过 MCP 暴露。UI 不在本轮改动范围，`hosts` 页面仍只显示用户自己的白/黑名单。

## 2. `requires-body` → 可用性守卫

Aquascope 在 `kOnRequest`/`kOnResponse` 之前总是读完整个正文（`protocol.cpp` 先 `Body(...)` 再 `chain->Run`），所以无法复刻 Surge 的"头部先到、正文后到"时序。本轮把它接成**语义守卫**：当消息声明了正文（`Content-Length > 0` 或非 identity `Transfer-Encoding`；响应排除 1xx/204/304）而交换体为空时，跳过该脚本并写 trace `surge-plugin:requires-body-skip:<plugin>`；正文存在时行为不变。这样标记不再是无效果字段，也不会对正常流量制造伪延迟。

已知不对称（已写入文档）：没有正文的 GET 请求即使 `requires-body=true` 也照常运行脚本——守卫只防"声明了却没有正文"。

## 3. 测试与变异

- `native-backend/tests/test_surge.cpp`
  - `[MITM]`：`%APPEND%` 归一化、`-skip.test` 保留、跨条目去重与顺序。
  - `requires-body`：请求有声明无正文 → 跳过 + trace；有正文 → 执行；响应侧同样两态。
- `native-backend/tests/test_native_backend.cpp`
  - `TestModuleMitmPolicy()`：白名单命中、黑名单优先、模块加入、模块排除、白名单关闭时全解；并用真实 `NativeBackend` + `request_plugin.json` 断言 `get_ssl_proxying_list` 的并集/计数，以及 `config.cnf` 未写入模块主机。
- 变异（逐个注入后运行、再还原）：
  - `requires-body` 守卫改恒假 → `SURGE.rules` 失败（`requires-body script is skipped...`）。
  - 清空 `[MITM]` 排除循环 → `PRODUCTION.integration` 失败（`module exclusion removes the module opt-in`）。

## 4. 验证结果

| 检查 | 结果 |
| --- | --- |
| 契约/存储 | `contract_extract.py --check`、`storage_inventory.py --check` 退出 0；仅 `contracts/writers.md` 因 `native_backend.cpp` 行号变化重新生成（2 行） |
| CTest | **66/66**（含新增断言与 `TestModuleMitmPolicy`） |
| `ci_native.ps1 -HostOnly` | **退出 0**，`CI_TOTAL 44.92s`；Node **216/216**；审计 `blocking:0`、`contract_mismatch:0`、`stale:0`、`integration_errors:0`、`unverified:11` |
| Debug/Release HAP | 均退出 0，包内容检查通过（`build/native-delivery/Debug|Release/entry-default-signed.hap`） |

## 5. 边界

未新增 MCP 工具/存储路径/错误码；未改 `[MITM]` 之外的拦截器语义；未做设备侧 MITM 验证（无设备），因此"设备上确实能解密模块声明的主机"仍属未验证。UI 不展示派生主机名，客户端需通过 `get_ssl_proxying_list` 查看。

---

# R14 接线记录：头部阶段与模块内嵌 Map Local（2026-12-15）

R13 遗留两条边界，本轮一并消掉：请求脚本"正文前执行"的时序，以及 `[Map Local]` 只能读磁盘。

## 1. 新增 `Hook::kOnRequestHead`

- `chain.h` 增加 `Hook::kOnRequestHead`（`HookName` 返回 `onRequestHead`），`Exchange` 增加 `request_head_intercepted`。
- `ProtocolSession::Http` 在**解析完请求头、读取正文之前**构造一次头部交换体并跑 `kOnRequestHead`：
  - Surge 规则判定（REJECT/REJECT-DROP）与 `requires-body=false` 的请求脚本在此阶段执行；
  - 若短路（合成响应或 blocked），**不读取客户端正文**，直接回响应并关闭连接；捕获索引仍记录这条请求（`capture.begin/complete`）；
  - 未短路时把脚本改过的 `headers`/`method`/`url` 传回，正文框架（framing）仍按**原始头**固定，脚本不能改变客户端已声明的字节数。
- `Exchange(...)` 增加 `url_override` 与 `request_head_intercepted` 两个可选参数，`kOnRequest` 阶段据此跳过已执行过的脚本，避免重复。
- 分阶段选择在 `SurgeInterceptor::RunPluginRequest(..., body_available)`：头部阶段只跑 `!requires_body`，缓冲阶段只跑 `requires_body`（若头部阶段没跑过则跑全部，保证 HTTP/2 与单测路径不丢脚本）。
- 头部阶段返回的 `body` 被**显式忽略**（`ApplyScriptResult(..., body_available=false)`），因为正文还不存在；返回 `method`/`url`/`headers`/合成响应仍生效。

## 2. `[Map Local]` 内嵌文件

- `SurgeMapLocal` 增加 `body`/`embedded`；`SurgeTable::Load` 在解析插件时，若 `files` 里存在与 `path` 同名的条目，直接存入内存并标记 `embedded`——**不写 SupportRoot**，因此规则加载不会变成存储写入方。
- `RunPluginExecute` 优先用内嵌内容，其次读磁盘；两者都没有才是 404 + `map_local_file_missing`。Content-Type 仍按路径扩展名推断。

## 3. 同时修掉的两个真实缺陷

### 3.1 MCP 写入的 surge/plugin 从不进入引擎

`NativeBackend::CallMcp` 提交时只把 5 个旧类别（block/breakpoint/map/rewrite/script）从 `RuleService` 拷回 `documents_`，`surge`/`plugin` 被漏掉：工具返回 `ok`，规则却既不入引擎也不落盘。已补全为 7 类。

### 3.2 `SurgeTable::Load` 不认 MCP 的 `rules` 键

MCP 状态用 `rules`，持久化文档用 `list`，而 `SurgeTable::Load` 只读 `list`，所以即使 3.1 修好，MCP 新建的规则仍不生效。现在两种键都接受。

> 尝试过把 `CommitDocuments` 的校验对象从 `source` 改成归一化后的 `candidate`，但 `candidate` 已把 map/rewrite/script 正文替换成 sidecar 路径、文件尚未写入，导致 `PRODUCTION.integration` 报 `rule_item_read_failed`。已回退并保留注释说明为何必须校验 `source`——正确修法是让加载器接受两种键（即 3.2）。

## 4. 测试

- `SURGE.rules` 新增：模块内嵌 Map Local 直出；头部阶段跑 `requires-body=false` 脚本且不见正文、能改 URL；`kOnRequest` 不重复执行；`requires-body=true` 在头部阶段不跑、正文就绪后跑一次。
- `PRODUCTION.protocol` 新增两条端到端用例：客户端只发头、声明 `Content-Length: 1000000` 却不发正文，代理仍能在 3 s 内返回脚本合成响应（418）与 REJECT（403）——这直接证明"正文未到就决策"的时序，而不是只测函数。
- 端到端用例还暴露了类别开关语义：新建规则文档默认 `enabled:false`，必须用 `setConfig`（类别开关）而非 `set_rules_enabled`（逐条）才会生效，已写入 SKILL。

## 5. 验证结果

| 检查 | 结果 |
| --- | --- |
| CTest | **66/66** |
| Node ArkTS 测试 | **216/216** |
| `ci_native.ps1 -HostOnly` | 退出 0，`CI_TOTAL 48.53s`，审计 `blocking:0`、`stale:0`、`contract_mismatch:0`、`integration_errors:0` |
| 契约/存储 | 重新生成后 `--check` 退出 0（`writers.md` 行号随 `native_backend.cpp`/`protocol.cpp` 变化） |
| Debug/Release HAP | 均退出 0，包内容检查通过 |

## 6. 边界

- 头部阶段只覆盖 HTTP/1.1；HTTP/2 的 `requires-body=false` 脚本仍在正文就绪后执行（时序不提前），这是已知不对称。
- 头部阶段不能改写正文，也不能改变已声明的正文长度；短路时连接在响应后关闭。
- 设备侧仍未验证（无设备）：真机上的上传中断、VPN 链路与 QuickJS 行为都没有结论。

---

# R15 收口：HTTP/2 头部阶段、正文替换、类别开关可见性（2026-12-15）

R14 遗留四条，本轮解决其中三条工程项，第四条（设备）复核后仍不可做。

## 1. HTTP/2 头部阶段

`ProtocolSession::H2` 在 `kHeaders` 事件（`FromH2Request` 之后、任何 DATA 之前）构造头部交换体并跑 `kOnRequestHead`：

- 短路（合成响应/REJECT）时直接把响应写入该流的 `Pipe`，`head_answered=true`，并立即 `capture.begin/complete`；
- 后续到达的 DATA 被丢弃，但**照常归还连接级与流级流控窗口**，避免客户端因窗口耗尽而卡死、也避免影响同连接上的其他流；
- 未短路时把 `method`/`headers`/`url`/正文替换带入 `Exchange()`，并传 `request_head_intercepted=true`，缓冲阶段不再重复执行同一脚本。

## 2. 头部阶段改写正文与 Content-Length

`Exchange::request_body_replaced` 表示"头部阶段提供了替换正文"。HTTP/1.1 的实现是：客户端字节**仍然读完**（否则 keep-alive 连接上的下一个请求会从残留字节里解析），但 `body` 被替换，`Content-Length` 在 `Exchange` 里按替换后的长度重算。HTTP/2 侧替换正文直接作为流正文发送，`content-length` 同样按实际正文写出。

这解决了"头部阶段不能改写正文"的限制，但没有也不可能改变**客户端要发多少字节**——那是客户端已声明的，代理只能选择读完或丢弃。

## 3. 类别开关不再静默

新建规则文档默认 `enabled:false`（既有设计，与 UI 一致），此前 MCP `create_*` 只返回 `created:true`，调用方会以为规则已生效。现在结果额外带 `categoryEnabled` 与 `applied`：`applied:false` 明确表示"已存储但引擎不会匹配，需用 `setConfig` 打开类别开关"。

## 4. 测试

- `SURGE.rules`：头部阶段 `requires-body=false` 脚本记录替换正文并置 `request_body_replaced`；`create_*` 在类别启用时 `applied:true`、关闭时 `applied:false` + `categoryEnabled:false`。
- `PRODUCTION.protocol` 新增三条端到端用例：
  - **H2 头部阶段**：客户端只发 HEADERS（声明 1 MB）从不发 DATA，仍收到 418 与 `h2-early` 正文；
  - **HTTP/1.1 正文替换**：脚本把 5 字节上传换成 `replaced-by-header`，上游 echo 回来的正是替换正文（证明 `Content-Length` 已按替换长度重算）；
  - 既有的 H1 提前响应/提前 REJECT 用例继续覆盖时序。

## 5. 验证结果

| 检查 | 结果 |
| --- | --- |
| CTest | **66/66** |
| Node ArkTS | **216/216** |
| `ci_native.ps1 -HostOnly` | 退出 0，`CI_TOTAL 48.41s`，审计 `blocking:0`、`stale:0`、`contract_mismatch:0` |
| 契约/存储 `--check` | 退出 0 |
| Debug / Release HAP | 均退出 0，包内容检查通过 |

## 6. 设备侧：仍然无结论

本轮再次执行 `hdc list targets`，输出仍为 `[Empty]`。因此以下三项**没有**结论，也不写成通过：

1. 真机上传中断（客户端中途断开时 HTTP/1.1 连接不可复用、HTTP/2 流被重置的行为）；
2. VPN 链路下的头部阶段（TUN 前向、CONNECT 复用）；
3. 设备上 QuickJS 执行 Surge 脚本的时序与资源限制。

`tool/device_acceptance.py` 的 11 项仍为 `unverified`，未手改。要推进需要接入设备并单独授权。
