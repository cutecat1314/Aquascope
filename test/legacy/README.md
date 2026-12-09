# 归档测试（不属于门禁）

这些文件断言的是原生迁移前的 Flutter/MethodChannel 桥接，相关 API 已被删除，因此无法在当前代码上通过：

| 文件 | 失效原因 | 当前覆盖位置 |
| --- | --- | --- |
| `ohos_file_picker_test.cjs` | `pickFiles({argument}, {success,error})` 方法通道签名 | `ohos_native_documents_test.cjs`（真实 `EntryAbility` 委托与文档服务） |
| `ohos_services_test.cjs` | `OhosServices.handle()` 调度器已移除，改为直接调用方法 | `ohos_services_platform_test.cjs`（外链、扫码、分享面板） |
| `ohos_vpn_lifecycle_test.cjs` | `configureFlutterEngine` / MethodChannel 启动链路 | `ohos_vpn_ipc_test.cjs`、`ohos_background_test.cjs`、`ohos_vpn_tunnel_start_test.cjs` |
| `ohos_native_ui_test.cjs` | `MethodCallHandler.onMethodCall` 与隐藏 Flutter 引擎 | `ohos_native_backend_ui_test.cjs`、`ohos_native_ui_labels_test.cjs` |

保留文件本身是为了在需要追溯旧行为时仍可阅读；`tool/ci_native.ps1` 与 `node --test test/*.cjs` 都不会执行本目录。若确认无需追溯，可整目录删除。
