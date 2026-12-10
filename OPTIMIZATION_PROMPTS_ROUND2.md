# Aquascope 优化提示词集（第二轮）

面向当前鸿蒙原生工程（ArkTS/ArkUI + C/C++，工作区 `C:/Users/Administrator/Desktop/Aquascope`）。
每条可独立投喂，建议一次只跑一条，跑完完整门禁再进下一条。第一轮的九项治理已完成，本文件只针对**仍然存在或尚未验证**的边界。

## 投喂前必读（所有提示词通用）

- 先读 `AGENTS.md`、`docs/project-structure.md`、`README_OHOS.md`、`review.md`。
- 禁止重新引入 Flutter/Dart 或其工具链；`third_party/brotli`、`zstd`、`quickjs-c-bridge` 必须保留。
- 不得改动契约基线来“消红灯”：23 个原生方法、42 个功能、13 个操作、43 个 MCP 工具、`contracts/baseline/storage.json` 的 22 条路径与旧 `flutter.` 前缀保持不变。
- 不得读取或输出 `.sign/**`、`ohos/build-profile.json5`、`local.properties`；不得重写 git 历史，除非单独获批。
- 每条改动后执行完整门禁（`-HostOnly` 不算验收）：

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1 -SdkRoot "D:\Appdata\DevEco Studio\sdk"
  ```

  本机没有 `pwsh` 时用上面的等价命令；有 `pwsh` 时按 AGENTS.md 的命令。
- 当前基线（2026-12-10）：CTest 63/63、Node 156/156、兼容 26/26、Debug/Release 包检查各 8/8、审计 `blocking=0` / `contract_mismatch=0` / `integration_errors=0` / `unverified=11`；`stable_error=53`、`runtime_error=46`。
- 现有工具：设备验收 `tool/device_acceptance.py` + `docs/ohos-device-acceptance-matrix.md`；性能 `tool/bench_native.py` + `tool/perf_baseline.json`（`-Perf` 非阻断、`-PerfCheck` 阻断）；CI `.github/workflows/native-gate.yml`（未在真实 runner 运行）。
- 组件测试通过或 HAP 构建成功不等于生产集成或设备验收；缺失能力保留为 blocking 或 unverified，不许删用例、放宽断言、改计数。

---

## 一、本地可执行（建议先做）

### 提示词 1：脚本 fetch 与 remote_url 的出站安全

```text
你在维护 Aquascope 鸿蒙原生工程的 C++ 后端。任务：先审计、再加固脚本 fetch 与 remote_url 相关出站能力，不扩大现有权限。

已知事实：
- `native-backend/src/script/host.cpp` 的 `fetch` 通过注入的 `FetchHandler` 执行，当前没有出站地址/协议/大小/重定向限制；脚本本身有超时与内存上限。
- MCP 的 `remoteUrl` 目前只是规则条目里的数据字段（`native-backend/src/mcp/rules.cpp`），没有拉取与缓存实现；`SKILL.md` 已标注该边界。
- 安全加固已完成 loopback、Bearer、默认脱敏、12 个破坏性工具确认、脚本路径限制；不要回退这些行为。

请完成：
1. 审计并列出所有可从脚本/MCP 触达网络的入口，逐处给出源码位置；确认是否存在 DNS 重绑定、重定向到内网、IPv6/十进制 IP 绕过、超大响应、长连接挂起等风险。
2. 为脚本 fetch 增加最小防护：仅 http/https、拒绝 loopback/私有/链路本地/组播/元数据地址（含解析后复查）、限制重定向次数与目标、限制响应大小与总超时、TLS 校验不可关闭；策略必须可测试，不能只写在文档里。
3. 若实现 `remote_url` 拉取，必须有缓存键、过期、大小上限、校验和/内容类型校验与失败回退；若不实现，保持“未实现”并补充 UI/SKILL 的明确提示，不要伪造成功。
4. 为每个新行为补正常/拒绝/超时/取消测试；对关键拒绝逻辑做变异验证（退回旧行为时用例必须失败）。
5. 明确列出仍无法防护的边界（例如用户脚本访问公网、DNS 解析竞态），写进 `SKILL.md` 与 `review.md` 对应章节。

约束：不得为了“更方便”放开 loopback 或脱敏；不得改变 43 个 MCP 工具数量与既有工具名；不得删除错误码。
验收：完整门禁退出码 0，审计保持 `blocking=0`、`contract_mismatch=0`，unverified 不因本任务减少。回复按“确认风险 / 已修复 / 已知边界”三类列出，并给出新增用例名。
```

### 提示词 2：第三方依赖与可复现构建盘点

```text
你在维护 Aquascope 鸿蒙原生工程。任务：盘点并锁定原生第三方依赖与工具链，提升可复现性，不改功能行为。

已知事实：
- 必须保留 `third_party/brotli`、`third_party/zstd`、`third_party/quickjs-c-bridge`；工程已移除 Flutter/Dart。
- 构建入口是 `ohos/build-native.ps1`、`tool/build_ohos_native.ps1`、`native-backend/CMakeLists.txt` 与 `ohos/entry/src/main/cpp/CMakeLists.txt`。
- 已有 `tool/check_native_only.py` 检查平台与依赖边界；不得放宽它。

请完成：
1. 列出所有原生依赖（库名、版本/提交、来源 URL、许可证文件、是否随仓库分发、是否有 SHA-256 或子模块锁定）。对缺失锁定的依赖给出具体补法，但不要在不了解 ABI 的情况下升级大版本。
2. 检查 CMake 是否存在隐式 `FetchContent`/网络下载/未固定 HEAD；若有，改为显式固定版本并记录校验和，或说明为何必须保留。
3. 产出一个可重复的版本清单（例如 `docs/native-dependencies.md` 或脚本输出），包含 OpenSSL/zlib（如使用）、brotli、zstd、QuickJS、C++ 标准库与编译器版本；不要把 SDK 签名材料写进清单。
4. 若发现许可证缺失或版本不可追溯，补最小必要文件/说明；不要伪造许可证文本。
5. 验证：删除本机构建缓存后重新配置一次宿主构建（不清除 SDK），确认无需联网即可完成；执行完整门禁。

约束：不改 `contracts/`；不升级会改变 gzip 字节或协议行为的依赖；不把第三方二进制提交进仓库。
验收：完整门禁退出码 0；回复给出依赖表、缺失锁定项、改动文件与“仍无法离线复现”的原因。
```

### 提示词 3：性能缺口补齐与有证据的优化

```text
你在维护 Aquascope 鸿蒙原生工程。任务：补齐第一轮未覆盖的性能基准，并只对有证据的热点做优化。

已知事实：
- `tool/bench_native.py` 已支持多次运行、median/P95、`build/perf/`、`--write-baseline`、`--check`（超过基线 2 倍且绝对差 >5 ms 才判回归）；`tool/perf_baseline.json` 已记录首轮基线。
- `native-backend/tests/test_perf.cpp` 已覆盖索引、连接、1 MiB 正文、事件桥、200k 通配、20k 正则、2000 条 h2 头；**未覆盖**端到端转发吞吐/延迟、gzip/br/zstd 解压、历史加载、HAR/zip 导出、`runtime/rule_engine.cpp` 组合规则。
- 已标记隐患：`BypassMatcher`/`HostsResolver` 线性扫描、规则引擎逐条匹配、索引分页线性、上游正文整段缓冲。

请完成：
1. 为上述缺口补基准，优先能在宿主稳定复现的：HTTP/1.1 与 h2 转发吞吐/延迟（可用本地源站与现有代理测试夹具）、gzip/br/zstd 解压固定样本、历史 N 条加载、HAR 导出、规则引擎组合匹配。每项固定样本、并发、预热与迭代次数。
2. 把新指标纳入 `tool/bench_native.py` 的同一 JSON；仍区分主机与设备，设备项标记未验证。
3. 用基准数据定位 1-3 个真实热点，给出 profile 或对比数据后再改；每次优化单独可回退，并补回归用例。不要做“看起来更快”的未验证改写。
4. 阈值：首轮只记录基线，不因数字差调宽；如新增阻断阈值，必须默认关闭或用 `-PerfCheck` 显式开启，并写明依据与波动容忍。
5. 更新 `docs/ohos-performance-baseline.md` 的覆盖、缺口与隐患表。

约束：不得为性能改协议语义、抓包字段、拦截器顺序或合成响应行为；不得引入无上限缓冲。
验收：完整门禁退出码 0；`-Perf` 能产出新报告；回复给出新增指标、基线、优化前后数据、代码位置与仍未覆盖项。
```

### 提示词 4：协议模糊测试与解析器健壮性

```text
你在维护 Aquascope 鸿蒙原生工程的 C++ 后端。任务：为协议解析器补确定性的畸形输入测试与可选 sanitizer 构建，提升健壮性，不改正常行为。

范围：`native-backend/src/http1/*`、`src/http2/hpack.cpp`、`src/http2/frame.cpp`、`src/vpn/*`（TCP/UDP 解析）、`src/tls/*` 的边界解析。
已知：HPACK 刚修复了 `01xxxxxx` 被误判为动态表尺寸更新的缺陷；现有测试以手写用例为主，缺少畸形/截断/超大长度语料。

请完成：
1. 为 HPACK 增加静态索引越界、动态表尺寸更新、Huffman 截断、长度前缀溢出、HEADERS/CONTINUATION 不完整等用例；为 HTTP/1.1 增加头行超长、重复 Content-Length、分块截断；为 TCP/UDP 解析增加长度字段欺骗、分片、选项越界。
2. 建立一个不依赖网络与随机种子的确定性语料回放测试（可用现有测试框架），保证每次运行一致；不要引入会偶发失败的随机模糊测试作为门禁。
3. 如工具链可用，增加可选的 ASan/UBSan 宿主构建配置（默认不影响完整门禁），并记录一次运行结果；若 MSYS2 工具链不支持，明确说明并保留普通构建。
4. 对每个修复做变异验证：退回旧行为时新用例必须失败。
5. 保持 CTest 与 Node 计数只增不减；不修改契约。

约束：不得用“捕获所有异常并返回成功”掩盖解析错误；错误码要保持稳定。
验收：完整门禁退出码 0；回复列出新增用例、防住的缺陷、sanitizer 结果（或不可用原因）与仍未覆盖的解析路径。
```

---

## 二、需要批准或外部条件

### 提示词 5：发布链路瘦身（dist HAP）

```text
你在维护 Aquascope 的发布链路。任务：在不破坏现有发布语义的前提下，移除仓库中约 9.8 MB 的 HAP 二进制，或给出不可行的证据。先方案后执行。

已知事实：
- `dist/unsigned/Aquascope-1.0.0-unsigned.hap` 及 `.sha256`、`manifest.json`、`RELEASE_NOTES.md` 被跟踪。
- `tool/publish_unsigned.ps1` 会把 HAP 复制到 `dist/unsigned/` 并提交、打标签；`.github/workflows/publish-unsigned.yml` 在标签检出的 `dist/unsigned/` 中校验 `manifest.json` 与 HAP，并上传 `dist/unsigned/*.hap` 和 `*.sha256`。直接 `git rm --cached` 会让发布报 `artifact not found`。
- 不得重写 git 历史，不得改动 tag 规则（无 v 前缀的 `x.y.z`）、拒绝已签名包、上传集合。

请完成：
1. 比较三种方案并给出推荐：(a) Git LFS + workflow checkout `lfs: true` + `.gitattributes`；(b) 自托管 Windows job 现场构建 unsigned HAP 后再发布；(c) 保持现状并只记录体积成本。说明各自对 `publish_unsigned.ps1`、workflow、克隆体积、离线构建的影响。
2. 只在我明确批准后执行推荐方案。执行时先在一个临时克隆/临时标签上验证 manifest、大小、SHA-256、包内 4 个原生库与上传集合完全一致，再动主仓库。
3. 若采用 LFS，验证未安装 LFS 的克隆会明确失败而不是静默缺文件；若采用自托管构建，验证未签名与可重复性。
4. 更新 `docs/ohos-tracked-verification-evidence.md` 或发布说明中的资产位置，不要改写历史报告。

约束：不执行 `git filter-branch`/`filter-repo`；不提交签名材料；不改 `contracts/`。
验收：完整门禁退出码 0（若只改发布链路，至少运行契约与存储检查）；回复给出方案对比、实际改动、验证证据与回滚步骤。
```

### 提示词 6：h2c CONNECT 逐流与上游 h2 完整化

```text
你在维护 Aquascope 的 C++ 代理协议层。任务：处理第一轮保留的两个 h2 边界，先方案后实现。

已知事实：
- 上游 TLS 源站已在 ALPN 选中 h2 时按 h2 单流发送（`native-backend/src/runtime/protocol.cpp` 的 `UpstreamH2`），未选中 h2 时保持 HTTP/1.1；上游 h2 目前每请求新建连接、不 Multiplex、SSE 整段缓冲。
- 明文 h2c 经 `CONNECT` 仍按字节原样隧道，只记录一条 `CONNECT tcp://host:port`，`protocol` 标注为 `TCP tunnel`。
- 必须保留拦截器优先级/注册顺序、通配符 `*` 与转义 `?` 语义、合成响应行为、抓包/导出字段。

请完成：
1. 为 h2c CONNECT 逐流抓包给出方案与代价评估：前言识别、帧解析、HPACK 状态、双向字节透传与重放一致性、内存上限、失败回退。若代价过高，明确不做的理由，并把“不透明隧道”在 UI/导出/搜索中的可见性做完整（不新增虚假字段）。
2. 为上游 h2 补连接复用或多路复用、SSE 逐事件转发、WebSocket/101 的明确拒绝或降级策略；给出并发与内存上限。
3. 实现选定部分并为每个行为补回归；对关键分支做变异验证（退回旧行为必须失败）。
4. 更新 `docs/ohos-upstream-h2.md`，区分“已实现 / 未实现及原因 / 不适用”。

约束：没有明确批准不要改变现有字节隧道语义；不得让 HTTP/1.1 客户端看到 h2 请求行；不删除既有测试。
验收：完整门禁退出码 0；CTest 与 `test/ohos_native_vpn_chain_test.cjs` 计数只增不减；审计保持 `blocking=0`、`contract_mismatch=0`。回复给出方案、用例名、防住的缺陷与未覆盖场景。
```

### 提示词 7：CI 首次落地与门禁证据

```text
你在维护 Aquascope 的 CI。任务：在真实自托管 Windows runner 上落地 `.github/workflows/native-gate.yml`，验证失败语义与证据，不改 `publish-unsigned.yml`。

已知事实：
- 工作流已存在但未实际运行；runner 标签为 `[self-hosted, windows, x64, aquascope]`，需要 DevEco SDK、MSYS2（perl/make/dash/cmake/ninja）、Python 3.12、Node 与本机 `ohos/build-profile.json5`。
- 工作流预检只检查文件存在，不读取签名内容；默认完整门禁，`-Perf` 非阻断，`-PerfCheck` 才阻断。
- 设备项仍为 `unverified=11`，CI 变绿不能减少。

请完成：
1. 在 runner 上注册/确认标签与仓库变量 `DEVECO_SDK_HOME`，按 `docs/ohos-ci-gate.md` 完成一次 `workflow_dispatch`。
2. 验证证据 artifact：`build/ci/gate.log`、`audit.log`、`hap-sha256.txt`；确认 Step summary 分开显示组件、包、整体审计三类结论。
3. 用一个临时分支故意改坏断言，确认工作流非零退出且 uploads 仍保留证据，然后回滚；不要向主分支推送失败提交。
4. 配置分支保护/必需检查（若你有权限），并记录 runner 维护责任、磁盘清理与 SDK 更新策略。
5. 若任何前置无法满足，给出缺口清单与最小修复步骤，不要用 `continue-on-error` 掩盖。

约束：不在日志中打印 SDK 路径以外的凭据；不提交 `ohos/build-profile.json5`、`.sign/**`、`local.properties`；`publish-unsigned.yml` 保持无 diff。
验收：至少一次真实成功运行与一次真实失败运行；artifact 可下载；回复给出运行链接/编号（或本机日志路径）、失败语义验证与仍未满足的前置。
```

### 提示词 8：11 项设备验收执行

```text
你在维护 Aquascope 鸿蒙原生工程。任务：在已授权的真实设备上执行 `docs/ohos-device-acceptance-matrix.md` 的 11 项验收，产出脱敏证据；不改审计判定。

已知事实：
- `tool/device_acceptance.py` 支持 `--only`、`--dry-run`、`--manual`、`--automated`、脱敏 JSON；5.4/5.14 可自动执行，其余为半自动或人工。
- 当前 `hdc list targets` 为空，无授权设备；未实测项必须保持 `unverified=11`。
- 5.3 证书信任、5.5 断点、5.6 后台、5.10 系统保存面板等需要人工操作；被外部操作中断的记录必须标记 `inconclusive`，不能算通过或失败。

请完成：
1. 先运行 `--dry-run` 确认计划；连接授权设备后逐项执行，证据写入 `build/device-test/<日期>/`，只保留状态、计数、哈希与脱敏结论。
2. 每项按矩阵判定；记录设备型号/系统版本/是否 root/是否用户操作；遇到中断如实标 `inconclusive`。
3. 清理：移除临时 map 规则、fport、测试 CA/证书与临时源站；恢复用户原有 VPN 状态；不要清空用户规则或历史。
4. 不要修改 `tool/audit_coverage.py` 或把未实测项改成通过；若某项通过，单独给出证据摘要，是否回填 `requirements-trace.md` 由我确认。
5. 汇报每项结果（pass/fail/inconclusive/blocked）、阻塞原因与剩余人工步骤。

约束：未获授权不得操作设备/VPN；不得导出令牌、私钥、原始正文；不得上传含真实流量的日志。
验收：完整门禁退出码 0；证据 JSON 可复核；回复给出 11 项结果表与仍为 unverified 的项。
```

### 提示词 9：实机显示与长列表体验

```text
你在维护 Aquascope 的 ArkTS/ArkUI 界面。任务：在真实设备上验收并修复字体缩放、暗色主题、长列表滚动、软键盘遮挡与系统保存面板问题；无法验证的保持待验收。

已知事实：
- 42 个功能均有承载界面；表单为类型化 schema，仅 `mapItem.script` 与 `scripts.script` 使用代码编辑器；无原始 JSON 表单。
- 主机测试覆盖标签完整性、未知字段保留与错误码，但字体缩放、暗色、长列表、键盘遮挡、系统面板只能在设备上确认。
- 设备验收项与证据要求见 `docs/ohos-device-acceptance-matrix.md`。

请完成：
1. 在授权设备上分别用默认/最大字体、浅色/深色、横竖屏检查首页、详情、规则编辑、脚本编辑、设置与保存面板；截图与控件树存入 `build/device-test/<日期>/`。
2. 对确认的布局/滚动/遮挡问题做最小修复，保持现有导航、未保存变更提示与未知字段语义；不要只在界面改默认值，持久化字段必须与后端 serializer/config manager 同步。
3. 长列表（历史/请求/规则）验证分页与滚动性能；如出现明显卡顿，先采集证据再优化，不做无数据支撑的重写。
4. 每个修复补可主机验证的测试；无法主机验证的明确标注“待实机验收”，不要写成已解决。
5. 更新 `docs/ohos-native-form-coverage.md` 的待验收清单。

约束：不引入 Flutter/Dart；不改契约数量与错误码；不读取签名材料。
验收：完整门禁退出码 0；`test/ohos_native_ui_labels_test.cjs` 通过；回复给出已修复项、仍待实机项与证据路径。
```

---

## 建议顺序

1. 提示词 1（出站安全，本地可做，暴露面优先）
2. 提示词 2（依赖可复现，本地）
3. 提示词 3（性能补齐，本地）
4. 提示词 4（解析器健壮性，本地）
5. 提示词 5（发布瘦身，需先批准方案）
6. 提示词 6（h2 边界，改动最大）
7. 提示词 7（CI 真实落地，需 runner）
8. 提示词 8、9（设备验收与实机 UI，需授权设备）

每条完成后更新 `review.md` 的证据与残余风险，并保留“设备未验证”计数，直到真实证据出现。
