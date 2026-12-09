# 原生 UI 实机复测与底部导航修复

日期：2026-11-16。手机：5MT0226331013880，1320 × 2848。最新 Debug 原生包已保留数据覆盖安装。

## 底部导航

用户确认异常为底部黑边、留白和高度。实机定位为：导航组件自身含 14vp 上下留白，叠加 56vp 点击区后总高 70vp；系统手势区域背景为黑色。

- 导航总高改为 56vp，点击区 48vp，图标和文字保持居中。
- `Index` 增加独立背景层，仅向底部系统安全区扩展绘制；控件继续位于安全区内。
- 四个主页面实际切换通过。导航高度由 237px 降为 189px，手势区与导航栏截图采样颜色一致，均为 RGB(33,35,40)，黑边消失。
- 选中项改为 `@Prop`，保证组件接收页面传入的选中态。

实现参考华为的 [expandSafeArea 文档](https://developer.huawei.com/consumer/en/doc/harmonyos-references/ts-universal-attributes-expand-safe-area/)，只扩展背景绘制，不把点击控件放进系统手势区域。

截图：`build/ui-device-followup/navigation-reported.png` 为修复前；`nav-compact.png`、`nav-tools.png`、`nav-config.png`、`nav-settings.png`、`nav-home-final.png` 为修复后。

## 同轮发现并修复的问题

| 问题 | 修复与验证 |
| --- | --- |
| JSON 树显示 Invalid editor state | `AppServices::Structure` 原本只回传参数；新增共享生产代码 `tools/json_tree.cpp`，返回真实树形 DTO，并支持节点浏览、替换、增删、重命名、数组重排、分页和边界校验。保留旧的普通 JSON 规范化输入契约 |
| 进入子节点后列表保留父级内容 | `NativeJsonTree` 列表标识加入路径与节点内容；补充源文更新的异步过期保护，以及只读单值的显示。实机“对象 → 数组 → 单值 → 上一级”通过 |
| 详情分段按钮贴边 | 两处分段控件宽度扣除左右 14vp，实机边界恢复 |
| 请求时间显示原始毫秒数 | `NativeTrafficFormat` 将原生毫秒时间转为手机本地时分秒，兼容既有格式化字符串及秒时间戳 |
| 二维码保存取消后出现红色英文错误 | 取消改为普通“已取消”提示；实机文件选择取消后可继续操作 |

## 设备验证

证据由实际手机布局、截图和实际请求结果组成，`build/ui-device-followup/result.json` 汇总 **21 项通过、0 项失败**。

覆盖：最新二维码表单及截图解码、未保存提示和取消保留输入、设置目录搜索、系统返回、受控 HTTP 抓包与响应正文、HAR 导出取消、JSON 对象/数组/单值及父节点导航、时间显示、二维码保存取消、四个主导航页面背景和高度、停止状态恢复。

受控请求路径：本机客户端 → HDC 转发 → 手机原生代理 → HDC 反向转发 → 本机 HTTP 源站。它证明手机代理、抓包列表和详情数据联动；**不作为浏览器流量经过 TUN 的证明**。

本轮实际启动并停止了 Aquascope VPN，最终恢复测试前的停止状态。没有清空记录、修改已有规则或启用 MCP。最终确认 HDC 转发列表为空，18083 测试源站无监听。

## 代码与构建检查

`tool/ci_native.ps1` 最终退出码 0，日志：`build/ui-device-followup/ci-final.log`。

- CTest 61/61；其中增加了实际结构接口 DTO、节点修改、重排、转义/空键、分页、非法路径及大小限制断言。
- ArkTS 28/28，增加时间格式兼容检查。
- 固定兼容样例 26/26；Debug/Release HAP 包检查各 7/7。
- 功能门禁 blocking=0、contract_mismatch=0、integration_errors=0；23 个 UI 方法、42 个功能、13 个操作及 43 个 MCP 工具保持不变。

未把全量 HTTPS/浏览器 TUN、长期后台稳定性、全部高级工具、主题切换、字体放大和剩余 11 项设备验收统一标记完成。
