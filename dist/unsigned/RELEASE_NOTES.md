# Aquascope 1.0.0 · 未签名 HAP

本页由 `tool/publish_unsigned.ps1` 生成，产物在本地用 DevEco 工具链构建，GitHub Actions 只负责校验并发布。

| 项目 | 值 |
| --- | --- |
| 应用 | Aquascope |
| Bundle | `com.aquascope.app` |
| 版本 | 1.0.0（versionCode 1000000） |
| 目标 SDK | HarmonyOS 26.0.1.120 (Beta1) |
| 构建模式 | release |
| 产物 | `Aquascope-1.0.0-unsigned.hap` |
| 大小 | 9.4 MB |
| SHA-256 | `d319347b79c87a5a9229dbfcf6ce51cc046db3919b900b549fb83ef23cc94ecf` |
| 构建时间（UTC） | 2026-12-09T10:25:08Z |
| 源码提交 | `bea18b0` |

## 这是未签名包

- 包内**不含任何签名信息**，不能直接 `hdc install` 到设备。
- 安装前请用你自己的调试或发布证书签名，例如在 DevEco Studio 中打开工程配置自动签名，或用 `hap-sign-tool` 走 `sign-app` 流程。
- 仓库里不保存任何签名材料（`.sign/`、`build-profile.json5` 已被忽略），签名私钥始终留在你本机。

## 校验

```bash
sha256sum -c Aquascope-1.0.0-unsigned.hap.sha256
# 或
sha256sum Aquascope-1.0.0-unsigned.hap
```

期望值：`d319347b79c87a5a9229dbfcf6ce51cc046db3919b900b549fb83ef23cc94ecf`

## 包内容

- `libs/arm64-v8a/libaquascope_core.so`：抓包/代理核心（C++）
- `libs/arm64-v8a/libaquascope_zstd.so`：zstd 解压
- `libs/arm64-v8a/libfastdev_quickjs_runtime.so`：QuickJS 运行时
- `ets/modules.abc`、`resources.index`：ArkTS 与资源

`manifest.json` 记录了同一份校验信息，供 CI 复核。
