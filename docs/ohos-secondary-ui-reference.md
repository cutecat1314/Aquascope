# 二级页面原布局对照与鸿蒙原生优化

后续更新：本文记录的高级 JSON 入口已在 [原生配置表单调整](ohos-native-configuration-forms.md) 中移除，复杂规则改用字段和条目列表；导入导出改为系统文件选择器。以下为此前阶段的对照记录。

日期：2026-11-16。按用户指定的 [Aquascope 原项目](https://github.com/wanghongenpin/aquascope)在线读取 `main` 分支页面源码，提取移动端布局和操作顺序。原项目代码仅作为界面参考，未恢复旧跨平台目录或使用其工具链；实现仍是 ArkTS/ArkUI 和现有 C++ 服务。

## 原布局与实现对应

| 原项目页面 | 观察到的布局 | 本轮原生实现 |
| --- | --- | --- |
| [详情 panel.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/content/panel.dart) | 紧凑标题栏，右侧操作，移动端均分标签 | 统一 `NativeSecondaryHeader`；详情标签使用下划线选中态，保留请求/响应切换与内容分页 |
| [request_editor.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/request/request_editor.dart) | 标题栏发送按钮，请求/响应两区，请求行及头部、正文编辑 | HTTP 调试页右上发送，方法和 URL 同行；请求区分头部、正文、cURL；响应区独立显示状态、响应头和正文，切换不会丢失请求草稿 |
| [request_block.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/request_block.dart) | 先看全局开关和规则列表，新增/编辑包含启用、URL、屏蔽类型 | 原生规则页分为列表与编辑状态；常用字段使用开关、文本框和选项，新增、保存、删除和排序沿用真实后端 |
| [hosts.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/hosts.dart) | 域名和目标地址的明确输入 | Hosts 常用字段表单；脚本、环境及其他规则也配置对应字段，复杂内容保留高级 JSON 编辑 |
| [preference.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/preference.dart)、[proxy.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/proxy.dart)、[ssl.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/ssl.dart) | 设置按用途分组，使用选择器、开关和明确字段 | 网络表单提供端口、HTTPS、HTTP/2、SOCKS5、启动抓包、绕过域名；偏好表单提供主题、语言、主题色与清空确认。端口、颜色在输入时校验 |
| [encoder.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/toolbox/encoder.dart)、[js_run.dart](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/toolbox/js_run.dart) | 输入、运行操作、结果、复制分区 | 常用工具改为输入/输出两张卡片，可滚动，结果旁复制；高级工具使用同一二级标题栏和统一操作样式 |

顶部主页面仍遵守上一轮用户要求：抓包页没有“全部功能”按钮，工具箱、配置、设置根页没有“返回”按钮；返回仅在二级页面显示。

## 数据与交互

- `NativeFormCodec` 只修改对应字段；其他嵌套数据和规则 sidecar 引用保留并传回后端，保存继续遵循既有配置契约。
- URL 通配符、转义问号及脚本文本不做额外转换；新增对应回归断言。
- 导入规则有独立的 JSON 输入状态，提交后回到列表；不将文本导入按钮误标成文件选择。
- HTTP 响应与 cURL 导出结果分别呈现；保留重复响应头和原正文，编辑草稿不会被响应标签覆盖。
- 控件重复通知相同值时不再误标记脏数据，避免保存成功后仍弹出“未保存修改”。
- 补齐 `Snapshot.presentation`，将偏好管理器内的主题、语言、颜色、底部导航偏好和待处理断点数传给界面。默认值由同一管理器提供，偏好写盘失败会恢复旧内存状态。

## 实机与构建验证

手机已保留数据覆盖安装最新 Debug HAP。证据目录：`build/ui-secondary-device/`；`result.json` 汇总 15 项实机检查通过、0 项失败。

- 规则：新增一条临时禁用规则，保存、重新打开确认、删除；没有启用规则集，临时规则已移除。
- 网络：非法端口显示提示并禁用保存，没有写入无效配置。
- 偏好：保存浅色后实际界面变亮，再恢复测试前的“跟随系统”；保存后的返回不再误弹未保存提示。
- 工具：Base64 输入 `native-secondary-ui`，结果为 `bmF0aXZlLXNlY29uZGFyeS11aQ==`。
- HTTP：请求经过手机 C++ HTTP 客户端访问受控本机源站，显示 200、响应头和原正文；请求/响应、头部/正文切换保留草稿。
- 当前保持 Aquascope VPN 停止，本轮没有清空抓包记录或启用 MCP；临时源站与 HDC 转发已关闭。

`tool/ci_native.ps1` 最终通过，日志 `build/ui-secondary-ci-final.log`：C++ 61/61、ArkTS 31/31、兼容样例 26/26、Debug/Release HAP 检查各 7/7；门禁 blocking=0、contract_mismatch=0、integration_errors=0。HAP 检查包含新标题栏、表单及 codec 的编译产物。

本轮为常用二级布局和操作流程优化。复杂映射/重写/加解密、上游代理等高级配置继续提供完整 JSON 入口，未将全部高级表单宣称为逐像素复刻或完整专用编辑器；剩余设备验收项仍保留原状态。
