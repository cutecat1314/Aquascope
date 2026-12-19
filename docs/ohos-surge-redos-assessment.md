# Surge 匹配路径 ReDoS 评估（R17 / A5）

本文件只评估"Surge 模块自带的 pattern 文本在请求/响应热路径上进入正则引擎"这一面，回答四个问题：触发面在哪、现有上限是什么、最坏情况下谁受损、有哪些缓解选项。**本轮只评估，不改语义、不排期**：没有任何代码、上限、解析规则或文档口径在本轮被改变；下述缓解选项都是候选，不是承诺。

## 1. 触发面：pattern 文本从哪里进入 `std::regex`

Surge 的 pattern 只在**规则表/模块解析时编译一次**，之后每个请求用预编译的 `std::regex` 做 `regex_search`。编译点与匹配点如下（行号均已按当前源码核对）。

### 1.1 编译点（导入/规则应用路径，不在请求线程）

| 章节/类型 | 编译位置 | 说明 |
| --- | --- | --- |
| `URL-REGEX` 规则 | `native-backend/src/interceptors/surge.cpp:786-790` | `ParseSurgeRuleLine` 里调 `CompileRegex(rule.value, &rule.url_regex)` |
| `[URL Rewrite]` | `native-backend/src/interceptors/surge.cpp:856-860` | 只编译 `tokens[0]`，target 不走正则 |
| `[Map Local]` | `native-backend/src/interceptors/surge.cpp:890-895` | `tokens[0]` 编译，路径另走 `SafeRelativePath` |
| `[Header Rewrite]` | `native-backend/src/interceptors/surge.cpp:924-928` | `tokens[0]` 编译（请求/响应共用一个 pattern 字段） |
| `[Script]` | `native-backend/src/interceptors/surge.cpp:962-965` | `tokens[1]` 编译（`tokens[0]` 是 `http-request`/`http-response`） |

编译入口是 `CompileRegex`（`native-backend/src/interceptors/surge.cpp:382-392`）：空 pattern 或超过 4096 字符直接返回 false，语法错误由 `std::regex_error` 捕获后返回 false。除语法/长度外**不做任何复杂度检查**——`(a+)+$` 这类能编译通过的灾难性模式会被正常接受。

插件文本来自 `request_plugin.json` 条目的 `module` 字段（`native-backend/src/interceptors/surge.cpp:1169-1183` 读取 `item.Find("module")` 后调 `ParseSurgeModule`），规则来自 `request_surge.json`（`contracts/baseline/storage.json:156-172`）。编译发生在规则快照重建时：`NativeBackend::CommitDocuments`（`native-backend/src/runtime/native_backend.cpp:911-913`）持 `control_` 递归锁校验并提交，`RuleEngine::Apply` 里的 `SurgeTable::Load`（`native-backend/src/runtime/rule_engine.cpp:112-113`）逐条编译。

### 1.2 匹配点（请求/响应热路径）

| 场景 | 匹配位置 | 每请求成本 |
| --- | --- | --- |
| 规则命中判定（含 `URL-REGEX`） | `native-backend/src/interceptors/surge.cpp:1315-1317`；扫描循环 `:1284` | 最多 `kMaxRules` 条，逐条 `regex_search`（非正则类型是字符串/IP 运算） |
| `[URL Rewrite]` | `native-backend/src/interceptors/surge.cpp:1448-1454` | 先 `regex_search`，命中后 `std::regex_replace(..., format_first_only)` 再跑一遍 |
| `[Map Local]` | `native-backend/src/interceptors/surge.cpp:1473-1475` | 每个插件的每个 map 一次 `regex_search` |
| `[Header Rewrite]` 请求侧 | `native-backend/src/interceptors/surge.cpp:1391-1392` | 缓冲阶段（`body_available`）遍历 `:1386` |
| `[Script]` 请求侧 | `native-backend/src/interceptors/surge.cpp:1405-1406` | 同上 |
| `[Header Rewrite]` 响应侧 | `native-backend/src/interceptors/surge.cpp:1513-1514` | 响应钩子遍历每个插件 `:1511` |
| `[Script]` 响应侧 | `native-backend/src/interceptors/surge.cpp:1526-1527` | 同上 |

放大系数是"规则数 × 插件数"：`kMaxRules = 4096`、`kMaxPlugins = 64`（`native-backend/src/interceptors/surge.cpp:15-16`）。一个插件里的每条 rewrite/map/script 都会在对应钩子上对本请求的 URL 执行一次 `regex_search`，且请求与响应两侧分别再走一遍。

### 1.3 锁与线程

- 匹配路径上**没有持锁**：`native-backend/src/interceptors/surge.cpp` 与 `surge.h` 全文没有 `mutex`/`lock_guard`/`shared_mutex`（只有 `atomic_file.h` 的 include，`surge.cpp:10`）；`SurgeInterceptor` 持有自己的 `SurgeTable table_` 拷贝（`native-backend/src/interceptors/surge.h:140`）。
- 拦截链只在取快照时短暂加锁：`InterceptorChain::Freeze`（`native-backend/src/interceptors/chain.cpp:82-86`）→ `Load` 持 `mutex_`（`chain.cpp:88-92`）→ `Run` 在快照上逐个调用拦截器，全程不持锁（`chain.cpp:94-128`）。
- 但匹配**在单个连接的工作线程里同步执行**：HTTP/1.1 头部阶段在 `native-backend/src/runtime/protocol.cpp:1037-1041` 取 `chain_->Freeze()` 后同步 `Run`，响应阶段同线程（`:1054`）；HTTP/2 在 `protocol.cpp:1788`。每条客户端连接一个线程（`native-backend/src/runtime/capture_session.cpp:162`），并发上限 200（`capture_session.cpp:158`，超出直接 `CloseConnection`）。

## 2. 现有上限

| 上限 | 值 | 位置 |
| --- | --- | --- |
| 单条 pattern 长度 | 4096 字符 | `native-backend/src/interceptors/surge.cpp:384`（`pattern.size() > 4096`，**未命名常量**） |
| 规则条数 | `kMaxRules = 4096` | `native-backend/src/interceptors/surge.cpp:15` |
| 插件个数 | `kMaxPlugins = 64` | `native-backend/src/interceptors/surge.cpp:16` |
| 单模块文本 | `kMaxModuleBytes = 512u * 1024u` | `native-backend/src/interceptors/surge.cpp:17`，检查在 `:816` |
| 插件内嵌文件合计 | `kMaxPluginFiles = 1024u * 1024u` | `native-backend/src/interceptors/surge.cpp:18`，检查在 `:1211` |

需要点破两个容易误读的地方：

1. **长度上限是匿名字面量**。`surge.cpp:384` 直接写 `4096`，没有常量名；同文件 `:15` 的 `kMaxRules = 4096` 是规则条数，数值相同但语义无关。做后续改动时不要把它当成同一个东西。
2. **没有匹配时间/步数预算**。在 `native-backend/src/interceptors/surge.cpp` 与 `surge.h` 内检索 `budget|deadline|step|timeout|watchdog|complexity` 零命中；`regex_search`/`regex_replace` 的调用点也没有任何计时或取消检查（`surge.cpp:1316-1317`、`:1448-1454`、`:1391-1392`、`:1405-1406`、`:1473-1475`、`:1513-1514`、`:1526-1527`）。`exchange->cancelled`（`protocol.cpp:1032-1036` 设置）只被脚本宿主使用，正则匹配不读它。

关于引擎：本项目用的是标准库 `std::regex`，`ECMAScript` 语法 + `icase`（`native-backend/src/interceptors/surge.cpp:386-387`）。该实现是**回溯匹配**，不是 DFA/线性时间引擎；本仓库内没有替换实现，也没有对输入做复杂度降级。这一点属于工具链事实，不是从本仓库源码逐行证明的（见 §6）。

## 3. 威胁模型

供给面（谁能提供 pattern 文本）：

| 渠道 | 事实 | 依据 |
| --- | --- | --- |
| 导入/粘贴社区模块 | 模块正文写进 `request_plugin.json` 的 `module` 字段，随后编译 | `native-backend/src/interceptors/surge.cpp:1169-1183` |
| 编辑 `[Rule]` 的 `URL-REGEX` | 规则值写进 `request_surge.json` 的 `value`，随后编译 | `native-backend/src/interceptors/surge.cpp:786-790`、`contracts/baseline/storage.json:156-172` |
| 恢复备份/脚本改文件 | 两个 JSON 都是普通文本文件，外部改写等价于导入 | `contracts/baseline/storage.json:156-172` |
| 远程订阅 | **当前不存在**：全仓 `subscription|subscribe` 只命中 MQTT 的包类型 `native-backend/src/streams/mqtt.h:20`，没有拉取模块的代码路径 | 同左 |

攻击者能拿到什么（按证据强度）：

- **单连接工作线程被占住**：匹配在连接线程同步执行且无预算（§1.3、§2），一个灾难性 pattern 命中一个请求即可让该连接在匹配返回前不再处理任何字节；同一连接上的后续请求（keep-alive）一起等待。
- **并发连接被占满**：并发上限 200 个 worker（`capture_session.cpp:158`），若 200 条连接同时命中同一昂贵模式，新连接会被立即关闭（`capture_session.cpp:158` 的 `CloseConnection`），在此之前用户的正常流量已经不可用。
- **VPN 路径一起受影响**：VPN 配置把 `proxyHost` 固定为 `127.0.0.1`、`proxyPort` 指向同一个本地代理监听（`native-backend/src/runtime/native_backend.cpp:846-851`），所以 VPN 流量与本机代理流量共用同一个 `CaptureSession` 与同一批 worker。
- **抓包/记录延后**：抓包回调在匹配返回之后才触发（`protocol.cpp:1055-1056` 的 `capture_.begin`/`capture_.complete`），阻塞期间没有新记录产生；这是"看不见"而非"队列增长"，本轮没有做队列长度的证据。

不能夸大的部分：**没有模块导入就没有这条攻击面**。非正则规则类型（DOMAIN/DOMAIN-SUFFIX/DOMAIN-KEYWORD/IP-CIDR/USER-AGENT/DEST-PORT/FINAL）走字符串或位运算（`native-backend/src/interceptors/surge.cpp:1288-1327`），不进入正则引擎；`[General]`/`[Host]`/`[Body Rewrite]` 等章节被忽略（`docs/ohos-surge-compat.md:64`）。因此"只装了 App、从未导入模块"的用户不受此面影响；而导入失败也会被整份文档校验拦下（`docs/ohos-surge-compat.md:136`），恶意模式必须能通过语法与 4096 字符上限才能落地。

攻击成本与动机：模块是用户主动导入的第三方文本，"一个恶意模块 = 一次用户点击"。这不是远程未授权攻击，但符合"社区模块供应链"的典型风险；`REJECT` 类规则即使不联网也会被匹配，所以断网不能规避。

## 4. 缓解选项

| 选项 | 做法 | 成本 | 对已导入模块的影响 | 是否需要单独批准 |
| --- | --- | --- | --- | --- |
| A. 导入期拒绝嵌套量词 | 在 `CompileRegex` 之后加静态检查：拒绝 `(x+)+`、`(x*)*`、`(x+)*` 等可静态识别的嵌套量词与回溯放大结构 | 低：一个纯函数 + 用例；不改运行时 | 少数合法模块会被拒（比如用 `((?:ab)+)+` 表达重复组），属于**收紧导入接受面** | 是（改变"哪些模块可导入"） |
| B. 导入期编译超时 | 把编译放进带截止时间的工作线程，超时即判失败 | 中：线程 + 取消；`std::regex` 编译本身无法从外部中断，只能放弃结果 | 影响小；但编译超时阈值需要经验值，且会引入新的失败原因 | 是（新增拒绝原因，需错误码/文档同步） |
| C. 匹配预算 + 背压 | 每次 `regex_search` 前检查一个每请求的匹配次数/耗时配额，超限即短路并记 trace | 中：`Exchange` 加计数器、所有匹配点统一入口；只在预算耗尽时改变行为 | 现有模块行为不变，除非真的打满预算；但"预算"本身是新的可观测语义 | 是（新增可配置阈值与短路行为） |
| D. 换线性时间引擎（RE2 类） | 用 DFA/自动机引擎替换 `std::regex`，从根上消除回溯 | 高：新依赖、语法子集差异（无反向引用/回溯）、`std::regex_replace` 的替换语法要重写 | **会破坏**使用反向引用、后行断言或依赖回溯语义的模块；`$1` 展开语义需重新验证 | 是（新增依赖 + 改变已接受模块的语义，需单独批准） |
| E. 匹配移出请求线程 | 把匹配放到独立执行器，请求线程等待结果或超时降级 | 高：拦截链是同步接口（`chain.cpp:103-125`），改异步会波及 reject/synthetic/headers 全套时序 | 语义变化大（超时后放行还是拒绝必须二选一），且破坏"首个匹配胜出"的确定性 | 是（改变拦截器契约） |

补充：**"编译一次"已经具备**——pattern 只在 `SurgeTable::Load` 编译一次，热路径复用 `shared_ptr<std::regex>`（`native-backend/src/interceptors/surge.h:44/52/60/66/76`），所以"重复编译"不是本轮的缺口；缺口是单次匹配的最坏耗时无人约束。

## 5. 建议

按"收益/代价"排序，建议先做 **A（导入期拒绝嵌套量词）**，理由：

1. 它不触碰运行时热路径，也不改拦截器契约，失败面最小；
2. 它能挡住最经典、最容易写出来的 `(a+)+$` 一类模式，而这类模式几乎不会出现在正常的分流/改写模块里；
3. 它的代价只是"少数合法模块被拒"，且拒绝发生在导入时——用户立刻能看到原因，不会像运行时卡死那样难以定位。

A 落地后再评估 **C（匹配预算 + 背压）**，作为 A 的兜底：A 只能识别静态可判定的结构，混淆过的等价模式仍可能漏过。B 与 C 部分重叠，若 C 的预算包含"编译耗时"就不必单独做 B。D（换引擎）是唯一能从根上解决的方向，但它的语法差异会改变已接受模块的语义并引入新依赖，应作为独立立项、单独批准，不能挂在"修 ReDoS"名下顺手做。E 不建议作为第一步：它把确定性的同步拦截语义改成异步超时语义，影响面远大于收益。

**本轮只评估，不改语义、不排期。** 上面 A–E 全部是候选方案；本轮没有修改任何匹配语义、没有新增上限、没有改 `CompileRegex`、没有排期，也没有为它们中的任何一个创建任务。

## 6. 未验证 / 已知局限

- **没有做对抗性计时测量**：本轮没有构造灾难性 pattern 并测量 `regex_search` 的实际耗时，也没有测"一个请求卡多久、多少连接能同时被卡"。§3 的结论来自代码路径（同步匹配 + 无预算 + 200 worker 上限），不是实测数据。
- **没有 sanitizer/静态分析证据**：没有跑 ASan/TSan，也没有跑针对正则库的静态检查。
- **引擎实现细节未从本仓库证明**：`std::regex` 在本工具链（设备侧 libc++、宿主 MSVC STL）是回溯实现这一点，属于工具链常识；本仓库没有 vendored 正则实现可供逐行引用，故 §2 该结论标注为"工具链事实"而非源码证据。
- **设备行为未知**：真机上 `std::regex` 的表现、worker 上限在图库/设备的实际内存压力下是否仍为 200、VPN 场景下是否还有额外转发线程，本轮都未验证。
- **MCP 写入路径未逐行确认**：MCP 的 `RuleService` 维护同一组文档种类（`native-backend/src/mcp/rules.cpp:806-811`）并可整体载入状态（`rules.cpp:829-841`），但它写入的 `rules` 数组如何映射到 Surge 表的 `list` 条目，本轮没有逐行跟完，因此没有把 MCP 写进 §3 的供给面。
- **抓包队列增长未测量**：`protocol.cpp:1055-1056` 的回调是同步调用，阻塞期间不会产生新记录；是否存在独立的待写队列、会不会在长时间阻塞下积压，本轮没有证据。

## 参考

- `native-backend/src/interceptors/surge.cpp`
- `native-backend/src/interceptors/surge.h`
- `native-backend/src/interceptors/chain.cpp`
- `native-backend/src/runtime/protocol.cpp`
- `native-backend/src/runtime/capture_session.cpp`
- `native-backend/src/runtime/native_backend.cpp`
- `native-backend/src/runtime/rule_engine.cpp`
- `native-backend/src/mcp/rules.cpp`
- `contracts/baseline/storage.json`
- `docs/ohos-surge-compat.md`
