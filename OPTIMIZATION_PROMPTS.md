# Aquascope 优化提示词集

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
每条提示词可独立投喂给编码代理，建议一次只跑一条，跑完先过门禁再进下一条。

## 投喂前必读（所有提示词通用）

- 先读 `AGENTS.md`、`docs/project-structure.md`、`README_OHOS.md`，再动手。
- 禁止重新引入 Flutter/Dart 或其工具链；`third_party/brotli`、`zstd`、`quickjs-c-bridge` 必须保留。
- 不得改动或删除契约基线来"消红灯"：保留原生 23 个方法、42 个功能、13 个操作、43 个 MCP 工具；`contracts/baseline/storage.json` 的 22 条路径与旧 `flutter.` 键前缀属数据兼容，不能改。
- 不得读取或输出 `.sign/**`、`ohos/build-profile.json5`。
- 每条改动完成后必须执行完整门禁（`-HostOnly` 不算验收）：
  `pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1`
  当前基线：CTest 63/63、ArkTS/Node 66/66、兼容样例 26/26、Debug/Release 包检查各 8/8、审计 `blocking=0` / `contract_mismatch=0` / `integration_errors=0` / `unverified=11`。
- 新增接口要同步：原生服务 → N-API → ArkTS 消费者 → 契约（`python tool/contract_extract.py`、`python tool/storage_inventory.py`）→ 测试。
- 组件测试通过或 HAP 构建成功不等于生产集成通过；缺失功能要留作 blocking 审计项，不许用"改计数/删用例/放宽断言"关闭缺口。

---

## 一、已确认缺陷（优先，风险低、收益确定）

### 提示词 1：文档与平台口径清理

```text
你在维护 Aquascope 鸿蒙原生工程（ArkTS/ArkUI + C/C++）。任务：清理文档中已失效、与当前工程不符的内容，只改文档，不改代码。

已确认的问题（请逐条核实后修复，不要扩大范围）：
1. `MQTT_CAPTURE.md` 的 Verification 章节仍写着 `flutter test test/mqtt_packet_test.dart` 和 `flutter build apk --debug`；正文还写"已识别的 Android 应用会显示正常图标"。工程已彻底移除 Flutter/Android，这条命令不可执行且违反工程约束。改为当前真实入口（原生 C++ 测试 + `tool/mqtt_proxy_smoke.py` + `tool/ci_native.ps1`），并把 Android 进程图标表述改为鸿蒙进程识别现状；如该能力在鸿蒙上尚未实现，就如实写"未实现"，不要含糊带过。
2. `SKILL.md` 全文按"桌面应用"描述（desktop app、127.0.0.1:9127/mcp、设置面板 URL、1000 条实时缓冲）。请以 `native-backend/src/runtime/native_backend.cpp`、`native-backend/src/runtime/editor.cpp`、`native-backend/src/mcp/*` 的实际实现为准逐项核对：监听地址是否仅 loopback、端口是否可配且默认 9127、端口占用时是否真的"随机换端口"、实时缓冲上限是否仍是 1000、脱敏默认是否仍覆盖 Authorization/Cookie/Set-Cookie。核对结果与文档不符的，改文档；实现缺失的，在文档中标注为已知边界，不要写成已实现。
3. `docs/README.md`、`README_OHOS.md`、`docs/ohos-native-vpn-chain.md` 链接到 `.codeartsdoer/specs/ohos_native_backend/...`，但 `.gitignore` 已忽略 `/.codeartsdoer/`（git 中 0 个跟踪文件），克隆仓库的人点开即 404。请把这些"门禁/审计报告"引用改为指向仓库内可跟踪的位置：要么把必要结论摘录进 `docs/` 下的自有文档，要么明确标注为"仅本机证据，不随仓库分发"。

约束：保留各文档既有的"历史记录不覆盖"原则——旧阶段报告里的历史计数和边界不要改写成新结论，只修正失效命令、失效链接和错误平台表述。改动后跑一次 `python tool/contract_extract.py --check` 与 `python tool/storage_inventory.py --check` 确认没有连带破坏，并在回复中列出：改了哪些文件、每处依据的源码位置、以及仍然无法核实而保留原样的条目。
```

### 提示词 2：仓库瘦身与忽略规则现代化

```text
你在维护 Aquascope 鸿蒙原生工程。任务：治理仓库体积与过期的忽略规则，不改任何源码与契约。

已确认的事实：
- `dist/unsigned/Aquascope-1.0.0-unsigned.hap`（9,848,417 B）连同 `.sha256`、`manifest.json`、`RELEASE_NOTES.md` 已被 git 跟踪；`.gitignore` 里是 `/dist/*` + `!/dist/unsigned/`，等于每个版本都往 git 历史里塞约 10 MB 二进制。
- 工作区根目录躺着 11 个 `build_*.log`（最大的 `build_openssl.log` 约 1.6 MB），虽被 `*.log` 忽略，但长期堆积。
- `.gitignore` 仍保留 Flutter/Dart/Pub、iOS、Android Studio、SwiftPM 等整段规则，而工程已彻底移除这些平台。

请完成：
1. 评估 `dist/unsigned` 的定位：Release 资产已由 `.github/workflows/publish-unsigned.yml` 上传，仓库内是否还需要保留 HAP 本体？给出方案（保留 manifest/校验和/说明、移除二进制本体，或改用 Git LFS），说明对 `tool/publish_unsigned.ps1` 与 workflow 的影响，并**先只输出方案和影响面，不要直接改历史**。若要移除已跟踪的 HAP，用 `git rm --cached` 保留工作区文件，并确认发布链路仍能产出同样的资产。
2. 精简 `.gitignore`：删除已不存在的平台段落，保留鸿蒙/DevEco/Hvigor/CMake/签名材料/本地代理状态相关规则。逐条说明删除依据，避免误删仍在生效的规则（例如 `*.log`、`**/build/`、`.sign/`、`ohos/build-profile.json5`、`/dist/*`）。
3. 给出根目录日志的处置建议（归档到 `build/` 或删除），但不要执行删除，只列清单让我确认。

约束：不得使用 `git filter-branch`/`filter-repo` 等重写历史的操作，除非我明确同意；不得触碰 `.sign/**`、`ohos/build-profile.json5`；不得改动 `contracts/`。最后执行 `git status` 并在回复中列出所有被修改的文件与理由。
```

---

## 二、验收缺口（收益最高，需要设备配合）

### 提示词 3：把 11 项设备未验证项转成可执行验收矩阵

```text
你在维护 Aquascope 鸿蒙原生工程。任务：把当前"设备未验证"的 11 项变成一套可重复执行、可留证、可判定的实机验收矩阵。不改生产代码逻辑，只补验收工具、脚本和记录。

背景：`tool/audit_coverage.py` 目前输出 `unverified=11`，来自 `.codeartsdoer/specs/ohos_native_backend/reports/P6-audit.json`，分别是：5.1 启停、5.2 转发、5.3 证书、5.4 拦截、5.5 断点、5.6 VPN/后台、5.7 详情、5.10 导出、5.13 工具、5.14 MCP/远程、5.16 兼容迁移。宿主端到端链路（`test/ohos_native_vpn_chain_test.cjs`）与 HAP 构建都不能替代设备结论。已有先例可参考：`test/native_probe/p7_native_device.py`、`tool/mqtt_proxy_smoke.py`、`tool/takeover_drill.ps1`、`docs/ohos-device-verification.md`。

请完成：
1. 逐项拆解这 11 项为具体用例：每条写明前置条件（设备/系统版本/是否需要 root 或用户手动操作）、可自动执行的步骤、判定标准（字节级比对、状态码、状态文件、UI 断言）、失败时的区分方式（应用缺陷 vs 外部操作中断）。`docs/ohos-device-verification.md` 里"后台持续运行受手动操作中断"那类被污染的记录，必须设计成能识别并标记为 inconclusive，而不是算通过或算失败。
2. 产出一个可复用的验收入口脚本（放在 `tool/` 下，命名与现有风格一致），支持按项选择执行、输出脱敏 JSON 证据到 `build/device-test/<日期>/`，并且只输出结果，不输出令牌、私钥、正文等敏感内容；临时映射规则、转发端口、启用状态必须在 finally 中恢复。
3. 明确列出哪些项在当前权限下无法自动化（例如浏览器经 TUN 的完整链路与 CA 信任、需要用户手动点按的系统保存/取消面板），给出人工步骤清单和判定标准。
4. 不要修改 `tool/audit_coverage.py` 的判定逻辑来把 unverified 变少；未实测的项必须继续是 unverified。

交付：验收矩阵文档 + 脚本 + 一份"如何运行"的说明。回复中给出每一项的自动化可行性分类（自动 / 半自动 / 仅人工），以及运行一次完整矩阵所需的人工介入点清单。
```

### 提示词 4：补齐两个已知协议边界

```text
你在维护 Aquascope 鸿蒙原生工程的 C++ 后端（`native-backend/src`）。任务：处理两条已登记的协议边界，先给方案与风险评估，再实现。

已知边界（来自 `.codeartsdoer/specs/ohos_native_backend/reports/P7.md`，该目录被 gitignore，结论已摘录在此）：
- 客户端 h2 在代理处终止后，源站腿固定写 `HTTP/1.1`；只接受 h2 的源站会失败。这是独立特性，尚未实现。
- 明文 h2c 经 `CONNECT` 时按不透明隧道中继，抓包索引只有一条 `CONNECT tcp://host:port`，没有逐流记录；TLS 上的 HTTP/2 仍完整解密与解析。

请完成：
1. 对"源站腿协商 h2"给出实现方案：上游 TLS ALPN 协商、是否复用 `http2/connection.cpp` 的客户端侧能力、HPACK 编解码与流控复用、与现有 `http1::transaction` 的分派关系、失败回退策略（源站不支持 h2 时降级 HTTP/1.1）、以及内存与并发上限。明确指出哪些现有不变量会被触及（抓包索引、拦截器链、正文存储、导出）。
2. 对"h2c 经 CONNECT 逐流抓包"给出方案：在不破坏"按字节原样隧道"语义的前提下，如何识别 h2 前言并建立逐流记录；若判断代价过高，给出不做的理由和可接受的替代（例如在 UI 上明确标注该记录为不透明隧道）。
3. 实现你选定的部分，并为每个行为新增回归用例；对关键修复做变异验证（把修复退回旧行为，用例必须失败）。
4. 全程保留：拦截器优先级与注册顺序、通配符规则语义（`*` 展开、转义 `?`）、合成响应行为；上游请求行必须仍是 `HTTP/1.1`（除非本任务明确改为协商）。

验收：`pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1` 退出码 0，且 CTest 与 `test/ohos_native_vpn_chain_test.cjs` 计数只增不减；审计保持 `blocking=0`、`contract_mismatch=0`。回复中说明新增用例名称、它们各自防住的缺陷，以及仍未覆盖的场景。
```

---

## 三、加固与质量

### 提示词 5：MCP 与远程脚本的安全加固

```text
你在维护 Aquascope 鸿蒙原生工程。任务：审计并加固 MCP 服务与远程脚本链路的安全边界。先出审计结论，再改代码。

范围：`native-backend/src/mcp/*`、`native-backend/src/remote/*`、`native-backend/src/script/*`、`native-backend/src/runtime/editor.cpp` 中 MCP 相关部分、`native-backend/src/export/redaction.cpp`，以及 `SKILL.md` 描述的对外行为。

必须回答的问题：
1. MCP HTTP 服务的监听地址与鉴权现状：是否严格 loopback、端口占用时的新端口是否仍只绑 loopback、是否存在任何路径可从局域网访问。逐处给出源码位置。
2. 写类工具（规则、重放、系统代理、clear_session、代码生成）是否有二次确认或权限分级；`clear_session` 这类破坏性操作在 MCP 侧是否有保护。
3. 脱敏：`export/redaction.cpp` 与 MCP 响应头脱敏的覆盖范围是否一致，是否存在绕过路径（例如通过 `get_flow_body` 分页读取、二进制预览、导出 HAR、MQTT 原始报文）。`MQTT_CAPTURE.md` 已提示历史/导出可能包含凭据，请核实实际行为。
4. 远程脚本（`remote_url`）的拉取与缓存：是否有超时、大小上限、TLS 校验、缓存投毒与更新策略；脚本执行沙箱（`third_party/quickjs-c-bridge`）的能力边界，是否能访问文件、网络、环境变量。
5. 令牌/私钥是否可能进入日志、审计记录、错误消息或导出的 manifest。

对每个确认的问题给出修复，并补测试；无法在本轮修复的，登记为已知边界并写清风险。禁止为了"更方便"放宽脱敏或扩大监听范围。最后跑完整门禁，回复中按"确认风险 / 已修复 / 已知边界"三类列出结论与源码依据。
```

### 提示词 6：性能基线与回归阈值

```text
你在维护 Aquascope 鸿蒙原生工程。任务：建立可重复的性能基线与回归门禁，不改功能行为。

现状：`tool/bench_native.py` 已存在；`.codeartsdoer/specs/ohos_native_backend/reports/` 下有 P2-perf.json、P5-perf.json（该目录被 gitignore）。请先读取 `tool/bench_native.py` 与仓库内可见的相关文档，确认现有基准覆盖了什么、缺什么。

请完成：
1. 定义关键路径基准：HTTP/1.1 与 HTTP/2 转发吞吐与延迟、大正文（≥1 MiB）流式转发内存峰值、gzip/br/zstd 解压、抓包索引写入与查询（`query/`）、历史会话加载、正文存储读写、导出（HAR/zip）、规则匹配（通配符与正则）。
2. 让基准可重复：固定样本与并发度、预热、多次取中位数与 P95、输出机器可读 JSON 到 `build/perf/`；区分主机基准与设备基准，不要把主机数字当作设备结论。
3. 设定回归阈值并接入 `tool/ci_native.ps1` 的**独立**阶段（默认不阻断，或以明确开关启用），说明阈值依据与波动容忍度；首次运行只采集并记录基线，不要因为当前数字"看起来差"就改阈值。
4. 找出并报告明显的性能隐患（例如无上限缓冲、每请求分配、全量扫描历史、索引未走缓存），给出证据（代码位置 + 基准数据），不要顺手做未经验证的优化。

回复中给出：基准清单与覆盖缺口、基线数据、阈值建议、以及被标记为隐患的代码位置清单。
```

---

## 四、工程化

### 提示词 7：让完整门禁在 CI 中可复现

```text
你在维护 Aquascope 鸿蒙原生工程。任务：让"完整门禁"在 CI 环境里可复现，解决当前只有发布工作流、没有任何门禁工作流的问题。

已知约束（不要推翻）：`.github/workflows/` 目前只有 `publish-unsigned.yml`；托管 runner 不可行，因为工程 `compatibleSdkVersion: 26.0.1`、`runtimeOS: HarmonyOS`，依赖本机约 6.9 GB 的 DevEco SDK（含 hms）与 Windows + MSYS2 ucrt64 工具链，公开镜像里没有 26.0.1 的 SDK。

请完成：
1. 设计一个自托管 runner（self-hosted, Windows）上的门禁工作流：触发条件（push / PR / 手动 dispatch）、并发控制、SDK 与工具链前置检查（`DEVECO_SDK_HOME`、MSYS2 的 Perl/Make/dash、CMake/Ninja、Python 版本——注意 CTest 固定的 Python 3.12 与 3.13 会改变 gzip 字节）、缓存策略、以及如何在不接触签名材料的前提下完成 Debug/Release 构建与包检查。
2. 保留证据：门禁日志、审计 JSON、包校验和作为 artifact 上传；把"组件通过 / 构建通过 / 整体验收"三类结论分开记录，不要用一个绿色对勾掩盖设备未验证项。
3. 明确失败语义：任何步骤失败必须非零退出；`unverified=11` 之类的设备项要如实出现在摘要里。
4. 保持 `publish-unsigned.yml` 的既有行为不变（tag 为无 v 前缀的 `x.y.z`、拒绝已签名包、上传 HAP + sha256 + manifest）。

约束：不提交 `ohos/build-profile.json5`、`.sign/**`、`local.properties`；不在工作流中打印任何签名或凭据内容。回复中给出工作流文件、所需 runner 标签与前置安装清单，以及首次接入的验证步骤。
```

### 提示词 8：审计"降级项"与错误路径的可观测性

```text
你在维护 Aquascope 鸿蒙原生工程。任务：审查当前被审计标记为"合法失败与边界路径"的错误点，判断它们是否真的可接受，并补齐可观测性。

背景：`tool/audit_coverage.py` 当前记录 4 处 `stable_error` 与 36 处 `runtime_error`（例如 `EntryAbility.ets` 中多处 `throw new Error('services_unavailable')`、`NativeAboutPage.ets` 的 `context_unavailable`、`NativeUiErrors.ets` 的错误码映射）。

请完成：
1. 逐条分类这些抛出点：属于"用户可触发且应被友好处理"，还是"不可能发生、属于防御性断言"。给出每条的触发条件与当前用户可见表现（原始英文串？本地化文案？还是直接崩溃）。
2. 对第一类：改为可恢复路径（本地化错误提示 + 明确的重试/返回动作），并保证错误码映射与 `contracts/errors.json` 一致；对第二类：补充上下文信息（哪个服务、哪个阶段），便于定位。
3. 检查错误传播链：N-API 边界 → ArkTS 服务层 → 页面，是否存在把底层异常原样透给用户、或吞掉错误导致界面停在加载态的地方。
4. 为每个被修改的错误路径补测试（正常、失败、取消三类），并保持门禁计数只增不减。

约束：不得为了让测试变绿而把错误路径改成静默成功；不得删除既有的错误码。回复中给出分类表（位置 / 类别 / 处理方式 / 测试名）。
```

### 提示词 9：高级表单与本地化收尾

```text
你在维护 Aquascope 鸿蒙原生应用的 ArkTS/ArkUI 界面（`ohos/entry/src/main/ets/nativeui`）。任务：收尾高级功能的表单体验与中英文一致性。

已知现状（来自 `docs/ohos-native-ui-review.md` 的"后续范围"）：复杂编辑器仍沿用通用字段与原生代码/JSON 编辑组件，部分后端字段名称仍为英文；本轮没有把所有高级表单宣称为已完成专用界面重设计。

请完成：
1. 以 `NativeFormSchemas.ets` / `NativeFormLabels.ets` / `NativeFormCodec.ets` / `NativeDocumentForm.ets` 为入口，盘点 42 个功能中哪些仍在用通用 JSON/代码编辑器承载，给出清单与优先级（按使用频率与误操作风险排序）。
2. 对优先级最高的若干项做专用表单：字段类型、校验、未知字段保留（`NativeFormCodec` 已有语义，不要破坏）、与后端 serializer/config manager 的同步——**不要只在界面层改默认值**，持久化配置必须同步更新。
3. 本地化：消除界面上的英文后端字段名，补齐 `base`/`en_US`/`zh_CN` 三套资源；新增资源要能被现有的中英文完整性测试覆盖。
4. 实机相关的显示问题（字体缩放、暗色、长列表滚动、键盘遮挡、系统保存面板）无法在主机验证，请明确标注为待实机验收，不要写成已解决。

验收：`pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1` 退出码 0；`test/ohos_native_ui_labels_test.cjs` 与相关表单测试通过。回复中给出：已专用化的表单清单、仍保留通用编辑器的清单及理由、以及待实机验收项。
```

---

## 建议执行顺序

1. 提示词 1、2（文档与仓库治理，风险最低，先把噪音清掉）
2. 提示词 5（安全加固，暴露面优先）
3. 提示词 8（错误路径与可观测性）
4. 提示词 3（设备验收矩阵，需要设备配合）
5. 提示词 4（协议边界，改动最大，需完整回归）
6. 提示词 6、7、9（性能、CI、界面收尾）
