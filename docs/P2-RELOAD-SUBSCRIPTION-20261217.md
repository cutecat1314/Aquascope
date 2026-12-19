# P2 订阅导入 / 整份 YAML 热加载与回滚（2026-12-17 08:05–08:15）

状态：代码与主机/构建门禁完成，实机未验证（`hdc list targets` = `[Empty]`）。
范围：任务书 P2 的“订阅导入/更新 + 整份 YAML 先校验备份再热加载、失败回滚”一段。

## 1. 交付

| 文件 | 内容 |
| --- | --- |
| `mihomo/app/ets/config/ConfigReload.ets` | `applyConfigText`：写候选文件 → `PUT /configs {path}` 热加载 → 成功后晋升主配置并保留 `config.previous.yaml`；`rollbackConfig` 用备份恢复并重载；`normalizeConfigText` 去 BOM/补换行 |
| `mihomo/app/ets/data/Subscription.ets` | `fetchSubscriptionText`（http GET，30s 读超时，非 200 直接报错）、`updateFromSubscription`（HTML/空体守卫 → 交给 ConfigReload）、`looksLikeClashYaml` |
| `mihomo/app/ets/data/ConfigFiles.ets` | `DeviceReloadIo`（fs 读写/删除/存在性）、`kernelHomeDir`（`<filesDir>/mihomo`）、`MAIN_CONFIG_FILE` |
| `mihomo/app/ets/data/MihomoApi.ets` | `reloadConfig(path)`：`PUT /configs {"path":…}`，内核 400 时不改运行配置 |
| `mihomo/app/ets/pages/MihomoIndex.ets` | “订阅导入 / 更新”区：url 输入、更新按钮、结果提示；成功后自动重读设置表单 |
| `test/ohos_mihomo_config_reload_test.cjs` | 8 用例：成功晋升/保留备份、拒绝时旧配置不动、抛错、持久化失败上报、BOM/换行、空体、回滚成功/缺备份 |
| `test/ohos_mihomo_subscription_test.cjs` | 4 用例：成功订阅晋升、内核拒绝保旧配置、网络/HTML/空体/抛错均不落盘、YAML 守卫 |

## 2. 关键语义（为什么这样排序）

1. 候选文件 `config.candidate.yaml` 先落盘，但**重启不会加载它**；
2. `PUT /configs {path}` 由内核先解析：`hub/route/configs.go:405 updateConfigs` 在 parse 失败时回 400 且不调用
   `ApplyConfig`，所以运行配置零变化；
3. 只有 204 成功才把候选晋升为 `config.min.yaml`，同时把旧主配置保存为 `config.previous.yaml`；
4. 晋升写盘失败不掩盖：返回 `ok=true, promoted=false` 并带错误，UI 明示“重启会回退到旧文件”；
5. 回滚 = 用 `config.previous.yaml` 覆盖主配置再 `PUT /configs` 主路径，失败则保留现场。

订阅守卫：空体、以 `<` 开头的 HTML（登录墙/错误页）在落盘前拒绝，避免把非 YAML 交给内核。

## 3. 门禁证据（2026-12-17 08:12–08:13）

- `node --test test/ohos_mihomo_config_reload_test.cjs test/ohos_mihomo_subscription_test.cjs` → 12/12。
- `powershell -File tool/ci_native.ps1` → `CI_EXIT=0`，68.49s：CTest 69/69、Node **269/269**、
  `COMPAT_OK api=20 … warnings=0`、Debug/Release HAP 均 `MIHOMO_HAP_OK`、audit `blocking: 0`。
- `python tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`（新文件已进 entry 镜像）。
- `ohos/build-native.ps1 -Configuration Debug` → `BUILD SUCCESSFUL 5s103ms` + `MIHOMO_HAP_OK`。

## 4. 限制

- 实机：订阅拉取、热加载 204、重启后保持新配置均未验证。
- 备份只保留一份（最后一次被内核接受的配置），没有多版本历史；回滚 UI 入口尚未接（服务函数已在）。
- 订阅更新目前是手动触发，没有定时更新/订阅流量统计；节点/策略组页面与延迟测试仍在 P2 未完成项里。
- `Content-Length`/类型守卫假设订阅正文是 UTF-8 YAML，二进制订阅（base64 ss:// 列表）不在本段范围。

## 5. 下一步

- 节点/策略组页面（`PUT /proxies/{group}` 已有 API）与【延迟】测试页；
- ArkWeb 长尾 YAML 编辑（本地页面，不经外网）；
- 设备恢复后回补 P1 70/80/85 与 P2 表单/订阅真机证据。
