# mihomo 内核鸿蒙移植 — 完整方案

> 目标平台：HarmonyOS NEXT / OpenHarmony（arm64）
> 内核：mihomo（Clash.Meta），Go 编写，以 `c-shared` 模式编译为 `.so`
> 本文档合并六份材料：① 优化清单（A–F 六类）② 配置可视化设计稿 ③ 类 Surge 插件系统设计稿 ④ MCP 集成设计稿 ⑤ 抓包功能设计稿 ⑥ 接口速查总表
> 用途：交付开发逐项核对，勾选框 `[x]` 表示已完成
> **版本基线：以 mihomo v1.19.x 为准；所有 REST/WS 接口以官方文档 `wiki.metacubex.one/api/` 为准，实现前须按目标版本复核。**

---

## 目录

- **第 1 篇 · 优化清单与结论**：1.1 结论先行 / 1.2 A 类编译构建 / 1.3 B 类运行时启动 / 1.4 C 类鸿蒙特有 / 1.5 D 类体积 / 1.6 E 类配置可视化 / 1.7 F 类插件系统 / 1.8 排查速查 / 1.9 执行顺序 / 1.10 总结
- **第 2 篇 · 配置可视化设计稿**：2.1 整体架构 / 2.2 前置配置 / 2.3 字段 Schema / 2.4 API 调用清单 / 2.5 避坑 / 2.6 落地顺序 / 2.7 验收标准
- **第 3 篇 · 类 Surge 插件系统设计稿**：3.1 硬约束 / 3.2 双引擎架构 / 3.3 钩子注入点 / 3.4 脚本声明格式 / 3.5 全局对象 API / 3.6 `$done` 契约示例 / 3.7 goja 集成骨架 / 3.8 ArkWeb 骨架 / 3.9 避坑 / 3.10 落地与验收 / 3.11 总结
- **第 4 篇 · MCP 集成设计稿**：4.1 定位与链路 / 4.2 传输选型 / 4.3 工具集设计 / 4.4 Server 代码骨架 / 4.5 规范要点与避坑 / 4.6 与抓包联动 / 4.7 落地与验收 / 4.8 总结
- **第 5 篇 · 抓包功能设计稿**：5.1 结论与三层深度 / 5.2 L1 元数据 / 5.3 L2 域名嗅探 / 5.4 L3 MITM 内容 / 5.5 面板与存储 / 5.6 避坑 / 5.7 落地与验收 / 5.8 总结
- **第 6 篇 · 接口速查总表**：6.1 通用约定 / 6.2 配置类 / 6.3 代理与策略组 / 6.4 规则类 / 6.5 连接与流量 / 6.6 DNS 与缓存 / 6.7 日志与其他 / 6.8 依赖基线速查
- **全文结语**

---

## 第 1 篇 · 优化清单与结论

### 1.1 结论先行（不要走弯路）

- [x] **内核不需要用其他语言重写**。保留 Go 源码，交叉编译为 `.so` 即可在鸿蒙运行。重写等于推倒成熟的规则引擎、协议支持、gVisor，收益为负。
- [x] **架构采用分层**：ArkTS（UI + VpnExtensionAbility） → NAPI/FFI 桥接 → Go mihomo 内核 `.so` → gVisor 用户态协议栈 + TUN 转发。这是 ClashNEXT / ClashBox / SSRVPN_Harmony 等主流客户端的通用做法。
- [x] 语言选型参考：保留 Go（最优）> C/C++（重写才考虑）> Rust / 仓颉（生态不成熟）> ArkTS（只适合 UI，不适合内核）。

---

### 1.2 A 类：编译构建速度优化

> 适用：敲下编译命令到产出 `.so` 等待过久

| # | 优化项 | 具体操作 | 收益 | 验收标准 |
|---|--------|----------|------|----------|
| A1 | 构建缓存生效 | `go env GOCACHE` 不能是 `off` 或只读路径；不要日常执行 `go clean -cache`；避免滥用 `-a` | 高 | 第二次构建走缓存，无全量重编 |
| A2 | 定位瓶颈 | `go build -x -work ./...` 看每步在做什么；`GODEBUG=gocacheverify=1 go build ./...` 校验缓存命中 | — | 明确卡在下载/编译/链接哪一步 |
| A3 | 并行度对齐核心数 | `export GOMAXPROCS=$(nproc)`；`go build -p $(nproc) ...`；不要超过物理核心数 | 中 | 编译期 CPU 利用率合理，无过度切换 |
| A4 | 缓存放高速盘 | `export GOCACHE=/ssd/go-build-cache`（SSD）；CI 可挂 tmpfs | 中 | 缓存读写无 I/O 等待瓶颈 |
| A5 | 参数稳定 | 固定 `GOOS/GOARCH/gcflags/ldflags/build tags`；用 `-trimpath` 保持缓存稳定；改任一参数都会全量重编 | 高 | 未改代码时参数不变，缓存不失效 |
| A6 | 依赖加速 | `export GOPROXY=https://goproxy.cn,direct`；`go mod tidy` 清理无用依赖；CI 提前 `go mod download` | 中 | 无反复拉取、超时 |
| A7 | 升级 Go 版本 | 使用最新稳定版（新编译器在缓存命中、并行调度上有改进） | 中 | — |
| A8 | 链接瘦身 | `-ldflags="-s -w"` 去除符号与调试信息，减小体积、加快链接（注意：pprof 和 panic 栈会变简略） | 低 | 产物体积下降 |
| A9 | 远程缓存（团队/CI） | Go 1.24+ 的 `GOCACHEPROXY`，或 Bazel/rules_go、gocache 中间件跨机器复用 | 高 | 冷构建耗时显著下降 |
| A10 | c-shared 特例 | 首次冷编译几分钟属正常，关键是第二次走缓存；固定 NDK 的 `CC`（clang），不要中途换工具链；改 `.c/.h`/`CGO_CFLAGS` 不触发自动重编，必要时手动清 `_obj` | 高 | 第二次构建非全量 |

推荐构建命令模板：

```bash
export GOCACHE=/ssd/go-build-cache
export GOPROXY=https://goproxy.cn,direct
export GOMAXPROCS=$(nproc)
CC=<鸿蒙NDK clang 路径> \
go build -trimpath -p $(nproc) \
  -tags "with_gvisor,cmfa" \
  -ldflags="-s -w" \
  -buildmode=c-shared \
  -o libgojni.so ./...
```

---

### 1.3 B 类：运行时启动速度优化

> 适用：编译出的内核启动到可用状态慢（运行时问题，与编译器无关）

启动分 5 个阶段，**热点集中在第 3、4 阶段**：

1. 加载 `.so` 与 Go runtime（dlopen + 调度器，通常几十毫秒）
2. 包 `init()` 全局初始化（注册表、单例、全局锁构造）
3. **配置与规则解析（热点）** — config.yaml、GeoIP/GeoSite 数据库
4. **DNS / fake-ip 初始化（热点）** — DNS 探测、域名预解析
5. TUN / 监听器就绪（建 TUN、端口监听、接受连接）

| # | 优化项 | 具体操作 | 阶段 | 验收标准 |
|---|--------|----------|------|----------|
| B1 | 定位耗时阶段 | `GODEBUG=inittrace=1 ./mihomo` 查看每个包的 init 耗时；c-shared 场景在 JNI 入口和各初始化函数前后打 `time.Now()` 时间戳 | 全部 | 明确瓶颈阶段 |
| B2 | 规则数据库二进制化 | GeoIP/GeoSite 用 `.dat` 格式；避免文本规则与过大的自定义规则集（MMDB 首次建索引慢） | 3 | 规则加载耗时下降 |
| B3 | 裁剪数据库 | 只保留实际用到的规则集（如 China + 常用地区），删掉全量数据 | 3 | 数据库体积减小 |
| B4 | 规则缓存 | 首次解析后把编译好的规则缓存到内存/文件，后续启动直接反序列化，跳过 YAML 解析和正则编译（正则编译很贵） | 3 | 热启动明显快于冷启动 |
| B5 | 订阅拉取异步化 | 不要在启动阻塞路径里同步拉取远程订阅，核心先起、订阅后台更新 | 3 | 启动不等网络 |
| B6 | DNS 探测按需 | 关闭不必要的启动期 DNS 探测（`find-process-mode`、`sniffer` 按需开）；DoH 预解析入口域名改异步 | 4 | 启动不等 DNS 返回 |
| B7 | init 懒加载 | `inittrace` 发现某包 init 异常慢时，把大 map、正则、内置规则表改为 `sync.Once` 懒加载 | 2 | 单次 init 耗时下降 |
| B8 | `.so` 预加载 | 应用启动时就 dlopen，不等用户点连接 | 1 | 用户点击后无 dlopen 延迟 |

---

### 1.4 C 类：鸿蒙特有优化（重点）

> 背景：鸿蒙后台调度会杀进程，杀掉后重启又要完整走一遍 5 个阶段，用户对"启动慢"的感知被放大。核心思路不是让单次启动变快，而是**减少重启次数 + 降低重启成本**。

- [ ] C1 核心进程常驻，配合模拟画中画保活
- [ ] C2 被杀后轻量恢复：只重建 TUN 和监听，复用已缓存的规则/数据库，跳过完整初始化
- [ ] C3 ArkTS 侧预加载 `.so`（应用启动时 dlopen）
- [ ] C4 内置核心恢复功能，系统杀进程后自动恢复核心进程

---

### 1.5 D 类：核心体积优化

> 适用：内核包（`.so` + 数据文件）太大，占安装空间和设备内存
> 前提：**鸿蒙上 gVisor 不能为瘦身而删**——去掉 `with_gvisor` 会报 "gVisor is not included in this build"，改用 system 栈会导致 TCP 全丢。安全空间只在"编译期调试信息"和"随包 geodata 文件"两块。

体积构成（arm64 参考：展开 ≈55 MB / gzip ≈20 MB）：

- `.so`：Go runtime + 标准库（约 55–70%，不可裁剪）、gVisor 网络栈（鸿蒙必需）、DWARF / 符号表（可砍）
- 数据文件：`geosite.dat`、`geoip.dat`、`Country.mmdb`（隐形大头，可达数十 MB）

| # | 优化项 | 具体操作 | 收益 | 风险 / 验收 |
|---|--------|----------|------|-------------|
| D1 | 编译去调试信息 | `-ldflags "-w -s -buildid="` + `-trimpath`，对齐 mihomo 官方发布构建；先只用 `-w`（去 DWARF、保留符号便于 addr2line），稳定后再加 `-s` | 高（30%–50%） | ⚠️ 无脑 `-s` 会砍掉 JNI_OnLoad / `//export` 符号，导致加载崩溃；用 `nm -D libmihomo.so \| grep JNI_OnLoad` 验证导出符号仍在 |
| D2 | 换 lite 版 geodata | `country-lite.mmdb`、`geosite-lite.dat`、`geoip-lite.dat`；来源 `MetaCubeX/meta-rules-dat`、`DustinWin/ruleset_geodata`、`lovelyCARDINAL/GeoData` 的按需裁剪版 | 高（一半以上） | 零风险，只保留 `cn` + 常用分类，对功能影响最小 |
| D3 | 按需裁剪分类 | 只留配置里实际引用的 GEOIP / GEOSITE 分类（如 `cn`、`private`、`proxy`、广告），其余全删 | 高 | 验收：配置引用分类与保留分类一致，无 GEOIP/GEOSITE 缺失报错 |
| D4 | 规则集二进制化 | 用 `.mrs`（mihomo rule-set 二进制格式）替代 YAML `.yaml` rule-provider | 中 | 解析更快、体积更小 |
| D5 | 单 arm64 ABI 打包 | HarmonyOS NEXT 就是 arm64，只打 arm64；用 HAP / App Bundle 按 ABI 拆分，别把 x86 / armeabi 一起塞进包 | 高（直接去掉无关架构） | 验收：包内仅 arm64 架构 |
| D6 | 订阅规则不落盘全量 | 只保留启用中的规则，别把订阅拉下来的全量规则全量落盘 | 中 | — |
| D7 | UPX 压缩（谨慎） | `upx --best --lzma libmihomo.so` 可减 50%+，但需 `--no-overlay`、跳过 PT_NOTE | 中 | ⚠️ Go runtime 自检可能 panic；可能触发市场安全扫描告警；**增加启动解压时间，与 B 类启动优化目标冲突**，不建议默认启用 |
| D8 | garble 混淆（进阶） | `garble -seed=random build` 减小体积并保护代码 | 低 | 需实测与 c-shared / gVisor 兼容性 |

**不能动（避坑）**

| 手段 | 在鸿蒙 mihomo 上 |
|---|---|
| `CGO_ENABLED=0` | ❌ c-shared 必须 CGO，关不掉 |
| 去掉 `with_gvisor` | ❌ 报 "gVisor is not included"，TCP 全丢 |
| 全量 `-s` 无脑 strip | ⚠️ 砍掉 JNI_OnLoad / 导出符号，加载崩溃 |
| 删标准库依赖（net/http 等） | ⚠️ mihomo 强依赖，难裁剪 |

推荐发布构建命令模板（在 A 类模板基础上强化体积）：

```bash
export GOCACHE=/ssd/go-build-cache
export GOPROXY=https://goproxy.cn,direct
CC=<鸿蒙NDK clang 路径> \
CGO_ENABLED=1 GOOS=android GOARCH=arm64 \
go build -buildvcs=false -trimpath -p $(nproc) \
  -tags "netgo ohos cmfa with_gvisor" \
  -ldflags "-w -s -buildid= \
    -X github.com/metacubex/mihomo/constant.Version=v1.19.33 \
    -X github.com/metacubex/mihomo/constant.BuildTime=..." \
  -buildmode=c-shared -o libmihomo.so .
```

> 调试期把 `-w -s` 换成单独 `-w` 保留符号，便于 `addr2line` 定位崩溃；发布期再加 `-s`。

**D 类执行顺序**：D2/D3 换 lite 版 geodata（收益最大、零风险）→ D1 编译去调试信息 → D5 单 ABI 打包 → D4 规则集二进制化 → D7/D8 实测兼容性后再上。

---

### 1.6 E 类：配置可视化（功能建设）

> 与前几类不同，这不是性能/体积优化，而是**让内核可被用户图形化配置**的能力建设。详细字段 Schema 与 API 调用清单见**第 2 篇**。
> 前提：mihomo 自带 `external-controller` HTTP API（读写配置、切换节点、查连接），配置可视化本质是给它套一层 UI。

**两条路线（A 为主，B 兜底）**

| 路线 | 做法 | 开发量 | 体验 | 适用 |
|---|---|---|---|---|
| A · ArkUI 原生表单 | 自写订阅/节点/策略组/规则各页，`@State` 绑定，调 API 读写 | 大 | 原生流畅、符合鸿蒙规范、审核友好 | 高频操作（订阅导入、节点选择、开关） |
| B · ArkWeb 嵌面板 | 把 `metacubexd`/`yacd` 静态资源打进 HAP，用 ArkWeb 加载同一套 API | 小 | WebView 观感，交互略逊 | 长尾能力（完整规则编辑）兜底 |

这也对标桌面端 Clash Verge Rev 的思路（Tauri + Web 面板 + 配置热更新）。

**落地清单**

- [ ] E1 内核配置设 `external-controller: 127.0.0.1:9090` + `secret`，App 内用 `@ohos.net.http` 请求 127.0.0.1（不走沙箱外网）
- [ ] E2 读配置：`GET /proxies`、`GET /rules`、`GET /group/{name}` 渲染节点列表、策略组、规则
- [ ] E3 节点测速：`GET /proxies/{name}/delay` 展示延迟
- [ ] E4 写配置：`PUT /proxies/{group}` 切换节点；`PUT /configs` 重载配置
- [ ] E5 复杂 YAML 编辑：ArkTS 侧 YAML 解析 → 表单绑定 → 序列化回文件 → `PUT /configs` 热加载，不重启内核
- [ ] E6 配置持久化：轻量设置走 `Preferences`，完整 config.yaml 走应用沙箱文件
- [ ] E7 **字段 Schema 层**（关键）：每个字段定义 `key / 类型 / 中文名 / 默认值 / 校验规则`，UI 按元数据自动生成表单，避免硬编码，内核加字段时只改元数据
- [ ] E8 高频用 A 路线、完整规则编辑用 B 路线兜底

**避坑**

- API 鉴权：设 `secret` 后所有请求带 `Authorization: Bearer xxx`，密钥存 KeyStore/Preferences，别硬编码
- ArkWeb 加载本地面板：静态资源放 `rawfile`，用 `file://` 或本地 http 加载，面板 fetch 目标指向 127.0.0.1
- 写配置格式：mihomo 对 YAML 敏感，序列化后先本地校验再写盘
- 热加载失败回滚：`PUT /configs` 前备份旧 config，校验新配置能启动再替换

---

### 1.7 F 类：类 Surge 插件系统（功能建设）

> 这是**给用户/第三方提供脚本扩展能力**的功能建设：在代理生命周期关键节点挂钩 JS 脚本，实现请求改写、mock、策略切换、定时任务等——对标 Surge 的 Script 系统。完整钩子注入点、全局对象 API、脚本声明格式与 goja 集成骨架见**第 3 篇**。
> 硬约束：**ArkTS 彻底禁用 `eval` / `new Function` / 动态 `import`**，App 层无法执行用户 JS 字符串——引擎不能放在 ArkTS 里，必须走"双引擎"。

**Surge 脚本三要素**

1. **钩子点**：7 类脚本（`http-request` / `http-response` / `rule` / `dns` / `event` / `cron` / `generic`），在 config 的 `[Script]` 扩展段声明，用正则 `pattern` 匹配触发；
2. **引擎**：执行 JS 的运行时（内核侧 goja / App 侧 ArkWeb）；
3. **契约**：注入 `$request`/`$response`/`$done`/`$httpClient`/`$surge` 等全局对象，脚本必须调 `$done()` 返回结果（改写 / mock / abort / 切策略）。

**双引擎（按钩子是否碰流量拆分）**

| 引擎 | 承载钩子 | 运行位置 | 选型 |
|---|---|---|---|
| Go 内嵌 JS 引擎 | `http-request` / `http-response` / `rule` / `dns`（碰真实流量，需拦截改写） | mihomo 内核进程内 | **goja**（纯 Go、ES5.1、无 cgo、最易集成）首选；需 ES2020 换 quickjs-go（要 cgo） |
| ArkWeb WebView | `event` / `cron` / `generic`（不碰流量，定时/事件 + 调 API） | App 层 | `runJavaScript` 执行，脚本经桥接调 `external-controller` API |

**落地清单**

- [ ] F0 **先确认 goja 依赖状态**（`go list -m all | grep goja`）：若内核已含 goja 则复用同版本省体积；注意 mihomo **无原生 Surge 式脚本段**（已移除 Clash Script 模式），流量拦截钩子需自建，配置预处理也别指望内核原生段（详见第 3 篇 3.1）
- [ ] F1 在 mihomo 处理链挂钩：请求发出前跑 `http-request`、响应返回客户端前跑 `http-response`；`rule` 用自定义 rule type 接入、`dns` 接到 DNS 解析流程
- [ ] F2 HTTPS body 改写必须开 **MITM**（mihomo 已有 `mitm` 配置），否则脚本只见 CONNECT、改不了内容——与 Surge 同样的硬约束，需引导用户安装并信任自签 CA
- [ ] F3 内核侧集成 **goja**，把脚本编译成 `goja.Program` 缓存复用，避免每条请求重新编译
- [ ] F4 App 侧用 ArkWeb `runJavaScript` 跑任务类脚本，注入桥接对象映射 `$surge` API（如 `setSelectGroupPolicy` → `PUT /proxies/{group}`）
- [ ] F5 **统一契约**：两个引擎注入同一套全局对象（`$request`/`$response`/`$done`/`$httpClient`/`$surge`/`$persistentStore`/`$argument`），脚本可跨端复用
- [ ] F6 脚本声明格式对齐 Surge `[Script]` 段（`type/pattern/script-path/timeout`），放在 config 扩展段，由 E 类配置可视化面板管理
- [ ] F7 持久化：`$persistentStore` 内核侧落配置文件、App 侧落 `Preferences`
- [ ] F8 插件包管理：脚本按插件包分发/启停/更新，可选加载以控制体积（与 D 类体积目标协调）

**避坑**

- ⚠️ 绝不在 ArkTS 里 `eval` 脚本——编译期就过不了，必须走上面双引擎
- ⚠️ goja 是 ES5.1：不支持 async/await，箭头函数部分特性受限；脚本按 ES5 风格写，或换 quickjs 换 ES2020 支持
- ⚠️ 性能：`requires-body=true` 会把整个 body 读进内存，pattern 要收窄、设 `max-size`，否则每条大响应都拖慢
- ⚠️ 体积：goja 是否已在内核二进制需实测（`go list -m all | grep goja`）；若已含则复用不增体积，否则自引 goja/quickjs 会增大 `.so`，与 D 类冲突——做成可选加载的插件包，别默认打进主包

---

### 1.8 排查工具速查

```bash
# 包初始化耗时（定位 B 类第 2 阶段）
GODEBUG=inittrace=1 ./mihomo

# 查看构建动作与缓存路径（定位 A 类瓶颈）
go build -x -work ./...

# 校验构建缓存命中
GODEBUG=gocacheverify=1 go build ./...

# 找出"陈旧"被重编的包
go list -f '{{.ImportPath}} {{.Stale}}' ./... | grep true

# 查看依赖树，识别高影响度包
go list -f '{{.Deps}}' ./...
```

---

### 1.9 建议执行顺序

1. **先定位**：跑 `GODEBUG=inittrace=1` 和 `go build -x`，确认是 A 类（编译慢）、B 类（启动慢）还是 D 类（体积大），不要凭感觉优化。
2. **收益优先**：
   - 启动慢 → 规则缓存（B4）+ 订阅异步（B5）+ 常驻恢复（C1/C2）
   - 体积大 → lite 版 geodata（D2/D3）+ 编译去调试信息（D1）+ 单 ABI（D5）
3. **工程化**：A5 参数稳定 + A9 远程缓存（团队/CI 场景）。
4. **细节打磨**：B6 DNS 按需、B7 init 懒加载、D4 规则集二进制化。
5. **谨慎评估**：D7 UPX（与启动速度冲突）、D8 garble（需实测兼容性）。
6. **功能建设**：E 类配置可视化——先做 Schema 层（E7）和高频表单（E1–E4），长尾规则编辑用 B 路线兜底；F 类插件系统——**先实测 goja 依赖状态（F0）**，流量钩子自建（F1/F3）+ 统一契约（F5），任务类与插件包管理后置。
7. **插件系统前置依赖**：F 类依赖 E 类的配置面板管理脚本声明（F6）、依赖 MITM 向导（F2），goja 尽量复用内核已有依赖以缓解与 D 类体积目标的冲突（F0/F8）。
8. **对外能力**：第 4 篇 MCP（薄封装 `external-controller`，stdio 起步）、第 5 篇抓包（默认 L1，复用 `/connections` 数据），两者与可视化/插件系统共用同一鉴权与 MITM 底座。

---

### 1.10 一句话总结（第 1 篇）

内核不重写，保留 Go + `.so` 桥接；编译慢靠缓存与并行，启动慢靠规则缓存与异步，体积大靠 lite 数据 + 去符号 + 单 ABI；配置可视化靠 `external-controller` API + 字段 Schema 自动生成表单；插件系统靠"内核 goja 管流量 + ArkWeb 管任务"的双引擎与统一脚本契约；鸿蒙上真正的关键是**常驻 + 快速恢复**，把"启动慢"的感知降到最低，且 gVisor 不可为瘦身而删。

---

## 第 2 篇 · 配置可视化设计稿（HarmonyOS NEXT / ArkTS）

> 目标：给 mihomo 内核套一层图形化配置界面，用户不再手改 `config.yaml`
> 核心机制：mihomo 的 `external-controller` HTTP API + 字段 Schema 驱动表单
> 配套：第 1 篇「E 类」章节

### 2.1 整体架构

```
ArkTS UI 层
  ├─ 路线 A：原生表单（订阅/节点/策略组/开关）—— 高频操作
  └─ 路线 B：ArkWeb 嵌 metacubexd/yacd —— 完整规则编辑兜底
        ↓
配置桥接层（ConfigBridge）
  ├─ HTTP 客户端：@ohos.net.http 请求 127.0.0.1:9090
  ├─ Schema 引擎：字段元数据 → 自动生成表单
  ├─ YAML 解析/序列化
  └─ 配置持久化：Preferences + 沙箱文件
        ↓
mihomo .so（进程内）
  └─ external-controller API（/configs、/proxies、/rules、/group/...）
```

**数据流**
- 读：`GET /configs` / `/proxies` / `/rules` → 渲染界面
- 写：表单变更 → 序列化 YAML → `PUT /configs` 热加载（不重启内核）
- 回读：操作后重新 GET 状态，刷新 UI

---

### 2.2 前置配置（内核侧）

在 mihomo 的 `config.yaml` 中启用：

```yaml
external-controller: 127.0.0.1:9090
secret: <自定义密钥>
external-ui: ./ui          # 可选：路线 B 的面板目录（本地 rawfile，勿用 external-ui-url）
external-controller-cors:  # 路线 B ArkWeb 面板跨域必需；allow-origins 用白名单，严禁 *
  allow-private-network: true
  allow-origins: ["http://localhost"]
```

- 鸿蒙上 `.so` 跑在应用进程内，`127.0.0.1` 即可访问，App 用 `@ohos.net.http` 请求，**不走沙箱外网权限**。
- 设了 `secret` 后，所有请求需带 `Authorization: Bearer <secret>`。

---

### 2.3 字段 Schema 示例（核心设计）

思路：不把 YAML 字段和 UI 一一硬编码，而是用一份元数据描述字段，UI 按元数据自动生成控件。内核加字段时只改元数据，不动界面。

#### 2.3.1 Schema 数据结构（ArkTS 接口）

```typescript
interface FieldSchema {
  key: string;              // YAML 路径，如 'mode'、'dns.enable'
  label: string;            // 中文显示名
  type: 'string' | 'number' | 'boolean' | 'enum' | 'array' | 'text';
  group: string;            // 所属分组（用于分页）
  defaultValue?: any;
  options?: { label: string; value: any }[];  // enum 用
  validator?: (v: any) => boolean | string;   // 返回 true 或错误提示
  widget?: 'switch' | 'select' | 'input' | 'slider' | 'list';
  hint?: string;            // 帮助文案
}

interface GroupSchema {
  name: string;
  label: string;
  fields: FieldSchema[];
}
```

#### 2.3.2 Schema 定义示例

```typescript
const SCHEMA: GroupSchema[] = [
  {
    name: 'general',
    label: '常规',
    fields: [
      {
        key: 'mode',
        label: '代理模式',
        type: 'enum',
        widget: 'select',
        defaultValue: 'rule',
        options: [
          { label: '规则', value: 'rule' },
          { label: '全局', value: 'global' },
          { label: '直连', value: 'direct' },
        ],
      },
      {
        key: 'port',
        label: 'HTTP 代理端口',
        type: 'number',
        widget: 'input',
        defaultValue: 7890,
        validator: (v) => (v > 0 && v < 65536 ? true : '端口需在 1–65535'),
      },
      {
        key: 'allow-lan',
        label: '允许局域网连接',
        type: 'boolean',
        widget: 'switch',
        defaultValue: false,
      },
      {
        key: 'log-level',
        label: '日志级别',
        type: 'enum',
        widget: 'select',
        defaultValue: 'info',
        options: ['silent', 'error', 'warning', 'info', 'debug'].map((v) => ({ label: v, value: v })),
      },
    ],
  },
  {
    name: 'dns',
    label: 'DNS',
    fields: [
      { key: 'dns.enable', label: '启用 DNS', type: 'boolean', widget: 'switch', defaultValue: true },
      { key: 'dns.fake-ip-range', label: 'fake-ip 范围', type: 'string', widget: 'input', defaultValue: '198.18.0.1/16' },
      {
        key: 'dns.nameserver',
        label: 'DNS 服务器',
        type: 'array',
        widget: 'list',
        defaultValue: ['https://223.5.5.5/dns-query', '114.114.114.114'],
      },
      { key: 'dns.enhanced-mode', label: '增强模式', type: 'enum', widget: 'select', defaultValue: 'fake-ip',
        options: [{ label: 'fake-ip', value: 'fake-ip' }, { label: 'redir-host', value: 'redir-host' }] },
    ],
  },
];
```

#### 2.3.3 表单渲染伪代码

```typescript
@Builder
function renderField(field: FieldSchema, config: object) {
  Column() {
    Text(field.label).fontSize(14)
    if (field.widget === 'switch') {
      Toggle({ type: ToggleType.Switch, isOn: getValue(config, field.key) })
        .onChange((v: boolean) => setValue(config, field.key, v))
    } else if (field.widget === 'select') {
      Select(field.options.map(o => ({ value: o.value as string })))
        .onSelect((idx: number) => setValue(config, field.key, field.options[idx].value))
    } else if (field.widget === 'input') {
      TextInput({ text: String(getValue(config, field.key) ?? '') })
        .onChange((v: string) => setValue(config, field.key, coerce(v, field.type)))
    }
    if (field.hint) { Text(field.hint).fontSize(11).fontColor(Color.Gray) }
  }
}
```

要点：`getValue` / `setValue` 支持点分路径（`dns.enable`）读写嵌套对象；提交前遍历所有字段跑 `validator`，有错不写盘。

---

### 2.4 API 调用清单

#### 2.4.1 通用

- Base URL：`http://127.0.0.1:9090`
- 鉴权头：`Authorization: Bearer <secret>`（如设了 secret）
- 配置参考：mihomo 官方文档 `/docs/config.yaml/` 与 RESTful API 章节

#### 2.4.2 读取类

| 方法 | 路径 | 用途 | UI 对应 |
|---|---|---|---|
| GET | `/configs` | 当前完整配置 | 表单初始化回填 |
| GET | `/proxies` | 所有节点与策略组 | 节点列表、延迟展示 |
| GET | `/proxies/{name}` | 单个节点/策略组详情 | 节点详情 |
| GET | `/group` | 所有策略组 | 策略组列表 |
| GET | `/group/{name}` | 某策略组信息（含 `all`、`now`） | 策略组详情、当前选中 |
| GET | `/rules` | 当前规则链 | 规则列表 |
| GET | `/proxies/{name}/delay?url=...&timeout=...` | 单节点延迟测试 | 测速按钮 |
| GET | `/group/{name}/delay?url=...&timeout=...` | 整组延迟测试 | 组测速按钮（注意是 `GET`，非 `PUT`） |
| GET | `/providers/proxies` | 所有代理集合（订阅） | 订阅管理页 |
| GET | `/providers/proxies/{name}` | 单个代理集合详情 | 订阅节点列表 |
| GET | `/providers/rules` | 所有规则集合 | 规则订阅管理 |
| GET | `/connections` / `WS` | 活动连接（`?interval=1000` 推送） | 连接监控（第 5 篇 L1） |
| GET | `/traffic` / `WS` | 实时上下行速率与累计字节 | 流量仪表盘 |
| GET | `/memory` / `WS` | 实时内存占用 | 性能监控 |
| GET | `/logs?level=...` / `WS` | 实时日志（`?format=structured` 结构化） | 日志页、脚本调试 |
| GET | `/dns/query?name=...&type=A` | DNS 查询调试 | 配合 L2 域名嗅探 |
| GET | `/version` | 内核版本（含 `meta` 字段） | 关于页 |

#### 2.4.3 写入类

| 方法 | 路径 | Body | 用途 |
|---|---|---|---|
| PUT | `/configs?force=true` | `{"path": "<config.yaml 绝对路径>"}` | 重载配置（热加载） |
| PUT | `/configs` | `{"payload": "<完整 YAML 文本>"}` | 直接写入配置内容 |
| PATCH | `/configs` | `{"mixed-port": 7890}` | 改单个字段（Schema 单字段保存，比整份 PUT 更安全） |
| PUT | `/proxies/{group}` | `{"name": "<节点名>"}` | 切换策略组选中节点 |
| DELETE | `/proxies/{name}` | — | 清除该代理/策略组的 fixed 固定选择 |
| PUT | `/providers/proxies/{name}` | — | 更新代理集合（重新拉取订阅） |
| PUT | `/providers/rules/{name}` | — | 更新规则集合 |
| PATCH | `/rules/disable` | `{"0": false, "1": true}` | 临时禁用/启用规则（重启失效），key 为规则索引 |
| DELETE | `/connections/{id}` | — | 断开某连接 |
| DELETE | `/connections` | — | 断开全部连接 |
| POST | `/configs/geo` | `{"path": "", "payload": ""}` | 更新 GEO 数据库（**非 `/configs/geoip`**，旧路径会 404） |
| POST | `/cache/fakeip/flush` | — | 清 fake-ip 缓存 |
| POST | `/cache/dns/flush` | — | 清 DNS 缓存 |
| POST | `/restart` | — | 重启内核 |

> 热加载路径：表单序列化 YAML → 写入沙箱 config.yaml（先备份旧文件）→ `PUT /configs?force=true` 指定 path → 校验返回 204 且内核仍存活 → 提交；失败则回滚备份文件并重新加载。
> **路径安全依赖**：官方规定 `path` 若不在 mihomo 工作目录，必须设置环境变量 `SAFE_PATHS` 将其加入安全路径（Windows 分号分隔，其他系统冒号分隔），否则 PUT/PATCH 会被拒绝——沙箱 config.yaml 路径务必提前加入 `SAFE_PATHS`。

#### 2.4.4 封装示例（ArkTS）

```typescript
import http from '@ohos.net.http';

class MihomoApi {
  constructor(private base: string = 'http://127.0.0.1:9090', private secret: string = '') {}

  private async request(method: http.RequestMethod, path: string, body?: object) {
    const req = http.createHttp();
    const header: Record<string, string> = { 'Content-Type': 'application/json' };
    if (this.secret) header['Authorization'] = `Bearer ${this.secret}`;
    try {
      const res = await req.request(`${this.base}${path}`, {
        method, header, extraData: body ? JSON.stringify(body) : undefined,
      });
      if (res.responseCode >= 200 && res.responseCode < 300) {
        return JSON.parse(res.result as string);
      }
      throw new Error(`API ${path} 返回 ${res.responseCode}`);
    } finally {
      req.destroy();
    }
  }

  getConfigs()        { return this.request(http.RequestMethod.GET, '/configs'); }
  getProxies()        { return this.request(http.RequestMethod.GET, '/proxies'); }
  getRules()          { return this.request(http.RequestMethod.GET, '/rules'); }
  selectProxy(group: string, name: string) {
    return this.request(http.RequestMethod.PUT, `/proxies/${encodeURIComponent(group)}`, { name });
  }
  reloadConfig(path: string) {
    return this.request(http.RequestMethod.PUT, '/configs', { path });
  }
}
```

---

### 2.5 避坑清单

1. **API 鉴权**：secret 存 KeyStore/Preferences，不硬编码；所有请求带 Bearer 头。
2. **ArkWeb 本地面板 CORS 必须显式配置**：面板内 fetch 指向 `127.0.0.1:9090` 会触发跨域，须在内核配置里加 `external-controller-cors`。**安全红线**：`allow-origins` 必须是明确白名单（如 `["http://localhost"]`），**严禁 `*` + 空 secret**——这正是 Clash Verge 远程代码执行（RCE）漏洞的成因。同时设非空 `secret`，二者缺一不可。
3. **禁用 `external-ui-url`（RCE 入口）**：面板资源一律走本地 `rawfile`（配 `external-ui` 指向本地目录），**不要用 `external-ui-url` 远程下载面板 ZIP**——该接口存在路径穿越，可导致任意文件写入 RCE。图省事用它等于主动引入严重漏洞。
4. **YAML 格式敏感**：序列化后先本地校验（可用 mihomo `/configs` 试加载），避免写坏导致内核起不来。
5. **热加载回滚**：`PUT /configs` 前备份旧 config；失败自动恢复并重载，界面提示错误。
6. **Schema 版本**：mihomo 升级可能改字段，Schema 单独维护并与内核版本绑定，便于回滚。
7. **沙箱路径 + SAFE_PATHS**：config.yaml 放应用沙箱，传给 `/configs` 的 `path` 必须是内核进程可读的绝对路径，且须加入内核环境变量 `SAFE_PATHS`，否则 PUT/PATCH 拒绝访问。
8. **后台保活关联**：配置变更后若内核被系统杀掉重启（见第 1 篇 C 类），需重新加载持久化配置，避免"改了不生效"。

---

### 2.6 落地顺序建议

1. E1 打通 API 访问（先能 GET /configs 显示版本）
2. E7 定义 Schema 与渲染引擎（框架先立起来）
3. E2/E3/E4 做高频表单（模式、端口、节点切换、测速）
4. E5/E6 复杂 YAML 编辑 + 持久化 + 热加载回滚
5. E8 用 ArkWeb 嵌面板补完整规则编辑
6. 最后按「避坑清单」逐条加固

---

### 2.7 验收标准

- [ ] 用户可在界面切换代理模式、节点、策略组，内核即时生效
- [ ] 节点延迟测试可展示并排序
- [ ] 表单修改后热加载成功，内核不重启、不中断现有连接
- [ ] 配置错误时能校验拦截，失败自动回滚
- [ ] 内核被系统杀掉重启后，已保存配置自动恢复
- [ ] secret 不明文存储，API 请求均带鉴权

---

## 第 3 篇 · 类 Surge 插件系统设计稿

> 目标：给客户端加一套脚本扩展能力，让用户/第三方用 JS 在代理生命周期关键节点挂钩，实现请求改写、mock、策略切换、定时任务等——对标 Surge 的 Script 系统。
> 适用工程：Go mihomo 内核（c-shared `.so`）+ ArkTS UI，运行于 HarmonyOS NEXT。
> 配套：第 1 篇「F 类」章节

### 3.1 硬约束与结论先行

**最重要的结论：脚本引擎不能放在 ArkTS 里。**

HarmonyOS 的 ArkTS 为了静态化和安全，**彻底禁用了 `eval`、`new Function`、动态 `import`**，App 层根本没有办法执行用户提供的 JS 字符串（编译期就过不了，应用市场审核也红线）。所以引擎必须放在两个"能执行动态代码"的地方：

| 载体 | 能不能执行动态 JS | 定位 |
|---|---|---|
| ArkTS | ❌ 禁用 eval / new Function / 动态 import | 只做 UI 与调度 |
| Go 内核（内嵌 JS 引擎） | ✅ | 跑碰流量的钩子 |
| ArkWeb WebView | ✅ `runJavaScript` | 跑不碰流量的任务 |

**Surge 脚本系统的三要素**（照抄这个模型就不会跑偏）：

1. **钩子点**：脚本在代理流程的哪个位置被调用；
2. **引擎**：用什么执行 JS；
3. **契约**：注入哪些全局对象、脚本如何把结果交回（`$done`）。

> **⚠️ 重要澄清——mihomo 没有可直接复用的 Surge 式脚本段，流量钩子必须自建**：经核实，mihomo **已移除 Clash Premium 的 Script 模式**（Expr/Starlark shortcuts），也不存在面向用户的原生 `script:` 配置预处理段；Clash Verge 的"Merge / Script"是**客户端层**的 JS 覆写（在客户端进程里执行），不是内核能力。因此：
> - **流量拦截类脚本**（`http-request`/`http-response`/`rule`/`dns`，需同步拦截改写真实流量）→ 内核侧**自建 goja 钩子**（即本篇主体方案），**这不是重复造轮子**，因为内核本就不提供该能力；
> - **配置预处理/覆写类需求**（生成/改写 config、订阅筛选）→ 在 App 侧用 ArkWeb JS 引擎、或 Go 侧 goja 自行实现，**不要指望内核原生段**；
> - **体积**：goja 是否已随 mihomo 编进二进制需实测（`go list -m all | grep goja`）。若已存在，自建钩子复用同版本可不额外增大 `.so`；若不存在，自引 goja/quickjs 会增大体积，按第 1 篇 D 类做成可选加载的插件包。

---

### 3.2 整体架构：双引擎

按"钩子是否碰真实流量"拆成两条路，这是整个设计的主干：

```
                          ┌─────────────────────────────────────┐
                          │  ArkTS UI（配置面板 / 脚本管理）      │
                          │  · 声明脚本 [Script]                 │
                          │  · 展示日志 / 启停插件               │
                          └──────────────┬──────────────────────┘
                                         │ 写 config 扩展段
                          ┌──────────────▼──────────────────────┐
                          │  Go mihomo 内核 (.so)                │
                          └──────┬───────────────────┬───────────┘
                                 │                   │
              ┌──────────────────▼──────┐   ┌────────▼──────────────────┐
              │ 引擎 A：goja（进程内）    │   │ 引擎 B：ArkWeb runJavaScript│
              │ http-request/response    │   │ event / cron / generic     │
              │ rule / dns（碰流量）      │   │（不碰流量，调 API）         │
              └──────────────────┬──────┘   └────────┬──────────────────┘
                                 │                   │
                    ┌────────────▼────────┐  ┌──────▼──────────────────┐
                    │ 注入 $request/      │  │ 注入桥接 → external-     │
                    │ $response/$done/    │  │ controller API           │
                    │ $httpClient         │  │ ($surge.setSelectGroup…) │
                    └─────────────────────┘  └─────────────────────────┘
```

**为什么这样分**：碰流量的钩子必须在内核进程里同步拦截、改写、放行；而 event/cron/generic 只是定时或事件触发后调 API，放 App 层最省事，不必让它们进入内核。

---

### 3.3 钩子注入点说明

Surge 的 7 类脚本，在本工程里的落点：

| 类型 | 触发时机 | 引擎 | 在 mihomo 的接入点 | 能否改 body |
|---|---|---|---|---|
| `http-request` | 请求发出前 | goja | HTTP 出站处理链，读 `$request` → 返回改写请求 | 需 MITM |
| `http-response` | 响应返回客户端前 | goja | HTTP 入站回写链，读 `$response` → 返回改写响应 | 需 MITM |
| `rule` | 分发规则判定时 | goja | 自定义 rule type，脚本返回策略名 | — |
| `dns` | DNS 解析时 | goja | DNS 解析流程，可返回自定义 IP / 拒绝 | — |
| `event` | 网络切换等系统事件 | ArkWeb | App 监听系统事件 → 跑脚本 | 不适用 |
| `cron` | 定时触发 | ArkWeb | 鸿蒙后台定时器触发 | 不适用 |
| `generic` | 手动/其他触发 | ArkWeb | App 主动调用 | 不适用 |

**MITM 是硬约束**：HTTPS 请求在不解密时内核只看到 `CONNECT host:443`，脚本无法读写 body。要改 HTTP(S) 内容必须开启 mihomo 的 `mitm` 配置并让用户在设备上安装、信任自签 CA。这一步在鸿蒙上比 iOS 繁琐，需要在 App 里做引导向导。

---

### 3.4 脚本声明格式

对齐 Surge 的 `[Script]` 段，放在 config 的扩展段（由 E 类配置可视化面板管理，不手写）。注意：这是本工程**自定义**的扩展段，与 mihomo 已移除的 Clash Script 模式无关，内核不会原生解析，需由自建钩子层读取并调度：

```yaml
# config.yaml 扩展段
script:
  scripts:
    - name: "响应去广告"
      type: http-response
      pattern: ".*\\.ads\\.example\\.com.*"   # 正则匹配 URL
      script-path: "scripts/no_ads.js"         # 相对脚本包根目录
      timeout: 5                               # 秒
      requires-body: true                      # 是否读取 body（影响性能）
      max-size: 1048576                        # body 上限，超过跳过，默认 1MB
      argument: ""                             # 可选，注入 $argument

    - name: "每日选路"
      type: cron
      cron: "0 9 * * *"                        # 每天 9 点
      script-path: "scripts/daily_route.js"
```

字段说明：

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | 是 | 脚本显示名 |
| `type` | 是 | 7 类之一 |
| `pattern` | http-* / rule / dns 必填 | 正则，匹配 URL / 域名 |
| `script-path` | 是 | 脚本文件路径（相对插件包根目录） |
| `timeout` | 否 | 执行超时（秒），超时按 abort 处理 |
| `requires-body` | 否 | 是否把 body 读进脚本，默认 false |
| `max-size` | 否 | body 大小上限，防止大响应拖慢 |
| `cron` | cron 必填 | cron 表达式 |
| `argument` | 否 | 注入到 `$argument` 的字符串 |

---

### 3.5 全局对象 API 清单（统一契约）

**这是设计的核心**：无论跑在 goja 还是 ArkWeb，脚本看到的是同一套全局对象，脚本才能跨端复用、插件生态才立得住。

#### 3.5.1 请求/响应对象

**`$request`**（http-request 注入）

| 属性 | 类型 | 说明 |
|---|---|---|
| `url` | string | 完整 URL |
| `method` | string | HTTP 方法 |
| `headers` | object | 请求头键值 |
| `body` | string | 请求体（仅 requires-body=true） |
| `ip` | string | 目标 IP（若有） |

**`$response`**（http-response 注入）

| 属性 | 类型 | 说明 |
|---|---|---|
| `status` | number | HTTP 状态码 |
| `headers` | object | 响应头键值 |
| `body` | string | 响应体（仅 requires-body=true） |

#### 3.5.2 回调 `$done(result)`（契约核心）

脚本**必须调用** `$done()` 把结果交回，否则超时 abort。不同钩子返回结构不同：

| 钩子 | `$done` 参数 | 效果 |
|---|---|---|
| http-request | `{ url, method, headers, body }` | 改写后继续发出 |
| http-response | `{ status, headers, body }` | 改写后返回客户端 |
| 任意 | `{ abort: true }` | 中断请求/响应 |
| http-* | `{ response: { status, headers, body } }` | **mock**：不发真实请求，直接返回该响应 |

#### 3.5.3 工具与能力对象

| 全局 | 方法 | 作用 | 内核侧实现 | App 侧实现 |
|---|---|---|---|---|
| `$httpClient` | `get(url, opts, cb)` / `post(url, opts, cb)` | 脚本发起 HTTP 请求 | 内核出站（复用 mihomo 拨号器） | `@ohos.net.http` |
| `$surge` | `setSelectGroupPolicy(group, name)` | 切换策略组节点 | 直接调内核函数 | `PUT /proxies/{group}` |
| `$surge` | `getSelected(group)` | 查询当前选中节点 | 内核查询 | `GET /proxies` 解析 |
| `$surge` | `resolveHost(host)` | DNS 解析 | 内核 DNS 模块 | 走 API |
| `$persistentStore` | `set(k,v)` / `get(k)` / `remove(k)` | 脚本持久化 | 内核配置文件 | `Preferences` |
| `$argument` | string | 声明里的 `argument` | 声明解析 | 同 |
| `$script` | object | 脚本元信息（name/type/path） | 声明解析 | 同 |
| `$notification` | `post(title, body)` | 发通知 | 回调 ArkTS 通知 | `@ohos.notificationManager` |
| `console` | `log(...)` | 调试日志 | 转发到内核日志 | `hilog` |

> 注入方式：goja 侧用 `vm.Set("$done", fn)` 把 Go 函数挂成 JS 全局；ArkWeb 侧用 `runJavaScript` 前先注入 bridge 对象，脚本通过它调 API。两边的对象方法名保持一致。

---

### 3.6 `$done` 契约示例（脚本怎么写）

**示例 1：http-response 去广告（改写 body）**

```javascript
// scripts/no_ads.js  —— ES5 风格，兼容 goja
$httpClient.get("https://api.example.com/ad-list", function (err, resp, data) {
  if (err) { $done({}); return; }
  var body = $response.body || "";
  // 简单字符串替换；复杂场景用正则
  body = body.replace(/<script[^>]*ad[^>]*><\/script>/gi, "");
  $done({ status: $response.status, headers: $response.headers, body: body });
});
```

**示例 2：http-request 修改请求头**

```javascript
var headers = $request.headers;
headers["X-Client"] = "harmony-mihomo";
$done({ url: $request.url, method: $request.method, headers: headers, body: $request.body });
```

**示例 3：mock 响应（不发真实请求）**

```javascript
$done({ response: { status: 200, headers: { "Content-Type": "application/json" }, body: '{"ok":true}' } });
```

**示例 4：cron 每日选路（ArkWeb 侧，$surge 映射 API）**

```javascript
var hour = new Date().getHours();
var group = "PROXY";
var target = hour >= 8 && hour < 18 ? "工作节点" : "夜间节点";
$surge.setSelectGroupPolicy(group, target);
$notification.post("自动选路", "已切换到 " + target);
$done({});
```

**强制约定**：所有脚本结尾必须调用一次且仅一次 `$done(...)`；超时未调用则引擎按 `{ abort: true }` 处理，避免请求悬挂。

---

### 3.7 goja 集成代码骨架（内核侧）

> 目标：把 `http-request` / `http-response` 钩子接进 mihomo 的 HTTP 处理链，脚本编译缓存复用。
> 复用提示：mihomo 内核是否已含 goja 需实测（`go list -m all | grep goja`）。若已含，自建钩子用 `replace` 指向同一 goja 版本即可复用、不增体积；若不含，则作为独立依赖引入（会增大 `.so`，按 D 类做成可选插件包）。mihomo 无原生 Surge 式脚本段，以下骨架为自建实现。

**1. 引擎封装（每种脚本一个VM实例 + 缓存 Program）**

```go
package scriptengine

import (
    "sync"
    "github.com/dop251/goja"
)

// Program 缓存，避免每条请求重新编译脚本
var programCache sync.Map // key: scriptPath -> *goja.Program

func compile(path, src string) (*goja.Program, error) {
    if p, ok := programCache.Load(path); ok {
        return p.(*goja.Program), nil
    }
    p, err := goja.Compile(path, src, false)
    if err != nil {
        return nil, err
    }
    programCache.Store(path, p)
    return p, nil
}
```

**2. 请求钩子入口（注入 `$request` / `$done`，捕获结果）**

```go
// RunHTTPRequest 在请求发出前调用，返回改写后的请求
func RunHTTPRequest(scriptPath, src string, req *Request) (*Request, error) {
    prog, err := compile(scriptPath, src)
    if err != nil {
        return req, err
    }
    vm := goja.New()

    // 注入 $request
    vm.Set("$request", map[string]interface{}{
        "url":     req.URL,
        "method":  req.Method,
        "headers": req.Headers,
        "body":    req.Body,
    })

    // 注入 $done：捕获脚本回传的结果
    var result Request
    doneCalled := false
    vm.Set("$done", func(v goja.Value) {
        doneCalled = true
        // 用 vm.ExportTo 把 v 转成 Request（略）
        _ = vm.ExportTo(v, &result)
    })

    // 注入 $httpClient / $surge / $persistentStore ...（同法 vm.Set）

    if _, err = vm.RunProgram(prog); err != nil {
        return req, err
    }
    if !doneCalled { // 超时/未回调 → abort
        return nil, ErrAborted
    }
    return &result, nil
}
```

**3. 接入 mihomo 处理链的挂点（概念位置，需按实际版本调整）**

| 钩子 | 挂点（mihomo 源码大致位置） | 动作 |
|---|---|---|
| http-request | 出站连接的请求写出前（transport / outbound） | `req = RunHTTPRequest(...)`，用返回值继续 |
| http-response | 入站写回客户端前（HTTP 代理 handler） | `resp = RunHTTPResponse(...)` |
| rule | `rules` 包新增自定义 rule type | 脚本返回策略名参与匹配 |
| dns | `dns` 包 resolver 前置 | 脚本返回 IP 或拒绝 |

> 注意：mihomo 升级会改内部包结构，挂钩点需随之适配。建议把脚本钩子层写成独立包，通过窄接口与内核耦合，减少升级冲突面。

**4. 超时与并发**

- 每次执行用独立 `goja.VM`（goja VM 非并发安全），请求级创建、返回即丢弃；Program 缓存复用编译结果即可。
- 用 `time.AfterFunc(timeout, ...)` 或 goroutine + select 做超时，超时强制返回 `{ abort: true }`。
- `requires-body=true` 时先判断 `Content-Length` 与 `max-size`，超限直接跳过脚本。

---

### 3.8 ArkWeb 任务类脚本骨架（App 侧）

```typescript
// 1. 注入桥接：让脚本里的 $surge / $notification 能调到 App 能力
const bridge = `
  window.$surge = {
    setSelectGroupPolicy: function(group, name) {
      return nativeBridge.call('PUT', '/proxies/' + encodeURIComponent(group), { name: name });
    },
    getSelected: function(group) {
      return nativeBridge.call('GET', '/proxies/' + encodeURIComponent(group));
    }
  };
  window.$notification = { post: function(t, b) { nativeBridge.notify(t, b); } };
  window.$done = function() {};
`;
await webController.runJavaScript(bridge);

// 2. 加载并执行 cron/event/generic 脚本
const scriptSrc = await readScriptFromRawfile('scripts/daily_route.js');
await webController.runJavaScript(scriptSrc);

// 3. nativeBridge.call 内部用 @ohos.net.http 请求 127.0.0.1:9090，带 Bearer secret
```

- 静态资源（脚本、桥接）放 `rawfile`，用 `file://` 或本地 http 加载。
- cron 用鸿蒙后台定时器（`backgroundTask` / `@ohos.resourceschedule.backgroundTaskManager`）触发，触发后调用上面的执行流程。
- event 监听网络变化等系统事件，同样触发脚本。

---

### 3.9 避坑清单

1. **绝不在 ArkTS 里 `eval` 脚本**——编译期就过不了，只有 goja / ArkWeb 两条路。
2. **goja 是 ES5.1**：不支持 async/await，箭头函数、let/const 等特性支持有限。脚本按 ES5 风格写（用 `var`、`function`、回调）；要 ES2020 就换 quickjs-go（引入 cgo，增加集成与体积成本）。
3. **MITM 证书**：改 HTTPS body 必须安装并信任自签 CA，鸿蒙上步骤繁琐，做好引导向导；不装证书就只能改明文 HTTP。
4. **性能**：`requires-body=true` 把整个 body 读进内存，pattern 收窄 + 设 `max-size`；否则每条大响应都拖慢，与 B 类启动/性能目标冲突。
5. **体积**：嵌入 goja/quickjs 增大 `.so`，与 D 类体积优化目标冲突——做成可选加载的插件包，别默认打进主包。
6. **内核升级**：挂钩点依赖 mihomo 内部包结构，升级易冲突。脚本层独立成包 + 窄接口耦合，降低适配成本。
7. **脚本安全**：脚本能力大（改流量、调 API），插件包要来源可信；可加签名校验、沙箱限制（禁用 `$httpClient` 访问内网等），别跑来路不明的脚本。
8. **超时必兜底**：脚本未调 `$done` 会悬挂请求，引擎必须超时 abort。
9. **统一契约测试**：同一脚本在 goja 和 ArkWeb 两端行为要一致，建一组兼容性测试脚本回归。
10. **别指望内核原生脚本段**：mihomo 无 Surge 式原生脚本段（已移除 Clash Script 模式），流量钩子必须自建；goja 依赖是否已在内核二进制里需实测，复用可省体积（见 3.1 澄清、3.7）。

---

### 3.10 落地顺序与验收标准

**落地顺序**

1. 先做统一契约定义（3.5）与脚本声明解析（3.4）——这是骨架；
1.5 **先实测 goja 依赖状态**（`go list -m all | grep goja`），确认能否复用内核已有 goja 以控制体积；配置预处理需求用 App 侧 ArkWeb 或 Go 侧 goja 自行实现（内核无原生段）；
2. 内核侧复用/集成 goja，打通 http-request / http-response 两个最常用流量钩子（F1/F3）；
3. 配置可视化面板增加脚本管理页（F6，依赖 E 类）；
4. App 侧 ArkWeb 桥接，跑 event/cron/generic（F4）；
5. MITM 向导（F2）与 `$persistentStore` 持久化（F7）；
6. 插件包分发/启停/更新与安全校验（F8）；
7. rule / dns 钩子补齐。

**验收标准**

- [ ] 一份 http-response 脚本能成功改写响应 body（开 MITM 后）
- [ ] 所有脚本都正确调用 `$done`，未调用时超时 abort、请求不悬挂
- [ ] 同一脚本在 goja 与 ArkWeb 两端行为一致（契约测试通过）
- [ ] `requires-body` + `max-size` 生效，大响应不拖慢
- [ ] cron 脚本定时触发并成功调 API 切节点
- [ ] 插件包可启停/更新，来源校验生效
- [ ] 内核升级后脚本层适配成本可控（窄接口隔离）

---

### 3.11 一句话总结（第 3 篇）

类 Surge 插件系统的本质 = **钩子点 + 引擎 + 统一脚本契约**；鸿蒙上因 ArkTS 禁用动态代码执行，必须用"**内核 goja 管流量钩子 + ArkWeb 管任务钩子**"的双引擎，给两端脚本注入同一套全局对象；**mihomo 无原生 Surge 式脚本段（已移除 Clash Script 模式），流量钩子必须自建**，goja 依赖能否复用内核已有的需实测以控制体积，再补配置面板、MITM 向导和插件包管理，同时盯住体积（与 D 类冲突）和内核升级适配这两个长期成本。

---

## 第 4 篇 · MCP 集成设计稿

> 目标：把 mihomo 的能力以标准协议开放给 AI 客户端（Claude / Cursor / WorkBuddy 等），让 AI 能查节点、切策略、看连接。
> 核心机制：把 `external-controller` REST API 包装成 MCP Server 的 `tools`，无需改动内核。
> 配套：与第 5 篇抓包功能共享数据（暴露 `get_recent_connections` 等工具给 AI 分析）。

### 4.1 定位与数据链路

MCP（Model Context Protocol）是 AI 客户端调用外部工具的标准协议。本工程要做的是**薄封装**——不碰内核逻辑，只把已有 API 映射成工具：

```
AI 宿主 (Claude / Cursor)
        ↓  MCP 协议 (JSON-RPC)
MCP Server（你开发，可实现为独立进程 / 内核侧模块）
        ↓  本地调用 REST
mihomo external-controller (127.0.0.1:9090)
        ↓
mihomo 内核（节点 · 连接 · 规则 · 配置）
```

**关键认知**：MCP Server 的价值在"描述"而非"实现"——工具叫什么、参数怎么定义、描述写得多清楚，决定 AI 用得准不准。

---

### 4.2 传输方式选型

| 传输 | 形态 | 鉴权 | 适用 | 本工程 |
|---|---|---|---|---|
| **stdio** | AI 宿主拉起本地子进程，走标准输入输出 | 可选（单用户从环境变量读凭据） | 本地单用户集成 | ✅ **首选**——本机场景最简单，无 HTTP 面 |
| Streamable HTTP | 独立 HTTP 进程，POST + 可选 SSE | 绑 127.0.0.1 + Origin 校验 / OAuth 2.1 | 远程、多客户端 | 备选（需对外开放时） |

- **协议版本**：以 2026-07-28 修订版为准——**无状态**（每个请求自带 `_meta`：协议版本、客户端信息、能力），服务端不得依赖同一连接上更早的请求。
- SDK 推荐 **TypeScript**（`@modelcontextprotocol/sdk`，文档与示例最全）或 **Python**（`mcp` 包）；若要与内核同进程可用 Go 的 `mcp-go`。

---

### 4.3 工具集设计（核心工作）

把高频操作映射成工具，每个工具写清 name / description / 参数 Schema：

| 工具名 | 映射的 mihomo API | 参数 | 作用 |
|---|---|---|---|
| `list_proxies` | `GET /proxies` | — | 列出节点与策略组 |
| `select_proxy` | `PUT /proxies/{group}` | `group`, `name` | 切换策略组选中节点 |
| `list_connections` | `GET /connections` | — | 查活动连接 |
| `get_recent_connections` | `GET /connections`（聚合） | `limit`, `process?` | 抓包数据供 AI 分析（见第 5 篇） |
| `close_connection` | `DELETE /connections/{id}` | `id` | 断开连接 |
| `test_delay` | `GET /proxies/{name}/delay` | `name`, `url?` | 节点测速 |
| `get_rules` | `GET /rules` | — | 查当前规则链 |
| `reload_config` | `PUT /configs` | `path` | 热重载配置 |
| `get_version` | `GET /version` | — | 内核版本 |
| `update_subscription` | `PUT /providers/proxies/{name}` | `name` | 更新订阅（重拉节点） |
| `get_traffic` | `GET /traffic` | — | 实时上下行速率与累计流量 |
| `test_group_delay` | `GET /group/{name}/delay` | `group`, `url?` | 整组测速 |

**工具设计原则**：
- 描述写清楚"什么时候用"，让模型自行判断调用时机；
- 输入做校验、输出做脱敏（**绝不把 secret、Cookie、Authorization 吐给模型**）；
- 出错用 `isError: true` 返回可自我纠正的信息；未知工具按协议错误 `-32602` 处理。

---

### 4.4 Server 代码骨架（TypeScript SDK）

```typescript
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";

const BASE = "http://127.0.0.1:9090";
const SECRET = process.env.MIHOMO_SECRET || "";

async function api(method: string, path: string, body?: object) {
  const res = await fetch(BASE + path, {
    method,
    headers: {
      "Content-Type": "application/json",
      ...(SECRET ? { Authorization: `Bearer ${SECRET}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) throw new Error(`API ${path} -> ${res.status}`);
  return res.status === 204 ? null : res.json();
}

const server = new McpServer({ name: "mihomo-mcp", version: "1.0.0" });

server.tool("list_proxies", "列出所有节点与策略组，用于选择节点前查询", {}, async () => {
  const data = await api("GET", "/proxies");
  return { content: [{ type: "text", text: JSON.stringify(data.proxies) }] };
});

server.tool("select_proxy", "切换某策略组的选中节点", {
  group: z.string().describe("策略组名称"),
  name: z.string().describe("目标节点名"),
}, async ({ group, name }) => {
  await api("PUT", `/proxies/${encodeURIComponent(group)}`, { name });
  return { content: [{ type: "text", text: `已将 ${group} 切换到 ${name}` }] };
});

server.tool("get_recent_connections", "获取最近连接供流量分析", {
  limit: z.number().optional().describe("返回条数"),
}, async ({ limit }) => {
  const data = await api("GET", "/connections");
  const rows = (data.connections || []).slice(0, limit ?? 20).map((c: any) => ({
    host: c.metadata.host, process: c.metadata.process,
    rule: c.rule, chain: c.chains, up: c.upload, down: c.download,
  }));
  return { content: [{ type: "text", text: JSON.stringify(rows) }] };
});

await server.connect(new StdioServerTransport());
```

> 输出只挑安全字段（host/process/rule/流量），不回传源 IP、完整进程路径、secret——避免敏感信息进入模型上下文。

---

### 4.5 规范要点与避坑

1. **无状态**：2026-07-28 版无协议层会话，别依赖连接状态；跨请求状态用显式句柄当工具参数传回。
2. **stdio 免鉴权**：本地单用户子进程从环境变量读凭据即可，不实现 HTTP 授权流程。
3. **Streamable HTTP 安全**：绑 `127.0.0.1`、校验 `Origin` 头防 DNS 重绑定，无效 Origin 返回 403；多用户场景上 OAuth 2.1 资源服务器（受保护资源元数据 + 令牌受众绑定）。
4. **工具输出脱敏**：secret / Cookie / Authorization / 内网拓扑不进模型上下文。
5. **工具输入校验**：失败返回 `isError: true`，让 AI 能读懂错误自我纠正。
6. **并发与限流**：AI 可能高频调用，对 `select_proxy` 这类有副作用工具加去重/限流。
7. **与内核共存**：MCP Server 走本地回环调用 API，不占 TUN 流量；stdio 形态下作为独立进程被 AI 宿主拉起，注意鸿蒙上是否有对应进程启动能力（若无，改用 Streamable HTTP 常驻）。

---

### 4.6 与抓包功能联动

MCP 与抓包共用 mihomo 的数据源，联动后能产生 1+1>2 的价值：

- `get_recent_connections` 工具直接复用第 5 篇 `/connections` 的数据，让 AI 帮你分析"哪个 App 在偷跑流量""某域名走了哪条链"。
- 抓包面板提供数据、MCP 提供自然语言交互——用户问"帮我看看微信用了多少流量"，AI 调工具即可回答。
- 两者都依赖 `external-controller` + `secret`，鉴权配置统一维护（见第 2 篇 2.2）。

---

### 4.7 落地顺序与验收标准

**落地顺序**：先定传输（stdio）→ 打通 2–3 个只读工具（`list_proxies`/`get_version`）验证链路 → 补副作用工具（`select_proxy`）→ 接入抓包数据（`get_recent_connections`）→ 最后做脱敏与安全加固。

**验收标准**

- [ ] AI 客户端能发现并调用工具，返回正确结果
- [ ] `select_proxy` 切换节点后内核即时生效
- [ ] 工具输出不含 secret / Cookie / 源 IP 等敏感字段
- [ ] 无状态调用下连续多次请求结果一致
- [ ] Streamable HTTP 形态下无效 Origin 返回 403
- [ ] `get_recent_connections` 能返回抓包数据且供 AI 正确解读

---

### 4.8 一句话总结（第 4 篇）

MCP 集成的本质是**把 `external-controller` API 薄封装成工具**——不碰内核、靠工具描述与参数 Schema 决定 AI 用得准不准；本地选 stdio、遵循 2026-07-28 无状态规范、输出严格脱敏；与抓包数据共享 `connections` 数据源后，能让 AI 用自然语言做流量分析。

---

## 第 5 篇 · 抓包功能设计稿

> 目标：让用户在端上查看经过代理的流量——连接、域名、报文，按需要选深度。
> 核心认知：**不用重装抓包库**。mihomo 内核本就在处理全部流量，你只需把它的三条数据管道接出来。
> 配套：MITM 向导与第 3 篇插件系统 F2 共用；数据可被第 4 篇 MCP 工具复用。

### 5.1 结论与三层深度

按"能看到多少"分三层，**L1+L2 零风险先做，L3 谨慎评估**：

| 层 | 名称 | 数据源 | 能看到 | 风险 / 前置 |
|---|---|---|---|---|
| **L1** | 连接元数据 | `/connections` REST / WebSocket | 域名、IP、进程、命中规则、代理链、上下行流量 | 零风险；需 `find-process-mode: always` |
| **L2** | 域名嗅探 | config 的 `sniffer` | 加密流量里的真实域名（补全 L1 里显示 IP 的条目） | 零成本，配置开启即可 |
| **L3** | 完整报文 | mihomo `mitm` | 完整 HTTP(S) body，可读写 | 需装自签 CA、用户信任；SSL Pinning App 抓不到 |

---

### 5.2 L1：连接元数据（最实用）

- **数据源**：`GET /connections` 或 WebSocket `ws://127.0.0.1:9090/connections?interval=1000`——**推送比轮询省资源**，端上首选 WS。
- **WS 鉴权**：设了 `secret` 后 WS 同样需鉴权，连接时带 `?token=<secret>` 或在 `Authorization: Bearer <secret>` 头里带上（以官方为准），否则握手 401；端上 `@ohos.net.webSocket` 连接时在 header 中附带。
- **每条连接字段**：`id`、`metadata`（host / process / processPath / 源目地址端口）、`rule`、`rulePayload`、`chains`（代理链）、`upload`、`download`、`start`。
- **关键前置**：配置里开 `find-process-mode: always`，否则 `process` 大量是 `unknown`，进程聚合失去意义。
- **端上实现**：ArkTS 用 `@ohos.net.webSocket` 订阅，渲染实时连接列表，支持搜索、按进程/域名聚合、断流（调 `DELETE /connections/{id}`）。
- **覆盖度**：这一层已满足 80% 的"看流量走向"需求，**多数场景不必上 MITM**。

---

### 5.3 L2：域名嗅探

- 开启 config 的 `sniffer`（协议 TLS / HTTP / QUIC，配 `force-domain`、`skip-domain`、`port-whitelist`）。
- 作用：fake-ip 模式或纯 IP 连接时，从流量初始字节里嗅出域名，回填到 L1 的 `host` 字段。
- 成本：零额外代码，只改配置；数据仍走 L1 的 `/connections` 展示。
- 注意：嗅探基于 peek 初始字节，对握手延迟有轻微影响，按 `skip-*` 规则收窄范围。

---

### 5.4 L3：完整报文（MITM，谨慎）

- 开启 mihomo 的 `mitm` 配置 + 让用户**安装并信任自签 CA**——这是解密 HTTPS、看/改 body 的硬前提。
- **与插件系统共用**：这正是第 3 篇 F2 依赖的同一套 MITM 能力，**做一个统一的证书安装向导**，别做两套。
- 报文能力：查看请求/响应头与 body；配合第 3 篇脚本钩子可改写（rewrite / mock）。
- 脱敏要求：存储前过滤 `Authorization`、`Cookie`、token 等字段；落盘加密，别明文写沙箱。

---

### 5.5 面板与数据存储

- **面板**：ArkTS 连接列表 + 详情（域名、进程、规则、链路、流量）；L3 增加报文查看页。
- **导出**：流式写文件（HAR / 自定义 JSON），避免全量堆内存；大列表分页渲染。
- **资源控制**：限制 WS 历史连接数、定时清理过期条目，控制端上内存与耗电。
- **联动 MCP**：面板数据与第 4 篇 `get_recent_connections` 工具同源，AI 可自然语言查询。

---

### 5.6 避坑清单

1. **SSL Pinning 抓不到**：微信、银行类等做了证书固定的 App，装 CA 也无效，需 Frida 绕过——鸿蒙上更难且可能违反应用条款，**别作为产品承诺**。
2. **区分"抓包"与"连接监控"**：只看流量走向用 L1 足够；上 MITM 显著增加复杂度与合规风险，按需启用、默认关闭。
3. **进程识别前置**：不开 `find-process-mode: always` 则 `process` 大量 unknown，L1 价值大打折扣。
4. **端上资源**：全量抓包内存/耗电压力大，限制连接数 + 历史清理 + 流式导出。
5. **敏感数据**：报文含大量隐私（账号、Cookie、正文），脱敏 + 加密落盘 + 明确告知用户数据仅在本地。
6. **MITM 向导复用**：与插件系统共用证书安装流程，避免用户装两次证书、两套信任链。
7. **合规**：抓包功能可能被用于嗅探他人流量，产品层面需用户确认"仅分析自身设备流量"。

---

### 5.7 落地顺序与验收标准

**落地顺序**：L1（WS 订阅 + 连接列表，零风险）→ 开 `find-process-mode` 补全进程 → L2（sniffer 补全域名）→ MITM 向导（与插件系统共用）→ L3 报文查看 + 脱敏 → MCP 工具联动。

**验收标准**

- [ ] WebSocket 能实时收到连接更新，列表流畅不卡顿
- [ ] 开启 `find-process-mode: always` 后进程名正常显示
- [ ] sniffer 开启后纯 IP 连接能回填域名
- [ ] 装自签 CA 后能解密 HTTPS 查看 body（L3）
- [ ] 报文导出前 Authorization / Cookie 已脱敏
- [ ] SSL Pinning App 抓不到时有明确提示，不误导用户
- [ ] L1 默认可用、MITM 默认关闭且需用户主动开启

---

### 5.8 一句话总结（第 5 篇）

抓包的本质是**把 mihomo 已有的三条数据管道接出来**，而非重装抓包库：L1 用 `/connections` WS 做连接监控（零风险、覆盖 80% 需求）、L2 用 sniffer 补域名、L3 用 MITM 看报文（需自签 CA、与插件系统共用向导）；默认 L1、按需 L3，端上注意资源控制、数据脱敏与合规，并可经 MCP 工具让 AI 做流量分析。

---

## 第 6 篇 · 接口速查总表

> 把五篇散落的 API 与关键配置集中到一处，方便开发对照。**基线：mihomo v1.19.x，接口以 `wiki.metacubex.one/api/` 为准。**
> 本表已按官方文档校正：更新 GEO 是 `/configs/geo`（非 `/configs/geoip`），组测速是 `GET /group/{name}/delay`（非 PUT）。

### 6.1 通用约定

| 项 | 值 |
|---|---|
| 监听地址 | `external-controller: 127.0.0.1:9090`（.so 在应用进程内，本机回环即可） |
| 鉴权 | 非空 `secret`，所有请求带 `Authorization: Bearer <secret>` |
| 跨域 | `external-controller-cors: { allow-private-network: true, allow-origins: [...] }`；**白名单禁 `*`**，防 RCE |
| GEO 更新 | `POST /configs/geo` |
| 路径安全 | config 不在工作目录时须设 `SAFE_PATHS`（Windows 分号 / 其他冒号分隔） |

### 6.2 配置类

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/configs` | 读运行配置（port/mixed-port/mode/tun 等） |
| PUT | `/configs?force=true` | 重载配置（`{"path":...}` 或 `{"payload":...}`） |
| PATCH | `/configs` | 改单字段，如 `{"mixed-port":7890}` |
| POST | `/configs/geo` | 更新 GEO 数据库 |
| POST | `/restart` | 重启内核 |
| GET | `/version` | 版本信息（`meta`/`version`） |

### 6.3 代理与策略组

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/proxies` | 所有节点与策略组 |
| GET | `/proxies/{name}` | 单个节点/组详情 |
| PUT | `/proxies/{name}` | 选择节点 / 切策略组 |
| DELETE | `/proxies/{name}` | 清除 fixed 固定选择 |
| GET | `/proxies/{name}/delay?url=&timeout=` | 单节点测速 |
| GET | `/group` | 所有策略组 |
| GET | `/group/{name}/delay?url=&timeout=` | 整组测速（组级延迟） |
| GET | `/providers/proxies` | 所有代理集合（订阅） |
| GET | `/providers/proxies/{name}` | 单集合详情 |
| PUT | `/providers/proxies/{name}` | 更新订阅（重拉节点） |
| GET | `/providers/proxies/{name}/healthcheck` | 触发集合健康检查 |
| GET | `/providers/proxies/{p}/{name}` | 集合内指定代理详情 |
| GET | `/providers/proxies/{p}/{name}/healthcheck` | 集合内指定代理测速 |

### 6.4 规则类

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/rules` | 规则链（含 `disabled`/`hitCount` 等 extra） |
| PATCH | `/rules/disable` | 临时禁用/启用，`{"0":false,"1":true}`，重启失效 |
| GET | `/providers/rules` | 所有规则集合 |
| PUT | `/providers/rules/{name}` | 更新规则集合 |

### 6.5 连接与流量

| 方法 | 路径 | 说明 |
|---|---|---|
| GET / WS | `/connections?interval=1000` | 活动连接（L1 抓包数据源，含 metadata/chains/rule） |
| DELETE | `/connections/{id}` | 断开单条连接 |
| DELETE | `/connections` | 断开全部连接 |
| GET / WS | `/traffic` | 实时速率 `up`/`down` + 累计 `upTotal`/`downTotal` |
| GET / WS | `/memory` | 内存占用 `inuse` |
| GET | `/dns/query?name=&type=A` | DNS 查询调试（配合 L2 域名嗅探） |

### 6.6 DNS 与缓存

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/cache/fakeip/flush` | 清 fake-ip 缓存 |
| POST | `/cache/dns/flush` | 清 DNS 缓存 |

### 6.7 日志与其他

| 方法 | 路径 | 说明 |
|---|---|---|
| GET / WS | `/logs?level=&format=structured` | 实时日志（脚本调试/抓包面板） |
| GET / WS | `/storage/{key}` 的 GET | 读脚本持久化值（`$persistentStore` 内核侧可选落点） |
| PUT / DELETE | `/storage/{key}` | 写/删存储值（≤1MB） |
| POST | `/upgrade` / `/upgrade/ui` / `/upgrade/geo` | 更新内核 / 面板 / GEO（面板更新须设 `external-ui`） |
| PUT | `/debug/gc` | 主动 GC（须 debug 日志级别） |

> WS 端点（`/connections`、`/traffic`、`/memory`、`/logs`）优先用 WebSocket 推送而非轮询，端侧用 `@ohos.net.webSocket` 连接，注意限制连接数与历史清理（见第 5 篇避坑）。

### 6.8 依赖基线速查

| 依赖 | 用途 | 相关章节 |
|---|---|---|
| mihomo v1.19.x + `with_gvisor` | 内核，gVisor 不可删（否则 TCP 全丢） | 1.1 / 1.5 |
| Go NDK 交叉编译 `c-shared` | 产出 arm64 `.so` | 1.2 / 1.5 |
| `external-controller` + `secret` | 全部功能的鉴权底座 | 2 / 4 / 5 / 6 |
| `external-controller-cors` | ArkWeb 面板跨域（白名单 + 非空 secret） | 2.5 |
| lite geodata（country-lite.mmdb / geosite-lite.dat） | 体积优化 | 1.5 |
| `find-process-mode: always` | `/connections` 显示进程名（否则 unknown） | 5.2 |
| `sniffer`（TLS/HTTP/QUIC） | L2 域名嗅探 | 5.3 |
| `mitm` + 自签 CA | 改 HTTPS body（脚本 + L3 抓包共用向导） | 3 / 5 |
| goja / quickjs-go | 流量拦截钩子引擎（**mihomo 无原生脚本段，需自建**；goja 是否已在内核二进制需 `go list -m all \| grep goja` 实测，复用可省体积） | 1.7 / 3.1 / 3.7 |
| ArkTS 系统能力 | `@ohos.net.http`（REST）、`@ohos.net.webSocket`（WS 推送）、`@ohos.resourceschedule.backgroundTaskManager`（cron）、`@ohos.notificationManager`（$notification）、VpnExtensionAbility（TUN）、ArkWeb `runJavaScript`（任务脚本） | 2 / 3 / 5 |
| MCP SDK（TS `@modelcontextprotocol/sdk` / Python `mcp`） | MCP Server，stdio 起步 | 4.2 / 4.4 |

---

## 全文结语

六篇材料串成一条主线：**内核不重写**（Go + `.so` 桥接是前提）→ **把内核调优到位**（A 编译 / B 启动 / C 保活 / D 体积四类优化）→ **让用户能配置**（E 类 + 第 2 篇的可视化设计）→ **让生态能扩展**（F 类 + 第 3 篇的插件系统设计）→ **让能力对外可用**（第 4 篇 MCP 集成 + 第 5 篇抓包功能）→ **让接口可对照**（第 6 篇接口速查总表，集中所有端点与依赖）。

贯穿始终的六个关键判断：

1. **保留 Go 内核、编译 `.so`** 是最优解，重写收益为负；gVisor 在鸿蒙上不可为瘦身而删。
2. **配置可视化的骨架是字段 Schema**——用元数据驱动表单，内核升级只改元数据、不重写界面，决定长期维护成本。
3. **插件系统的骨架是统一脚本契约**——用"内核 goja + ArkWeb"双引擎绕开 ArkTS 禁动态执行的限制；mihomo **无原生 Surge 式脚本段**（已移除 Clash Script 模式），流量钩子必须自建，goja 依赖尽量复用内核已有的以省体积。
4. **MCP 集成是薄封装**——把 `external-controller` API 映射成工具，不碰内核；工具描述与脱敏决定 AI 用得准不准、安不安全。
5. **抓包是接数据管道而非重装工具**——L1 连接监控（零风险）→ L2 域名嗅探 → L3 MITM 报文（需自签 CA、与插件系统共用向导），默认 L1、按需 L3。
6. **接口与内核能力均以官方文档为准**——更新 GEO 是 `/configs/geo`、组测速是 `GET /group/{name}/delay`；内核不提供的能力（如 Surge 式脚本段）别假设存在；所有端点汇总于第 6 篇，实现前按 v1.19.x 基线复核，别凭记忆写路径。

四处能力共享同一底座：`external-controller` + `secret` 鉴权（第 2/4/5 篇）、MITM 证书向导（第 3/5 篇）、`connections` 数据源（第 4/5 篇）、goja 脚本引擎（第 3 篇自建钩子，尽量复用内核已有依赖）——实现时务必共用一套，避免重复造轮子。

开发落地时，建议按第 1 篇「1.9 建议执行顺序」推进：先定位真实瓶颈，收益优先（缓存/异步/保活/lite 数据），再做功能建设（可视化 → 插件系统 → MCP/抓包），UPX/garble 等最后谨慎评估；任何接口对接先查第 6 篇速查表。
