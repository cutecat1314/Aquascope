# Aquascope 项目复核与优化提示词（R18 · 2026-12-20）

> 依据：2026-12-20 17:2x 对工作区的实测（不是沿用旧文档结论）。
> 本轮定位：**不扩张功能、不改契约**，先把当前未提交的 12-19/12-20 改动收口到“可验证、可复现、文档一致”，再处理发布链与遗留结构债。
> 用法：§1–§2 是 2026-12-20 17:2x 的历史基线（提示词亦为执行前文本）；§3 的 ```text 可供分项参考。**R18 主机总控已执行**：实际修复、CI 结果和未完成边界以 `review.md` 末尾 R18 段及 `build/logs/r18-ci-20261220.log` 为准，不要把下面“未完成/需执行”当作最新状态。

---

## 一、现状实测（2026-12-20 17:2x）

| 维度 | 实测结果 | 证据 |
| --- | --- | --- |
| Git | 分支 `chore/a0-hygiene`，HEAD `0297c8d`；领先 `origin/master` **28 个提交**；工作区 **68 个已跟踪改动（含 3 个删除）+ 29 个未跟踪**；未提交、未推送、无 tag | `git status --short`、`git rev-list --count origin/master..HEAD` |
| 未跟踪项 | 含新功能文件（`Appearance.ets`、`VpnStateCopy.ets`、`VpnAppFilter*`、`MihomoAppFilter.ets`、`NativeBrand*`、`NativeTrafficChart` 等）、`design/`、`.box-agent/`、`.box-agent-scratch/`、`.dsh-orch/` | `git status --short` |
| Node 测试 | **662 pass / 0 fail**（实跑全部 `test/ohos_*_test.cjs`）；新增 3 个文件 34 例通过 | 本次实跑 |
| 静态检查 | `check_mihomo_entry.py` → `MIHOMO_ENTRY_OK`；对当前 Debug/Release HAP 均 `MIHOMO_HAP_OK`；`contract_extract.py --check`、`storage_inventory.py --check` 退出 0；`api26_adaptation_check.py` → `API26_ADAPTATION_OK scanned 138 .ets files` | 本次实跑 |
| 功能审计 | `blocking=0`、`contract_mismatch=0`、`stale=0`、`integration_errors=0`、`unverified=11`、`stable_error=103`、`runtime_error=77` | `python tool/audit_coverage.py` |
| 最近完整门禁 | 仍是 `build/logs/r175-ci.log`（2026-12-19 22:27）：CTest 69/69、Node 622、Debug 110,815,016 B / Release 104,393,231 B | `build/logs/` 最新为 r175 |
| 当前 HAP | Debug **110,740,397 B**（12-20 17:13）、Release **104,147,582 B**（12-20 17:17）；构建后**没有对应的完整 CI 日志**，`build/artifact-hashes-*.json` 仍停在 12-19 22:27 | 文件时间与 `build/artifact-hashes-debug.json` |
| 包体构成（Release） | HAP 内 `libs/` 共 101,208,280 B：`libmihomo.so` 64,301,344、`libmihomo_mitm.so` 14,617,792、`libmihomo_script.so` 13,658,624、旧栈 `libaquascope_core.so` 5,957,224 + `libaquascope_zstd.so` 535,784 + `libfastdev_quickjs_runtime.so` 840,072、`libc++_shared.so` 1,262,504 等 | 解析当前 Release HAP |
| 版本 / 发布 | `app.json5` 仍 **1.0.1 / 1000001**；`dist/unsigned/manifest.json` 仍 1.0.1、9,989,135 B、Beta1、commit `7952863`，与当前包脱节 | `ohos/AppScope/app.json5`、`dist/unsigned/manifest.json` |
| 设备 | 最新完整 `run-all` 证据是 `mihomo/build/device-evidence/20261219-115732-run-all`（12/12，A2/A3 之前的 HAP）；A2/A3/五栏 UI/品牌/应用过滤/外观/异步初始化之后的当前树**没有新一轮完整设备证据** | `mihomo/build/device-evidence/` |
| 文档 | `review.md` 最后修改 12-19 13:45（2890 行，止于 A2/A3 条目）；`TASK-BOOK-STATUS.md` 止于 12-20 13:22；`docs/README.md` 仍把 ROADMAP 标为“待选择”；`docs/project-structure.md` 仍描述旧 `ets/vpn` 与旧调用链 | 文件 mtime / 内容 |
| 契约不变量 | 23 方法 / 44 功能 / 13 操作 / 8 MCP 工具 / 26 存储路径 / 118 错误码；`NativeUiCatalog` 44 条中当前 **15 条 `hidden`**（可见 29） | `contracts/*.json`、`NativeUiCatalog.ets` |

---

## 二、未完成项清单（按优先级）

### P0 · 门禁与一致性（主机侧，立即可做）

1. **镜像树缺文件，且检查器抓不到**
   - `ohos/entry/src/main/ets/mihomo/config/Appearance.ets`、`ohos/entry/src/main/ets/mihomo/data/VpnStateCopy.ets` 只存在于 `ohos` 树，`mihomo/app/ets/` 镜像中不存在。
   - `tool/check_mihomo_entry.py:116-118` 只遍历 `mihomo/app/ets` 再对比 `ohos`，是**单向检查**，所以仍输出 `MIHOMO_ENTRY_OK`。
   - 风险：镜像漂移、后续按 canonical 树同步/构建时丢文件；需同步两文件并把检查改为双向（或显式文件清单 + 缺文件即失败）。

2. **弃用 API `getContext(this)` 回归（5 处）**
   - `ohos/entry/src/main/ets/mihomo/pages/MihomoAppFilter.ets:56`
   - `ohos/entry/src/main/ets/mihomo/pages/MihomoHistoryPage.ets:81`
   - `ohos/entry/src/main/ets/mihomo/pages/MihomoFavoritesPage.ets:72`
   - `ohos/entry/src/main/ets/mihomo/pages/MihomoSessionDetail.ets:121`、`:165`
   - 镜像同样 5 处；K29 曾记录“`getContext(` 检索为 0”，新页面重新引入，且当前无任何静态回归断言。应迁到 `this.getUIContext().getHostContext()` 并处理 `undefined`，加一条全仓扫描断言（排除注释/字符串）。

3. **当前工作树缺少完整门禁证据**
   - 12-20 17:13/17:17 重建了 Debug/Release HAP，但 `build/logs/` 最新仍是 r175（12-19 22:27，Node 622、旧哈希）。
   - 需跑完整 `tool/ci_native.ps1`（含 API 20 兼容构建、Debug/Release HAP、`ohos_native_build_test.py`、`artifact_hashes.py`、`audit_coverage.py`），保存日志并更新 `build/artifact-hashes-*.json`；`-HostOnly` 不能作为验收。

4. **文档与证据对账**
   - `review.md` 只追加 R18/2026-12-20 段：补记 r150–r175（五栏 UI 对齐、浅色主题修复）、12-20 脚本引擎改签名 `libs`、品牌启动动效/图标、外观与减弱动效、应用过滤、异步 native 初始化、隐藏目录项变更；引用本次完整 CI 日志与新 HAP 指纹。
   - `mihomo/docs/TASK-BOOK-STATUS.md` 补 12-20 13:22 之后的条目；`OPEN-ITEMS-20261218.md`、`KNOWN-ISSUES-20261217.md` 同步新边界（引擎更新通道仍占位、脚本真机实际执行未验、应用过滤需重启 VPN、外观/品牌真机未验等）。
   - `docs/README.md`：ROADMAP 改“已选路线 A”，补 `mihomo/docs/UI-ALIGN-20261219.md` 索引。
   - `docs/ROADMAP-20261219.md`：勾选已完成项（A1/A2/A4 合规部分、A3 契约与旧 MCP 下线），保留未完成项；注明 A3 已移除 `paused`/`replay` 页面与键，但 `media` 等旧路由分支仍在。
   - `docs/project-structure.md`：删除已不存在的 `ohos/entry/src/main/ets/vpn`，改写为 mihomo 数据面 + 旧 native-backend 工具子集的真实结构。
   - `mihomo/docs/UI-ALIGN-20261219.md` §4 的 Node 622 已过时（当前 662），补 12-20 后续变更或标注“r175 时点”。

5. **仓库卫生**
   - 68 个已跟踪改动 + 29 个未跟踪未提交；`.box-agent/`、`.box-agent-scratch/`、`.dsh-orch/` 是本地代理/编排产物，应加入 `.gitignore` 或清理；`design/brand/` 是品牌源资产，需决定入库位置（如 `design/` 保留并提交，或移到 `docs/design/`）。
   - 默认不 `git push`、不打 tag、不改版本；提交/推送需用户单独批准。

### P1 · 发布链（路线 A4，需授权）

6. **`dist/unsigned` 与发布脚本**
   - `dist/unsigned/manifest.json` 仍是旧 1.0.1 包（9.9 MB、Beta1、旧 commit），现行发布流程会发出错包。
   - `tool/publish_unsigned.ps1` 从 `app.json5` 与 HAP 现算 manifest，但缺少“manifest 与 HAP/commit/version 不一致时必失败”的一致性断言与注入测试（ROADMAP A4 未勾选）。
   - 版本 `1.1.0 / 1001000`、`v1.1.0` tag、推送均未执行；需批准后做，并用同一 tag 可复现 HAP。

7. **GPL 合规**
   - 根 `NOTICE`、`GPL-3.0.txt`、关于页入口已入；法务确认与最终发布声明仍待用户/法务。

### P2 · A3 单栈收敛与包体

> 执行前更新：下文“`getSnapshot` 轮询”把已移除的定时轮询与仍保留的启动/前台读取混用；R18 确认现只保留后者，参见 `docs/ROADMAP-20261219.md` R18 补记。

8. **旧 C++ 源集仍在包内**
   - Release HAP 含 `libaquascope_core.so` 5.96 MB + `libaquascope_zstd.so` 0.54 MB + `libfastdev_quickjs_runtime.so` 0.84 MB（Debug 更大）。
   - `NativeUiStore` 仍有 `getSnapshot`（启动/前台各一次）与 `setCapture` 分支；`EntryAbility.startCapture/stopCapture` 已转 `requestMihomo`，但 `libaquascope_core` 仍被旧工具页（HTTP/QR/XML/JSON/编码等）依赖。
   - 需先出“符号/页面 → 源集”依赖清单，再决定：只裁剪代理/抓包/MCP 源集并保留工具源集，或把工具迁到独立小库；不能直接整体移除导致旧工具页不可用。

9. **包体目标不可达，需要重定基线或裁剪决策**
   - 仅删旧栈 7.33 MB 后 Release 仍约 96.8 MB；`libmihomo.so` 64.3 MB + MITM 14.6 MB + 脚本引擎 13.66 MB 已占 92.6 MB。
   - 路线 A 的 `≤ 60 MB` 目标不能靠 A3 单独达成；需产品决策（裁剪内核/MITM/引擎、按 ABI/功能拆分，或正式把目标改为 ~100 MB 并记录理由）。

10. **隐藏项与契约冻结**
    - `NativeUiCatalog` 44 条中 15 条隐藏；部分旧路由/页面（如 `media` 分支、`certificates` 分支）仍在代码里。需要逐条决定“保留隐藏 / 删除路由 / 文档标注”，但不得改 44 功能契约计数。

### P3 · 12-20 新功能收尾

11. **应用过滤（`MihomoAppFilter` / `VpnAppFilter`）**
    - 测试只有模型层 12 例（`test/ohos_vpn_app_filter_test.cjs`）；页面/存储/返回路径、`VpnAppFilterStore` 损坏/默认回退、`MihomoVpnAbility` 接线缺少对应页面级用例（部分由 `ohos_mihomo_entry_test.cjs` 覆盖）。
    - UI 允许选到 256 个，但 `block` 模式 `buildVpnAppSelection` 为自身保留 1 个名额，实际只取 255 个 + 自身，界面无提示（`MihomoAppFilter.ets:93` vs `VpnAppFilter.ets:84`）。
    - 只能手动输入包名（平台无公开应用选择器/跨包查询受限），无已安装应用发现；保存后需重启 VPN 生效，无热应用；文案硬编码中文，未进三语言资源。
    - 入口目前只在“设置 → 全部功能 → 应用过滤”，配置页/仪表无快捷入口；真机三模式已有一次手测记录，但缺完整 `run-all` 证据。

12. **外观 / 减弱动效 / 品牌启动**
    - `Appearance.ets` 缺镜像（见 P0）；`restoreAppearance` 在 `EntryAbility.onCreate` 与 `Index.onPageShow` 各调一次，冷启动/切前台时序需确认无闪烁。
    - 测试只有静态断言（`ohos_brand_assets_test.cjs` 等），缺少 `Appearance` 偏好读写/损坏回退、`light/dark/system` 切换、`reduceMotion` 冷启动跳过启动动效的独立行为用例。
    - `NativeBrandLaunch` 的 `finish()` 不等待 `homeReady`；若 native 初始化超过 1.6 s，启动层会结束并露出首页 loading 态，与注释“等待首页就绪避免 loading 闪烁”不一致，需确认是否接受或改为等待/兜底。
    - 浅色/深色、状态栏、品牌图标、启动动效在真机只有部分手测（r171 浅色、r175 五栏），12-20 品牌/外观改动后未重新真机验收。

13. **异步 native 初始化**
    - `napi_init.cpp` 新增 `initializeAsync`，`NativeCore.initializeAsync` + `NativeUiStore.startToken` 有 Node 用例；但真机冷启动首帧时序、`shutdown()`/重试与迟到 resolve 的竞争只靠主机桩测试，需真机日志/时序确认。

14. **已知功能边界（非本轮必须，但应保持诚实）**
    - `dns.nameserver` 是 9 个 PATCH 字段中唯一 `apply: 'reload'`，表单不能直接改，只能走首页整份热加载。
    - 旧规则迁移余项：`blockResponse`、rewrite 的 header/body/query/请求行操作、breakpoint、crypto 仍 `unsupported` 并隐藏入口。
    - MITM：QUIC/UDP/HTTP3 不解密（盲隧道）；注入前置条件（非空行内 `proxies`、缺顶层 `proxies`、已有同名 `MITM` 代理）仍在；CA 需用户手动装入系统/用户证书库；K22 扩展持有的监听页面只能只读降级；HMS ShareKit 依赖 HMS Core；上游经订阅节点与设备全链未验。
    - K2 内核 rule/dns 生命周期钩子缺失（模块 `[Rule]`/`[DNS]`/`[Host]` 是配置级合并）；K4/K37 ArkWeb 仅页面内前台 generic，goja 与 ArkWeb 语义一致性未对比；K5 录制/回放、UDP 抓包细节缺失；K14 cron/event 依赖 VPN 扩展进程存活；K15 引擎更新 HTTPS+SHA-256 正式 URL 仍占位，12-20 仅验证引擎加载与宿主启动，**脚本实际执行未真机验证**。

### P4 · 设备侧欠账（需设备 + 单独授权）

15. 当前树安装最新 HAP 后重跑 `run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap`，证据落 `mihomo/build/device-evidence/<ts>-run-all/`；不得引用 `20261219-115732`（旧 HAP）作为当前树通过。
16. 人工/交互项：D2 页面导出 CA、D3 系统信任 CA、D5 浏览器/应用查看、D9 范围判定、K22 只读提示 UI；五栏与子页交互、浅色/深色/跟随系统、减弱动效、品牌启动动效、应用过滤三模式、历史/收藏 15 s 采样、脚本真实执行、`network-changed` 触发、K10 页面交互、P3#7 大流量内存/滚动、P1#9 故障注入等。
17. 11 项 `unverified` 在真实设备证据补齐前保持原样，不降计数、不写 pass。

---

## 三、优化提示词（可直接复制）

### 提示词 0 · 总控：R18 收口（建议先投这一条）

```text
你是 Aquascope 项目的接手工程师，工作目录 C:\Users\Administrator\Desktop\Aquascope（Windows，Git Bash / pwsh 均可）。目标：按本提示完成 R18“收口与证据补齐”，不做功能扩张、不改契约、不提交/推送/打 tag。

先读（不要一次读完 review.md）：AGENTS.md、docs/ROADMAP-20261219.md、mihomo/docs/UI-ALIGN-20261219.md、mihomo/docs/OPEN-ITEMS-20261218.md、mihomo/docs/KNOWN-ISSUES-20261217.md（K1–K47 相关节）、docs/project-structure.md、tool/check_mihomo_entry.py。

当前已核实事实（2026-12-20 17:2x）：
- 分支 chore/a0-hygiene，HEAD 0297c8d，领先 origin/master 28 个提交；68 个已跟踪改动 + 29 个未跟踪，未提交/未推送。
- Node 全部 ohos_*_test.cjs 实跑 662 pass / 0 fail；check_mihomo_entry.py 对 entry 与当前 Debug/Release HAP 均通过；contract/storage/api26/audit 通过（blocking 0、unverified 11）。
- 最近完整 CI 仍是 build/logs/r175-ci.log（12-19 22:27，Node 622、CTest 69/69）；12-20 17:13/17:17 重建的 Debug 110,740,397 B / Release 104,147,582 B 没有对应完整 CI 日志，artifact-hashes 仍是 12-19 的。
- 已知缺陷：mihomo/app/ets 缺 Appearance.ets 与 VpnStateCopy.ets 两个镜像文件（check_mihomo_entry.py 单向遍历抓不到）；5 处 getContext(this) 回归；review.md/TASK-BOOK-STATUS/README/project-structure 落后于当前树；dist/unsigned/manifest.json 仍是旧 1.0.1 包。

执行顺序：
1. 先做“事实校验”：核对上面每条文件/计数；任一条不符先停下报告，不要按过期前提施工。
2. 修 P0：同步两个镜像文件 + 把 check_mihomo_entry.py 改为双向检查（缺文件/内容不同都失败）；迁移 5 处 getContext(this) 到 this.getUIContext().getHostContext() 并处理 undefined；加静态回归断言（全仓扫描非注释/字符串的 getContext(）。每步跑对应 Node 测试与 check_mihomo_entry.py。
3. 跑完整门禁：pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1（SDK 路径按环境传入），保存 build/logs/r18-*.log；确认 CTest ≥69、Node ≥662、COMPAT_OK、MIHOMO_HAP_OK ×2、blocking 0 / unverified 11；更新 build/artifact-hashes-*.json（由脚本自动生成，不手改）。
4. 文档对账（只追加，不改旧结论）：review.md 追加 R18/2026-12-20 段（含命令、退出码、计数、新 HAP 大小/sha256、日志路径、仍未验证项）；更新 TASK-BOOK-STATUS.md、OPEN-ITEMS-20261218.md、KNOWN-ISSUES-20261217.md、docs/README.md、docs/ROADMAP-20261219.md、docs/project-structure.md、UI-ALIGN-20261219.md 的过时数字/索引。
5. 仓库卫生：把 .box-agent/、.box-agent-scratch/、.dsh-orch/ 加入 .gitignore 或确认清理；design/brand 归属给出建议但不擅自删除；报告未提交/未推送清单。

硬性约束：
- 不读/不打印 .sign/**、根 ohos/build-profile.json5、local.properties；不打印 secret/订阅 URL/节点凭证。
- 不改契约 23/44/13/8/26/118；不改 app.json5 版本；不 git commit/push/tag（需另行授权）；不删/跳过/放宽既有用例；不手改审计计数。
- 只动必要文件；mihomo/app/ets 与 ohos/entry/src/main/ets/mihomo 必须双向一致。
- 无设备证据不得写“设备已验证”；本轮不执行设备安装/验收。

每完成一项给证据块：命令、退出码、Node/CTest 增减、审计计数、HAP 指纹、日志路径。
最终输出：已完成 / 未完成 / 已知边界 / 需要用户决策 四段，附改动文件清单与未提交/未推送说明。
```

### 提示词 1 · P0 镜像与弃用 API 修复（小而确定）

```text
目标：修复 Aquascope 当前树的两个一致性问题，不碰功能语义。

背景（已核实）：
- mihomo/app/ets 缺 config/Appearance.ets 与 data/VpnStateCopy.ets；ohos/entry/src/main/ets/mihomo 下存在。
- tool/check_mihomo_entry.py 第 116-118 行只遍历 mihomo/app/ets 对比 ohos，缺文件不会报错。
- 5 处 getContext(this) 回归：MihomoAppFilter.ets:56、MihomoHistoryPage.ets:81、MihomoFavoritesPage.ets:72、MihomoSessionDetail.ets:121/165（两树各一份）。

任务：
1. 将 Appearance.ets、VpnStateCopy.ets 同步进 mihomo/app/ets，保持字节一致（robocopy /E 或等价方式），核对两树无其他缺失。
2. 增强 tool/check_mihomo_entry.py：双向遍历（mihomo/app/ets 与 ohos/entry/src/main/ets/mihomo 的文件集合必须相等且内容相同），报错信息含缺失文件名；不读取签名文件。
3. 迁移 5 处 getContext(this)：改用 this.getUIContext().getHostContext()，对 undefined 走既有错误/空态路径（不要抛未捕获异常）；MihomoAppFilter.aboutToAppear 中 context 为 null 时保持现有错误文案。
4. 在现有测试中加静态回归断言：扫描两树 .ets（剔除注释与字符串）不得出现 getContext(；并验证 check_mihomo_entry.py 对“少一个镜像文件”会失败（可用临时目录/自测或直接验证后还原，不留半成品）。

验收：
- node --test test/ohos_mihomo_entry_test.cjs test/ohos_mihomo_hub_page_test.cjs test/ohos_native_backend_ui_test.cjs 及全量 ohos_*_test.cjs 全过（≥662，只增不减）。
- python tool/check_mihomo_entry.py → MIHOMO_ENTRY_OK；python tool/api26_adaptation_check.py → API26_ADAPTATION_OK。
- 变异验证：故意删一份镜像文件，check_mihomo_entry.py 必须失败；恢复后再跑通过，记录日志。
- 不改契约计数、不改 UI 行为；不提交。
```

### 提示词 2 · P0 文档与证据对账（只追加/只修正事实）

```text
目标：把 Aquascope 文档与 2026-12-20 当前树对齐，不美化未验证项。

先读：AGENTS.md、review.md 最后 100 行（A2/A3 条目）、mihomo/docs/TASK-BOOK-STATUS.md 最后 80 行、mihomo/docs/OPEN-ITEMS-20261218.md、mihomo/docs/KNOWN-ISSUES-20261217.md 顶部与 K15/K34b/K43–K47、docs/README.md、docs/ROADMAP-20261219.md、docs/project-structure.md、mihomo/docs/UI-ALIGN-20261219.md。

已核实差异：
- review.md 最后修改 12-19 13:45，止于 A2/A3；缺 r150–r175（五栏 UI 对齐、浅色主题修复）、12-20 脚本引擎改签名 libs、品牌启动/图标、外观/减弱动效、应用过滤、异步 native 初始化、15 条 catalog 隐藏项。
- TASK-BOOK-STATUS.md 止于 12-20 13:22，未记 12-20 下午改动。
- docs/README.md 第 5 行仍写“路线图与发布决策（2026-12-19，待选择）”；未收录 UI-ALIGN-20261219.md。
- docs/project-structure.md 仍写 ohos/entry/src/main/ets/vpn 与旧 NativeBackend 主链；该目录已删除，mihomo 才是数据面。
- UI-ALIGN-20261219.md §4 写 Node 622（r175 时点），当前实跑 662。
- ROADMAP 未勾选 A3/A4 已完成/未完成状态与实际不符（A1/A2 已完成；A3 旧 C++ 源集未删；A4 仅合规部分完成；A5 待设备）。

任务：
1. review.md 只追加“2026-12-20 R18 对账”段：列命令/退出码/计数/日志/新 HAP 大小与 sha256（以实际完整 CI 日志为准，没有就写“未跑完整门禁”，不得编造）。
2. 更新上述文档：事实、索引、日期、计数；UI-ALIGN §4 标注时点或追加 12-20 变更；ROADMAP 勾选实际完成项并保留未完成项；project-structure 改写为 mihomo 数据面 + 旧 native-backend 工具子集的现状。
3. 在 OPEN-ITEMS/KNOWN-ISSUES 补 12-20 新边界：引擎更新 URL 仍占位、脚本真机实际执行未验、应用过滤需重启 VPN/仅手动包名、外观与品牌启动真机未验、异步初始化真机时序未验、K22/D2/D3/D5/D9 仍待人工。
4. 检查 check_surge_docs.py、check_acceptance_doc.py（若存在）仍通过；不改契约文件。

硬性：不改 review.md 旧段落；不把 blocked/未验证写成通过；不写未实际运行的命令结果；不提交。
```

### 提示词 3 · P1 发布链 A4（需用户先批准改版本/产物）

```text
前置：本任务会改版本与 dist 产物，必须先得到用户明确批准（批准 1.1.0 / 1001000、重建 dist/unsigned、打 tag 中的哪些项）。未批准只做只读核对与脚本测试，不改 app.json5、不打 tag、不 push。

背景（已核实）：
- ohos/AppScope/app.json5 仍 1.0.1 / 1000001。
- dist/unsigned/manifest.json 仍是 1.0.1、9,989,135 B、Beta1、gitCommit 7952863，与当前 HAP 脱节。
- tool/publish_unsigned.ps1 从 app.json5 与 HAP 现算 manifest，但 ROADMAP A4 记录其缺一致性断言。

任务：
1. 核对 publish_unsigned.ps1 现状：manifest 的 versionName/versionCode/sizeBytes/sha256/gitCommit 与 HAP、app.json5、当前 HEAD 是否强制一致；不一致必须失败。
2. 增加可注入/可离线验证的一致性断言与测试（例如临时 manifest 与 HAP 不一致必失败、版本不匹配必失败），不依赖真实签名材料；不读取 .sign/** 或根 build-profile.json5。
3. 经批准后：升版本到 1.1.0 / 1001000（按 major*1000000+minor*1000+patch 核对），用当前完整门禁产物重建 dist/unsigned、更新 RELEASE_NOTES/manifest，验证 sha256/size/version/commit 一致；再按批准范围打注释 tag v1.1.0（默认不 push）。
4. 在 review.md 追加记录（命令、退出码、产物指纹、tag 指向 commit）。

禁止：打印或读取签名配置；未批准就改版本/打 tag/push；用旧 HAP 冒充新产物；跳过完整门禁。
```

### 提示词 4 · P2 A3 旧 C++ 源集与包体收敛（先盘点，后裁剪）

```text
目标：在不破坏仍被 UI 使用的工具页前提下，评估并尽量收敛旧 C++ 栈；本任务可能触及 CMake 源集，先出依赖清单再改。

已核实：
- Release HAP 的 libs 共 101,208,280 B；其中 libmihomo.so 64,301,344、libmihomo_mitm.so 14,617,792、libmihomo_script.so 13,658,624、libaquascope_core.so 5,957,224、libaquascope_zstd.so 535,784、libfastdev_quickjs_runtime.so 840,072、libc++_shared.so 1,262,504。
- ohos/entry/src/main/cpp/CMakeLists.txt 仍编 aquascope_core（napi_init.cpp + AQUASCOPE_CORE_SOURCES）。
- NativeUiStore.ets 仍有 getSnapshot（启动/前台各一次）与 setCapture 分支；EntryAbility.startCapture/stopCapture 已转 requestMihomo；旧工具页（HTTP/QR/XML/JSON/编码/时间等）仍依赖 libaquascope_core。
- ROADMAP A3 的 ≤60 MB 目标仅靠删旧栈无法达成（删 7.33 MB 后约 96.8 MB）。

任务：
1. 盘点（只读，先交付）：列出 native-backend 生产源集 → 被哪些 N-API 方法/ArkTS 页面使用；区分“仍被旧工具页使用”的符号与“代理/抓包/MCP/拦截器/协议栈”死源集；给出可安全删除清单与保留清单。
2. 方案评审：若可裁剪，先删 CMake 中确无调用的源集并跑完整 CI + 旧工具页相关 Node/CTest；若旧工具页耦合无法安全拆，停下报告依赖图，不要硬删。
3. 评估 NativeUiStore 的 getSnapshot/setCapture 是否能进一步收敛（工具页是否仍需快照字段），给出最小改动方案与回归点。
4. 包体结论：把“≤60 MB 不可达”的实测构成写入文档，给用户 2–3 个选项（裁剪内核/MITM/脚本引擎、按功能拆包、重定 ~100 MB 基线），不擅自改目标。

约束：不改 23/44/13/8/26/118 契约；不删旧工具页功能；不删测试；每步完整门禁；不提交。
```

### 提示词 5 · P3 12-20 新功能收尾（应用过滤 / 外观 / 品牌启动 / 异步初始化）

```text
目标：补齐 2026-12-20 新功能的测试与交互缺口，不扩张新功能。

已核实：
- 应用过滤：MihomoAppFilter/VpnAppFilter/VpnAppFilterStore 已接线（MihomoVpnAbility 启动时 loadVpnAppFilter → buildVpnAppSelection）；模型测试 12 例；页面用 getContext(this)（见提示词 1）；UI 上限 256 与 block 模式为自身预留 1 个名额不一致；只能手动输包名、保存后需重启 VPN、硬编码中文。
- 外观：Appearance.ets 存 mihomo.appearance（appearance.mode / appearance.motion.reduce），EntryAbility.onCreate 与 Index.onPageShow 各调 restoreAppearance；MihomoIndex 常用设置里有浅色/深色/跟随系统与减弱动效开关；缺镜像与行为级测试。
- 品牌启动：NativeBrandLaunch 1.6 s 时间线 + 200 ms veil 淡出；finish() 不等待 homeReady；Index.beginLaunch 同步读 reduce-motion，减弱动效跳过启动。
- 异步初始化：napi_init.cpp initializeAsync + NativeCore.initializeAsync + NativeUiStore.startToken；已有 Node 桩测试。

任务：
1. 应用过滤：补 VpnAppFilterStore 损坏/默认回退/读写往返测试；补页面/返回路径测试（可用现有 fixture 静态/行为方式）；修 block 模式上限提示（UI 显示有效可添加数或保存时截断提示，与 buildVpnAppSelection 一致）；文案如要本地化，走三语言 string.json 并保证键集一致（不改 44 契约）；在配置页/设置给出合理入口说明（若做，只加导航不加新 feature id）。
2. 外观：补 Appearance 行为测试（system/light/dark 解析、损坏值回退 system、reduce-motion 持久化、applyReduceMotion 写 AppStorage）；核对 onCreate 与 onPageShow 双调用是否造成闪烁/重复 setColorMode，必要时去重。
3. 品牌启动：确认 native 初始化 >1.6 s 时是否应继续等待 homeReady 或允许显示 loading；若改，补 launch 时间线/交接用例；确认 reduceMotion 冷启动不播放且首页直接可见。
4. 异步初始化：核对 shutdown/retry/迟到 resolve 的 token/epoch 路径，补缺失用例；检查 initializeAsync 失败时 nativeUiError 与重试按钮仍可用。
5. 全部完成后跑完整 tool/ci_native.ps1，并在 TASK-BOOK-STATUS/review.md 记录；列出需要真机确认的清单（应用过滤三模式、浅/深/跟随系统、减弱动效、品牌启动、冷启动时序）。

约束：不改契约、不删测试、不放宽断言；不提交；真机项标“未验”不得写通过。
```

### 提示词 6 · P4 设备回归（设备在线且获授权时执行）

```text
前置：先 hdc list targets；无设备/锁屏/未授权时输出 blocked 并停止，不得用主机结果替代。设备操作与安装 HAP 需用户明确授权。

目标：对当前工作树构建的 HAP 做一轮可复验设备回归，刷新证据。

步骤：
1. 用当前完整门禁构建的 Debug HAP（记录 path/size/sha256），确认 check_mihomo_entry.py --hap 与 check_hap_contents.ps1 通过。
2. 解锁设备，运行 mihomo/tools/device/run-all.ps1 -BundleName com.aquascope.app -InstallHap -RunHap（按脚本要求传参），证据落 mihomo/build/device-evidence/<timestamp>-run-all/；要求 RUN_ALL_PASSED，记录每步 pass/fail/blocked。
3. 逐项人工/交互确认并截图/记录：五栏切换与高亮；仪表启停/模式/计数/速率/流量图；策略搜索/分类/测速/排序；请求筛选/暂停/断开/详情/导出；配置页各入口；设置→mihomo 内核外观（浅色/深色/跟随系统）与减弱动效；冷启动品牌动效；全部功能→应用过滤三模式保存/重开/重启 VPN 后生效（可用浏览器包名 com.huawei.hmos.browser 验证）；历史/收藏 15 s 采样；脚本页声明与真实执行（不只引擎加载）；network-changed 触发；MITM D2 页面导出 CA、D3 系统信任 CA、D5 浏览器查看、D9 范围判定、K22 只读提示。
4. 记录失败/阻塞的真实原因；涉及权限/CA 人工步骤标 blocked/manual，不伪造通过。
5. 追加 review.md/DEVICE-ACCEPTANCE/KNOWN-ISSUES/TASK-BOOK-STATUS 记录（HAP 指纹、证据目录、每项结论、仍未验项）。

禁止：引用旧 HAP 的 20261219-115732 证据作为当前树结果；把 SKIPPED/BLOCKED 记 pass；未授权操作设备。
```

### 提示词 7 · 结构缺口评估（只出方案，不改代码）

```text
目标：对当前仍属“结构性缺口”的条目做一次带成本/风险的方案评估，供用户决策；本任务只写评估文档，不改行为、不改内核。

范围（逐条给：现状代码位置、影响、可选方案、成本/风险、建议做/不做/何时做）：
1. K2 内核 rule/dns 生命周期钩子缺失（当前模块 [Rule]/[DNS]/[Host] 仅配置级合并；[Host] 走 hosts: 按查询应答）。
2. K4/K37 双运行时：goja 后台调度 + ArkWeb 仅页面内前台 generic；语义差异（this/异常/Promise 时序/同步死循环无超时）与是否保留 ArkWeb。
3. K5 录制/回放、UDP 抓包细节缺失；MITM QUIC/UDP/HTTP3 不解密（盲隧道）的边界与是否有可行低成本改进。
4. MITM 注入前置条件（非空行内 proxies、缺顶层 proxies、同名 MITM 代理拒绝）与 K22 扩展监听只读降级。
5. 旧规则不可迁移项：blockResponse、rewrite header/body/query/请求行、breakpoint、crypto（当前显式 unsupported 并隐藏入口）。
6. dns.nameserver 只能整份重载、不能 PATCH 表单修改的可用性影响。
7. UI-ALIGN §5 与设计文档差异：多 profile/配置历史、收藏节点/延迟历史/下拉刷新、设置页旧工具入口。

输出：docs/ohos-r18-gap-assessment.md（或并入 OPEN-ITEMS 的评估段），每项含代码引用、建议与“需要用户批准的点”；不改源码、不跑设备、不提交。
```

---

## 四、所有提示词通用约束

- **只读禁区**：`.sign/**`、根 `ohos/build-profile.json5`、`local.properties`、任何签名/密钥/secret/订阅 URL/节点凭证；不打印、不提交。
- **契约冻结**：23 方法 / 44 功能 / 13 操作 / 8 MCP 工具 / 26 存储路径 / 118 错误码；本轮不增删。`NativeUiCatalog` 44 条保留（隐藏不等于删除）。
- **测试纪律**：不删用例、不跳过、不放宽断言；Node ≥ 662、CTest ≥ 69 只增不减；变异验证后必须还原。
- **镜像纪律**：`mihomo/app/ets` 与 `ohos/entry/src/main/ets/mihomo` 双向一致；改完跑 `python tool/check_mihomo_entry.py`。
- **门禁**：`pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1`（SDK 路径按环境）；`-HostOnly` 不算验收；完整门禁必须含 API 20 兼容构建、Debug/Release HAP、`audit_coverage.py`。
- **诚实性**：未跑就说未跑；blocked/未验证不写 pass；主机结果不替代设备结论；不把“HAP 构建成功”写成“功能已验收”。
- **Git**：默认不 commit/push/tag/改版本；需用户明确授权；不读不改历史提交。
- **证据块格式**：

```text
命令：<快速验证 + 完整门禁>
退出码：<0>
CTest：69 → <新值>（+N）
Node：662 → <新值>（+N）
审计：blocking=0 / contract_mismatch=0 / stale=0 / unverified=11
HAP：Debug <bytes> / <sha256>；Release <bytes> / <sha256>
变异：<改动> → <用例> 失败 → 已恢复
日志：build/logs/<name>.log
```

---

## 五、需要用户决策的事项

1. **R18 范围**：是否按本文件 P0 → P1 → P2 顺序执行？默认只做主机侧，不装设备、不提交、不推送。
2. **提交归属**：当前 68 改 + 29 未跟踪是否分批提交？`design/brand` 是否入库？`.box-agent*`/`.dsh-orch` 是否只加忽略？`git push`（28 个本地提交 + 新增）是否另行批准？
3. **发布**：是否批准 `1.1.0 / 1001000`、重建 `dist/unsigned`、打 `v1.1.0` tag？是否同时批准 push？（默认：只修脚本与测试，不执行发布。）
4. **包体**：`≤60 MB` 目标是否调整？若坚持，是否允许裁剪 `libmihomo.so`（64.3 MB）/ MITM（14.6 MB）/ 脚本引擎（13.66 MB）中的一项或多项？
5. **旧 C++ 栈**：若依赖盘点显示旧工具页耦合较深，是保留 `libaquascope_core` 并接受 ~97 MB，还是投入把工具迁到独立小库？
6. **设备**：当前是否有可用设备与授权做提示词 6 的完整回归（含 CA 人工项）？11 项 `unverified` 在设备证据补齐前维持原状。
7. **结构缺口**：提示词 7 的评估结果中，哪些进入下一轮实现（K2 内核钩子、K4/K37 双运行时、K5 录制/回放、MITM 边界等）？
