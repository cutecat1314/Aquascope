# 观澜（Aquascope）鸿蒙原生工程

当前鸿蒙应用使用 **ArkTS/ArkUI + C/C++**。版本策略为：**API 26 / 26.0.0.105 Release 是编译、目标与验收基线；API 20–25（HarmonyOS 6.0 起）是向下兼容范围，最低 `minAPIVersion=60000020`；API 27 及以上属于向上适配范围，需使用相应 SDK 和设备单独验证，不预称已适配。** 发布门禁额外构建 API 20 兼容 HAP。其他平台旧源码已从工作区移除；鸿蒙构建、测试和契约生成均不依赖这些源码或其工具链。

应用名称：中文为“观澜”，英文为 “Aquascope”。桌面入口、首页和关于页统一使用 AppScope 的 `app_name` 资源；中文资源在 `zh_CN`，英文资源在 `base`/`en_US`。

界面布局、原项目对照和验证边界见 [原生 UI 检查与优化](docs/ohos-native-ui-review.md)。

目录说明见 [代码结构](docs/project-structure.md)，测试命令见 [测试入口](test/README.md)，阶段记录见 [文档索引](docs/README.md)。

## 代码入口

| 位置 | 用途 |
| --- | --- |
| ohos/entry/src/main/ets/entryability/EntryAbility.ets | UIAbility 生命周期、系统服务 |
| ohos/entry/src/main/ets/platform/OhosDocuments.ets | 系统文档选择、保存、流式文件导入导出与临时副本清理 |
| ohos/entry/src/main/ets/nativeui | 原生页面、详情、编辑器及工具箱 |
| ohos/entry/src/main/ets/backend | 原生服务、运行时、存储、N-API 适配 |
| ohos/entry/src/main/cpp/napi_init.cpp | ArkTS 到 C++ AppServices 的边界 |
| native-backend/src | 代理、协议、规则、存储、工具、MCP 的 C++ 实现 |
| native-backend/tests | 主机真实 socket、协议与数据测试 |
| contracts | 原生接口契约与固定兼容数据基线 |

应用代码只使用原生语言。Python/PowerShell/Node 负责开发工具和测试：Node 调用 SDK 自带 TypeScript 编译器执行真实 ArkTS 模块的 SDK 替代测试，不模拟旧 UI 引擎。

## 构建

需要 DevEco Studio 的 HarmonyOS SDK、JBR、Hvigor 与自带 Node；主机测试需要 CMake/Ninja、C++17 编译器、Python。当前 Windows 环境使用 MSYS2 ucrt64 工具链。

```powershell
$env:DEVECO_SDK_HOME = 'D:\DevEco Studio\sdk'
# 仅首次检出时执行，不覆盖已有的本机签名配置。
Copy-Item ohos/build-profile.example.json5 ohos/build-profile.json5
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Debug
pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Release
```

产物保存到 `build/native-delivery/Debug` 与 `Release`，构建后自动验证包内必需库、禁止旧运行时资产、ELF 依赖。脚本不安装应用、不操作设备或 VPN。

示例配置不含签名材料，默认生成未签名 HAP。实机安装需要在 DevEco Studio 配置自己的本机签名；`ohos/build-profile.json5`、`.sign/` 和 SDK 本机路径不提交到 Git。OpenSSL 首次构建还需要 MSYS2 的 Perl、Make、dash（脚本默认位于 `C:/msys64/usr/bin`）；主机测试通过 CMake 查找主机 OpenSSL 开发库。

## 检查与验收

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

该命令依次执行：原生契约和存储清单新鲜度、依赖守卫、CMake/CTest、ArkTS 界面与编辑器契约、固定兼容样本往返、原生入口、Debug/Release 构建与包测试，最后执行功能完整性审计。任何失败均返回非零；组件通过、构建通过和整体验收分开记录。

只检查主机代码可传 `-HostOnly`，不会产生完整包验收结论。单独运行 C++ 测试：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/build_ohos_native.ps1 -Mode Host
```

更新契约：

```powershell
python tool/contract_extract.py
python tool/storage_inventory.py
```

生成器只读取当前 C++/ArkTS 和固定兼容数据。新增接口必须同步原生服务、页面消费者及测试。不能以更改计数、覆盖样本或移除功能关闭缺口。

契约里的源码哈希按规范化 LF 计算：CRLF（Windows 检出）与 LF（Linux/macOS 检出）得到相同哈希，因此跨平台生成的提交不会让对方平台的 `--check` 变红；只有真实内容变化才改变哈希。

## MCP 客户端语义（R8/R9）

接入 MCP 的客户端按以下三条语义调用规则工具，完整字段与错误码见 [SKILL.md](SKILL.md)，设备侧状态见[设备验收矩阵](docs/ohos-device-acceptance-matrix.md)：

- `expected_revision`：32 个规则查询/写入工具接受该可选参数，成功结果返回全局配置文档 `revision`（`.native-state.json` 的版本，不是按类别独立的规则版本；代理/HTTPS 等其他配置提交也会推进它）。不匹配时在写入前失败并返回可重试的 `rules_changed`，HTTP 传输把它放在 `structuredContent.current_revision`；客户端应重新 `list_rules`、核对数组下标后带新 revision 重试。省略参数保持旧客户端行为。该机制是跨调用的乐观保护，不提供稳定规则 id，也不解决跨进程/多实例并发写。
- `target_index`：六个 `update_block` / `update_breakpoint` / `update_map_local` / `update_rewrite` / `update_redirect` / `update_script` 接受该可选参数，含义是本次更新完成后的最终零基数组位置。`invalid_index` 表示格式合法但负数/越界，`invalid_argument` 表示类型或整数格式错误；`target_index == index` 为 no-op，越界在字段合并前拒绝。每次请求最多一次字段更新加一次移动，成功移动返回 `index` 与 `from_index`。
- `platform_state_unconfirmed`：平台操作 30 秒内未收到回执时返回该状态，操作可能仍在后台完成。此时不得盲目重试：先 `get_proxy_status` 比对真实录制/VPN 状态，再下发目标状态。迟到回执仍被接受，挂起期间第二条命令返回 `platform_operation_busy`。

旧偏好数据的键前缀和 StringList 编码继续兼容，避免升级丢失设置；这不引入旧引擎或其插件。P0 core ABI 已显式退役，实际调用走 N-API；不要重新建立第二个 core runtime。

## Surge 兼容层（R12）

规则页新增 `surge` 与 `plugin` 两个类别，对应 `SupportRoot/request_surge.json` 与 `SupportRoot/request_plugin.json`（稳定 id 前缀 `srg`/`plg`），并以 6 个 MCP 工具（`create/update/remove_surge_rule`、`create/update/remove_plugin`）对外提供。支持的是 **Surge 语法子集**：9 种规则类型、`RULE-SET` 命名集合，以及模块的 `[Rule]`、`[URL Rewrite]`、`[Map Local]`、`[Header Rewrite]`、`[Script]` 章节与 `$done`/`$persistentStore`/`$httpClient` 脚本 API。`PROXY` 只放行不选节点；`[MITM]` 主机名会把对应目标加入 TLS 解密范围（用户黑名单与 `enableSsl` 总开关优先，名单为派生状态、不写回配置）；`requires-body=true` 在"声明了正文但正文缺失"时跳过脚本；其余章节忽略。一条格式错误即整份文档校验失败。完整语义、上限、安全边界与验证记录见 [Surge 规则与插件模块兼容层](docs/ohos-surge-compat.md)。

## 当前边界

生产实现与主机测试共用源集。此前四项原生接线与 P6 完整报告仅保留在原始工作区的 `.codeartsdoer/specs/ohos_native_backend/reports/P6-integration.md`，该目录被 Git 忽略、不随仓库分发；可复核的仓库内入口和证据边界见[门禁与审计证据索引](docs/ohos-tracked-verification-evidence.md)。后续页面和文件链路验证见文档索引。测试数量会随实现更新，当前结果以最新完整门禁日志及功能审计为准；P7 设备矩阵单独记录，不以编译结果代替。
