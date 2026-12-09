# Aquascope {{VERSION}} · 未签名 HAP

本页由 `tool/publish_unsigned.ps1` 生成，产物在本地用 DevEco 工具链构建，GitHub Actions 只负责校验并发布。

| 项目 | 值 |
| --- | --- |
| 应用 | Aquascope |
| Bundle | `{{BUNDLE}}` |
| 版本 | {{VERSION}}（versionCode {{VERSION_CODE}}） |
| 目标 SDK | HarmonyOS {{SDK}} |
| 构建模式 | release |
| 产物 | `{{ARTIFACT}}` |
| 大小 | {{SIZE}} |
| SHA-256 | `{{SHA256}}` |
| 构建时间（UTC） | {{BUILT_AT}} |
| 源码提交 | `{{COMMIT}}` |

## 这是未签名包

- 包内**不含任何签名信息**，不能直接 `hdc install` 到设备。
- 安装前请用你自己的调试或发布证书签名，例如在 DevEco Studio 中打开工程配置自动签名，或用 `hap-sign-tool` 走 `sign-app` 流程。
- 仓库里不保存任何签名材料（`.sign/`、`build-profile.json5` 已被忽略），签名私钥始终留在你本机。

## 校验

```bash
sha256sum -c {{ARTIFACT}}.sha256
# 或
sha256sum {{ARTIFACT}}
```

期望值：`{{SHA256}}`

## 包内容

- `libs/arm64-v8a/libaquascope_core.so`：抓包/代理核心（C++）
- `libs/arm64-v8a/libaquascope_zstd.so`：zstd 解压
- `libs/arm64-v8a/libfastdev_quickjs_runtime.so`：QuickJS 运行时
- `ets/modules.abc`、`resources.index`：ArkTS 与资源

`manifest.json` 记录了同一份校验信息，供 CI 复核。
