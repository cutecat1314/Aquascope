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

## R4 状态（2026-12-11）

`hdc list targets` 为空，本轮没有新增设备截图/录屏，因此字体缩放、暗色、横竖屏/分屏、2000+ 长列表 A/B、键盘避让与系统保存面板仍为 **blocked: no device**，上面的历史 21 项通过不覆盖这些维度。完整矩阵、API 26 长列表配置、证据命名与回滚要求见 [R4 实机 UI 执行单](ohos-native-form-coverage.md#r4-实机-ui-执行单2026-12-11blocked-no-device)；设备授权与 11 项功能验收见[设备矩阵](ohos-device-acceptance-matrix.md)。本轮未修改 UI 或标签期望，审计 `unverified=11` 不变。

## R4 后续 UI 收口（2026-12-12，本地完成、设备未验证）

> 版本边界：API 26 是基线；这些 UI 改动在 API 20–25 属于向下兼容验证范围，在 API 27+ 属于向上适配复核范围。编译通过不代表各版本设备上的视觉、键盘、字体和列表行为已经验收。

本轮按“保持现有设计系统、先结构与可访问性”的原则完成：

- 抓包页搜索范围、匹配模式与最近/域名分段统一为 `NativeSegmentButton`，通过 `@Prop` 驱动高亮及 `accessibilitySelected`；底部导航同步选中语义。
- 新增 `NativeEmptyState`，历史、收藏、暂停、重放、规则、工具箱在空列表时显示说明和可执行的恢复动作；抓包空态增加启动或全部记录入口，筛选无结果可一键重置。
- 请求行朗读补充状态、时间、大小、耗时及长按提示；主要头部操作、表单增删/排序、规则操作和工具操作的触控高度提升至 44vp。
- 浅色 `native_muted`、成功、代码语法色在静态 surface/track/tint 上至少 4.5:1；派生 accent 同时校验 track 与其自身 10% 混合底色（亮/暗两套均至少 4.5:1），用户保存的 accent 原值不变。暗色静态资源保持原值。
- 根页面使用 `KeyboardAvoidMode.RESIZE_WITH_CARET`，列表/表单继续自行滚动；实际焦点跟随和键盘回弹仍需设备确认。
- 快照行增加逐字段等价判断。只有新增、删除、顺序或请求字段变化才重新发布 `nativeUiItems`，避免 500ms 空闲快照触发过滤及 `LazyForEach` 全量重载；选中行对象仍原地更新。

验证：`build/ci-r4-ui-final2.log` 与 `build/ci-r4-ui-final2.exit.txt` 为 `CI_EXIT=0`，CTest 64/64、Node 165/165，Debug/Release HAP 均通过；审计仍为 `blocking=0`、`unverified=11`、`stable_error=53`、`runtime_error=46`。`ohos_native_ui_labels_test.cjs` 为 11/11，新增空态/语义/键盘及三语资源检查；`ohos_native_backend_ui_test.cjs` 新增相同快照不重复发布和重排必达断言。

设备复核：2026-12-12 `hdc list targets=[Empty]`，`tool/device_acceptance.py --dry-run` 退出 2、`{"blocked":11}`，报告位于 `build/device-test/2026-12-12/acceptance-044933.json`。因此上述改动只证明编译、资源、状态契约与主机行为，不证明实机视觉、帧率、触感、键盘或保存面板；`unverified` 未减少。
