# P2 secret 安全存储 / 规则列表 / 延迟排序（2026-12-17）

## secret 安全存储

- `core/MihomoController.ets`：密钥改用 `@ohos.security.cryptoFramework` 的 `createRandom().generateRandomSync(32)`
  （`@since 10`，在 API 20 门禁内）取字节，`mapSecretBytes` 映射到 62 字符 URL-safe 字母表（`%62`）；
  运行期失败才回退 `Math.random`。`loadControllerSecret` 的偏好键与编码不变，旧密钥继续可用。
- 界面不再回显密钥：删除 `@State secretText` 与显示行，改为 “stored in app preferences (not displayed)”。
- 调试入口（`DevMihomoEntry`）继续在 Debug 构建的 hilog 打印 `mihomo-dev secret=`，Release 忽略该入口；
  设备脚本从该 marker 取密钥，runbook 项 2 已同步说明。
- 测试 `test/ohos_mihomo_secret_test.cjs` 2/2（字节序映射、32 位字母表）；`test/support/ohos_runtime.cjs`
  增加 cryptoFramework stub，既有 entry/MCP 测试不受新依赖影响。

## 规则列表与临时禁用

- `data/RuleListModel.ets`（新增）：`buildRuleRows(rules, limit)`（截前 50 条、`extra.disabled` 缺省 false）、
  `setRuleDisabled`、`ruleDisableBody(index, disabled)` → `'{"12":true}'`。
- `MihomoApi`：`getRules()`（`GET /rules`）与 `patchRulesDisabled(body)`（`PATCH /rules/disable`，内核
  `hub/route/rules.go:76`，map{index:bool} → 204）；`patchConfigs` 抽出通用 `patchJson(path, body)`，
  仍走 TCPSocket 手写 PATCH（API 20 无 `http.RequestMethod.PATCH`）。
- 页面新增“规则列表与临时禁用”区：读取规则、每行 Toggle 即时 `PATCH /rules/disable`，当前条目状态本地回写。
- 测试 `test/ohos_mihomo_rules_test.cjs` 4/4。

## 延迟排序

- `ProxyGroupModel.sortByDelay`：按 `NNms` 升序，未测/超时行排最后、原序稳定；页面“按延迟排序”按钮。
- 代理组测试扩到 5/5。

## 验证

- `check_mihomo_entry.py` → MIHOMO_ENTRY_OK；`typecheck_arkts.ps1` → TYPECHECK_OK。
- Debug HAP `BUILD SUCCESSFUL 5s418ms`。
- 全量 CI 退出 0：`CI_TOTAL 68.75s`；Node **280/280**；`COMPAT_OK api=20 warnings=0`；Debug+Release HAP OK；
  audit `blocking: 0`（unverified 11）。

## DNS 页面与 ArkWeb 本地面板（P2 尾项，已完成代码）

- `config/YamlDns.ets`：块式/行内 nameserver 解析；`setNameservers` 只改 `dns.nameserver` 行、保留其余字节，缺 dns 块时追加，非法条目拒绝；`test/ohos_mihomo_dns_test.cjs` 5/5。内核 `configSchema` 不含 dns，页面走“整份校验热加载 + 失败回滚”。
- `data/PanelBridge.ets`：ArkWeb 页面与控制器之间的白名单桥（`GET /configs,/rules,/proxies`、`PATCH /configs,/rules/disable`；请求体上限 64 KB；同步返回 id、异步经 `window.__mihomoResolve` 回传）；`test/ohos_mihomo_panel_bridge_test.cjs` 5/5。
- `pages/MihomoPanel.ets` + `rawfile/mihomo_panel/{index.html,panel.css,panel.js}`：应用内静态面板，不加载远程 external-ui ZIP，不直接 `fetch`（secret 不落到 Web 侧）；`test/ohos_mihomo_panel_assets_test.cjs` 3/3。
- 路由加入 `main_pages.json`（`mihomo/pages/MihomoPanel`），主页增加“高级面板”入口。

> 2026-12-18 19:50 按用户指令「删除高级面板」：`PanelBridge.ets`、`MihomoPanel.ets`、`rawfile/mihomo_panel/*`、该路由与主页入口、相关测试均已删除（见 `mihomo/docs/TASK-BOOK-STATUS.md` 19:50 节）。以上为当时的交付记录。

## 验证（尾批）

- `check_mihomo_entry.py` → MIHOMO_ENTRY_OK；`typecheck_arkts.ps1` → TYPECHECK_OK（19 files）；Debug HAP `BUILD SUCCESSFUL 5s248ms`。
- 全量 CI 退出 0，`CI_TOTAL 70.02s`：Node **293/293**、CTest **69/69**、`COMPAT_OK api=20 warnings=0`、Debug+Release HAP OK、audit `blocking entries: 0`、unverified 11。
- HAP：Debug 81,401,123 B `A60BE0D8…`，Release 75,623,499 B `B220F456…`；包内 `resources/rawfile/mihomo_panel/` 三个资产已确认。

## 边界

- 设备 `hdc list targets` 仍 `[Empty]`：密钥轮换日志、规则禁用、延迟排序/测速、DNS 热加载、面板 WebView 交互均未真机验证，P2 实机验收后置。
- 设备恢复后 P2 实机清单：DNS 保存 → 内核 reload 成功且生效；面板 GET/PATCH 经 bridge 返回 2xx；错误 nameserver 被拒且旧配置保留。
