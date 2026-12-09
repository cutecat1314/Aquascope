# VPN 启动链路与测试门禁修复（2026-12-08 晚第二轮）

本轮处理两类问题：实机冒烟遗留的隧道启动缺陷，以及 `test/` 中大量“存在但从未执行”的 ArkTS 测试。未做设备操作，实机验证项在文末单列。

## 产品缺陷

### VPN create 重试复用了已销毁的连接

`VpnTunnel.start()` 先在 `createVpnConnection()` 之后调用 `safeDestroy()` 清理残留，失败重试时又用同一个 `VpnConnection` 对象再次 `create()`。该对象在上一次 `destroy()` 后已经失效，重试会在几十毫秒内以 `2200003` 失败，正好对应冒烟中“新包两次都在 43 ms 内失败、旧包重试 23 s 后成功”的差异。

现在 `createTunnel()` 每次尝试都新建 `VpnConnection`，失败尝试先清理再退避（0 / 400 / 1200 ms，最多 3 次），可重试错误仍限定为 `2203002` 与 `2200003`，其他错误立即上报。

### 扩展自身流量没有排除出隧道

`vpnExtension.VpnConnection.protectProcessNet()`（API 22 起提供）此前从未调用。缺少它时，扩展进程自己的中继 socket（UDP/DNS 转发、上游连接）会被自己刚建立的 TUN 捕获，域名解析与转发形成自环。冒烟中“IP 直连正常、域名一律 502”与该自环一致。

现在 `create()` 成功后调用 `protectProcessNet()`：方法不存在时跳过，调用失败只记 warn，不影响隧道运行（权限或旧版本设备不会因此启动失败）。

### 空闲 TUN 读取固定 10 ms 轮询

`readLoop()` 遇到 EAGAIN 固定等待 10 ms，空闲时每秒约 100 次唤醒；实机 14 分钟产生 36088 行 `file_api` 日志。改为按连续 EAGAIN 次数几何退避：5 / 10 / 20 / 40 / 80 / 120 ms 封顶，读到数据立即归零。

## 测试门禁

### 夹具缺模块级导入的桩

`test/support/ohos_runtime.cjs` 只替换了部分 SDK 模块。`NativeCore.ets` 在模块顶层 `import core from 'libaquascope_core.so'`，任何加载 `EntryAbility` 或页面的测试都会直接抛 `Unexpected SDK dependency`；`$r` 资源函数也未注入。补齐 N-API、`@ohos.security.certManager`、`@ohos.pasteboard`、`@ohos.buffer`、`@ohos.file.fs`、`@kit.ArkUI`、`@kit.LocalizationKit`、`@kit.ImageKit`、`UIAbility`、`VpnExtensionAbility` 的默认桩，并注入 `$r` 后，此前失败的 40 余个用例恢复可执行。

### CI 只执行 6 个文件

`tool/ci_native.ps1` 用硬编码列表跑 Node 测试，`test/` 下 10 个文件从未进入门禁。改为自动发现 `test/ohos_*_test.cjs`，新增测试不会再漏接。门禁规模从 6 个文件 / 70 项增加到 16 个文件 / 148 项。

### 断言已删除 API 的遗留用例

4 个文件整体断言 Flutter/MethodChannel 桥接（`configureFlutterEngine`、`onMethodCall`、`handle()`、`pickFiles({argument}, {success,error})`），相关 API 在原生迁移中已删除，无法修复也不该长期标红。归档到 `test/legacy/` 并在 `test/legacy/README.md` 说明失效原因与当前覆盖位置。

保留的文件中，失效断言按现状改写：`ohos_vpn_test.cjs` 删除 4 个旧签名的文件导出/扩展启动用例；`ohos_native_migration_test.cjs`、`ohos_native_advanced_test.cjs`、`ohos_native_detail_test.cjs` 补上 `NativeUiStore.initialize()`（`AppStorage.set` 只写已存在的键，未初始化时导航状态不可见），并把方法通道调用计数断言换成导航状态与守卫断言。`OhosServices` 的 8 个旧调度器用例由 `ohos_services_platform_test.cjs` 按直接方法调用重写。

### PowerShell 5.1 把 stderr 当致命错误

`ci_native.ps1` 与 `build_ohos_native.ps1` 在 `$ErrorActionPreference = 'Stop'` 下调用原生命令。hvigor 的 ArkTS 警告和 python 的进度点都写到 stderr，Windows PowerShell 会包装成 `NativeCommandError` 并终止构建，导致 HAP 明明构建成功却判定失败（`pwsh` 7 的行为不同，所以此前未暴露）。现在只在原生命令调用期间降到 `Continue`，仍以退出码判定结果。

## 验证

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

本轮实跑结果（Windows PowerShell 5.1，DevEco SDK `D:\Appdata\DevEco Studio\sdk`）：

| 阶段 | 结果 |
| --- | --- |
| 契约 / 存储清单 / 原生依赖守卫 | 通过 |
| CTest（主机 C++） | 63/63 |
| ArkTS Node 测试 | 148/148（16 个文件） |
| 影子对比 | 26/26 |
| 入口检查 | 通过 |
| Debug HAP + 包内容检查 + 构建测试 | 通过（8 项） |
| Release HAP + 包内容检查 + 构建测试 | 通过 |
| 功能审计 | blocking 0 |

新增 `test/ohos_vpn_tunnel_start_test.cjs` 6 项：重试使用新连接、失败尝试先清理、`protectProcessNet` 调用一次、保护失败不影响运行、不可重试错误不重试、EAGAIN 退避阶梯与上限。

## 仍需实机确认

- 域名请求 502：本轮补上了 `protectProcessNet()`，但自环是否为唯一原因需要装包复测（`http://neverssl.com/` 与 `http://1.1.1.1/` 对照）。按 `AGENTS.md`，设备与 VPN 操作属于单独授权阶段，本轮未执行。
- `2200003` 重试：真机首次失败后能否在 3 次内建立隧道，需复测确认退避时长是否足够。
- 空闲 EAGAIN 日志量：预期从约 43 条/秒降到个位数，需读 hilog 统计。
