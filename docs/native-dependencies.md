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
| OpenSSL（OHOS） | 3.0.15 | Apache-2.0 | `tool/build_openssl_ohos.ps1` 从 `codeload.github.com/openssl/openssl` 下载后交叉编译 `libssl.a`/`libcrypto.a` | 归档 SHA-256 `9f823ef7168cd78315fe61f2147b6d65bb344a32755f4fe76b3002af91a1bb0b` 硬编码并校验 |

只有这一处会联网，且带校验和；`tool/deps_inventory.py --check` 会把任何新增的下载脚本或未固定的 CMake 网络获取判为失败。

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
| Python | 3.13.14（门禁实际调用的 PATH 版本；Git Bash 下另有 3.12.10） | 系统 |
| Node | v22.23.4 | 系统 |

宿主 zlib/zstd/brotli/OpenSSL 只被宿主构建与 `DEP.CODEC` 测试使用，不进 HAP，因此**记录但不锁定**。

## 4. SDK 与 sysroot

| 项 | 值 |
| --- | --- |
| DevEco SDK native | `26.0.1.120`（`platformVersion 26.0.1`，`apiVersion 26`，Beta1） |
| OHOS clang | 15.0.4（`llvm-project a359c65a…`） |
| sysroot 提供的运行库 | `libz.so`、`libace_napi.z.so`、`libc++.so`（HAP 内 `DT_NEEDED` 可见） |

`ohos/build-profile.json5`、`.sign/**`、`local.properties` 属于签名/本机配置，不进仓库，也不在本清单内。

## 5. 缺口（仍然无法离线复现的部分）

1. **首次 OHOS 构建需要联网**：`build/openssl-src/openssl-3.0.15.tar.gz` 不存在时会下载。离线做法是提前把该归档放到该路径（校验和一致即可，脚本不会重复下载）。
2. **SDK 版本未入库**：`26.0.1.120` 必须由外部安装。换 SDK 小版本不保证 HAP 字节一致（编译器与 sysroot 都会变），本仓库不做版本断言，只在本文记录。
3. **宿主编解码库漂移**：MSYS2 升级会改变 zlib/brotli/OpenSSL 版本。宿主 brotli 已是 1.2.1，而 vendored 是 1.1.0；两者互不影响（一个进 HAP、一个只进宿主测试），但宿主测试的压缩字节可能与设备侧不同。
4. **quickjs-c-bridge 无上游 LICENSE**：上游仓库没有顶层许可证文件，QuickJS 源码自带 MIT 版权头。本文与 `AQUASCOPE-SOURCE.md` 只做记录，不伪造许可证文本。
5. **无构建产物哈希清单**：`libaquascope_core.so` 等产物的字节级复现未做断言（构建时间戳、SDK 版本、链接顺序都会影响）。当前只锁定输入。

## 6. 更新某个依赖时

1. 改 `third_party/<dep>` 内容，同时更新对应 `AQUASCOPE-SOURCE.md` / `UPSTREAM_ZSTD.md` 的版本与修订号。
2. 若版本号出现在 `tool/deps_inventory.py` 的 `VENDORED` 表里，同步修改。
3. `python tool/deps_inventory.py --check` 必须通过——它会校验记录里确实出现了新固定值。
4. 跑完整门禁。改动 gzip/br/zstd 相关依赖时额外注意 `DEP.CODEC` 与 `test_codec`，不要为了"更新"改变压缩字节。
5. 不要在不知道 ABI 的情况下跨大版本升级 OpenSSL/QuickJS。
