# 真机网络链路分析（2026-12-21）

## 1. 结论摘要

**链路在内核起点即中断，尚未进入 MITM 与上报阶段。**

`com.aquascope.app` 的 VPN 扩展成功拿到 TUN fd（34），但内核启动时 gVisor 对同一 fd 执行
`fstat` 被内核以 `EACCES` 拒绝：

```
mihomo-p0 kernel start failed at start: Start TUN listening error: unix.Fstat(34,...) failed: permission denied
```

应用进程自身对 fd 34 的 `fs.statSync` 同样返回 `Permission denied`，而 `dup` 成功、1 字节
`write` 返回 `EINVAL`（TUN 驱动对短包的标准拒绝）、`fsync` 返回 `EINVAL`，证明 **fd 本身有效且
可读写，仅 getattr（stat）被拒**。这不是抓包链路、MITM、脚本或上报的缺陷，而是
**VPN fd 在当前设备状态下不可 stat**，使依赖 stat 区分 socket/TUN 的 gVisor 无法启动。

同日对照实验：把打包模板临时改为 `stack: system` 后，sing-tun 能越过 fstat 打开 TUN，但启动
在 `listen tcp4 198.18.0.1:0: bind: cannot assign requested address` 失败——fake-ip DNS 监听
需要 gVisor 用户态网络栈，system 栈无法在外置 TUN 上绑定网关地址。**因此不是“换个栈就能绕过”
的问题，gVisor 是 MITM 链路的必要组件。**

## 2. 环境与产物

| 项 | 值 |
| --- | --- |
| 设备 | `5MT0226331013880`（SGT-AL10，API 26，`7.0.0.130(SP6C00E130R5P3)`） |
| uptime | 4 天 14:47（约 12-17 03:46 开机，**12-18/19 成功时与现在同一次开机**） |
| 安装包 | Debug HAP `53,071,531 B`（本报告对应的干净构建，已安装） |
| 启动命令 | `aa start -b com.aquascope.app -a EntryAbility --ps mihomoDev start` |
| 主机门禁 | `tool/go_unit_tests.ps1` 通过；`tool/check_mihomo_entry.py` 通过 |

## 3. 链路分段结果

| 段 | 结果 | 证据 |
| --- | --- | --- |
| W0 主机/内核单测 | ✅ | Go 单测全绿；`MIHOMO_HAP_OK`；`MIHOMO_ENTRY_OK` |
| VPN 扩展启动 | ✅ | `onRequest, want:MihomoVpnAbility, startId:1`；`mihomo-p0 stage=init/secret/render` 毫秒级通过 |
| TUN 创建 | ✅ | VPN 状态栏显示已连接（`state: 1`），系统创建 `vpn-tun` 与 172.19.* 地址，`fd=34` 返回 |
| 内核启动 | ❌ **阻断** | `unix.Fstat(34,...) failed: permission denied`，`stage=start ms=15~29`，随后 87 ms 内 `vpn-tun` 被拆除 |
| MITM 代理 | ⏸ 未执行 | 内核未起，`mihomo-mitm proxy start` 无机会运行 |
| 连接表/上报 | ⏸ 未执行 | 同上 |

## 4. fd 探针矩阵（临时诊断构建，源码已还原）

在 `connection.create()` 之后、交给内核之前执行；干净构建（无探针）复现同一失败。

| 操作 | 结果 | 含义 |
| --- | --- | --- |
| `fs.statSync(34)` | `Permission denied` | getattr 被拒 |
| `fs.dup(34)` | 成功，得到 fd 30 | fd 在进程 fd 表中有效 |
| `fs.statSync(dup)` | `Permission denied` | 拒绝发生在 inode/LSM 层，不是 fd 号错位 |
| `fs.fsyncSync(34)` | `Invalid argument` | 系统调用到达驱动（TUN 不支持 fsync） |
| `fs.writeSync(34, 1B)` | `Invalid argument` | 写入到达 TUN 驱动（短包被拒），**fd 可写** |
| 自建文件 fd 的 `statSync` | 成功（mode 432） | ArkTS stat 通路本身正常 |
| `/proc/self/fdinfo/34` | 读取为空 | proc 视图受限，无法进一步取标签 |
| 空 `blockedApplications`（不启用分应用过滤） | 仍 `Permission denied` | 与分应用代理配置无关 |

## 5. 已排除项

1. **分应用代理（split tunnelling）**：`blocked=0`（空列表）仍失败；旧版工作代码同样传
   `blockedApplications: [self]`。
2. **配置模板/配置渲染**：`__TUN_FD__` 渲染正常（`stage=render ms=0`）；模板与
   `mihomo/core/config/config.min.yaml` 逐字节一致。
3. **脚本引擎、MITM 路由器、历史采样器**：这些逻辑都在 `controller.start()` 之后或之外，失败点
   在 `start` 阶段，且关闭脚本开关不影响。
4. **VPN 授权对话框未决**：系统已把 VPN 置为 connected（状态栏图标），无 `vpndialog` 进程；
   若有未决授权，系统不会建立 `vpn-tun` 与地址。
5. **系统更新/重启**：设备 uptime 4 天，与 12-18/19 成功时同一次开机。
6. **gVisor 版本回归**：模块缓存 `github.com/metacubex/gvisor@v0.0.0-20260922041103-e2cbcd6e7400`
   的 `endpoint.go` 修改时间为 **2026-12-16 14:47**，与 12-18 成功时同一份源码。
7. **应用代码回归**：当前 `MihomoVpnAbility` 与 12-19 迁移前 `mihomo/app/ets/vpn/MihomoVpnAbility.ets`
   的 `create()` 配置逐字段一致（地址 172.19.0.1/24、默认路由、DNS、MTU 1400、IPv4-only）。

## 6. 关键矛盾与根因假设

同一设备、同一次开机、同一份 gVisor 源码、同配置，12-18 20:04 曾出现
`mihomo-p0 kernel ready in 51 ms`（`DEVICE-ACCEPTANCE-20261217.md:178`），12-19 01:04 run-all
11/11 通过（同文档 §16），当时 `create()` 返回的 fd 可被 gVisor stat。今天同一路径却稳定
`EACCES`。

最符合证据的解释：**fd 由系统 VPN 服务通过 SCM_RIGHTS 传入，其 inode 的 SELinux/LSM
标签在“已授权 VPN”下允许 `getattr`，在某种当前状态下只允许 `read/write/ioctl`。** 设备侧可变量
只剩该 bundle 的 VPN 授权/安全状态（重装、授权记录、锁屏等），代码侧无可解释差异。

## 7. 影响

- `tree-857152197603c3a2` 的真机验证（timing-live / tunnel-upstream / report）**blocked**，
  MITM 真机验收、P7 均无法推进。
- HAP 体积目标（≤60 MB）不受影响：干净 Debug 包 53.07 MB，Release 包 49.74 MB。
- 主机侧 69/69 CTests、680/680 Node 测试、`MIHOMO_ENTRY_OK`、`MIHOMO_HAP_OK` 均通过，说明
  单测/构建层面无回归。

## 8. 后续动作（按性价比）

1. **解锁屏幕后重新授权并复测**（最便宜）：在 VPN 授权弹窗点“始终允许”；或先在系统设置撤销
   VPN 授权再重新授权，然后重跑 `mihomoDev start`，观察 `kernel ready`。
2. **最小 VPN 对照实验**：用同一 bundle 增加一个仅 `create()` + `statSync` 的探针扩展，或在
   另一 bundle 安装同代码，确认是“bundle 授权态”还是“系统对所有第三方 VPN fd 的通用限制”。
3. **若确认系统限制**（两选项）：
   - 在 gVisor fork 的 `IsSocketFD` 中对 `EACCES` 降级为“按 TUN 设备处理”（仅影响 socket/TUN
     判别，改动量小，但需要可复现的 vendor/补丁策略）；
   - 应用侧 fd pump：本地 `socketpair` + 原生中继线程（TUN ↔ socketpair），把 **本进程创建的**
     socketpair fd 交给 gVisor（`fdbased` 对 socket 有独立分支），代价是每包一次拷贝与吞吐评估。

## 9. 证据附录

```
12-21 19:10:49.142  mihomo-p0 stage=init ms=0
12-21 19:10:49.153  mihomo-p0 stage=secret ms=11
12-21 19:10:49.153  mihomo-p0 stage=render ms=0
12-21 19:10:49.175  mihomo-p0 stage=start ms=22
12-21 19:10:49.175  mihomo-p0 kernel start failed at start:
                    Start TUN listening error: unix.Fstat(34,...) failed: permission denied
```

system 栈对照：

```
12-21 18:47:20.597  mihomo-p0 stage=start ms=3030
12-21 18:47:20.597  mihomo-p0 kernel start failed at start:
                    Start TUN listening error: listen tcp4 198.18.0.1:0:
                    bind: cannot assign requested address
```
