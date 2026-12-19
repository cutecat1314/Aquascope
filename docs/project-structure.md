# 代码结构与修改入口

## 应用调用链

`EntryAbility` → `Index` → `NativeUiStore` → `NativeCore` → N-API → `NativeBackend` / `AppServices`。

| 目录或文件 | 职责 |
| --- | --- |
| `ohos/entry/src/main/ets/entryability/EntryAbility.ets` | 生命周期、系统服务绑定与 VPN 操作串行化；文件方法保留为委托入口 |
| `ohos/entry/src/main/ets/platform/OhosDocuments.ets` | 系统文件选择/保存、私有暂存、二进制流复制、文件导入导出与清理 |
| `ohos/entry/src/main/ets/platform` | 鸿蒙系统服务、后台任务、UI 平台端口 |
| `ohos/entry/src/main/ets/nativeui` | 原生页面、数据模型/校验、表单、代码编辑器和导航 |
| `NativeFormSchemas.ets` / `NativeFormLabels.ets` | 统一的表单字段定义及本地化标签 |
| `NativeFormCodec.ets` / `NativeDocumentForm.ets` | 表单读写、校验、未知字段保留与控件呈现 |
| `ohos/entry/src/main/ets/backend` | 原生 N-API 包装（`NativeCore`）与运行时状态（`CoreRuntime`）；旧的服务/存储适配层因零引用已于 2026-12-19 删除 |
| `ohos/entry/src/main/ets/vpn` | VPN 扩展、隧道、会话与状态同步 |
| `ohos/entry/src/main/cpp` | N-API 边界和原生模块构建 |
| `native-backend/src/runtime` | 生产服务接线、协议入口、编辑器和平台分派 |
| `native-backend/src/interceptors` | 流量规则与拦截器链 |
| `native-backend/src/capture` / `query` / `export` | 正文存储、索引、历史、收藏与导出 |
| `native-backend/src/http1` / `http2` / `streams` / `net` / `tls` | 协议、网络与 TLS |
| `native-backend/src/storage` / `codec` / `tools` / `mcp` | 持久化、编码工具、功能与 MCP |
| `native-backend/production_sources.cmake` | HAP 与主机集成测试共享的生产源集 |
| `contracts` | 当前接口契约与冻结的存储兼容基线 |
| `tool` / `test` / `native-backend/tests` | 开发工具、SDK/包验证与 C++ 测试 |

## 常见改动

- 页面布局：从 `NativeWorkspace.ets` 查页面路由，再修改对应页面；共享的文件操作统一通过 `NativeUiPorts` 和 `OhosDocuments`。
- 配置表单：先修改 `NativeFormSchemas` 与标签，再核对 codec 和后端 serializer/manager，避免仅修改显示默认值。
- 请求行为：增加或调整拦截器，保留优先级、注册顺序及通配符语义。
- 原生接线：更新共享生产源集及 N-API/ArkTS 消费者，用生产集成测试验证。
- 存储兼容：核对冻结基线，保留旧文件、偏好编码和路径语义，运行契约检查。

## 目录边界

`build`、Hvigor/DevEco 缓存和本地签名材料不参与本轮源码整理。`third_party/brotli`、`zstd`、`quickjs-c-bridge` 是所需原生依赖。旧产品 README 位于 `docs/archive`；其跨平台说明不作为当前工程的构建入口。
