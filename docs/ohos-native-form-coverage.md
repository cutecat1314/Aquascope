# 高级表单覆盖与本地化收尾

## 结论

- 42 个功能都有明确的承载界面：结构化配置使用 `NativeFormSchemas` 的类型化字段，工具/详情使用专用编辑器或列表页，不存在以原始 JSON 文本框承载结构化功能的入口。
- 仍使用代码编辑器的只有用户自写脚本：`mapItem.script` 与 `scripts.script`。这是脚本源码，不是后端配置字段，改成表单反而会破坏用户代码。
- `NativeFormLabels` 对 schema 中所有字段提供中英文标题；新增测试防止以后退回原始字段名或原始 JSON 编辑器。

## 已专用化的表单

| 分组 | 功能 | 承载 |
| --- | --- | --- |
| 流量规则 | `map`、`rewrite`、`crypto`、`block`、`breakpoint`、`hosts` | 专用字段/条目列表（状态码、头、正文类型、重写操作、加密模式等） |
| 脚本与变量 | `scripts`、`environment` | 名称、URL 列表、变量列表；脚本本身使用代码编辑器 |
| 网络 | `network`、`settings`、`externalProxy`、`domains`、`apps` | 端口、HTTP/2、SOCKS5、上游代理嵌套凭据、域名/应用名单 |
| 证书 | `certificates`、`clientCertificates` | 证书列表与客户端证书字段 |
| 偏好与扩展 | `preferences`、`weakNetwork`、`highlight`、`reports`、`mcp` | 主题/语言/强调色、弱网参数、高亮关键词、上报服务、MCP 保护开关 |
| 远程 | `remote` | 远程设备列表 |
| 工具与详情 | `http`、`websocket`、`javascript`、`replay`、`qr`、`xml`、`compare`、`text`、`unicode`、`aes`、`regexp`、`certificateHash`、`jsonTree` | 各自专用编辑器/预览页，不是通用 JSON 表单 |
| 列表页 | `history`、`favorites`、`records`、`capture`、`media`、`features`、`requestActions`、`paused`、`about` | 原生列表/详情/关于页 |

## 仍保留通用编辑器的清单

| 位置 | 编辑器 | 理由 |
| --- | --- | --- |
| `mapItem.script` | 代码编辑器 | 用户脚本源码；字段校验只限长度/语法边界，不能结构化成 JSON 表单 |
| `scripts.script` | 代码编辑器 | 同上，属于脚本功能的输入 |

没有其他功能使用原始 JSON 编辑器。新增测试 `every schema field has a localized title and no raw JSON form kind` 会拒绝 `'json'` 字段类型，并把代码编辑器的使用限制在 `script` 字段。

## 本地化

- 字段标题来自 `NativeFormLabels`，选项值来自 `NativeFormLabels.choice`；未知字段显示本地化的“未知字段”，不直接显示后端英文标识。
- `base`、`en_US`、`zh_CN` 三套资源由既有完整性测试与 `contracts/errors.json` 映射测试覆盖；本轮未新增字符串键，仅补 schema 覆盖断言。
- 相关测试：`every schema field has a localized title and no raw JSON form kind`、`every native backend editor field has a localized ArkUI title`、`base, zh_CN and en_US resources expose the same keys`。

## 未知字段与后端同步

`NativeFormCodec` 在编辑时保留未知字段与嵌套结构，`test/ohos_native_ui_labels_test.cjs` 中的表单测试已覆盖通配符、脚本文本、重复头与旧编码；本轮没有改默认值或序列化格式。

## 待实机验收

字体缩放、暗色主题、长列表滚动、软键盘遮挡、系统保存/取消面板仍只能在授权设备上确认，见[设备验收矩阵](ohos-device-acceptance-matrix.md)。2026-12-11 `hdc list targets` 仍为 `[Empty]`，未产生截图、控件树或手势证据；本轮没有把这些项目写成已解决，也没有减少审计的 `unverified=11`。

实机验收时建议在同一临时记录集上固定以下观察，避免只截静态首页：

1. 默认与最大字体、浅色/深色、横竖屏分别打开首页、请求详情、规则编辑、脚本编辑、设置和导出面板。
2. 在含至少 2000 条历史/请求的测试数据上滚动、翻页并重复进出详情，记录掉帧、分页错位和旧请求覆盖新详情。
3. 聚焦脚本/正文输入框并滚动表单，确认保存/取消按钮与错误提示不被键盘永久遮挡；验证未保存变更提示仍可操作。
4. 在系统保存面板分别保存与取消，核对导出文件和暂存清理；这些观察归入设备项 5.7/5.10，而不是主机测试通过。

## R4 实机 UI 执行单（2026-12-11，`blocked: no device`）

本机 `node --test test/ohos_native_ui_labels_test.cjs` 为 9/9 通过，但这只证明标签/编码，不证明布局、帧率、键盘或系统面板。`hdc list targets` 为空，未产生截图/录屏，以下矩阵全部待实机判定。

### 矩阵（每格记录 pass/fail/inconclusive + 证据）

| 维度 | 取值 | 页面/流程 | 检查点 |
| --- | --- | --- | --- |
| 字号 | 系统默认、1.3、1.6、系统实际最大值（先读取，不假设 2.0） | 四主导航 + 详情 + 规则/脚本编辑 + 设置 + 保存面板命名 | 无截断/重叠；按钮可点；安全区/状态栏；返回与滚动可达 |
| 主题 | 亮/暗，以及切换后重建页面 | 同上 | 对比度、图标/分隔线、代码块、错误态；不凭截图目测代替可读性记录 |
| 形态 | 竖屏、横屏；平板/2in1 再加分屏 | 四主导航、详情、编辑 | 无宽度溢出；分屏比例/焦点恢复；手机路径不因 26.0.1 新 API 改变 |
| 长列表 | ≥2000 条抓包/历史 | 滚动、拖到末页、翻页、重复进出详情、空列表 | 分页不错位；旧响应不覆盖新详情；空列表 `onScrollIndex=-1` 后空态/到底逻辑正常；记录内存与帧率 |
| 键盘 | 默认/放大字号；竖/横屏 | 设置、规则编辑、JSON/脚本编辑、保存命名 | 输入框可滚动到可见；保存/取消可达；收起后回弹；系统返回不误关页面/不丢未保存输入 |
| 保存面板 | 取消、覆盖确认、无权限、空间不足、非法文件名 | HAR/zip/正文导出 | 文案与实际状态一致；无红色英文异常；失败不提示成功；取消无残留暂存 |

### 长列表 A/B（API 26，仅在设备上）

同一 2000+ 数据集分别运行：

1. 默认 `LazyForEach`；
2. `LazyForEachOptions{customComponentFreezeMode, releaseStrategy}`；
3. `@Reusable({memoryOptimizationStrategy})` / `RepeatMemOptStrategy` 对应配置。

每组记录 `hidumper`/DevEco Profiler 的实际可用帧率与内存（命令以设备帮助为准）、滚动时长、掉帧/卡顿、翻页错误与页面重建后的行状态。`NativeTrafficRow` 的 `@ObjectLink` 必须能从数据源恢复；若新增行组件，也必须验证释放/恢复后 `@State` 不串项。主机 `PeakWorkingSetSize` 不能填进这张表。

### 证据与回滚

截图优先人工/`hdc shell snapshot_display`，录屏记录操作与时间；**不申请** `ohos.permission.CUSTOM_SCREEN_CAPTURE`。文件名 `ui-<case>-<font>-<theme>-<timestamp>.png`，报告写设备型号、系统版本、API、HAP 哈希、复现步骤、实际/期望与证据相对路径。`inconclusive`（休眠、弹窗未完成、hdc 断连）不算通过。

只有拿到失败证据才改 UI；修复后重跑 `ohos_native_ui_labels_test.cjs` 与完整门禁，不修改标签期望值。当前无需代码修复，也未减少 `unverified=11`。解锁条件与设备授权同[设备验收执行单](ohos-device-acceptance-matrix.md)。
