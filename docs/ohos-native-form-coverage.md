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

字体缩放、暗色主题、长列表滚动、软键盘遮挡、系统保存/取消面板仍只能在授权设备上确认，见[设备验收矩阵](ohos-device-acceptance-matrix.md)。本轮不把它们写成已解决。
