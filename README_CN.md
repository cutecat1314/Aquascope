# 观澜（Aquascope）鸿蒙原生工程

[English](README.md) · [构建与验证](README_OHOS.md) · [代码结构](docs/project-structure.md) · [文档索引](docs/README.md)

应用中文名称为**观澜**，英文名称为 **Aquascope**，使用 **ArkTS/ArkUI + C/C++** 构建。**API 26 是版本基线，API 20–25 是 HarmonyOS 6.0 起的向下兼容范围，API 27+ 是后续向上适配范围**；更高版本须经对应 SDK/设备验证，不视为已完成适配。旧跨平台源码及其工具链已移出本工程。

应用包含抓包、请求详情、流量规则、工具箱、证书管理、历史记录及 MCP 接入。具体实现与实机验收分别记录，构建成功不代表所有设备及协议场景已验收。

## 构建

安装 DevEco Studio 及 SDK 后，在 PowerShell 中运行：

```powershell
$env:DEVECO_SDK_HOME = 'D:\Appdata\DevEco Studio\sdk'
# 首次检出时复制无签名信息的示例配置。
Copy-Item ohos/build-profile.example.json5 ohos/build-profile.json5
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Debug
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Release
```

安装包位于 `build/native-delivery`。构建脚本不安装应用，也不操作手机或 VPN。

## 验证

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

完整门禁覆盖原生契约、数据兼容、C++ 集成、ArkTS SDK、Debug/Release 包检查与功能审计；专项入口见 [测试说明](test/README.md)。实机验证是独立阶段。

修改前请阅读 [AGENTS.md](AGENTS.md)。保持持久化数据编码兼容，保留 `third_party` 中必需的原生依赖；构建缓存和本地签名材料不属于源码改动。

原项目产品介绍已保留为[中文存档](docs/archive/original-readme-zh.md)和[英文存档](docs/archive/original-readme-en.md)。许可证为 [Apache 2.0](LICENSE)。
