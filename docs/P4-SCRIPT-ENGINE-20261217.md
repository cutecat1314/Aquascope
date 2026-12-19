# P4 脚本引擎与 cron：goja 落地实测

> 阶段：P4（声明解析 + cron + goja 执行引擎契约）
> 日期：2026-12-17
> 依据：任务书 P4 九项任务。
> **2026-12-18 12:30 更新**：MITM（验收第 1 条前置）已按后续决策落地为独立代理 `mihomo/mitm`（见 `mihomo/docs/MITM-PLAN.md` §9/§10），`http-request`/`http-response` 钩子与模块 `[Script]` 均已接线。本文件保留 2026-12-17 各批次当时的记录，下文 §3、§6、§10 中「未接流量/尚未接线」是当时状态；当前状态以 `mihomo/docs/OPEN-ITEMS-20261218.md`、`mihomo/docs/KNOWN-ISSUES-20261217.md`、`mihomo/docs/TASK-BOOK-STATUS.md` 为准。

## 1. goja 依赖：从“阻塞”到“落地”

第一批结论是“无缓存、离线无法拉取”，因此只交付了声明解析与 cron。本轮先做连通性验证，再决定是否动内核依赖：

| 检查 | 命令 | 结果 |
|---|---|---|
| 代理连通 | `go list -m -versions github.com/dop251/goja`（GOPROXY=https://goproxy.cn） | 返回版本列表（默认 proxy.golang.org 不通） |
| 最终版本 pin | `go get github.com/dop251/goja@v0.0.0-20230806174421-c933cf95e127` | 成功；该版本 `GoVersion 1.16`，兼容 go1.23.11 |
| 依赖进入位置 | `mihomo/core/mihomo-bridge/go.mod` / `go.sum` | 内核仓库子模块拥有该依赖；`mihomo/.tools/src/mihomo`（上游源码副本）保持纯净，后续内核升级不冲突 |

依赖缓存在 `mihomo/.tools/gopath/pkg/mod`（工作区），构建不再需要网络；HAP 构建不依赖 `.tools`，Go 产物是 `libmihomo.so`。

## 2. 执行引擎（内核侧）

`mihomo/core/mihomo-bridge/script/engine.go`（+ `engine_test.go`）：

| 契约 | 行为 |
|---|---|
| `$request` | `{url,method,headers,body,bodyBytes}`；`bodyBytes` 为 bytes 视图，`String($request.body)`/`$request.body.toString()` 给文本 |
| `$response` | `{statusCode,status,headers,body,bodyBytes}`；request phase 为空对象 |
| `$done()` | 无参=透传；对象=改写；`requires-body` 且无 body、或 body 超 `max-size` 时直接 skipped |
| `$done` 契约 | 未调用（含同步跑完未调用）→ `error`；非对象 → `error`；二次调用取首次结果 |
| `$httpClient` | get/post/put/delete/head/options/patch，回调 `(err,resp,body)`；跨 goja 边界传递参数时首槽必须是 `undefined`（this 槽，见 §5 教训） |
| `$persistentStore` | PersistentRead/PersistentWrite → `MihomoScriptStore` |
| `$notification` | Notify → UI 侧能力（未接通知管理器时 Nop） |
| `$script` | name/startTime/type（request/response/cron） |
| 限制 | 超时默认 **1000ms**（vm.Interrupt）、`max-size` 默认 256KiB、硬上限 8MiB、`console.log/info/warn/error` 进决定。Logs |
| Host 注入 | `Host` 接口（HTTP/PersistentRead/PersistentWrite/Notify）；NAPI `scriptExec` 走 `NopHost`（`$httpClient` 禁用），避免试跑绕过代理；`MemHost` 供测试/后续 cron 使用 |

## 3. NAPI 链路

| 层 | 改动 |
|---|---|
| C ABI | `//export mihomo_script_exec`（`main.go`），nil 入参返回 error JSON，错误统一 JSON |
| NAPI | `mihomo/bridge/napi/mihomo_bridge.cpp` 新增可选符号 `mihomo_script_exec`（dlsym 失败自动禁用，不破坏旧 so）与 `KernelScriptExec`；kFunctions 增 `scriptExec` |
| d.ts / stub | `types/libmihomo_napi/index.d.ts` 与 `arkts_stubs.d.ts` 增 `scriptExec(string): string` |
| ArkTS | `mihomo/app/ets/core/MihomoBridge.ets` 增 `scriptExec(input)`；当时仅隔离试跑通道，2026-12-18 起已接流量（MITM 代理通过它执行 `http-request`/`http-response` 钩子） |

## 4. 体积实测（任务书要求）

| 产物 | 之前 | 现在 | 增量 |
|---|---|---|---|
| `libmihomo.so` Release | 64,290,912 | 81,693,984 | +17,403,072（+27.1%） |
| `libmihomo.so` Debug | 71,284,328 | 91,698,288 | +20,413,960 |
| `libmihomo_napi.so` | 28,400 | 29,720 | +1,320 |
| HAP Debug | 81,585,772 | 99,087,122 | +17.5MB |
| HAP Release | 75,549,901 | 93,213,803 | +17.66MB |

归因实验：最小 goja 程序（`go build -trimpath`，仅 goja+fmt）= **12,756,992 B**，即 17MB 主要来自 goja 运行时本体（Go runtime + goja + regexp2 等），不是构建配置错误。任务书预期“+1~3MB”与实测不符，按实测记录。

**这是需要决策的体积债**：Release HAP 从 75MB 涨到 93MB。可选方案：
1. **独立 `.so`**（`libmihomo_script.so`）只在脚本功能开启时加载——需要 NAPI 侧做二次 dlopen 与 ABI 分离，约 0.5~1 天；
2. **build tag**（`//go:build with_script_engine`）——默认内核不含引擎，调试/功能构建单独带 tag；实现更快但要维护两套产物；
3. 接受现状（体积换功能），等 MITM 与脚本真实接线后按用户判断再优化。

## 5. 验证

- `go test ./script/`：**23 个测试函数全过，0.090s**（passthrough、URL/method/body/headers 改写、合成 response、requires-body 跳过、max-size、硬上限、超时、缺 $done、语法错误、非对象、二次 done、persistentStore、httpClient 回调、通知/日志、Execute JSON、坏 phase、空脚本、response phase）。
- `mihomo/tools/build_napi.ps1`：`NAPI_OK`，so 29,720 B。
- `mihomo/core/build_so.ps1 -Release`：`VERIFY_SO_OK`（9 个必需符号、`v1.19.35`、无 libc++/libc 之外 DT_NEEDED）。
- `ohos/build-native.ps1 -Configuration Debug`：`MIHOMO_HAP_OK`；`check_mihomo_entry.py`：`MIHOMO_ENTRY_OK`；`typecheck_arkts.ps1`：`TYPECHECK_OK`（仅 TS28014 @ohos.net.socket 既有提示）。
- 全量 CI（`tool/ci_native.ps1`）：EXIT=0，`CI_TOTAL 69.88s`；Node **309/309**、CTest **69/69**、`COMPAT_OK warnings=0`、Debug+Release HAP OK、audit `blocking: 0`。
- 产物：HAP Debug 99,087,122 B `78A2AB9A7C06B796…`；Release 93,213,803 B `59146F03D0E36F15…`；HAP 内 `libmihomo.so` 81,693,792 `52276365…`；`libmihomo_napi.so` 17,752 `c5BDF12F…`。

### 5.1 教训（已修）

goja `Callable` 的第一个参数是 **this**，不是 err。曾把回调写成 `cb(resp, body)`，测试暴露 `resp=body字符串、body=undefined`；正确形式是 `cb(Undefined, err, respObj, body)`。这类错误只有契约测试（而不是编译）能抓到，因此 23 个用例是必要的。

## 6. 边界与后续

- ~~**未接流量**：`scriptExec` 只是隔离试跑通道；`http-request/http-response` 钩子需要 MITM（决策已延后），任务书 P4 验收第 1 条（HTTPS body 改写）仍阻塞。~~ → **2026-12-18 已接**：`http-request`/`http-response` 钩子由 `mihomo/mitm` 通过 `scriptExec` 执行，`body` 改写已主机验证（`MITM_HOST_OK`，`mihomo/docs/MITM-PLAN.md` §9/§10）；远程 `script-path` 已于 2026-12-18 14:5x 支持（`ScriptRemote.ets`，仅 https，下载到 `script-cache/`，失败回退缓存）。
- **cron 执行**已接引擎（见 §7）：本地脚本读取 → `scriptExec` → 结果回显；远程 `script-path` 已由 `ScriptRemote.ets` 支持（仅 https，本地缓存，失败回退）。
- **设备 `[Empty]`**（2026-12-17 12:53 复核）：无可执行实机验证；Go 契约测试与 CI 是当前全部证据。
- 未提交、未推送；HAP 与内核产物在 `build/`/`mihomo/build/`，不进入源码改动。

## 7. cron → 引擎执行链路（第三批）

第二批只做了引擎本体，cron 触发仍是“打 controller 证明链路”。第三批把执行接通：

| 层 | 改动 |
|---|---|
| 引擎 | `Execute` 增 `type=request/response/cron` 与 `store` 输入；`RunCron` 允许不调用 `$done`（Surge cron 语义）；`Decision` 增 `storeUpdates` |
| NAPI | `ExecuteJSON`：按输入 `store` 播种 `MemHost`，把脚本写入的 key 以 `storeUpdates` 回传；`main.go` 改调它，ABI 不变 |
| ArkTS | `script/ScriptRun.ets`：`buildScriptInput`/`parseScriptOutcome`/`resolveScriptPath`/`runScript`、`DeviceScriptIo`（`fs.readTextSync`）、`ScriptStore`（`@kit.ArkData` preferences，键 `kv`） |
| 页面 | `pages/MihomoScripts.ets`：cron 触发读本地脚本执行，显示 kind/logs/错误；`$persistentStore` 项数；手动“执行下一个 cron”；不再用 controller 探测冒充执行 |

边界：

- `script-path` 相对 `<kernelHome>/`（即 `<filesDir>/mihomo/`），`/` 开头为绝对路径；`https://` 由 `ScriptRemote.ets` 下载到 `script-cache/`（失败回退缓存，无缓存则报错），`http://` 明确报错不静默失败。
- `$httpClient` 仍禁用（试跑通道 NopHost 语义）：脚本若调用会得到“httpClient disabled”错误，而不是绕过隧道发请求。
- `$persistentStore` 经 preferences 往返；脚本失败时已发生的写入仍会回传并落盘（与 Surge 一致：副作用不因结尾错误撤销）。
- cron 页面执行是同步调用 NAPI，超时由引擎 1000ms 上限保护；大脚本读取本身没有额外大小上限（后续可加）。

验证：

- `go test ./script/`：**26/26**（新增 cron 无 `$done`、cron store 往返、cron 抛错）。
- `test/ohos_mihomo_script_run_test.cjs`：**9/9**（输入序列化、store 合并、结果解析、路径解析、读文件失败、远程拒绝、执行器失败、error 决策）。
- 全量 CI：`CI_TOTAL 69.99s`，Node **318/318**、CTest **69/69**、`COMPAT_OK warnings=0`、Debug+Release HAP OK、audit `blocking: 0`。
- 产物：`libmihomo.so` 81,706,400 `9A84DE32…`；HAP Debug 99,128,814 `7F748858…`、Release 93,234,132 `89E5C7D6…`。

## 8. 体积方案 B：按需下载脚本引擎（2026-12-17 14:05–14:30）

> 2026-12-18 15:2x 更新：**发布形态改为内置引擎**——`libmihomo_script.so` 随 HAP 打进 `resources/rawfile/engine/`，扩展进程启动宿主时自动安装；HTTPS+SHA-256 下载保留为更新路径。原因：正式托管地址始终未定，而离线可用是硬需求。体积代价：两个 HAP 各 +13.65 MB（见 §8.6）。

### 8.1 结论

Release HAP 从 **93.2 MB 回到 75.7 MB**（-17.5 MB）；goja 只存在于独立 `libmihomo_script.so`（9.6 MB），首次使用脚本时由页面下载、SHA-256 校验后交给内核 `dlopen`。内核 `libmihomo.so` 只剩 64.3 MB（不含 goja）。

### 8.2 结构

| 层 | 变化 |
|---|---|
| 构建 | `mihomo/core/build_so.ps1` 同时产 `libmihomo.so`（无 goja）与 `libmihomo_script.so`（goja）；后者不复制进 `ohos/entry/libs`，但自 2026-12-18 15:2x 起自动复制到 `ohos/entry/src/main/resources/rawfile/engine/` 并随 HAP 打包 |
| 引擎 | 新包 `core/mihomo-bridge/scriptengine`：导出 `MihomoScriptExecJSON` / `MihomoScriptFreeString` 两个 C 符号 |
| 内核 | `mihomo_script_exec` 改为路由；新增 `mihomo_script_install(path)`：`dlopen` + `dlsym`，失败返回 `mihomo_last_error` |
| NAPI | `mihomo_bridge.cpp` 新增 `scriptInstall`；`index.d.ts` / stubs 同步 |
| ArkTS | `script/ScriptEngine.ets`：HTTPS 下载（`expectDataType=ARRAY_BUFFER`）→ `cryptoFramework` SHA-256 → 写 `<filesDir>/engine/libmihomo_script.so` → `scriptInstall`；另新增 `installBundledEngine`（读 rawfile 后同样写/装）与 `DeviceBundledEngineIo`；页面加“下载并安装引擎”与“安装内置引擎”两个按钮 |
| 页面 | 引擎未安装时 cron 执行直接报“先安装引擎”，不伪造执行 |

### 8.3 安全边界

- 只接受 `https://`，不做明文 HTTP；
- SHA-256 必须为 64 位十六进制，校验不过不落盘、不装载；
- 落盘位置为应用私有目录，不写系统目录、不改 `libs`；
- 引擎路径与哈希由用户显式提供（正式托管地址待定），不做“任意 URL 静默安装”。

### 8.4 实测

| 产物 | 方案 A（内置） | 方案 B（按需） |
|---|---|---|
| `libmihomo.so` Release | 81,706,400 | **64,301,536** `FD7141BC…` |
| `libmihomo_script.so` | — | **9,639,200** `3A6B8A01…`（不入 HAP） |
| `libmihomo_napi.so` | 17,752 | **31,496** `900804C7…` |
| Release HAP | 93,234,132 | **75,696,927** `DB3717445C25A74B71FDC70134481E5E8AD42622FA8223943A1FCAE5E840EBD4` |
| Debug HAP | 99,128,814 | **81,617,476** `C1AFE5A461B22B4C725AE955EAEC72780923397C746A5FF7A2FF365487DBA910` |

门禁：`VERIFY_SO_OK`（内核 9 符号）、引擎 `machine=arm64 exports=MihomoScriptExecJSON,MihomoScriptFreeString`、`check_mihomo_entry.py` MIHOMO_ENTRY_OK、`typecheck_arkts.ps1` TYPECHECK_OK（27 文件）、`check_contracts.ps1` CONTRACTS_OK 94、`build_napi.ps1` BUILD_NAPI_OK 31,496 B、全量 CI EXIT=0：**CI_TOTAL 69.45s**、Node **326/326**、CTest **69/69**、`COMPAT_OK warnings=0`、双 HAP OK、audit `blocking: 0`。HAP 清单确认无 `libmihomo_script.so`。

### 8.5 已知风险

- **双 Go runtime**：内核与引擎各带一份 Go runtime，同进程 `dlopen` 在 HarmonyOS 上未经真机验证；若加载崩溃，退路是改“引擎进程外执行”或改方案 A 但按需释放。设备恢复后必须先跑一次安装+执行链路。
- **托管缺失（已由内置解决）**：正式下载地址仍未定，但 HAP 已内置引擎，离线可直接用；下载入口仅作版本更新，仍需用户显式填 URL 与 SHA-256。
- **引擎体积**：9.6 MB 仍含 goja + 标准库；如后续嫌大，可对引擎单独做 `-trimpath`/裁剪正则，但当前已满足“主包不再膨胀”。

### 8.6 内置引擎落地（2026-12-18 15:00–15:25）

| 位置 | 改动 |
| --- | --- |
| `mihomo/app/ets/script/ScriptEngine.ets` | `BUNDLED_ENGINE_PATH = 'engine/libmihomo_script.so'`；`EngineResourceIo{readBundled,write,install}`、`writeEngineFile`、`loadEngine`、`installBundledEngine(io,filesDir)`、`DeviceBundledEngineIo`（`resourceManager.getRawFileContent` → 复制 buffer）；`readBundled` 的 SDK 调用包 try/catch 后原样抛出 |
| `mihomo/app/ets/vpn/MihomoVpnAbility.ets` | `ensureBundledEngine()`：宿主启动前若引擎不存在则安装（失败只 warn，不影响隧道） |
| `mihomo/app/ets/pages/MihomoScripts.ets` | 新增“安装内置引擎”按钮与 `installingBundled` 状态；安装期间两个按钮互斥禁用 |
| `mihomo/core/build_so.ps1` | 引擎构建后自动 `Copy-Item` 到 `ohos/entry/src/main/resources/rawfile/engine/`，并打印 `ARTIFACT packaged` |
| `tool/check_mihomo_entry.py` | entry 校验引擎文件存在且 >1 MiB；HAP 校验条目存在、>1 MiB、含 `MihomoScriptExecJSON`/`MihomoScriptFreeString` |
| `tool/check_hap_contents.ps1` | `-ExpectNativeOnly` 必需条目增加 `resources/rawfile/engine/libmihomo_script.so` |
| 测试 | `test/ohos_mihomo_script_engine_test.cjs` 11/11（新增 3 条：路径常量、成功顺序、空/读失败/写失败/装载失败）；`arkts_stubs.d.ts` 补 `canIUse`、`SuppressWarnings`、`connection`、`certManager` 声明后 `TYPECHECK_OK` |

证据 `build/logs/r108-ci.log`：`CI_EXIT=0`、`blocking: 0`、`CI_TOTAL 76.96s`、node **519 pass / 0 fail**、`MIHOMO_HAP_OK`×2、
`COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0 native=8`；ArkTS `WARN File` 4 行（仅剩 2 条 NAPI 模块未验证提示）。
HAP 内含 `resources/rawfile/engine/libmihomo_script.so` 13,654,144 B。Debug HAP **109,231,398 B / sha256 19750A8D2BFAC08B1C106A2E6A684291971D9D6648501C3CE28AD3B53D980519**；
Release **102,994,210 B / sha256 D93063E804B795D3320D5B4D528C75CDEE5685D15FC94D56A2DD1051242EDF79**（均未安装，设备 `5MT0226331013880` Offline）。

边界：内置引擎解决“开箱可用”，但版本升级仍靠下载；`libmihomo_script.so` 13.65 MB 使 HAP 相对方案 B 回涨（Release 89.3→103.0 MB）。

## 9. `$httpClient` 只通本机 external-controller（2026-12-17 17:00–17:10）

任务书 P4 要求“cron 脚本能定时触发并成功调用 API 切换节点”。此前 `ExecuteJSON` 用 `MemHost`
（HTTP 禁用），cron 只能读写 `$persistentStore`，验收项无法成立。本批把 `$httpClient` 从“禁用”改为
**仅回环 controller** 的真实客户端：

| 位置 | 改动 |
| --- | --- |
| `mihomo/core/mihomo-bridge/script/controller_host.go` | 新增 `ControllerHost`：只接受与 `base` 完全相同的 `http://127.0.0.1:<port>` origin；方法白名单；请求体 1 MiB 上限；8 s 超时；禁止重定向；`secret` 非空时自动补 `Authorization: Bearer` |
| `.../script/engine.go` | `ExecuteJSON` 输入增加 `controllerPort`/`secret`；两者齐备才用 `ControllerHost`，否则仍是 `MemHost`（禁用）。`$persistentStore` 读写照旧 |
| `mihomo/app/ets/script/ScriptRun.ets` | `ControllerAccess{port,secret}`；`buildScriptInput` 仅在 port>0 且 secret 非空时写入两个字段 |
| `mihomo/app/ets/pages/MihomoScripts.ets` | cron 触发时 `loadStoredSecret(ctx)` 取 secret，以 `{port:9090,secret}` 执行脚本 |

为什么限制回环而不是像 Surge 一样开放任意外网：引擎跑在 App 进程内，开放任意外网等于绕过 VPN 隧道直连，
既违背“流量都走内核”的产品语义，也给脚本提供隐蔽外发通道。限制到本机 controller 后，脚本能做的
就是用户本来就能在 App/ MCP 里做的 REST 操作（切节点、读配置、断连接）。

验证（主机，Go）：

- `go test ./script/ -run 'TestControllerHost|TestExecuteJSON'`：4 条新用例全过——外域/异端口/非回环基址拒绝；
  `PUT /proxies/Proxy` 收到 `Authorization: Bearer` 与原始 body 并回 204；cron 脚本经 `ExecuteJSON` 把 `204`
  写入 `$persistentStore`；未传 secret 时 `$httpClient` 仍返回 `denied`。
- Node：`test/ohos_mihomo_script_run_test.cjs` 10/10（新增 2 条：带/不带 controller 字段的输入序列化）。
- 构建与全量门禁：`ohos/build-native.ps1 -Configuration Debug` 成功；`tool/ci_native.ps1` EXIT=0：**CI_TOTAL 70.66s**、
  Node **346/346**、CTest **69/69**、`COMPAT_OK warnings=0`、双 HAP OK、audit `blocking: 0`；Debug HAP
  81,629,417 B sha256 `0BC7A5EB…271EAA`；日志 `build/logs/p4-httpclient-ci.log`。

边界：真机仍需验证“cron 触发 → 引擎拿 secret → 调 9090”整链（依赖设备与 VPN 已启动）；
`http-request`/`http-response` 内核钩子与 MITM 仍按既定决策延后，本批不碰。

## 10. 插件包（Surge module）：导入、存储、启停、更新、来源校验（2026-12-17 17:12–17:20）

任务书 P4 第 7 项要求“插件包支持启停、更新、来源校验”。内核不消费 `.sgmodule`，且 `[Script]`
的 `script-path` 需要取远程 JS、`http-request` 钩子需要 MITM，所以本批只交付**管理面**，
执行面明确标注未接线：

> 2026-12-18 更新：模块 `[Script]` 的 `http-request`/`http-response`、`[URL Rewrite]`、`[MITM]` hostname、`[Rule]`、`[DNS]`、`[Host]` 均已接线（`[Host]` 16:00 起并入配置 `hosts:`，由内核 `withHosts` 在查询前应答，见 `KNOWN-ISSUES` K36）（`mihomo/docs/MITM-PLAN.md` §9/§10、`mihomo/docs/TASK-BOOK-STATUS.md` P4 #7/#8）；`[Script]` 的 cron/event/generic 任务类声明自 12:35 起也会下载（K31），12:46 起 cron/event 由 VPN 扩展进程的 `ScriptTaskHost` 在隧道运行期间调度/触发（K32），`generic` 仍只在脚本页手动执行。

| 位置 | 内容 |
| --- | --- |
| `mihomo/app/ets/data/ModulePackage.ets` | Surge module 文本解析：`#!name/desc/author/version` 元数据、`[Script]/[Rule]/[URL Rewrite]/[MITM]` 分节、未知节计数；`[Script]` 复用 `ScriptDecl.parseScriptLine`；`%APPEND%/%INSERT%/%EXTEND%` 主机展开；512 KiB 上限；`validateModuleSource` 只放行公开 `https://`（拒明文、凭据、回环、私网字面量）；FNV-1a 稳定 id |
| `.../data/ModuleStore.ets` | 每模块一个 `<id>.mod`（首行 TSV 头 + 原文）；`index.txt` 保序；注入 `ModuleIo` 便于主机测试；`save/load/toggle/remove/buildModuleRows` |
| `.../pages/MihomoModules.ets` | 面板页：按 URL 导入（`fetchSubscriptionText` 取文本）、粘贴导入、列表、启停、更新（同源重取，id 变化自动替换旧行）、删除；`fs` 实现 `DeviceModuleIo` |
| `main_pages.json` / `MihomoIndex.ets` | 路由 `mihomo/pages/MihomoModules` + 首页“插件包”入口 |

验证：

- Node `test/ohos_module_package_test.cjs` **10/10**：完整样例解析（元数据/脚本 2/规则 1/改写 1/MITM 2/其他 1）、
  缺 `#!name`、脚本行非法（含行号）、节外行、空/超限、`%APPEND%` 与去重、来源校验 7 种非法输入、
  id 稳定性、存储往返（启用位/计数/原文）、更新同 id 去重、删除清索引、非法体不落盘。
- 副本同步 `MIHOMO_ENTRY_OK`；`typecheck_arkts.ps1` `TYPECHECK_OK`（30 文件）；HAP 构建成功。
- 全量 CI `EXIT=0`：**CI_TOTAL 69.70s**、Node **356/356**、CTest **69/69**、`COMPAT_OK warnings=0`、双 HAP OK、
  audit `blocking: 0`；Debug HAP 81,704,871 B sha256 `AD40AF05…94801`；日志 `build/logs/p4-modules-ci.log`。

边界：

- ~~启用模块**不**注入 MITM host、不应用 `[Rule]`/`[URL Rewrite]`、不下载 `script-path`——这些要么依赖内核
  rule 生命周期，要么依赖 MITM，均未接线；页面文案明确“尚未接线”。~~（2026-12-17 当时状态；2026-12-18 已接线，见本节顶部更新与 `mihomo/docs/TASK-BOOK-STATUS.md` P4 #7/#8）
- 粘贴导入的模块没有来源，只能删除/启停，更新需要重新粘贴；URL 导入才有“更新”。
- 模块文本只做“可解析”校验，不做规则语义校验（例如 `[Rule]` 行是否被内核接受），因为内核拒绝时只会整份
  config 失败，无法归因到单行。

## 11. Windows 主机 C ABI 自检的按需引擎加载（2026-12-17 19:45）

- 现象：`mihomo/tools/bridge_host_check.ps1` 在 Windows 构建 `core/mihomo-bridge` 失败：
  `.\engine_loader.go:5:10: fatal error: dlfcn.h: No such file or directory`。
- 处理：`engine_loader.go` 加 `//go:build !windows`；新增 `engine_loader_windows.go`，用
  `syscall.NewLazyDLL` + `GetProcAddress` 加载按需引擎，并校验两个导出
  `MihomoScriptExecJSON` / `MihomoScriptFreeString`。
- 结果：`bridge_host_check.ps1` 输出 `MIHOMO_BRIDGE_HOST_OK`，`p0_check.ps1` `P0_CHECK_OK`；
  OHOS/linux 仍走 dlfcn。
- 边界：Windows 主机只跑 C ABI 生命周期与 REST 生命周期；脚本引擎 .so 是 ELF，Windows 上不加载。

## 12. 页面内 ArkWeb 第二运行时（2026-12-18 16:55，仅前台，设备未验）

- 背景：任务书 #6/#11 要求 App 侧用 ArkWeb 执行 `event`/`cron`/`generic`，并与 goja 同契约；此前按用户决策只有 goja。2026-12-18 16:5x 按用户重新选择实现「页面内 ArkWeb 运行时」：VPN 扩展进程没有 UI，Web 组件只能在 `UIAbility` 页面内，所以后台任务仍归 goja，ArkWeb 只做前台手动试跑 `generic`。
- 组成：`mihomo/app/ets/script/ScriptWeb.ets`（镜像 `ohos/entry/src/main/ets/mihomo/script/ScriptWeb.ets`）负责注入脚本文本与结果整形；`ohos/entry/src/main/resources/rawfile/web_runtime.html` 用追加 `<script>` 元素（每次包 IIFE）执行，**不使用 eval / Function 构造器 / 动态 import**；`mihomo/pages/MihomoScripts.ets` 提供 1×1 隐藏 `Web` 宿主与 `javaScriptProxy` 桥（`seed/read/write/http/notify/log/done/error`）。
- 契约：页面内复刻 `$persistentStore`、`$httpClient`（只放行 `http://127.0.0.1:<external-controller>`，PATCH 拒绝，注入 Bearer secret）、`$notification.post`、`$done`、`console`、`$event`；结果用 `webOutcomeJson` 产出与 goja 相同的 `{kind,error,logs,storeUpdates}`，由 `parseScriptOutcome` 统一解析。
- 超时：15 s 未 `$done` 由页面以空结果完成并记录错误；同步死循环无法被 JS 定时器中断（goja 侧有执行时限，ArkWeb 无等价机制）。
- 测试：`test/ohos_script_web_runtime_test.cjs` 7/7；主机 CI r118（`build/logs/r118-ci.log`）node 532 pass / 0 fail、CTest 69/69。
- 边界：页面必须打开；关闭页面即停止；`javaScriptProxy` 同步回调、`onPageEnd` 时序、WebView 权限与 goja/ArkWeb 语义差异均未在真机验证（`KNOWN-ISSUES-20261217.md` K37）。
