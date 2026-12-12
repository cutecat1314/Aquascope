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
