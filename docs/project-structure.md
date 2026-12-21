# 代码结构与修改入口

## 应用调用链

`EntryAbility` → `pages/Index` → `NativeWorkspace` 五栏。活动流量路径：仪表/策略/请求/配置页（`ohos/entry/src/main/ets/mihomo`）→ mihomo ArkTS 控制器/`MihomoVpnAbility` → N-API mihomo 内核与独立 MITM 代理；VPN 扩展负责 TUN 与连接快照。保留的工具/表单子集仍经 `NativeUiStore` → `NativeCore` → `libaquascope_core.so` → `NativeBackend`/`AppServices`；这不是当前 VPN 抓包数据面。旧 C++ 源集尚在 HAP，不能称单库已裁剪完成。

| 目录或文件 | 职责 |
| --- | --- |
| `ohos/entry/src/main/ets/entryability/EntryAbility.ets` | 生命周期、系统服务绑定与 VPN 操作串行化；文件方法保留为委托入口 |
| `ohos/entry/src/main/ets/platform/OhosDocuments.ets` | 系统文件选择/保存、私有暂存、二进制流复制、文件导入导出与清理 |
| `ohos/entry/src/main/ets/platform` | 鸿蒙系统服务、后台任务、UI 平台端口 |
| `ohos/entry/src/main/ets/nativeui` | 五栏外壳、原生工具与设置页、UI 状态、旧工具子集的表单和导航 |
| `ohos/entry/src/main/ets/mihomo`（镜像 `mihomo/app/ets`） | 当前数据面：`pages` 仪表/策略/请求/配置与历史收藏、`vpn/MihomoVpnAbility`、`core`、`data`、`script`、`config`；两棵树由 `check_mihomo_entry.py` 双向校验 |
| `NativeFormSchemas.ets` / `NativeFormLabels.ets` | 统一的表单字段定义及本地化标签 |
| `NativeFormCodec.ets` / `NativeDocumentForm.ets` | 表单读写、校验、未知字段保留与控件呈现 |
| `ohos/entry/src/main/ets/backend` | 旧工具子集所需 N-API 包装（`NativeCore`）与运行时状态（`CoreRuntime`）；零引用服务/存储适配层已于 2026-12-19 删除 |
| `ohos/entry/src/main/cpp` | 旧原生模块与 mihomo/MITM N-API 边界及原生模块构建 |
| `native-backend/src/runtime` | 仍编入的旧原生工具/编辑器与平台分派；不是 mihomo VPN 数据面 |
| `native-backend/src/interceptors` | 旧流量拦截器链（源集仍在包内，当前 mihomo VPN 不经此链） |
| `native-backend/src/capture` / `query` / `export` | 旧抓包正文、索引与导出源集；不同于 mihomo 历史/收藏快照 |
| `native-backend/src/http1` / `http2` / `streams` / `net` / `tls` | 旧协议、网络与 TLS 源集，A3 裁剪依赖尚待盘点 |
| `native-backend/src/storage` / `codec` / `tools` / `mcp` | 持久化/工具与旧 MCP 生产源码（App 内旧 MCP 启动已下线，不等于源集已移除） |
| `native-backend/production_sources.cmake` | HAP 与主机集成测试共享的生产源集 |
| `contracts` | 当前接口契约与冻结的存储兼容基线 |
| `tool` / `test` / `native-backend/tests` | 开发工具、SDK/包验证与 C++ 测试 |

## 常见改动

- 页面布局：从 `NativeWorkspace.ets` 查五栏或覆盖层路由；`mihomo/pages` 是业务页，`NativeUiStore` 管旧工具/外壳状态。共享文件操作仍通过 `NativeUiPorts` 与 `OhosDocuments`。
- 配置表单：先修改 `NativeFormSchemas` 与标签，再核对 codec 和后端 serializer/manager，避免仅修改显示默认值。
- 请求行为：旧 `native-backend` 工具/抓包源集仍须保留拦截器优先级、注册顺序及通配符语义；当前 mihomo VPN 行为改动须同时核对其配置/序列化与 VPN 扩展接线。
- 原生接线：更新共享生产源集及 N-API/ArkTS 消费者，用生产集成测试验证。
- 存储兼容：核对冻结基线，保留旧文件、偏好编码和路径语义，运行契约检查。

## 目录边界

`build`、Hvigor/DevEco 缓存和本地签名材料不参与本轮源码整理。`third_party/brotli`、`zstd`、`quickjs-c-bridge` 是所需原生依赖。旧产品 README 位于 `docs/archive`；其跨平台说明不作为当前工程的构建入口。
