# 鸿蒙真机首轮测试

用户在此前仅代码测试的阶段之后明确要求开始实机测试。本阶段使用已连接的 ARM64 鸿蒙手机（API 26），未使用模拟器；仅修改鸿蒙相关实现。覆盖安装签名 HAP，保留现有应用数据。

## 已发现并修复

1. **VPN 状态跨进程失效**：VPN 扩展与 Flutter 主界面运行在不同进程，静态变量无法共享，导致启动确认超时。改为应用私有目录中的原子状态文件，UI 写入命令代次，扩展按代次发布状态，UI 定期读取并通知 Flutter。增加独立模块实例共享真实临时文件的测试，覆盖旧代次、进程重建与短写入。
2. **非阻塞 TUN 暂无数据被当成致命错误**：真机 `fileIo.read` 返回 13900010（Try again）。现在延迟后重试，其他读取失败仍停止隧道并保留错误原因；代码测试覆盖恢复读取。
3. **退到后台后 Dart 代理不响应**：修复前，USB 转发到手机代理的 `/ping` 在前台返回 200/pong，退到桌面约 5 秒后超时，VPN 扩展进程仍存在。现在在启动 VPN 前申请数据传输持续后台任务，停止/启动失败时释放；系统取消后台任务时关闭 VPN 并发布原因，避免流量进入失去代理的隧道。
4. **JavaScript 编辑器软键盘布局溢出**：真机出现底部 32 像素 RenderFlex 溢出。鸿蒙页面改为弹性布局，运行时请求隐藏软键盘。重新验证键盘展开画面与默认脚本输出。

## 本轮实际结果

| 项目 | 实测结果 | 边界 |
| --- | --- | --- |
| 签名 HAP 覆盖安装与应用启动 | 成功 | 未清空应用数据 |
| VPN 启动、停止、再次启动 | 界面与原生状态正常切换 | 不替代长期稳定性测试 |
| Dart 代理后台存活 | 后台 5、10、20 秒均返回 200/pong；数分钟后的追加检查也正常 | 尚未验证 10 分钟以上 |
| 手机内代理转发 HTTP | example.com 返回 200，正文含 Example Domain，手机请求列表显示对应 200 记录 | PC 客户端经 USB 转发直接进入手机代理，绕过手机 TUN |
| 手机内代理转发 HTTPS | example.com 返回 200，正文含 Example Domain，手机请求列表显示解密后的 GET 与 200 | 仅测试客户端临时跳过证书校验，未改变手机证书设置；不证明浏览器信任 CA |
| Rust CodeForge 编辑器与 QuickJS | 页面正常显示，运行默认脚本输出 Hello, World! | 未宣称全部脚本 API 已逐项真机验证 |
| JavaScript 软键盘布局 | 修复后未再出现原有溢出 | hdc 批量注入带括号文本曾与自动配对交互，不能把该注入尝试算作成功编辑测试 |
| 系统文件选择器 | 能打开并取消 | 尚未实际导入、导出文件 |
| 手机浏览器经 TUN 抓包 | 已见真实 CONNECT；修复前部分连接中止 | 用户已打开网页，但尚缺 URL、刷新加载结果与对应成功响应，完整链路待核对 |

后台任务使用 SDK 公开的 DATA_TRANSFER 模式。当前 SDK 声明：需要更新进度通知，超过 10 分钟未更新可能取消任务。本轮没有实现 live view 进度通知，**不能据此宣称无限期后台抓包已解决**；取消后的关闭路径有代码测试，实际长期策略仍待验证。TUN 非阻塞轮询还会产生较多系统 file API 日志，性能应继续观察。

IPv6 TUN、受限的应用进程归属、画中画等原有边界仍保留。浏览器 HTTPS 证书安装与信任、WebSocket/SSE、规则修改、断点、分享、二维码及持久化功能尚未逐项完成真机验收。

## 回归验证

- ArkTS 行为测试：57 项通过，包括后台权限失败、系统取消关闭 VPN、跨进程状态及 EAGAIN 恢复。
- 鸿蒙专项 Flutter / 主机 FFI / Socket / widget：73 项通过。
- 最新签名 HAP ARM64 原生库合同检查：5 项通过。
- 合计 135 项代码检查通过；这些数量不计作真机用例数量。
- ArkTS 编译、HAP 打包与签名通过。此前扩大共享回归的 3 个既有失败仍见 `ohos-capture-chain-test.md`，本阶段未修改其范围。

```powershell
node --test test/ohos_background_test.cjs test/ohos_vpn_ipc_test.cjs test/ohos_vpn_lifecycle_test.cjs test/ohos_vpn_test.cjs test/ohos_bypass_test.cjs test/ohos_file_picker_test.cjs test/ohos_services_test.cjs
python test/ohos_native_build_test.py
```

本地证据保存在忽略的 `build/device-test/` 中，包括 `background-after.json`、`device-proxy-http-https.json`、`js-keyboard-after.png`、`js-final-run.json`。日志可能含设备实际流量，不提交或公开原始抓包。测试产物为 `ohos/entry/build/default/outputs/default/entry-default-signed.hap`。

本轮结束时已移除专用于测试的 USB 19099→9099 转发，确认转发列表为空。手机停留在 Aquascope 请求页，保留用户要求的抓包开启状态，以便手动刷新网页继续核对；最后截图为 `final-request.png`。

自动审批曾拒绝通过 hdc 启动外部浏览器测试页，返回 `blocked by policy`。没有改用其他自动化路径重试同一动作，已交由用户手动打开网页。
