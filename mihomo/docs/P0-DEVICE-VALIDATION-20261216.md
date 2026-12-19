# P0 实机验证记录（2026-12-16）

阶段：P0；结论：**六项实机验收通过，进入 P1 首批实现**。用户已授权实机/VPN 验证。
设备：SGT-AL10 / API 26；应用：`com.aquascope.app`。在保留应用数据的情况下覆盖安装 Debug HAP。
原始证据目录：`build/device-test/mihomo-20261216/`。
解锁后续跑证据：`build/device-test/mihomo-20261216-resumed/`。

## 解锁后续跑

- **完整 20/20 轮启停通过**，每轮均有新的 ready/destroy 标记，且监听端口、VPN 网卡释放；
  `resumed/start-stop.json`，完成时间 2026-12-16T21:01:49+08:00。没有拼接前一次的 10 轮计数。
- 三接口复验通过：version/configs/proxies 均为 200，匿名为 401；
  `/configs` 明确为 `tun.enable=true`、`tun.stack=gVisor`；`resumed/tri-interface.json`。
- 五阶段记录再次通过，总计 35 ms（init 0 / secret 1 / render 0 / start 10 / verify 23）。
- 转发门禁加强为：基线以外的新 Tun TCP、UDP 均有上传/下载字节，fake-ip DNS 域名映射与规则/链存在。
  设备脚本自检 **54 项通过**；旧连接、HTTP ingress、单向 UDP 不能代替验收。
- 21:26:30 转发观察通过：基线 20 条，新观察 13 条 Tun 连接，其中 **7 条 TCP、2 条 UDP** 有双向字节，
  2 条 fake-IP DNS 域名映射，9 条规则/链记录。用户在手机浏览器打开测试网页，原始连接和协议事实均已留档。
- 21:29:27 回收恢复通过：PID 59539 → 空 → 21621；TUN 被释放；配置哈希前后相同，阶段文件保留；
  显式启动 VPN 成功，控制器凭据未变。随后再次复验三接口、匿名 401、active gVisor TUN 和阶段记录通过。
  `kernelAutoRestart=false`：该结论是 P0 的显式恢复；P1 自动恢复尚未实现。
- HAP 打包检查沿用本次同一源码/内核包在 20:52:19 的实际构建 pass；没有将历史 blocked 改写。
- 上述时间为主机记录的 **UTC+08:00**；最初锁屏失败记录和后续通过记录分别保留。

以下表格保留第一次运行的判决；最终判决以上述续跑结果为准。

## 本轮修复

1. 原 stock Go linux/arm64 内核在设备 `dlopen` 时因 initial-exec TLS 失败。
   改为官方 OpenHarmony Go 1.24.5，固定 revision
   `302a5306b6fad2f47196360b82561d1db1f954cf`，目标 `GOOS=openharmony`。
   ELF/HAP 门禁禁止 `R_AARCH64_TLS_TPREL64`，要求 `R_AARCH64_TLSDESC`。
2. `SetHomeDir` 不会同步设置配置文件路径，首启尝试在错误目录创建 config.yaml。
   桥接层显式设置 `<module filesDir>/mihomo/config.yaml`；模板单独持久化，保留占位符。
3. 上游 `executor.ApplyConfig` 不启动 REST，`Shutdown` 不关闭所有监听。
   使用 `hub.ApplyConfig`，停止时应用关闭监听的空闲配置；主机真实 C ABI 三轮启停验证端口释放。
4. 上游吞掉 TUN 启动错误，曾出现 REST 成功但 `/configs.tun.enable=false`。
   桥接层检查实际 TUN 状态，失败时返回原始错误并回滚；增加真实 C ABI 失败回滚用例。
5. 设备 VPN fd 的 `Fstat` 返回 permission denied。保留 gVisor，以仅用于 OHOS 的
   hash 校验构建 overlay 对 `IsSocketFD` 加入 `SO_TYPE` / `ENOTSOCK` 备用判断。
   不修改 Go module cache；上游源文件哈希与版本由生成脚本固定。
6. Ability 销毁先同步停止 Go，并在返回前提交 TUN destroy IPC；失败启动也销毁 TUN。
   VPN 排除本应用，避免内核出站流量回到自身 TUN。

涉及源码：`core/mihomo-bridge/main.go`、`core/build_so.ps1`、
`tools/prepare_go_ohos.ps1`、`tools/prepare_ohos_overlay.py`、
`app/ets/core/MihomoController.ets`、`app/ets/vpn/MihomoVpnAbility.ets`，以及 entry 对应副本。

## 六项验收的实际边界

> 2026-12-17 20:24 更新：下表中“连续启停 20 次 / TUN 转发 / 回收恢复”的阻塞已在设备解锁后消除，全量复验 10/10 pass；最新数字与证据见 `TASK-BOOK-STATUS.md` 的“复验（2026-12-17 20:19–20:24）全量通过”章节。本表保留 2026-12-16 当次记录不改写。

| 项目 | 结果 | 证据与限制 |
| --- | --- | --- |
| 三个只读接口 | 接口检查 pass | `/version`、`/configs`、`/proxies` 为 200，匿名请求 401；该次 body-configs 是发现 TUN 未启动时的记录，不能用它证明转发 |
| 连续启停 20 次 | 未完成 | 前 10 轮 ready/stop/端口与网卡释放均通过；第 11 轮启动成功，但停止命令遇到锁屏错误 10106102。原始 result-start-stop.json 保留当时 fail，不改写为 pass |
| 五阶段耗时 | pass | 修复后 gVisor 首启控制器阶段 33 ms，命令到接口就绪 569 ms；后续记录 36 ms（init 0 / secret 1 / render 0 / start 13 / verify 21）。控制器阶段不含 dlopen/TUN 创建 |
| TUN 转发 | 未通过完整验收 | 修复后 vpn-tun 已有双向包/字节；baseline 中有两个 Tun/tcp、DIRECT 且上传下载非零的连接。90 秒观察未取得基线以外的新连接，因此脚本 fail；TCP/UDP/DNS 的受控完整验证仍待解锁后执行 |
| 回收恢复 | blocked | 正确执行 `aa force-stop <bundle-name>` 后 PID 消失，VPN 网卡消失；config.min.yaml 和 p0-stages.json 保留。重启遭锁屏 10106102，未证明恢复后再次启动 |
| HAP 包检查 | pass | `60-hap-package.ps1 -Run` 实际构建并检查 Debug 包；result-hap-package.json |

额外 preflight 通过，已安装包确实包含 MihomoVpnAbility。旧的“未集成 Ability”六项 blocked 是历史记录，
本次没有把它们批量改判为 pass。锁屏出现后已请求用户在手机解锁并打开测试网页。
自动审批另拦截了通过 hdc 打开浏览器和直接查询控制状态的命令，仅返回 `blocked by policy`；未借此宣称网络验证完成。

## 门禁与产物

- 完整 `tool/ci_native.ps1`：退出 0，70.11 秒；CTest **69/69**、ArkTS/Node **220/220**。
- API 20 兼容编译/打包、API 26 Debug/Release HAP，各 11 项包检查通过；API 20 没有实机运行结论。
- 原生审计 blocking=0 / unverified=11，保持原有功能审计边界。
- `bridge_host_check.ps1`：三轮真实 C ABI 启停/鉴权/端口关闭 + TUN 失败回滚通过。
- entry 破坏性检查 5 项通过（包括错误 TLS）；设备脚本自检 50 项通过。
- `check_redlines.ps1` 18 项、`check_contracts.ps1` 94 项、ArkTS 静态检查通过。

日志：`build/logs/mihomo-device-fixes-ci.log`、`mihomo-bridge-host.log`、
`mihomo-device-script-selftest.log`、`mihomo-device-typecheck.log`（均位于 build/logs）。

| 产物 | bytes | SHA-256 |
| --- | ---: | --- |
| entry 输入 libmihomo.so | 64,290,912 | 5a427a7f1fc145441c9db6d58442707f4d5cf4f644e25799933663fc43e6b086 |
| build/native-delivery/Debug/entry-default-signed.hap | 81,167,185 | d1f0f485b7ac25a6ca2b34e102c990ccf79e49125815c78530bb885530a95e7e |
| build/native-delivery/Release/entry-default-signed.hap | 75,542,316 | 2ca83971ab92d642737566638aaaa282a05257cf0a8cc0f53d6550ddb6e333bb |

HAP 会 strip 预编译库，所以包内库与输入库哈希不同。打包记录不等于 Release 实机运行验收。

## 下一步

P0 六项均已取得实际通过证据：接口、20 轮启停、阶段计时、TCP/UDP/DNS/规则转发、回收显式恢复、HAP。
汇总见 `build/device-test/mihomo-20261216-resumed/summary.json`。P1 首批实现持久化配置优先读取和完整 Ability
启动计时；自动恢复、pprof/inittrace、发布包设备运行仍是后续未完成项。没有提交或推送代码。
