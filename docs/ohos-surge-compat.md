# Surge 规则与插件模块兼容层（R12）

本文件描述当前鸿蒙原生后端内的 Surge 兼容能力：数据位置、匹配语义、模块章节支持矩阵、脚本 API、UI/MCP 入口、并发与安全边界，以及已经执行/尚未执行的验证。

结论先说清楚：**这是"Surge 语法子集 + 插件模块子集"的兼容层，不是 Surge 运行时等价物。** 未实现的章节会被忽略而不是猜测执行；`PROXY` 只表示放行，不会选择代理节点；`[MITM]` 主机名会被记录但不会触发 MITM；`requires-body` 会被记录但不改变脚本执行时机。设备侧验证仍为 0。

## 1. 数据与契约

| 逻辑 | 位置 | 布局 | 必需字段 | 可选字段 | 额外顶层键 |
| --- | --- | --- | --- | --- | --- |
| `request_surge` | `SupportRoot/request_surge.json` | `set`（`list` 数组） | `type`、`value`、`policy` | `id`、`name`、`enabled`、`noResolve` | `ruleSets` |
| `request_plugin` | `SupportRoot/request_plugin.json` | `set`（`list` 数组） | `name`、`module` | `id`、`description`、`enabled`、`files` | — |

- 两个文件在 `contracts/baseline/storage.json` 中登记为 `unknown_field_policy: preserve`、`corrupt_behavior: report_and_keep`，与既有规则文档一致：旧包不认识的字段在读写往返后保留。
- 稳定 id 采用与 block/breakpoint/map/rewrite/script 相同的 `前缀_32hex` 形式，新增前缀 `srg`（surge）与 `plg`（plugin）。启动时 `EnsureRuleIds` 在**一次事务**内补齐缺失 id；已存在的 id 不改写。`contracts/rule-schema.json` 的 `identity.pattern` 同步扩展为 `^(blk|bkp|map|rwt|scr|srg|plg)_[0-9a-f]{32}$`。
- 契约计数（`python tool/contract_extract.py --check`、`python tool/storage_inventory.py --check` 均退出 0）：

| 项 | 数量 |
| --- | --- |
| UI 方法 | 23 |
| 功能 | 44（新增 `surge`、`plugin`） |
| 工具 operation | 13 |
| MCP 工具 | 51（新增 6 个） |
| 存储路径 | 24（新增 2 个） |
| 错误码 | 118（未新增；复用 `invalid_argument` / `invalid_index` / `rules_changed` 等） |

## 2. 规则类型与匹配语义

| 类型 | 匹配对象 | 说明 |
| --- | --- | --- |
| `DOMAIN` | 主机名 | 精确相等，小写比较；不匹配子域 |
| `DOMAIN-SUFFIX` | 主机名 | 等于 apex 或以 `.` + 后缀结尾（强制标签边界，`notsuffix.test` 不会命中 `suffix.test`）；前导 `.` 会被去掉 |
| `DOMAIN-KEYWORD` | 主机名 | 子串包含 |
| `IP-CIDR` / `IP-CIDR6` | 主机字面量 | 只对 URL 中已是 IP 字面量的主机做前缀匹配，不做 DNS 解析；`no-resolve` 被记录，但当前实现本来就不解析 |
| `URL-REGEX` | 完整 URL | ECMAScript 正则 + `icase`，`regex_search` |
| `USER-AGENT` | `User-Agent` 请求头 | 复用既有通配符匹配（`*` 展开、转义 `?`） |
| `DEST-PORT` | 显式端口 | 缺省端口回退：http→80、https→443；支持 `8000-8100` 区间 |
| `FINAL` | 其余全部流量 | 无 value；仍保留自己的 policy |
| `RULE-SET` | 引用 `ruleSets` 内的命名集合 | 加载时原地展开，策略取 `RULE-SET` 行上声明的 policy；集合内每行只有两段时补 `DIRECT`；引用不存在的集合使整份文档校验失败 |

- **首个匹配胜出**：按 `list` 数组顺序扫描，命中即返回。文档规则排在插件 `[Rule]` 之前；插件规则之间按插件数组顺序追加。因此后加入的插件不能覆盖先命中的规则。
- **策略语义**：

| policy | 行为 |
| --- | --- |
| `DIRECT` / `PROXY` / 任意命名代理组 | 放行（只写 trace；不改变出站路径，也不选择节点） |
| `REJECT` / `REJECT-DROP` | 请求被标记为 blocked 并短路，响应由上层按拒绝处理；trace 记录 `surge:<POLICY>:<name>` |
| `REJECT-TINYGIF` | 归一化为 `REJECT` |

- 拦截器优先级为 `-100`（数值小者先跑）：在 hosts（`-1000`）之后，在 map/rewrite（`0`）与 block（`1000`）之前。这决定了"surge 拒绝先于 map/rewrite 改写"的顺序，改动优先级等同改变规则语义，必须同步用例。

## 3. 插件模块章节支持矩阵

模块按行解析 `[Section]`；`#!name=`/`#!desc=` 作为元数据兜底，条目自身的 `name`/`description` 优先。

| 章节 | 是否支持 | 行为与限制 |
| --- | --- | --- |
| `[Rule]` | 支持 | 复用规则行解析；参与首匹配扫描 |
| `[URL Rewrite]` | 支持 | `<regex> <target> [status]`；target 必须是 `http(s)://`；status 仅允许 301/302/303/307/308（默认 302）；`$1` 等捕获展开只取首个匹配；在 `kExecute` 阶段生成 302/3xx 合成响应 |
| `[Map Local]` | 支持（含模块内嵌文件） | `<regex> <relative-path> [status=…]`；路径必须是 SupportRoot 内的相对路径（拒绝绝对路径、盘符、`..`、反斜杠）；**优先取插件 `files` 内嵌的同名文件（内存直出，不落盘）**，否则读 SupportRoot 磁盘文件；两者都没有返回 404 + `map_local_file_missing`；Content-Type 由扩展名推断 |
| `[Header Rewrite]` | 支持 | `<regex> http-request\|http-response (set-header\|add-header\|del-header) <name> [value...]`；请求侧在 `kOnRequest`、响应侧在 `kOnResponse` 应用 |
| `[Script]` | 支持（含头部阶段） | `http-request\|http-response <regex> script-path=…[, argument=…][, requires-body=true]`；脚本源码先取插件 `files` 内嵌的同名文件，再取 SupportRoot 下的相对路径；`requires-body=false` 的**请求**脚本在 `kOnRequestHead`（正文读取前）执行 |
| `[MITM]` | 支持（接入解密白名单） | `hostname = a,b` 解析进 `SurgePlugin::mitm_hostnames`（去掉 `%APPEND%`，保留 `-host` 排除项），并在 `RuleEngine::Apply` 后按启用插件取并集交给 TLS 层：见 §4.1 |
| `[General]`、`[Host]`、`[Body Rewrite]`、`[Panel]` 等 | 忽略 | 明确不执行，不猜测语义；加载不会因为出现这些章节而失败 |

上限：规则 4096 条、插件 64 个、单模块 512 KiB、插件内嵌文件合计 1 MiB、正则 4096 字符。任一条目格式非法会让**整份文档**校验失败（与既有规则一致），因此一次坏导入会阻止引擎应用新配置。

## 4. 脚本 API 与执行

脚本宿主仍是既有 QuickJS `ScriptHost`，Surge 预置前导补齐了常见全局对象：

| API | 行为 |
| --- | --- |
| `$request` / `$response` | 当前交换的请求/响应快照（`url`、`method`、`headers`、`body`、`status`） |
| `$argument` | `[Script]` 行里的 `argument=` |
| `$done(value)` | 写入 `__scriptResult`；在待处理 job 之后读取，优先于旧式完成值 |
| `$persistentStore.read(key)` / `.write(value, key)` | 读写 SupportRoot 下的 `surge_store.json`（脚本数据，不属于 24 条配置路径） |
| `$notification.post(...)` | 仅写入脚本日志（`console.log`），不弹系统通知 |
| `$httpClient.get/post/put/delete` | 走 `fetch` 的 public-only 通道（仅 https、拒绝 loopback/私网/链路本地/元数据地址、8 MiB 上限、1.5 s 预算、不跟随 3xx） |

`$done` 结果合并规则：

- 请求侧脚本：`{method, url, headers, body}` 就地改写；若返回 `{response:{status,headers,body}}` 则生成合成响应并短路。
- 响应侧脚本：`{status|statusCode, headers, body}` 改写响应。
- 脚本超时/异常/输出非 JSON 时该脚本被跳过（trace 不写），请求继续走其余拦截器。
- **请求脚本分两阶段**（`Hook::kOnRequestHead` / `kOnRequest`），**HTTP/1.1 与 HTTP/2 都覆盖**：
  - `requires-body=false`：在**头部阶段**执行，早于请求正文读取（H2 是在 HEADERS 帧到达、DATA 之前）。此时 `$request.body` 为空；脚本返回的 `method`/`url`/`headers`/`body` 与合成响应都生效。
  - 头部阶段返回的 `body` 记为**替换正文**（`request_body_replaced`）：客户端自己的字节仍会被读完（保持连接可用），但只有替换正文被转发，`Content-Length` 按替换正文重算。
  - `requires-body=true`：在正文缓冲完成后执行，能看到完整 body。若消息声明了正文（`Content-Length > 0` 或非 identity `Transfer-Encoding`；响应排除 1xx/204/304）而正文为空，则跳过并写 trace `surge-plugin:requires-body-skip:<plugin>`。
  - 两阶段互斥：`kOnRequestHead` 跑过的交换体会置 `request_head_intercepted`，`kOnRequest` 不会再跑同一脚本。HTTP/2 目前只有缓冲阶段，`requires-body=false` 脚本在那里退化为正文就绪后执行（行为正确，时序不提前）。
  - 头部阶段返回合成响应或 REJECT 时，客户端正文**不会被读取**：HTTP/1.1 在响应后关闭连接；HTTP/2 丢弃该流的 DATA 但仍归还流控窗口，连接与其他流继续可用。

### 4.1 `[MITM]` 与 TLS 解密

- 启用插件的 `[MITM] hostname` 取并集（`SurgeTable::MitmHostnames()`，去重、保持插件与条目顺序），由 `RuleEngine` 保存最近一次成功 Apply 的快照，`NativeBackend::ConfigureProtocol` 把它交给 `DecryptHostAllowed()`。
- 决策顺序：**黑名单始终优先**（命中即不解密）；未启用白名单时全部解密；启用白名单时只解密白名单命中项；白名单未命中时，模块的正向主机名可把该主机加入解密（每插件显式声明），模块的 `-host` 排除项只撤销模块自己的加入，不撤销用户白名单。
- 主机名匹配复用应用通配符语义（`*.example.com` 等）。SSL 总开关 `enableSsl` 仍然是前置条件：关闭时不会因为模块声明而解密。
- 该列表是**派生状态**：不写入 `config.cnf`、不进入规则事务、不改变 `expected_revision`；插件禁用/删除后，下一次规则提交或重启即失效。
- 可见性：MCP `get_ssl_proxying_list` 在原有持久化配置上追加 `moduleMitmHostnames`（并集）与 `moduleMitmCount`，客户端可据此核对模块实际生效的解密主机。

脚本沙箱：`File` 只允许 SupportRoot 下的相对路径，并拒绝 `ca.key`、`ca.pem`、`ui_config.json`、`mcp-audit.jsonl`、`client_certificates/`、`.aquascope/`、`.native-transactions/`、`.native-ownership`，本轮新增拒绝 `bodies/` 与 `history/`——社区模块不能枚举用户抓包正文与归档。`surge_store.json` 本身不在拒绝列表内（`$persistentStore` 需要它）。

## 5. UI 与本地化

- `FeatureRouter` 新增 `surge`/`plugin` 两个 `editor` 路由功能；`NativeUiCatalog`/`NativeUiGlyphs` 提供卡片、图标（`wave`、`externaldrive`）与三语文案；`NativeAdvancedCodec.features` 与 `contracts/feature-actions.json` 的 44 项一一对应。
- 表单：`surge` 提供 `enabled`/`name`/`type`（9 种类型的下拉）/`value`/`policy`（DIRECT/PROXY/REJECT/REJECT-DROP）；`plugin` 提供 `enabled`/`name`/`description`/`module`/`files`（键值对）。`noResolve` 目前只能通过 MCP/JSON 设置，表单未暴露。
- 列表标题回退：`name` → `url` → `host` → surge 的 `type,value` → plugin 的 `id` → 序号；编辑保存沿用打开时的稳定 id，`RuleCrud::Update` 整条替换时保留原 id。
- 新建默认值：surge 为 `DOMAIN-SUFFIX` + `DIRECT` 空值；plugin 为空 name/description/module 与空 `files`。

## 6. MCP 工具

新增 6 个工具（总数 45→51，全部参与 `expected_revision`，规则查询/写入工具合计 32 个）：

| 工具 | 关键参数 | 备注 |
| --- | --- | --- |
| `create_surge_rule` | `type`、`value`、`policy` 必填；`name`、`noResolve`、`enabled` 可选 | 返回 `srg_…` id |
| `update_surge_rule` | `id`/`index` + 待改字段，可选 `target_index`、`expected_revision` | 空 `type/value/policy` 返回 `invalid_argument` |
| `remove_surge_rule` | `id`/`index` 或 `enabled:false` | 需要 `confirm:true` |
| `create_plugin` | `name`、`module` 必填；`description`、`files`（字符串对象）、`enabled` 可选 | 返回 `plg_…` id |
| `update_plugin` | `id`/`index` + 待改字段 | `files` 必须是字符串值对象 |
| `remove_plugin` | `id`/`index` 或 `enabled:false` | 需要 `confirm:true` |

- `list_rules` 新增 `surgeRules` 与 `plugins` 两组；plugin 摘要只回 `moduleBytes`/`files` 计数，不回模块正文，避免把整段脚本塞进列表。
- `set_rules_enabled` 与 `sort_rules` 的 `kind` 枚举扩展为 7 类（block/breakpoint/map/rewrite/script/surge/plugin）；批量仍是一次提交、无部分成功。
- 错误语义复用既有错误码：类型/字段非法 → `invalid_argument`；`id` 与 `index` 冲突或找不到 → 既有 `invalid_index`/`rule_not_found` 路径；缺 `confirm` → `confirmation_required`。

## 7. 已知边界（不得当成已实现）

1. `PROXY` 与命名代理组只放行，不选择上游/节点，也不参与分流统计。
2. `[MITM]` 只扩展**解密主机范围**；模块脚本不会因此获得新的运行时能力，客户端仍必须信任本机 CA 才能完成解密。模块不能借 `[MITM]` 绕过用户黑名单或 `enableSsl` 总开关。
3. 头部阶段的正文替换需要客户端把已声明的正文发完（HTTP/1.1 会读完再转发，HTTP/2 会丢弃后续 DATA）；它改变的是**上游收到的正文与 `Content-Length`**，不是客户端要发的字节数。若客户端中途断开，HTTP/1.1 连接不可复用。
4. `[Map Local]` 支持模块内嵌文件（内存直出）；未内嵌的路径仍只能读 SupportRoot 上已存在的文件。
5. `[URL Rewrite]` 使用 `std::regex` 的捕获展开，命名捕获组、`%` 解码等 Surge 扩展未实现。
6. 任何一条规则/模块格式错误都会使整份文档校验失败，进而阻止 `RuleEngine::Apply`——与既有规则一致，但对"导入社区模块"是硬失败而非跳过坏条目。
7. `$persistentStore` 写入的 `surge_store.json` 是脚本数据，不登记在 24 条存储路径内，也不参与事务/版本管理；外部直接改写不会被感知。
8. 跨进程/多实例同写仍由既有写租约限制（第二个实例初始化失败），本轮未扩展。

## 8. 验证记录（2026-12-15）

已执行并通过：

- `python tool/contract_extract.py --check`、`python tool/storage_inventory.py --check`：退出 0，计数 23/44/13/51，存储路径 24。
- `tool/ci_native.ps1 -HostOnly`：退出 0；阶段 contracts / native-host / arkts-node / material-policy / api26-config / shadow-and-entry / audit 全部通过；`CI_TOTAL 44.28 s`。
- CTest：**66/66 通过**，其中 `SURGE.rules` 覆盖规则解析、匹配、拒绝短路、插件模块解析、插件运行时的 URL Rewrite/Map Local/Header Rewrite/脚本/`$httpClient`/`$persistentStore`、`requires-body` 守卫（有/无正文两态）、`[MITM]` 并集与 `%APPEND%`/`-host` 归一化、`srg`/`plg` id、6 个 MCP 工具；`PRODUCTION.integration` 覆盖 `DecryptHostAllowed()` 的白名单/黑名单/模块加入/模块排除四种组合，以及 `get_ssl_proxying_list` 的 `moduleMitmHostnames`/`moduleMitmCount` 与"不写入 config.cnf"。
- 变异验证：把 `requires-body` 守卫改成恒假后 `SURGE.rules` 失败；把 `[MITM]` 排除循环清空后 `PRODUCTION.integration` 失败；均已还原。
- Node ArkTS 替代测试：**216/216 通过**，含新增 `surge rules and plugins expose structured native forms`；`NativeUiCatalog` 44 项断言同步。
- 功能审计：`blocking: 0`、`contract_mismatch: 0`、`stale: 0`、`integration_errors: 0`、`unverified: 11`（设备项，未手改）。
- Debug 与 Release HAP 均构建成功并通过包内容检查（`build/native-delivery/Debug|Release/entry-default-signed.hap`）。

环境说明与未验证项：

- 本机沙箱禁止子进程写入 `%TEMP%`，直接运行 CTest 时文件系统用例会以 `filesystem error: cannot create directories: Permission denied` 失败；将 `TEMP`/`TMP` 指向工作区内目录后 66/66 通过。这是执行环境限制，不是代码失败，但也意味着**必须**在该环境下带 `TEMP` 重定向复跑门禁才可信。
- 修正了 `native-backend/tests/test_mcp_tools.cpp` 的一个 Windows 专属测试缺陷：它把含反斜杠的归档路径直接拼进 JSON，`\b`/`\t` 被当作合法转义解析，导致 `historyId` 路径形态断言在这台机器上失败；改为 JSON 转义后通过。生产解析逻辑未改。
- 设备侧（安装、VPN、真实转发、MITM、脚本在设备上的 QuickJS 行为）**未验证**；本文件不含设备结论。
