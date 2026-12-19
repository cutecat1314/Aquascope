# P0 entry 集成记录（2026-12-16）

本文件记录实机验证前的集成轮次，下面的产物哈希和设备边界属于历史状态。后续已授权安装并执行设备验证，
实机修复、最新产物和未完成项目见 [P0-DEVICE-VALIDATION-20261216.md](P0-DEVICE-VALIDATION-20261216.md)。

用户已授权将 mihomo 并入现有 `ohos/entry` 并修改 HAP/CTest 门禁。本轮完成源码和打包集成，
没有安装应用或执行设备/VPN 操作。历史六项 blocked 记录保留，不能整体改判为 pass。

## 接线

- `ohos/entry/src/main/module.json5` 声明私有 `MihomoVpnAbility`，类型 `vpn`，
  源文件 `./ets/mihomo/vpn/MihomoVpnAbility.ets`。原生入口与抓包 VPN 保留。
- `ohos/entry/src/main/ets/mihomo/` 包含 core、data、vpn、冒烟页。
  `main_pages.json` 注册 `mihomo/pages/MihomoIndex`。
- `ohos/entry/libs/arm64-v8a/` 包含 release 内核 `libmihomo.so`（64,092,280 bytes）
  和重建后的 `libmihomo_napi.so`（28,400 bytes）。桥接模块注册名修正为 `mihomo_napi`；
  保持运行时 dlopen 内核，并显式依赖 `libc++_shared.so` 与 `libace_napi.z.so`。
- `rawfile/config.min.yaml` 与 `mihomo/core/config/config.min.yaml` 字节一致；
  secret 和 TUN fd 仍由运行时注入。
- entry 注册本地 N-API 类型包；`EntryAbility.onCreate/onNewWant` 调用调试入口，
  `BuildProfile.DEBUG=false` 时忽略调试命令。热启动 start/stop 分发由真实 ArkTS 主机用例覆盖。
- `tool/build_sdk_compat.ps1` 同步复制 `entry/libs`，避免隔离兼容包漏带内核。

## 门禁与结果

`tool/check_mihomo_entry.py` 验证源模块，也通过 `--hap` 验证实际包。
检查包括 Ability 的唯一性/类型/路径/私有声明、页面、YAML、编译后的 ArkTS、arm64 ELF、
内核九个 C ABI 导出、N-API 注册名、构造函数、dlopen/dlsym 与动态依赖。
CTest 的 `MIHOMO.entry` 还验证错误 ABI、缺符号、错误注册名、漏依赖和错误声明会失败。
`check_hap_contents.ps1` 与 `test/ohos_native_build_test.py` 将同一检查纳入正式交付链。

| 验证 | 结果 | 本机证据 |
| --- | --- | --- |
| 完整 `tool/ci_native.ps1` | 退出 0，70.49 秒 | `build/logs/mihomo-entry-ci.log` |
| CTest | 69/69，含新增 `MIHOMO.entry` | 同上及 `build/native-host/regression.xml` |
| ArkTS/Node 回归 | 218/218，失败 0 | 同上 |
| API 20 隔离兼容包 | 编译/打包通过，6 个 native 库，无高版本 API 警告 | `build/sdk-compat/artifacts/api20-20261216-200354.json` |
| API 26 Debug/Release HAP | 两个包均 `MIHOMO_HAP_OK`，各 11 项包检查通过 | 完整 CI 日志 |
| 设备脚本自检 | `DEVICE_SELFTEST_OK checks=48` | `build/logs/mihomo-device-script-selftest.log` |
| 第六项 `60-hap-package.ps1 -Run` | **pass**，实际构建并检查包内容 | `build/mihomo-entry-package/result-hap-package.json` |
| 功能审计 | blocking=0，unverified=11 保持原值 | 完整 CI 日志 |

构建使用 API 26 / SDK 26.0.0.105 Release；最低版本 60000020、target 260000026。
API 20 结果只证明当前 SDK 下的兼容编译与打包，不代表旧系统运行验收。

## 本次产物

| 配置 | 路径 | 大小 | SHA-256 |
| --- | --- | --- | --- |
| Debug | `build/native-delivery/Debug/entry-default-signed.hap` | 80,973,980 bytes | `641f560ce99e880e183444dd299a288592def1700413d8164ccc83d2d75b4366` |
| Release | `build/native-delivery/Release/entry-default-signed.hap` | 75,336,212 bytes | `55331d5d156f8d31bf74e2570271749b308201096175a372b9e019d1fc995833` |

六个 native 库的包内大小/哈希记录于 `build/artifact-hashes-debug.json` 和
`build/artifact-hashes-release.json`。Hvigor 会 strip 预编译库，所以包内字节数不同于输入 `.so`；
检查包内 ELF/导出/依赖，不要求与未 strip 文件字节一致。构建输出按仓库规则忽略。

## 设备边界

三接口、20 次启动停止、阶段耗时、TUN 转发、后台恢复这五项仍未在新包上执行。
旧设备包不含 Ability 的结论仍适用于当时的包。本轮消除了源码/打包集成缺口，
设备 dlopen、系统授权、TUN fd 和实际转发只能由另行授权的安装与实机验收判定。

复现本轮验证：

```powershell
python tool/check_mihomo_entry.py
powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/60-hap-package.ps1 -Run -EvidenceDir build/mihomo-entry-package
```
