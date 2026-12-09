# 测试入口

## 完整验证

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

完整门禁包含主机 C++ 集成、当前 ArkTS SDK 测试、兼容样例、Debug/Release 构建及包检查、契约与功能审计。`-HostOnly` 不代表完整安装包验收。

## 当前 ArkTS 门禁

`tool/ci_native.ps1` 自动发现 `test/ohos_*_test.cjs` 并逐个执行，新增测试不需要再改 CI 脚本，也不会出现“测试文件存在但从未执行”的情况。本地等价命令：

```powershell
node --test test/ohos_*_test.cjs
```

| 测试 | 范围 |
| --- | --- |
| `ohos_native_backend_ui_test.cjs` | 原生 UI 状态、N-API/平台端口、取消和错误传播 |
| `ohos_native_codecs_test.cjs` | 当前表单、页面 DTO、边界和兼容语义 |
| `ohos_native_transport_test.cjs` | VPN 传输标记及目的端口 |
| `ohos_native_documents_test.cjs` | 实际 EntryAbility 委托与文档服务；证书、配置、历史、正文文件流、短写、取消和清理 |
| `ohos_native_vpn_chain_test.cjs` | 真实 ArkTS `VpnTunnel.ets` 直连生产后端：HTTP/HTTPS/二进制正文一致性、抓包索引与请求头、WebSocket、SSE、h2c 隧道、HTTPS+ALPN h2 逐流抓包 |
| `ohos_vpn_tunnel_start_test.cjs` | 隧道启动契约：2200003 重试使用新的 `VpnConnection`、失败尝试先清理、`protectProcessNet` 保护自身流量、EAGAIN 退避上限 |
| `ohos_vpn_test.cjs` | 包配置、TUN 读写、EAGAIN 重试与隧道停止 |
| `ohos_vpn_regression_test.cjs` | TCP/UDP 解析与连接复用的回归防护 |
| `ohos_vpn_ipc_test.cjs` | UI 与 VPN 扩展进程之间的状态文件与取消语义 |
| `ohos_bypass_test.cjs` | 绕过规则、域名/TLS SNI 解析与边界 |
| `ohos_background_test.cjs` | 后台任务启动、系统取消与监听释放 |
| `ohos_native_migration_test.cjs` | 原生路由栈、外观状态与代码高亮/折叠 |
| `ohos_native_advanced_test.cjs` | 高级工具与规则编辑器模型、编辑器解析边界 |
| `ohos_native_detail_test.cjs` | 详情页编解码、导航守卫与文案资源 |
| `ohos_services_platform_test.cjs` | 外链、扫码与系统分享面板（含重复打开、空记录、失败释放锁） |

`ohos_native_vpn_chain_test.cjs` 需要先执行 `tool/build_ohos_native.ps1 -Mode Host` 生成 `build/native-host/aquascope_proxy_host.exe`（生产后端宿主进程），再用真实 `VpnTunnel.ets` 把请求送入该监听器，逐字节比对客户端收到的正文、生产抓包索引与正文服务返回值。

| 夹具 | 说明 |
| --- | --- |
| `support/native_runtime.cjs` | SDK 自带编译器执行真实 ArkTS，系统 API 由测试显式提供 |
| `support/ohos_runtime.cjs` | 同上，并预置 N-API、证书、剪贴板、Buffer 等模块级导入的默认桩 |

文档服务测试由原 `ohos_native_certificate_files_test.cjs` 更名，覆盖范围与统一服务一致，CI 入口同步更新。

## 归档

`test/legacy/` 保存原生迁移前的 Flutter/MethodChannel 测试，它们断言的 API 已被删除，不属于门禁，也不应被当作验收结果。明细见 `test/legacy/README.md`。

## 其他入口

- C++：`pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_ohos_native.ps1 -Mode Host`，源代码在 `native-backend/tests`。
- 数据兼容：`python tool/shadow_compare.py`，固定样例在 `fixtures/ohos_native_compat`。
- HAP：`python test/ohos_native_build_test.py`，使用 SDK 与已构建安装包；可通过 `AQUASCOPE_TEST_HAP` 指定产物。
- 依赖守卫：`python tool/check_native_only.py`。

设备截图和本地探针输出放在 `build`，不作为测试源码提交。
