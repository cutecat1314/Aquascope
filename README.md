# Aquascope for HarmonyOS

[中文](README_CN.md) · [Build and verification](README_OHOS.md) · [Project structure](docs/project-structure.md) · [Documentation](docs/README.md)

Aquascope (Chinese name: 观澜) is an independent HarmonyOS application built with ArkTS/ArkUI and C/C++. **API 26 is the compile/target/acceptance baseline; API 20–25 (HarmonyOS 6.0+) are the downlevel compatibility range; API 27+ is the forward-adaptation range and requires separate SDK/device verification.** The release gate also builds an API 20 compatibility HAP. Its original cross-platform source trees and toolchain are no longer part of this checkout.

The application provides native capture views, request inspection, traffic rules, tools, certificate management, history and MCP integration. Implementation and device acceptance are tracked separately; a successful build does not establish complete device or protocol acceptance.

## Build

Use PowerShell with DevEco Studio and its SDK installed:

```powershell
$env:DEVECO_SDK_HOME = 'D:\Appdata\DevEco Studio\sdk'
# First checkout only: this example contains no signing credentials.
Copy-Item ohos/build-profile.example.json5 ohos/build-profile.json5
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Debug
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Release
```

Packages are written to `build/native-delivery`. The build does not install the application or operate a device/VPN.

The example profile builds unsigned packages. Configure your own local signing profile in DevEco Studio for device installation; signing files and SDK paths are excluded from Git. The OpenSSL build requires MSYS2 Perl/Make (see [the native build guide](README_OHOS.md)).

## Verify

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

The gate checks native contracts, data compatibility, C++ integration tests, ArkTS SDK tests, Debug/Release packages and the functional audit. See [test entry points](test/README.md) for focused checks. Device verification is a separate stage.

Read [AGENTS.md](AGENTS.md) before making changes. Keep generated files and local signing material out of source changes. Preserve persisted data encodings and the required native dependencies in `third_party`.

The original product descriptions are preserved in [English](docs/archive/original-readme-en.md) and [Chinese](docs/archive/original-readme-zh.md). The project license is [Apache 2.0](LICENSE).
