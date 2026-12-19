
## 8. 真机接入后的验证（2026-12-16 18:54 起）

设备：`5MT0226331013880`（HUAWEI Mate 80 Pro Max / `SGT-AL10` / API 26 /
`HongMeng Kernel 1.13.0` / 软件版本 `SGT-AL10 7.0.0.130(SP6C00E130R5P3)`），`hdc` Ver 3.2.0f。

### 8.1 零售版设备的三条硬边界（实测）

| 做法 | 实测结果 |
| --- | --- |
| `hdc smode` 提权 | `[Fail]Cannot set root run mode in undebuggable version.` |
| `hdc target mount` 重挂 | `[Fail][E007100] Operate need running under debug mode` |
| 交叉编译的 NDK 二进制 push 到 `/data/local/tmp` 后直接执行 | `Permission denied`（`chmod 755`、子目录、`/bin/sh -c`、`exec` 全部同样失败）；同目录 `/bin/sh` 脚本可跑。`/data` 挂载带 `nosuid,nodev` |
| `aa start -b com.aquascope.app -a MihomoVpnAbility` | `Error Code:10104001 ... The specified Ability is not installed` |
| `bm dump -n com.aquascope.app` 直接 `ConvertFrom-Json` | 失败：`字典包含重复的键"metaData"和"metadata"`；首行是 `com.aquascope.app:` 头部 |

结论：**内核只能由已安装 HAP 里的 ability 驱动**；`bm dump` 必须按文本做括号配对截取后按段匹配；
项 2 的驱动方式必须准备 `-Manual`。

### 8.2 一次完整 run-all 的判决

命令与证据（2026-12-16 18:54:36）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\device\run-all.ps1 -BundleName com.aquascope.app
```

| 项 | 判决 | 原因 |
| --- | --- | --- |
| preflight | pass | 设备在线、API 26、bundle 已安装、空间充足；`mihomoAbilityDeclared=False` |
| tri-interface | blocked | `com.aquascope.app does not declare MihomoVpnAbility, so the mihomo kernel is not part of the installed HAP yet` |
| start-stop-20x | blocked | 同上 |
| stage-timing | blocked | 同上 |
| tun-forwarding | blocked | 同上 |
| background-recovery | blocked | 同上 |
| hap-package | blocked | `integration inputs missing: module.json5 does not declare MihomoVpnAbility` |

`RUN_ALL_BLOCKED failed=0 blocked=6`，退出码 **2**，证据目录
`build/device-evidence/20261216-185436-run-all/`（含 `commands.log`、`preflight.json`、
`result-*.json`、`bundle-abilities.txt`）。

修复前同一命令是 `RUN_ALL_FAILED failed=2 blocked=5`、退出 1——那两个 fail 全是脚本缺陷
（缺 ability 时 `20/50` 先 `force-stop` 掉宿主 App，再把"内核没 ready""进程没被杀"记成 fail），
已修并加门禁。

### 8.3 当时未验证的范围

六项真机验收、`.so` 在设备上的 dlopen、五阶段耗时、TUN fd 交接、20 次稳定性、后台恢复、
HAP 打包——**全部要靠把 mihomo 并入 `ohos/entry` 之后才能跑**。脚本、执行单、自检、
变异验证都已就绪（`docs/P0-DEVICE-RUNBOOK.md`），集成后一条命令即可执行。

后续已获得 entry 集成授权，实施和构建验证记录见
[mihomo P0 entry 集成报告](../mihomo/docs/P0-ENTRY-INTEGRATION.md)。本节保留旧设备包的观测；
包内集成和 HAP 构建不证明真机 TUN、稳定性或后台恢复通过。
