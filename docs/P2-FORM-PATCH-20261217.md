# P2 表单渲染器与 PATCH /configs 字段映射（2026-12-17）

状态：代码与主机/构建门禁完成，实机未验证（`hdc list targets` = `[Empty]`）。
范围：任务书 P2 的“字段 Schema 自动生成表单 + 单字段 PATCH /configs”两段；整份 YAML 重载回滚与订阅批次在本批只
预留入口，不实现。

## 1. 交付

| 文件 | 内容 |
| --- | --- |
| `mihomo/app/ets/config/ConfigSchema.ets` | 九字段 schema：mode/mixed-port/allow-lan/ipv6/log-level/tun.enable/tun.stack/tun.mtu/dns.nameserver，含类型、中文名、默认值、范围、正则、是否可 PATCH |
| `mihomo/app/ets/config/ConfigPatch.ets` | `parseKernelConfigText`（GET /configs 文本→值）、`buildConfigPatch`（校验+增量 JSON，dotted key 嵌套一层）、`buildPatchRequest`（手写 PATCH 请求字节）、`parseHttpStatus` |
| `mihomo/app/ets/config/ConfigFormModel.ets` | 表单状态：取值、逐字段校验、脏标记、`patchBody()`、`reload()` |
| `mihomo/app/ets/data/MihomoApi.ets` | `getConfigsJson()`、`patchConfigs()`（TCPSocket 回环请求，200/204 成功） |
| `mihomo/app/ets/pages/MihomoIndex.ets` | 同页新增“常用设置”区：表单渲染、保存、重载、错误提示 |
| `mihomo/tools/arkts_stubs.d.ts` | `@ohos.net.socket`、`@ohos.base.BusinessError`、`setTimeout/clearTimeout` 声明 |
| `test/ohos_mihomo_config_form_test.cjs` | 11 用例：增量映射、类型/范围/正则/未知 key、apply=false 拒绝、请求字节、状态码解析、重载重读 |
| `test/support/ohos_runtime.cjs` | 测试运行时的 socket/BusinessError stub，避免 “Unexpected SDK dependency” |

`ohos/entry/src/main/ets/mihomo/**` 为逐字节镜像（`tool/check_mihomo_entry.py` 强校验），页面同名副本
`pages/MihomoIndex.ets` 也在镜像集合内。

## 2. 端点与语义

- `GET /configs`：读取运行配置（`MihomoApi.getConfigsJson`）。
- `PATCH /configs`：只提交脏字段，内核 `hub/route/configs.go:334` configSchema 映射，成功 204。
- `dns.nameserver` 不在 PATCH 集合：表单只读，提示“需整份配置重载”；`apply=false` 的字段由
  `ConfigFormModel.setValue` 统一拒绝。
- 失败：400/超时/连接失败时不清空表单、不覆盖旧值，错误直接显示。

## 3. 传输决策（为什么不是 http.RequestMethod.PATCH）

- ArkTS `http.RequestMethod.PATCH` @since 26，`HttpRequestOptions.customMethod` @since 23；
- `tool/build_sdk_compat.ps1:176-183` 对 compatibleSdkVersion 6.0.0(20) 的整棵 `ohos/entry/src` 做零容忍校验，
  任何高级 API 标记即失败（实测曾报 `The 'PATCH' API is supported since SDK version 26.0.0.`）；
- 因此 PATCH 由 TCPSocket（API 7+）直写回环 HTTP/1.1 请求：`ConfigPatch.buildPatchRequest` 负责字节，
  主机测试逐字节断言；`parseHttpStatus` 只认 `HTTP/1.x` 前缀，其余返回 0；
- Content-Length 取 `body.length`：进入 body 的字段都是 ASCII（枚举/数字/DNS 字符集），已在注释中约束；
- GET 与后续整份重载仍走 `@ohos.net.http`，不受影响。

## 4. 门禁证据（2026-12-17 08:00–08:02）

- `powershell -File mihomo/tools/typecheck_arkts.ps1` → `TYPECHECK_OK`（core/、data/、vpn/ 12 文件）。
- `node --test test/ohos_mihomo_config_form_test.cjs` → 11/11。
- `powershell -File tool/ci_native.ps1` → `CI_EXIT=0`，68.33s：CTest 69/69、Node 257/257、
  `COMPAT_OK api=20 minAPIVersion=60000020 target=260000026 warnings=0`、Debug/Release HAP 均
  `MIHOMO_HAP_OK`、audit `blocking: 0` / `unverified: 11`。
- `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`。

## 5. 限制与下一步

- 实机：表单渲染、PATCH 204、保存后 `GET /configs` 回读都未验证；设备恢复后先跑 P1 的 70/80/85，再补表单证据。
- 整份重载与订阅导入已在同日的下一批完成，见 [P2-RELOAD-SUBSCRIPTION-20261217.md](P2-RELOAD-SUBSCRIPTION-20261217.md)。
- 节点/策略组页面、延迟测试、ArkWeb 长尾编辑仍属 P2 未完成项。
