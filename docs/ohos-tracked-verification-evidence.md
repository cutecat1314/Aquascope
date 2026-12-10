# 可跟踪的门禁与审计证据索引

本文件用于替代指向 `.codeartsdoer/` 的不可移植链接。`.codeartsdoer/` 已被 `.gitignore` 忽略；其中的完整规范、任务和报告仅是**生成它们的工作区本机证据，不随 Git 仓库分发**，也不是克隆后可访问的公开文档。

## 仓库内可复核入口

| 证据 | 仓库位置 | 能证明什么 |
| --- | --- | --- |
| 完整门禁脚本 | [`tool/ci_native.ps1`](../tool/ci_native.ps1) | 契约/存储检查、原生依赖守卫、CMake/CTest、ArkTS/Node、兼容样本、Debug/Release HAP 与包检查、功能审计的实际执行入口 |
| 构建与测试说明 | [测试入口](../test/README.md)、[README_OHOS](../README_OHOS.md) | 如何复现主机与 HAP 检查；`-HostOnly` 不构成完整包验收 |
| 宿主隧道链路 | [宿主隧道链路验证与构建门禁恢复](ohos-native-vpn-chain.md) | 真实 ArkTS 隧道代码到生产 C++ 后端的主机端字节一致性、h2c/h2 回归及各阶段历史结果 |
| 设备验证 | [设备验证](ohos-device-verification.md)、[设备测试](ohos-device-test.md)、[2026-12-08 设备冒烟](ohos-device-smoke-20261208.md) | 已记录的设备操作、限制与未验证项；主机链路或 HAP 构建不能替代系统 VPN、CA 信任和实际 UI 操作 |
| 功能审计实现 | [`tool/audit_coverage.py`](../tool/audit_coverage.py) | 当前 blocking、contract mismatch、integration error、stable/runtime error 与 unverified 的判定来源 |
| 契约基线 | [`contracts/`](../contracts/) | 原生方法、功能、操作、MCP 工具和冻结存储兼容数据；不得通过改基线消除红灯 |
| 发布资产流程 | [未签名包发布](github-unsigned-release.md) | `dist/unsigned/`、tag、校验和与 GitHub Release 的关系 |

## 本机历史报告的定位

下列名称只用于在原始工作区检索；它们不是仓库内链接，其他检出者通常没有对应文件：

- `.codeartsdoer/specs/ohos_native_backend/reports/P6-integration.md`
- `.codeartsdoer/specs/ohos_native_backend/reports/P6-audit.json`
- `.codeartsdoer/specs/ohos_native_backend/reports/P7.md`
- `.codeartsdoer/specs/ohos_native_backend/tasks.md`
- `.codeartsdoer/specs/ohos_native_backend/requirements-trace.md`

旧报告中的测试计数、包哈希和结论只代表对应日期与代码状态，本索引不追溯修改它们，也不将其视为当前版本的验收结果。最新结论应重新运行完整门禁并保存本次日志、审计 JSON 与包校验和；设备结论必须与主机和构建结论分开。

若需要让某份历史报告随仓库分发，应经维护者确认后将**必要且可公开的结论**摘录到 `docs/`，并移除令牌、私钥、本机绝对路径和其他敏感信息，而不是直接强制添加整个本机目录。
