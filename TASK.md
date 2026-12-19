# 交接任务：mihomo 鸿蒙客户端项目（开发工作区：Aquascope）

## 重要：开发目录

所有代码和交付物必须写在当前工程目录：

`C:\Users\Administrator\Desktop\Aquascope\`

该目录已有 `ohos/`、`native-backend/`、`build/` 等工程结构。不要在旧的 mihomo-hmos-handoff 目录里开发。

本目录内交接文档：

1. `mihomo鸿蒙项目开发任务书.md` — 分阶段任务、交付物与验收标准
2. `mihomo鸿蒙移植完整方案.md` — 架构、代码骨架、接口速查与依赖基线

## 要求

- 严格按任务书 P0 → P5 顺序推进，先完成 P0 最小可用代理链路并通过验收，再进入后续阶段。
- 不重写 Go 内核；保留 mihomo，以 c-shared 编 `.so`，通过 NAPI/FFI 与 ArkTS 对接。
- 不删除 gVisor；不在 ArkTS 中使用 eval/动态 import；不假设 mihomo 有原生 Surge 式脚本段。
- 目标平台：HarmonyOS NEXT / OpenHarmony arm64；内核基线 mihomo v1.19.x。
- 所有 REST/WS 接口以完整方案第 6 篇和官方文档为准，实现前复核。
- 共用底座：`external-controller + secret`、MITM 向导、`connections` 数据源，不要重复造轮子。
- 每阶段交付：可运行代码、构建/测试脚本、真机验收记录、接口偏差说明、已知问题清单。

## 首个交付（写在 Aquascope 目录内）

请先完成并回报：

1. 可复现的 arm64 `.so` 构建脚本；
2. ArkTS → NAPI/FFI → mihomo → gVisor/TUN 最小代理链路；
3. `/version`、`/configs`、`/proxies` 三个只读接口真机调用记录；
4. 冷启动/热启动/恢复耗时与包体积基线；
5. 后台回收后配置恢复验证结果；
6. 目标内核版本与文档第 6 篇接口的偏差列表。

完成后按任务书第八节的回报格式逐阶段回复，回报中的路径均写 Aquascope 下的实际路径。
