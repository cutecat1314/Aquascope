# 原生依赖与可复现构建清单

采集日期 2026-12-10。`tool/deps_inventory.py` 可重新生成此表（`--json` 输出机器可读版本，`--check` 供门禁使用）。本文件只记录**事实与缺口**，不声称已经做到完全离线可复现。

## 1. 随仓库分发（vendored）

| 依赖 | 版本 / 修订 | 许可证 | 来源 | 锁定方式 | 编译范围 |
| --- | --- | --- | --- | --- | --- |
| brotli | v1.1.0 | MIT | `google/brotli` tag v1.1.0 | 源码包 SHA-256 `e720a6ca…13ff` 记于 `third_party/brotli/AQUASCOPE-SOURCE.md` | `c/common` + `c/dec`，OHOS 静态库 |
| zstd | 1.5.7，base `d7ee3207…` + backport `3f8f9b3f…` | BSD-3-Clause | `facebook/zstd` | 两个修订号记于 `third_party/zstd/UPSTREAM_ZSTD.md` | `common`/`compress`/`decompress`，OHOS 静态库 |
| quickjs-c-bridge | `7204d9bf1afbe0550d51d7decdcce398b2c22e1a`（含 QuickJS 2021-03-27） | MIT（QuickJS 版权头） | `abner/quickjs-c-bridge` | 修订号 + 上游未改文件 SHA-256 记于 `third_party/quickjs-c-bridge/AQUASCOPE-SOURCE.md` | `quickjs.c` + bridge，OHOS 动态库 |

三者都不是 git submodule（无 `.gitmodules`），克隆即得，离线可用。

## 2. 构建时获取

| 依赖 | 版本 | 许可证 | 获取方式 | 锁定 |
| --- | --- | --- | --- | --- |
| OpenSSL（OHOS） | 3.0.15 | Apache-2.0 | `tool/build_openssl_ohos.ps1` 优先使用 `build/deps-cache/openssl-3.0.15.tar.gz`；仅显式 `-AllowDownload` 时才从 `codeload.github.com/openssl/openssl` 下载，随后交叉编译 `libssl.a`/`libcrypto.a` | 归档 SHA-256 `9f823ef7168cd78315fe61f2147b6d65bb344a32755f4fe76b3002af91a1bb0b` 硬编码并校验 |

只有这一处可能联网，且带校验和；`tool/deps_inventory.py --check` 会把任何新增的下载脚本或未固定的 CMake 网络获取判为失败。`build/deps-cache/` 位于已被忽略的 `build/` 下，**不得提交归档**；缓存缺失时脚本直接报错并给出期望路径与 SHA-256，不会静默联网。归档校验通过后会自动回写缓存。

离线准备（只需在能取得归档的机器上做一次，然后人工带到构建机）：

```powershell
New-Item -ItemType Directory -Force build/deps-cache
Copy-Item <openssl-3.0.15.tar.gz> build/deps-cache/
# 可选：只验证归档与解包，不触发交叉编译
powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1 `
  -SdkRoot $env:DEVECO_SDK_HOME -PrepareOnly
```

`-AllowDownload` 只用于首次取包；`-CacheDir` 可指向其他离线目录。缓存不是 HAP 构建的隐式必需项：已有 `build/openssl-src/openssl-3.0.15.tar.gz` 或已完成的 OpenSSL 构建仍按原路径工作，现有 CI 不需要改动。

## 3. 宿主工具链（不随包分发）

| 组件 | 本机版本 | 来源 |
| --- | --- | --- |
| C++ 编译器 | GCC 16.2.0（MSYS2 UCRT64） | `C:\msys64\ucrt64\bin\c++.exe` |
| CMake | 4.4.5 | MSYS2 |
| Ninja | 1.13.2 | MSYS2 |
| OpenSSL（宿主） | 3.6.5 | MSYS2，`find_package(OpenSSL REQUIRED)` |
| zlib | 1.3.2 | MSYS2 |
| zstd | 1.5.7 | MSYS2 |
| brotli | 1.2.1 | MSYS2 |
| Python | 3.12.10（2026-12-11 `deps_inventory.py` 实测；完整门禁同一 PATH 版本） | 系统 |
| Node | v26.13.0 | 系统 |

宿主 zlib/zstd/brotli/OpenSSL 只被宿主构建与 `DEP.CODEC` 测试使用，不进 HAP，因此**记录但不锁定**。

## 4. SDK 与 sysroot

| 项 | 值 |
| --- | --- |
| DevEco SDK native | `26.0.0.105`（`platformVersion 26.0.0`，`apiVersion 26`，Release） |
| 元数据位置 | `<SDK>/default/openharmony/ets/oh-uni-package.json`（兼容旧布局 `<SDK>/ets/oh-uni-package.json`） |
| OHOS clang | 15.0.4（`llvm-project 00dcd9cc…`） |
| sysroot 提供的运行库 | `libz.so`、`libace_napi.z.so`、`libc++.so`（HAP 内 `DT_NEEDED` 可见） |

`tool/sdk_version_check.py` 直接读取上述 JSON 的 `apiVersion`/`platformVersion`/`version`/`releaseType`，不解析目录名。`tool/deps_inventory.py --check --sdk-root <SDK>` 会调用它；完整门禁把 `-SdkRoot` 显式传入并在日志打印实际版本。不一致时默认失败，本地探查可加 `--allow-sdk-mismatch` / `-AllowSdkMismatch`，但**发布证据不得使用覆盖开关**。元数据缺失返回退出码 2，版本不符返回 1。

`ohos/build-profile.json5`、`.sign/**`、`local.properties` 属于签名/本机配置，不进仓库，也不在本清单内；SDK 断言不读取它们。

## 5. 产物指纹（不是可复现证明）

`python tool/artifact_hashes.py --configuration Debug|Release --sdk-root <SDK>` 生成 `build/artifact-hashes-<config>.json`，记录：

- `build/native-delivery/<Config>/` 中最新 HAP 的 SHA-256、大小、时间；
- **从该 HAP 内读取**的 `libaquascope_core.so`、`libaquascope_zstd.so`、`libc++_shared.so`、`libfastdev_quickjs_runtime.so` 的条目路径、大小与 SHA-256（没有 HAP 时才回退到中间 `.so`，并明确标注配置不确定）；
- `module.json` 的 `minAPIVersion`/`targetAPIVersion`/`compileSdkVersion`/`apiReleaseType`/`buildMode`（从 HAP 内读取，缺失时才读合并后的中间 `module.json`）；
- SDK 元数据、主机、Python、UTC 时间戳。

完整门禁在每个配置的 HAP 构建与内容检查之后调用它，失败只告警、不阻断，也**不与基线比对**。构建时间戳、签名、链接顺序和 SDK 小版本都会改变哈希，因此清单中的 `reproducibility_claim` 固定为 `fingerprint only; not byte-reproducible proof`。当前 SDK 是 Release `26.0.0.105`；SDK 变化后必须重新生成指纹，不能假设字节一致。

## 6. 缺口（仍然无法离线复现的部分）

1. ~~首次 OHOS 构建需要联网~~ **已缓解（2026-12-11）**：把固定 SHA-256 的归档放入 `build/deps-cache/` 即可离线解包/构建；缺失时默认报错而不是静默下载。仍需人工把归档带到离线机器，仓库不提交大归档。
2. ~~SDK 版本未入库~~ **已缓解（2026-12-13）**：门禁断言实际 SDK 为 API 26 / `26.0.0` / `26.0.0.105` / Release（DevEco Studio 26.0.0 Release 自带，仍需外部安装）。后续 SDK 变化需主动更新断言与本文，不能靠覆盖开关出发布证据。
3. **宿主编解码库漂移**：MSYS2 升级会改变 zlib/brotli/OpenSSL 版本。宿主 brotli 已是 1.2.1，而 vendored 是 1.1.0；两者互不影响（一个进 HAP、一个只进宿主测试），但宿主测试的压缩字节可能与设备侧不同。
4. **quickjs-c-bridge 无上游 LICENSE**：上游仓库没有顶层许可证文件，QuickJS 源码自带 MIT 版权头。本文与 `AQUASCOPE-SOURCE.md` 只做记录，不伪造许可证文本。
5. ~~无构建产物哈希清单~~ **已补齐指纹（2026-12-11）**：HAP 与四个 `.so` 有 SHA-256/大小/SDK/API 字段；但这只是“本次输入的产物指纹”，**不是字节级可复现构建证明**，也未做跨机器/跨时间一致性断言。

## 7. 更新某个依赖时

1. 改 `third_party/<dep>` 内容，同时更新对应 `AQUASCOPE-SOURCE.md` / `UPSTREAM_ZSTD.md` 的版本与修订号。
2. 若版本号出现在 `tool/deps_inventory.py` 的 `VENDORED` 表里，同步修改。
3. `python tool/deps_inventory.py --check` 必须通过——它会校验记录里确实出现了新固定值。
4. 跑完整门禁。改动 gzip/br/zstd 相关依赖时额外注意 `DEP.CODEC` 与 `test_codec`，不要为了"更新"改变压缩字节。
5. 不要在不知道 ABI 的情况下跨大版本升级 OpenSSL/QuickJS。
