# 鸿蒙原生 UI 迁移

> 历史迁移记录：下文描述早期仍有 Dart 后端的阶段。当前工程已独立使用 ArkTS/ArkUI 和 C/C++，请勿执行下文旧工具链命令。现行架构见 [README_OHOS](../README_OHOS.md)，最新界面检查见 [原生 UI 优化记录](ohos-native-ui-review.md)。

更新：2026-11-15。**代码层面的界面迁移完成；真机交互验收待进行。**

## 启动与运行架构

鸿蒙 `lib/main.dart` 分支注册平台插件后，运行空白的 `SizedBox.shrink()` 引擎宿主并启动 `OhosRuntime`，随后直接返回，不创建 `FluentApp`、`MobileHomePage` 或 Flutter Navigator。Android、iOS 和桌面的原有入口保留。

`Index.ets` 始终显示 `NativeWorkspace`。唯一的 `FlutterPage` 永久隐藏，`shouldPauseWhenInvisible: false` 用于保留 Dart 引擎、平台通道和代理任务。保留 Flutter 引擎不代表保留 Flutter 界面：鸿蒙运行时禁止 `openSection/openRequest/openFeature` 的 Flutter 回退，旧移动页中的桥接注册及 `native_feature_routes.dart` 已移除。

`OhosRuntime` 独立拥有代理、请求集合、VPN 确认状态、历史监听、MCP 和生命周期恢复；代理启动不再依赖 Flutter 页面的 `initState`。所有 UI、编辑器、返回提示和操作确认使用 ArkTS/ArkUI；网络核心、配置管理器及存储继续使用原有 Dart 实现。

## 已迁移入口

| 界面 | 原生实现与操作 |
| --- | --- |
| 抓包首页、全部功能 | 请求摘要、分组、快速搜索、清空确认、VPN 开停及忙状态、待处理断点提示、完整原生功能菜单 |
| 全量流量与搜索 | 不受首页 200 条摘要窗口限制，50 条分页；URL、方法、头部、正文、MIME、协议、状态及耗时过滤，正则与大小写选项，排序、多选、批量收藏/删除/保存历史、HAR 与 ZIP 导出、远程分享 |
| 请求详情 | 请求/响应头分页、文本/JSON/HEX、完整 JSON 树、连接与应用信息、二进制导出、图片及音视频预览、编辑重发、重放、HAR 与原始报文导出 |
| WebSocket / SSE / MQTT | 消息分页、方向、时间、长度、完整帧正文与导出；MQTT 自动打开消息视图并解析类型、Topic 与包 ID |
| 请求更多操作 | 复制 URL/cURL/fetch/Python/原始请求响应，收藏和命名、历史保存、标记/已读、系统分享、远程分享、原生规则创建快捷入口 |
| 历史与收藏 | 原有文件导入、分页、归档详情、重命名、删除、请求编辑与导出；归档使用独立别名，保持原始 ID、时间、二进制内容和响应关联 |
| 网络设置 | 端口、HTTPS、SOCKS5、HTTP/2、启动抓包、历史保留时间、绕过域名、上游代理及认证 |
| 偏好与过滤 | 深浅色/系统主题、主题色、语言及地区、底部导航、已读、清空确认、内存阈值；应用 allow/deny 列表、域名正则过滤、关键词高亮 |
| CA 与客户端证书 | CA 信息及安装指引、导出证书/私钥/P12、导入/生成/恢复 CA；mTLS 总开关、证书导入、编辑、分页、导出和删除 |
| 弱网、上报与 MCP | 弱网规则/自建预设，上报目标，MCP 地址、端口、Token、脱敏和运行状态；鸿蒙使用移动端 Bearer 鉴权 |
| 远程设备与关于 | 连接/断开、扫码、已存设备信息、配置获取与同步、项目/许可证/发行页/赞助链接 |
| 八类规则 | 屏蔽、断点、重写、映射、加解密、脚本、Hosts、环境；创建、编辑、删除、顺序、导入导出、脚本源码及日志 |
| 常用与高级工具 | JSON、URL、Base64、HEX、哈希、时间戳；HTTP、WebSocket、JavaScript、重放任务、QR、XML、文本对比/编辑、Unicode、AES、正则及证书哈希 |
| 复杂编辑器 | 原生 RichEditor、词法高亮、查找替换、只读折叠预览；JSON 树的节点浏览、新增、替换、改名、删除及数组重排；折叠不改变完整编辑源文 |
| 断点执行 | 直接接入原拦截器，原生待处理队列、请求/响应编辑、文件正文选择、放行或丢弃；保留原始正文模式保持 gzip 等编码和原字节 |

## 数据与异步保证

- 网络修改沿用既有拦截器、优先级、规则匹配及各 manager 的 serializer，没有另建原生配置库。
- 设置保存等待实际写盘；网络应用、偏好和 MCP 失败会恢复旧配置。证书、弱网和上报 manager 的并发首次加载共用同一个完成后的实例，避免设置保存被启动预加载覆盖。
- 原生收藏按原始请求 ID 去重，保留时间和二进制数据；清空历史中的最后一条记录会截断文件，避免再次打开时出现旧数据。
- 归档别名最多缓存 512 个；已读和手动标记各有 5000 条上限。返回根界面释放归档和媒体预览缓存。
- 原生导航使用路由栈；离开脏编辑器先确认。返回详情时先恢复目标屏幕，再通知功能变化，防止隐藏编辑器误发新请求。
- CPU 密集的高级运算及全量正则搜索使用独立 isolate 与超时；JS 保留独立执行环境。文件选择和系统交互不使用普通 RPC 超时。

## 主机验证

最终验证：**149 项 Dart/Flutter/Socket/存储测试、110 项 ArkTS 行为与平台边界测试、6 项 HAP 合同检查，合计 265 项通过。** 这是本次针对性回归，不表示运行了整个仓库的全部测试。

新增覆盖：设置写盘与回滚、地区语言、MCP 失败恢复、三个 manager 并发初始化、全量流量搜索与多选删除、归档 ID/时间/字节完整性、收藏去重、空历史截断、JSON 树编辑及路径校验、请求和响应 gzip 断点放行、无 Flutter 页面的运行时真实 Socket 抓包、原生路由观察顺序、主题状态、代码高亮/折叠、归档详情导出以及 Flutter 回退拒绝。

```powershell
node --test test/ohos_native_migration_test.cjs test/ohos_native_advanced_test.cjs test/ohos_native_ui_test.cjs test/ohos_native_detail_test.cjs test/ohos_background_test.cjs test/ohos_vpn_ipc_test.cjs test/ohos_vpn_lifecycle_test.cjs test/ohos_vpn_test.cjs test/ohos_bypass_test.cjs test/ohos_file_picker_test.cjs test/ohos_services_test.cjs test/ohos_vpn_regression_test.cjs
$env:PATH="$PWD\third_party\flutter_js\windows\shared;$env:PATH"
flutter test --no-pub test/ohos_native_migration_test.dart test/ohos_native_advanced_test.dart test/ohos_native_rule_storage_test.dart test/ohos_native_ui_test.dart test/ohos_native_detail_test.dart test/ohos_native_config_storage_test.dart test/ohos_ui_test.dart test/ohos_vpn_state_test.dart test/widget_test.dart test/ohos_capture_chain_test.dart test/ohos_javascript_test.dart --reporter expanded
flutter build hap --debug --no-pub
python test/ohos_native_build_test.py
```

构建使用本机鸿蒙 Flutter SDK、DevEco SDK/JBR。包合同检查确认新的 ArkUI 编辑器和 Dart 运行时/设置/归档/JSON 服务均进入 HAP，交付包与编译输出的 SHA-256 一致。

产物：`build/ohos/hap/entry-default-signed.hap`。

## 验证边界

本轮没有安装或操作手机，也没有修改现有 VPN。主机测试对系统 SDK、TUN 和 ArkUI 可观察运行时使用替代；仍需真机确认系统键盘与 RichEditor、显示/返回切换、媒体、文件保存/分享/扫码、CA 安装以及后台系统策略，不能把代码迁移描述为这些真机项目已验收。

应用枚举受系统权限约束，目前通过准确 bundle ID 编辑应用过滤；CA 需要用户在系统设置安装。正文按页预览；JSON 树约 512 KiB、解压预览 1 MiB、普通格式化 JSON 64 KiB，超限明确报错，原始导出不改写正文。代码高亮在 64 KiB 内启用，大文档继续保留完整编辑内容。通用按钮与基础页面有中英文资源，部分复杂表单字段仍使用英文，其他语言可能回落英文；这些是后续本地化与交互打磨事项。
