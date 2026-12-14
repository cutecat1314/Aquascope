# 安装与运行覆盖（API 26 各机型）

目标：**在支持 API 26 的机型上都能装、都能跑**。这句话要拆成四道独立的门，任意一道不过就装不上或跑不起来；四道门分别由不同证据判定，不能用一条结论概括。

| 门 | 判据 | 当前状态 |
| --- | --- | --- |
| 版本 | 设备 API ≥ 包 `minAPIVersion` | **通过**：包 min=API 20，任何 API 26 设备都满足 |
| 形态 | 设备形态 ∈ 包 `deviceTypes` | **通过**：`phone` / `tablet` / `2in1` |
| ABI | 设备 ABI ∈ 包 `libs/<abi>/` | **通过（商用机型）**：`arm64-v8a`；x86_64 目标不覆盖 |
| 签名 | 包有签名块，且 profile 允许该设备 | **部分**：包已签名并通过官方校验；profile 类型未核（见第 4 节） |

运行侧另有两项：系统能力（syscap）与高版本 API 守卫，结论见第 3、5 节。

## 1. 判定工具

```bash
# 一个 HAP 能装到哪些设备
python tool/hap_install_profile.py build/native-delivery/Release/entry-default-signed.hap \
  --device-api 26 --device-type phone --abi arm64-v8a

# 代码用到的系统能力在目标形态上是否齐全
python tool/syscap_audit.py --sdk-root "$DEVECO_SDK_HOME" \
  --device-type default --device-type tablet --device-type 2in1

# 是否引用了高于下限的 API
python tool/api_compat_scan.py --sdk-root "$DEVECO_SDK_HOME" --min-api 20
```

三个脚本都只读包和 SDK，不改源码；`hap_install_profile.py` 与 `syscap_audit.py` 在有门槛不满足时退出码 1。

## 2. 版本与形态

Release 包的实测元数据（`build/native-delivery/Release/entry-default-unsigned.hap`，2026-12-13 Release SDK 重建）：

```
bundle com.aquascope.app versionCode=1000001 (1.0.1) size=9992101
api min=60000020 target=260000026 compile=26.0.0.105 releaseType=Release debug=False
deviceTypes ['phone', 'tablet', '2in1']
abis ['arm64-v8a'] nativeLibs=4
signed False (signing block 0 bytes, 0 META-INF entries)
[PASS] minAPIVersion: package min API 20 (60000020)
[PASS] deviceTypes / [PASS] abi / [FAIL] signature: unsigned
```

- `minAPIVersion=60000020` 解码为 HarmonyOS 6.0.0 / API 20，**API 26 设备全部通过版本门**，不存在"必须正好 API 26"的限制。
- `targetAPIVersion=260000026` 只是目标提示，不构成安装门槛。
- `apiReleaseType=Release`、`compileSdkVersion=26.0.0.105`，来自 DevEco Studio 26.0.0 Release 自带 SDK。
- `deviceTypes` 覆盖 API 26 的三种商用形态。tv / wearable / liteWearable 不在列表内，属于产品选择（VPN 抓包在这些形态上没有使用场景），不是缺陷。

## 3. 系统能力（运行侧）

`tool/syscap_audit.py` 解析实际调用点所属声明的 `@syscap`，与 SDK 的 `ets/api/device-define/<type>.json` 求差：

```
21 OpenHarmony capabilities used at call sites, 3 HMS capabilities (not in device lists)
== default: OK (device declares 233)
== tablet: OK (device declares 226)
== 2in1: OK (device declares 223)
```

21 项里包含本应用的关键依赖：`Communication.NetManager.Vpn`、`Communication.NetStack`、`Security.CertificateManager`、`ResourceSchedule.BackgroundTaskManager.ContinuousTask`、`DistributedDataManager.Preferences.Core`、`FileManagement.File.FileIO`、`MiscServices.Pasteboard`、`WindowManager.WindowManager.Core` 等。三种目标形态全部声明，**没有缺失的系统能力**。

另 3 项是 HMS 能力（`Collaboration.SystemShare`、`Multimedia.Scan.Core`、`Multimedia.Scan.ScanBarcode`），它们不在 OpenHarmony 的设备能力表里，由 HMS Core 提供；`OhosServices.ets` 的扫码/分享路径已有失败分支，缺 HMS Core 时功能不可用但不影响其余功能。

早期按"模块级 syscap"做的粗筛会误报 `Window.SessionManager` 缺失——那来自 `@ohos.window` 里的分屏/快照接口，本应用没有调用；改成按调用点判定后消失。这也说明能力审计必须落到具体声明。

## 4. 安装侧：Release SDK 已闭环，签名待恢复

### 4.1 签名配置为空，当前包未签名

2026-12-13 切换到 DevEco Studio 26.0.0 Release 后，`ohos/build-profile.json5` 的 `signingConfigs` 为**空数组**，hvigor 输出 `Will skip sign 'hos_hap'` 并生成 `entry-default-unsigned.hap`。此前 102,766 字节签名块的证据来自旧 SDK 构建，不能套用到当前包。

- 本地安装与上架都需要重新配置签名材料；本项目按约定不读取 `.sign/**`，也不打印签名配置。
- profile 类型（debug/release）仍未核；判定方法（需授权）：用 `hap-sign-tool` 解出 profile 后只看 `type` 字段，不看证书与设备清单。
- 要覆盖"所有机型"并上架，需要 AppGallery Connect 的**发布证书 + release profile**。

### 4.2 SDK 发布类型已切换为 Release

2026-12-13 已改用 DevEco Studio 26.0.0 Release 自带 SDK（`D:\DevEco Studio\sdk`，`HarmonyOS 26.0.0 / 26.0.0.105 / Release`，含 `default/hms`）。Debug/Release HAP 与 API 20–24 兼容包的 `apiReleaseType` 均为 `Release`，编译/目标基线为 API 26.0.0 / `260000026`。

## 5. ABI 覆盖

- 商用 HarmonyOS 手机 / 平板 / 2in1 均为 `arm64-v8a`，当前包已覆盖。
- `x86_64` 只出现在模拟器与 OpenHarmony x86 镜像上，不属于"API 26 机型"；当前包不含该 ABI，装到这类目标会报无匹配 ABI。
- 若要覆盖，需要三处联动改动（本轮**未做**，因为会增加所有用户的包体、且要重建原生依赖）：
  1. `tool/build_openssl_ohos.ps1` 增加 ABI 参数（`linux-x86_64` + `-target x86_64-linux-ohos` + 独立输出目录），重建 `libssl.a`/`libcrypto.a`；
  2. `ohos/entry/src/main/cpp/CMakeLists.txt` 按 `OHOS_ARCH` 选择对应 OpenSSL 目录，而不是写死一个路径；
  3. `ohos/entry/build-profile.json5` 的 `abiFilters` 增加 `x86_64`（这是模块级文件，不涉及根 `build-profile.json5` 的签名段）。
- 早期 `armv7` / `loongarch64` 不属于 API 26 商用机型范围，不纳入。

## 6. 结论

**对"支持 API 26 的所有机型"这个要求，代码与包结构层面已经满足**：版本门（min 20）、形态门（phone/tablet/2in1）、能力门（21 项 syscap 全齐）、高版本 API 守卫（4 处全守卫）都通过，商用 arm64 机型可直接安装运行。

真正的剩余风险不在代码，而在分发：

1. 用 release 证书 + release profile 重新签名（需 AGC 凭据）；当前本地包未签名。
2. Release SDK 构建已完成（`26.0.0.105 / Release`），不再需要"另装 Release SDK"。
3. 若还要覆盖模拟器/x86 目标，按第 5 节补 `x86_64` ABI。

## 7. 未验证

- 没有在 API 20–25 或非 arm64 设备上实际安装运行；本机只有一台 API 26 arm64 设备。
- 当前包未签名，profile 类型未核（按约定不读签名材料）。
- HMS Core 缺失场景下的扫码/分享降级未实测。

## 8. R6 上架前置盘点与发布执行单（2026-12-13）

> 本表只记录可公开核验的条件，不读取或推断 `.sign/**`、根 `ohos/build-profile.json5` 的签名段或 `local.properties`。`blocked` 不等于产品代码失败，也不得写成发布就绪。

| 阻塞项/条件 | 责任方 | 当前状态与判定方式 | 解除条件/证据 |
| --- | --- | --- | --- |
| Release 类型 SDK | 开发/构建 | **已满足（本机）**：`26.0.0.105 / Release`，`target=260000026`；R6 的 Beta1 前提已过时 | 每次发布重新运行 `tool/sdk_version_check.py`，保留实际输出；换 SDK 后重建 HAP，不能沿用旧证据 |
| AGC 发布证书 | 用户/发布管理员 | **blocked：未闭环**；不检查、不打印私钥或证书内容 | 在 AGC 申请并由受控签名流程使用发布证书；只保留官方签名校验结果与 SHA-256 |
| release profile / 包名与设备授权 | 用户/发布管理员 | **blocked：profile 类型未核**；当前公开文档记录本地包未签名 | 配置 AGC release profile；获授权后仅核验 profile 的 `type`、bundle/device 适用范围，不输出证书/设备标识等敏感内容 |
| 官方签名校验 | 发布/开发 | **未形成本候选包证据**；历史 `verify-app success` 不覆盖重建后的不同哈希 | 对精确 HAP 运行 `hap-sign-tool verify-app`，退出 0 + `verify-app success`，记录 HAP SHA-256、日志和时间 |
| 版本号与标签 | 维护者 | 当前 `1.0.1 / versionCode=1000001`，`1.0.1` 指向 `c69b17f`，而 HEAD 已在其后；本轮未改版本 | 新发布必须提升 `versionName/versionCode` 并从对应提交打新标签；避免 `-AllowExistingTag` 让旧标签取到旧产物。是否升级及具体版本待用户批准 |
| x86_64 ABI（仅模拟器/x86 分发需要） | 产品 + 原生开发 | **not planned / 待产品决策**：仅 arm64-v8a，商用 phone/tablet/2in1 覆盖；x86_64 无包 | 若需要，按第 5 节三处联动改造、重建 OpenSSL、补 x86_64 包测试与模拟器/设备证据；否则在发布说明明确不支持 |
| 11 项设备验收 | 测试/用户提供授权设备 | **blocked：`hdc list targets=[Empty]`，`unverified=11`** | 按设备矩阵逐项提交证据；不得手改审计计数。API 20–21 自环与旧 syscall 风险单列 |
| AGC 应用市场材料 | 产品/运营/隐私负责人 | **blocked/未核**：截图、隐私政策、权限用途、应用介绍、年龄分级与测试账号未在本轮核验 | 按 AGC 清单准备实际包名/版本截图、可访问隐私政策、VPN/证书/通知/后台/文件访问等用途说明；不得把技术测试截图直接当市场素材 |
| 发布隐私与合规 | 产品/法务/安全 | **待确认**：VPN 抓包、CA 安装、本地 MCP、历史/证书存储需在隐私政策与权限说明中准确披露 | 完成数据流与权限清单核对；明确数据是否离设备、MCP loopback/token、用户授权 CA；不把“本地处理”写成绝对无任何网络请求 |
| 自托管 runner 门禁 | 维护者/机器管理员 | **blocked：runner 未注册**；本机完整门禁不能替代两次真实 Actions 运行 | 按 `docs/ohos-ci-gate.md` R4/R6 执行单完成成功 + 受控失败演练，记录 run URL/id、SHA、runner、计数、HAP/artifact 哈希 |
| ASan/UBSan/libFuzzer | 原生开发/CI | **blocked：本机缺 ASan/UBSan 运行库，libFuzzer 未形成运行证据**；不能写已通过 | 在具备 compiler-rt 的工具链或 CI 镜像构建并运行，保留命令、退出码、语料/崩溃与修复记录 |
| `dist/unsigned` 发布资产 | 维护者 | **保持方案 C**：继续跟踪现有 HAP；本轮未迁移、未改 workflow、未取消跟踪 | 只有单独获批后才调整；发布时核对标签提交与资产 SHA-256，避免旧标签/旧 HAP |

### R7 状态复核（2026-12-13 22:15）

本轮不解除任何 blocked 项，只更新可核验事实：`hdc list targets` 现为 `5MT0226331013880`（API 26 Release），R7 P0/P1/P3 已留下真机证据（远程边界判定、源站链路与 502 根因修复、Toast 明暗两张截图、后台命令结论），完整门禁 `build/ci-r7-p2.log` 退出 0。但 `docs/ohos-device-acceptance-matrix.md` 的 5.2 / 5.7 / 5.10 等逐项矩阵证据仍未齐，`unverified=11` 保持不变，因此"11 项设备验收"仍为 **blocked**（原因从"无设备"变为"设备可用但逐项验收未执行"）。AGC 证书、release profile、runner、sanitizer、x86_64、API 25/27 与市场材料状态均未变。任何一项的解除都必须有对应新证据，不得用本机门禁或历史真机结论替代。

### R8 版本收口建议（2026-12-14，未改版本号）

建议下一版本为 **1.1.0 / versionCode=1001000**，而不是 1.0.2：1.0.1 标签（`c69b17f`）之后已加入 MCP 详情响应头/正文、列表分页过滤、历史归档读取、TLS 六码本地化、HTTP/1.1 上游幂等重连、后台命令推送与状态语义等新增兼容能力，按 `major*1000000 + minor*1000 + patch` 对应 1001000。若维护者决定只按缺陷修复发布，可选 1.0.2 / 1000002，但发布说明仍须如实列出上述变化。

本建议不修改 `AppScope/app.json5`、不移动标签、不创建 Release。发布前：

1. 在最终提交上重跑完整门禁；R8 的 `build/ci-r8.log`（对应工作区改动，未提交）退出 0、CTest 65/65、Node 194/194、审计 `unverified=11`，但最后一处 N-API 监听器参数校验调整后需再跑一次。
2. 设备矩阵至少明确 5.1 / 5.2 / 5.6 / 5.7 / 5.10；当前 `hdc list targets` 为空，后台 MCP 修复与 5.2 TUN 复测均不得写成通过。
3. AGC 证书/release profile、自托管 runner、sanitizer、x86_64、API 25 映射、API 27+ SDK/设备继续 blocked。
4. 提交切片建议：①MCP 参数契约；②后台命令与保活；③h2 连接池竞争修复；④测试锚点/清单行号/文档。发布资产与标签仍需单独授权。
5. 回滚：若发现 MCP 参数或后台命令回归，优先停用 MCP 服务（不影响本地抓包/导出），再以补丁版本回退对应提交；不移动既有标签、不覆盖已发布资产。

### 发布执行顺序

1. 先确定新版本号与目标市场 ABI；提升版本属于独立发布决定，本轮不修改 `AppScope/app.json5`。
2. 在干净且已同步的提交上运行完整 `tool/ci_native.ps1`（不得使用 `-HostOnly` 作为包验收），保存 CTest/Node/审计/API 20 兼容/HAP 证据。
3. 对同一提交的 Debug/Release HAP 计算 SHA-256；需要安装/上架时由受控 release 签名流程处理，再对**签名后的精确文件**运行官方 `verify-app`。
4. 完成设备矩阵与 AGC 材料检查；任何 blocked 项都在发布说明中如实列出，不能用主机测试或历史真机结论替代。
5. 推送/打标签/发布 workflow 与 `dist` 变更需用户另行明确批准；不得使用旧 `1.0.1` 标签配合 `-AllowExistingTag` 发布新构建。

### 与 R4/R5 相比的变化

- **已变**：SDK 从 Beta1/旧基线变为 `26.0.0.105 Release`；API 20–24 兼容包与包测试已有证据；API 26 材质/单入口/键盘完成特定真机验证；当前设备未连接。
- **未变**：AGC 发布证书/release profile 未闭环、x86_64 未覆盖、11 项设备审计未减少、runner 未注册、sanitizer 不可运行、方案 C 与 `dist` 跟踪不变。
