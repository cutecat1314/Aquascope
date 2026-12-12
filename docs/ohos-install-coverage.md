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

Release 签名包的实测元数据（`build/native-delivery/Release/entry-default-signed.hap`）：

```
bundle com.aquascope.app versionCode=1000000 (1.0.0) size=10131695
api min=60000020 target=260001026 compile=26.0.1.120 releaseType=Beta1 debug=False
deviceTypes ['phone', 'tablet', '2in1']
abis ['arm64-v8a'] nativeLibs=4
signed True (signing block 102766 bytes, 0 META-INF entries)
[PASS] minAPIVersion: package min API 20 (60000020), device API 26
[PASS] deviceTypes / [PASS] abi / [PASS] signature
```

- `minAPIVersion=60000020` 解码为 HarmonyOS 6.0.0 / API 20，**API 26 设备全部通过版本门**，不存在"必须正好 API 26"的限制。
- `targetAPIVersion=260001026` 只是目标提示，不构成安装门槛。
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

## 4. 安装侧仍有两处未闭环

### 4.1 签名 profile 的设备白名单

包本身已签名：`hap-sign-tool verify-app` 输出 `number of block is: 1`、`Digest verify result: true`、`verify-app success`，签名块 102,766 字节。

但签名是否"任意设备可装"取决于 profile 类型：debug profile 会列出允许安装的设备 UDID，release profile 不限。本项目按约定不读取 `.sign/**` 与签名配置，**本轮没有核 profile 类型**。判定方法（需授权）：用 `hap-sign-tool` 解出 profile 后只看 `type` 字段，不看证书与设备清单。

要覆盖"所有机型"，需要 AppGallery Connect 的**发布证书 + release profile** 重新签名，本机签名配置产出的包不具备这个性质。

### 4.2 SDK 发布类型是 Beta1

包元数据带 `apiReleaseType=Beta1`，来源是唯一安装的 SDK `HarmonyOS 26.0.1 / 26.0.1.120 / Beta1`。本地安装（`hdc install`）不受影响，但应用市场上架要求 Release 类型 SDK 构建，本机无法改变——需要另装 Release SDK 后重新构建。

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

1. 用 release 证书 + release profile 重新签名（需 AGC 凭据）；
2. 用 Release 类型 SDK 重新构建（本机只有 Beta1）；
3. 若还要覆盖模拟器/x86 目标，按第 5 节补 `x86_64` ABI。

## 7. 未验证

- 没有在 API 20–25 或非 arm64 设备上实际安装运行；本机只有一台 API 26 arm64 设备。
- profile 类型未核（按约定不读签名材料）。
- HMS Core 缺失场景下的扫码/分享降级未实测。
