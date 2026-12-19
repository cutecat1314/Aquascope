# 继续完成 MITM：交接提示词与验收标准（2026-12-19）

> **用法**：§1 是可直接复制给接手会话的完整提示词；§2 是验收契约，既约束执行者，也用于验收方逐条核对。
> **基线**：HEAD `87e19cf` + 当前未提交改动；主机 CI 基线 `build/logs/r149-ci.log`（Node 522、CTest 69/69、blocking 0、unverified 11）；设备 `5MT0226331013880`（包名 `com.aquascope.app`，r147 安装，r149 真机巡检）。
> **范围**：mihomo 独立数据面的 MITM（`mihomo/mitm` + `mihomo/app/ets` 及镜像 + `mihomo/tools` + 文档）。旧 C++ 栈（`native-backend/src/interceptors/surge.cpp` 等）不在本任务内。

---

## 1. 交接提示词（复制以下全部内容）

你是 Aquascope 项目的接手工程师，工作目录 `C:\Users\Administrator\Desktop\Aquascope`（Windows；用 `pwsh -NoProfile -ExecutionPolicy Bypass` 或 Git Bash）。目标：把 MITM 从“主机验证完成、设备全链未验、若干能力缺口”推进到“设备可验收、能力边界诚实、文档与证据一致”。

### 1.1 先读再动手

必读：`AGENTS.md`、`mihomo/docs/MITM-PLAN.md`（§1–§16）、`mihomo/docs/OPEN-ITEMS-20261218.md`、`docs/ROADMAP-20261219.md`（路线 A 与 A2 迁移进度）、`mihomo/docs/TASK-BOOK-STATUS.md`（P3 #5/#6、P4 #3/#7/#8/#9、P5 #8）、`mihomo/docs/KNOWN-ISSUES-20261217.md`（K22/K25/K26/K34/K43/K45）、`docs/ohos-surge-compat.md`、`mihomo/docs/DEVICE-ACCEPTANCE-20261217.md`（§16–§17）、`build/logs/r149-ci.log`。

### 1.2 当前事实（2026-12-19）

- 唯一真实数据面是 mihomo（固定 v1.19.35，不重写内核）。MITM 是独立 Go 代理 `mihomo/mitm`（仅回环、默认关闭、内核通过 `type: http` 出站接入），**不是**旧 C++ `native-backend` 拦截器。本任务只改 mihomo 数据面：`mihomo/mitm`、`mihomo/app/ets`（同步镜像到 `ohos/entry/src/main/ets`）、`mihomo/tools`、`mihomo/docs`。不要通过修改 `native-backend/src/interceptors/surge.cpp` / `native-backend/src/runtime/protocol.cpp` 来“实现 MITM”；旧栈按路线 A3 收敛，语义不可互相替代。
- 主机已验证（`MITM_HOST_OK` / `KERNEL_MITM_HOST_OK`）：CA 签发与叶子缓存、抓包/脱敏/body 落盘与上限、白名单（空=全拦、`*`、`*.suffix`、精确）、非白名单盲隧道、请求/响应脚本钩子（`requires-body`、`$argument`、`$httpClient` 禁用）、URL Rewrite（302/转发）、URL block（403）、Map Local、上游 TLS 校验（系统池 + `upstreamCaPaths`，fail-closed）、导出原始报文、NAPI 桥与 HAP 打包、内核→http 出站→MITM 拓扑。
- 设备已验证：r147/r149 HAP 安装与五栏外壳、深链 `aquascope://mitm` 打开 MITM 页（代理未运行、0 捕获）。
- 设备未验证：完整 MITM 链路（系统信任 CA → 白名单 → VPN 启动注入 `DOMAIN-SUFFIX,<host>,MITM` 与 `type: http` 代理 → 解密抓包 → 页面记录/body → 导出）；`mihomo/tools/device/run-all.ps1` 目前 11 步中没有 MITM 步骤；CA 信任必须由用户在系统设置完成，应用不做静默安装。
- 明确缺口：
  1. 证书向导只有“导出 CA”（`MitmCertExport.ets`），缺任务书 P3 要求的信任检查、安装引导、移除/重置；
  2. 代理只解析 HTTP/1.1（`proxy.go` 的 `tls.Config` 未协商 ALPN `h2`），无 HTTP/2 解密；QUIC/UDP 不过代理；
  3. 被解密流量直连源站，不走订阅节点；
  4. 白名单变更需重启 VPN 才生效；
  5. K22 所有权残留：页面无法停止 VPN 扩展进程持有的监听；页面与扩展各自 NAPI 实例、记录不共享；
  6. 旧规则迁移余项：block 响应屏蔽、rewrite 的 header/body/query 操作、breakpoint、crypto 仍报 unsupported；
  7. 注入前置条件仍有限制：非空行内 `proxies`、缺顶层 `proxies`、已有同名 `MITM` 代理会拒绝；
  8. 导出只落应用私有目录，未接系统分享面板；
  9. `libmihomo_mitm.so` Release 约 13.4 MB（含 goja）。

### 1.3 硬性约束（违反即返工）

- 不重写/不修改 mihomo 内核源码与版本；MITM 保持独立组件、仅监听 `127.0.0.1`、默认关闭；未开启时对内核与启动时间零影响。
- CA 私钥仅存应用沙箱（0600），绝不导出、不进日志/记录/导出 JSON；导出仅证书（PEM）；不静默安装 CA；不承诺绕过 SSL Pinning。
- 上游 TLS 校验保持 fail-closed：没有可用根池时 `Start` 失败，源站握手失败回 502 并写记录，不放行；生产代码不得出现 `InsecureSkipVerify`。
- 钩子内 `$httpClient` 保持默认禁用；敏感请求/响应头继续掩码 `***`；body 上限（捕获 1 MiB / 导出 512 KiB / Map Local 256 KiB 等）不得放宽。
- ArkTS 禁止 `eval`/动态 import；不读 `.sign/**` 和根 `ohos/build-profile.json5`；不打印 secret、订阅 URL、节点凭证。
- 契约冻结（2026-12-19 A3 收敛后）：23 方法 / 44 功能 / 13 操作 / **8 MCP 工具** / **26 存储路径** / 118 错误码；本任务不增删。旧 51 个抓包 MCP 工具已随内嵌捕获面退役，勿再按旧计数验收。
- 测试只增不减；不删除、不跳过现有测试来“变绿”；每个缺陷修复与新增行为都要有“修复前失败、修复后通过”的自动化用例。
- `mihomo/app/ets` 与 `ohos/entry/src/main/ets` 必须镜像一致（`python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`）。
- 无设备证据不得写“设备已验证/浏览器已信任”；`SKIPPED`/`BLOCKED` 不得记作通过；不为过门禁放宽断言。

### 1.4 工作项（按顺序；每项完成即跑门禁并回报）

**T0 基线复跑**：不改代码，先跑 §2 的 G1 全部门禁并保存原始输出（`go test ./...`、`verify-mitm-host.ps1`、`verify-kernel-mitm-host.ps1`、`host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn`、`tool/ci_native.ps1`）；执行 `hdc list targets` 判断设备状态。任一基线不绿先报告，不进入 T1。

**T1 证书向导闭环（任务书 P3 必做）**
- 目标：MITM 页从“导出 CA”补齐为“导出 → 信任检查/说明 → 安装引导 → 移除/重置 CA”的闭环。
- 落点：`mihomo/app/ets/data/MitmApi.ets`、`MitmCertExport.ets`（或新增 `MitmCertState.ets`）、`pages/MihomoMitm.ets`，并同步镜像；仅当确需 CA 重置/指纹接口时改 `mihomo/mitm/ca.go` / `exports.go` / `napi/mitm_bridge.cpp`。
- 要求：先查证 API 26 SDK 实际可用的证书查询/安装 API 与权限；查不到可靠检测就诚实显示“无法检测/需用户确认”，禁止猜测或伪造“已信任”；重置 CA 需二次确认并说明影响（旧叶子/已装 CA 失效）；移除提供系统设置路径指引；文案不得承诺绕过 SSL Pinning。
- 验收：新增 Node 测试覆盖状态/文案/重置删除逻辑；`TYPECHECK_OK`、`MIHOMO_ENTRY_OK`、HAP 构建通过；设备手工步骤与证据写入 `DEVICE-ACCEPTANCE`（无设备标 blocked）。

**T2 设备全链验收自动化**
- 新增 `mihomo/tools/device/96-mitm-device.ps1` 并接入 `run-all.ps1` 步骤表（11 步 → 12 步，同步更新 `test/ohos_device_acceptance_test.cjs` 等断言，测试只增不减）。
- 脚本必须：无 hdc/设备/锁屏时输出明确 blocked 并退出 2；把“自动可判定项”与“需用户确认项（系统信任 CA）”分开；自动项至少覆盖：HAP 安装或 preflight 指纹、MITM 开关与白名单持久化、启动 VPN 后 `/rules` 含 `DOMAIN-SUFFIX,<host>,MITM` 且 `MATCH` 仍为末条、`/proxies` 含 `MITM`、回环端口监听、页面/记录出现一条解密交换（含脱敏头与 body 文件）、导出 JSON 字段完整（`exportedAt/record/requestBody/responseBody`）、清理 body 生效；人工项给出逐步操作与证据要求。
- 若跨进程导致 UI 进程读不到扩展进程记录，先如实记录限制并设计可判定的替代路径（深链/页面自动化、controller/NAPI 查询），不得用主机结果替代设备结论。
- 验收：`test_device_scripts.ps1` 覆盖无设备 blocked；有设备时 `run-all.ps1 -InstallHap -RunHap` 输出 `RUN_ALL_PASSED`，证据落 `mihomo/build/device-evidence/<timestamp>-run-all/`。

**T3 能力补齐（独立交付，逐项按 §2.4 验收；默认按 T3.1→T3.6 顺序，取舍先向用户确认）**
- T3.1 HTTP/2 解密：TLS 协商 `h2`/`http/1.1`；h2 下白名单/盲隧道、脚本钩子（头部阶段/`requires-body`）、Rewrite/Block/Map Local 顺序与 HTTP/1.1 一致；处理多路复用、流关闭、GOAWAY、RST_STREAM、流控与 body 上限；不支持 h2 的源站回退 h1；优先用标准库 `net/http` 自动 HTTP/2（当前工具链 go1.23.11，模块仅依赖 bridge/goja），确需 `golang.org/x/net/http2` 先说明体积/构建影响并获确认；QUIC/UDP 仍走盲隧道并写明。验收：Go 测试新增 h2 用例；`verify-mitm-host.ps1` 增加 `--http2` 场景且原断言不回归；`verify-kernel-mitm-host.ps1` 不回归。
- T3.2 解密流量走上游链：可选配置把解密后的出站经指定 HTTP/SOCKS5 上游（如内核混合端口或订阅节点）转发，默认关闭保持直连；防代理环路/回环与私网滥用；失败回退与记录明确。验收：Go 测试覆盖经上游成功/失败；主机 E2E 用本地双跳证明出口经上游；配置文档更新。
- T3.3 白名单热更新：修改白名单后无需重启 VPN 即生效（代理 allow 列表 + 内核路由原子更新，失败回滚旧值），与 `MitmRestore.ets` / `MitmOwnership.ets` 兼容；验收：Node 单测 + `verify-hot-reload-host.ps1` 扩展断言。
- T3.4 K22 所有权收敛：页面能停止扩展进程持有的监听（或明确只读并给出重启 VPN 指引），跨进程状态一致；验收：更新 `test/ohos_mitm_ownership_test.cjs` 与设备步骤。
- T3.5 迁移余项：对 block 响应屏蔽、rewrite 的 header/body/query 操作、breakpoint、crypto 逐项“实现（Go E2E + 清单）或显式降级（`unsupported` 逐条报告 + `LegacyRules` 断言）”，不得静默丢弃。
- T3.6 导出接系统分享面板（失败回退私有目录），Node 测试覆盖。

**T4 文档对账**
- 更新 `mihomo/docs/MITM-PLAN.md`、`mihomo/docs/TASK-BOOK-STATUS.md`（矩阵行与证据）、`mihomo/docs/KNOWN-ISSUES-20261217.md`（K22/K25/K26/K34 设备侧）、`mihomo/docs/OPEN-ITEMS-20261218.md`、`mihomo/docs/DEVICE-ACCEPTANCE-20261217.md`、`review.md` 追加本轮、`docs/README.md`；触及 `docs/ohos-surge-compat.md` 时跑 `python tool/check_surge_docs.py`。
- 所有“设备已验证/未验证/支持/不支持”表述必须与证据一致，禁止遗留过期文案。

### 1.5 工作方式

- 每个工作项：先写/更新测试（确认先失败）→ 实现 → 跑 G1 主机门禁 → 改 Go/桥时重建 `libmihomo_mitm.so` / `libmihomo_mitm_napi.so` 与 HAP → 更新文档 → 按 §2.8 模板回报。
- 构建命令：`mihomo/tools/build_mitm_so.ps1 -Release`、`mihomo/tools/build_mitm_napi.ps1`；改 ArkTS 后同步镜像；每次收尾跑 `tool/ci_native.ps1`。
- 遇到设备离线/缺 hdc/需用户授权 CA：标记 blocked，写清缺失前置与已完成的替代证据；不要停摆，也不要伪造。

---

## 2. 验收要求与标准

### 2.1 总原则

| 原则 | 要求 |
| --- | --- |
| PASS 定义 | 命令退出码 0 + 规定 marker + 证据落盘 + 文档同步 + 无红线违反，五者同时满足 |
| 证据分级 | 主机单测 < 主机 E2E/链路 < 设备真机；低级别证据不能替代高级别结论 |
| 阻塞口径 | `BLOCKED`（缺设备/锁屏/用户未授权 CA/外网不可用）与 `SKIPPED` 均不算通过，必须写明缺失项与解除方式 |
| 回归零容忍 | 既有门禁任一失败，整项不通过；不得为过门禁放宽/删除断言 |
| 测试只增不减 | 新增功能与缺陷修复必须有“修复前失败、修复后通过”的自动化用例 |
| 诚实陈述 | 无法检测的状态写“无法检测/需用户确认”，不写“已信任”；不夸大支持范围 |

### 2.2 G0 红线（一票否决）

| 编号 | 红线 | 检查方式 |
| --- | --- | --- |
| R1 | 不重写/不修改 mihomo 内核与版本 | 内核源码无改动；`mihomo/tools/check_redlines.ps1` 通过 |
| R2 | 仅回环监听、默认关闭 | 代码/配置/测试断言；监听地址仅 `127.0.0.1` |
| R3 | CA 私钥不出沙箱 | `ca.key` 0600；导出/日志/记录/JSON 中无 `PRIVATE KEY`；测试断言 |
| R4 | 上游 TLS 校验 fail-closed | `TestOriginCertificateIsVerified`、`TestStartRejectsMissingOrEmptyTrustPath` 通过；生产代码无 `InsecureSkipVerify` |
| R5 | 契约冻结 | `python tool/contract_extract.py --check`、`python tool/storage_inventory.py --check` 退出 0，计数仍为 23/44/13/51/24/118 |
| R6 | 双树镜像一致 | `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK` |
| R7 | ArkTS 安全约束 | 无 `eval`/动态 import；不读 `.sign/**` 与根 `ohos/build-profile.json5` |
| R8 | 测试不减少 | Node 通过数 ≥ 522、CTest ≥ 69；Go 用例数 ≥ 31，且只增不减 |

### 2.3 G1 主机门禁（每轮必跑）

| 编号 | 门禁 | 命令 | 通过标准 |
| --- | --- | --- | --- |
| G1.1 | Go 单测 | `cd mihomo/mitm && ../../mihomo/.tools/go/bin/go.exe test -count=1 ./...`（环境变量按 `verify-mitm-host.ps1` 顶部设置：`GOCACHE/GOTMPDIR/GOPATH/GOMODCACHE/GOTOOLCHAIN=local`） | 退出 0，输出 `ok aquascope/mitm`；用例数 ≥ 31 且新增行为各有对应用例 |
| G1.2 | 代理 E2E | `pwsh -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-mitm-host.ps1`（验收轮加 `-SoakSec 60`） | 退出 0；输出 `MITM_HOST_OK records=4 documents=4 bodies=8 soak=<n>/0`（soak 轮 n ≥ 20 且失败 0；records/documents/bodies 不低于基线，新增场景只增不减）；`MITM_HOST_SKIPPED` 不算通过 |
| G1.3 | 内核→代理链路 | `pwsh -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/verify-kernel-mitm-host.ps1`（验收轮加 `-SoakSec 60`） | 退出 0；输出 `KERNEL_MITM_HOST_OK records=<n> intercepted=<m>` 且 n == m ≥ 1，soak 失败 0（该门禁使用本地 origin，不依赖外网） |
| G1.4 | 主机总验收 | `pwsh -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn` | 退出 0；输出 `HOST_ACCEPTANCE <n>/<n> passed`（基线 8/8；新增步骤时分母同步增加）；`summary.json` 落盘 `build/device-evidence/host-acceptance-<ts>/` |
| G1.5 | 全量 CI | `pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1` | 退出 0；输出 `CI_TOTAL`；Node 通过 ≥ 522；CTest 69/69；`COMPAT_OK ... warnings=0`；`MIHOMO_HAP_OK` ×2；audit `blocking: 0`、`contract_mismatch 0`、`unverified` 不高于 11（不得新增未验证契约项） |
| G1.6 | 镜像/类型/文档 | `python tool/check_mihomo_entry.py`；`pwsh mihomo/tools/typecheck_arkts.ps1`；触及 surge/验收文档时加 `python tool/check_surge_docs.py`、`python tool/check_acceptance_doc.py` | `MIHOMO_ENTRY_OK`；`TYPECHECK_OK`；脚本退出 0 |
| G1.7 | 原生产物（改 Go/桥时） | `pwsh mihomo/tools/build_mitm_so.ps1 -Release`；`pwsh mihomo/tools/build_mitm_napi.ps1` | 输出 `BUILD_MITM_SO_OK mode=... bytes=... sha256=...`；NAPI 校验无 FAIL；随后 HAP 重建通过 |

### 2.4 G2 分项验收标准

| 工作项 | 必须满足 | 证据 | 不通过情形（示例） |
| --- | --- | --- | --- |
| T0 基线 | 各门禁原始输出与设备状态已记录；基线红项先报告 | 命令输出摘录/日志路径 | 基线未跑就改代码；基线失败被忽略 |
| T1 证书向导 | 导出/状态/安装引导/移除指引/重置（二次确认）页面全部可达；状态不造假；重置后旧 CA 文件消失且新指纹变化 | Node 用例、HAP 指纹、页面文案、设备 blocked 记录 | 无检测依据显示“已信任”；重置无确认；导出私钥 |
| T2 设备脚本 | 新脚本接入 run-all；无设备 blocked 退出 2；有设备 `RUN_ALL_PASSED`；自动项与人工项分离 | `test_device_scripts.ps1` 输出、证据目录（log/summary/截图） | 跳过 MITM 步骤；把 blocked 记 pass；用主机证据替代设备结论；只测端口不测内核规则 |
| T3.1 HTTP/2 | h2 用例覆盖：解密抓包+脱敏、请求/响应钩子、requires-body、rewrite/block/map、非白名单盲隧道、GOAWAY/RST/大 body 截断；`verify-mitm-host.ps1` 有 `--http2` 场景且全绿；h1 原断言不回归；文档写明 QUIC 不支持 | Go 用例清单、E2E 输出、链路 soak 0 失败 | 只改 ALPN 不处理流生命周期；h2 下顺序与 h1 不一致；新增未声明依赖 |
| T3.2 上游链 | 默认关闭行为不变；开启后本地双跳 E2E 证明出口经上游；上游失败回 502 + 记录 error 且不静默直连；有防环路用例 | Go 用例、E2E 输出、配置文档 | 默认行为改变；失败静默直连；可被用作任意转发/内网探测 |
| T3.3 白名单热更新 | 改白名单后不重启 VPN 生效；失败回滚旧值；与 MitmRestore 兼容 | Node 单测、`verify-hot-reload-host.ps1` 输出 | 需重启才生效；热更新失败后旧规则丢失 |
| T3.4 K22 所有权 | 页面可停止扩展监听（或只读降级有 UI 文案与文档）；失败时不请求隧道 | 更新后的 ownership 用例、设备步骤 | 页面与扩展互相抢端口；降级未告知用户 |
| T3.5 迁移余项 | 每项要么实现并有 Go E2E/单测，要么 `unsupported` 逐条报告并有测试断言；文档列明 | Go 用例、`LegacyRules` 用例、文档 | 静默丢弃；报告与实现不符 |
| T3.6 导出分享 | 分享成功/取消/失败三路径有测试；失败回退私有目录路径不变 | Node 用例 | 失败无提示；路径回退破坏既有导出 |
| T4 文档 | 文档与代码/证据一致；门禁复跑通过 | diff、文档检查脚本退出 0 | 过期文案；引用不存在的证据路径 |

### 2.5 G3 设备验收标准（真机）

环境：设备 `5MT0226331013880`，包名 `com.aquascope.app`，Debug HAP；`hdc list targets` 非空且已解锁。

| 步骤 | 操作 | 通过标准 |
| --- | --- | --- |
| D1 | 构建/安装当前 Debug HAP，记录 size/sha256 | `INSTALL_OK`；指纹写入证据 |
| D2 | 打开 MITM 页（深链 `hdc shell "aa start -b com.aquascope.app -a EntryAbility -U aquascope://mitm"`），导出 CA 到用户目录 | 页面可达；导出返回 URI 且文件存在 |
| D3 | 用户在 设置 → 隐私和安全 → 证书与凭据 → CA 证书 → 用户 导入 | 用户确认/截图；应用不静默安装 |
| D4 | 白名单加入测试域名，开启 MITM，启动 VPN | `/rules` 含 `DOMAIN-SUFFIX,<host>,MITM` 且 `MATCH` 为末条；`/proxies` 含 `MITM`；扩展进程回环端口监听 |
| D5 | 浏览器或应用内访问 `https://example.com` | 出现解密记录：method/path/status/字节数；`Authorization`/`Cookie` 等敏感头为 `***`；请求/响应 body 可预览 |
| D6 | 导出选中记录 | JSON 字段完整（`exportedAt/record/requestBody/responseBody`）；body 截断 ≤ 512 KiB；无 `PRIVATE KEY` |
| D7 | 清理 body（保留 N 条） | 旧 body 文件被删；保留条数符合预期 |
| D8 | 停止 VPN | 回环端口释放；重启后开关/白名单保持 |
| D9 | 若浏览器拒绝用户 CA | 如实记录“仅应用内生效/浏览器不信任”，据此修订 P3 #5 范围表述，不得写成全链通过 |

**判定**：D1–D8 全过且有证据才可写“设备全链通过”；D3 未获用户授权导致 D5 失败时，整项记 `BLOCKED`，已通过的自动项单独标注，不合并成“通过”。

### 2.6 证据规范

- 主机：`build/device-evidence/host-acceptance-<ts>/`（`summary.json` + 每步日志）；MITM E2E 输出 `build/tmp/mitm-host.out`；日志保留原始输出。
- 设备：`mihomo/build/device-evidence/<ts>-run-all/`（`summary.json`、每步 log、截图 `*.jpeg`、导出 JSON 副本）。
- 每份证据必须能回答：命令、退出码、关键 marker、时间、HAP sha256、设备序列号、结论（pass/fail/blocked）。
- 不得用临时拼凑文本或手工改写内容充当证据；文档引用的证据路径必须真实存在。

### 2.7 判定规则

| 结论 | 条件 |
| --- | --- |
| PASS | 全部门禁满足 + 红线未违反 + 文档同步 |
| BLOCKED | 仅因外部前置缺失（无设备、锁屏、用户未授权 CA、外网不可用导致 `MITM_HOST_SKIPPED`）；写明缺失项与解除方式，不计入通过率 |
| FAIL | 断言失败、marker 缺失、退出码非 0、测试减少、契约计数变化、文档与代码矛盾 |
| 外网不可用 | 先重试；仍不可用标 blocked，并保留不依赖外网的门禁（`verify-kernel-mitm-host.ps1`）结果 |
| 统计口径 | 主机证据与设备证据分开统计；报告首行写“主机通过 X 项 / 设备通过 Y 项 / 阻塞 Z 项” |

### 2.8 交付回报模板

```text
## MITM 续作回报（<日期>）
- 基线：commit <hash> + 工作区状态；设备：<序列号/离线>
- 本轮范围：T?
- 结论：主机通过 X 项 / 设备通过 Y 项 / 阻塞 Z 项
### 变更
- <文件>：<改了什么，为什么>
### 验收结果
| 门禁 | 命令 | 退出码 | 关键输出 | 结论 |
| --- | --- | --- | --- | --- |
### 证据
- <路径>
### 设备验证
- 已验：<步骤/证据>；未验/阻塞：<原因与解除条件>
### 已知边界与风险
- ...
### 下一步
- ...
```

### 2.9 非目标（本任务不做）

- 不重写/升级 mihomo 内核，不改 gVisor/TUN。
- 不做 SSL Pinning 绕过或相关承诺。
- 不做 HTTP/3/QUIC 解密（UDP 不过 HTTP 代理；保持盲隧道并文档说明）。
- 不静默安装 CA，不申请系统签名/特权安装。
- 不重构旧 C++ 抓包栈（路线 A3 另行处理）。
- 不修改 23/44/13/51/24/118 契约计数。
- 不发布 1.1.0、不打 tag、不推送（除非用户另行批准）。
