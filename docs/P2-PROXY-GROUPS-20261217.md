# P2 代理组与节点选择（2026-12-17）

## 做了什么

- `mihomo/app/ets/data/ProxyGroupModel.ets`（新增）：把控制器 `GET /proxies` 的整张代理表映射为策略组行——
  只保留带 `all` 成员表的组、排除 `GLOBAL`（内核每次 reload 会重建它，选它不构成持久选择）、按名排序；
  纯函数 `buildProxyGroups / applySelection / setRowDelay / delayTarget`，不引入 SDK，便于宿主测试。
- `MihomoApi.ets`：新增 `getProxyDelay(name, testUrl, timeoutMs)` → `GET /proxies/{name}/delay?timeout=&url=`。
  内核实现 `hub/route/proxies.go:106 getProxyDelay`：成功 200 `{"delay":N}`；超时 504。
- 页面 `pages/MihomoIndex.ets` 新增“代理组与节点选择”区：读取代理组、按组展示成员按钮（当前成员高亮）、
  点击成员 `PUT /proxies/{group}` 切换、`测速` 对当前成员测延迟（超时显示“超时”）。所有写操作仍走控制器 + secret。
- 测试 `test/ohos_mihomo_proxy_group_test.cjs`：组过滤/GLOBAL 排除/排序、非组不入选、切换清旧延迟、未知组空操作、测速目标回退，4/4。

## 证据

- `node --test test/ohos_mihomo_proxy_group_test.cjs` → 4/4 通过。
- `tool/check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`（canonical 与 entry 副本逐字节一致）。
- `mihomo/tools/typecheck_arkts.ps1` → `TYPECHECK_OK`。
- Debug HAP：`BUILD SUCCESSFUL in 5 s 632 ms`。
- 全量 `tool/ci_native.ps1`：退出 0，`CI_TOTAL 68.62s`；CTest 69/69；Node 273/273；
  `COMPAT_OK api=20 warnings=0 native=6`；Debug+Release HAP `MIHOMO_HAP_OK`；audit `blocking: 0`。

## 未做 / 边界

- 未做节点排序/分组搜索/延迟排序，未做多组联动；成员按钮直接平铺。
- 延迟测试只测组当前成员，不测整组全部节点（内核支持逐节点 delay，后续可扩）。
- 设备 `hdc list targets` 仍为 `[Empty]`，上述均未上真机；实机验证按用户要求后置。
