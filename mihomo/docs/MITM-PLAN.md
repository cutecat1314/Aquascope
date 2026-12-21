# MITM 抓包与报文改写（P3 L3 / P4 #9）

状态：**主机全面验证通过（含 HTTP/2、上游链、白名单热更新、证书向导、导出分享）；设备全链待真机验收**（2026-12-19 更新，见 §17–§25；设备 `5MT0226331013880` 离线，CA 信任需用户在系统设置授权）。

## 1. 决策与边界

- 固定内核 mihomo v1.19.35 **不提供 MITM**（源码核实为零命中），且任务书红线要求“不重写内核、固定版本”。因此 MITM 以**独立代理组件**实现：内核把命中规则的流量通过 `type: http` 出站代理交给它（`127.0.0.1:<port>`），代理终止 TLS、记录/改写报文后转发源站（默认直连；可选上游链，见 §20）。
- 代理只监听**回环地址**、默认关闭、从 VPN 扩展进程启动（与内核同进程，回环直连最稳）。未开启时对内核、流量与启动时间零影响。
- 抓包脱敏与保留策略复用原生侧既有语义：敏感请求/响应头值掩码为 `***`；body 文件按条保存；保留条数/天数由上层清理（对应 P3 连接日志的保留配置）。
- 源站侧 TLS **校验证书**：根池 = Go 系统池 + `upstreamCaPaths`（HarmonyOS 的系统 CA 目录经 `certificateManager.getCertificateStorePath({certType: CA_CERT_SYSTEM})` 传入；自签源站必须显式加入文件或目录）。没有可用根时握手报 `x509` 错误、回 502 并写入记录，不放行。
- 任务书 P4 #9 的 `requires-body` 与 HTTPS 报文改写**依赖本组件**；MITM 未上设备前该项保持 ❌。

## 2. 已实现（主机验证）

模块：`mihomo/mitm/`（Go module `aquascope/mitm`，仅标准库）。

| 文件 | 内容 |
|---|---|
| `ca.go` | ECDSA P-256 CA（CN=Aquascope MITM CA，10 年）持久化到 `caDir`（ca.crt/ca.key 0600）；按域名/IP 动态签叶子证书（1 年，缓存）。 |
| `capture.go` | 会话记录（host/method/path/status/字节数/头/body 文件/错误）；敏感头掩码；环形内存记录 200 条；body 文件 0600；按 mtime 清理。 |
| `proxy.go` | HTTP 代理：CONNECT 解密或盲隧道（`AllowHosts` 支持空=全拦/`*`/`*.suffix`/精确）；keep-alive 转发；请求/响应 body 捕获与截断（`MaxBodyBytes`，默认 1 MiB）；`Stop` 关闭监听。 |
| `exports.go` | cgo C ABI：`mitm_start/stop/status_json/recent_json/ca_path/clean_bodies/last_error/free_string`，供 NAPI 包装。 |
| `main_windows.go` | 主机 harness（`-listen/-ca/-capture/-allow/-for`），打印 READY 与 JSONL 记录，用于无设备验证。 |
| `proxy_test.go` | 5/5：解密抓包+掩码、非白名单盲隧道、body 截断、Stop 释放端口、白名单匹配。 |

主机端到端（真实 HTTPS，经代理解密）：

```text
curl -x http://127.0.0.1:8919 --ssl-no-revoke --cacert build\tmp\mitm-ca\ca.crt https://example.com
curl -x http://127.0.0.1:8919 --ssl-no-revoke --cacert build\tmp\mitm-ca\ca.crt -d 'name=alice&token=abc' https://postman-echo.com/post
```

记录：`example.com` GET 200、`Authorization: ***`；`postman-echo.com` POST 200、请求/响应 body 文件（20/356 B）、`Set-Cookie: ***`。

自动化：`mihomo/tools/verify-mitm-host.ps1` 输出 `MITM_HOST_OK records=2 bodies=3`（外网不可用时 `MITM_HOST_SKIPPED`）。

## 3. 设备集成步骤（2026-12-17 设计稿）

> 2026-12-18 更新：第 1–5 步已实现并并入 HAP（见 §7–§10）；第 6 步的实机验证仍未完成（设备 `5MT0226331013880` USB Offline，CA 信任需用户在系统设置确认）。以下保留原设计稿文字。

1. **NAPI 包装**：新增 `ohos/entry/src/main/cpp/mitm_bridge.cpp`（按模块名导出 `mitmStart/mitmStop/mitmStatusJson/mitmRecentJson/mitmCaPath/mitmCleanBodies`），`CMakeLists.txt` 链接预编译 `libmihomo_mitm.so`；`NativeBackend.d.ts` + ArkTS 侧 `MihomoMitm` 包装与参数校验。
2. **构建**：`core/build_so.ps1` 增加 `-BuildMitm`：在同一 Go 源码上用 `go build -buildmode=c-shared -trimpath` 产出 `libmihomo_mitm.so`（arm64），并拷入 `ohos/entry/libs/arm64-v8a/`；`.so` 产物保持不入库。
3. **进程内启停**：`MihomoVpnAbility.onCreate/onDestroy` 按“MITM 开启”偏好启停代理（端口默认 8899，CA 目录 `filesDir/mitm`，抓包目录 `filesDir/mitm/captures`）；状态与最近记录经 NAPI 暴露。
4. **配置注入**：MITM 开启且域名表非空时，在生效配置文本中追加 `proxies`（`Aquascope-MITM`, type http）、`proxy-groups`（select，成员 MITM/DIRECT）与规则（`DOMAIN-SUFFIX,<host>,Aquascope-MITM`）；域名表与开关走 ConfigPatch/持久化，内核重载后仍生效。
5. **页面**：新增 `MihomoMitmPage`（会话列表、请求/响应头、body 查看、域名白名单、CA 导出）。CA 导出用选择器保存到用户目录，配合系统 certmanager“从存储设备安装”。
6. **设备验证**：安装 CA → 浏览器访问 `https://example.com` → 若浏览器拒绝证书（未信任用户 CA），则 MITM 只对本应用 WebView/内置请求生效，需把 P3 #5 的范围改写为“应用内抓包”并告知用户；若信任，则记录完整浏览器 HTTPS 报文作为 P3 L3 证据。

## 4. 安全与资源

- 仅回环监听；启用时端口/CA/抓包目录可配置；停止即释放端口。
- 默认关闭；开启后仅对 `AllowHosts` 命中的域名解密，其余流量走盲隧道（不落明文）。
- 会话记录最多 200 条、body 上限 1 MiB/条，超限截断并标记；UI 提供“清理抓包”（保留最新 N 条）。
- CA 私钥 0600 存于应用沙箱；导出仅导出证书（ca.crt），不导出私钥。

## 5. 风险

| 风险 | 影响 | 处理 |
|---|---|---|
| 浏览器不信任用户安装的 CA | 只能看 CONNECT 字节数，无法看报文 | 实测后缩小范围并更新任务书状态 |
| 内核规则与代理端口约定 | 端口冲突/规则不命中 | 端口自动探测空闲、注入规则放最前 |
| 扩展进程内启动代理的开销 | 启动/内存 | 默认关闭；开启后异步启动，失败不影响内核 |
| 报文改写破坏流量 | 调试功能 | 仅调试用途、可随时关闭；改写脚本错误回退原报文 |

## 6. 后续（P4 #9 报文改写）——2026-12-17 设计稿，已落地

在代理的 `exchange` 中对命中域名执行 request/response 脚本：暂停转发 → 扩展进程内脚本引擎执行（复用 `libmihomo.so` 的 `mihomoScriptExecute`）→ 按 $request/$response 写回（URL/方法/头/body）→ 恢复转发；错误时回退原报文并记录。该链路依赖 MITM 设备集成完成。

> 2026-12-18 更新：已落地为 `mihomo/mitm/hooks.go` + `scripts.go`（经 `scriptExec` 调 goja 引擎），`http-request`/`http-response` 钩子与 `$done` 改写经主机端到端验证（`MITM_HOST_OK`，§9/§10；`docs/P4-SCRIPT-ENGINE-20261217.md`）。

## 7. 设备侧组件（2026-12-17 22:48 落地，主机编译验证）

结论：MITM 在设备上的**组件与构建链路已接通**，但“流量经内核规则进入代理”和“浏览器信任 CA”两步仍需设备验证。

### 7.1 新增组件

| 层 | 文件 | 内容 |
|---|---|---|
| C++ | `mihomo/mitm/napi/mitm_bridge.cpp` | dlopen `libmihomo_mitm.so`，导出 `start/stop/statusJson/recentJson/caPath/cleanBodies/bodyPreviewJson/lastError`，统一 `{ok,error,value}` 返回 |
| 构建 | `mihomo/tools/build_mitm_so.ps1` | arm64 c-shared（openharmony GOOS + OHOS clang），校验 ELF machine 与 9 个 `mitm_*` 导出，拒绝链接内核 |
| 构建 | `mihomo/tools/build_mitm_napi.ps1` | clang 编译桥，校验 `napi_module_register` import、`.init_array`、必须 dlopen（NEEDED 仅 libc/libc++_shared/libace_napi.z） |
| ArkTS | `mihomo/app/ets/data/MitmApi.ets` | 类型化包装 + `bodyPreviewOf`（按 `Content-Encoding` 解压、按字符集解码、字节预算 8 KiB）+ 应用私有目录配置 |
| ArkTS | `mihomo/app/ets/data/MitmRoutes.ets` | 偏好读写（`mihomo.mitm`）、域名解析、**内核配置注入**：`proxies: []` → MITM http 代理；`rules:` 后插入 `DOMAIN-SUFFIX,<host>,MITM`（前置于 MATCH） |
| ArkTS | `mihomo/app/ets/pages/MihomoMitm.ets` | 重写：开关启停代理、域名白名单、CA 路径、会话列表、请求/响应 body 预览、清理 body |
| ArkTS | `mihomo/app/ets/core/MihomoController.ets` | 启动时读偏好并在渲染后的 YAML 上注入规则（`mihomo-mitm inject applied=…`） |
| ArkTS | `mihomo/app/ets/vpn/MihomoVpnAbility.ets` | VPN 扩展启动时按偏好异步拉起代理（失败只告警，不阻塞 VPN），保证内核规则命中前端口已监听 |

### 7.2 构建产物与 HAP

```text
libmihomo_mitm.so      17,037,712 B  sha256=92443128…  (debug, arm64, exports=9)
libmihomo_mitm_napi.so     29,136 B  sha256=b83cc764…  (arm64, NEEDED: libc, libc++_shared, libace_napi.z)
```

两个 `.so` 已随 `ohos/entry/libs/arm64-v8a/` 打包；`tool/build_ohos_native.ps1 -Mode FullHap` 通过（`BUILD SUCCESSFUL`）。已知限制：链路上 `libmihomo_mitm.so` 为 6.6 MB（debug），release 关闭调试信息后预计 ~4 MB；如需减重可将其改为按需安装（与脚本引擎方案 B 相同）。

### 7.3 生效条件与边界

1. 抓包规则在**内核启动时**注入；2026-12-19 起**修改白名单**可在 VPN 运行中热更新（见 §21）：页面保存名单时写代理的 allow-list 文件（代理 500 ms 内轮询生效）并原子替换内核路由（失败回滚旧名单），无需重启 VPN；重启 VPN 仍按偏好重新注入。**订阅更新**不再需要重启：页面在更新前快照运行中的 MITM 路由，更新后按运行中状态恢复（`data/MitmRestore.ets`，见 `KNOWN-ISSUES-20261217.md` K26）——只认本应用注入的规则（proxy 为 `MITM` 且类型与 `mitmRuleLineFor` 写出的类型一致），不读偏好；运行配置没有 MITM 代理/规则或回环端口无监听时一律不恢复并提示「重启 VPN 后生效」。主机门禁第 10 步证明（`HOT_RELOAD_HOST_OK checks=62`），设备未验。
2. 注入只改两个顶层键（`proxies` 与 `rules`）：顶层 `proxies: []` 或块式列表（含订阅合并后的列表）会被扩展；**非空行内列表**（如 `proxies: [{...}]`）与**没有顶层 `proxies` 键**的文档仍拒绝并记录 `inline proxies list; template shape required` / `no proxies section`，不会破坏原配置。自带名为 `MITM` 的代理的文档同样拒绝（`already injected`）。2026-12-18 主机门禁第 9 步证明：订阅合并后的配置能注入并被内核接受（`HOT_RELOAD_HOST_OK`）。
3. 代理只解密白名单域名，其余流量保持原规则；被解密流量默认直连源站，可选配置上游链（`http://`/`https://`/`socks5://`，默认关闭，见 §20）。QUIC/UDP 不过 HTTP 代理，保持盲隧道；**不提供 HTTP/3/QUIC 解密**。
4. CA 仍需用户手动装入系统/用户证书库；**浏览器是否信任用户 CA 决定 P3 L3 的验收范围**，这一步未做，因此 P3 #5 / P4 #8 仍是“设备待验”。

### 7.4 本轮验证

- `mihomo/tools/typecheck_arkts.ps1`：`TYPECHECK_OK`（32 个非 UI 文件，含新增 `MitmApi`/`MitmRoutes`）。
- `python tool/check_mihomo_entry.py`：`MIHOMO_ENTRY_OK`（entry 副本逐字节一致）。
- `tool/build_ohos_native.ps1 -Mode FullHap -Configuration Debug`：`BUILD SUCCESSFUL`（首次失败为 `enabled` 与 `CustomComponent` 属性冲突，已改名 `proxyEnabled`）。
- 全量 CI：`CI_TOTAL 79.52s`、CTest 69/69、Node 361/361、`COMPAT_OK warnings=0`、Debug+Release HAP OK、audit `blocking: 0`。
- 主机 MITM 端到端：`MITM_HOST_OK records=2 bodies=3`（§2）。

## 8. 脚本钩子（http-request / http-response，2026-12-17 23:00–23:40）

Surge 风格的请求/响应脚本现在**在 MITM 代理内**执行（P4 #3/#9 的“MITM 流量钩子 + HTTPS 正文改写”）：

- 引擎复用：`mihomo/mitm` 直接依赖 `aquascope/bridge/scriptengine`（go.mod `require aquascope/bridge v0.0.0` + `replace => ../../core/mihomo-bridge`），与 App 内脚本引擎同一实现、同一 `$done($request)` 契约。
- 快照来源：ArkTS 在启动代理前把 `http-request/http-response` 声明导出为 `filesDir/mihomo/mitm/scripts/manifest.json`（`MitmHooks.ets`：只收这两类、32 个/16 KiB 上限、缺失脚本报错不静默、cron 不进代理）；代理 `loadScripts` 编译，无 manifest 即无钩子。
- 行为：请求钩子可改 URL/method/headers/body（`requires-body=1` 时才缓冲请求体，上限 `maxBodyBytes`）；响应钩子可改 status/headers/body；脚本返回 `{response:{...}}` 时直接合成响应。`$httpClient` 在钩子内**默认禁用**（返回明确错误，避免脚本任意出网）。
- 兼容性：`$request` 可变对象按 Surge 语义使用，但改写必须 `$done($request)`（引擎解释的是 `$done` 入参，空对象视为直通）。
- 验证：`mihomo/mitm` `go test ./...` 12/12（新增 hooks_test 7 项：改头、合成响应、响应改体、requires-body 空体跳过、禁用 httpClient 报错、无脚本直通、modifying `$request` 后 `$done({})` 仍直通）；主机 E2E `MITM_HOST_OK records=2 bodies=3`（请求加头 + 响应追加标记）。
- 设备侧：`libmihomo_mitm.so` release 13,335,424 B sha256 `12bb104d…`（含 goja，较无钩子 +6.8 MB）；`MIHOMO_HAP_OK`；`TYPECHECK_OK 33`。
- 待验：设备上“启用脚本 → 启动代理 → 抓一条白名单 HTTPS 请求”的真实链路（设备离线/CA 信任未授权）。


## 9. 模块静态声明：URL Rewrite 与 MITM hostname（2026-12-17 23:45–23:55）

- 动机：P4 #7 执行面——启用模块的 `[URL Rewrite]` / `[MITM]` 此前只在管理面解析，不进入运行链路。
- 实现：`rewrite.go` 解析 `pattern replacement [status]`（≤64 条，status 仅 300–399），`scriptSet.RewriteRequest` 首条匹配；`exchange`（HTTPS 绝对 URL）与 `forwardPlainHTTP` 在脚本钩子之前应用；带 status → 本地 302（`Location`），无 status → 改写 `req.URL/Host` 后继续 dial。
- ArkTS：`loadEnabledModuleAdditions(context)` 汇总启用模块的 rewrites/hosts；manifest 增加 `rewrites`；脚本条目补导出 `requiresBody`（此前漏掉，请求/响应脚本拿不到 body）；VPN 扩展与 MITM 页启动代理时合并模块 host 进白名单、rewrites 写快照。
- 测试：`mihomo/mitm` `go test ./...` 16/16（新增 `rewrite_test.go` 4 项：解析/应用、非法输入、302 无源站、无 status 转发）；`test/ohos_mihomo_mitm_hooks_test.cjs` 4/4（manifest rewrites + requiresBody）。
- 设备侧：release `libmihomo_mitm.so` 13,341,312 B sha256 `4eaa6905…`（含 rewrite），`MIHOMO_HAP_OK`；设备上“启用模块 → URL Rewrite 生效”仍待设备验收。


## 10. 模块 `[Script]` 提取与快照合并（2026-12-18 00:04–00:10）

- 动机：P4 #7 执行面最后一块——启用模块的 `[Script]` 声明此前只解析、不下载、不进快照。
- 下载：`ModuleScripts.ets` 在模块导入/更新后遍历 `http-request`/`http-response` 规则，把 `script-path`（绝对 https 或相对模块来源解析）下载到 `<filesDir>/mihomo/modules/<id>/scripts/script-<n>.js`（128 KiB 上限；失败逐条收集，不阻断其余脚本）。
- 合并：`MitmHooks.loadEnabledModuleAdditions` 检查本地脚本存在后合成声明行（kind/pattern/script-path/requires-body/max-size），`mergeHookDeclarations` 与用户声明合并；VPN 扩展与 MITM 页启动代理时一起写快照。
- 测试：`test/ohos_mihomo_mitm_hooks_test.cjs` 5/5（新增模块声明合并用例：2 个脚本、requiresBody、phase 正确）。
- 验证：`MIHOMO_ENTRY_OK`、`TYPECHECK_OK`、`MIHOMO_HAP_OK`（Debug 95,270,571 B sha256 `f494feee…`）、全量 CI `CI_TOTAL 78.50s`、Node 367/367、CTest 69/69、audit `blocking: 0`。
- 仍未做：模块 `[Rule]` 注入（依赖内核 rule 生命周期）、设备侧验证（设备离线）。


## 11. 主机端到端：URL Rewrite 与脚本钩子同场景验证（2026-12-18 00:13–00:15）

- `mihomo/tools/verify-mitm-host.ps1` 扩为四个场景：`example.com`（解密+Authorization 掩码+请求脚本加头+响应脚本追加标记）、`postman-echo.com` POST（请求/响应 body 落盘）、`http://rewrite302.example/abc` → 本地 302 `Location: https://example.com/abc`、`https://rewritefwd.example/` → 改写为 `example.com` 后转发 200。
- 结果：`MITM_HOST_OK records=4 bodies=4`；302 场景断言 `Location` 头，转发场景断言 `example.com` 记录数 ≥ 2，脚本场景断言 `X-Hook: yes` 与响应标记。
- 含义：`rewrite.go` 的“302 / 改目标继续转发”两条路径与脚本钩子在同一进程内共存、顺序正确（rewrite 先于 request hook），设备侧只需验证打包与 CA 信任。


## 12. CA 导出（文档选择器）与安装路径（2026-12-18 00:25）

- 代理 CA 位于应用沙箱 `filesDir/mitm/ca/ca.pem`，系统证书管理器的“从存储设备安装”无法浏览应用沙箱。新增 `data/MitmCertExport.ets`：用 `@ohos.file.picker` 的 `DocumentViewPicker.save` 让用户选择保存位置，再把 PEM 写入返回的 URI。
- MITM 页新增“导出 CA…”按钮：代理未运行时先读一次状态拿 CA 路径，导出成功/取消/失败都在页面提示；不改变代理行为与权限。
- 边界：导出后需要用户在“设置 → 隐私和安全 → 证书与凭据 → CA 证书 → 用户”里导入；系统是否信任该 CA 决定浏览器能否被解密，应用不做静默安装（设备未验证前不宣称）。

## 12. requires-body 语义修正（2026-12-18 01:00）

**问题**：任务书要求 `requires-body` 生效（“只有声明时才注入 body”），但旧实现总是把 body 传给脚本；同时脚本即使没声明也能读到它。

**修正**（`mihomo/mitm/hooks.go`）：

- 未声明 `requiresBody` 的脚本看到的 `$request.body`/`$response.body` 为空字符串；声明后可见。
- 未声明 body 的脚本**不能**通过返回 `$request`/`$response` 把真实 body 清空：请求侧保留原 body，响应侧只接受状态/头部修改。
- 由此发现并修复一个真实回归：header-only 请求钩子曾把 POST body 变成空（主机 E2E 的 postman-echo 表单回显丢失）。修正后 E2E 恢复 `MITM_HOST_OK records=4 bodies=4`。
- 脚本夹具同步加 `requiresBody = true`；Go 测试 18 → **19/19**，全量 CI `82.52s`、Node 367、blocking 0。

**边界**：设备侧未验证（设备离线）；`$httpClient` 在 MITM 钩子内仍默认禁用。

## 13. 内核链路主机验证（2026-12-18 01:08）

**目的**：设备上的真实拓扑是 `mihomo 内核 → type: http 出站 → 扩展进程内 MITM 代理 → 上游`。
此前的验证要么直接连代理（`verify-mitm-host.ps1`），要么只测内核 API，中间这一跳没有证据。

**脚本**：`mihomo/tools/verify-kernel-mitm-host.ps1`

- 启动 `mitm-host.exe`（`-listen 127.0.0.1:18899 -allow example.com`）与真实 `mihomo.exe`（临时配置：`mixed-port 17890`、`type: http` outbound 指向代理、`skip-cert-verify: true`、`MATCH,chain`）；
- 用 curl 经内核 mixed-port 访问 `https://example.com`，信任代理 CA；
- 断言 200、响应体包含 `Example Domain`、MITM 记录中出现**未隧道化**的 `example.com` 交换。

**结果**：`KERNEL_MITM_HOST_OK records=1 intercepted=1`（2026-12-18 01:08）。

已并入 `host-acceptance.ps1 -IncludeKernelMitm`：2026-12-18 01:11 一键流程 **7/7**（`build/device-evidence/host-acceptance-20261218-011100/summary.json`）。

**边界**：仍是主机证据；设备侧需重装新 HAP 并完成 CA 信任后复跑。`skip-cert-verify` 只用于调试链路，不能成为默认配置。

## 14. 导出原始报文（2026-12-18 01:20）

**交付**：`MitmApi.exportRecord(filesDir, record)` 把一条抓包导出为
`<filesDir>/mihomo/mitm/exports/<id>.json`，内容为 `{exportedAt, record, requestBody, responseBody}`：
record 字段与 `mitm.Session` 一致，两个 body 各截断到 512 KiB（`MITM_EXPORT_BODY_LIMIT`）。头部在代理侧
已脱敏，导出不再二次处理。页面“导出选中”按钮在详情存在时可用，结果路径显示在提示行。

**可测性**：导出走 `MitmExportIo`（readText/writeText/ensureDir）注入，4 个 Node 单测覆盖文件名净化
（`r-1/../x` → `r-1_.._x.json`）、两份 body 落盘、512 KiB 截断、写失败返回错误而不是假成功。

**边界**：导出文件始终写到应用私有目录；2026-12-19 起导出后再调起系统分享面板（§24），成功/取消/失败都保留私有文件路径；设备侧“选中→导出→文件存在/分享”未验证。

## 15. 主机长跑（MITM 稳定性，2026-12-18 02:04）

`verify-mitm-host.ps1` 增加 `-SoakSec`：在原有解密/脱敏/脚本/Rewrite 断言跑完后，按 2s 间隔持续经代理访问 `https://example.com` 指定时长，失败即计入。

```text
verify-mitm-host.ps1 -SoakSec 120
→ soak: requests=43 failures=0
→ MITM_HOST_OK records=47 bodies=47 soak=43/0
```

- 120 秒 43 次请求全 200、47 条记录/47 个 body 文件，无 hook 错误、无 502；
- 首跑 `records=0` 是脚本等待窗口不足（harness 在 `-for` 结束时 flush，脚本只等 30s），已把等待上限放宽到进程退出；
- 这是 MITM 代理进程的主机稳定性证据，不是设备大流量/断流验收。

## 16. 请求体改写与确定性链路长跑（2026-12-18 02:20–02:24）

### 16.1 请求体改写 E2E

`verify-mitm-host.ps1` 的 manifest 增加第三个脚本 `rewrite-body`（`phase=request`、`requiresBody=true`）：

```javascript
$request.body = $request.body + '&extra=1'; $done($request);
```

- POST `https://postman-echo.com/post` 的响应 `form/json` 中出现 `"extra":"1"`，且捕获的 `reqBodyFile` 为 `name=alice&token=abc&extra=1`；
- 断言最初写成 `extra=1` 直接匹配响应，误报一次：postman-echo 把表单渲染成 JSON（`"extra":"1"`），修正断言后通过；
- 这补齐了“请求侧 requires-body + body 改写”在真实链路里的端到端证据（此前只有 Go 单测）。

### 16.2 链路测试改为确定性本地源

主机侧有一个残留的 `Mihomo` TUN（默认路由 198.18.0.2，系统 DNS 把 example.com 解析到 fake-ip 198.18.0.229），
导致 `verify-kernel-mitm-host.ps1` 首请求偶发 502/tls reset。改为：

- 脚本自行生成并编译一个本地 HTTPS origin（`build/tmp/chain-origin-src`，仅测试用途，入仓无新增 Go 文件）；
- MITM `-allow 127.0.0.1`，内核 `MATCH,chain` 把 `https://127.0.0.1:19443/` 送进代理；
- 断言响应体 `CHAIN-ORIGIN-OK` 与 `intercepted` 记录。

现在整条“内核 http 出站 → MITM → 上游”的检查不再依赖外网与主机 DNS。

### 16.3 链路长跑

```text
verify-kernel-mitm-host.ps1 -SoakSec 90
soak: requests=45 failures=0
KERNEL_MITM_HOST_OK records=46 intercepted=46
```

90 秒 45 次经内核 → MITM 的请求全部成功，46 条记录全部为 intercepted。

## 17. 证书向导闭环（T1，2026-12-19）

任务书 P3 #6 要求的“导出 → 信任检查/说明 → 安装引导 → 移除/重置 CA”从仅有“导出 CA”补齐为完整向导：

- `data/MitmCertState.ets`（纯函数）：`normalizeFingerprint` / `certificatePemBody`（含 `PRIVATE KEY` 一律返回空，向导不能指纹化或展示私钥）/ `pemFingerprint` / `checkCaTrust` / `trustHeadline` / `trustDetail` / `installGuideSteps` / `removeGuideSteps` / `resetWarning` / `resetCaFiles` / `caRotated`。信任状态四种：`present`（用户证书库已读到且指纹命中）、`absent`（库已读全且未命中）、`disabled`（命中但系统标记未启用）、`unknown`（读不到/无权限/条目不可读，**永不渲染为已信任/未信任**，`reason` 说明原因）。
- `data/MitmCertStore.ets`（平台适配）：用 API 26 的 `certificateManager.getAllUserTrustedCertificates(CURRENT_USER)` / `getUserTrustedCertificate` 读用户 CA 库（需 `ohos.permission.ACCESS_CERT_MANAGER`，已加入 `module.json5`），用 `cryptoFramework` SHA-256 计算 DER 指纹，`util.Base64Helper` 解码；安装/移除用户 CA 需要 `ohos.permission.ACCESS_USER_TRUSTED_CERT`（system_core），应用**不做静默安装**，只给出系统设置路径。
- `pages/MihomoMitm.ets` 的“证书向导”：显示指纹与信任结论、导出 CA（`DocumentViewPicker`）、重新检查、安装步骤、移除指引、重置 CA（`showAlertDialog` 二次确认，说明旧叶子/已装 CA 失效；删除 `ca.crt`/`ca.key` 后指纹变化）。`PINNING_NOTE` 明确不承诺绕过 SSL Pinning。
- 测试：`test/ohos_mihomo_mitm_cert_state_test.cjs` **28/28**（状态/文案/指纹/重置/私钥拒绝/库异常回退 unknown 等），`test/ohos_mihomo_mitm_disk_records_test.cjs` **7/7**、`test/ohos_mihomo_mitm_dev_test.cjs` **8/8**。
- 设备步骤见 `DEVICE-ACCEPTANCE-20261217.md` §18（D2/D3/D9）；真机未跑，状态 **blocked（设备离线）**。

## 18. 设备全链验收脚本（T2，2026-12-19）

- 新增 `mihomo/tools/device/96-mitm-device.ps1` 并接入 `run-all.ps1` 步骤表（11 → **12 步**）；同步更新 `test/ohos_device_acceptance_test.cjs`。
- **无 hdc/无设备/锁屏/缺前置**一律输出 `MITM_DEVICE_BLOCKED` 并 **exit 2**，不伪造通过。
- **自动判定项**：HAP 安装与指纹记录、MITM 开关与白名单持久化（`dev` 模式 `mitm-prefs`）、VPN 启动后 `/rules` 含 `DOMAIN-SUFFIX,<host>,MITM` 且 `MATCH` 为末条、`/proxies` 含 `MITM`（`type: http`）、扩展进程回环端口监听、经代理的一次成功解密交换、页面/磁盘记录出现该交换（`Authorization: ***` 脱敏、body 文件存在）、`kernel -> proxy` 第三方请求（系统浏览器访问测试域名；VPN `blockedApplications` 排除本应用包，所以不用应用内探测）、导出 JSON 字段（`exportedAt/record/requestBody/responseBody`、无 `PRIVATE KEY`）、清理 body 生效、停止 VPN 后端口释放。
- **人工项**（写入 `mitm-manual-steps.txt`，不计为通过）：系统设置信任 CA（D2/D3）、浏览器/应用访问后在页面查看记录（D5）、选中导出（D6）、清空 body（D7）、停止 VPN（D8）、浏览器拒绝证书时的如实记录（D9）。
- 设备脚本自测 `test_device_scripts.ps1`：`DEVICE_SELFTEST_OK checks=130`（含无设备 blocked 退出码、锁屏、步骤表 12 步等桩测）。
- **设备实测（2026-12-19 11:57–12:04，Debug HAP 110,794,318 B / sha256 `ea42c2e6…`）**：`run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap -Cycles 20` → **12/12 pass**、`RUN_ALL_PASSED`；`mitm-device` 自动 **18 pass / 0 fail / 0 blocked**（`MITM_DEVICE_OK`），证据 `mihomo/build/device-evidence/20261219-115732-run-all/`。实测中修复三处设备脚本问题：① 沙箱 ca 目录 0700，`hdc shell find/cat` 无权限 → 新增 DEBUG-only `mitm-ca` 开发模式按 base64 分块回传证书正文（只读 `ca.crt`，不读 `ca.key`）；② VPN 配置 `blockedApplications` 排除本应用包，应用内 `mitm-probe` 不经过隧道 → hop 检查改为启动系统浏览器访问测试域名并等待新的非隧道记录（未装 CA 时为 `client tls handshake*` 拒绝记录，`Test-MitmRecord -AllowRefused` 判定通过）；③ 导出文件 0600 无法 `hdc shell cat` → `mitm-export` 开发模式分块回传 base64 文档；另修 `Invoke-MihomoDevCommand` 空参数绑定错误（恢复流程）与 curl `--ssl-no-revoke`。自动项覆盖 D1（安装/指纹）/D2 的 CA 生成与指纹/D4（规则、outbound、监听、持久化）/D6/D7/D8；**D2 页面导出、D3 系统信任 CA、D5 浏览器/应用解密查看、D9 仍为人工项未做**（手动清单 `mitm-manual-steps.txt`）。

## 19. HTTP/2 解密（T3.1，2026-12-19）

- `serve.go`：被解密的 TLS 连接交给 `net/http` 服务器统一处理，ALPN 首选 `h2`、回落 `http/1.1`；多路复用、流关闭、GOAWAY、RST_STREAM 与流控由标准库负责，顺序 `block -> map local -> rewrite -> request hooks -> origin -> response hooks -> capture` 在 h1/h2 下由同一 `Handler` 保证一致。源站侧 `http.Transport` 用 `ForceAttemptHTTP2` 协商 h2、源站不支持时回落 h1；客户端 `Accept-Encoding` 原样转发，body 捕获/改写与 h1 相同。
- 超时：`serverIdleTimeout = 120 s`（无请求/无流的解密连接；h2 先发 GOAWAY），`ReadHeaderTimeout = 60 s`，上游 dial 15 s / 响应头 60 s / 空闲 60 s；活跃连接没有绝对生命周期上限。
- 无新增依赖：仅标准库 `net/http`（`go.mod` 仍只依赖 bridge/goja），未引入 `golang.org/x/net/http2`。
- 测试：`mihomo/mitm/http2_test.go` 等新增 12 个 h2/空闲用例，Go **64/64**（较基线 31 只增不减）；`verify-mitm-host.ps1 -Http2` 场景 **12/12 streams** → `MITM_HOST_OK http2=1 streams=12/12 records=16 documents=16 bodies=32 soak=0/0`；h1 场景不回归 `MITM_HOST_OK records=4 documents=4 bodies=8`；`verify-kernel-mitm-host.ps1` 不回归 `KERNEL_MITM_HOST_OK records=1 intercepted=1`。变异验证：去掉 h2 协商后 `-Http2` 场景失败（日志 `build/logs/r153-t31-verify-h2-mutation.log`）。回归修复（2026-12-19）：新增上游本地 origin/relay 模式时 `main_windows.go` 把 h2client 标志定义移到首个 `flag.Parse()` 之后，导致 `-h2client` 报 `flag provided but not defined`（`-Http2` 场景失败）；已把标志移回单一 `flag.Parse()` 之前，并加 Go 回归用例 `TestH2ClientFlagsAreRegisteredBeforeTheSingleParse`（Go 64/64）；`verify-mitm-host.ps1 -Http2 -SoakSec 60` 复跑通过 `MITM_HOST_OK http2=1 streams=12/12 records=43 documents=43 bodies=86 soak=27/0`。
- 边界：**QUIC/UDP 不过 HTTP 代理**，保持盲隧道；不提供 HTTP/3 解密。`-Http2` 依赖外网源站时可能被跳过（`MITM_HOST_SKIPPED` 不算通过）；本机环境通过了 12/12。

## 20. 解密流量走上游链（T3.2，2026-12-19）

- 配置 `Config.Upstream`（JSON `upstream`，ArkTS 透传并校验）：`http://`/`https://`/`socks5://`（含可选 `user:pass@`），必须带显式端口、不得带路径/查询/片段；空值=直连（默认关闭）。盲隧道与明文 `http://` 请求**不走**上游，仍直连。
- 行为：请求经上游转发源站；上游失败回 **502 + 记录 `error`**，**不静默改直连**。防环：`Start` 拒绝上游指向自身监听（`upstreamIsOwnListener`），拒绝源站信任路径包含本代理 CA（`upstreamTrustsOwnCA`）；上游路由回来的请求在源站证书校验处失败并停机。上游 URL 的 `user:pass` 不进入记录/状态文本（`upstreamLabel` 去凭证）。
- 测试：`upstream_test.go` 新增 **13** 用例（经上游成功、上游拒绝 502、凭据不落记录、socks5 上游、默认直连、失败不回退、回环拒绝、`Start` 拒绝自指/自身 CA、盲隧道/明文绕过上游等），Go **64/64**；主机双跳 E2E `verify-mitm-upstream-host.ps1` → `MITM_UPSTREAM_OK via=200 refuse=502 direct=502 loop=502 relay=4 origin=1 documents=5`（本地 origin + 本地 relay 双跳）；`test/ohos_mihomo_mitm_upstream_test.cjs` **5/5**（透传、非法值拒绝、保存/读取）；已并入 `host-acceptance.ps1`（9 项）。
- ArkTS：MITM 页“保存上游”校验并持久化；代理启动时 `buildConfig` 带 `upstream`；页面提示若上游是本机内核端口需避免环路。
- 边界：默认直连行为不变；真机经订阅节点转发未验（设备离线）。

## 21. 白名单热更新（T3.3，2026-12-19）

- `allowfile.go`：`Config.AllowHostsFile` 模式——代理每 **500 ms** 轮询 allow-list 文件（临时文件写入后 rename 原子替换），**空文件=不解密任何主机**（与 `allowHosts: []` 的“全拦”语义区分）；文件内容不可解析时保留旧名单。
- ArkTS `MitmAllowFile.ets`：`writeAllowList`（临时文件 + rename）、`updateAllowList`（保存名单：VPN 运行中时写 allow-list 文件 + 通过 `MitmRestore` 原子替换内核路由，任一步失败**回滚旧名单**；未运行时仅持久化偏好）。页面“保存名单”按钮接入（`MihomoMitm.saveHosts`），状态行由 `describeAllowListUpdate` 给出。
- 测试：`test/ohos_mihomo_mitm_allow_file_test.cjs` **13/13**；Go 名单文件用例含入 **64/64**；真实内核门禁 `verify-hot-reload-host.ps1` 扩到 **74 项**（新增“保存名单 → 候选 → PUT /configs 204 → 运行规则更新、新主机生效、旧主机规则消失、TUN 段不变；被拒候选保留旧名单”），输出 `HOT_RELOAD_HOST_OK checks=74 controller=19097`（`build/logs/r153-t33-hot-reload-3.log`）。
- 边界：热更新要求 VPN/控制器可达且代理以文件模式启动（VPN 扩展注入时即文件模式）；设备未验。

## 22. K22 所有权收敛（T3.4，2026-12-19）

- 页面与 VPN 扩展各自独立 NAPI 实例，**页面无法停止扩展进程持有的监听**，因此明确为**只读降级**：
  - `MitmOwnership.ets` 新增 `listenerOwner(kernelRunning, pageProxyRunning, listenerUp)`（`none`/`page`/`extension`/`conflict`）、`ownershipNotice`、`ownedStatusLine`：扩展托管时显示“VPN 运行中：解密监听由 VPN 扩展进程托管，本页不能启停它；要停止解密请先停止 VPN 再关闭抓包。名单可在此热更新。”，状态行显示 `运行中 127.0.0.1:<port>（VPN 扩展进程托管）`；
  - 页面 `reload`/`saveHosts`/`toggle`/`reconcileAndRefresh` 都刷新所有权状态并渲染 `ownershipNote`；端口探测 `isMitmListenerUp` 是唯一跨进程信号；
  - 冲突时页面释放自己的监听（`shouldReleaseForKernel`），释放失败不请求隧道。
- 测试：`test/ohos_mitm_ownership_test.cjs` **18/18**（原 11 + 新增 7：四态判定、常量、只读降级文案、冲突文案、状态行、页面渲染与刷新接线）；K22 设备步骤写入 `DEVICE-ACCEPTANCE-20261217.md` §18。
- 边界：扩展持有的监听仍不能在页面内停止（诚实降级并以文案告知）；设备未验。

## 23. 旧规则迁移余项（T3.5，2026-12-19）

口径：可执行的迁移到 MITM 传输层/内核；不可执行的**逐条报告 `unsupported`**，不得静默丢弃。

| 旧能力 | 处置 | 实现/断言 |
| --- | --- | --- |
| `request_block`（`blockRequest`） | ✅ 迁移 | 锚定 URL 正则 → 代理 `blocks` |
| `request_map`（Map Local） | ✅ 迁移（内联 body/headers；script 响应跳过并报告） | → 代理 `maps` |
| `request_rewrite` 的 redirect / URL 转发 | ✅ 迁移 | → `[URL Rewrite]` 行（`rewrites`） |
| `request_block` 的 `blockResponse`（响应屏蔽） | ⚠️ 显式降级 | `unsupported`：`block：响应屏蔽未迁移（代理只有请求阶段）`；测试断言 |
| `request_rewrite` 的头部操作（`replaceRequestHeader`/`addHeader`/`removeHeader`/`updateHeader` 等） | ⚠️ 显式降级 | `unsupported`：`rewrite：<url> 的头部操作（<op>）未迁移`；逐条 |
| `request_rewrite` 的正文操作（`replaceRequestBody`/`replaceResponseBody`/`updateBody` 等） | ⚠️ 显式降级 | `unsupported`：`rewrite：<url> 的正文操作（<op>）未迁移`；逐条 |
| `request_rewrite` 的查询参数操作（`addQueryParam`/`removeQueryParam`/`updateQueryParam` 等） | ⚠️ 显式降级 | `unsupported`：`rewrite：<url> 的查询参数操作（<op>）未迁移`；逐条（含内联 `items` 逐项） |
| `request_rewrite` 的请求行/响应状态操作 | ⚠️ 显式降级 | `unsupported`：`请求行/响应状态操作（<op>）` |
| `request_breakpoint.json` | ⚠️ 显式降级 | 尊重文档级 `enabled`；启用条目计数 → `unsupported`：`request_breakpoint.json：N 条未迁移（断点（需请求挂起））` |
| `request_crypto.json` | ⚠️ 显式降级 | 同上：`request_crypto.json：N 条未迁移（正文加解密（需脚本））` |

- 测试：`test/ohos_legacy_rules_test.cjs` **16/16**（原 11 + 新增 5：header/body/query 逐条、内联 items 逐项、blockResponse 文案、breakpoint/crypto 计数、禁用/空文档不报告）；`test/ohos_mihomo_mitm_legacy_consumers_test.cjs` 2/2。

## 24. 导出接系统分享面板（T3.6，2026-12-19）

- 新增 `data/MitmShare.ets`：`shareRecord` / `shareExportedRecordWith` / `SystemSharePanel`（`@kit.ShareKit` 的 `ShareController` + `SharedData`，`utd:'general.file'` + `fileUri.getUriFromPath` 文件 URI 避开 ShareKit IPC 200 KB 限制；`shareCompleted` → 成功，`dismiss` → 取消，`show` 拒绝/缺 syscap → 不可用）。
- **私有目录导出始终先写**（`MitmRecord` 导出的 `MitmExportResult` 路径不变），分享只是附加步骤：成功 `ok=true`；取消 `ok=false / outcome=cancelled` 并提示导出文件仍在；不可用回退私有目录并提示 `系统分享不可用，已导出到 <path>（原因）`。`MitmShare.ets` 用 `canIUse('SystemCapability.Collaboration.SystemShare')` 守卫；无 HMS Core 走降级分支。
- 页面“导出选中”改为 `exportSelected`：先 `exportRecord`，再 `shareExportedRecordWith(new SystemSharePanel(), ...)`，提示行显示最终消息。
- 测试：`test/ohos_mihomo_mitm_export_test.cjs` **12/12**（原 6 + 新增 6：分享成功/取消/不可用、导出失败不开面板、失败回退路径不变、源码接线与 ShareKit 调用断言）。
- 边界：HMS ShareKit 行为依赖 HMS Core；真机分享面板未验（设备离线）。

## 25. 验收与设备状态（2026-12-19）

- 主机门禁（2026-12-19 最终复跑，`build/logs/t4-final-*.log`）：Go **64/64**；`verify-mitm-host.ps1 -SoakSec 60`（h1）→ `MITM_HOST_OK records=31 documents=31 bodies=62 soak=27/0`；`verify-mitm-host.ps1 -Http2 -SoakSec 60` → `MITM_HOST_OK http2=1 streams=12/12 records=43 documents=43 bodies=86 soak=27/0`；`verify-kernel-mitm-host.ps1 -SoakSec 60` → `KERNEL_MITM_HOST_OK records=31 intercepted=31 kernel=17890 mitm=18899`（soak 30/0）；`verify-mitm-upstream-host.ps1` → `MITM_UPSTREAM_OK via=200 refuse=502 direct=502 loop=502 relay=4 origin=1 documents=5`；`verify-hot-reload-host.ps1` → `HOT_RELOAD_HOST_OK checks=74 controller=19097`；`host-acceptance.ps1 -IncludeKernelMitm -IncludeKernelChurn` → `HOST_ACCEPTANCE 9/9 passed`（证据 `build/device-evidence/host-acceptance-20261219-102232`）；`tool/ci_native.ps1`（含设备修复后的复跑 `build/logs/t4-final-ci-2.log`）→ `CI_EXIT=0`、`CI_TOTAL 62.96s`、Node **616 pass / 0 fail**、CTest **69/69**、`COMPAT_OK api=20 ... warnings=0`、`MIHOMO_HAP_OK` ×2、audit `blocking: 0`、`contract_mismatch 0`、`unverified 11`。
- 产物：`libmihomo_mitm.so` release **14,617,984 B / sha256 1a81ee43…**；`libmihomo_mitm_napi.so` 27,272 B / c40556ee…；HAP Debug **110,794,318 B / sha256 ea42c2e62372d99f878b8c12aa666ad68f77d24232453f9e609a4cafd945dede**（已安装并完成设备验收），Release **104,371,364 B / sha256 c24106c54f28e6a4f6efba5c6f40c7cef61889db1b98423ba44e9115b3dbd414**。
- ArkTS/Node：`TYPECHECK_OK`；`MIHOMO_ENTRY_OK`；`REDLINES_OK checks=33`；`DEVICE_SELFTEST_OK checks=131`；`ACCEPTANCE_DOC_OK`；Surge 文档检查退出 0。
- 设备（2026-12-19 11:57–12:04，Debug HAP `ea42c2e6…`）：`run-all.ps1 -InstallHap -RunHap -Cycles 20` → **12/12 pass / `RUN_ALL_PASSED`**，`mitm-device` 自动 **18/18 pass**（`MITM_DEVICE_OK`），证据 `mihomo/build/device-evidence/20261219-115732-run-all/`。**仍未验（人工/用户授权）**：D2 页面导出 CA、D3 系统设置信任 CA、D5 浏览器/应用查看解密记录、D9（当前浏览器未信任 CA，hop 以 refused 握手记录证明；按 D9 如实记为“浏览器不信任用户 CA，未完成系统信任”）；因此不写“设备全链通过/浏览器已信任”。
- 契约冻结未动：23/44/13/51/24/118；新增源码 `MitmShare.ets` 为应用内数据模块，不新增契约项。

## 26. 报文体可读预览（2026-12-21）

详情页此前用 `bodyPreview(path, maxBytes)` 直接 `fs.readTextSync` 再按**字符**截断：遇到 `Content-Encoding: gzip/br/zstd` 的响应就是乱码，非 UTF-8 字符集同样错位，二进制体会把整个文件读进内存。

- **解码在 Go 侧**（`mihomo/mitm/bodypreview.go`）：`previewBodyFile(path, encoding, contentType, maxBytes)` 读原始字节 → 按 `Content-Encoding` **链式解压**（gzip / br / zstd / deflate，含多段与未知编码的降级）→ 按 `Content-Type` 的 charset 解码（utf-8 / gb18030 / big5 / shift_jis / euc-kr / latin-1 等）→ 产出 `bodyPreviewResult`。默认预算 `bodyPreviewDefaultBytes = 8192`，上限 `bodyPreviewMaxBytes = 512 KiB`（页面可调，防大文件）。
- **三态输出**：`text`（可打印文本，超预算按 rune 边界截断并标记）、`json`（先尝试格式化，失败回落文本）、`binary`（`hexDump` 前 N 字节）；`empty` 与 `error` 分别表示空体与打开/解码失败（带 `reason`）。附 `bytesIn` / `bytesOut` / `truncated` / `partial` / `applied` 供页面说明「已解压 gzip · utf-8 · 4 KiB → 900 B · 仅显示前段」。
- **NAPI**：`exports.go` 新增 `mitm_body_preview_json`（第 9 个 `mitm_*` 导出）；`mitm_bridge.cpp` 解析 `bodyPreviewRequest` 并暴露 `bodyPreviewJson`。
- **ArkTS**：`data/MitmApi.ets` 增加 `MitmBodyPreview` 类与 `bodyPreviewOf` / `headerValue` / `bodyCaption` / `bodyNotice`；旧的字符级 `bodyPreview` 与 `MITM_BODY_PREVIEW_BYTES` 已删除（无调用点）。
- **页面**：`MihomoMitm.ets` 与 `MihomoSessionDetail.ets` 的请求/响应面板改为 `MitmBodyPreview` 状态 + 三态渲染，说明行展示解压链、字符集、字节账与截断提示。
- **测试**：`mihomo/mitm` `go test ./...` 通过（`bodypreview_test.go` 20 项：各编码解压、坏流降级、字符集、hex、预算与 rune 边界）；`test/ohos_mihomo_mitm_body_preview_test.cjs` 11/11（请求侧读 reqHeaders、桥失败/异常/坏 JSON、`bodyCaption` 四态、`bodyNotice` 四态、缺 `kind` 回落 `text`）；全部 mitm Node 测试 **154/154**。
- **ArkTS 陷阱**：`JSON.stringify({...} as Record<string, Object>)` 会被 hvigor 拒绝（`arkts-no-untyped-obj-literals`，`MitmApi.ets:251`）。必须像 `MitmBodyPreviewRequest` 那样先声明 `interface`，再用带类型的局部变量传入 `JSON.stringify`。`typecheck_arkts.ps1` 检查不出这条（它只跑 tsc），**只有真实 HAP 构建能暴露**。
- **设备侧**：待设备接入后验证 gzip/br 响应不再乱码。
