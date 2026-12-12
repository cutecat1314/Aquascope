# Aquascope 优化提示词集（第四轮 · 9 项 · API 26 适配版）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
本文件承接 `OPTIMIZATION_PROMPTS.md`（第一轮治理）、`OPTIMIZATION_PROMPTS_ROUND2.md`（第二轮 9 项）与 `OPTIMIZATION_PROMPTS_ROUND3.md`（第三轮本地 6 项），**不覆盖**它们。主题仍是那 9 条，但每条只针对**当前仍未收口的部分**，已完成的能力作为不变量列出，不重复施工。

本版补了 **API 26 落点**：本机 SDK 是 API 26（`26.0.1.120`），构建产物 `minAPIVersion=targetAPIVersion=260001026`，即应用**已经是 API 26 独占**。因此提示词要求优先使用 API 26 的系统能力（VPN 授权观察、列表内存策略、自定义证书校验、窗口快照等），而不是继续手写等价逻辑；同时要求处理 API 26 的行为变更，而不是只把 `@since` 抄进注释。

每条可独立投喂，建议一次只跑一条，跑完完整门禁再进下一条。第 5、7、8、9 条需要额外批准或外部条件，未获条件时只允许产出方案/脚本/证据模板，不允许把状态写成通过。本轮要达成什么、怎么判定，见配套的 `GOAL_ROUND4.md`。

## 本轮目标（完成定义）

本轮不是"再刷一遍测试"，而是把 9 个主题各自的**最后一段缺口**变成可判定的事实：

1. 出站安全从"能拦"走到"重定向、WebSocket 解析、TLS 失败、remote_url 四条边都有人管"，且失败可诊断。
2. 依赖从"有清单"走到"断网也能构建、SDK 版本有断言、产物哈希可追溯"，但不虚报字节级可复现。
3. 性能从"有主机基线"走到"内存峰值、大正文、历史规模、导出、压缩、SSE 长连接都有数字"，并据此决定 `-PerfCheck`。
4. 解析从"确定性畸形语料"走到"TLS record/IPv6 扩展头覆盖 + sanitizer 真正可运行或给出可复现的安装路径"。
5. 发布瘦身：给出量化影响与 A/B/C 的可回滚执行单，**等批准**；不擅自迁移、不改写历史。
6. h2 从"串行复用 + SSE 逐 DATA"走到"trailers/GOAWAY/SSE 边界闭合"，h2c CONNECT 逐流只做方案与开关位，**等批准**。
7. 自托管 runner：给出可直接照做的落地与失败语义验证单，**等 runner**。
8. 11 项设备验收：给出按依赖排序的执行单与证据格式，**等授权设备**。
9. 实机 UI：给出字号/暗色/长列表/键盘/保存面板的验收矩阵，**等设备**。

全局完成定义（任何一条都适用）：完整门禁退出码 0；CTest 与 Node 计数只增不减；审计 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`；`unverified` 不因本地测试或构建成功而减少；所有"未做/不可用/被阻塞"都有明确文字，不用绿色结论掩盖；**每条回复都要有"API 26 落点"小节：用了哪个 `@since 26.0.0` 能力（附 `.d.ts` 文件与行号），或明确说明为什么不适用**。

## API 26 基线（本机实测，2026-12-11）

**版本事实**

- SDK 根：`D:\Appdata\DevEco Studio\sdk`；`ets/oh-uni-package.json` 为 `apiVersion=26`、`platformVersion=26.0.1`、`version=26.0.1.120`、`releaseType=Beta1`。
- 产物已经是 API 26 独占：`ohos/entry/build/default/intermediates/{merge_profile,package}/default/module.json` 里 `minAPIVersion=targetAPIVersion=260001026`、`compileSdkVersion=26.0.1.120`。所以**不需要**给 API 26 接口加 `canIUse` 或"低版本降级"分支；反过来，"还兼容 API 18"的说法不成立。
- `ohos/build-profile.example.json5` 里的 `compatibleSdkVersion: "5.1.0(18)"` 只是示例，**不是实际配置**；实际 API 级别只从构建产物的 `module.json` 读。禁止读 `ohos/build-profile.json5`（含签名配置）。
- API 26 当前是 **Beta1**：接口可能随正式版调整。用到 `@since 26.0.0` 的能力时，必须在代码注释与文档里写明 SDK 版本，不要把它当长期稳定 ABI。

**API 26 可用能力（本机 SDK 已声明，可直接用）**

| 能力 | 声明位置 | 对哪条提示词有用 |
| --- | --- | --- |
| `vpnExtension.createVpnObserver()`、`VpnObserver.onAuthorizationResult/offAuthorizationResult` | `ets/api/@ohos.net.vpnExtension.d.ts` L133/L161 | 区分"用户拒绝 VPN 授权"与"创建失败"（6/8） |
| `@ohos.net.http` 的 `ValidationContext{pemCerts,x509Certs,host,ip}` + `ValidationCallback` | `ets/api/@ohos.net.http.d.ts` L567 | 自定义证书校验/证书失败诊断的对照实现（1） |
| `reuseConnections`、`inactivityMs`、`usingSocks5Proxy`、`enablePartialChain` | 同上 | 连接复用、空闲超时、SOCKS5、部分链校验（1） |
| `connection.setAppHttpProxy`、`Socks5Proxy`、`Socks5DnsStrategy`、`getSystemNetPortStates`、`queryTraceRoute` | `ets/api/@ohos.net.connection.d.ts` | 代理一致性、隧道/端口诊断（1/8） |
| `LazyForEachMemOptStrategy`、`LazyForEachOptions{memoryOptimizationStrategy,customComponentFreezeMode,releaseStrategy}` | `ets/component/lazy_for_each.d.ts` | 长列表内存（9；项目已用一部分） |
| `RepeatMemOptStrategy`、`ReusableOptions{memoryOptimizationStrategy}`、`ReusePoolOwnership` | `ets/component/repeat.d.ts`、`common.d.ts` | 列表与 `@Reusable` 复用池（9） |
| `appMemoryOptimizer.evictFilePages/evictModuleFilePages` | `ets/api/@ohos.app.ability.appMemoryOptimizer.d.ts` | 仅能回收 `.so/.hap/.hsp` 的文件页缓存，**不能**回收导出数据（3） |
| `window.getMainWindowSnapshot`（since 21，需 `CUSTOM_SCREEN_CAPTURE` 系统权限）、`SplitRatioPreference`（26.0.0）、`WindowFocusState`/`FocusChangeReason`（26.0.1）、`getGlobalWindowMode`（26.0.0） | `ets/api/@ohos.window.d.ts` | 2in1 分屏与焦点（9）；快照仅系统应用可用，实机证据仍靠人工截图 |
| `List` 空列表行为变更：从有子组件变空时 `onScrollIndex` 的 `start/end` 报 `-1` | `ets/component/list.d.ts` | 首页/搜索空态逻辑（9） |
| `@ohos.UiTest` 的笔/键/速度参数 | `ets/api/@ohos.UiTest.d.ts` | 设备自动化输入（8） |

**API 26 使用规则（写进每条提示词）**

1. 用某个 API 26 接口前，先在 `ets/api` 或 `ets/component` 的 `.d.ts` 里确认 `@since 26.0.0`，并在回复里写出**文件与行号**；不要凭记忆写接口名。
2. 能用系统能力就不要自造：授权结果用 `VpnObserver`，列表内存用 `LazyForEachOptions`/`ReusableOptions`，证书诊断对照 `ValidationContext`，窗口证据用 `getMainWindowSnapshot`。
3. 不要把 native 数据面改成 ArkTS：代理转发仍是 C++/OpenSSL，系统 HTTP 的 API 26 接口**不改变** `ExecuteHttp` 的行为；两者只能对照，不能互相冒充。
4. 每个 API 26 调用都要有 `BusinessError` 失败分支（例如 `16000163/16000164`、`2203001/2203002`、`1300016`），不能只写 happy path。
5. 2in1/tablet 才用 `SplitRatioPreference`/`WindowFocusState`；手机布局不要跟着改。
6. 不新增 API 26 专属权限；现有 `module.json5` 只有 `KEEP_BACKGROUND_RUNNING`、`INTERNET` 与 `vpn` 扩展，若确需新权限必须单独说明并等批准。

## 投喂前必读（所有提示词通用）

- **投喂方式**：只复制对应条目的 ```text 代码块；本文件的公共章节是给人看的，不要整份粘贴，避免上下文被稀释。
- 通用必读只有 `AGENTS.md` 与 `review.md`；其余文档按每条提示词里点名的读，不要一次全量读（"已知事实"已摘录关键结论，读文档是为了核对而不是重新调研）。
- **API 26 前提**：先读上一节"API 26 基线"。工程已是 API 26 独占（产物 `minAPIVersion=26`），不要再写兼容 API 18 的分支，也不要把 `build-profile.example.json5` 的 `5.1.0(18)` 当实际值。用到 `@since 26.0.0` 的接口必须给出 `.d.ts` 文件与行号，并处理 `BusinessError`。
- **ArkTS 约定**：新增/修改的 ArkTS 代码统一用 `@kit.*` 导入（现有 `@ohos.file.fs`/`@ohos.buffer` 等旧路径不要求为风格单独重构）；页面仍走 `NativeNavigation`/`NativeUiStore`，不引入 `router`；用户可见文案进 `resources/{base,en_US,zh_CN}`，不要硬编码中文/英文。
- 禁止重新引入 Flutter/Dart 或其工具链；`third_party/brotli`、`third_party/zstd`、`third_party/quickjs-c-bridge` 必须保留。
- 不得改动契约基线来"消红灯"：23 个原生方法、42 个功能、13 个操作、43 个 MCP 工具、`contracts/baseline/storage.json` 的 22 条路径、`flutter.` 前缀的数据兼容编码，全部保持不变。
- 不得读取、打印或提交 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；不得改写 git 历史，除非该条明确获批。
- **工作区现状**：第二轮成果大量未提交（`git status` 有 40+ 个修改文件），`master` 领先 `origin/master` 3 个提交。未获明确授权不得 `git commit` / `git push`；提示词里的"落地"指改工作区并跑门禁，不是提交。
- 每条改动后执行完整门禁（`-HostOnly` 不算验收）：

  ```powershell
  $env:PATH = 'C:\msys64\ucrt64\bin;' + $env:PATH
  powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"
  ```

  本机没有 `pwsh` 时用上面的等价命令；有 `pwsh` 时按 `AGENTS.md` 的命令。
- **当前基线（2026-12-11 08:23，日志 `build/ci-r2-p6b.log`，退出码 0）**：CTest 64/64、Node 159/159、兼容样例 26/26、Debug/Release 包检查各 8/8；审计 `blocking=0`、`contract_mismatch=0`、`integration_errors=0`、`unmapped=0`、`unimplemented=0`、`capability_gap=0`、`port_pending=0`、`abi_stub=0`、`unverified=11`；`stable_error=53`、`runtime_error=46`。
  - 注：第二轮文件里写的 CTest 63 / Node 156 是**该轮起点**；当前是 64 / 159。不要再用 63/156 当基线，也不要把数字写回旧值。
- **已落地、不要回退**：
  - 出站：`tools::OutboundScope`（`kPublicOnly` / `kLocalNetwork`）、`ClassifyOutboundAddress` 只接受数字地址、IPv4/IPv6 完整分类（含 IPv4-mapped/compatible、6to4、Teredo）、云元数据双栈拒绝、总时长按墙钟预算、`max_body_bytes` 只能调低（默认 64 MiB）、3xx 不跟随、活动读取可取消、C++ 异常不穿 QuickJS C 边界。
  - 依赖：`tool/deps_inventory.py --check` 已入门禁；`docs/native-dependencies.md` 记录版本/许可证/校验和。
  - 性能：`tool/bench_native.py`（median/P95、`--write-baseline`、`--check`）、`tool/perf_baseline.json`（format 3，p2/p3 两套）、`-Perf` 非阻断、`-PerfCheck` 阻断且**当前未启用**；`wildcard200k` 约 1743 → 102 ms。
  - 解析：HTTP/1.1 头名 token/控制字符、`head_too_large`、`invalid_content_length` / `conflicting_content_length`、ERANGE；HTTP/2 帧长度/流 ID、HPACK 索引/Huffman/CONTINUATION/动态表上限；逐项变异记录在 `docs/ohos-parser-hardening.md`。
  - 上游 h2：SSE 逐 DATA 转发、`101` 返回 `upstream_h2_upgrade_not_supported`、串行连接复用池（`UpstreamH2Pool`，`kMaxIdle=60s`、`kMaxPerOrigin=4`、`DrainIdle` 判活、失效连接仅对幂等方法重试一次）。
  - 发布：`dist/unsigned/*.hap` 仍被跟踪（5 个文件），用户 2026-12-11 明确选择"暂保持现状（C）"。
- 组件测试通过或 HAP 构建成功不等于生产集成或设备验收；缺失能力保留为 `blocking` 或 `unverified`，不许删用例、放宽断言、改计数。
- 每条回复统一按 **"已完成 / 未完成 / 已知边界 / 需要你决策"** 四段写，附新增用例名与一次变异验证。

## 执行协议（所有提示词通用）

每条都按同一节奏执行，避免"读一堆文档、改一大片、最后说不清"：

0. **事实校验（不动手先做）**：用 `grep`/`Read` 核对本条"已知事实"点名的文件、常量与行为。任一条不符（例如 `kMaxPerOrigin` 已改、trailers 已实现、测试计数已变），先停下，写"前提不符：<事实> → 实际 <值>"，等确认再继续。不要按过期前提施工。
1. **计划（5-8 行）**：列出要改的文件、要加的用例名、回退方式。第 5/6 条必须先给方案等批准；第 1 条先给计划再实施；其余可直接做，但回复里保留计划。
2. **小步实施**：一条提示词只动"文件所有权"表里声明的文件；跨 3 个以上目录时先拆步，每步可单独回退。
3. **快速验证**：先跑本条末尾的 CTest/Node 过滤，再跑完整门禁。快速验证失败时不要继续加功能。
4. **完整门禁**：退出码 0；计数与审计按"验收"逐项核对。
5. **证据块**：回复末尾固定给出：

   ```text
   命令：<快速验证 + 完整门禁>
   退出码：<0>
   CTest：64 → <新值>（+N）
   Node：159 → <新值>（+N）
   审计：blocking=<0> / contract_mismatch=<0> / unverified=11
   变异：<改动> → <用例> 失败 → 已恢复
   日志：build/<name>.log
   ```

   `review.md` 只追加不改旧结论：写日期、命令、退出码、日志路径、仍未验证项；不要修改此前日期的判定。
   证据落点统一：门禁日志 `build/ci-<round>-<item>.log`，设备报告 `build/device-test/`，性能报告 `build/perf/`。

6. **停止条件**（任一命中就停，不要硬推）：需要联网下载或安装系统包、需要设备或 runner、需要改契约/签名/发布 workflow、需要删除或放宽既有用例、需要改协议语义、发现前提与代码不符。
7. **回退**：两次尝试仍无法定位失败，恢复到本条开始前的状态，报告失败点与已排除项，不留下半成品。
8. **计数规则**：不得删用例；必须重命名/合并时，在回复里列"旧名 → 新名 + 理由"，并保证总数不降。

## 文件所有权与冲突

同一轮里多条提示词可能碰同一文件，按下面边界走；不在表里的文件不要顺手改。

| 提示词 | 主要改动 | 不要动 | 冲突处理 |
| --- | --- | --- | --- |
| 1 | `tools/http_client.{h,cpp}`、`mcp/rules.cpp`、`runtime/native_backend.cpp`（`SetFetch`）、`docs/ohos-outbound-egress-policy.md` | `runtime/protocol.cpp`、拦截器链 | 与 6 无直接文件冲突；6 不得改 `tools/http_client.*` |
| 2 | `tool/deps_inventory.py`、`tool/build_openssl_ohos.ps1`、新增 `tool/artifact_hashes.py`、`docs/native-dependencies.md` | `native-backend/CMakeLists.txt` 的源文件列表 | 无 |
| 3 | `native-backend/tests/test_perf*.cpp`、`tool/bench_native.py`、`tool/perf_baseline.json`、`query/capture_index.cpp`（仅测得瓶颈后）、`docs/ohos-performance-baseline.md` | `protocol.cpp`、拦截器、导出字段 | 与 9 都涉及列表内存：3 只测后端，9 只改 UI |
| 4 | `http1/parser.cpp`、`http2/{frame,hpack}.cpp`、`native-backend/tests/test_http1.cpp`、`test_http2.cpp`、`docs/ohos-parser-hardening.md` | 默认构建选项、HAP 编译单元 | 与 6 共用 `test_http2.cpp`，先 4 后 6 |
| 5 | `docs/github-unsigned-release.md`、临时克隆脚本 | `dist/**`、`publish-unsigned.yml`（未批准时） | 与 7 的边界：5 只读 workflow，不写 |
| 6 | `runtime/protocol.{h,cpp}`、`capture_session.*`、`export/exporter.cpp`、`tests/test_production_protocol.cpp`、`docs/ohos-upstream-h2.md` | `tools/http_client.*` | 与 4 共用 `test_http2.cpp` |
| 7 | `.github/workflows/native-gate.yml`、`docs/ohos-ci-gate.md`、`test/test_native_only.py` | `publish-unsigned.yml` | 与 5 的边界同上 |
| 8 | `tool/device_acceptance.py`、`docs/ohos-device-acceptance-matrix.md`、`test/ohos_device_acceptance_test.cjs` | `tool/audit_coverage.py` 与 `unverified` 计数 | 与 9 都需设备，先 8 后 9 |
| 9 | `ohos/entry/src/main/ets/nativeui/**`、`platform/OhosDocuments.ets`、`docs/ohos-native-form-coverage.md`、`test/ohos_native_ui_labels_test.cjs` | 后端 C++、契约 | 与 8 共用设备时间 |

## 九项状态总览

| # | 主题 | 可执行性 | 当前状态 | 本轮要做的事 | API 26 落点 |
| --- | --- | --- | --- | --- | --- |
| 1 | fetch / remote_url 出站安全 | 本地 | 地址分类、超时、正文上限、取消已落地；重定向不跟随、WebSocket 有解析窗口、TLS 失败未分类、`remote_url` 只校验不拉取 | 四条边收口 + 用例 | `ValidationContext` 对照证书诊断；`setAppHttpProxy`/`Socks5Proxy`；`enablePartialChain` 默认值 |
| 2 | 依赖与可复现构建 | 本地 | 清单与 `--check` 已入库；首次构建仍需联网取 OpenSSL，SDK 无版本断言，无产物哈希清单 | 离线缓存、SDK 断言、产物哈希 | 读 `oh-uni-package.json` 断言 26；产物记录 `minAPIVersion`/`compileSdkVersion` |
| 3 | 性能缺口 | 本地 | 主机基线已建；RSS、大正文、>2000 历史、zip 导出、真实压缩、h2 SSE 长连接未测 | 补测 + 有证据的优化 + `-PerfCheck` 决策 | `onMemoryLevel` + `LazyForEachOptions`；`appMemoryOptimizer` 仅限 `.so/.hap/.hsp` |
| 4 | 解析畸形输入与 sanitizer | 本地（装工具链） | HTTP/1.1 + h2 帧 + HPACK 语料已补；TLS record/IPv6 扩展头未覆盖；ASan/UBSan 不可运行 | 补语料 + 装 compiler-rt/MSVC 或给可复现步骤 | 无 ArkTS 接口；保持 NAPI 注册表与 API 26 头一致 |
| 5 | 发布链路瘦身 | **需批准** | 方案 A/B/C 已写，用户选 C；`git-lfs` 未安装 | 量化影响 + 可回滚执行单，等批准 | 产物清单记录 `compileSdkVersion`/`releaseType=Beta1` |
| 6 | h2c CONNECT 逐流 / h2 完整性 | **需批准**（CONNECT）/ 本地（其余） | CONNECT 仍字节隧道并标注；串行复用已做；trailers 未处理；GOAWAY/SSE 边界未穷举 | trailers/GOAWAY/SSE 用例 + CONNECT 方案 | `createVpnObserver` 区分授权拒绝；`protectProcessNet` 防自环 |
| 7 | 自托管 runner | **需外部 runner** | workflow 静态检查 7/7；无 `.runner`、无 `Native gate` 运行记录 | 落地单 + 成功/失败语义验证 | 预检断言 runner SDK 为 26.0.1.120 |
| 8 | 11 项设备验收 | **需授权设备** | `hdc list targets` 为空；dry-run 11/11 blocked | 执行单 + 证据格式 | `VpnObserver`（5.1）、`getSystemNetPortStates`/`queryTraceRoute`（5.2/5.6）、`UiTest`（5.4/5.7） |
| 9 | 实机显示/长列表/键盘/保存面板 | **需设备** | 字体缩放、暗色、长列表未实机验证；保存面板取消仅本地修复 | 验收矩阵 + 截图证据 | `LazyForEachOptions`/`RepeatMemOptStrategy`/`ReusableOptions`；`List` 空态 `-1`；`fontSizeScale`；2in1 用 `SplitRatioPreference` |

---

### 提示词 1：出站安全的四条边收口（重定向 / WebSocket / TLS / remote_url）

```text
你在维护 Aquascope 鸿蒙原生工程的出站访问层。任务：把 fetch 与 remote_url 剩下的四条边收口，让"能拦"变成"拦得住且说得清"。先读 docs/ohos-outbound-egress-policy.md，再动手。

已知事实：
- `native-backend/src/tools/http_client.h`：`OutboundScope` 分 `kPublicOnly` / `kLocalNetwork`；`HttpSpec` 有 `timeout_ms`（整次交换墙钟预算）、`max_body_bytes`（默认 64 MiB，只能调低）、`cancelled` 谓词；`ClassifyOutboundAddress` 只接受数字地址，非数字返回 `unclassified_address`。
- `native-backend/src/tools/http_client.cpp` 已做：SNI + `SSL_set1_host` / `X509_VERIFY_PARAM_set1_ip_asc`；3xx **不跟随** `Location`；总时长按剩余预算刷新 `SO_RCVTIMEO`；读取等待按最多 100 ms 切片观察取消。
- 脚本 `fetch`（`runtime/native_backend.cpp` `SetFetch`）用 `kPublicOnly` + 8 MiB + 1500 ms，并受脚本剩余 deadline 约束；`ExecuteWebSocket` 先 `getaddrinfo` 判定、再交给 `net::Stream::Connect` **重新解析**，两步之间有窗口；DNS 与阻塞 `connect` 不能即时中断。
- `remote_url`（`mcp/rules.cpp`）只做字段校验（拒 userinfo、拒非 http(s)），**不拉取、不缓存、不执行**；文档已声明这一点。
- 不要改变：用户手输请求、重放、远程设备、上报 webhook 仍可用 `kLocalNetwork`；`send_request` 对 loopback 返回 `blocked_address`；`replay_flow` 仍可访问本地源站。

请完成：
1. 重定向：为 `kLocalNetwork` 的调用方实现有界跟随（最多 N 跳、每跳重新解析并重新分类、https→http 降级拒绝、跨源剥离 `Authorization`/`Cookie`/`Proxy-Authorization`、总预算不重置）；`kPublicOnly`（脚本 fetch、MCP 不可信输入）默认仍不跟随，若跟随必须每跳重新过分类器。给出跳数与总预算常量，并写进文档。
2. WebSocket：消除"检查 A、连接 B"的窗口——解析一次、对数字地址分类、连接到该地址，同时保留 SNI/Host 头；做不到就明确记录窗口与唯一调用方风险，不要假装已消除。补一条"域名解析到私网必须拒绝"的用例。
3. TLS 失败分类：把证书链失败、过期、主机名不匹配、CA 目录缺文件、客户端证书被拒分别映射成稳定错误码，确保不静默成功、不降级明文、不吞成 timeout；给出错误码表与用户可见文案位置（三语资源）。
4. `remote_url`：二选一并说明理由——(a) 实现受控拉取：仅 https、`kPublicOnly`、8 MiB、总时长、校验和/内容哈希入库、失败不覆盖旧规则；(b) 保持不拉取，但在 UI 与文档里明确"仅保存地址，不下载"，并去掉任何暗示已同步的文案。不得引入自动执行远程脚本。
5. 测试：每条边至少一个正例 + 一个反例；反例要断言错误码且断言"未发起连接"（可用本地监听端口计数或注入连接工厂）。做一次变异验证（例如把每跳分类改成只查首跳），必须让新用例失败。

**API 26 落点**：
- 系统 HTTP 栈在 API 26 新增 `RemoteValidation` 的 `ValidationCallback` 与 `ValidationContext{pemCerts,x509Certs,host,ip}`（`ets/api/@ohos.net.http.d.ts` L567 起），可作为"证书失败要暴露哪层信息"的对照；但 native `ExecuteHttp` 走 OpenSSL，**不要**把 native 改成系统 HTTP，也不要把两者说成同一实现。
- API 26 的 `enablePartialChain` 在 TLS 下默认 `true`（链到受信中间 CA 即通过）；若未来 `remote_url` 走系统 HTTP，必须显式评估这个默认值，不能默认接受。
- `setAppHttpProxy` / `Socks5Proxy` / `Socks5DnsStrategy`（API 26）是应用级代理配置；若 `remote_url` 要跟随系统代理，用它，不要在 native 里另造一套。`reuseConnections` / `inactivityMs`（默认 118 s）只影响系统 HTTP，`HttpSpec.timeout_ms` 语义不变。

约束：不得关闭 TLS 校验；不得为通过用例放宽 `kPublicOnly`；不得把 `confirm:true` 描述成真人审批；不得新增无上限缓冲；不改拦截器优先级与通配符语义。
验收：完整门禁退出码 0；CTest/Node 计数只增不减；`integration_errors=0`、`blocking=0`；更新 `docs/ohos-outbound-egress-policy.md` 的"仍然防不住的边界"。
快速验证：`ctest --test-dir build/native-host -R "ADV.http|MCP.tools|SCRIPT.core|TLS.mitm" --output-on-failure`，再跑完整门禁。
停止条件：若实现重定向需要放宽 `kPublicOnly`、或让脚本 fetch 跟随跨源跳转，先停下说明；若 `ClassifyOutboundAddress` 的分类表与文档不一致，先报告。
回复：按"已完成 / 未完成 / 已知边界 / 需要你决策"四段，附错误码表、新增用例名、变异结果。
```

---

### 提示词 2：依赖可复现的最后一公里（离线构建 / SDK 断言 / 产物哈希）

```text
你在维护 Aquascope 鸿蒙原生工程的依赖与构建可复现性。任务：把"有清单"推进到"断网可构建、版本可断言、产物可追溯"，但不要声称字节级可复现。

已知事实（见 docs/native-dependencies.md）：
- vendored：brotli v1.1.0（MIT，源码包 SHA-256 记于 third_party/brotli/AQUASCOPE-SOURCE.md）、zstd、quickjs-c-bridge 修订 `7204d9bf1afbe0550d51d7decdcce398b2c22e1a`（含 QuickJS 2021-03-27，MIT 版权头，上游无顶层 LICENSE 文件）。
- 构建时获取：OpenSSL 3.0.15 由 `tool/build_openssl_ohos.ps1` 从 codeload 下载，归档 SHA-256 `9f823ef7168cd78315fe61f2147b6d65bb344a32755f4fe76b3002af91a1bb0b` 硬编码校验。
- 缺口：首次 OHOS 构建仍需联网；SDK `26.0.1.120` 由外部安装、无版本断言；宿主 zlib/brotli/OpenSSL 随 MSYS2 漂移（宿主 brotli 1.2.1 vs vendored 1.1.0）；`libaquascope_core.so` 等产物无哈希清单，构建时间戳/SDK/链接顺序都会影响字节。
- `tool/deps_inventory.py --check` 已在 `tool/ci_native.ps1` 里，改动后必须仍然通过。

请完成：
1. 离线构建：增加一个不进入版本库的依赖缓存目录（例如 `build/deps-cache/`，写进 .gitignore），让 `build_openssl_ohos.ps1` 优先用缓存归档并校验 SHA-256；缺失时给出"需要哪条命令/哪个文件"的明确错误，而不是静默联网。用一个可复现的验证方式证明断网可配置（例如临时把下载域名指向不可达地址或设置无效代理），并记录日志路径。
2. SDK 断言：从 SDK 目录读取实际版本（不要读 `.sign/**`），与文档记录的 `26.0.1.120` 比较；不一致时默认失败并给出覆盖开关（如 `-AllowSdkMismatch`），在门禁日志里打印实际版本。
3. 产物哈希清单：新增 `tool/artifact_hashes.py`（或等价脚本），对 Debug/Release 的 `libaquascope_core.so`、`libaquascope_zstd.so`、`libc++_shared.so`、`libfastdev_quickjs_runtime.so` 与 HAP 记录 SHA-256 + 大小 + 构建配置 + SDK 版本 + 时间戳，输出 JSON 到 `build/`；**不要**把"哈希相同"写成"可复现"，只写"本次输入下的产物指纹"。
4. 许可证：为 quickjs-c-bridge 记录 QuickJS 的 MIT 版权头与上游缺失 LICENSE 的事实；不伪造许可证文本，不新增与上游冲突的声明。
5. 文档：更新 `docs/native-dependencies.md` 的缺口表与 `third_party/README.md`；如果新增脚本，把它接进门禁的**非阻断**信息输出（哈希清单允许随构建变化，不做基线比对，除非你给出稳定的比对口径）。

**API 26 落点**：
- SDK 断言直接读 `ets/oh-uni-package.json` 的 `apiVersion`/`platformVersion`/`version`/`releaseType`，不要解析目录名，也不要读 `ohos/build-profile.json5`。
- 产物指纹必须同时记录 `module.json` 的 `minAPIVersion`/`targetAPIVersion`/`compileSdkVersion`（当前 260001026 / 26.0.1.120），否则"同一份源码、不同 SDK"的包差异无法解释。
- API 26 仍是 Beta1：把 `releaseType=Beta1` 写进清单；正式版 SDK 到位后必须重新生成一次指纹，不要假设 Beta1 与正式版字节一致。

约束：不得提交第三方二进制或大归档；不得升级/降级 vendored 版本；不得让离线缓存成为 HAP 构建的隐式必需项而破坏现有 CI；不改契约。
验收：完整门禁退出码 0；`deps_inventory.py --check` 通过；给出一份离线构建日志与一份产物哈希 JSON 的实际路径。
快速验证：`python tool/deps_inventory.py --check`；`ctest --test-dir build/native-host -R "NATIVE.dependencies|CONTRACT.native|STORAGE.contract|FIXTURE.compat" --output-on-failure`。
停止条件：离线缓存需要把归档提交进仓库、或需要改 HAP 构建默认路径时，先停；SDK 实际版本与 `26.0.1.120` 不符时先报告，不要改断言迁就。
回复：按四段写，附新增/修改文件、离线验证命令与结果、仍不可复现的因素。
```

---

### 提示词 3：性能缺口的实测与有证据的优化

```text
你在维护 Aquascope 原生工程的性能。任务：把当前"只有主机吞吐基线"补成"内存、大正文、历史规模、导出、压缩、SSE 都有数字"，并据此决定是否启用 `-PerfCheck`。先读 docs/ohos-performance-baseline.md 与 tool/bench_native.py。

已知事实：
- `tool/perf_baseline.json` 为 format 3，含 p2（`add1000`、`connect200`、`append1MiB`、`wildcard200k`、`regex20k`、`encodeDecode2000`）与 p3（端到端转发、h2c 100 流、gzip/br/zstd、历史 commit/load、HAR 导出、组合规则）两套；`wildcard200k` 中位约 102 ms。
- `-Perf` 非阻断、`-PerfCheck` 阻断且当前未启用；`--check` 的判定是"超过基线 2 倍且绝对差 > 5 ms"（按单位有绝对地板）。
- 已知缺口（文档第 68-76 行）：设备侧转发/VPN 开销与内存峰值；≥1 MiB 正文的 RSS/峰值（P3 只用 1 KiB，上游整段缓冲问题仍在）；`query/capture_index.cpp` 分页与历史加载仍是线性切片，更大历史未测；zip 导出未测；真实压缩流量与 h2 SSE 长连接未测。
- 4 处已标记隐患未做未经验证的优化；不得为"看起来更快"改协议语义。

请完成：
1. 内存：为 1 KiB / 1 MiB / 8 MiB / 64 MiB 响应测**峰值工作集**（Windows 可用 `GetProcessMemoryInfo` 的 `PeakWorkingSetSize`），分别记录"整段缓冲"与"流式转发"路径；指出上游 h2 与抓包 `capture_.bytes` 各自在何处持有全量正文。若某条路径必然整段缓冲，写出上限与拒绝策略，不要只报数字。
2. 历史规模：构造 2k / 20k / 100k 条记录，测 commit、冷启动 load、首页查询、翻页到末页、搜索；确认线性切片在哪个数量级开始不可接受，给出可回退的索引/分页改进方案与对比数据。改动前先跑基线。
3. 导出：HAR 与 zip 在 1k / 10k 条记录下的耗时与峰值内存；zip 是否流式写盘、是否在内存里拼全量。
4. 压缩：用接近真实的 1 MiB / 8 MiB 文本与二进制各测 gzip/br/zstd 吞吐；补解压炸弹防护（解压后上限、比例上限），并断言超限返回稳定错误而不是 OOM。
5. SSE：h2 SSE 长连接（60 s 空闲边界前后）测内存与帧转发延迟；确认无逐事件无上限累积。
6. `-PerfCheck` 决策：用同一主机至少 5 次重复的 P95 波动数据，判断哪些指标稳定到可以阻断；给出建议阈值、白名单子集与共享 CI 主机误报风险。若建议启用，只对"波动小且绝对差有业务意义"的子集阻断，并在 `tool/ci_native.ps1` 里默认仍不开启，等用户批准。

**API 26 落点**：
- `appMemoryOptimizer.evictFilePages/evictModuleFilePages`（API 26）**只接受 `.so/.hap/.hsp`**，用于回收自身模块的文件页缓存，不能回收导出文件；只有实测证明 native 库页缓存是主要占用时才用，且必须处理 `16000163/16000164`。
- UIAbility 的 `onMemoryLevel`（`@ohos.app.ability.Ability.d.ts`）已有 `MEMORY_LEVEL_LOW/CRITICAL` 回调，把它与 `LazyForEachMemOptStrategy` 的释放行为对齐记录，不要另造内存监听。
- 长列表/复用池的内存 A/B 用 `LazyForEachOptions{customComponentFreezeMode, releaseStrategy}` 与 `@Reusable({memoryOptimizationStrategy})`（均 API 26）两组配置，给出对比数字，不要只报"感觉更省"。
- 设备 RSS 用设备侧内存接口（`hidumper`/`hiprofiler`，以设备实际帮助为准），不要用主机 `GetProcessMemoryInfo` 冒充设备数据。

约束：不得改协议语义、抓包字段、拦截器顺序、合成响应；不得引入无上限缓冲；不得用单次采样改写基线；设备项标注"未测"，不要用主机数字代替。
验收：完整门禁退出码 0；`-Perf` 能产出新报告；`tool/perf_baseline.json` 仅在多次采样后更新并说明原因。
快速验证：`ctest --test-dir build/native-host -R "PERF.p2|PERF.p3|QUERY.index|EXPORT.service" --output-on-failure`；再跑 `tool/bench_native.py --suite all`。
停止条件：优化需要改协议语义、抓包字段或引入无上限缓冲时，停；设备数据缺失时只报主机结论，不写"设备已优化"。
回复：按四段写，附指标表（含单位与采样次数）、新增用例/基准名、`-PerfCheck` 结论与依据、仍未覆盖项。
```

---

### 提示词 4：解析器畸形语料补全与 sanitizer 真正可运行

```text
你在维护 Aquascope 原生工程的解析健壮性。任务：补上 TLS record 与 IPv6 扩展头的畸形覆盖，并让 ASan/UBSan 从"文档写着不可用"变成"要么跑起来，要么给出可复现的安装路径"。先读 docs/ohos-parser-hardening.md。

已知事实（2026-12-11 实测，不要重复推翻，除非你重新验证）：
- 已覆盖：HTTP/1.1 请求/响应版本、完整头名 token、头值控制字符、`head_too_large`、`invalid_content_length` / `conflicting_content_length`、Content-Length/chunk 的 ERANGE；HTTP/2 帧长度/流 ID、PING/GOAWAY/WINDOW_UPDATE/RST_STREAM 长度、HPACK 索引/Huffman/CONTINUATION/动态表上限。逐项变异为 KILLED，仅"头名第一段空格检查"单项变异存活（后续 token 循环仍拒绝）。
- 未覆盖：TLS record 层与 ClientHello、IPv6 扩展头链、QUIC、真实网络随机变异。
- sanitizer：GCC 16.2.0；`C:\msys64` 下 `*asan*`/`*ubsan*` 为 0；clang 23 的 `lib\clang\23\lib\windows` 只有 builtins/fuzzer/fuzzer_interceptors/fuzzer_no_main/profile/profile_rocm；**`mingw-w64-ucrt-x86_64-compiler-rt 23.1.4-1` 已安装**，但该包不提供 mingw 目标的 ASan/UBSan 运行库；`clang++ -fsanitize=fuzzer` 对 `x86_64-w64-windows-gnu` 报 unsupported；PATH 无 `cl.exe`。`AQUASCOPE_SANITIZE=ON` 会 FATAL_ERROR（这是正确行为，不要改成静默跳过）。
- `native-backend/src/runtime/protocol.cpp` 的 `Tunnel` 与数据面读路径是主要信任边界；IPv4 分片当前**丢弃、不重组**。

请完成：
1. TLS record / ClientHello：先确认代码是否真的解析（SNI/ALPN 来自 OpenSSL 还是自写）。若有自写解析，补畸形语料：截断 record、超长 record、非法 version、length 与实际不符、ALPN 列表异常、SNI 为空/超长；解析失败必须拒绝连接，不得继续握手。若完全交给 OpenSSL，明确写出"无自写解析、无对应语料"，不要伪造覆盖。
2. IPv6 扩展头：为数据面补确定性用例（Hop-by-Hop、Routing、Fragment、AH、ESP、No-next-header、超长链、截断链），断言"丢弃 + 稳定计数/错误码"，不得崩溃、不得静默当成功。不要实现分片重组，除非同时给出并发上下文上限、每包分片上限与 DoS 分析。
3. sanitizer：先确认 MSYS2 路线是否真的可行——`compiler-rt 23.1.4-1` 已装但仍无 asan/ubsan，说明该发行版不提供 mingw 目标的 ASan，**不要再重复"装 compiler-rt"**。可行路径只有三条，任选其一并写清包名/版本/命令：(a) 装带 C++ AddressSanitizer 的 MSVC（`cl.exe` + `/fsanitize=address`）；(b) 用 WSL2/Linux 的 clang 跑同一套宿主 CTest；(c) 明确记录不可用。装好后在独立目录 `build/native-sanitize`（不得用于 HAP 交叉编译）跑完整 CTest，逐条修掉或记录为已知问题；不要用 `detect_leaks=0` 关问题。若本机策略不允许安装，给出另一台机器可复现的确切步骤，并明确"本轮仍未验证"。
4. 模糊测试：仅当工具链真的支持时，为 HTTP/1.1 头、`DecodeChunked`、HPACK、HTTP/2 帧各建 harness，固定 `-runs`/`-max_total_time`，记录崩溃与耗时；模糊测试**不得**进入门禁，语料不得提交大文件。
5. 文档：更新 `docs/ohos-parser-hardening.md` 的覆盖表与"不可用"表，写清检查项、命令、输出；不得把"CTest 畸形语料通过"表述成"已完成模糊测试/sanitizer 验证"。

**API 26 落点**：
- 本条是纯 native/NAPI，不引入 ArkTS 依赖；只需保证 `ohos/entry/src/main/cpp/napi_init.cpp` 的注册表与 API 26 SDK 头一致，SDK 升级后不出现 NAPI 签名漂移。
- sanitizer/fuzz 产物只放 `build/`，不得进入 HAP 编译单元，也不得改动 `ohos/entry/src/main/cpp/CMakeLists.txt` 的默认构建路径。

约束：不得默认打开 sanitizer；不得提交第三方二进制；不改契约；不得删除既有畸形用例。
验收：完整门禁退出码 0（sanitizer 目录不进门禁阻断路径）；审计计数不变。
快速验证：`ctest --test-dir build/native-host -R "HTTP1.parser|HTTP2.core|TLS.mitm|UPSTREAM.core" --output-on-failure`。
停止条件：安装 sanitizer 运行库需要管理员权限/联网且当前不允许时，给步骤并标"未验证"；TLS record 若完全由 OpenSSL 解析，不要伪造自写语料。
回复：按四段写，附信任点清单、新增用例名、sanitizer 实际命令与输出摘要（或不可用的确切原因）。
```

---

### 提示词 5：发布链路瘦身（先方案后执行，需重新批准）

```text
你在维护 Aquascope 的发布链路。任务：把仓库里的未签名 HAP 瘦身方案从"三选一"推进到"可批准、可回滚、可验证的执行单"。**本项需要用户重新批准后才能执行迁移**；未获批时只允许产出方案与演练脚本，不允许改 workflow、不允许改历史、不允许取消跟踪。

已知事实：
- `git ls-files dist` 有 5 个文件：`dist/unsigned/Aquascope-1.0.0-unsigned.hap`（约 9.8 MB）、`.sha256`、`README.md`、`RELEASE_NOTES.md`、`manifest.json`。
- `docs/github-unsigned-release.md` 已写方案 A（Git LFS）、B（自托管 runner 现场构建）、C（保持现状）；2026-12-11 用户明确选 **C**。本机**未安装** `git-lfs`；`.gitattributes` 目前只做 binary 标记，无 LFS filter。
- 发布 workflow 是 `.github/workflows/publish-unsigned.yml`；本轮不得改它，除非获批。
- 不得读取/打印 `.sign/**`、`ohos/build-profile.json5`；不得改写 git 历史。

请完成：
1. 量化：统计仓库 `.git` 体积、`dist` 在历史中的累计增量、按 tag 增长的速率、浅克隆与完整克隆的差异；给出 LFS 配额/流量的估算口径（不要编造 GitHub 套餐数字，用"按当前体积 × 发版频率"表达）。
2. 执行单 A：逐条列出命令与影响面（`.gitattributes` 规则、`git lfs migrate` 范围、workflow `lfs: true`、未装 LFS 的克隆如何明确失败、校验仍针对真实 HAP）；在**临时克隆 + 临时标签**里演练，不碰当前工作区历史。
3. 执行单 B：证明"无签名构建不读取签名材料"——列出必须隔离的环境变量/文件、构建命令、产物比对（4 个 `.so` 与 HAP 结构）、失败回滚；说明 runner 离线会怎样阻塞发布。
4. 推荐：给出当前条件下的推荐（可以是"继续 C"），写清触发重新评估的条件（发版频率、克隆体积阈值、LFS 配额）。
5. 若未获批准：在 `docs/github-unsigned-release.md` 追加"本轮未执行"的证据（日期、命令、结论），并把待批准项写进 `review.md` 的"需要用户决策"。

**API 26 落点**：
- 产物清单要记录 `pack.info` 与 `module.json` 的 `minAPIVersion`/`targetAPIVersion`/`compileSdkVersion`；API 26 Beta1 升级后这些字段会变，瘦身方案必须能解释"包变了是因为 SDK 变了"。
- 本条不涉及 LFS 之外的新接口；不要把发布脚本改成依赖 `@ohos.*` 能力，发布链路仍以 hvigor + PowerShell 为准。

约束：不安装 LFS、不改 workflow、不取消跟踪、不改写历史，除非用户在本轮明确批准；任何演练都在临时目录/临时克隆，不污染工作区；不打印签名内容。
验收：文档与演练脚本可执行；若获批执行，必须给出临时标签的发布校验证据与回滚步骤；未获批则明确"仅方案"。
快速验证：无代码测试；在临时克隆里跑 `git count-objects -vH`、`git lfs env`（未安装应明确失败）、对 HAP 做 `sha256sum -c`。
停止条件：未获批准不得安装 LFS、改 workflow、取消跟踪；演练必须在临时克隆，不碰当前工作区与历史。
回复：按四段写，附量化表、A/B 命令清单、推荐与触发条件、当前批准状态。
```

---

### 提示词 6：h2 完整性（trailers / GOAWAY / SSE 边界）与 h2c CONNECT 方案

```text
你在维护 Aquascope 的上游 h2 与 h2c CONNECT 路径。任务：把 h2 响应侧的边界补完整；h2c CONNECT 逐流只做方案与默认关闭的开关位，**改字节隧道语义需要单独批准**。先读 docs/ohos-upstream-h2.md。

已知事实：
- `native-backend/src/runtime/protocol.cpp`：`UpstreamH2Pool` 按 `scheme://authority(|client-cert)` 分键，`kMaxIdle=60s`、`kMaxPerOrigin=4`（软上限，`Prune` 只淘汰失效/超时）、`DrainIdle` 零等待判活、失效连接仅对幂等方法重试一次；同一连接上**不做并发多路复用**。
- SSE：响应头先经 `onResponse`，再逐 DATA 以 HTTP/1.1 chunked 转发；每个 DATA 进 `capture_.bytes`，完整事件进 `capture_.frame`；60 秒无数据空闲超时；无事件重放/`Last-Event-ID`。
- `101` 返回 `upstream_h2_upgrade_not_supported`；WebSocket 只走 HTTP/1.1 上游 101。
- **trailers 目前没有实现**（源码中无 trailer 处理）；`GOAWAY` 只有 `upstream_h2_goaway` 错误码与循环条件，未见 last-stream-id 语义处理。
- `Tunnel()` 保持字节透传，记录 `tcp://host:port` / `tls://host:port`，协议标记 `TCP tunnel` / `TLS tunnel`，HAR 写 `_aquascopeOpaqueTunnel` 与 `_aquascopeTunnelProtocol`。

请完成：
1. trailers：确认上游 h2 响应 trailers 当前是否被丢弃。二选一并实现：(a) 转成 HTTP/1.1 chunked trailers 交给客户端，同时写入抓包元数据；(b) 明确丢弃但记录 `trailers_dropped` 计数/标记，并在 UI/导出可见。补用例：带 `grpc-status` 风格 trailer 的响应、trailer 与 DATA 交错、trailer 后 END_STREAM。
2. GOAWAY：补 last-stream-id 语义——大于该 ID 的流可安全重试，小于等于的流不得重放；验证在飞流完成、新请求改走新连接、GOAWAY 后池条目标记不可用。补 3 条用例并做变异（例如忽略 last-stream-id 时重试用例必须失败）。
3. SSE 边界：补 HEADERS 后无 DATA 直接 END_STREAM、零长度 DATA、RST_STREAM 中断、60 秒空闲边界前后、客户端提前断连；断言 chunked 正确终止、无无上限累积、错误码稳定。
4. h2c CONNECT 逐流：只写方案——状态机、前言/帧/HPACK 解析位置、双向流控、缓冲上限、与字节透传不变量的冲突、重放/导出/HAR 的一致性、故障面与性能代价；给出"默认关闭的开关位"设计（配置项 + 审计可见），并明确"未获批准不实现"。若判断不做，给出量化理由。
5. 不要碰同一连接并发多路复用（那是另一条独立任务）；不要声称已实现。

**API 26 落点**：
- `vpnExtension.createVpnObserver()` + `VpnObserver.onAuthorizationResult`（API 26，`@ohos.net.vpnExtension.d.ts` L133/L161）把"用户拒绝 VPN 授权"从 `2203001/2203002` 之类错误里分离出来；接到 `VpnTunnelAbility.onCreate` 或启动页，CONNECT 失败时 UI 才能说清是拒绝还是故障。
- `protect(socketFd)` 与 `protectProcessNet()`（since 22，26 可用）决定上游 h2/CONNECT 的 socket 会不会被自己的 VPN 再抓一遍；在 `UpstreamH2Pool` 建连处确认，避免自环。
- `getSystemNetPortStates()` / `queryTraceRoute()`（API 26）可用于隧道诊断页，但不要放进抓包热路径。

约束：默认保持字节隧道语义；不新增无上限缓冲；不改 HAR 既有字段；不改拦截器顺序；不删既有 h2/SSE 用例。
验收：完整门禁退出码 0；`blocking=0`、`contract_mismatch=0`；新增用例名与变异结果齐全。
快速验证：`ctest --test-dir build/native-host -R "PRODUCTION.protocol|HTTP2.core|STREAMS.core|UPSTREAM.core" --output-on-failure`。
停止条件：CONNECT 逐流若必须改字节隧道默认语义，停并出方案；trailers 若与现有导出字段冲突，先报告字段变更面。
回复：按四段写，附 trailers/GOAWAY/SSE 的现状判定、新增用例、CONNECT 方案结论与批准需求。
```

---

### 提示词 7：自托管 runner 首次落地与失败语义验证（需 runner）

```text
你在维护 Aquascope 的 CI 门禁落地。任务：把 `.github/workflows/native-gate.yml` 从"静态检查通过"推进到"真实成功 + 真实失败"两次运行都有证据。**本项需要一台已注册的自托管 Windows runner；没有 runner 时只允许产出落地单与预检脚本，不允许把状态写成已验证。**

已知事实：
- 工作流已改为 PowerShell 5.1、补了 ctest/Python 3.12 预检、修了 Node summary 正则；`actions/checkout` 用 `clean: false` 防止删掉 runner-local 的 `ohos/build-profile.json5`、`.sign/**`、`local.properties`；fork PR 被跳过；静态断言 7/7。
- 本机：有 SDK、Python 3.12、Node、MSYS2 的 perl/make/dash/cmake/ninja/ctest 与 `ohos/build-profile.json5`；但**没有** `.runner` 注册信息、没有 `Runner.Listener`/`Runner.Worker` 进程；GitHub Actions 只有两次 `Publish unsigned HAP` 成功记录，**没有** `Native gate` 运行。
- `master` 领先 `origin/master` 3 个提交，本轮改动未提交未推送，所以远端拿不到最新 workflow。
- 设备/VPN 验收不在本工作流内；`unverified` 不会因 CI 变绿而减少。

请完成：
1. 预检单：列出 runner 必须存在的项（`DEVECO_SDK_HOME` 变量、MSYS2 路径、Python 3.12、Node、`ohos/build-profile.json5`、磁盘余量、长路径支持），给出可粘贴的检查命令与期望输出；缺项必须让 job 立即非零退出。
2. 注册单：按 GitHub 自托管 runner 流程写清标签（`self-hosted,windows,x64,aquascope`）、运行账户、工作目录、只允许本仓库使用的限制、以及"不要把签名材料暴露给不可信 job"的隔离要求。
3. 成功运行：推送后手动 `workflow_dispatch`，核对预检、完整门禁、artifact `native-gate-evidence`（`gate.log`、`audit.log`、`hap-sha256.txt`）与 Step summary 三类结论；把 artifact 里的 `hap-sha256.txt` 与本地 Debug/Release 产物比对。
4. 失败语义：在同一仓库的非主分支/PR 上故意改坏一个断言，确认 job 非零退出、失败证据仍上传、Step summary 明确标红；随后回滚。不要用 fork PR 测试（会被跳过）。
5. 证据：把两次运行的 URL、日志摘要、artifact 哈希写进 `docs/ohos-ci-gate.md` 与 `review.md`；分支保护是否启用单独记录。没有 runner 时，输出"blocked: no runner"与已完成的预检结果，不要伪造运行。

**API 26 落点**：
- 预检必须断言 runner 的 `ets/oh-uni-package.json` 是 `apiVersion=26` 且 `version=26.0.1.120`；否则同一 workflow 可能在低版本 SDK 机器上静默产出不同的包。
- 把 `compileSdkVersion` 与 `releaseType=Beta1` 写进 artifact 与 Step summary；Beta1 与正式版产物不得混用。

约束：不得使用 `continue-on-error` 掩盖门禁失败（证据收集步骤除外）；不得把签名内容写进变量/日志；不得为通过而放宽断言；不得在未授权时推送。
验收：有 runner 时给出成功/失败两次运行证据；无 runner 时给出可执行落地单与明确的 blocked 结论。
快速验证：`python test/test_native_only.py`；workflow YAML 解析；无 runner 时到此为止。
停止条件：没有 `.runner`/`Native gate` 记录时，只产出落地单，不写"已验证"。
回复：按四段写，附预检输出、注册步骤、两次运行证据（或 blocked 原因）、仍需人工完成的项。
```

---

### 提示词 8：11 项设备验收执行（需授权设备）

```text
你在执行 Aquascope 的鸿蒙设备验收。任务：按 `tool/device_acceptance.py` 与 `docs/ohos-device-acceptance-matrix.md` 跑完 11 项，产出可复核的证据；**没有授权设备时只能输出 blocked，不得把主机测试或 HAP 构建当成通过。**

已知事实：
- 11 项：5.1 VPN/API 启停与快速重启、5.2 TUN 转发与字节一致性、5.3 CA 安装/信任/mTLS、5.4 拦截规则与合成响应、5.5 断点拦截与修改/放行/丢弃/取消、5.6 VPN 后台/系统取消与恢复、5.7 详情/分页/HEX/TEXT/流帧、5.10 HAR/zip/正文导出与系统保存面板、5.13 工具箱/脚本/二维码/分享、5.14 MCP/鉴权/确认/远程边界、5.16 旧偏好/历史升级与兼容迁移。
- 退出码：`0` 全部 pass；`2` 存在 `blocked`/`inconclusive` 或参数错误（证据不完整）；`1` 存在断言失败（产品失败）。
- 当前 `hdc list targets` 为空；dry-run 报告 `build/device-test/dryrun-round2.json` 为 11/11 blocked、targetCount=0；审计 `unverified=11` 未变。
- 报告只写入被忽略的 `build/device-test/`，键名与文本模式递归脱敏；不得把 token/证书/正文写进证据。

请完成：
1. 预检：设备型号/系统版本/API、`hdc list targets`、开发者模式与 USB 调试、CA 安装权限、VPN 授权弹窗、代理端口、MCP loopback 可达性；逐项记录实际输出。
2. 执行顺序（建议按依赖，仍以矩阵每项的前置条件为准）：5.1 启停 → 5.3 CA/mTLS → 5.2 TUN 转发 → 5.4 规则/合成响应 → 5.5 断点 → 5.6 后台/取消 → 5.7 详情 → 5.10 导出 → 5.13 工具 → 5.14 MCP → 5.16 迁移。某项前置不满足时记 blocked 并跳到下一项，不要为了凑顺序伪造前置。
3. 证据格式：统一 JSON + Markdown 摘要；每项写清前置、命令、期望、实际、判定（pass/fail/inconclusive）、证据路径与时间戳；截图/日志命名含 case id；敏感字段脱敏；`inconclusive` 必须写原因（用户手动干预、弹窗未完成、设备休眠、hdc 断连等），不能算通过。
4. 审计：**不得**手改 `tool/audit_coverage.py` 或 `unverified` 计数；只有证据被接受后才在 `review.md` 记录"该项已验收"，并保留审计原判定直到代码侧同步。
5. 失败处置：产品缺陷记为 fail 并附最小复现；环境问题记 inconclusive；不要用重跑掩盖不稳定。
6. 无设备时：输出 blocked 清单、已完成的预检、以及"需要用户提供什么"（设备型号、授权方式、是否允许安装 CA/启用 VPN）。

**API 26 落点**：
- 5.1 用 `createVpnObserver().onAuthorizationResult`（API 26）记录用户同意/拒绝，不要把"拒绝"记成"启动失败"。
- 5.2/5.6 用 `getSystemNetPortStates()` 与 `queryTraceRoute()`（API 26）辅助判断隧道是否真的接管流量；本工程 `minAPIVersion=26`，设备低于 26 直接记 blocked，不要降级跑。
- 5.4/5.7 的自动化输入优先用 `@ohos.UiTest` API 26 的笔/键/速度参数，不要用固定 sleep 猜状态。

约束：未获授权不得操作设备/VPN；不得在个人设备上安装 CA 或启用全局 VPN 而不说明影响；不得把 `blocked` 写成 pass；不得删除/放宽既有用例。
验收：报告 JSON + 摘要表；退出码符合语义；`review.md` 与矩阵文档同步，`unverified` 不虚降。
快速验证：`node --test test/ohos_device_acceptance_test.cjs`；`python tool/device_acceptance.py --dry-run`。
停止条件：`hdc list targets` 为空即停，输出 blocked；不得改 `unverified` 计数或删减 11 项。
回复：按四段写，附 11 项判定表、证据路径、失败/不确定项与需要用户决策的事项。
```

---

### 提示词 9：实机显示、长列表与键盘/保存面板验收（需设备）

```text
你在执行 Aquascope 鸿蒙原生 UI 的实机验收。任务：把"字体缩放、暗色、长列表、键盘避让、保存面板"从文档待办变成有截图证据的判定；**没有设备时只产出验收矩阵与脚本，不写通过。**

已知事实：
- `docs/ohos-native-ui-device-followup.md` 明确：未把全量 HTTPS/浏览器 TUN、长期后台稳定性、全部高级工具、**主题切换、字体放大**和剩余 11 项设备验收统一标记完成；保存面板取消已在本机修复（取消改为普通"已取消"提示），但实机复测未做。
- 已有实机覆盖（历史）：二维码表单与截图解码、未保存提示与取消保留输入、设置目录搜索、系统返回、受控 HTTP 抓包与响应正文、HAR 导出取消、JSON 对象/数组/单值及父节点导航、时间显示、四个主导航页面背景与高度、停止状态恢复。
- `docs/ohos-native-form-coverage.md` 记录 42 个功能均有承载界面；`test/ohos_native_ui_labels_test.cjs` 覆盖标签，但组件测试不等于实机布局。

请完成：
1. 矩阵：字号（系统默认 / 1.3 / 1.6 / 系统最大，不要假设最大是 2.0）× 亮/暗色 × 横竖屏/分屏 × 四个主导航页；每格检查截断、重叠、可点击区域、对比度、状态栏/安全区。
2. 长列表：至少 2000 条抓包记录下滚动、翻页、重复进出详情，记录掉帧/卡顿（主观 + `hidumper`/DevEco Profiler 的帧率数据，以设备实际工具为准）、分页错位、旧请求覆盖新详情、内存是否持续增长；记录设备型号与系统版本。
3. 键盘：表单页（设置、规则编辑、JSON 编辑、保存面板命名）键盘弹出时输入框是否被遮挡、是否可滚动到可见、收起后布局是否回弹；系统返回是否误关页面。
4. 保存面板：取消、覆盖确认、无权限、空间不足、文件名非法；每种情形断言提示文案与状态一致，不出现红色英文异常或"已保存但其实失败"。
5. 证据：每项截图/录屏 + 判定（pass/fail/inconclusive）+ 复现步骤；缺陷附最小复现与影响面。
6. 代码：只在有证据时修，修完跑 `test/ohos_native_ui_labels_test.cjs` 与完整门禁；不得为通过改标签测试的期望值。
7. 文档：更新 `docs/ohos-native-form-coverage.md`、`docs/ohos-native-ui-device-followup.md` 与 `review.md`；`unverified` 不因 UI 本地测试减少。

**API 26 落点**：
- 长列表：`LazyForEachOptions{customComponentFreezeMode, releaseStrategy}` 与 `RepeatMemOptStrategy`/`@Reusable({memoryOptimizationStrategy})` 都要在 2000+ 条下对比；节点释放/恢复会触发自定义组件生命周期，行内 `@State` 必须能从数据源恢复（`NativeTrafficRow` 的 `@ObjectLink` 已符合，新增行组件要同样处理）。
- `List` 在 API 26 的空列表行为变了：从有子组件变空时 `onScrollIndex` 的 `start/end` 报 `-1`（之前保留旧值）。检查首页、搜索、详情列表的空态与"滚动到底"逻辑。
- 字体：读 `Configuration.fontSizeScale`（since 12，26 仍用）；`fontSize(12)` 默认单位是 fp，容器高度不要写死 vp，否则 2.0 倍字号会截断。
- 2in1/tablet：`SplitRatioPreference`（26.0.0）、`WindowFocusState`/`FocusChangeReason`（26.0.1）决定分屏与焦点恢复；手机路径不要跟着改。
- 证据截图：`window.getMainWindowSnapshot` 需要 `ohos.permission.CUSTOM_SCREEN_CAPTURE`（系统级），普通应用不可用；实机验收用人工截图/录屏或 `hdc shell snapshot_display`，不要为了截图去申请系统权限。

约束：未获设备授权不操作设备；不把模拟器/预览器结果写成实机通过；不删减 11 项设备验收；不改契约。
验收：矩阵表 + 证据路径 + 缺陷清单；有缺陷则给出修复与回归结果；无设备则明确 blocked。
快速验证：`node --test test/ohos_native_ui_labels_test.cjs`；有设备时按矩阵截图并附路径。
停止条件：无设备只出矩阵与脚本；字体/暗色若需改主题系统，先给方案再改。
回复：按四段写，附矩阵结论、证据路径、缺陷与修复、仍需设备确认的项。
```

---

## 建议顺序

0. **先跑附录的 API 26 核查表**（约 5 分钟）：确认 SDK、产物 API 级别与已用到的 API 26 能力，避免后续把"适配"做成猜测。
1. **提示词 1**（出站四条边，安全价值最高，纯本地）
2. **提示词 3**（性能缺口，先测量后优化，纯本地）
3. **提示词 2**（离线构建与产物哈希，纯本地，改动面小）
4. **提示词 4**（解析语料 + sanitizer，需装工具链，可能耗时）
5. **提示词 6**（h2 边界本地部分先做，CONNECT 只出方案等批准）
6. **提示词 5 / 7 / 8 / 9**（发布瘦身、runner、设备、实机 UI：先确认批准与外部条件，条件不具备时只产出方案/脚本/证据模板）

每条完成后更新 `review.md` 的证据与残余风险；`unverified=11` 保持不变，直到真实设备证据出现。若某条判定为"不做"，必须留下量化理由与可见性补救，而不是静默跳过。

## 附：API 26 适配核查表

投喂前先跑这三条命令，把输出贴进回复或 `review.md`：

```bash
# 1. SDK 实际版本（apiVersion / platformVersion / releaseType）
cat "D:/Appdata/DevEco Studio/sdk/default/openharmony/ets/oh-uni-package.json"

# 2. 产物 API 级别（不要读 ohos/build-profile.json5）
python -c "import json;d=json.load(open('ohos/entry/build/default/intermediates/merge_profile/default/module.json',encoding='utf-8'));a=d['app'];print(a['minAPIVersion'],a['targetAPIVersion'],a['compileSdkVersion'],a['apiReleaseType'])"

# 3. 已用到的 API 26 能力（有输出说明已接入，空输出说明还没用）
grep -rn "LazyForEachMemOptStrategy\|RepeatMemOptStrategy\|ReusableOptions\|appMemoryOptimizer\|createVpnObserver\|ValidationCallback\|getMainWindowSnapshot\|SplitRatioPreference" ohos/entry/src/main/ets
```

| 核查项 | 目标状态（本轮完成后） | 不满足时的处置 |
| --- | --- | --- |
| SDK `apiVersion` | `26` | 停，先装 API 26 SDK；不要在 18 上跑本轮 |
| 产物 `minAPIVersion` / `targetAPIVersion` | `260001026` | 说明实际配置不是 26，先查构建配置来源，不要猜 |
| `compileSdkVersion` | `26.0.1.120` | 记录实际值；与文档不一致就更新文档，不要改代码迁就 |
| `apiReleaseType` | `Beta1` | 在产物指纹/CI artifact 里保留该字段，正式版后重跑 |
| 列表内存策略 | `LazyForEach` 已带 `memoryOptimizationStrategy` | 未带则按提示词 9 补，先测后改 |
| VPN 授权观察 | 启动路径已接 `createVpnObserver` | 未接则按提示词 6/8 补，5.1 才能区分拒绝与失败 |
| 证书校验对照 | 文档已说明 native OpenSSL 与系统 HTTP 的边界 | 混写则先改文档，再改代码 |
| 2in1/tablet | 仅在 2in1 路径使用 `SplitRatioPreference` | 手机路径出现即回退 |

**判读规则**：`@since 26.0.0` 的接口只允许出现在 API 26 路径；如果某处必须在低版本运行，说明该路径根本不该存在于本工程（`minAPIVersion=26`），不要用 `canIUse` 掩盖架构问题。

## 本轮明确不做（避免投喂后卡住）

- 不重新引入 Flutter/Dart 或任何跨平台源码树。
- 不改 23/42/13/43/22 契约计数，不改 `flutter.` 前缀兼容编码，不改拦截器优先级与通配符语义。
- 不提交、不推送、不改写历史、不改发布 workflow、不取消跟踪 `dist` HAP（除非对应条目单独获批）。
- 不把 sanitizer 不可用写成"已通过"，不把 `blocked`/`inconclusive` 写成 pass，不把主机测试当成设备验收。
- 不读取或输出 `.sign/**`、`ohos/build-profile.json5`、`local.properties`。
